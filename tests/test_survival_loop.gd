extends SceneTree
## End-to-end run loop on the real main scene: sector unlocks, walking through real passages
## with the player's own physics, single rewards and
## coins, floor cleanup, checkpoint resume and death. The player is never repositioned.
## Writes user:// saves, so it only runs when user data is redirected into a sandbox:
## APPDATA and MASMORRA_TEST_SANDBOX must both point at the same disposable folder.

const MAIN = preload("res://scenes/main.tscn")
const HEALTH_REWARD = preload("res://resources/rewards/health.tres")
const STAMINA_REWARD = preload("res://resources/rewards/stamina.tres")
const REWARD_BUBBLE = preload("res://scripts/ui/reward_bubble.gd")

const SANDBOX_VARIABLE := "MASMORRA_TEST_SANDBOX"
const MAX_SEEDS := 30
const ENTRY_FRAMES := 120
const CLEANUP_FRAMES := 300
const WAYPOINT_FRAMES := 120
const HOLD_FRAMES := 900
const MAX_STALLED_FRAMES := 5
const ARRIVAL_TOLERANCE := 1.0
const POSITION_TOLERANCE := 0.5
const TEST_BREAD_PRICE := 1

var failures: int = 0
var claims: int = 0
var main: Node
var player: CharacterBody2D
var session: Node
var transition: Node
var spawner: Node
var rewards: Node
var checkpoint: Node
var enemies: Node
var rooms: Node
var collapsing_room: Node2D
var collapse_visible_start := -1
var collapse_visible_progress := false


func _init() -> void:
	run.call_deferred()


func check(condition: bool, message: String) -> void:
	if not condition:
		failures += 1
		push_error(message)


func run() -> void:
	if not is_sandboxed():
		push_error("Refusing to run: set APPDATA and %s to the same disposable folder (user data is %s)." % [
			SANDBOX_VARIABLE, OS.get_user_data_dir()])
		quit(2)
		return
	if await start_two_sector_run():
		await play_run()
	if is_instance_valid(main):
		main.free()
	print("Survival loop tests: ", failures, " failures (sectors, passages, rewards, coins, cleanup, resume, death)")
	quit(1 if failures else 0)


func is_sandboxed() -> bool:
	var sandbox := OS.get_environment(SANDBOX_VARIABLE).replace("\\", "/").trim_suffix("/").to_lower()
	return not sandbox.is_empty() and OS.get_user_data_dir().replace("\\", "/").to_lower().begins_with(sandbox + "/")


func load_main() -> void:
	main = MAIN.instantiate()
	root.add_child(main)
	player = main.get_node("Player")
	session = main.get_node("GameSession")
	transition = main.get_node("RoomTransition")
	spawner = main.get_node("EnemySpawner")
	rewards = main.get_node("RoomRewards")
	checkpoint = main.get_node("RunCheckpoint")
	enemies = main.get_node("Enemies")
	rooms = main.get_node("Rooms")
	# Only stat rewards: no upgrade may kill enemies on its own. Distinct ids keep every exit.
	var pool: Array[Resource] = [HEALTH_REWARD, STAMINA_REWARD]
	for index in range(3):
		for base: Resource in [HEALTH_REWARD, STAMINA_REWARD]:
			var copy: Resource = base.duplicate()
			copy.reward_id = "%s_%d" % [copy.reward_id, index]
			pool.append(copy)
	rewards.reward_pool = pool
	session.merchant.bread_price = TEST_BREAD_PRICE
	claims = 0
	rewards.reward_claimed.connect(func(_message: String) -> void: claims += 1)
	# Frozen enemies neither move, hit nor block; damage and defeat signals still work.
	spawner.enemy_spawned.connect(func(enemy: Node) -> void: enemy.process_mode = Node.PROCESS_MODE_DISABLED)


func frames(count: int) -> void:
	for _frame in range(count):
		await physics_frame
		observe_collapse()


