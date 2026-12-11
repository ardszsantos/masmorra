extends SceneTree
## End-to-end checks for a remote second door sharing its primary's sector: gates, rewards,
## minimap and HUD grouping, checkpoint restore, traversal and reward shortage.
## Writes user:// saves, so it only runs when user data is redirected into a sandbox:
## APPDATA and MASMORRA_TEST_SANDBOX must both point at the same disposable folder.
## Set MASMORRA_CAPTURE to a PNG path (non-headless) to save the minimap with both gates.

const MAIN = preload("res://scenes/main.tscn")
const SANDBOX_VARIABLE := "MASMORRA_TEST_SANDBOX"
const CAPTURE_VARIABLE := "MASMORRA_CAPTURE"
## Seeds are scanned in order; the first whose entered floor keeps a second door is used.
const SCAN_SEEDS := 40
const ENTRY_FRAMES := 900
const IDLE_FRAMES := 60
## Raised so the shared sector owes several enemies and a partial clear can be observed.
const FIRST_ARENA_ENEMIES := 12

var failures: int = 0
var checks: int = 0
var claims: int = 0
var main: Node
var player: CharacterBody2D
var session: Node
var transition: Node
var rewards: Node
var spawner: Node
var checkpoint: Node


func _init() -> void:
	run.call_deferred()


func check(condition: bool, message: String) -> void:
	checks += 1
	if not condition:
		failures += 1
		push_error(message)


func run() -> void:
	var sandbox := OS.get_environment(SANDBOX_VARIABLE).replace("\\", "/").trim_suffix("/").to_lower()
	if sandbox.is_empty() or not OS.get_user_data_dir().replace("\\", "/").to_lower().begins_with(sandbox + "/"):
		push_error("Refusing to run: set APPDATA and %s to the same disposable folder." % SANDBOX_VARIABLE)
		quit(2)
		return
	var layout_seed := await find_seed()
	check(layout_seed > 0, "No scanned seed keeps a second rewarded door")
	if layout_seed > 0:
		print("Using seed %d" % layout_seed)
		await test_clear_restore_and_cross(layout_seed)
		await test_offer_shortage(layout_seed)
	print("Shared sector door tests: %d check(s), %d failure(s)" % [checks, failures])
	quit(1 if failures else 0)


func frames(count: int) -> void:
	for _frame in range(count):
		await physics_frame


func load_main(pool_size: int = -1) -> void:
	main = MAIN.instantiate()
	root.add_child(main)
	player = main.get_node("Player")
	session = main.get_node("GameSession")
	transition = main.get_node("RoomTransition")
	rewards = main.get_node("RoomRewards")
	spawner = main.get_node("EnemySpawner")
	checkpoint = main.get_node("RunCheckpoint")
	session.initial_enemies = FIRST_ARENA_ENEMIES
	if pool_size >= 0:
		rewards.reward_pool = rewards.reward_pool.slice(0, pool_size)
	claims = 0
	rewards.reward_claimed.connect(func(_message: String) -> void: claims += 1)
	# Enemies stay parked so only the test decides when they die.
	spawner.enemy_spawned.connect(
		func(enemy: Node) -> void: enemy.process_mode = Node.PROCESS_MODE_DISABLED)


func wait_for_floor(number: int) -> bool:
	for _frame in range(ENTRY_FRAMES):
		if session.room_number == number and not transition._transitioning:
			await frames(3)
			return true
		await physics_frame
	check(false, "Floor %d was not entered" % number)
	return false


func start_floor(layout_seed: int, pool_size: int = -1) -> bool:
	load_main(pool_size)
	seed(layout_seed)
	transition._assembler.rng.seed = layout_seed
	main.get_node("CharacterSelection").select_character(&"Nerd")
	check(checkpoint.start_new_run(), "A new run must start")
	return await wait_for_floor(1)


func finish_floor() -> void:
	main.free()
	await frames(2)


