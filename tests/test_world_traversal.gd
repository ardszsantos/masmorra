extends SceneTree
## World traversal over generated geometry with real collisions: exit sectors, passage gates and
## previews, anchored floors, retired
## floors and merchant placement. The walk across a live passage is in test_survival_loop.gd.
## Never loads main.tscn, so no save is read or written.

const ROOM = preload("res://scenes/generated_room.tscn")
const Assembler = preload("res://scripts/gameplay/piece_assembler.gd")
const Rules = preload("res://scripts/gameplay/piece_rules.gd")
const Service = preload("res://scripts/gameplay/run_merchant_service.gd")
const Stall = preload("res://scripts/gameplay/merchant_stall.gd")
const HealthScript = preload("res://scripts/gameplay/health.gd")

const PIECES_FOLDER := "res://piece-libraries"
const SEEDS: Array[int] = [11, 4207, 90125]
const ADVANCES := 3
const PIECE_TARGET := 3
## Matches the player body, layers and group of player.tscn.
const PLAYER_RADIUS := 16.508623
const PLAYER_LAYER := 4
const PLAYER_MASK := 3
const WALK_STEP := 12.0
const POSITION_TOLERANCE := 0.5

var failures: int = 0
var _crossings: Array[Area2D] = []


func _init() -> void:
	run.call_deferred()


func check(condition: bool, message: String) -> void:
	if not condition:
		failures += 1
		push_error(message)


func run() -> void:
	await test_concave_pocket()
	await test_reward_trim()
	var passages := 0
	for layout_seed: int in [78, 45, 4207]:
		var ordinary := await test_passages(layout_seed, 5)
		check(ordinary > 0, "The fixture must plan passages, seed %d" % layout_seed)
	for layout_seed: int in SEEDS:
		passages += await test_passages(layout_seed)
		await test_descent(layout_seed)
	check(passages > 0, "Ordinary exits must be planned as passages")
	await test_merchant_resume()
	print("World traversal tests: ", failures, " failures (passages=%d, sectors, passages, traversal, retirement, merchant)" % passages)
	quit(1 if failures else 0)


func settle() -> void:
	for _frame in range(3):
		await physics_frame


## A standing L bounds a large empty pocket on two sides. Treating its extent as
## occupied would reject every exit, even though a preview and its continuation fit.
func test_concave_pocket() -> void:
	var assembler := make_assembler(78)
	var layout: Dictionary = assembler.assemble(5)
	var room: Node2D = ROOM.instantiate()
	root.add_child(room)
	check(room.build_from_layout(layout), "The pocket fixture must build")
	var standing: Dictionary = room.occupancy()
	var margin := maxi(Rules.BOUNDS.x, Rules.BOUNDS.y) * 2
	var pocket := Rect2i(Vector2i.ZERO, room.generated_size).grow(margin)
	var arms := {}
	for x in range(pocket.position.x, pocket.end.x):
		arms[Vector2i(x, pocket.position.y)] = true
	for y in range(pocket.position.y, pocket.end.y):
		arms[Vector2i(pocket.position.x, y)] = true
	room.planning_reserved = arms
	room.slice_source = assembler
	room.prepare_exits(Rules.PLAYER_DISTANCE, Rules.DOOR_DISTANCE)
	room.finalize_exits()
	var chosen: Area2D
	for door: Area2D in room.exit_doors:
		if door.is_passage():
			chosen = door
			break
	check(chosen != null, "A concave footprint must admit a passage inside its empty bounding box")
	if chosen != null:
		var plan: Dictionary = chosen.preview.plan
		var occupied := standing.duplicate()
		occupied.merge(arms)
		var overlaps := 0
		for group: Dictionary in [plan.floor, plan.walls]:
			for cell: Vector2i in group:
				if not pocket.has_point(cell) or (occupied.has(cell) and not plan.opening.cut.has(cell)):
					overlaps += 1
		check(overlaps == 0, "The preview must stay in the pocket without crossing actual occupied tiles")
		for door: Area2D in room.exit_doors:
			if door != chosen and door.is_passage():
				occupied.merge(door.preview.plan.floor)
				occupied.merge(door.preview.plan.walls)
		var first_piece := Rect2i(plan.offset, Vector2i(plan.piece.width, plan.piece.height))
		var preview_extension := 0
		for cell: Vector2i in plan.floor:
			if not first_piece.has_point(cell) and not plan.route.has(cell):
				preview_extension += 1
		check(preview_extension > 0, "The preview must show the continuation, not just the seed piece")
		for cell: Vector2i in plan.route:
			if not first_piece.has_point(cell):
				occupied[cell] = true
		var slice: Dictionary = chosen.slice.duplicate()
		slice.occupied = Rules.shifted_cells(occupied, -Vector2i(plan.offset))
		var grown: Dictionary = assembler.assemble_from_slice(slice, 4)
		check(int(grown.get("piece_count", 0)) >= 2, "The reserved continuation must grow into a real floor")
		if not grown.is_empty():
			var next: Node2D = ROOM.instantiate()
			root.add_child(next)
			check(next.build_from_layout(grown), "The chosen continuation must build")
			next.anchor_entry_at(chosen.landing_global())
			var missing := 0
			var collisions := 0
			for layer: TileMapLayer in [next.floor_layer, next.wall_layer]:
				for cell: Vector2i in layer.get_used_cells():
					var old_cell: Vector2i = room.cell_at(next.cell_world(cell))
					# A shared closed edge is not a route through standing geometry.
					if layer == next.wall_layer and standing.get(old_cell) == "2":
						continue
					if occupied.has(old_cell):
						collisions += 1
			for cell: Vector2i in plan.floor:
				if not plan.route.has(cell) and next.floor_layer.get_cell_source_id(next.cell_at(room.cell_world(cell))) == -1:
					missing += 1
			check(collisions == 0, "The grown floor must not overwrite standing or sibling geometry")
			check(missing == 0, "The selected preview floor must persist at the same world coordinates")
			next.free()
	room.free()
	await test_filled_pocket(layout, assembler)


