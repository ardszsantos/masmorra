extends SceneTree
## Behavioral tests for the run merchant service. Never loads main.tscn, so no save is touched.

const Service = preload("res://scripts/gameplay/run_merchant_service.gd")
const HealthScript = preload("res://scripts/gameplay/health.gd")
const SpawnerScript = preload("res://scripts/gameplay/enemy_spawner.gd")
const Stall = preload("res://scripts/gameplay/merchant_stall.gd")
const ROOM = preload("res://scenes/generated_room.tscn")
const ENEMY = preload("res://scenes/enemy.tscn")
const TOLERANCE := 0.5

## Stands in for the stroke pad: counts the touches no HUD consumed.
class TouchProbe extends Node:
	var received: int = 0

	func _unhandled_input(event: InputEvent) -> void:
		if event is InputEventScreenTouch:
			received += 1


var failures: int = 0
var changes: int = 0


func _init() -> void:
	run.call_deferred()


func check(condition: bool, message: String) -> void:
	if not condition:
		failures += 1
		push_error(message)


func run() -> void:
	await test_kill_income()
	await test_schedule_and_placement()
	await test_unsafe_rooms()
	await test_purchase_rules()
	await test_proximity_and_touch()
	await test_resume()
	print("Run merchant tests: ", failures, " failures (kills, placement, purchases, proximity, resume)")
	quit(1 if failures else 0)


func make_player() -> CharacterBody2D:
	var player := CharacterBody2D.new()
	player.name = "Player"
	var health: Node = HealthScript.new()
	health.name = "Health"
	player.add_child(health)
	return player


func make_service() -> Node:
	var service: Node = Service.new()
	root.add_child(service)
	service.state_changed.connect(func() -> void: changes += 1)
	return service


## Rectangular room with a wall border and an optional full-height dividing wall.
func make_layout(width: int, height: int, spawn: Vector2i, exit: Vector2i, divider: int = -1) -> Dictionary:
	var rows: Array[String] = []
	var cells := {}
	for y in range(height):
		var row := ""
		for x in range(width):
			if x == 0 or y == 0 or x == width - 1 or y == height - 1 or x == divider:
				row += "2"
			else:
				row += "1"
				cells[Vector2i(x, y)] = true
		rows.append(row)
	return {"id": "merchant_test", "name": "Merchant test", "width": width, "height": height,
		"rows": rows, "_walkable_cells": cells, "_floor_cells": cells, "_spawn_cell": spawn,
		"exits": [[exit.x, exit.y]]}


func open_layout() -> Dictionary:
	return make_layout(20, 16, Vector2i(3, 8), Vector2i(17, 2))


func make_room(layout: Dictionary) -> Node2D:
	var room: Node2D = ROOM.instantiate()
	root.add_child(room)
	check(room.build_from_layout(layout), "Test layout must build")
	await physics_frame
	await physics_frame
	return room


## Live stalls are matched by script because a replacement may receive a generated node name.
func stalls_in(room: Node2D) -> Array[Node2D]:
	var stalls: Array[Node2D] = []
	for child: Node in room.get_children():
		if child.get_script() == Stall and not child.is_queued_for_deletion():
			stalls.append(child as Node2D)
	return stalls


func stall_of(room: Node2D) -> Node2D:
	var stalls := stalls_in(room)
	return null if stalls.is_empty() else stalls[0]