func observe_collapse() -> void:
	if not is_instance_valid(collapsing_room) or not is_instance_valid(collapsing_room.streamer):
		return
	for collapse: Dictionary in transition._collapsing:
		if collapse.room != collapsing_room:
			continue
		var visible: int = collapsing_room.streamer.revealed_floor().size() + collapsing_room.streamer.revealed_walls().size()
		if collapse_visible_start < 0:
			collapse_visible_start = visible
		elif visible > 0 and visible < collapse_visible_start:
			collapse_visible_progress = true


func check_no_bubbles(node: Node) -> void:
	check(node.get_script() != REWARD_BUBBLE, "Reward bubbles must not appear")
	for child: Node in node.get_children():
		check_no_bubbles(child)


func wait_for_room(number: int) -> bool:
	for _frame in range(ENTRY_FRAMES):
		if session.room_number == number and not transition._transitioning:
			# Empty sectors report deferred, after the room is wired.
			await frames(3)
			return true
		await physics_frame
	check(false, "Floor %d was not entered" % number)
	return false


## Every opening floor must offer several exits. Retries layout seeds until two start locked
## with a quota and the one cleared first is a passage.
func start_two_sector_run() -> bool:
	for layout_seed in range(1, MAX_SEEDS + 1):
		load_main()
		seed(layout_seed)
		transition._assembler.rng.seed = layout_seed
		main.get_node("CharacterSelection").select_character(&"Nerd")
		check(enemies.get_child_count() == 0 and not spawner.active, "Lobby must have no encounter")
		check(checkpoint.start_new_run(), "A new run must start")
		if not await wait_for_room(1):
			return false
		check(transition.active_room.exit_doors.size() >= 2, "The opening floor must offer several exits, seed %d" % layout_seed)
		var remaining: Array[int] = spawner.sector_remaining()
		var positions: Array[PackedVector2Array] = transition.active_room.sector_spawn_positions(
			spawner.minimum_player_distance, spawner.minimum_door_distance)
		var offers: Array[String] = rewards.offered_ids(transition.active_room)
		check(positions.size() == remaining.size() and offers.size() == transition.active_room.exit_doors.size(),
			"Every exit must have a sector and an offer")
		var distinct := {}
		for index in range(transition.active_room.exit_doors.size()):
			var door: Area2D = transition.active_room.exit_doors[index]
			check(door.is_passage() and door.find_child("*Stair*", true, false) == null, "Every exit must be an ordinary passage")
			var owner: int = transition.active_room.exit_sector(index)
			check(door.locked and remaining[owner] > 0 and not positions[owner].is_empty(),
				"Every exit must start closed with an assigned nonempty encounter")
			check(not offers[index].is_empty() and not distinct.has(offers[index]), "Every exit must offer a distinct real reward")
			distinct[offers[index]] = true
		var locked := locked_sectors()
		if locked.size() >= 2 and transition.active_room.exit_doors[locked[0]].is_passage():
			print("Survival loop layout seed: ", layout_seed)
			return true
		main.free()
		await frames(2)
	check(false, "No seed produced a first floor with two locked sectors and a passage")
	return false


func locked_sectors() -> Array[int]:
	var result: Array[int] = []
	var remaining: Array[int] = spawner.sector_remaining()
	for index in range(transition.active_room.sector_count()):
		if transition.active_room.exit_doors[index].locked and remaining[index] > 0:
			result.append(index)
	# Passages are the ordinary exit, so they are cleared and crossed first.
	var exits: Array = transition.active_room.exit_doors
	result.sort_custom(func(a: int, b: int) -> bool:
		return a < b if exits[a].is_passage() == exits[b].is_passage() else exits[a].is_passage())
	return result


