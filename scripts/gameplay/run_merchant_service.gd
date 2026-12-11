extends Node
## Run-local economy and consumable purchases.

## Emitted after coins, stock, carried items or the merchant schedule change.
signal state_changed

const GeneratedRoom = preload("res://scripts/gameplay/generated_room.gd")
const MerchantStall = preload("res://scripts/gameplay/merchant_stall.gd")
const MERCHANT_STALL_SCENE = preload("res://scenes/merchant_stall.tscn")
const MerchantHud = preload("res://scripts/ui/merchant_hud.gd")
const BreadSlots = preload("res://scripts/gameplay/bread_slots.gd")
const ConsumableSlotsHud = preload("res://scripts/ui/consumable_slots_hud.gd")
const CONSUMABLE_SLOTS_SCENE = preload("res://scenes/ui/consumable_slots.tscn")
const WORLD_COLLISION_MASK := 1
const NO_ROOM := 0
const NO_TOUCH := -1
const BREAD_OFFER := &"bread"
const POTION_OFFER := &"health_potion"
const TESSERACT_OFFER := &"tesseract"
const BOOTS_OFFER := &"boots"
const Reward = preload("res://scripts/gameplay/room_reward.gd")
const BREAD_TEXTURE = preload("res://assets/sprites/consumables/bread.png")
const POTION_TEXTURE = preload("res://assets/sprites/consumables/health_potion.png")
const TESSERACT_TEXTURE = preload("res://assets/sprites/consumables/tesseract.png")
## Width of the first batch of ranked stall candidates, in world pixels of score.
const FIRST_SCORE_BAND := 32.0

@export_group("Economy")
@export_range(1, 100, 1) var coins_per_kill: int = 1
@export_range(1, 999, 1) var bread_price: int = 6
@export_range(1.0, 500.0, 1.0) var bread_stamina: float = 20.0
@export_range(1, 20, 1) var bread_stock: int = 2
@export_range(1, 999, 1) var potion_price: int = 8
@export_range(1, 20, 1) var potion_stock: int = 2
@export_range(1.0, 500.0, 1.0) var potion_heal: float = 20.0
@export_range(0.1, 60.0, 0.1) var potion_duration: float = 10.0
@export_range(1, 999, 1) var tesseract_price: int = 25
@export_range(1, 20, 1) var tesseract_stock: int = 1
@export_range(0.1, 60.0, 0.1) var tesseract_duration: float = 5.0
## Each purchase of a consumable raises its later price by this share of its base price, for the rest of the run.
@export_range(0.0, 2.0, 0.05) var price_increase_per_purchase: float = 0.35

@export_group("Equipment")
## Passive upgrade sold once per run; it takes a backpack slot, not a consumable slot.
@export var boots_reward: Resource = preload("res://resources/rewards/boots.tres")
@export_range(1, 999, 1) var boots_price: int = 150

@export_group("Appearance In Runs")
@export_range(1, 100, 1) var first_merchant_room: int = 2
@export_range(1, 100, 1) var merchant_room_interval: int = 3

@export_group("Placement")
@export_range(40.0, 600.0, 4.0) var preferred_spawn_distance: float = 160.0
@export_range(32.0, 400.0, 4.0) var minimum_spawn_distance: float = 96.0
@export_range(32.0, 400.0, 4.0) var minimum_exit_distance: float = 144.0
@export_range(16.0, 128.0, 2.0) var wall_clearance: float = 48.0
@export_range(32.0, 240.0, 4.0) var interaction_radius: float = 90.0

@export_group("Touch")
## Finger travel still read as a tap on the merchant, below any ability stroke length.
@export_range(4.0, 60.0, 1.0) var tap_slop: float = 20.0

var coins: int = 0
var _stock: int = 0
var _potion_stock: int = 0
var _tesseract_stock: int = 0
## Run-wide purchase count of each consumable, keyed by offer id as a String.
var _purchases: Dictionary[String, int] = {}
var _stall_room: int = NO_ROOM
var _next_merchant_room: int = NO_ROOM
var _stall: MerchantStall
var _player: Node2D
var _hud: MerchantHud
var _bread := BreadSlots.new()
var _slots_hud: ConsumableSlotsHud
var _tap_index: int = NO_TOUCH
var _tap_origin := Vector2.ZERO


func _ready() -> void:
	_hud = MerchantHud.new()
	add_child(_hud)
	_hud.purchase_requested.connect(_on_purchase_requested)
	_slots_hud = CONSUMABLE_SLOTS_SCENE.instantiate() as ConsumableSlotsHud
	add_child(_slots_hud)
	_slots_hud.use_requested.connect(_use_consumable)
	set_process(false)


