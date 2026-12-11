extends Node2D
## Instantiate geometry assembled by the rules shared with the builder.
## Floor and Walls hold every tile and all collision but are not drawn; the room's StreamedTiles
## draws the floor by walking distance from the player.
const Rules = preload("res://scripts/gameplay/piece_rules.gd")
const TileArt = preload("res://scripts/gameplay/tile_art.gd")
const StreamedTiles = preload("res://scripts/gameplay/streamed_tiles.gd")
const TileCollapse = preload("res://scripts/gameplay/tile_collapse.gd")
## Walking distance from the player drawn in full on the active floor.
const FLOOR_CLEAR_DEPTH := 16
## Cells painted or void colliders created between time-budget checks of a staged build.
const STAGE_CELLS_PER_STEP := 256
const MIN_GATE_PATH := 24
const MIN_GATE_SPACING := 8
const MIN_SECTOR_CELLS := 72
## Walking cells from a dead end to its sector's door before that dead end may get a second door.
const REMOTE_EXIT_PATH := MIN_GATE_PATH * 4
## Walking cells back from that dead end to the entry-to-door route; short side pockets never qualify.
const REMOTE_EXIT_DETOUR := MIN_GATE_PATH * 2

@export_group("Tiles")
@export var floor_source_id: int = 0
@export var floor_atlas_coords := Vector2i.ZERO
@export var wall_source_id: int = 1
@export var wall_atlas_coords := Vector2i.ZERO

@export_group("Floor Appearance")
@export var floor_art_seed: int = 0
@export_range(0.0, 1.0, 0.01) var floor_wear_coverage: float = 0.2
@export_range(1, 5, 1) var floor_patch_radius: int = 2

var layout_id: String = ""
var layout_name: String = ""
var generated_size := Vector2i.ZERO
var generated: bool = false
var exit_doors: Array[Area2D] = []
var _walkable_cells: Dictionary = {}
var _floor_cells: Dictionary = {}
var _manual_enemy_cells: Array[Vector2i] = []
## Walkable cell -> index in exit_doors of the exit whose sector owns it.
var _sector_of: Dictionary = {}
var _passage_plans: Array[Dictionary] = []
var _exits_planned := false
var _tile_collapse: TileCollapse
var _void_boundary: StaticBody2D
var _void_shape: RectangleShape2D
var _navigation_points := PackedVector2Array()
## Supplies seed pieces for passages (the run's PieceAssembler); optional.
var slice_source: Object
## Cells, in this room's coordinates, that other standing geometry still occupies.
var planning_reserved: Dictionary = {}
var streamer: StreamedTiles
var _void_cells: Array[Vector2i] = []
var _void_colliders: Dictionary = {}
var _player_cell := Vector2i(2147483647, 2147483647)
## Frames and longest main-thread step of the last staged build.
var build_profile: Dictionary = {}
var _paint_task: int = -1
var _paint_job: PaintJob


## Paints a layout and its tile art onto layers that are not in the scene tree, off the main thread.
## Reads the room's tile settings only; the room waits for it before being freed.
class PaintJob extends RefCounted:
	var layout: Dictionary
	var floor_layer: TileMapLayer
	var wall_layer: TileMapLayer
	var floor_source: int
	var floor_coords: Vector2i
	var wall_source: int
	var wall_coords: Vector2i
	var art_seed: int
	var wear_coverage: float
	var patch_radius: int

	func run() -> void:
		for y in range(int(layout.height)):
			var row: String = layout.rows[y]
			for x in range(int(layout.width)):
				match row.substr(x, 1):
					"1": floor_layer.set_cell(Vector2i(x, y), floor_source, floor_coords)
					"2": wall_layer.set_cell(Vector2i(x, y), wall_source, wall_coords)
		TileArt.apply(floor_layer, wall_layer, art_seed, wear_coverage, patch_radius)

	func free_layers() -> void:
		for layer: TileMapLayer in [floor_layer, wall_layer]:
			if is_instance_valid(layer):
				layer.free()
		floor_layer = null
		wall_layer = null
var _path_target := Vector2i(2147483647, 2147483647)
var _path_steps: Dictionary = {}
@onready var floor_layer: TileMapLayer = $Floor
@onready var wall_layer: TileMapLayer = $Walls
@onready var spawn_point: Marker2D = $SpawnPoint
@onready var exit_door: Area2D = $Door


## Builds the whole room in one call.
func build_from_layout(layout: Dictionary) -> bool:
	if not _begin_build(layout):
		return false
	_paint_rows(layout, 0, int(layout.height))
	_apply_art(layout)
	var border := _void_border(layout._floor_cells)
	_add_void_shapes(border, 0, border.size())
	_finish_build()
	return true


