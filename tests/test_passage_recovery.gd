extends SceneTree
## Regressions for a player standing beyond an unlocked gate without a floor change: a missed
## threshold entry, a destination smaller than requested, a dead destination and growth that
## fails beyond the reserved prefix.
## Writes user:// saves, so it only runs when user data is redirected into a sandbox:
## APPDATA and MASMORRA_TEST_SANDBOX must both point at the same disposable folder.

const MAIN = preload("res://scenes/main.tscn")
const HEALTH_REWARD = preload("res://resources/rewards/health.tres")
const SANDBOX_VARIABLE := "MASMORRA_TEST_SANDBOX"
const LAYOUT_SEED := 1
const REQUESTED_PIECES := 8
const SMALL_PIECES := 2
const ENTRY_FRAMES := 600
const IDLE_FRAMES := 120
## A floor where a real destination once grew into a wedge with no way onward.
const WEDGE_SEED := 6
const WEDGE_TARGET := 12


## Real transition with controllable destination size and viability.
class ProbeTransition extends "res://scripts/gameplay/room_transition.gd":
	var undersized: bool = false
	var dead: bool = false
	## Every grown destination is a dead end; only the bare previewed prefix may lead onward.
	var growth_dead: bool = false
	var target_override: int = 0
	var assemblies: int = 0

	func _target_pieces() -> int:
		if target_override > 0:
			return target_override
		return REQUESTED_PIECES if undersized else super()

	func _assemble_off_thread(slice: Dictionary, profile: Dictionary) -> Dictionary:
		assemblies += 1
		var request := profile.duplicate()
		if undersized:
			request.target_pieces = SMALL_PIECES
		var layout: Dictionary = await super(slice, request)
		profile.assembly_usec = request.assembly_usec
		return layout

	func _stage_room(layout: Dictionary, landing: Vector2, profile: Dictionary) -> GeneratedRoom:
		var room: GeneratedRoom = await super(layout, landing, profile)
		var grown := int(layout.get("piece_count", 0)) > PREFIX_PIECES
		if room != null and (dead or (growth_dead and grown)):
			# Skips exit planning, leaving a destination without any way forward.
			room._exits_planned = true
		return room


## Real passages whose destination prefix offers nowhere to walk, so no onward proof can pass.
class UnprovenSource extends RefCounted:
	var assembler: Object

	func slice_pieces() -> Array:
		return assembler.slice_pieces()

	func reserve_continuation(plan: Dictionary, index: int, cells: Dictionary, reserved: Dictionary) -> bool:
		if not assembler.reserve_continuation(plan, index, cells, reserved):
			return false
		var prefix: Dictionary = plan.prefix.duplicate()
		prefix.walkable = {}
		plan.prefix = prefix
		return true


var failures: int = 0
var claims: int = 0
var main: Node
var player: CharacterBody2D
var session: Node
var transition: ProbeTransition
var rewards: Node


func _init() -> void:
	run.call_deferred()


func check(condition: bool, message: String) -> void:
	if not condition:
		failures += 1
		push_error(message)


func run() -> void:
	var sandbox := OS.get_environment(SANDBOX_VARIABLE).replace("\\", "/").trim_suffix("/").to_lower()
	if sandbox.is_empty() or not OS.get_user_data_dir().replace("\\", "/").to_lower().begins_with(sandbox + "/"):
		push_error("Refusing to run: set APPDATA and %s to the same disposable folder." % SANDBOX_VARIABLE)
		quit(2)
		return
	await test_missed_entry()
	await test_smaller_destination()
	await test_dead_destination()
	await test_failed_growth()
	await test_unproven_gates()
	print("Passage recovery tests: ", failures,
		" failures (missed entry, smaller destination, dead destination, failed growth, unproven gates)")
	quit(1 if failures else 0)


func frames(count: int) -> void:
	for _frame in range(count):
		await physics_frame