## Call once the room's walls are registered and surplus exits are removed.
func begin_room(room: Node2D, player: Node2D, room_index: int) -> void:
	_remove_stall()
	_player = player
	_hud.show_wallet(coins)
	var generated := room as GeneratedRoom
	if generated == null or not is_instance_valid(player):
		return
	_slots_hud.show()
	if room_index == _stall_room:
		# Resumed merchant room: the stock stays exactly as saved.
		_place_stall(generated)
		return
	var scheduled := _next_merchant_room if _next_merchant_room != NO_ROOM else first_merchant_room
	# A room without safe space postpones the visit to the following room.
	if room_index >= scheduled and _place_stall(generated):
		_stall_room = room_index
		_stock = bread_stock
		_potion_stock = potion_stock
		_tesseract_stock = tesseract_stock
		_next_merchant_room = room_index + merchant_room_interval
		_refresh_offers()
		state_changed.emit()


func track_enemy(enemy: Node) -> void:
	if not is_instance_valid(enemy) or not enemy.has_signal(&"defeated"):
		return
	if not enemy.is_connected(&"defeated", _on_enemy_defeated):
		enemy.connect(&"defeated", _on_enemy_defeated, CONNECT_ONE_SHOT)


func save_state() -> Dictionary:
	return {
		"coins": coins,
		"stock": _stock,
		"potion_stock": _potion_stock,
		"tesseract_stock": _tesseract_stock,
		"purchases": _purchases.duplicate(),
		"stall_room": _stall_room,
		"next_merchant_room": _next_merchant_room,
		"bread_slots": _bread.to_save(),
		"consumable_slots": _bread.items_to_save(),
	}


## Call before begin_room. An empty dictionary resets the run economy.
func restore_state(data: Dictionary) -> void:
	_remove_stall()
	coins = maxi(0, int(data.get("coins", 0)))
	_stock = maxi(0, int(data.get("stock", 0)))
	_potion_stock = maxi(0, int(data.get("potion_stock", potion_stock)))
	_tesseract_stock = maxi(0, int(data.get("tesseract_stock", tesseract_stock)))
	_purchases.clear()
	var saved_purchases: Variant = data.get("purchases", {})
	if saved_purchases is Dictionary:
		for item: Variant in saved_purchases:
			_purchases[str(item)] = maxi(0, int(saved_purchases[item]))
	_stall_room = maxi(NO_ROOM, int(data.get("stall_room", NO_ROOM)))
	_next_merchant_room = maxi(NO_ROOM, int(data.get("next_merchant_room", NO_ROOM)))
	_hud.show_wallet(coins)
	if data.has("consumable_slots"):
		_bread.restore_items(data.get("consumable_slots"))
	else:
		_bread.restore(data.get("bread_slots"))
	_refresh_slots()


func _process(_delta: float) -> void:
	var near := _can_interact()
	if is_instance_valid(_stall):
		_stall.set_speaking(near)
	if not near:
		_hud.set_shop_open(false)


## Watches for a tap on the merchant without consuming it: a motionless touch is no gesture,
## while a stroke that merely starts on the merchant still reaches the stroke pad.
func _input(event: InputEvent) -> void:
	var touch := event as InputEventScreenTouch
	if touch == null:
		var drag := event as InputEventScreenDrag
		if drag != null and drag.index == _tap_index and drag.position.distance_to(_tap_origin) > tap_slop:
			_tap_index = NO_TOUCH
		return
	if touch.pressed and not touch.canceled:
		if _tap_index == NO_TOUCH and not _hud.is_shop_open() and _can_interact() and _stall.is_touched(touch.position):
			_tap_index = touch.index
			_tap_origin = touch.position
	elif touch.index == _tap_index:
		_tap_index = NO_TOUCH
		if not touch.canceled and touch.position.distance_to(_tap_origin) <= tap_slop and _can_interact():
			_refresh_offers()
			_hud.set_shop_open(true)


func _notification(what: int) -> void:
	if what == NOTIFICATION_APPLICATION_FOCUS_OUT or what == NOTIFICATION_PAUSED:
		_tap_index = NO_TOUCH


func _on_enemy_defeated(_enemy: Node) -> void:
	if not _is_player_alive():
		return
	coins += coins_per_kill
	_hud.show_wallet(coins)
	_hud.pulse_wallet()
	_refresh_offers()
	state_changed.emit()


