extends SceneTree
## Remote second exits: a dead end far from its sector's door by walking may get a second door
## that shares that sector (one kill quota), and never splits or adds a sector.
## Never loads main.tscn, so no save is read or written.

const ROOM = preload("res://scenes/generated_room.tscn")
const Assembler = preload("res://scripts/gameplay/piece_assembler.gd")
const Rules = preload("res://scripts/gameplay/piece_rules.gd")

const PIECES_FOLDER := "res://piece-libraries"
const SCAN_SEEDS := 40
const PIECE_TARGET := 5

var failures: int = 0


func _init() -> void:
	run.call_deferred()


func check(condition: bool, message: String) -> void:
	if not condition:
		failures += 1
		push_error(message)


func run() -> void:
	test_remote_rule()
	test_shared_sector()
	await test_generated_layouts()
	print("Remote exit tests: %d failure(s)" % failures)
	quit(1 if failures > 0 else 0)


## Entry (0,0) -> corridor east to the door source (60,0). Branches:
## A: from (10,0) north to (10,-60): walk 110 to the door, backtrack 60 -> remote.
## B: from (50,0) north to (50,-10): short pocket near the door -> not remote.
## C: from (5,0) south to (5,45): walk 100 to the door but backtrack only 45 -> not remote.
## D: from (20,0) south to (20,40), then east to (58,40): 40 cells from the door in a straight
##    line, 118 by walking with backtrack 78 -> remote.
func _corridor_room() -> Node2D:
	var room: Node2D = ROOM.instantiate()
	root.add_child(room)
	var cells := {}
	for x in range(0, 61):
		cells[Vector2i(x, 0)] = true
	for y in range(-60, 0):
		cells[Vector2i(10, y)] = true
	for y in range(-10, 0):
		cells[Vector2i(50, y)] = true
	for y in range(1, 46):
		cells[Vector2i(5, y)] = true
	for y in range(1, 41):
		cells[Vector2i(20, y)] = true
	for x in range(21, 59):
		cells[Vector2i(x, 40)] = true
	room._walkable_cells = cells
	var plans: Array[Dictionary] = [{"source": Vector2i(60, 0)}]
	room._passage_plans = plans
	return room


func test_remote_rule() -> void:
	var room := _corridor_room()
	var cells: Dictionary = room._walkable_cells
	var reach := cells.size()
	var from_entry := Rules.path_depths(cells, [Vector2i.ZERO], reach)
	var from_door := Rules.path_depths(cells, [Vector2i(60, 0)], reach)
	check(room._is_remote_branch(Vector2i(10, -60), 0, from_entry, from_door),
		"A long dead end with a long backtrack must qualify")
	check(not room._is_remote_branch(Vector2i(50, -10), 0, from_entry, from_door),
		"A short pocket near the door must not qualify")
	check(not room._is_remote_branch(Vector2i(5, 45), 0, from_entry, from_door),
		"A dead end that rejoins the entry-to-door route quickly must not qualify")
	check(Vector2(58, 40).distance_to(Vector2(60, 0)) < room.REMOTE_EXIT_PATH
		and room._is_remote_branch(Vector2i(58, 40), 0, from_entry, from_door),
		"Remoteness is measured by walking, not straight distance")
	room.free()


func test_shared_sector() -> void:
	var room := _corridor_room()
	var plans: Array[Dictionary] = [
		{"source": Vector2i(60, 0), "opening": {"mouth": Vector2i(61, 0)}, "landing": Vector2i(62, 0)},
		{"source": Vector2i(10, -60), "opening": {"mouth": Vector2i(10, -61)}, "landing": Vector2i(10, -62), "sector": 0}]
	room._passage_plans = plans
	for _index in range(2):
		var door := Area2D.new()
		room.add_child(door)
		room.exit_doors.append(door)
	var owners: Dictionary = room._sector_owners(room._passage_plans)
	var other := 0
	for owner: int in owners.values():
		if owner != 0:
			other += 1
	check(owners.size() == room._walkable_cells.size() and other == 0, "A second door must not split its sector")
	check(room.sector_count() == 1, "Only primary doors own sectors")
	check(room.exit_sector(0) == 0 and room.exit_sector(1) == 0 and room.exit_sector(2) == -1,
		"Both doors must map to the shared sector")
	room._sector_of = owners
	var manual: Array[Vector2i] = []
	var groups: Array[Array] = room._group_spawn_cells(room._passage_plans, owners, 0.0, 0.0, Vector2.ZERO, manual)
	check(groups.size() == 1, "Spawn groups must follow sectors, not doors")
	room.free()


