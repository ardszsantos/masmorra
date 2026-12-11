extends Node

signal reward_claimed(message: String)
signal choices_unlocked
signal offers_cleared

const Reward = preload("res://scripts/gameplay/room_reward.gd")
const GeneratedRoom = preload("res://scripts/gameplay/generated_room.gd")
const Upgrades = preload("res://scripts/upgrades/upgrade_controller.gd")
const MarkerScene = preload("res://scenes/reward_marker.tscn")
const MarkerScript = preload("res://scripts/ui/reward_marker.gd")
const FallbackReward = preload("res://resources/rewards/health.tres")

## Each exit gets a random offer, without repeating upgrades within a room.
@export var reward_pool: Array[Resource] = []
@export_enum("space", "normal", "medieval", "polygons") var active_world: String = "space"
@export var offer_all_worlds: bool = true

var _offers: Dictionary = {}
var _offer_levels: Dictionary = {}
var _available: bool = false
var _claimed: bool = false
## Exits whose sector has been cleared; only these can be claimed by walking down them.
var _unlocked: Dictionary = {}

func prepare_room(room: GeneratedRoom, player: CharacterBody2D, saved_ids: Array = []) -> bool:
	offers_cleared.emit()
	_offers.clear()
	_offer_levels.clear()
	_unlocked.clear()
	_available = false
	_claimed = false
	var options: Array[Reward] = []
	var upgrades := player.get_node("Upgrades") as Upgrades
	var ids: Dictionary = {}
	for resource in reward_pool:
		var reward := resource as Reward
		if reward == null or reward.reward_id.is_empty() or ids.has(reward.reward_id):
			continue
		if not offer_all_worlds and reward.world != "common" and reward.world != active_world:
			continue
		if reward.kind == Reward.Kind.UPGRADE and reward.upgrade_scene == null:
			continue
		if reward.kind == Reward.Kind.UPGRADE and not upgrades.can_equip(reward.reward_id):
			continue
		options.append(reward)
		ids[reward.reward_id] = true
	if room.exit_doors.is_empty():
		push_error("RoomRewards: a sala precisa de pelo menos uma saída.")
		return false
	if options.is_empty():
		# A repeatable existing reward keeps the last gate useful after upgrades are exhausted.
		options.append(FallbackReward as Reward)
	options.shuffle()
	# Keep saved choices in their original exit slots before filling missing legacy offers.
	var selected: Array[Reward] = []
	selected.resize(mini(room.exit_doors.size(), options.size()))
	for index in range(mini(selected.size(), saved_ids.size())):
		for reward: Reward in options:
			if String(reward.reward_id) == String(saved_ids[index]) and not selected.has(reward):
				selected[index] = reward
				break
	for index in range(selected.size()):
		if selected[index] != null:
			continue
		for reward: Reward in options:
			if not selected.has(reward):
				selected[index] = reward
				break
	# One playable exit per distinct offer; never display duplicate choices.
	while room.exit_doors.size() > options.size():
		_remove_exit(room.exit_doors.pop_back())
	for index in range(room.exit_doors.size()):
		var portal: Area2D = room.exit_doors[index]
		var reward: Reward = selected[index]
		_offers[portal] = reward
		_offer_levels[portal] = upgrades.level_of(reward.reward_id) + 1
		var marker := MarkerScene.instantiate() as MarkerScript
		portal.add_child(marker)
		marker.show_reward(reward, upgrades.level_of(reward.reward_id) + 1)
	return true


func _remove_exit(surplus: Area2D) -> void:
	surplus.enabled = false
	surplus.hide()
	surplus.queue_free()


func _is_exit(portal: Area2D) -> bool:
	return _offers.has(portal)


## Opens every offered exit at once.
func unlock_choices() -> void:
	if _claimed:
		return
	for portal: Area2D in _offers.keys():
		if is_instance_valid(portal):
			_unlocked[portal] = true
	_available = true
	choices_unlocked.emit()


## Opens a single exit once its sector is clear.
func unlock_exit(portal: Area2D) -> void:
	if _claimed or not is_instance_valid(portal) or not _is_exit(portal) or _unlocked.has(portal):
		return
	_unlocked[portal] = true
	_available = true
	choices_unlocked.emit()

func offered_ids(room: GeneratedRoom) -> Array[String]:
	var ids: Array[String] = []
	for portal: Area2D in room.exit_doors:
		var reward := _offers.get(portal) as Reward
		ids.append(String(reward.reward_id) if reward != null else "")
	return ids

func guide_offers() -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	if not _available or _claimed:
		return result
	for portal: Area2D in _offers:
		if is_instance_valid(portal) and _unlocked.has(portal):
			result.append({"door": portal, "reward": _offers[portal], "level": _offer_levels[portal]})
	return result


func hide_choices() -> void:
	_available = false
	offers_cleared.emit()


func can_claim(portal: Area2D) -> bool:
	return _available and not _claimed and is_instance_valid(portal) and _is_exit(portal) and _unlocked.has(portal) \
		and portal.enabled and not portal.locked


func claim(portal: Area2D, player: CharacterBody2D) -> bool:
	if not can_claim(portal) or player.get_node("Health").dead:
		return false
	var reward := _offers[portal] as Reward
	var upgrades := player.get_node("Upgrades") as Upgrades
	_claimed = true
	var message := ""
	match reward.kind:
		Reward.Kind.UPGRADE:
			if not upgrades.grant_upgrade(reward):
				_claimed = false
				return false
			message = "%s · Nv. %d" % [reward.display_name, upgrades.level_of(reward.reward_id)]
		Reward.Kind.HEALTH:
			player.get_node("Health").increase_maximum(reward.amount)
			player.get_node("Health").heal(reward.amount)
			message = "+%d vida máxima e vida" % int(reward.amount)
		Reward.Kind.STAMINA:
			player.get_node("Stamina").increase_maximum(reward.amount)
			message = "+%d stamina máxima" % int(reward.amount)
	_available = false
	for door: Area2D in _offers:
		if is_instance_valid(door):
			door.set_locked(true)
	reward_claimed.emit(message)
	offers_cleared.emit()
	return true