func test_kill_income() -> void:
	var player := make_player()
	root.add_child(player)
	var container := Node2D.new()
	container.name = "Enemies"
	root.add_child(container)
	var spawner: Node = SpawnerScript.new()
	var timer := Timer.new()
	timer.name = "SpawnTimer"
	spawner.add_child(timer)
	root.add_child(spawner)
	var service := make_service()
	var room: Node2D = await make_room(open_layout())
	service.begin_room(room, player, 1)
	var enemies: Array[Node] = []
	for index in range(3):
		var enemy: Node = ENEMY.instantiate()
		container.add_child(enemy)
		enemy.set_physics_process(false)
		enemy.get_node("MeleeAttack").set_physics_process(false)
		service.track_enemy(enemy)
		service.track_enemy(enemy)
		enemies.append(enemy)
	changes = 0
	enemies[0].take_damage(1.0)
	check(service.coins == 0, "Non-lethal damage must not pay")
	enemies[0].take_damage(1000.0)
	enemies[0].take_damage(1000.0)
	check(service.coins == 1 and changes == 1, "A real kill must pay exactly once, even if tracked twice")
	# The real room cleanup path removes the survivors without killing them.
	spawner.reset_encounter()
	check(container.get_child_count() == 0, "Spawner reset must despawn survivors")
	await process_frame
	await process_frame
	check(not is_instance_valid(enemies[1]) and not is_instance_valid(enemies[2]), "Despawned enemies must be freed")
	check(service.coins == 1 and changes == 1, "Room despawn must not pay")
	var late: Node = ENEMY.instantiate()
	container.add_child(late)
	late.set_physics_process(false)
	late.get_node("MeleeAttack").set_physics_process(false)
	service.track_enemy(late)
	player.get_node("Health").take_damage(1000.0)
	late.take_damage(1000.0)
	check(service.coins == 1, "Kills after player death must not pay")
	for node: Node in [service, room, spawner, container, player]:
		node.free()


func test_schedule_and_placement() -> void:
	var player := make_player()
	root.add_child(player)
	var service := make_service()
	var first_position := Vector2.INF
	for index in range(1, 6):
		var room: Node2D = await make_room(open_layout())
		service.begin_room(room, player, index)
		var stall := stall_of(room)
		check((stall != null) == (index == 2 or index == 5), "Merchant must appear only in rooms 2 and 5, room %d" % index)
		if stall != null:
			check_safe_spot(service, room, stall)
			check(service.save_state().stock == service.bread_stock, "Each visit must start fully stocked")
			if index == 2:
				first_position = stall.global_position
				service.begin_room(room, player, index)
				await process_frame
				check(stalls_in(room).size() == 1, "Repeated begin_room must keep a single stall")
				check(stall_of(room) != null and stall_of(room).global_position.is_equal_approx(first_position), "Repeated begin_room must keep the spot")
			else:
				check(stall.global_position.is_equal_approx(first_position), "The same layout must give the same spot")
		room.free()
	service.free()
	player.free()


func check_safe_spot(service: Node, room: Node2D, stall: Node2D) -> void:
	var point := stall.global_position
	var spawn: Vector2 = room.spawn_point.global_position
	check(point.distance_to(spawn) >= service.minimum_spawn_distance, "Stall must leave the entrance clear")
	for portal: Area2D in room.exit_doors:
		check(point.distance_to(portal.global_position) >= service.minimum_exit_distance, "Stall must leave exits clear")
	# Reading back a child's global position goes through the scaled room transform,
	# so it can differ from the source cell center by float rounding.
	var on_cell := false
	for cell_center: Vector2 in room.navigation_points():
		if cell_center.is_equal_approx(point):
			on_cell = true
			break
	check(on_cell, "Stall must stand on a walkable cell")
	check(not room.navigation_path(point, spawn).is_empty(), "Stall must be reachable from the entrance")
	check(stall.find_children("*", "CollisionObject2D", true, false).is_empty(), "Stall must not add collision")
	var walls: TileMapLayer = room.wall_layer
	var half := Vector2(walls.tile_set.tile_size) * 0.5
	for cell: Vector2i in walls.get_used_cells():
		var center := walls.map_to_local(cell)
		var local := walls.to_local(point)
		var closest := local.clamp(center - half, center + half)
		check(walls.to_global(closest).distance_to(point) >= service.wall_clearance - TOLERANCE, "Stall must keep wall clearance")