func _on_purchase_requested(offer_id: StringName) -> void:
	match offer_id:
		BREAD_OFFER: _buy_consumable(BREAD_OFFER, _price_of(BREAD_OFFER, bread_price), _stock, "O pão acabou.")
		POTION_OFFER: _buy_consumable(POTION_OFFER, _price_of(POTION_OFFER, potion_price), _potion_stock, "A poção acabou.")
		TESSERACT_OFFER: _buy_consumable(TESSERACT_OFFER, _price_of(TESSERACT_OFFER, tesseract_price), _tesseract_stock, "O tesseract acabou.")
		BOOTS_OFFER: _buy_boots()


## Passive upgrades the merchant can grant, so a resumed run can restore them.
func sold_rewards() -> Array[Resource]:
	var rewards: Array[Resource] = []
	if boots_reward != null:
		rewards.append(boots_reward)
	return rewards


## Current price: the base price plus a step for every earlier purchase in this run.
func _price_of(item: StringName, base_price: int) -> int:
	var bought: int = _purchases.get(String(item), 0)
	return base_price + roundi(base_price * price_increase_per_purchase * bought)


func _buy_boots() -> void:
	if not _can_interact():
		return
	var blocked := _boots_blocked()
	if not blocked.is_empty():
		_hud.show_message(blocked + ".", false)
		return
	if not _player.get_node("Upgrades").grant_upgrade(_boots()):
		_hud.show_message("Não foi possível equipar a bota.", false)
		return
	coins -= boots_price
	_hud.show_wallet(coins)
	_hud.pulse_wallet()
	_refresh_offers()
	_hud.show_message("Bota equipada! -%d moedas" % boots_price, true)
	state_changed.emit()


func _boots() -> Reward:
	return boots_reward as Reward


func _boots_owned() -> bool:
	return _is_player_alive() and _boots() != null \
		and _player.get_node("Upgrades").level_of(_boots().reward_id) > 0


func _boots_blocked() -> String:
	if _boots() == null:
		return "Esgotado"
	if _boots_owned():
		return "Equipada"
	if _is_player_alive() and not _player.get_node("Upgrades").can_equip(_boots().reward_id):
		return "Mochila cheia"
	if coins < boots_price:
		return "Faltam moedas"
	return ""


func _buy_consumable(item: StringName, price: int, stock: int, out_of_stock: String) -> void:
	if not _can_interact():
		return
	if stock <= 0:
		_hud.show_message(out_of_stock, false)
	elif not _bread.has_space():
		_hud.show_message("Sem espaço para consumíveis.", false)
	elif coins < price:
		_hud.show_message("Faltam %d moedas." % (price - coins), false)
	else:
		coins -= price
		match item:
			BREAD_OFFER: _stock -= 1
			POTION_OFFER: _potion_stock -= 1
			TESSERACT_OFFER: _tesseract_stock -= 1
		_purchases[String(item)] = _purchases.get(String(item), 0) + 1
		_bread.store(item)
		_refresh_slots()
		_hud.show_wallet(coins)
		_hud.pulse_wallet()
		_refresh_offers()
		_hud.show_message("Consumível guardado! -%d moedas" % price, true)
		state_changed.emit()


func _use_consumable(slot: int) -> void:
	if not _is_player_alive() or not _bread.is_filled(slot):
		return
	var item := _bread.item_at(slot)
	_bread.take(slot)
	_refresh_slots()
	match item:
		BREAD_OFFER:
			_player.get_node("Stamina").increase_maximum(bread_stamina)
			_slots_hud.play_consumed(slot)
			_slots_hud.show_message("+%d estamina máxima" % int(bread_stamina))
		POTION_OFFER:
			_player.get_node("ConsumableEffects").use_potion(potion_heal, potion_duration)
			_slots_hud.show_message("Regenerando vida")
		TESSERACT_OFFER:
			_player.get_node("ConsumableEffects").use_tesseract(tesseract_duration)
			_slots_hud.show_message("Invulnerável por %d s" % int(tesseract_duration))
	_refresh_offers()
	state_changed.emit()


