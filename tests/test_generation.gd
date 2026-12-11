extends SceneTree
## Piece generation integration: every shipped library and authored geometry.

const ROOM = preload("res://scenes/generated_room.tscn")
const Assembler = preload("res://scripts/gameplay/piece_assembler.gd")
const Rules = preload("res://scripts/gameplay/piece_rules.gd")
const PIECES_FOLDER := "res://piece-libraries"
## Written by the builder workflow test (RoomBuilder/app/tests/test_builder.gd).
const BUILDER_EXPORT := "res://RoomBuilder/test-output/builder-export.piece_library.json"
const LIBRARY_SEEDS: Array[int] = [12, 45, 78]
const POOLED_SEED := 4207
const POOLED_ATTEMPTS := 12
var failures: int = 0


func _init() -> void:
	run.call_deferred()


func check(condition: bool, message: String) -> void:
	if not condition:
		failures += 1
		push_error(message)


func run() -> void:
	var pooled = Assembler.new()
	check(pooled.load_folder(PIECES_FOLDER), "Folder loading finds playable libraries: " + pooled.last_error)
	if pooled.pieces.is_empty():
		quit(1)
		return
	check(pooled.last_error.is_empty(), "Every shipped library must be accepted: " + pooled.last_error)
	test_catalog(pooled)
	for file_name: String in pooled.available_libraries:
		var assembler = Assembler.new()
		if not assembler.load_file(PIECES_FOLDER.path_join(file_name)):
			check(false, "Cannot load %s: %s" % [file_name, assembler.last_error])
			continue
		for layout_seed: int in LIBRARY_SEEDS:
			assembler.rng.seed = layout_seed
			await test_layout(assembler.assemble(), "%s, seed %d" % [file_name, layout_seed], assembler)
	pooled.rng.seed = POOLED_SEED
	for attempt in range(POOLED_ATTEMPTS):
		await test_layout(pooled.assemble(), "pooled libraries, attempt %d" % attempt, pooled)
	print("Piece generation integration tests: ", failures, " failures")
	quit(1 if failures else 0)


func test_catalog(assembler: RefCounted) -> void:
	var previous_count: int = assembler.pieces.size()
	check(not assembler.load_text("{}"), "Unrelated JSON is rejected")
	check(not assembler.load_text("{"), "Malformed JSON is rejected")
	check(assembler.pieces.size() == previous_count, "Rejected imports preserve the working catalog")
	check(not assembler.assemble().is_empty(), "The previous library still assembles after a failed import")
	if FileAccess.file_exists(BUILDER_EXPORT):
		var from_builder = Assembler.new()
		check(from_builder.load_file(BUILDER_EXPORT), "The actual builder export is accepted by the game")
		check(not from_builder.assemble().is_empty(), "The actual builder export can generate a room")
	else:
		check(false, "Run the builder workflow test to supply an actual export")


func test_layout(layout: Dictionary, label: String, assembler: RefCounted) -> void:
	check(not layout.is_empty(), "Accepted library must assemble on every request: " + label)
	if layout.is_empty():
		return
	var room: Node2D = ROOM.instantiate()
	root.add_child(room)
	if not room.build_from_layout(layout):
		check(false, "Every authored layout must build: " + label)
		room.free()
		return
	check(room.layout_id == layout.id, "Room identity must come from the deck: " + label)
	check(room.generated_size == Vector2i(layout.width, layout.height), "Dimensions must not be randomized: " + label)
	var floor_mismatches := 0
	var wall_mismatches := 0
	for y in range(layout.height):
		for x in range(layout.width):
			var cell := Vector2i(x, y)
			var tile: String = layout.rows[y].substr(x, 1)
			if (room.floor_layer.get_cell_source_id(cell) != -1) != (tile == "1"):
				floor_mismatches += 1
			if (room.wall_layer.get_cell_source_id(cell) != -1) != (tile == "2"):
				wall_mismatches += 1
	check(floor_mismatches == 0, "Floor must match authored data exactly: %d cells, %s" % [floor_mismatches, label])
	check(wall_mismatches == 0, "Wall art must match authored data exactly: %d cells, %s" % [wall_mismatches, label])
	await physics_frame
	await physics_frame
	check_wall_physics(room, label)
	room.slice_source = assembler
	room.prepare_exits(Rules.PLAYER_DISTANCE, Rules.DOOR_DISTANCE)
	room.finalize_exits()
	check_passages(room, label)
	check_spawns(room, layout, label)
	check_exit_locks(room, label)
	room.free()