## Index of the retained second door, or -1.
func second_index() -> int:
	var room: Node2D = transition.active_room
	return room.sector_count() if room.exit_doors.size() > room.sector_count() else -1


func find_seed() -> int:
	for layout_seed in range(1, SCAN_SEEDS + 1):
		if not await start_floor(layout_seed):
			return -1
		var found := second_index() >= 0
		await finish_floor()
		if found:
			return layout_seed
	return -1


func sector_enemies(sector: int) -> Array[Node]:
	var result: Array[Node] = []
	for id: int in spawner._enemy_sector:
		if spawner._enemy_sector[id] == sector and spawner._living.has(id):
			result.append(spawner._living[id])
	return result


## Kills through Health so defeated, spawner and session signals run as in play.
func kill(enemy: Node) -> void:
	var health: Node = enemy.get_node("Health")
	health._invulnerability = 0.0
	health._damage_blocks.clear()
	check(health.take_damage(1000000.0), "The enemy must accept lethal damage")


## Kills the sector down to keep enemies owed.
func thin_sector(sector: int, keep: int) -> void:
	for _frame in range(ENTRY_FRAMES):
		if spawner.sector_progress(sector).x <= keep:
			return
		for enemy: Node in sector_enemies(sector):
			if spawner.sector_progress(sector).x <= keep:
				break
			kill(enemy)
		await physics_frame
		if sector_enemies(sector).is_empty():
			spawner.spawn_enemy()
	check(false, "Sector %d could not be thinned to %d" % [sector, keep])


func check_gates(sector: int, open: bool, label: String) -> void:
	var room: Node2D = transition.active_room
	var paired := 0
	for index in range(room.exit_doors.size()):
		var portal: Area2D = room.exit_doors[index]
		if room.exit_sector(index) != sector:
			check(portal.locked and not rewards.can_claim(portal), label + ": another sector's gate must stay closed")
			continue
		paired += 1
		check(portal.is_passage() and portal.enabled, label + ": both shared gates must be real passages")
		check(portal.locked != open, label + ": gate %d lock state" % index)
		check(rewards.can_claim(portal) == open, label + ": gate %d claim state" % index)
	check(paired == 2, label + ": the sector must own two gates, got %d" % paired)
	var guided := 0
	for offer: Dictionary in rewards.guide_offers():
		if room.exit_sector(room.exit_doors.find(offer.door)) == sector:
			guided += 1
	check(guided == (2 if open else 0), label + ": guided offers, got %d" % guided)


func place_player(world_point: Vector2) -> void:
	var offset: Vector2 = (player.get_node("Collision") as Node2D).global_position - player.global_position
	player.global_position = world_point - offset
	player.velocity = Vector2.ZERO
	player.reset_physics_interpolation()


func check_grouping(sector: int, second: int) -> void:
	var room: Node2D = transition.active_room
	var minimap: Control = main.find_child("*inimap*", true, false)
	var home := player.global_position
	var labels: Array[String] = []
	for index: int in [sector, second]:
		var source: Vector2i = room._passage_plans[index].get("source", Vector2i.ZERO)
		var world: Vector2 = room.cell_world(source)
		check(room.sector_index_at(world) == sector, "Gate %d approach must lie in sector %d" % [index, sector])
		place_player(world)
		minimap._refresh_remaining = 0.0
		minimap._process(0.0)
		labels.append(main.get_node("HUD/StatusHud/Stats/EncounterLabel").text)
	check(labels[0] == labels[1] and labels[0].begins_with("Setor %d " % (sector + 1)),
		"Both gates must show one HUD group, got %s" % [labels])
	print("HUD at both gates: %s" % [labels])
	place_player(home)