## Floor of the active room or of one of its passage previews.
func is_floor(room: Node2D, cell: Vector2i) -> bool:
	if room.floor_layer.get_cell_source_id(cell) != -1:
		return true
	for portal: Area2D in room.exit_doors:
		if portal.is_passage() and is_instance_valid(portal.preview) and portal.preview.plan.floor.has(cell):
			return true
	return false


## Defeats one sector's quota, hitting every enemy twice to expose duplicate payments.
func clear_sector(sector: int) -> int:
	var kills := 0
	for _frame in range(CLEANUP_FRAMES):
		if spawner.sector_remaining()[sector] <= 0:
			break
		for enemy: Node in enemies.get_children():
			if spawner._enemy_sector.get(enemy.get_instance_id(), -1) == sector:
				enemy.take_damage(10000.0)
				enemy.take_damage(10000.0)
				kills += 1
		spawner.spawn_enemy()
		await physics_frame
	check(spawner.sector_remaining()[sector] == 0, "Sector %d quota must be defeatable" % sector)
	return kills


func collision_offset() -> Vector2:
	return (player.get_node("Collision") as Node2D).global_position - player.global_position


## Player position that puts the collision circle on the centre of a floor cell.
func stand_point(cell: Vector2i) -> Vector2:
	var floor_layer: TileMapLayer = transition.active_room.floor_layer
	return floor_layer.to_global(floor_layer.map_to_local(cell)) - collision_offset()


## Search with the real player body. Returns reached cell -> previous cell.
func reachable_cells() -> Dictionary:
	var room: Node2D = transition.active_room
	var start: Vector2i = room.cell_at(player.global_position + collision_offset())
	var parents := {start: start}
	var queue: Array[Vector2i] = [start]
	var cursor := 0
	while cursor < queue.size():
		var cell := queue[cursor]
		cursor += 1
		var from := player.global_position if cell == start else stand_point(cell)
		for direction: Vector2i in [Vector2i.UP, Vector2i.RIGHT, Vector2i.DOWN, Vector2i.LEFT]:
			var next := cell + direction
			if parents.has(next) or not is_floor(room, next):
				continue
			if player.test_move(Transform2D(0.0, from), stand_point(next) - from):
				continue
			parents[next] = cell
			queue.append(next)
	return parents


func path_to(parents: Dictionary, goal: Vector2i) -> PackedVector2Array:
	var path := PackedVector2Array()
	if not parents.has(goal):
		return path
	var cell := goal
	while parents[cell] != cell:
		path.append(stand_point(cell))
		cell = parents[cell]
	path.reverse()
	return path


## Steers through the player's own physics until the path ends or the floor changes.
func walk(path: PackedVector2Array) -> void:
	var floor_number: int = session.room_number
	var health_maximum: float = player.get_node("Health").maximum
	var stamina_maximum: float = player.get_node("Stamina").maximum
	var claimed := claims
	var tick := 1.0 / Engine.physics_ticks_per_second
	var previous := player.global_position
	for point: Vector2 in path:
		var arrived := false
		for _frame in range(WAYPOINT_FRAMES):
			await physics_frame
			observe_collapse()
			check(player.global_position.distance_to(previous) <= player.speed * tick + 1.0,
				"The player must never be repositioned: %s -> %s" % [previous, player.global_position])
			previous = player.global_position
			if session.room_number != floor_number:
				player.set_movement_direction(Vector2.ZERO)
				return
			if not transition._transitioning:
				check(claims == claimed and player.get_node("Health").maximum == health_maximum
					and player.get_node("Stamina").maximum == stamina_maximum, "No reward may arrive before crossing")
			if player.global_position.distance_to(point) <= ARRIVAL_TOLERANCE:
				arrived = true
				break
			player.set_movement_direction(((point - player.global_position) / (player.speed * tick)).limit_length(1.0))
		if not arrived:
			check(false, "Player stuck at %s heading to %s" % [player.global_position, point])
			break
	player.set_movement_direction(Vector2.ZERO)