## Builds the room over several frames, spending about budget_usec of main-thread time per frame.
## The room stays hidden and outside physics (call set_live to show it) and returns false if it is
## freed meanwhile. build_profile reports the frames used and the longest step.
## cells_sorted means layout._walkable_cells is already in Rules.sorted_cells order.
func build_from_layout_staged(layout: Dictionary, budget_usec: int, cells_sorted: bool = false) -> bool:
	build_profile = {"frames": 0, "max_step_usec": 0, "longest_step": ""}
	set_live(false)
	var step_start := Time.get_ticks_usec()
	if not _begin_build(layout):
		return false
	# Tiles and their art are painted on detached layers by a worker thread; nodes outside the
	# tree may be edited from threads. The result is copied into the live layers in one call.
	var job := PaintJob.new()
	job.layout = layout
	job.floor_layer = TileMapLayer.new()
	job.floor_layer.tile_set = floor_layer.tile_set
	job.wall_layer = TileMapLayer.new()
	# Tile art caches wall junctions by adding sources to the TileSet, so the worker gets a
	# private copy; new junctions move into the shared TileSet on the main thread afterwards.
	var art_tiles := wall_layer.tile_set.duplicate() as TileSet
	job.wall_layer.tile_set = art_tiles
	job.floor_source = floor_source_id
	job.floor_coords = floor_atlas_coords
	job.wall_source = wall_source_id
	job.wall_coords = wall_atlas_coords
	job.art_seed = hash(layout_id) + floor_art_seed
	job.wear_coverage = floor_wear_coverage
	job.patch_radius = floor_patch_radius
	_paint_job = job
	_paint_task = WorkerThreadPool.add_task(job.run, false, "Masmorra floor tiles")
	step_start = await _next_stage_frame(step_start, "start")
	while not WorkerThreadPool.is_task_completed(_paint_task):
		step_start = await _next_stage_frame(step_start, "wait")
	_finish_paint_task()
	_paint_job = null
	if not _staging_alive():
		job.free_layers()
		return false
	_adopt_new_sources(art_tiles, wall_layer.tile_set)
	floor_layer.set_tile_map_data_from_array(job.floor_layer.get_tile_map_data_as_array())
	wall_layer.set_tile_map_data_from_array(job.wall_layer.get_tile_map_data_as_array())
	job.free_layers()
	step_start = await _next_stage_frame(step_start, "copy tiles")
	if not _staging_alive():
		return false
	_store_cells(layout, cells_sorted)
	step_start = await _next_stage_frame(step_start, "cells")
	if not _staging_alive():
		return false
	var border := _void_border(layout._floor_cells)
	step_start = await _next_stage_frame(step_start, "void border")
	if not _staging_alive():
		return false
	var index := 0
	while index < border.size():
		var end := mini(border.size(), index + STAGE_CELLS_PER_STEP)
		_add_void_shapes(border, index, end)
		index = end
		if Time.get_ticks_usec() - step_start >= budget_usec:
			step_start = await _next_stage_frame(step_start, "void shapes")
			if not _staging_alive():
				return false
	step_start = await _next_stage_frame(step_start, "void shapes")
	if not _staging_alive():
		return false
	_finish_build()
	_record_stage_step(step_start, "internals")
	return true


## Shows the room and puts it into physics, or hides it and takes it out.
func set_live(value: bool) -> void:
	visible = value
	floor_layer.collision_enabled = value
	wall_layer.collision_enabled = value
	# Disabled collision objects (void edges, stairs, exits) leave the physics space.
	process_mode = Node.PROCESS_MODE_INHERIT if value else Node.PROCESS_MODE_DISABLED


func _next_stage_frame(step_start: int, label: String) -> int:
	_record_stage_step(step_start, label)
	await get_tree().process_frame
	build_profile.frames += 1
	return Time.get_ticks_usec()


func _record_stage_step(step_start: int, label: String) -> void:
	var elapsed := Time.get_ticks_usec() - step_start
	if elapsed > int(build_profile.max_step_usec):
		build_profile.max_step_usec = elapsed
		build_profile.longest_step = label


func _staging_alive() -> bool:
	return is_inside_tree() and not is_queued_for_deletion()


func _begin_build(layout: Dictionary) -> bool:
	generated = false
	_path_steps.clear()
	_path_target = Vector2i(2147483647, 2147483647)
	if not _tiles_are_valid() or not layout.has("_walkable_cells"):
		return false
	_navigation_points.resize(0)
	for portal in exit_doors:
		if is_instance_valid(portal):
			if is_instance_valid(portal.preview):
				portal.preview.free()
			portal.free()
	exit_doors.clear()
	exit_door.hide()
	exit_door.enabled = false
	_passage_plans.clear()
	_exits_planned = false
	if is_instance_valid(_void_boundary):
		_void_boundary.free()
	_void_colliders.clear()
	floor_layer.clear()
	wall_layer.clear()
	layout_id = layout.id
	layout_name = layout.name
	generated_size = Vector2i(layout.width, layout.height)
	return true


func _paint_rows(layout: Dictionary, from_row: int, to_row: int) -> void:
	for y in range(from_row, to_row):
		var row: String = layout.rows[y]
		for x in range(layout.width):
			var cell := Vector2i(x, y)
			match row.substr(x, 1):
				"1": floor_layer.set_cell(cell, floor_source_id, floor_atlas_coords)
				"2": wall_layer.set_cell(cell, wall_source_id, wall_atlas_coords)


func _apply_art(layout: Dictionary) -> void:
	TileArt.apply(floor_layer, wall_layer, hash(layout_id) + floor_art_seed,
		floor_wear_coverage, floor_patch_radius)
	_store_cells(layout)