func capture(second: int) -> void:
	var path := OS.get_environment(CAPTURE_VARIABLE)
	if path.is_empty() or DisplayServer.get_name() == "headless":
		return
	var room: Node2D = transition.active_room
	var streamer: Object = room.streamer
	for index: int in [0, second]:
		place_player(room.cell_world(room._passage_plans[index].source))
		await frames(20)
	var every: Array[Vector2i] = []
	for cell: Vector2i in room._floor_cells:
		every.append(cell)
	streamer.reveal_from(every)
	await frames(30)
	await RenderingServer.frame_post_draw
	check(root.get_texture().get_image().save_png(path) == OK, "The capture must be saved")
	print("Capture: %s viewport=%s" % [path, root.size])


func saved_state() -> Dictionary:
	var config := ConfigFile.new()
	check(config.load(checkpoint.SAVE_PATH) == OK, "The checkpoint must load")
	return config.get_value("run", "state", {})


## Saves, rebuilds main and continues from the disposable checkpoint.
func restore() -> bool:
	var number: int = session.room_number
	checkpoint.save_checkpoint()
	await finish_floor()
	load_main()
	check(checkpoint.has_checkpoint(), "A checkpoint must exist")
	check(checkpoint.continue_run(), "The run must continue")
	return await wait_for_floor(number)


func test_clear_restore_and_cross(layout_seed: int) -> void:
	if not await start_floor(layout_seed):
		return
	var room: Node2D = transition.active_room
	var second := second_index()
	var sector: int = room.exit_sector(second)
	var ids: Array[String] = rewards.offered_ids(room)
	var count: int = room.exit_doors.size()
	print("Doors %d, sectors %d, shared sector %d, offers %s" % [count, room.sector_count(), sector, ids])
	check(second >= 0 and sector >= 0 and sector < room.sector_count(), "A shared second door must be retained")
	check(ids[sector] != ids[second] and not ids[sector].is_empty() and not ids[second].is_empty(),
		"The two gates must offer distinct rewards")
	var unique := {}
	for id: String in ids:
		unique[id] = true
	check(unique.size() == ids.size(), "No offer may repeat on a floor")
	check(spawner.sector_remaining().size() == room.sector_count(), "Quotas follow sectors, not doors")
	await capture(second)
	check_grouping(sector, second)
	check_gates(sector, false, "Entry")
	check(spawner.sector_progress(sector).y > 1, "The shared sector must owe several enemies")
	await thin_sector(sector, 1)
	check(spawner.sector_progress(sector).x == 1, "One shared enemy must remain")
	check_gates(sector, false, "One enemy left")
	check(session.completed_rooms == 0 and session.unlocked_exits.is_empty(), "Nothing counts before the clear")

	# Locked state survives a restore.
	var total: int = spawner.sector_progress(sector).y
	print("Shared quota %d, remaining %d" % [total, spawner.sector_progress(sector).x])
	var score: int = session.score
	if not await restore():
		return
	check(rewards.offered_ids(transition.active_room) == ids, "Locked restore must keep offers per gate")
	check(spawner.sector_progress(sector) == Vector2i(1, total), "Locked restore must keep shared progress")
	check(session.score == score and session.completed_rooms == 0, "Locked restore must not count")
	check_gates(sector, false, "Locked restore")

	for _frame in range(ENTRY_FRAMES):
		if not sector_enemies(sector).is_empty():
			break
		spawner.spawn_enemy()
		await physics_frame
	var last := sector_enemies(sector)
	check(last.size() == 1, "Exactly one last shared enemy must exist, got %d" % last.size())
	if last.is_empty():
		return
	kill(last[0])
	check_gates(sector, true, "Last enemy defeated")
	check(session.completed_rooms == 1 and session.unlocked_exits == [sector], "The shared clear counts once")
	check(session.score == score + 1, "The last kill scores once")

	# Open state survives two restores without double counting.
	score = session.score
	for round_index in range(2):
		if not await restore():
			return
		var label := "Open restore %d" % (round_index + 1)
		check_gates(sector, true, label)
		check(rewards.offered_ids(transition.active_room) == ids, label + ": offers per gate")
		check(session.completed_rooms == 1 and session.score == score and claims == 0, label + ": no double count")
		check(session.unlocked_exits == [sector], label + ": unlocked sectors, got %s" % [session.unlocked_exits])
		check(spawner.sector_progress(sector) == Vector2i(0, total), label + ": shared progress")

	await cross_secondary(sector, second, ids)