## A fully reserved pocket must not invent a stair or cut through occupied space.
func test_filled_pocket(layout: Dictionary, assembler: RefCounted) -> void:
	var room: Node2D = ROOM.instantiate()
	root.add_child(room)
	check(room.build_from_layout(layout), "The obstructed fixture must build")
	var area := Rect2i(Vector2i.ZERO, room.generated_size).grow(Rules.MAX_SIZE)
	var occupied: Dictionary = room.occupancy()
	for y in range(area.position.y, area.end.y):
		for x in range(area.position.x, area.end.x):
			var cell := Vector2i(x, y)
			if not occupied.has(cell):
				room.planning_reserved[cell] = true
	room.slice_source = assembler
	room.prepare_exits(Rules.PLAYER_DISTANCE, Rules.DOOR_DISTANCE)
	room.finalize_exits()
	check(room.exit_doors.is_empty(), "Impossible routes must not create fallback stairs")
	room.free()

## Only rewarded plans may cut walls or become sector owners.
func test_reward_trim() -> void:
	var assembler := make_assembler(78)
	var room: Node2D = ROOM.instantiate()
	root.add_child(room)
	check(room.build_from_layout(assembler.assemble(5)), "Reward trim fixture must build")
	room.slice_source = assembler
	room.prepare_exits(Rules.PLAYER_DISTANCE, Rules.DOOR_DISTANCE)
	var planned: Array = room.exit_doors.duplicate()
	check(planned.size() >= 2, "Reward trim fixture needs multiple planned exits")
	var player: CharacterBody2D = preload("res://scenes/player.tscn").instantiate()
	root.add_child(player)
	var rewards := preload("res://scripts/gameplay/room_rewards.gd").new()
	root.add_child(rewards)
	rewards.reward_pool.append(preload("res://resources/rewards/health.tres"))
	check(rewards.prepare_room(room, player), "A real reward must be registered before finalization")
	check(room.exit_doors.size() == 1, "One distinct reward must retain exactly one exit")
	for portal: Area2D in planned:
		check(not portal.is_passage(), "Planning and reward registration must not cut gates")
	room.finalize_exits()
	if not room.exit_doors.is_empty():
		check(room.exit_doors[0].is_passage(), "The rewarded exit must become a passage")
	for index in range(1, planned.size()):
		check(not planned[index].is_passage(), "Trimmed exits must never receive gates")
	var sectors: Array[PackedVector2Array] = room.sector_spawn_positions(Rules.PLAYER_DISTANCE, Rules.DOOR_DISTANCE)
	check(sectors.size() == 1, "Final sectors must follow retained rewarded exits")
	if sectors.size() == 1:
		check(not sectors[0].is_empty(), "The retained sector must have spawn positions")
	rewards.free()
	player.free()
	room.free()
	await settle()