## Moves sources that exist only in the worker's copy into the shared TileSet, keeping their ids.
func _adopt_new_sources(copy: TileSet, shared: TileSet) -> void:
	var added: Array[int] = []
	for index in range(copy.get_source_count()):
		var source_id := copy.get_source_id(index)
		if not shared.has_source(source_id):
			added.append(source_id)
	for source_id in added:
		var source := copy.get_source(source_id)
		copy.remove_source(source_id)
		shared.add_source(source, source_id)


func _finish_paint_task() -> void:
	if _paint_task >= 0:
		WorkerThreadPool.wait_for_task_completion(_paint_task)
	_paint_task = -1


func _notification(what: int) -> void:
	# A freed room must not leave a worker painting its detached layers.
	if what == NOTIFICATION_PREDELETE:
		_finish_paint_task()
		if _paint_job != null:
			_paint_job.free_layers()
			_paint_job = null


func _store_cells(layout: Dictionary, cells_sorted: bool = false) -> void:
	_walkable_cells = layout._walkable_cells if cells_sorted else Rules.sorted_cells(layout._walkable_cells)
	_floor_cells = layout._floor_cells.duplicate()
	_sector_of.clear()
	# Cells, not world points: the room may be anchored after it is built.
	_manual_enemy_cells.clear()
	for point: Array in layout.get("enemy_spawns", []):
		_manual_enemy_cells.append(Vector2i(int(point[0]), int(point[1])))
	spawn_point.global_position = _world_position(layout._spawn_cell)


func _finish_build() -> void:
	floor_layer.update_internals()
	wall_layer.update_internals()
	_start_streaming()
	generated = true


func _start_streaming() -> void:
	if is_instance_valid(streamer):
		streamer.free()
	# The data layers keep collision; only the streamer draws.
	floor_layer.visible = false
	wall_layer.visible = false
	streamer = StreamedTiles.new()
	streamer.name = "View"
	streamer.clear_depth = FLOOR_CLEAR_DEPTH
	add_child(streamer)
	move_child(streamer, wall_layer.get_index() + 1)
	streamer.setup(floor_layer, wall_layer, _floor_cells.duplicate())
	_player_cell = Vector2i(2147483647, 2147483647)


## Reveals the floor and this floor's passage previews around a world point (the player).
## Cheap when the point stays in the same cell.
func reveal_around(world_point: Vector2) -> void:
	var cell := cell_at(world_point)
	if cell == _player_cell or not is_instance_valid(streamer):
		return
	_player_cell = cell
	if streamer.floor_cells.has(cell):
		streamer.reveal_from([cell])
	for portal: Area2D in exit_doors:
		if is_instance_valid(portal) and is_instance_valid(portal.preview):
			portal.preview.reveal_toward(cell)


func cell_world(cell: Vector2i) -> Vector2:
	return _world_position(cell)


## Every cell this floor stands on: floor "1", walls and closed edges "2".
func occupancy() -> Dictionary:
	var cells := {}
	for cell: Vector2i in wall_layer.get_used_cells():
		cells[cell] = "2"
	for cell: Vector2i in _void_cells:
		cells[cell] = "2"
	for cell: Vector2i in _floor_cells:
		cells[cell] = "1"
	return cells


## Turns cells into walkable floor, for a passage cut or where a grown floor meets its slice.
func open_cells(cells: Array, floor_tile: Array = []) -> void:
	var source := floor_source_id if floor_tile.is_empty() else int(floor_tile[0])
	var coords := floor_atlas_coords if floor_tile.is_empty() else Vector2i(floor_tile[1])
	for cell: Vector2i in cells:
		wall_layer.erase_cell(cell)
		floor_layer.set_cell(cell, source, coords)
		_floor_cells[cell] = true
		if _void_colliders.has(cell):
			_void_colliders[cell].set_deferred("disabled", true)
		if is_instance_valid(streamer):
			streamer.floor_cells[cell] = true
	if is_instance_valid(streamer):
		streamer.refresh_cells(cells)
	_player_cell = Vector2i(2147483647, 2147483647)


## Restores the layout's own tiles on cells opened earlier: walls close the way back.
func seal_cells(cells: Array, layout: Dictionary) -> void:
	for cell: Vector2i in cells:
		var inside := cell.y >= 0 and cell.y < int(layout.height) and cell.x >= 0 and cell.x < int(layout.width)
		var tile := String(layout.rows[cell.y][cell.x]) if inside else "0"
		if tile == "1":
			continue
		floor_layer.erase_cell(cell)
		_floor_cells.erase(cell)
		if is_instance_valid(streamer):
			streamer.floor_cells.erase(cell)
		if tile == "2":
			wall_layer.set_cell(cell, wall_source_id, wall_atlas_coords)
		elif _void_colliders.has(cell):
			_void_colliders[cell].set_deferred("disabled", false)
	if is_instance_valid(streamer):
		streamer.refresh_cells(cells)