## single_reward keeps one gate; the full pool keeps every planned gate for geometry checks.
func start_floor(layout_seed: int = LAYOUT_SEED, target: int = 0, single_reward: bool = true) -> bool:
	main = MAIN.instantiate()
	var node := main.get_node("RoomTransition")
	var exported := {}
	for property: String in ["room_scene", "pieces_folder", "rooms", "player", "stroke_pad", "stroke_gesture"]:
		exported[property] = node.get(property)
	node.set_script(ProbeTransition)
	for property: String in exported:
		node.set(property, exported[property])
	root.add_child(main)
	player = main.get_node("Player")
	session = main.get_node("GameSession")
	transition = node as ProbeTransition
	rewards = main.get_node("RoomRewards")
	if single_reward:
		var pool: Array[Resource] = [HEALTH_REWARD]
		rewards.reward_pool = pool
	transition.target_override = target
	claims = 0
	rewards.reward_claimed.connect(func(_message: String) -> void: claims += 1)
	main.get_node("EnemySpawner").enemy_spawned.connect(
		func(enemy: Node) -> void: enemy.process_mode = Node.PROCESS_MODE_DISABLED)
	seed(layout_seed)
	transition._assembler.rng.seed = layout_seed
	main.get_node("CharacterSelection").select_character(&"Nerd")
	check(main.get_node("RunCheckpoint").start_new_run(), "A new run must start")
	for _frame in range(ENTRY_FRAMES):
		if session.room_number == 1 and not transition._transitioning:
			await frames(3)
			return true
		await physics_frame
	check(false, "The opening floor was not entered")
	return false


func finish_floor() -> void:
	main.free()
	await frames(2)


func unlock(portal: Area2D) -> void:
	rewards.unlock_exit(portal)
	portal.set_locked(false)


## Deepest preview floor cell with clearance, well past both the gate and the entry seam.
func beyond_cell(portal: Area2D) -> Vector2i:
	var plan: Dictionary = portal.preview.plan
	var mouth: Vector2i = plan.opening.mouth
	var best := mouth
	for cell: Vector2i in plan.floor:
		if plan.route.has(cell) or cell.distance_squared_to(mouth) <= best.distance_squared_to(mouth):
			continue
		var clear := true
		for y in range(-1, 2):
			for x in range(-1, 2):
				clear = clear and plan.floor.has(cell + Vector2i(x, y))
		if clear:
			best = cell
	check(best != mouth, "The preview must have open floor beyond the gate")
	return best


func place_player(world_point: Vector2) -> void:
	var offset: Vector2 = (player.get_node("Collision") as Node2D).global_position - player.global_position
	player.global_position = world_point - offset
	player.velocity = Vector2.ZERO
	player.reset_physics_interpolation()


func wait_for_floor(number: int) -> void:
	for _frame in range(ENTRY_FRAMES):
		if session.room_number == number and not transition._transitioning:
			return
		await physics_frame


func check_crossed_once(standing: Vector2, label: String, floor_number: int = 2) -> void:
	await wait_for_floor(floor_number)
	await frames(IDLE_FRAMES)
	check(session.room_number == floor_number and not transition._transitioning, label + ": the floor must advance once")
	check(claims == floor_number - 1, label + ": each reward must be claimed exactly once, got %d" % claims)
	check(player.global_position.distance_to(standing) < 0.5, label + ": the player must not be moved")


func test_missed_entry() -> void:
	if not await start_floor():
		return
	var portal: Area2D = transition.active_room.exit_doors[0]
	portal.monitoring = false
	place_player(transition.active_room.cell_world(beyond_cell(portal)))
	var standing := player.global_position
	await frames(IDLE_FRAMES)
	check(portal.locked and transition.assemblies == 0 and claims == 0, "A locked sector must stay closed")
	for other: Area2D in transition.active_room.exit_doors:
		check(other.locked, "Recovery must not unlock any sector")
	unlock(portal)
	await check_crossed_once(standing, "Missed entry")
	await finish_floor()


func test_smaller_destination() -> void:
	if not await start_floor():
		return
	transition.undersized = true
	var portal: Area2D = transition.active_room.exit_doors[0]
	unlock(portal)
	place_player(transition.active_room.cell_world(beyond_cell(portal)))
	var standing := player.global_position
	transition._on_travel_requested(player, portal)
	await check_crossed_once(standing, "Smaller destination")
	check(int(transition.current_layout.get("piece_count", REQUESTED_PIECES)) < REQUESTED_PIECES,
		"The accepted destination must be the smaller one")
	check(not transition.active_room.exit_doors.is_empty(), "The accepted destination must have an exit")
	await finish_floor()