func make_assembler(layout_seed: int) -> RefCounted:
	var assembler := Assembler.new()
	check(assembler.load_folder(PIECES_FOLDER), "Piece libraries must load: " + assembler.last_error)
	assembler.rng.seed = layout_seed
	return assembler


## Builds a floor, optionally anchoring its entry on a world point, and prepares its exits.
## A slice source supplies the continuation for each passage.
func make_room(layout: Dictionary, anchor: Vector2 = Vector2.INF, source: Object = null) -> Node2D:
	var room: Node2D = ROOM.instantiate()
	root.add_child(room)
	check(room.build_from_layout(layout), "Generated layout must build")
	if anchor.is_finite():
		room.anchor_entry_at(anchor)
	room.slice_source = source
	room.prepare_exits(Rules.PLAYER_DISTANCE, Rules.DOOR_DISTANCE)
	room.finalize_exits()
	for portal: Area2D in room.exit_doors:
		portal.travel_requested.connect(func(_body: CharacterBody2D) -> void: _crossings.append(portal))
	await settle()
	return room


func make_walker(location: Vector2) -> CharacterBody2D:
	var walker := CharacterBody2D.new()
	walker.collision_layer = PLAYER_LAYER
	walker.collision_mask = PLAYER_MASK
	walker.add_to_group("player")
	var shape := CircleShape2D.new()
	shape.radius = PLAYER_RADIUS
	var collision := CollisionShape2D.new()
	collision.shape = shape
	walker.add_child(collision)
	walker.position = location
	root.add_child(walker)
	return walker


func cell_center(room: Node2D, cell: Vector2i) -> Vector2:
	return room.floor_layer.to_global(room.floor_layer.map_to_local(cell))


## Search over cell centres where every edge is swept with the real player body.
## Returns reached cell -> previous cell.
func reachable_cells(room: Node2D, walker: CharacterBody2D) -> Dictionary:
	var start: Vector2i = room.cell_at(walker.global_position)
	var parents := {start: start}
	var queue: Array[Vector2i] = [start]
	var bounds := Rect2i(Vector2i.ZERO, room.generated_size)
	var cursor := 0
	while cursor < queue.size():
		var cell := queue[cursor]
		cursor += 1
		var from := walker.global_position if cell == start else cell_center(room, cell)
		for direction: Vector2i in [Vector2i.UP, Vector2i.RIGHT, Vector2i.DOWN, Vector2i.LEFT]:
			var next := cell + direction
			if parents.has(next) or not is_floor(room, bounds, next):
				continue
			if walker.test_move(Transform2D(0.0, from), cell_center(room, next) - from):
				continue
			parents[next] = cell
			queue.append(next)
	return parents


## Floor of the room itself or of a passage preview, which may lie outside the room's bounds.
func is_floor(room: Node2D, bounds: Rect2i, cell: Vector2i) -> bool:
	if bounds.has_point(cell) and room.floor_layer.get_cell_source_id(cell) != -1:
		return true
	for portal: Area2D in room.exit_doors:
		if portal.is_passage() and portal.preview.plan.floor.has(cell):
			return true
	return false


func path_to(room: Node2D, parents: Dictionary, goal: Vector2i) -> PackedVector2Array:
	var path := PackedVector2Array()
	if not parents.has(goal):
		return path
	var cell := goal
	while parents[cell] != cell:
		path.append(cell_center(room, cell))
		cell = parents[cell]
	path.reverse()
	return path