## Copies a preview's exact tile art onto this floor where both have the same kind of tile, so
## the previewed slice does not change when it becomes part of this floor. delta maps preview
## cells to this floor's cells.
func adopt_art(floor_art: Dictionary, wall_art: Dictionary, delta: Vector2i) -> void:
	for cell: Vector2i in floor_art:
		var target := cell + delta
		if floor_layer.get_cell_source_id(target) != -1:
			var tile: Array = floor_art[cell]
			floor_layer.set_cell(target, int(tile[0]), Vector2i(tile[1]), int(tile[2]))
	for cell: Vector2i in wall_art:
		var target := cell + delta
		if wall_layer.get_cell_source_id(target) != -1:
			var tile: Array = wall_art[cell]
			wall_layer.set_cell(target, int(tile[0]), Vector2i(tile[1]), int(tile[2]))


## Drawn cells ordered from origin outward, for collapsing the floor progressively.
func collapse_order(origin: Vector2i) -> Array[Vector2i]:
	var cells := {}
	var revealed := {}
	if is_instance_valid(streamer):
		revealed = streamer.revealed_floor()
		for cell: Vector2i in revealed:
			cells[cell] = true
		for cell: Vector2i in streamer.revealed_walls():
			cells[cell] = true
	var depth := Rules.path_depths(revealed, [origin], revealed.size())
	for cell: Vector2i in cells:
		if revealed.has(cell):
			continue
		for direction: Vector2i in Rules.DIRECTIONS:
			if revealed.has(cell + direction) and depth.has(cell + direction):
				depth[cell] = mini(depth.get(cell, revealed.size()), int(depth[cell + direction]) + 1)
	var ordered: Array[Vector2i] = []
	ordered.assign(cells.keys())
	ordered.sort_custom(func(a: Vector2i, b: Vector2i) -> bool:
		var first: int = depth.get(a, revealed.size())
		var second: int = depth.get(b, revealed.size())
		if first != second:
			return first < second
		return (a - origin).length_squared() < (b - origin).length_squared())
	return ordered


func begin_tile_collapse() -> void:
	_tile_collapse = TileCollapse.new()
	_tile_collapse.texture_filter = floor_layer.texture_filter
	add_child(_tile_collapse)


## Keep the visible connector behind the player when its preview is replaced by the new floor.
func take_collapse_tail(preview: Node2D, cells: Array[Vector2i]) -> void:
	if cells.is_empty() or not is_instance_valid(preview):
		return
	var source: TileMapLayer = preview.data_floor
	open_cells(cells)
	for cell: Vector2i in cells:
		var tile := source.get_cell_source_id(cell)
		if tile != -1:
			floor_layer.set_cell(cell, tile, source.get_cell_atlas_coords(cell), source.get_cell_alternative_tile(cell))
	streamer.refresh_cells(cells)
	streamer.reveal_from(cells)


func advance_tile_collapse(delta: float) -> bool:
	_tile_collapse.advance(delta)
	return _tile_collapse.is_finished()


## Detaches rendered floor art before erasing the matching streamed cells.
func drop_cells(cells: Array) -> void:
	if is_instance_valid(streamer):
		if is_instance_valid(_tile_collapse):
			_tile_collapse.emit_tiles(floor_layer, cells)
		streamer.drop(cells)


func set_exits_locked(value: bool) -> void:
	for portal in exit_doors:
		portal.set_locked(value)


func enemy_spawn_positions(start_distance: float, door_distance: float) -> PackedVector2Array:
	var positions := PackedVector2Array()
	var eligible := _sector_of if _exits_planned else _walkable_cells
	for cell: Vector2i in _eligible_spawn_cells(_passage_plans, eligible, start_distance, door_distance):
		positions.append(_world_position(cell))
	return positions


## Spawn positions grouped by the exit sector that owns them, indexed like exit_doors.
func sector_spawn_positions(start_distance: float, door_distance: float) -> Array[PackedVector2Array]:
	var sectors: Array[PackedVector2Array] = []
	for group: Array in _sector_spawn_cells(_passage_plans, _sector_of, start_distance, door_distance):
		var positions := PackedVector2Array()
		for cell: Vector2i in group:
			positions.append(_world_position(cell))
		sectors.append(positions)
	return sectors


func sector_index_at(world_position: Vector2) -> int:
	return int(_sector_of.get(cell_at(world_position), -1))


## Plans the doors in offer order without opening any walls.
func prepare_exits(start_distance: float = Rules.PLAYER_DISTANCE, door_distance: float = Rules.DOOR_DISTANCE) -> void:
	if _exits_planned or slice_source == null:
		return
	_exits_planned = true
	var pieces: Array = slice_source.slice_pieces()
	if pieces.is_empty():
		return
	# A floor may end up without gates; RoomTransition rejects it instead of activating it.
	_plan_exits(pieces, start_distance, door_distance)
	for plan: Dictionary in _passage_plans:
		var portal := exit_door.duplicate(Node.DUPLICATE_SCRIPTS) as Area2D
		portal.name = "Door%d" % (exit_doors.size() + 1)
		add_child(portal)
		portal.global_position = _world_position(plan.opening.mouth)
		portal.set_locked(true)
		exit_doors.append(portal)