func cell_center(room: Node2D, cell: Vector2i) -> Vector2:
	return room.floor_layer.to_global(room.floor_layer.map_to_local(cell))


func check_exit_locks(room: Node2D, label: String) -> void:
	for value: bool in [false, true]:
		room.set_exits_locked(value)
		for portal: Area2D in room.exit_doors:
			check(portal.locked == value, "All exits must lock and unlock together: " + label)


func check_passages(room: Node2D, label: String) -> void:
	check(not room.exit_doors.is_empty(), "A room needs a planned exit: " + label)
	for portal: Area2D in room.exit_doors:
		check(portal.is_passage() and is_instance_valid(portal.gate) and is_instance_valid(portal.preview),
			"Every exit needs a passage, gate and preview: " + label)
		check(portal.find_child("*Stair*", true, false) == null, "Exits must not have stairs: " + label)


func check_spawns(room: Node2D, layout: Dictionary, label: String) -> void:
	var locations: PackedVector2Array = room.enemy_spawn_positions(Rules.PLAYER_DISTANCE, Rules.DOOR_DISTANCE)
	check(not locations.is_empty(), "Bundled rooms must have enemy spawn space: " + label)
	var authored: Array = layout.get("enemy_spawns", [])
	if not authored.is_empty():
		# Authored markers bypass the automatic distance filters and must be kept as they are.
		check(locations.size() == authored.size(), "Every authored spawn must be offered: " + label)
		for index in range(mini(locations.size(), authored.size())):
			var cell := Vector2i(int(authored[index][0]), int(authored[index][1]))
			check(locations[index].is_equal_approx(cell_center(room, cell)), "Spawn must match its marker: " + label)
	else:
		var crowded := 0
		for location: Vector2 in locations:
			for portal: Area2D in room.exit_doors:
				if location.distance_to(portal.global_position) < Rules.DOOR_DISTANCE:
					crowded += 1
		check(crowded == 0, "Spawns must avoid every exit: %d, %s" % [crowded, label])
	var grouped := 0
	var sectors: Array[PackedVector2Array] = room.sector_spawn_positions(Rules.PLAYER_DISTANCE, Rules.DOOR_DISTANCE)
	for sector: PackedVector2Array in sectors:
		grouped += sector.size()
		check(not sector.is_empty(), "Every exit must own spawn positions: " + label)
	check(sectors.size() == room.sector_count(), "There must be one spawn sector per primary exit: " + label)
	if authored.is_empty():
		check(grouped == locations.size(), "Sectors must keep every eligible spawn position: " + label)
	for sector: PackedVector2Array in sectors:
		for point: Vector2 in sector:
			check(locations.has(point), "Each sector spawn must originate in the room: " + label)


func check_wall_physics(room: Node2D, label: String) -> void:
	var space := room.get_world_2d().direct_space_state
	var origin: Vector2 = room.spawn_point.global_position
	var escaped := 0
	for index in range(32):
		var ray := PhysicsRayQueryParameters2D.create(origin, origin + Vector2.from_angle(TAU * index / 32.0) * 10000.0, 1)
		if space.intersect_ray(ray).is_empty():
			escaped += 1
	check(escaped == 0, "Authored rooms must retain physical boundaries: %d open rays, %s" % [escaped, label])
	var shape := CircleShape2D.new()
	shape.radius = 24.0
	var query := PhysicsShapeQueryParameters2D.new()
	query.shape = shape
	query.transform = Transform2D(0.0, origin)
	query.collision_mask = 1
	check(space.intersect_shape(query).is_empty(), "Arrival must have clearance for the player: " + label)