## Moves only through collision-resolved motion; the walker is never repositioned.
func walk(walker: CharacterBody2D, path: PackedVector2Array, portal: Area2D, tile: float) -> void:
	for point: Vector2 in path:
		while walker.global_position.distance_to(point) > POSITION_TOLERANCE:
			var motion := (point - walker.global_position).limit_length(WALK_STEP)
			if walker.move_and_collide(motion) != null:
				check(false, "A swept path must stay walkable, blocked near %s" % walker.global_position)
				return
			var seen := _crossings.size()
			await physics_frame
			if _crossings.size() > seen:
				var threshold := portal.get_node("CollisionShape2D") as CollisionShape2D
				var rectangle := threshold.shape as RectangleShape2D
				var local := threshold.to_local(walker.global_position)
				var half := rectangle.size * 0.5
				var closest := Vector2(clampf(local.x, -half.x, half.x), clampf(local.y, -half.y, half.y))
				var local_radius := (PLAYER_RADIUS + WALK_STEP) / minf(threshold.global_scale.x, threshold.global_scale.y)
				var direction := Vector2(portal.preview.plan.opening.direction)
				check(local.distance_to(closest) <= local_radius
					and (walker.global_position - portal.global_position).dot(direction) > 0.0,
					"Travel must be requested after crossing the gate at its connector threshold: walker=%s gate=%s threshold=%s landing=%s tile=%s" % [
						walker.global_position, portal.global_position, threshold.global_position, portal.landing_global(), tile])


func check_sectors(room: Node2D, label: String) -> void:
	var start_distance: float = Rules.PLAYER_DISTANCE
	var door_distance: float = Rules.DOOR_DISTANCE
	var every: PackedVector2Array = room.enemy_spawn_positions(start_distance, door_distance)
	var sectors: Array[PackedVector2Array] = room.sector_spawn_positions(start_distance, door_distance)
	check(sectors.size() == room.sector_count(), "There must be one spawn sector per primary exit")
	var owners := {}
	var total := 0
	for index in range(sectors.size()):
		check(not sectors[index].is_empty(), "Every exit must own spawn positions")
		total += sectors[index].size()
		for point: Vector2 in sectors[index]:
			check(not owners.has(point), "A spawn position must belong to one sector only")
			owners[point] = index
	var missing: Array[String] = []
	for point: Vector2 in every:
		if not owners.has(point):
			var cell: Vector2i = room.cell_at(point)
			var distances: Array[float] = []
			for portal: Area2D in room.exit_doors:
				var closest := Geometry2D.get_closest_point_to_segment(point, portal.global_position, portal.landing_global())
				distances.append(point.distance_to(closest))
			missing.append("%s owner=%s entry_distance=%s exit_distances=%s" % [
				cell, room.sector_index_at(point), point.distance_to(room.spawn_point.global_position), distances])
	check(total == every.size(), "Sectors must keep every spawn position: %s layout=%s eligible=%d assigned=%d exits=%d manual=%d player_distance=%s door_distance=%s missing=%s" % [
		label, room.layout_id, every.size(), total, room.exit_doors.size(), room._manual_enemy_cells.size(),
		start_distance, door_distance, missing])
	check(missing.is_empty(), "Every spawn position must have a sector: %s layout=%s missing=%s" % [label, room.layout_id, missing])


## Passage exits: visible start, real locked gate, open combat floor and independent unlocking.
## Returns how many passages the floor planned.
func test_passages(layout_seed: int, target: int = PIECE_TARGET) -> int:
	var assembler := make_assembler(layout_seed)
	var room: Node2D = await make_room(assembler.assemble(target), Vector2.INF, assembler)
	check(not room.exit_doors.is_empty(), "Fixture needs an exit, seed %d" % layout_seed)
	var walker := make_walker(room.spawn_point.global_position)
	await settle()
	var label := "seed %d" % layout_seed
	var passages: Array[int] = []
	for index in range(room.exit_doors.size()):
		check(room.exit_doors[index].is_passage(), "Every exit must be a passage, " + label)
		check(room.exit_doors[index].find_child("*Stair*", true, false) == null, "An exit must not have stairs, " + label)
		if room.exit_doors[index].is_passage():
			passages.append(index)
	var locked := reachable_cells(room, walker)
	for point: Vector2 in room.enemy_spawn_positions(Rules.PLAYER_DISTANCE, Rules.DOOR_DISTANCE):
		check(locked.has(room.cell_at(point)), "Locked exits must not cut off combat floor, " + label)
	for index: int in passages:
		var portal: Area2D = room.exit_doors[index]
		if not room.streamer.revealed_floor().has(room.cell_at(portal.global_position)):
			check(portal.preview.streamer.revealed_floor().is_empty(), "An undiscovered gate must not reveal a remote preview, " + label)
		room.reveal_around(portal.global_position)
		var shown: Dictionary = portal.preview.streamer.revealed_floor()
		for origin: Vector2i in portal.preview.origins:
			check(shown.has(origin), "The start of a passage must be visible beyond its gate, " + label)
		check(locked.has(room.cell_at(portal.global_position)), "A gate must be approachable on foot, " + label)
		check(not locked.has(room.cell_at(portal.landing_global())), "A locked gate must block its passage, " + label)
	for chosen: int in passages:
		for index: int in passages:
			room.exit_doors[index].set_locked(index != chosen)
		await settle()
		var open := reachable_cells(room, walker)
		for index: int in passages:
			var landing: Vector2i = room.cell_at(room.exit_doors[index].landing_global())
			check(open.has(landing) == (index == chosen),
				"Only the unlocked passage may be walked, exit %d with %d open, %s" % [index, chosen, label])
	walker.free()
	room.free()
	await settle()
	return passages.size()