## Crosses an unlocked exit on foot and verifies everything the crossing must change, exactly once.
func cross(sector: int) -> bool:
	var room: Node2D = transition.active_room
	var portal: Area2D = room.exit_doors[sector]
	var passage: bool = portal.is_passage()
	check(passage, "Crossing must use an ordinary passage")
	if not passage:
		return false
	var floor_number: int = session.room_number
	var landing: Vector2 = portal.landing_global()
	var reward: Resource = rewards._offers[portal]
	var health: Node = player.get_node("Health")
	var stamina: Node = player.get_node("Stamina")
	var health_maximum: float = health.maximum
	var stamina_maximum: float = stamina.maximum
	var claimed := claims
	var coins: int = session.merchant.coins
	var score: int = session.score
	var old_enemies: Array = enemies.get_children()
	var old_exits: Array = room.exit_doors.duplicate()
	collapsing_room = room
	collapse_visible_start = -1
	collapse_visible_progress = false
	var art: Dictionary = portal.preview.floor_art() if passage else {}
	var art_points := {}
	for cell: Vector2i in art:
		art_points[cell] = room.cell_world(cell)
	var route: Dictionary = portal.preview.plan.route if passage else {}
	var persistent := PackedVector2Array()
	if passage:
		for cell: Vector2i in portal.preview.plan.floor:
			if not route.has(cell):
				persistent.append(room.cell_world(cell))
	var parents := reachable_cells()
	check(parents.has(room.cell_at(landing)), "The unlocked exit must be reachable on foot, floor %d" % floor_number)
	if not parents.has(room.cell_at(landing)):
		return false
	var seam: Array = []
	if passage:
		await walk(path_to(parents, room.cell_at(portal.global_position)))
		check(session.room_number == floor_number and claims == claimed, "Approaching a gate must not cross it")
	var previewed := preview_points(room, portal)
	check(not previewed.is_empty(), "The chosen exit must show floor beyond before crossing")
	seam = await hold_through(portal, floor_number)
	if not await wait_for_number(floor_number + 1):
		return false
	var next: Node2D = transition.active_room
	check(next != room and next.spawn_point.global_position.distance_to(landing) <= POSITION_TOLERANCE,
		"The next floor must be anchored on the chosen landing")
	if passage and transition._transitioning:
		seam = transition._handoff.get("seam", seam)
		await walk_past_seam(seam)
	for _frame in range(ENTRY_FRAMES):
		if not transition._transitioning:
			break
		await physics_frame
	check(not transition._transitioning, "Walking on must complete the crossing")
	for _frame in range(CLEANUP_FRAMES):
		if collapse_visible_progress or not is_instance_valid(room):
			break
		await physics_frame
		observe_collapse()
	check(collapse_visible_start > 0 and collapse_visible_progress,
		"The revealed previous room must visibly collapse progressively")
	check_no_bubbles(main)
	for cell: Vector2i in seam:
		check(next.floor_layer.get_cell_source_id(cell) == -1, "The way back must seal behind the player: %s" % cell)
	var is_health: bool = reward.kind == HEALTH_REWARD.kind
	check(claims == claimed + 1, "Crossing must claim exactly one reward")
	check(health.maximum == health_maximum + (reward.amount if is_health else 0.0)
		and stamina.maximum == stamina_maximum + (0.0 if is_health else reward.amount),
		"Only the chosen exit's reward must be applied")
	check(session.merchant.coins == coins and session.score == score, "Leaving mobs behind must not pay or score")
	for enemy: Variant in old_enemies:
		check(not is_instance_valid(enemy) or enemy.get_parent() != enemies, "Old mobs must leave the encounter")
	for door: Variant in old_exits:
		check(not is_instance_valid(door) or (not door.enabled and not next.exit_doors.has(door)),
			"Unchosen exits must be retired with the old floor")
	if passage:
		check_previewed_floor(next, persistent)
		var changed := 0
		for cell: Vector2i in art:
			if not route.has(cell):
				var target: Vector2i = next.cell_at(art_points[cell])
				if next.floor_layer.get_cell_atlas_coords(target) != art[cell][1]:
					changed += 1
		check(changed == 0, "Previewed floor art must not change on crossing: %d cells" % changed)
	else:
		check_previewed_floor(next, previewed)
	for _frame in range(CLEANUP_FRAMES):
		if not is_instance_valid(room) and rooms.get_child_count() == 1:
			break
		await physics_frame
	check(not is_instance_valid(room) and rooms.get_child_count() == 1, "Only the new floor may remain")
	for enemy: Variant in old_enemies:
		check(not is_instance_valid(enemy), "Remaining mobs must be freed with their floor")
	for door: Variant in old_exits:
		check(not is_instance_valid(door), "Unchosen previews must be freed with their exits")
	check(claims == claimed + 1, "A reward must never be claimed twice")
	return true