func test_unsafe_rooms() -> void:
	var player := make_player()
	root.add_child(player)
	var service := make_service()
	var tiny: Node2D = await make_room(make_layout(5, 5, Vector2i(2, 2), Vector2i(3, 1)))
	changes = 0
	service.begin_room(tiny, player, 2)
	check(stall_of(tiny) == null and changes == 0, "A room without safe floor must not receive a stall")
	tiny.free()
	var next: Node2D = await make_room(open_layout())
	service.begin_room(next, player, 3)
	check(stall_of(next) != null, "A postponed merchant must appear in the next safe room")
	next.free()
	service.restore_state({})
	# The preferred distance points into a sealed area that the player cannot reach.
	service.preferred_spawn_distance = 600.0
	var divided: Node2D = await make_room(make_layout(30, 14, Vector2i(2, 7), Vector2i(1, 1), 10))
	service.begin_room(divided, player, 2)
	var stall := stall_of(divided)
	check(stall != null, "The reachable side must still receive the merchant")
	if stall != null:
		var divider_x: float = divided.floor_layer.to_global(divided.floor_layer.map_to_local(Vector2i(10, 7))).x
		check(stall.global_position.x < divider_x, "Stall must never be placed in an unreachable area")
		check_safe_spot(service, divided, stall)
	divided.free()
	service.free()
	player.free()


func test_purchase_rules() -> void:
	var player := make_player()
	root.add_child(player)
	var health: Node = player.get_node("Health")
	var service := make_service()
	var room: Node2D = await make_room(open_layout())
	service.begin_room(room, player, 2)
	var stall := stall_of(room)
	check(stall != null, "Purchase setup requires a stall")
	if stall != null:
		var hud: Node = service._hud
		var price: int = service.bread_price
		var state: Dictionary = service.save_state()
		state.coins = price * 3
		service.restore_state(state)
		service.begin_room(room, player, 2)
		await process_frame
		stall = stall_of(room)
		player.global_position = stall.global_position
		var slots: Node = service._slots_hud
		var empty: Array[bool] = [false, false]
		var first: Array[bool] = [true, false]
		var second: Array[bool] = [false, true]
		var both: Array[bool] = [true, true]
		changes = 0
		service.coins = price - 1
		hud.purchase_requested.emit(&"bread")
		check(service.coins == price - 1 and service.save_state().stock == 2 and service.save_state().bread_slots == empty and changes == 0, "Insufficient funds must change nothing")
		service.coins = price * 3
		hud.purchase_requested.emit(&"bread")
		check(service.coins == price * 2 and service.save_state().stock == 1 and service.save_state().bread_slots == first and health.current == 100.0 and changes == 1, "A full health purchase must charge once and store the bread")
		slots.use_requested.emit(0)
		check(service.save_state().bread_slots == first and health.current == 100.0 and changes == 1, "Full health must not waste bread")
		check(not slots._bites[0].visible, "Rejected bread must not play the consumption effect")
		hud.purchase_requested.emit(&"bread")
		check(service.coins == price and service.save_state().stock == 0 and service.save_state().bread_slots == both and changes == 2, "The second bread must fill the second slot")
		hud.purchase_requested.emit(&"bread")
		check(service.coins == price and service.save_state().stock == 0 and changes == 2, "Sold out stall must change nothing")
		state = service.save_state()
		state.stock = 1
		service.restore_state(state)
		service.begin_room(room, player, 2)
		await process_frame
		changes = 0
		hud.purchase_requested.emit(&"bread")
		check(service.coins == price and service.save_state().stock == 1 and service.save_state().bread_slots == both and changes == 0, "Full slots must not charge")
		health.current = 50.0
		slots.use_requested.emit(0)
		check(health.current == 80.0 and service.save_state().bread_slots == second and service.coins == price and changes == 1, "Eating must heal once and empty only that slot")
		check(slots._bites[0].visible and not slots._bites[1].visible, "Only the eaten slot must play the consumption effect")
		slots.use_requested.emit(0)
		check(health.current == 80.0 and changes == 1, "An empty slot must do nothing")
		slots.use_requested.emit(1)
		check(health.current == 100.0 and service.save_state().bread_slots == empty and changes == 2, "Healing must clamp to the maximum")
		state = service.save_state()
		state.bread_slots = first
		service.restore_state(state)
		service.begin_room(room, player, 2)
		await process_frame
		state = service.save_state()
		state.stock = 1
		service.restore_state(state)
		service.begin_room(room, player, 2)
		await process_frame
		health.take_damage(1000.0)
		changes = 0
		hud.purchase_requested.emit(&"bread")
		check(service.coins == price and service.save_state().stock == 1 and health.current == 0.0 and changes == 0, "A dead player must not buy")
		service._slots_hud.use_requested.emit(0)
		check(service.save_state().bread_slots == [true, false] and health.current == 0.0 and changes == 0, "A dead player must not eat")
	room.free()
	service.free()
	player.free()