## Walk across each generated floor using collision-resolved movement.
func test_descent(layout_seed: int) -> void:
	var assembler := make_assembler(layout_seed)
	var room: Node2D = await make_room(assembler.assemble(PIECE_TARGET), Vector2.INF, assembler)
	var walker := make_walker(room.spawn_point.global_position)
	await settle()
	for advance in range(ADVANCES):
		var label := "seed %d, advance %d" % [layout_seed, advance]
		check_sectors(room, label)
		if room.exit_doors.is_empty():
			check(false, "A floor must have an exit, " + label)
			break
		var chosen_index: int = advance % room.exit_doors.size()
		var chosen: Area2D = room.exit_doors[chosen_index]
		check(chosen.is_passage() and chosen.find_child("*Stair*", true, false) == null, "Only passages are allowed, " + label)
		var locked := reachable_cells(room, walker)
		for point: Vector2 in room.enemy_spawn_positions(Rules.PLAYER_DISTANCE, Rules.DOOR_DISTANCE):
			check(locked.has(room.cell_at(point)), "Locked gates must not cut off combat floor, " + label)
		for portal: Area2D in room.exit_doors:
			check(not locked.has(room.cell_at(portal.landing_global())), "A locked gate must block crossing, " + label)
		chosen.set_locked(false)
		await settle()
		var open := reachable_cells(room, walker)
		for index in range(room.exit_doors.size()):
			check(open.has(room.cell_at(room.exit_doors[index].landing_global())) == (index == chosen_index),
				"Only the chosen passage may be walked, " + label)
		var path := path_to(room, open, room.cell_at(chosen.landing_global()))
		check(not path.is_empty(), "The open passage must be reachable, " + label)
		if path.is_empty():
			break
		_crossings.clear()
		await walk(walker, path, chosen, float(Rules.TILE_SIZE) * room.global_scale.x)
		await settle()
		check(_crossings.has(chosen), "Walking through the passage must request travel, " + label)
		for portal: Area2D in _crossings:
			check(portal == chosen, "Only the chosen passage may request travel, " + label)
		var arrival := walker.global_position
		var landing: Vector2 = chosen.landing_global()
		var slice: Dictionary = chosen.slice.duplicate(true)
		var old_points := PackedVector2Array([landing])
		for cell: Vector2i in room.wall_layer.get_used_cells():
			old_points.append(room.cell_world(cell))
		room.retire()
		walker.collision_layer = 0
		await settle()
		check(room.process_mode == Node.PROCESS_MODE_DISABLED, "A retired floor must stop processing, " + label)
		for portal: Area2D in room.exit_doors:
			check(portal.locked and not portal.enabled, "Retired exits must be inert, " + label)
		check(not has_solid(walker, old_points), "A retired floor must leave physics, " + label)
		walker.collision_layer = PLAYER_LAYER
		var next: Node2D = await make_room(assembler.assemble_from_slice(slice, PIECE_TARGET), landing, assembler)
		check(next.spawn_point.global_position.distance_to(landing) <= POSITION_TOLERANCE, "The next entry must be anchored, " + label)
		check(walker.global_position.is_equal_approx(arrival), "Changing floors must not move the player, " + label)
		check(arrival.distance_to(next.spawn_point.global_position) <= POSITION_TOLERANCE, "The walker must stand at the next entry, " + label)
		check(not walker.test_move(walker.global_transform, Vector2.ZERO), "The next entry must be clear, " + label)
		room.free()
		room = next
		await settle()
	walker.free()
	room.free()
	await settle()