## Waits for the floor number only: a passage stays in progress until its seam is behind.
func wait_for_number(number: int) -> bool:
	for _frame in range(ENTRY_FRAMES):
		if session.room_number == number:
			await frames(3)
			return true
		await physics_frame
	check(false, "Floor %d was not entered" % number)
	return false


## Holds the passage direction until the next floor is live and a wall (the bend) is ahead.
## Returns the seam cells observed while the crossing was in progress.
func hold_through(portal: Area2D, floor_number: int) -> Array:
	var direction := Vector2(portal.preview.plan.opening.direction)
	var room: Node2D = transition.active_room
	var plan: Dictionary = portal.preview.plan
	var last_floor: Vector2i = plan.landing
	while plan.floor.has(last_floor + Vector2i(direction)):
		last_floor += Vector2i(direction)
	var bend_center: Vector2 = room.cell_world(last_floor)
	var tile: float = room.cell_world(last_floor + Vector2i(direction)).distance_to(bend_center)
	var step: float = player.speed / Engine.physics_ticks_per_second
	var previous := player.global_position
	var seam: Array = []
	var stalled := 0
	var bend := false
	player.set_movement_direction(direction)
	for _frame in range(HOLD_FRAMES):
		await physics_frame
		observe_collapse()
		var moved := player.global_position - previous
		previous = player.global_position
		check(moved.length() <= step + 1.0, "The player must never be repositioned: moved %s" % moved)
		if not transition._handoff.is_empty():
			seam = transition._handoff.seam.duplicate()
		var blocked := player.test_move(player.global_transform, direction * step)
		stalled = stalled + 1 if not blocked and moved.dot(direction) < step * 0.5 else 0
		if stalled > MAX_STALLED_FRAMES:
			check(false, "Held movement must stay continuous, stalled at %s" % player.global_position)
			break
		if blocked and session.room_number > floor_number:
			bend = true
			break
	player.set_movement_direction(Vector2.ZERO)
	check(bend, "Holding the direction must reach the next floor and stop only at its wall")
	var short := (bend_center - (player.global_position + collision_offset())).dot(direction)
	check(short <= tile * 0.5, "The first blocking wall must not precede the previewed bend: %f px short" % short)
	return seam


func walk_past_seam(seam: Array) -> void:
	var room: Node2D = transition.active_room
	var parents := reachable_cells()
	for cell: Vector2i in parents:
		var clear: bool = room._walkable_cells.has(cell)
		for seam_cell: Vector2i in seam:
			clear = clear and absi(cell.x - seam_cell.x) + absi(cell.y - seam_cell.y) >= transition.PASS_CELLS
		if clear:
			await walk(path_to(parents, cell))
			return
	check(false, "The new floor must offer a walkable way past the seam")