## Only keeps passages whose two-piece prefix, the least the destination can be, still has a
## passage of its own; that onward footprint is then kept free of later passages. The proof is
## one hop deep: the onward passage's own destination is proven when that floor is planned.
func _plan_exits(pieces: Array, start_distance: float, door_distance: float) -> void:
	_passage_plans.clear()
	_sector_of.clear()
	var entry := cell_at(spawn_point.global_position)
	var cells := occupancy()
	var reserved := planning_reserved.duplicate()
	# Cells of this floor's passages: what still stands, besides this floor, when one is crossed.
	var claimed := {}
	var entry_depth := Rules.path_depths(_walkable_cells, [entry], MIN_GATE_PATH)
	var tips := Rules.branch_tips(_walkable_cells, entry, Rules.BRANCH_CANDIDATES)
	var tried := {}
	for tip: Dictionary in tips:
		if _passage_plans.size() >= Rules.MAX_BRANCH_EXITS:
			break
		for opening: Dictionary in Rules.outward_openings(cells, _walkable_cells, tip.cell, tip.approach):
			var mouth: Vector2i = opening.mouth
			var key := Vector3i(mouth.x, mouth.y, Rules.DIRECTIONS.find(opening.direction))
			if tried.has(key):
				continue
			tried[key] = true
			var source := Rules.nearest_cell(_walkable_cells, mouth)
			if int(entry_depth.get(source, MIN_GATE_PATH)) < MIN_GATE_PATH or not _gate_is_separated(mouth, source):
				continue
			var trial := _passage_plans.duplicate()
			trial.append({"opening": opening, "landing": opening.outside, "source": source})
			var owners := _sector_owners(trial)
			if not _sectors_have_space(trial, owners, start_distance, door_distance):
				continue
			var plan := _plan_passage(opening, cells, reserved, pieces, true, claimed, start_distance, door_distance)
			if plan.is_empty():
				continue
			plan.source = source
			trial[-1] = plan
			if not _sectors_have_space(trial, owners, start_distance, door_distance):
				continue
			_sector_of = owners
			_commit_plan(plan, reserved, claimed)
			break
	_plan_remote_exits(tips, entry, cells, reserved, claimed, pieces, start_distance, door_distance)


func _commit_plan(plan: Dictionary, reserved: Dictionary, claimed: Dictionary) -> void:
	_passage_plans.append(plan)
	for group: Dictionary in [plan.floor, plan.walls, plan.route]:
		reserved.merge(group)
	# Exactly what a crossing reserves for the other previews (see RoomTransition).
	claimed.merge(plan.floor)
	claimed.merge(plan.walls)
	var onward: Dictionary = plan.onward
	for group: Dictionary in [onward.floor, onward.walls, onward.route]:
		reserved.merge(group)
	plan.erase("onward")


## Adds at most one second door per sector, at a dead end of that sector that is far from its
## door by walking and far from the entry-to-door route. The door joins the existing sector
## (plan.sector) instead of splitting it, so both doors open on the same kill quota. Second
## doors are appended after every primary door, so rewards trim them first when offers run out.
func _plan_remote_exits(tips: Array, entry: Vector2i, cells: Dictionary, reserved: Dictionary,
		claimed: Dictionary, pieces: Array, start_distance: float, door_distance: float) -> void:
	var primaries := _passage_plans.size()
	if primaries == 0 or primaries >= Rules.MAX_BRANCH_EXITS:
		return
	var reach := _walkable_cells.size()
	var from_entry := Rules.path_depths(_walkable_cells, [entry], reach)
	var from_door: Array[Dictionary] = []
	for plan: Dictionary in _passage_plans:
		from_door.append(Rules.path_depths(_walkable_cells, [plan.source], reach))
	var served := {}
	var tried := {}
	for tip: Dictionary in tips:
		if _passage_plans.size() >= Rules.MAX_BRANCH_EXITS:
			return
		for opening: Dictionary in Rules.outward_openings(cells, _walkable_cells, tip.cell, tip.approach):
			var mouth: Vector2i = opening.mouth
			var key := Vector3i(mouth.x, mouth.y, Rules.DIRECTIONS.find(opening.direction))
			if tried.has(key):
				continue
			tried[key] = true
			var source := Rules.nearest_cell(_walkable_cells, mouth)
			var sector := int(_sector_of.get(source, -1))
			if sector < 0 or served.has(sector) or not _is_remote_branch(source, sector, from_entry, from_door[sector]):
				continue
			if not _gate_is_separated(mouth, source):
				continue
			var trial := _passage_plans.duplicate()
			trial.append({"opening": opening, "landing": opening.outside, "source": source, "sector": sector})
			if not _sectors_have_space(trial, _sector_of, start_distance, door_distance):
				continue
			var plan := _plan_passage(opening, cells, reserved, pieces, true, claimed, start_distance, door_distance)
			if plan.is_empty():
				continue
			plan.source = source
			plan.sector = sector
			trial[-1] = plan
			if not _sectors_have_space(trial, _sector_of, start_distance, door_distance):
				continue
			_commit_plan(plan, reserved, claimed)
			served[sector] = true
			break


## Remote means: far from the sector's door by walking, and the walk back to the route from the
## entry to that door is long (tree distance from source to that route).
func _is_remote_branch(source: Vector2i, sector: int, from_entry: Dictionary, from_door: Dictionary) -> bool:
	var to_door := int(from_door.get(source, -1))
	var entry_to_source := int(from_entry.get(source, -1))
	var entry_to_door := int(from_entry.get(Vector2i(_passage_plans[sector].source), -1))
	if to_door < REMOTE_EXIT_PATH or entry_to_source < 0 or entry_to_door < 0:
		return false
	return entry_to_source + to_door - entry_to_door >= 2 * REMOTE_EXIT_DETOUR


