extends "res://tests/test_passage_recovery.gd"
## The set square never stays behind on a floor the player has left; aborted or rejected
## crossings leave its flight alone.
## Writes user:// saves, so it only runs when user data is redirected into a sandbox:
## APPDATA and MASMORRA_TEST_SANDBOX must both point at the same disposable folder.

const SquareProjectile = preload("res://scripts/abilities/set_square_projectile.gd")
const FLIGHT_FRAMES := 600
const COLLAPSE_FRAMES := 900


func run() -> void:
	var sandbox := OS.get_environment(SANDBOX_VARIABLE).replace("\\", "/").trim_suffix("/").to_lower()
	if sandbox.is_empty() or not OS.get_user_data_dir().replace("\\", "/").to_lower().begins_with(sandbox + "/"):
		push_error("Refusing to run: set APPDATA and %s to the same disposable folder." % SANDBOX_VARIABLE)
		quit(2)
		return
	for phase: String in ["outbound", "returning", "stranded"]:
		await test_crossing(phase)
	await test_aborted_crossing()
	await test_rejected_destination()
	print("Set square transition tests: ", failures,
		" failures (outbound, returning, stranded, aborted crossing, rejected destination)")
	quit(1 if failures else 0)


func squares() -> Array[Node]:
	var found: Array[Node] = []
	for node: Node in main.find_children("*", "CharacterBody2D", true, false):
		if node is SquareProjectile:
			found.append(node)
	return found


func ability() -> Node:
	for node: Node in player.get_node("Abilities").get_children():
		if node.ability_id == &"set_square":
			return node
	return null


func throw_square(label: String) -> SquareProjectile:
	player.get_node("Stamina").current = player.get_node("Stamina").maximum
	player.get_node("Abilities").request_action(&"set_square", Vector2.LEFT)
	var found := squares()
	check(found.size() == 1 and ability().active, label + ": exactly one set square must be in flight, got %d" % found.size())
	return found[0] as SquareProjectile if not found.is_empty() else null


func wait_for_catch(label: String) -> void:
	for _frame in range(FLIGHT_FRAMES):
		if squares().is_empty():
			break
		await physics_frame
	check(squares().is_empty() and not ability().active, label + ": the set square must be caught")


## Stages a destination while holding back the commit, so a throw can be made on the old side.
func stage_crossing(portal: Area2D) -> void:
	unlock(portal)
	transition.set_process(false)
	transition._on_travel_requested(player, portal)
	for _frame in range(ENTRY_FRAMES):
		if not transition._pending_crossing.is_empty():
			return
		await physics_frame
	check(false, "The destination was not staged")


func test_crossing(phase: String) -> void:
	if not await start_floor():
		return
	var previous: Node2D = transition.active_room
	var portal: Area2D = previous.exit_doors[0]
	var beyond: Vector2 = previous.cell_world(beyond_cell(portal))
	await stage_crossing(portal)
	var thrown := throw_square(phase)
	if thrown == null:
		await finish_floor()
		return
	await frames(5)
	if phase == "returning":
		for _frame in range(FLIGHT_FRAMES):
			if thrown._returning:
				break
			await physics_frame
	elif phase == "stranded":
		thrown.process_mode = Node.PROCESS_MODE_DISABLED
		await frames(IDLE_FRAMES)
	check(is_instance_valid(thrown) and ability().active, phase + ": staging alone must not cancel the throw")
	if phase == "returning":
		check(is_instance_valid(thrown) and thrown._returning, phase + ": the throw must be on its way back")
	var catches: Array[int] = [0]
	if is_instance_valid(thrown):
		thrown.tree_exiting.connect(func() -> void: catches[0] += 1)
	place_player(beyond)
	var standing := player.global_position
	transition.set_process(true)
	await check_crossed_once(standing, phase)
	for _frame in range(COLLAPSE_FRAMES):
		if not is_instance_valid(previous):
			break
		await physics_frame
	check(not is_instance_valid(previous), phase + ": the former floor must be removed")
	check(not is_instance_valid(thrown) and catches[0] == 1, phase + ": the old throw must be removed once")
	check(squares().is_empty() and not ability().active, phase + ": the set square must be back in hand")
	for attempt in range(1, 3):
		var label := "%s, new floor throw %d" % [phase, attempt]
		throw_square(label)
		await wait_for_catch(label)
	await finish_floor()


func test_aborted_crossing() -> void:
	if not await start_floor():
		return
	var portal: Area2D = transition.active_room.exit_doors[0]
	var home := (player.get_node("Collision") as Node2D).global_position
	var beyond: Vector2 = transition.active_room.cell_world(beyond_cell(portal))
	unlock(transition.active_room.exit_doors[0])
	var thrown := throw_square("Unlock")
	await frames(3)
	check(is_instance_valid(thrown), "Unlocking a gate must not cancel the throw")
	await wait_for_catch("Unlock")
	place_player(beyond)
	await stage_crossing(portal)
	place_player(home)
	thrown = throw_square("Aborted crossing")
	transition.set_process(true)
	await frames(3)
	check(transition._pending_crossing.is_empty() and session.room_number == 1, "Walking back must abort the crossing")
	check(is_instance_valid(thrown) and ability().active, "An aborted crossing must not cancel the throw")
	await wait_for_catch("Aborted crossing")
	await finish_floor()


func test_rejected_destination() -> void:
	if not await start_floor():
		return
	transition.dead = true
	var portal: Area2D = transition.active_room.exit_doors[0]
	portal.monitoring = false
	unlock(portal)
	place_player(transition.active_room.cell_world(beyond_cell(portal)))
	var thrown := throw_square("Rejected destination")
	thrown.process_mode = Node.PROCESS_MODE_DISABLED
	transition._on_travel_requested(player, portal)
	var attempts: int = transition.MAX_BUILD_ATTEMPTS + 1
	for _frame in range(ENTRY_FRAMES):
		if transition.assemblies >= attempts and not transition._transitioning:
			break
		await physics_frame
	check(session.room_number == 1 and not transition._transitioning, "The destination must be rejected")
	check(is_instance_valid(thrown) and ability().active, "A rejected destination must not cancel the throw")
	await finish_floor()