## Every previewed floor cell must be real floor, in place, on the floor entered.
func check_previewed_floor(room: Node2D, points: PackedVector2Array) -> void:
	var floor_layer: TileMapLayer = room.floor_layer
	var missing := PackedVector2Array()
	for point: Vector2 in points:
		var cell: Vector2i = room.cell_at(point)
		if floor_layer.get_cell_source_id(cell) == -1 \
				or floor_layer.to_global(floor_layer.map_to_local(cell)).distance_to(point) > POSITION_TOLERANCE:
			missing.append(point)
	check(missing.is_empty(), "Previewed floor must persist in the chosen floor: %d of %d cells differ, first %s" % [
		missing.size(), points.size(), missing.slice(0, 3)])


## World centers of the revealed passage floor.
func preview_points(room: Node2D, portal: Area2D) -> PackedVector2Array:
	var points := PackedVector2Array()
	for cell: Vector2i in portal.preview.streamer.revealed_floor():
		points.append(room.cell_world(cell))
	return points


## Sorted preview geometry of each exit, indexed like the room's exits. Passages use their whole
## planned floor, which does not depend on how far the player has revealed it.
func preview_snapshot(room: Node2D) -> Array[PackedVector2Array]:
	var snapshot: Array[PackedVector2Array] = []
	for portal: Area2D in room.exit_doors:
		var points := PackedVector2Array()
		if portal.is_passage():
			for cell: Vector2i in portal.preview.plan.floor:
				points.append(room.cell_world(cell))
		points.sort()
		snapshot.append(points)
	return snapshot


## Clears one sector and checks that only its exit opens and every kill pays once.
func unlock_one_sector() -> int:
	var locked := locked_sectors()
	check(not locked.is_empty(), "A fresh floor must have a locked sector")
	if locked.is_empty():
		return -1
	var sector: int = locked[0]
	var room: Node2D = transition.active_room
	var portal: Area2D = room.exit_doors[sector]
	check(not rewards.can_claim(portal), "A locked exit must not be claimable")
	var locked_paths := reachable_cells()
	check(not locked_paths.has(room.cell_at(portal.landing_global())), "A locked exit must block the player")
	var mouth: Vector2i = room.cell_at(portal.global_position)
	check(locked_paths.has(mouth), "A locked exit must be approachable on foot")
	if portal.is_passage():
		await walk(path_to(locked_paths, mouth))
		room.reveal_around(player.global_position)
		var shown: Dictionary = portal.preview.streamer.revealed_floor()
		for origin: Vector2i in portal.preview.origins:
			check(shown.has(origin), "The start of a locked passage must be visible")
	var locks: Array[bool] = []
	for door: Area2D in room.exit_doors:
		locks.append(door.locked)
	var coins: int = session.merchant.coins
	var claimed := claims
	var completed: int = session.completed_rooms
	var first_unlock: bool = session.unlocked_exits.is_empty()
	var kills := await clear_sector(sector)
	await frames(3)
	for index in range(room.exit_doors.size()):
		# Round-robin spawning cannot clear another sector: its enemies were never damaged.
		check(room.exit_doors[index].locked == (false if room.exit_sector(index) == sector else locks[index]),
			"Only the cleared sector's exits may open")
	check(rewards.can_claim(portal) and claims == claimed, "Clearing offers the reward without granting it")
	check_no_bubbles(main)
	check(kills > 0 and session.merchant.coins == coins + kills * session.merchant.coins_per_kill,
		"Every kill must pay exactly once")
	check(session.completed_rooms == completed + (1 if first_unlock else 0)
		and session.completed_rooms == session.room_number, "Only the first sector unlock may count the floor")
	return sector


func read_state() -> Dictionary:
	var config := ConfigFile.new()
	check(config.load(checkpoint.SAVE_PATH) == OK, "The run must be saved")
	return config.get_value("run", "state", {})


func stall() -> Node2D:
	return session.merchant._stall


