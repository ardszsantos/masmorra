extends RefCounted
## Encounter-owned view of one GeneratedRoom sector. Never infer an enemy's
## sector from its position: the spawner supplies the owning exit index.

const Room = preload("res://scripts/gameplay/generated_room.gd")
const EDGES: Array[Vector2i] = [Vector2i.UP, Vector2i.RIGHT, Vector2i.DOWN, Vector2i.LEFT]
const EDGE_INSET := 0.05

var _room: Room
var _cells: Dictionary = {}
var _steps: Dictionary = {}


func _init(room: Room, sector: int) -> void:
	_room = room
	for cell: Vector2i in room._sector_of:
		if room._sector_of[cell] == sector:
			_cells[cell] = true


func contains(point: Vector2) -> bool:
	return is_instance_valid(_room) and _cells.has(_room.cell_at(point))


func navigation_points() -> PackedVector2Array:
	var points := PackedVector2Array()
	if is_instance_valid(_room):
		for cell: Vector2i in _cells:
			points.append(_room.cell_world(cell))
	return points


func pursuit_point(origin: Vector2, goal: Vector2) -> Vector2:
	if not contains(origin) or not contains(goal):
		return origin
	var from := _room.cell_at(origin)
	var destination := _room.cell_at(goal)
	_build_steps(destination)
	if from == destination:
		return goal
	if not _steps.has(from):
		return origin
	var next := _room.cell_world(_steps[from])
	# Center first if a direct diagonal into the next cell cuts an outside corner.
	return next if permits_segment(origin, next) else _room.cell_world(from)


func navigation_path(origin: Vector2, goal: Vector2) -> PackedVector2Array:
	var points := PackedVector2Array()
	if not contains(origin) or not contains(goal):
		return points
	var from := _room.cell_at(origin)
	var destination := _room.cell_at(goal)
	_build_steps(destination)
	if not _steps.has(from):
		return points
	points.append(_room.cell_world(from))
	while from != destination:
		from = _steps[from]
		points.append(_room.cell_world(from))
	points.append(goal)
	return points


func _build_steps(destination: Vector2i) -> void:
	if _steps.get(destination) == destination:
		return
	_steps = {destination: destination}
	var queue: Array[Vector2i] = [destination]
	var cursor := 0
	while cursor < queue.size():
		var cell := queue[cursor]
		cursor += 1
		for edge in EDGES:
			var neighbor := cell + edge
			if _cells.has(neighbor) and not _steps.has(neighbor):
				_steps[neighbor] = cell
				queue.append(neighbor)


func permits_segment(origin: Vector2, destination: Vector2) -> bool:
	return _boundary_fraction(origin, destination) >= 1.0 and contains(destination)


func constrain_motion(origin: Vector2, motion: Vector2) -> Vector2:
	if motion.is_zero_approx():
		return Vector2.ZERO
	var fraction := _boundary_fraction(origin, origin + motion)
	if fraction >= 1.0 and contains(origin + motion):
		return motion
	return motion * maxf(0.0, fraction - EDGE_INSET / motion.length())


## Traverse each crossed tile edge, even for a long dash or a diagonal that
## leaves the sector and re-enters it between two otherwise legal endpoints.
func _boundary_fraction(origin: Vector2, destination: Vector2) -> float:
	if not contains(origin):
		return 0.0
	var floor_map := _room.floor_layer
	var tile := Vector2(floor_map.tile_set.tile_size)
	var top_left := floor_map.map_to_local(Vector2i.ZERO) - tile * 0.5
	var from := (floor_map.to_local(origin) - top_left) / tile
	var to := (floor_map.to_local(destination) - top_left) / tile
	var path := to - from
	var cell := _room.cell_at(origin)
	var step := Vector2i(signf(path.x), signf(path.y))
	var increment := Vector2(INF if step.x == 0 else absf(1.0 / path.x),
		INF if step.y == 0 else absf(1.0 / path.y))
	var crossing := Vector2(INF if step.x == 0 else (cell.x + int(step.x > 0) - from.x) / path.x,
		INF if step.y == 0 else (cell.y + int(step.y > 0) - from.y) / path.y)
	while minf(crossing.x, crossing.y) <= 1.0:
		var first := minf(crossing.x, crossing.y)
		if is_equal_approx(crossing.x, crossing.y):
			if not _cells.has(cell + Vector2i(step.x, 0)) or not _cells.has(cell + Vector2i(0, step.y)):
				return first
			cell += step
			crossing += increment
		elif crossing.x < crossing.y:
			cell.x += step.x
			crossing.x += increment.x
		else:
			cell.y += step.y
			crossing.y += increment.y
		if not _cells.has(cell):
			return first
	return 1.0