func test_dead_destination() -> void:
	if not await start_floor():
		return
	transition.dead = true
	var portal: Area2D = transition.active_room.exit_doors[0]
	portal.monitoring = false
	var home := (player.get_node("Collision") as Node2D).global_position
	var beyond: Vector2 = transition.active_room.cell_world(beyond_cell(portal))
	# Every growth attempt, then the bare prefix.
	var attempts: int = transition.MAX_BUILD_ATTEMPTS + 1
	unlock(portal)
	for visit in range(1, 3):
		place_player(beyond)
		for _frame in range(ENTRY_FRAMES):
			if transition.assemblies >= attempts * visit and not transition._transitioning:
				break
			await physics_frame
		await frames(IDLE_FRAMES)
		check(transition.assemblies == attempts * visit,
			"Each visit must try once: visit %d, assemblies %d" % [visit, transition.assemblies])
		check(session.room_number == 1 and claims == 0 and transition._pending_crossing.is_empty(),
			"A dead destination must be rejected without a reward")
		check(transition.rooms.get_child_count() == 1, "Rejected destinations must be discarded")
		place_player(home)
		await frames(3)
	transition.dead = false
	place_player(beyond)
	var standing := player.global_position
	await check_crossed_once(standing, "Return after rejection")
	await finish_floor()


func cross(portal: Area2D, label: String, floor_number: int) -> void:
	unlock(portal)
	place_player(transition.active_room.cell_world(beyond_cell(portal)))
	var standing := player.global_position
	transition._on_travel_requested(player, portal)
	await check_crossed_once(standing, label, floor_number)
	check(int(transition.current_layout.get("piece_count", 0)) == transition.PREFIX_PIECES,
		label + ": the destination must be the previewed prefix")
	check(not transition.active_room.exit_doors.is_empty(), label + ": the destination must offer a gate")


## A floor whose passages all fail the onward proof offers none of them.
func test_unproven_gates() -> void:
	if not await start_floor(WEDGE_SEED, WEDGE_TARGET, false):
		return
	var source := UnprovenSource.new()
	source.assembler = transition._assembler
	for proven: bool in [true, false]:
		var room: Node2D = transition._build_room(transition.current_layout)
		room.slice_source = transition._assembler if proven else source
		room.prepare_exits(transition.spawner.minimum_player_distance, transition.spawner.minimum_door_distance)
		check(room.exit_doors.is_empty() != proven,
			"Only proven passages may become gates (proven source: %s)" % proven)
		transition._discard_room(room)
	await finish_floor()


## Growth beyond the reserved prefix fails on every attempt, on the floor where a cleared gate
## once opened onto a dead end (WEDGE_SEED, WEDGE_TARGET). Every offered gate must still cross
## onto its bare prefix, which must offer a gate that crosses again.
func test_failed_growth() -> void:
	if not await start_floor(WEDGE_SEED, WEDGE_TARGET, false):
		return
	var gates: int = transition.active_room.exit_doors.size()
	check(gates > 1, "The wedge floor must offer several gates, got %d" % gates)
	await finish_floor()
	# A growth attempt that itself fails returns the bare prefix early; otherwise the last
	# attempt is the bare-prefix fallback.
	var per_crossing: int = transition.MAX_BUILD_ATTEMPTS + 1
	var fallbacks := 0
	for index in range(gates):
		if not await start_floor(WEDGE_SEED, WEDGE_TARGET, false):
			return
		check(transition.active_room.exit_doors.size() == gates, "The floor must be reproduced")
		transition.growth_dead = true
		var label := "Failed growth, gate %d" % (index + 1)
		await cross(transition.active_room.exit_doors[index], label, 2)
		check(transition.assemblies <= per_crossing, label + ": got %d assemblies" % transition.assemblies)
		if transition.assemblies == per_crossing:
			fallbacks += 1
		if index == 0:
			var before: int = transition.assemblies
			await cross(transition.active_room.exit_doors[0], label + " onward", 3)
			check(transition.assemblies - before <= per_crossing, label + " onward: too many assemblies")
		await finish_floor()
	check(fallbacks > 0, "At least one crossing must have used the bare-prefix fallback")