func buy_bread() -> void:
	var merchant: Node = session.merchant
	check(is_instance_valid(stall()), "The second floor must have the merchant")
	if not is_instance_valid(stall()):
		return
	var health: Node = player.get_node("Health")
	health.current = health.maximum - 60.0
	health.changed.emit(health.current, health.maximum)
	var coins: int = merchant.coins
	var hurt: float = health.current
	check(player.global_position.distance_to(stall().global_position) > merchant.interaction_radius,
		"The entry must be outside the shop")
	merchant._hud.purchase_requested.emit(&"bread")
	check(merchant.coins == coins and not merchant._bread.is_filled(0), "A distant purchase must be rejected")
	var parents := reachable_cells()
	var path := PackedVector2Array()
	for cell: Vector2i in parents:
		if stand_point(cell).distance_to(stall().global_position) <= merchant.interaction_radius - 8.0:
			path = path_to(parents, cell)
			break
	check(not path.is_empty(), "The merchant must be reachable on foot")
	await walk(path)
	merchant._hud.purchase_requested.emit(&"bread")
	check(merchant.coins == coins - TEST_BREAD_PRICE and merchant._stock == merchant.bread_stock - 1,
		"One purchase must charge once and use one bread")
	check(health.current == hurt and merchant._bread.is_filled(0), "Bought bread must be stored, not eaten")
	merchant._slots_hud.use_requested.emit(0)
	check(is_equal_approx(health.current, hurt + merchant.bread_heal) and not merchant._bread.is_filled(0),
		"Eating must heal once and empty the slot")
	# A second bread stays in its slot so resume has carried bread to restore.
	merchant._hud.purchase_requested.emit(&"bread")
	check(merchant._bread.is_filled(0), "The freed slot must accept another bread")
	await frames(2)
	var saved: Dictionary = read_state()
	check(saved.get("merchant", {}) == merchant.save_state() and saved.get("health_current", 0.0) == health.current,
		"A payment must be saved immediately")


func resume() -> bool:
	checkpoint.save_checkpoint()
	var room: Node2D = transition.active_room
	var origin: Vector2 = room.position
	var entry: Vector2 = room.spawn_point.global_position
	var position := player.global_position
	var offers: Array[String] = rewards.offered_ids(room)
	var door_positions := PackedVector2Array()
	for portal: Area2D in room.exit_doors:
		door_positions.append(portal.global_position)
	var unlocked: Array = session.unlocked_exits.duplicate()
	unlocked.sort()
	var remaining: Array[int] = spawner.sector_remaining()
	var totals: Array[Vector2i] = []
	for index in range(remaining.size()):
		totals.append(spawner.sector_progress(index))
	var economy: Dictionary = session.merchant.save_state()
	var stall_position: Vector2 = stall().global_position if is_instance_valid(stall()) else Vector2.INF
	var floor_number: int = session.room_number
	var completed: int = session.completed_rooms
	var score: int = session.score
	var health: float = player.get_node("Health").current
	var maximum: float = player.get_node("Health").maximum
	var layout_id: String = room.layout_id
	room.reveal_around(position)
	var previews := preview_snapshot(room)
	main.free()
	await frames(3)
	load_main()
	check(checkpoint.has_checkpoint() and checkpoint.continue_run(), "The saved run must continue")
	if not await wait_for_room(floor_number):
		return false
	room = transition.active_room
	check(room.layout_id == layout_id and room.position.distance_to(origin) <= POSITION_TOLERANCE
		and room.spawn_point.global_position.distance_to(entry) <= POSITION_TOLERANCE,
		"The floor must resume at the same world anchor")
	check(player.global_position.distance_to(position) <= POSITION_TOLERANCE, "The player must resume in place")
	check(rewards.offered_ids(room) == offers, "Offers must be identical: %s -> %s" % [offers, rewards.offered_ids(room)])
	check(room.exit_doors.size() == door_positions.size(), "Exit count must resume")
	for index in range(mini(room.exit_doors.size(), door_positions.size())):
		check(room.exit_doors[index].global_position.distance_to(door_positions[index]) <= POSITION_TOLERANCE,
			"Exit %d must resume at its original position" % index)
	var restored: Array = session.unlocked_exits.duplicate()
	restored.sort()
	check(restored == unlocked, "Unlocked exits must resume: %s -> %s" % [unlocked, restored])
	for index in range(room.exit_doors.size()):
		check(room.exit_doors[index].locked == not unlocked.has(room.exit_sector(index)), "Exit %d lock must resume" % index)
	check(spawner.sector_remaining() == remaining,
		"Sector quotas must resume: %s -> %s" % [remaining, spawner.sector_remaining()])
	for index in range(totals.size()):
		check(spawner.sector_progress(index) == totals[index], "Sector %d remaining and total must resume" % index)
	check(session.merchant.save_state() == economy, "Coins, stock, bread and schedule must resume without a second payment")
	check(is_instance_valid(stall()) and stall().global_position.distance_to(stall_position) <= POSITION_TOLERANCE,
		"The merchant must resume in place")
	check(session.completed_rooms == completed,
		"Resume must not recount the floor: %d -> %d" % [completed, session.completed_rooms])
	check(session.score == score and claims == 0, "Resume must not score or grant rewards")
	check(player.get_node("Health").current == health and player.get_node("Health").maximum == maximum,
		"Health must resume")
	room.reveal_around(position)
	var resumed := preview_snapshot(room)
	check(resumed.size() == previews.size(), "Every exit preview must resume")
	for index in range(mini(resumed.size(), previews.size())):
		var same := not previews[index].is_empty() and resumed[index].size() == previews[index].size()
		for point_index in range(previews[index].size() if same else 0):
			same = same and resumed[index][point_index].distance_to(previews[index][point_index]) <= POSITION_TOLERANCE
		check(same, "Exit %d must preview the same floor after resume at %s (%d -> %d cells)" % [
			index, position, previews[index].size(), resumed[index].size()])
	return true