## Real layouts: second doors follow every primary, map to distinct existing sectors, satisfy the
## remote rule, and keep one spawn group per sector.
func test_generated_layouts() -> void:
	var assembler := Assembler.new()
	check(assembler.load_folder(PIECES_FOLDER), "Piece libraries must load: " + assembler.last_error)
	var with_remote := 0
	var total_ms := 0
	for layout_seed in range(1, SCAN_SEEDS + 1):
		assembler.rng.seed = layout_seed
		var layout: Dictionary = assembler.assemble(PIECE_TARGET)
		if layout.is_empty():
			continue
		var room: Node2D = ROOM.instantiate()
		root.add_child(room)
		if not room.build_from_layout(layout):
			room.free()
			continue
		room.slice_source = assembler
		var started := Time.get_ticks_msec()
		room.prepare_exits(Rules.PLAYER_DISTANCE, Rules.DOOR_DISTANCE)
		total_ms += Time.get_ticks_msec() - started
		var label := "seed %d" % layout_seed
		var primaries: int = room.sector_count()
		check(room.exit_doors.size() <= Rules.MAX_BRANCH_EXITS, "Door cap must hold, " + label)
		var seen := {}
		for index in range(room.exit_doors.size()):
			var sector: int = room.exit_sector(index)
			if index < primaries:
				check(sector == index, "Primary doors keep their own sector, " + label)
				continue
			check(sector >= 0 and sector < primaries and not seen.has(sector),
				"A second door must join one existing sector once, " + label)
			seen[sector] = true
		if room.exit_doors.size() > primaries:
			with_remote += 1
			_check_remote_plans(room, label)
		room.finalize_exits()
		var sectors: Array[PackedVector2Array] = room.sector_spawn_positions(Rules.PLAYER_DISTANCE, Rules.DOOR_DISTANCE)
		check(sectors.size() == primaries, "One spawn sector per primary door, " + label)
		for positions: PackedVector2Array in sectors:
			check(not positions.is_empty(), "Every sector keeps spawn space, " + label)
		room.free()
		await process_frame
	print("Remote exits: %d of %d layouts, prepare_exits total %d ms" % [with_remote, SCAN_SEEDS, total_ms])


func _check_remote_plans(room: Node2D, label: String) -> void:
	var cells: Dictionary = room._walkable_cells
	var entry: Vector2i = room.cell_at(room.spawn_point.global_position)
	var from_entry := Rules.path_depths(cells, [entry], cells.size())
	for index in range(room.sector_count(), room._passage_plans.size()):
		var plan: Dictionary = room._passage_plans[index]
		var sector: int = plan.sector
		var from_door := Rules.path_depths(cells, [room._passage_plans[sector].source], cells.size())
		check(room._is_remote_branch(plan.source, sector, from_entry, from_door), "Second door must be remote, " + label)
		var door_cell: Vector2i = room._passage_plans[sector].source
		print("  %s: second door for sector %d, walk to door %d cells, backtrack %d cells" % [label, sector,
			int(from_door[plan.source]), (int(from_entry[plan.source]) + int(from_door[plan.source]) - int(from_entry[door_cell])) / 2])
		check(int(room._sector_of.get(plan.source, -1)) == sector, "Second door lies in its own sector, " + label)
		check(plan.has("continuation") and not plan.continuation.is_empty(),
			"Second door must have a viable continuation, " + label)