## Sectors are owned by primary doors only; a second door shares its primary's sector index.
func sector_count() -> int:
	return _primary_count(_passage_plans)


## Sector index whose clear opens exit_doors[index], or -1.
func exit_sector(index: int) -> int:
	if index < 0 or index >= mini(exit_doors.size(), _passage_plans.size()):
		return -1
	return int(_passage_plans[index].get("sector", index))


static func _primary_count(plans: Array[Dictionary]) -> int:
	var count := 0
	for plan: Dictionary in plans:
		if not plan.has("sector"):
			count += 1
	return count


## Rewards can remove trailing doors; only registered doors ever get a cut or a collider.
func finalize_exits() -> void:
	var wall_collision := wall_layer.tile_set.get_physics_layer_collision_layer(0)
	var tile := float(Rules.TILE_SIZE)
	_passage_plans.resize(exit_doors.size())
	for index in range(exit_doors.size()):
		var portal: Area2D = exit_doors[index]
		if is_instance_valid(portal.gate):
			continue
		var plan := _passage_plans[index]
		var opening: Dictionary = plan.opening
		open_cells(opening.cut, [floor_layer.get_cell_source_id(opening.mouth), floor_layer.get_cell_atlas_coords(opening.mouth)])
		portal.configure_passage(plan, self, tile, wall_collision)
		portal.slice.continuation = plan.continuation
		portal.enabled = true
		portal.show()
	_sector_of = _sector_owners(_passage_plans)


func _gate_is_separated(mouth: Vector2i, source: Vector2i) -> bool:
	if _passage_plans.is_empty():
		return true
	var near := Rules.path_depths(_walkable_cells, [source], MIN_GATE_PATH - 1)
	for plan: Dictionary in _passage_plans:
		if near.has(plan.source) or mouth.distance_squared_to(Vector2i(plan.opening.mouth)) < MIN_GATE_SPACING * MIN_GATE_SPACING:
			return false
	return true


func _sector_owners(plans: Array[Dictionary]) -> Dictionary:
	var sources: Array[Vector2i] = []
	for plan in plans:
		if not plan.has("sector"):
			sources.append(plan.source)
	return Rules.exit_sectors(_walkable_cells, sources)


func _sectors_have_space(plans: Array[Dictionary], owners: Dictionary, start_distance: float, door_distance: float) -> bool:
	return _sectors_fit(plans, owners, start_distance, door_distance, spawn_point.global_position, _manual_enemy_cells)


## origin is the floor's entry in world space; manual lists its authored enemy cells, if any.
func _sectors_fit(plans: Array[Dictionary], owners: Dictionary, start_distance: float, door_distance: float,
		origin: Vector2, manual: Array[Vector2i]) -> bool:
	var sizes := PackedInt32Array()
	sizes.resize(_primary_count(plans))
	for owner: int in owners.values():
		sizes[owner] += 1
	for size: int in sizes:
		if size < MIN_SECTOR_CELLS:
			return false
	for cells: Array in _group_spawn_cells(plans, owners, start_distance, door_distance, origin, manual):
		if cells.is_empty():
			return false
	return true


func _sector_spawn_cells(plans: Array[Dictionary], owners: Dictionary, start_distance: float, door_distance: float) -> Array[Array]:
	return _group_spawn_cells(plans, owners, start_distance, door_distance, spawn_point.global_position, _manual_enemy_cells)


func _group_spawn_cells(plans: Array[Dictionary], owners: Dictionary, start_distance: float, door_distance: float,
		origin: Vector2, manual: Array[Vector2i]) -> Array[Array]:
	var groups: Array[Array] = []
	for _sector in range(_primary_count(plans)):
		groups.append([])
	for cell: Vector2i in _spawn_cells_from(plans, owners, start_distance, door_distance, origin, manual):
		var owner: int = owners[cell]
		groups[owner].append(cell)
	return groups


func _eligible_spawn_cells(plans: Array[Dictionary], eligible: Dictionary, start_distance: float, door_distance: float) -> Array[Vector2i]:
	return _spawn_cells_from(plans, eligible, start_distance, door_distance, spawn_point.global_position, _manual_enemy_cells)


func _spawn_cells_from(plans: Array[Dictionary], eligible: Dictionary, start_distance: float, door_distance: float,
		origin: Vector2, manual: Array[Vector2i]) -> Array[Vector2i]:
	var cells: Array[Vector2i] = []
	var mouths := PackedVector2Array()
	var landings := PackedVector2Array()
	for plan in plans:
		mouths.append(_world_position(plan.opening.mouth))
		landings.append(_world_position(plan.landing))
	var candidates: Array = eligible.keys() if manual.is_empty() else manual
	for cell: Vector2i in candidates:
		if not eligible.has(cell):
			continue
		var point := _world_position(cell)
		if point.distance_squared_to(origin) < start_distance * start_distance:
			continue
		var safe := true
		for index in range(mouths.size()):
			var closest := Geometry2D.get_closest_point_to_segment(point, mouths[index], landings[index])
			if point.distance_squared_to(closest) < door_distance * door_distance:
				safe = false
				break
		if safe:
			cells.append(cell)
	return cells