func play_run() -> void:
	check_floor_quota(1)
	var sector := await unlock_one_sector()
	if sector < 0:
		return
	var second := await unlock_one_sector()
	if second < 0:
		return
	check(not transition.active_room.exit_doors[sector].locked and not transition.active_room.exit_doors[second].locked
		and rewards.can_claim(transition.active_room.exit_doors[sector])
		and rewards.can_claim(transition.active_room.exit_doors[second]) and claims == 0,
		"Two fully cleared sectors must remain open without paying before crossing")
	if not await cross(sector):
		return
	check_floor_quota(2)
	sector = await unlock_one_sector()
	if sector < 0:
		return
	await buy_bread()
	if not await resume():
		return
	if not session.unlocked_exits.has(sector) or not await cross(sector):
		return
	# Death must clear the save and stop the loop.
	var floor_number: int = session.room_number
	var claimed := claims
	var health: Node = player.get_node("Health")
	health._invulnerability = 0.0
	player.take_damage(100000.0)
	spawner.encounter_cleared.emit()
	for portal: Area2D in transition.active_room.exit_doors:
		portal.body_entered.emit(player)
	await frames(5)
	check(session.ended and transition.stopped and not spawner.active, "Death must stop encounters and crossings")
	check(session.room_number == floor_number and claims == claimed and health.current == 0.0,
		"Death must not advance or reward")
	check(not checkpoint.has_checkpoint(), "Death must clear the saved run")


func check_floor_quota(floor_number: int) -> void:
	var room: Node2D = transition.active_room
	var sectors: Array[PackedVector2Array] = room.sector_spawn_positions(
		spawner.minimum_player_distance, spawner.minimum_door_distance)
	var populated := 0
	for positions: PackedVector2Array in sectors:
		if not positions.is_empty():
			populated += 1
	var expected: int = maxi(session.arena_enemy_count(floor_number), populated)
	check(spawner.total_count == expected, "Floor %d quota must be %d, got %d" % [
		floor_number, expected, spawner.total_count])