func send_touch(hud: Node, index: int, position: Vector2, pressed: bool, canceled: bool = false) -> void:
	var event := InputEventScreenTouch.new()
	event.index = index
	event.position = position
	event.pressed = pressed
	event.canceled = canceled
	hud._input(event)


func push_touch(index: int, position: Vector2, pressed: bool, canceled: bool = false) -> void:
	var event := InputEventScreenTouch.new()
	event.index = index
	event.position = position
	event.pressed = pressed
	event.canceled = canceled
	root.push_input(event, true)
	await process_frame


func test_proximity_and_touch() -> void:
	var player := make_player()
	root.add_child(player)
	var health: Node = player.get_node("Health")
	var service := make_service()
	service.restore_state({"coins": 20})
	var room: Node2D = await make_room(open_layout())
	service.begin_room(room, player, 2)
	var stall := stall_of(room)
	check(stall != null, "Proximity setup requires a stall")
	if stall != null:
		var hud: Node = service._hud
		health.current = 50.0
		player.global_position = stall.global_position + Vector2(service.interaction_radius + 5.0, 0.0)
		await process_frame
		await process_frame
		check(not hud._panel.visible, "Panel must stay closed out of range")
		hud.purchase_requested.emit(&"bread")
		check(service.coins == 20 and service.save_state().bread_slots == [false, false], "Out of range requests must be rejected")
		player.global_position = stall.global_position + Vector2(service.interaction_radius - 5.0, 0.0)
		await process_frame
		await process_frame
		await process_frame
		check(not hud._panel.visible, "Panel must wait for a tap on the merchant")
		var on_merchant: Vector2 = stall.get_global_transform_with_canvas().origin
		send_touch(service, 4, on_merchant, true)
		send_touch(service, 4, on_merchant, false)
		check(hud._panel.visible, "Tapping the merchant in range must open the panel")
		await process_frame
		var button: Button = hud._buy_buttons[&"bread"]
		var inside: Vector2 = button.get_global_transform_with_canvas() * (button.size * 0.5)
		var outside: Vector2 = button.get_global_transform_with_canvas() * Vector2(-50.0, -200.0)
		send_touch(hud, 1, inside, true)
		send_touch(hud, 1, outside, false)
		check(service.coins == 20, "Release outside the button must cancel")
		send_touch(hud, 1, inside, true)
		send_touch(hud, 1, inside, false, true)
		check(service.coins == 20, "A canceled touch must not buy")
		send_touch(hud, 1, inside, true)
		send_touch(hud, 2, inside, true)
		send_touch(hud, 2, inside, false)
		check(service.coins == 20, "Only the finger that owns the button may buy")
		send_touch(hud, 1, inside, false)
		send_touch(hud, 1, inside, false)
		check(service.coins == 20 - service.bread_price and service.save_state().stock == 1, "A second-finger tap must buy exactly once")
		player.global_position = stall.global_position + Vector2(service.interaction_radius + 5.0, 0.0)
		await process_frame
		await process_frame
		check(not hud._panel.visible, "Panel must close after leaving")
		# Eating works away from the stall, with its own finger, through real viewport input.
		var slot: Control = service._slots_hud._slots[0]
		var on_slot: Vector2 = slot.get_global_transform_with_canvas() * (slot.size * 0.5)
		var empty_slot: Control = service._slots_hud._slots[1]
		var on_empty: Vector2 = empty_slot.get_global_transform_with_canvas() * (empty_slot.size * 0.5)
		var probe := TouchProbe.new()
		root.add_child(probe)
		await push_touch(3, on_empty, true)
		await push_touch(3, on_empty, false)
		check(probe.received == 2, "An empty slot must let touches through")
		probe.received = 0
		var icon: Control = service._slots_hud._icons[0]
		await push_touch(3, on_slot, true)
		check(icon.scale.x < 1.0, "Finger down must press the bread")
		service._slots_hud.hide()
		check(icon.scale == Vector2.ONE and service._slots_hud._touches.is_empty(), "Hiding must drop the press")
		service._slots_hud.show()
		await push_touch(3, on_slot, false)
		check(health.current == 50.0, "A touch dropped by hiding must not eat")
		probe.received = 0
		await push_touch(3, on_slot, true)
		await push_touch(3, on_slot + Vector2(-200.0, 0.0), false)
		check(health.current == 50.0, "Release outside the slot must cancel")
		await push_touch(3, on_slot, true)
		await push_touch(3, on_slot, false, true)
		check(health.current == 50.0, "A canceled touch must not eat")
		await push_touch(1, on_slot, true)
		await push_touch(2, on_slot, true)
		await push_touch(1, on_slot, false)
		await push_touch(2, on_slot, false)
		check(health.current == 80.0 and service.save_state().bread_slots == [false, false], "Two fingers must eat one bread once")
		check(service._slots_hud._bites[0].visible, "Eating by touch must play the consumption effect")
		service.restore_state({"bread_slots": [true, false]})
		check(icon.visible and icon.scale == Vector2.ONE and not service._slots_hud._bites[0].visible, "New slot contents must replace the effect")
		service.restore_state({})
		check(not service._slots_hud._bites[0].visible, "Reset must not play the consumption effect")
		check(probe.received == 0, "Slot touches must not leak to gestures")
		probe.free()
	room.free()
	await process_frame
	check(not service._hud._panel.visible, "Freeing the room must leave the shop closed")
	service.free()
	player.free()