func has_solid(walker: CharacterBody2D, points: PackedVector2Array) -> bool:
	var query := PhysicsPointQueryParameters2D.new()
	query.collision_mask = PLAYER_MASK
	var space := walker.get_world_2d().direct_space_state
	for point: Vector2 in points:
		query.position = point
		if not space.intersect_point(query, 1).is_empty():
			return true
	return false


func find_stall(room: Node2D) -> Node2D:
	for child: Node in room.get_children():
		if child.get_script() == Stall and not child.is_queued_for_deletion():
			return child as Node2D
	return null


func exit_snapshot(room: Node2D) -> Array:
	var result: Array = []
	for portal: Area2D in room.exit_doors:
		result.append([portal.is_passage(), room.cell_at(portal.global_position), room.cell_at(portal.landing_global())])
	return result


## Spawn order is not part of the contract: the spawner shuffles it, and it follows the key order
## of the walkable dictionary, which serialization does not have to preserve.
func check_same_points(expected: PackedVector2Array, actual: PackedVector2Array) -> void:
	var first := expected.duplicate()
	var second := actual.duplicate()
	first.sort()
	second.sort()
	var largest := 0.0
	for index in range(mini(first.size(), second.size())):
		largest = maxf(largest, first[index].distance_to(second[index]))
	var same := first.size() == second.size() and largest <= POSITION_TOLERANCE
	check(same, "A resumed floor must keep its spawn coordinates")
	if expected != actual:
		print("DIAG resume spawns: count %d -> %d, largest sorted delta=%f, same order=false, same set=%s" % [
			expected.size(), actual.size(), largest, same])


## A floor rebuilt from its saved layout at the same anchor keeps its world coordinates.
func test_merchant_resume() -> void:
	var assembler := make_assembler(SEEDS[0])
	var layout: Dictionary = assembler.assemble(PIECE_TARGET)
	var anchor := Vector2(-2350.0, 4120.0)
	var saved := ConfigFile.new()
	# Scene preparation opens cells in place. Preserve the authored input, as the
	# staged checkpoint does, rather than serializing a reference to the live floor.
	saved.set_value("run", "layout", layout.duplicate(true))
	var player := CharacterBody2D.new()
	var health: Node = HealthScript.new()
	health.name = "Health"
	player.add_child(health)
	root.add_child(player)
	var service: Node = Service.new()
	root.add_child(service)
	var room: Node2D = await make_room(layout, anchor, assembler)
	room.reveal_around(anchor)
	var exits := exit_snapshot(room)
	service.begin_room(room, player, service.first_merchant_room)
	var stall := find_stall(room)
	check(stall != null, "A generated floor must receive the scheduled merchant")
	if stall != null:
		var stall_position := stall.global_position
		var spawns: PackedVector2Array = room.enemy_spawn_positions(Rules.PLAYER_DISTANCE, Rules.DOOR_DISTANCE)
		saved.set_value("run", "merchant", service.save_state())
		service.restore_state({})
		room.free()
		await settle()
		var reloaded := ConfigFile.new()
		check(reloaded.parse(saved.encode_to_text()) == OK, "Floor state must serialize")
		var resumed: Node2D = await make_room(reloaded.get_value("run", "layout"), anchor, assembler)
		resumed.reveal_around(anchor)
		check(exit_snapshot(resumed) == exits, "A resumed floor must plan the same exits: %s -> %s" % [exits, exit_snapshot(resumed)])
		service.restore_state(reloaded.get_value("run", "merchant"))
		service.begin_room(resumed, player, service.first_merchant_room)
		check(resumed.spawn_point.global_position.distance_to(anchor) <= POSITION_TOLERANCE,
			"A resumed floor must return to its world anchor")
		check_same_points(spawns, resumed.enemy_spawn_positions(Rules.PLAYER_DISTANCE, Rules.DOOR_DISTANCE))
		var restored := find_stall(resumed)
		check(restored != null and restored.global_position.distance_to(stall_position) <= POSITION_TOLERANCE,
			"A resumed merchant must keep its world position")
		resumed.free()
	else:
		room.free()
	service.free()
	player.free()
	await settle()