## with_onward also requires _onward_from_prefix; the found onward plan is kept as plan.onward.
func _plan_passage(opening: Dictionary, cells: Dictionary, reserved: Dictionary, pieces: Array,
		with_onward: bool = false, claimed: Dictionary = {}, start_distance: float = 0.0,
		door_distance: float = 0.0) -> Dictionary:
	var rng := RandomNumberGenerator.new()
	rng.seed = hash([layout_id, opening.mouth, opening.direction])
	for index: int in Rules.shuffled_indices(pieces.size(), rng):
		var piece: Dictionary = pieces[index]
		if not piece._ports.has(Rules.side_facing(-Vector2i(opening.direction))):
			continue
		var plan := Rules.fit_slice(cells, reserved, opening, piece, true)
		if plan.is_empty() or not slice_source.reserve_continuation(plan, index, cells, reserved):
			continue
		if with_onward:
			var onward := _onward_from_prefix(plan, cells, claimed, pieces, start_distance, door_distance)
			if onward.is_empty():
				continue
			plan.onward = onward
		plan.opening = opening
		return plan
	return {}


## A destination always contains its slice and reserved continuation, even when no further
## piece can grow from it. Plans one passage out of that bare prefix, in this floor's cells,
## against what still stands when it is crossed: this floor and its other passages (claimed
## holds their cells). Mirrors the destination's own exit checks; empty means a dead end.
func _onward_from_prefix(plan: Dictionary, cells: Dictionary, claimed: Dictionary, pieces: Array,
		start_distance: float, door_distance: float) -> Dictionary:
	var prefix: Dictionary = plan.prefix
	var delta := Vector2i(plan.offset) - Vector2i(prefix.shift)
	var walkable := Rules.shifted_cells(prefix.walkable, delta)
	var prefix_cells := {}
	for y in range(prefix.rows.size()):
		var row: String = prefix.rows[y]
		for x in range(row.length()):
			if row[x] != "0":
				prefix_cells[Vector2i(x, y) + delta] = row[x]
	# The destination opens its arrival seam before planning its exits.
	for cell: Vector2i in plan.route:
		prefix_cells[cell] = "1"
	var standing := cells.duplicate()
	standing.merge(claimed)
	# The destination pins the slice entry, so its spawn is the plan's entry.
	var entry := Vector2i(plan.offset) + Vector2i(plan.entry)
	var origin := _world_position(entry)
	var manual: Array[Vector2i] = []
	for point: Array in prefix.get("enemy_spawns", []):
		manual.append(Vector2i(int(point[0]), int(point[1])) + delta)
	var depth := Rules.path_depths(walkable, [entry], MIN_GATE_PATH)
	for tip: Dictionary in Rules.branch_tips(walkable, entry, Rules.BRANCH_CANDIDATES):
		for opening: Dictionary in Rules.outward_openings(prefix_cells, walkable, tip.cell, tip.approach):
			var source := Rules.nearest_cell(walkable, opening.mouth)
			if int(depth.get(source, MIN_GATE_PATH)) < MIN_GATE_PATH:
				continue
			var trial: Array[Dictionary] = [{"opening": opening, "landing": opening.outside, "source": source}]
			var owners := Rules.exit_sectors(walkable, [source])
			if not _sectors_fit(trial, owners, start_distance, door_distance, origin, manual):
				continue
			var onward := _plan_passage(opening, prefix_cells, standing, pieces)
			if onward.is_empty():
				continue
			onward.source = source
			trial[0] = onward
			if _sectors_fit(trial, owners, start_distance, door_distance, origin, manual):
				return onward
	return {}


## Moves the whole room so that its entry cell sits on world_point.
func anchor_entry_at(world_point: Vector2) -> void:
	global_position += world_point - spawn_point.global_position
	_path_target = Vector2i(2147483647, 2147483647)
	_navigation_points.resize(0)


## Takes the room out of physics so a newer floor can occupy the same space.
func retire() -> void:
	set_exits_locked(true)
	for portal: Area2D in exit_doors:
		portal.enabled = false
		portal.hide()
	floor_layer.collision_enabled = false
	wall_layer.collision_enabled = false
	# Disabled collision objects (void edges, gates, parked enemies) leave the physics space.
	process_mode = Node.PROCESS_MODE_DISABLED


func cell_at(world_point: Vector2) -> Vector2i:
	return floor_layer.local_to_map(floor_layer.to_local(world_point))


func _world_position(cell: Vector2i) -> Vector2:
	return floor_layer.to_global(floor_layer.map_to_local(cell))