func test_resume() -> void:
	var player := make_player()
	root.add_child(player)
	player.get_node("Health").current = 40.0
	var service := make_service()
	service.restore_state({"coins": 15})
	var room: Node2D = await make_room(open_layout())
	service.begin_room(room, player, 2)
	var stall := stall_of(room)
	check(stall != null, "Resume setup requires a stall")
	if stall != null:
		var position := stall.global_position
		player.global_position = position
		service._hud.purchase_requested.emit(&"bread")
		var saved: Dictionary = service.save_state().duplicate(true)
		check(saved.coins == 15 - service.bread_price and saved.stock == 1, "Saved state must include the purchase")
		# Round-trip through the same file format as the run checkpoint, in memory.
		var config := ConfigFile.new()
		config.set_value("run", "merchant", saved)
		var reloaded := ConfigFile.new()
		check(reloaded.parse(config.encode_to_text()) == OK, "Merchant state must serialize")
		service.free()
		room.free()
		service = make_service()
		service.restore_state(reloaded.get_value("run", "merchant", {}))
		room = await make_room(open_layout())
		changes = 0
		service.begin_room(room, player, 2)
		check(service.save_state() == saved and changes == 0, "Resume must not change wallet, stock, bread or schedule")
		check(saved.bread_slots == [true, false], "Carried bread must be saved")
		var legacy := saved.duplicate()
		legacy.erase("bread_slots")
		service.restore_state(legacy)
		check(service.save_state().bread_slots == [false, false] and service.coins == saved.coins, "Older saves must load with empty slots")
		service.restore_state(saved)
		service.begin_room(room, player, 2)
		await process_frame
		check(stall_of(room) != null and stall_of(room).global_position.is_equal_approx(position), "Resume must restore the stall in place")
		room.free()
		room = await make_room(open_layout())
		service.begin_room(room, player, 3)
		check(stall_of(room) == null and service.coins == saved.coins, "The next room keeps the wallet without an early visit")
		service.restore_state({})
		check(service.coins == 0 and service.save_state().values() == [0, 0, 0, 0, [false, false]], "Empty data must reset the run economy")
	room.free()
	service.free()
	player.free()