## Deepest preview floor cell with clearance, past both the gate and the entry seam.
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


func cross_secondary(sector: int, second: int, ids: Array[String]) -> void:
	var room: Node2D = transition.active_room
	var portal: Area2D = room.exit_doors[second]
	var old_doors: Array = room.exit_doors.duplicate()
	var reward: Resource = rewards._offers[portal]
	var primary_reward: Resource = rewards._offers[room.exit_doors[sector]]
	var upgrades: Node = player.get_node("Upgrades")
	var level: int = upgrades.level_of(reward.reward_id)
	var primary_level: int = upgrades.level_of(primary_reward.reward_id)
	var health_before: float = player.get_node("Health").maximum
	var stamina_before: float = player.get_node("Stamina").maximum
	place_player(room.cell_world(beyond_cell(portal)))
	var standing := player.global_position
	if not await wait_for_floor(2):
		return
	await frames(IDLE_FRAMES)
	check(session.room_number == 2 and claims == 1, "Secondary traversal commits one reward, got %d" % claims)
	check(player.global_position.distance_to(standing) < 0.5, "Traversal must not move the player")
	match reward.kind:
		0:
			check(upgrades.level_of(reward.reward_id) == level + 1, "The secondary upgrade is granted once")
		_:
			check(player.get_node("Health").maximum + player.get_node("Stamina").maximum
				== health_before + stamina_before + reward.amount, "The secondary stat reward is granted once")
	if primary_reward.kind == 0:
		check(upgrades.level_of(primary_reward.reward_id) == primary_level, "The primary offer must not be granted")
	for door: Variant in old_doors:
		if is_instance_valid(door):
			check(door.locked or not door.enabled, "Old gates must be closed")
			check(not rewards.can_claim(door), "Old offers must be unclaimable")
			check(not rewards.claim(door, player), "Old offers must not be claimable again")
			transition._on_travel_requested(player, door)
	await frames(IDLE_FRAMES)
	check(session.room_number == 2 and claims == 1, "Old alternatives must stay inaccessible")
	var state := saved_state()
	check(int(state.get("room_number", 0)) == 2 and int(state.get("completed_rooms", 0)) == 1,
		"The saved run advances once and counts the old floor once")
	print("Crossed through secondary %s (primary %s), claims=%d" % [ids[second], ids[sector], claims])
	await finish_floor()


## With only as many distinct offers as primary doors, the second door is trimmed.
func test_offer_shortage(layout_seed: int) -> void:
	if not await start_floor(layout_seed):
		return
	var primaries: int = transition.active_room.sector_count()
	var sector: int = transition.active_room.exit_sector(second_index())
	await finish_floor()
	if not await start_floor(layout_seed, primaries):
		return
	var room: Node2D = transition.active_room
	check(room.sector_count() == primaries and room.exit_doors.size() == primaries,
		"Shortage keeps primaries and no bonus gate, got %d doors for %d" % [room.exit_doors.size(), primaries])
	check(rewards.offered_ids(room).size() == primaries, "One offer per primary")
	var previews := 0
	for child: Node in room.get_children():
		if child.get_script() == preload("res://scripts/gameplay/passage_preview.gd"):
			previews += 1
	check(previews == primaries, "No bonus preview may exist, got %d" % previews)
	var portal: Area2D = room.exit_doors[sector]
	check(portal.is_passage() and portal.enabled and portal.locked, "The primary must remain a locked passage")
	await thin_sector(sector, 0)
	check(not portal.locked and rewards.can_claim(portal), "The primary must open on its clear")
	place_player(room.cell_world(beyond_cell(portal)))
	if await wait_for_floor(2):
		check(claims == 1, "The primary crossing commits one reward")
	await finish_floor()