## One search shared by all enemies, rebuilt when the target changes tiles.
func pursuit_point(origin: Vector2, target: Vector2) -> Vector2:
	var target_cell := floor_layer.local_to_map(floor_layer.to_local(target))
	if target_cell != _path_target:
		_path_target = target_cell
		var goal := _nearest_walkable(target_cell)
		_path_steps = {goal: goal}
		var queue: Array[Vector2i] = [goal]
		var cursor := 0
		while cursor < queue.size():
			var cell := queue[cursor]
			cursor += 1
			for direction: Vector2i in [Vector2i.UP, Vector2i.RIGHT, Vector2i.DOWN, Vector2i.LEFT]:
				var neighbor := cell + direction
				if _walkable_cells.has(neighbor) and not _path_steps.has(neighbor):
					_path_steps[neighbor] = cell
					queue.append(neighbor)
	var from := floor_layer.local_to_map(floor_layer.to_local(origin))
	if not _walkable_cells.has(from):
		return _world_position(_nearest_walkable(from))
	var next: Vector2i = _path_steps.get(from, from)
	return target if next == from else _world_position(next)


func _nearest_walkable(cell: Vector2i) -> Vector2i:
	if _walkable_cells.has(cell):
		return cell
	var nearest := cell
	var distance := INF
	for candidate: Vector2i in _walkable_cells:
		var candidate_distance := Vector2(candidate - cell).length_squared()
		if candidate_distance < distance:
			distance = candidate_distance
			nearest = candidate
	return nearest


## World centers of every walkable cell, cached until the room is rebuilt or moved.
func navigation_points() -> PackedVector2Array:
	if _navigation_points.size() != _walkable_cells.size():
		_navigation_points.resize(0)
		for cell: Vector2i in _walkable_cells:
			_navigation_points.append(_world_position(cell))
	return _navigation_points


func navigation_path(origin: Vector2, destination: Vector2) -> PackedVector2Array:
	# Reuse the same walkable cells and reverse search as ordinary pursuit.
	pursuit_point(origin, destination)
	var from := _nearest_walkable(floor_layer.local_to_map(floor_layer.to_local(origin)))
	var goal := _nearest_walkable(floor_layer.local_to_map(floor_layer.to_local(destination)))
	var points := PackedVector2Array()
	if not _path_steps.has(from):
		return points
	points.append(_world_position(from))
	while from != goal:
		var next: Vector2i = _path_steps.get(from, from)
		if next == from:
			return PackedVector2Array()
		from = next
		points.append(_world_position(from))
	points.append(destination)
	return points


## Closes every floor edge that faces empty space, in one call.
func _close_void_edges(floor_cells: Dictionary) -> void:
	var border := _void_border(floor_cells)
	_add_void_shapes(border, 0, border.size())


## Empty space has no artwork, but must not become a walkable exit from the map.
## Creates the boundary body and returns the void cells that need a collider.
func _void_border(floor_cells: Dictionary) -> Array[Vector2i]:
	_void_boundary = StaticBody2D.new()
	_void_boundary.name = "VoidBoundary"
	_void_boundary.collision_layer = wall_layer.tile_set.get_physics_layer_collision_layer(0)
	_void_boundary.collision_mask = wall_layer.tile_set.get_physics_layer_collision_mask(0)
	floor_layer.add_child(_void_boundary)
	var border := {}
	for cell: Vector2i in floor_cells:
		for dy in range(-1, 2):
			for dx in range(-1, 2):
				var neighbor := cell + Vector2i(dx, dy)
				if not floor_cells.has(neighbor) and wall_layer.get_cell_source_id(neighbor) == -1:
					border[neighbor] = true
	var cells: Array[Vector2i] = []
	cells.assign(border.keys())
	_void_cells = cells
	return cells


func _add_void_shapes(cells: Array[Vector2i], from_index: int, to_index: int) -> void:
	if _void_shape == null:
		_void_shape = RectangleShape2D.new()
		_void_shape.size = Vector2(floor_layer.tile_set.tile_size)
	for index in range(from_index, to_index):
		var cell := cells[index]
		var collision := CollisionShape2D.new()
		collision.shape = _void_shape
		collision.position = floor_layer.map_to_local(cell)
		_void_boundary.add_child(collision)
		_void_colliders[cell] = collision


func _tiles_are_valid() -> bool:
	if not _has_tile(floor_layer.tile_set, floor_source_id, floor_atlas_coords):
		push_error("GeneratedRoom: configure o tile de Floor no Inspector.")
		return false
	if not _has_tile(wall_layer.tile_set, wall_source_id, wall_atlas_coords):
		push_error("GeneratedRoom: configure o tile de Walls no Inspector.")
		return false
	if floor_layer.tile_set.tile_size != Vector2i.ONE * Rules.TILE_SIZE:
		push_error("GeneratedRoom: o contrato de peças usa tiles de 32 × 32 px.")
		return false
	if floor_layer.tile_set.tile_size != wall_layer.tile_set.tile_size or not floor_layer.transform.is_equal_approx(wall_layer.transform):
		push_error("GeneratedRoom: Floor e Walls precisam do mesmo tamanho de célula e Transform.")
		return false
	if wall_layer.tile_set.get_physics_layers_count() == 0:
		push_error("GeneratedRoom: Walls precisa de uma camada de colisão.")
		return false
	return true


func _has_tile(tiles: TileSet, source_id: int, atlas_coords: Vector2i) -> bool:
	if tiles == null or not tiles.has_source(source_id):
		return false
	var source := tiles.get_source(source_id) as TileSetAtlasSource
	return source != null and source.has_tile(atlas_coords)