func _refresh_offers() -> void:
	var bread_cost := _price_of(BREAD_OFFER, bread_price)
	var potion_cost := _price_of(POTION_OFFER, potion_price)
	var tesseract_cost := _price_of(TESSERACT_OFFER, tesseract_price)
	var offers: Array[Dictionary] = [
		{"id": BREAD_OFFER, "name": "Pão", "effect": "+%d estamina máxima" % int(bread_stamina),
			"price": bread_cost, "stock": _stock, "blocked": _offer_blocked(_stock, bread_cost), "icon": BREAD_TEXTURE},
		{"id": POTION_OFFER, "name": "Poção de vida", "effect": "+%d de vida em %d s" % [int(potion_heal), int(potion_duration)],
			"price": potion_cost, "stock": _potion_stock, "blocked": _offer_blocked(_potion_stock, potion_cost), "icon": POTION_TEXTURE},
		{"id": TESSERACT_OFFER, "name": "Tesseract bidimensional", "effect": "Invulnerável por %d s" % int(tesseract_duration),
			"price": tesseract_cost, "stock": _tesseract_stock, "blocked": _offer_blocked(_tesseract_stock, tesseract_cost), "icon": TESSERACT_TEXTURE},
	]
	var boots := _boots()
	if boots != null:
		offers.append({"id": BOOTS_OFFER, "name": boots.display_name, "effect": "Andar sem parar vira corrida. Fica com você.",
			"price": boots_price, "permanent": true, "blocked": _boots_blocked(), "icon": boots.icon})
	_hud.show_offers(offers)


func _offer_blocked(stock: int, price: int) -> String:
	if stock <= 0:
		return "Esgotado"
	if not _bread.has_space():
		return "Sem espaço"
	if coins < price:
		return "Faltam moedas"
	return ""


func _refresh_slots() -> void:
	var items: Array[StringName] = []
	for item: String in _bread.items_to_save():
		items.append(StringName(item))
	_slots_hud.show_items(items)


func _is_player_alive() -> bool:
	return is_instance_valid(_player) and _player.is_inside_tree() and not _player.get_node("Health").dead


func _can_interact() -> bool:
	return is_instance_valid(_stall) and _stall.is_inside_tree() and _is_player_alive() \
		and _player.global_position.distance_to(_stall.global_position) <= interaction_radius


## Picks the same spot for the same layout, so resumed runs keep the stall in place.
func _place_stall(room: GeneratedRoom) -> bool:
	var origin: Vector2 = room.spawn_point.global_position
	var points: PackedVector2Array = room.navigation_points()
	# A candidate's score is how far it is from the preferred distance; lower is better.
	# Points too close to the entrance keep a negative score and are never ranked.
	var scores := PackedFloat64Array()
	scores.resize(points.size())
	scores.fill(-1.0)
	var band: Array[int] = []
	var band_limit := FIRST_SCORE_BAND
	var worst_score := 0.0
	for index in range(points.size()):
		var distance := points[index].distance_to(origin)
		if distance < minimum_spawn_distance:
			continue
		var score := absf(distance - preferred_spawn_distance)
		scores[index] = score
		worst_score = maxf(worst_score, score)
		if score <= band_limit:
			band.append(index)
	var shape := CircleShape2D.new()
	shape.radius = wall_clearance
	var query := PhysicsShapeQueryParameters2D.new()
	query.shape = shape
	query.collision_mask = WORLD_COLLISION_MASK
	var space := room.get_world_2d().direct_space_state
	# Only the best scores are ordered; wider bands are ranked if all of those are unsafe.
	while true:
		# Equal scores keep the room's navigation order.
		band.sort_custom(func(first: int, second: int) -> bool:
			return first < second if scores[first] == scores[second] else scores[first] < scores[second])
		for index in band:
			var point := points[index]
			if not _is_away_from_exits(room, point):
				continue
			query.transform = Transform2D(0.0, point)
			if not space.intersect_shape(query, 1).is_empty():
				continue
			# The fixed destination lets the room reuse one path search for every candidate.
			if room.navigation_path(point, origin).is_empty():
				continue
			_spawn_stall(room, point)
			return true
		if band_limit >= worst_score:
			break
		var previous_limit := band_limit
		band_limit *= 2.0
		band.clear()
		for index in range(scores.size()):
			if scores[index] > previous_limit and scores[index] <= band_limit:
				band.append(index)
	push_warning("RunMerchantService: no safe floor for the merchant in this room.")
	return false


func _spawn_stall(room: GeneratedRoom, point: Vector2) -> void:
	_stall = MERCHANT_STALL_SCENE.instantiate() as MerchantStall
	room.add_child(_stall)
	_stall.global_position = point
	_refresh_offers()
	set_process(true)


func _is_away_from_exits(room: GeneratedRoom, point: Vector2) -> bool:
	for portal: Area2D in room.exit_doors:
		if point.distance_to(portal.global_position) < minimum_exit_distance:
			return false
	return true


func _remove_stall() -> void:
	set_process(false)
	if is_instance_valid(_stall):
		_stall.queue_free()
	_stall = null
	_tap_index = NO_TOUCH
	if _hud != null:
		_hud.set_shop_open(false)
