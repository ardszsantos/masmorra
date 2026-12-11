extends RefCounted
## Find a full-sized triangle first; route its checkpoints around walls if needed.
## The search is resumable: it pauses at work checkpoints once the caller's time
## slice ends and continues on the next `resume()`, so many patrols starting in the
## same frame spread their cost instead of stalling it. Results match a one-shot search.

const Room = preload("res://scripts/gameplay/generated_room.gd")
const SectorNavigation = preload("res://scripts/gameplay/enemy_sector_navigation.gd")
const ROTATION_COUNT: int = 12
const MAX_SEARCH_ORIGINS: int = 32
const MINIMUM_SPAN_FRACTION: float = 0.75
const POINT_EPSILON: float = 0.5
## Time per physics frame that all patrol searches share.
const SHARED_SLICE_USEC: int = 2000

static var _shared_slice_frame: int = -1
static var _shared_slice_deadline_usec: int = 0

## Emitted when the owner grants another time slice to a paused search.
signal _slice_granted

var vertices := PackedVector2Array()
var circuit := PackedVector2Array()
var approach := PackedVector2Array()
## True while a search started by `begin()` has not finished.
var searching: bool = false
## Result of the last finished search.
var succeeded: bool = false

var _deadline_usec: int = 0
var _has_room: bool = false
var _room: Room
var _sector: SectorNavigation
var _body: CharacterBody2D
var _collision: CollisionShape2D
var _query: PhysicsShapeQueryParameters2D


## End of this physics frame's slice shared by every search (Time.get_ticks_usec).
## The first search to ask in a frame opens the slice; later ones use what remains.
static func shared_deadline() -> int:
	var frame := Engine.get_physics_frames()
	if frame != _shared_slice_frame:
		_shared_slice_frame = frame
		_shared_slice_deadline_usec = Time.get_ticks_usec() + SHARED_SLICE_USEC
	return _shared_slice_deadline_usec


## Start a search that may run until `deadline_usec` (Time.get_ticks_usec) this call.
## A search waits while the slice is spent; earlier searches finish and free it.
func begin(body: CharacterBody2D, room: Room, side: float, angle: float, clockwise: bool, deadline_usec: int) -> void:
	searching = true
	succeeded = false
	_set_slice(deadline_usec)
	_run(body, room, side, angle, clockwise)


## Continue a paused search with a new time slice.
func resume(deadline_usec: int) -> void:
	if not searching:
		return
	_set_slice(deadline_usec)
	_slice_granted.emit()


func _set_slice(deadline_usec: int) -> void:
	_deadline_usec = deadline_usec


func _run(body: CharacterBody2D, room: Room, side: float, angle: float, clockwise: bool) -> void:
	var result: bool = await _build(body, room, side, angle, clockwise)
	_room = null
	_sector = null
	_body = null
	_collision = null
	_query = null
	succeeded = result
	searching = false


## Pause until a slice with time left arrives. Returns false when the search's
## room or body is gone and the search must stop. Progress is guaranteed per frame:
## the search that opens the shared slice always has time for work.
func _checkpoint() -> bool:
	while Time.get_ticks_usec() >= _deadline_usec:
		await _slice_granted
	return is_instance_valid(_body) and (not _has_room or is_instance_valid(_room))


func _build(body: CharacterBody2D, room: Room, side: float, angle: float, clockwise: bool) -> bool:
	vertices.clear()
	circuit.clear()
	approach.clear()
	_body = body
	_room = room
	_sector = body.get("sector_navigation") as SectorNavigation
	_has_room = room != null
	_collision = body.get_node("Collision") as CollisionShape2D
	# One query shared by every position check of this search.
	_query = PhysicsShapeQueryParameters2D.new()
	_query.shape = _collision.shape
	_query.collision_mask = body.collision_mask
	_query.exclude = [body.get_rid()]
	_query.margin = body.safe_margin
	if not await _checkpoint():
		return false
	var origins := _search_origins(body.global_position, room, side)
	var turn_sign := 1.0 if clockwise else -1.0
	for origin in origins:
		if not await _checkpoint():
			return false
		# Every rotation shares the origin vertex; a blocked origin rejects them all.
		if not _position_clear(body, origin):
			continue
		for index in range(ROTATION_COUNT):
			if not await _checkpoint():
				return false
			var rotation := angle + TAU * float(index) / float(ROTATION_COUNT)
			var first := Vector2(side, 0.0).rotated(rotation)
			var second := Vector2(side * 0.5, side * sqrt(3.0) * 0.5 * turn_sign).rotated(rotation)
			var triangle := PackedVector2Array([origin, origin + first, origin + second])
			if not _triangle_clear(body, triangle):
				continue
			var entry: PackedVector2Array = await _path(body, room, body.global_position, origin)
			if entry.is_empty() and body.global_position.distance_to(origin) > POINT_EPSILON:
				continue
			vertices = triangle
			approach = entry
			circuit = PackedVector2Array([triangle[1], triangle[2], triangle[0]])
			return true
	return await _build_navigated_circuit(body, room, side, angle, turn_sign)


func _search_origins(origin: Vector2, room: Room, side: float) -> Array[Vector2]:
	var result: Array[Vector2] = [origin]
	if not is_instance_valid(room):
		for index in range(ROTATION_COUNT):
			result.append(origin + Vector2.from_angle(TAU * float(index) / float(ROTATION_COUNT)) * side * 0.5)
		return result
	var points: Array[Vector2] = []
	var buckets: Dictionary = {}
	var spacing := side * 0.4
	for point in (_sector.navigation_points() if _sector != null else room.navigation_points()):
		var bucket := Vector2i(floori(point.x / spacing), floori(point.y / spacing))
		if not buckets.has(bucket):
			buckets[bucket] = true
			points.append(point)
	points.sort_custom(func(left: Vector2, right: Vector2) -> bool:
		return origin.distance_squared_to(left) < origin.distance_squared_to(right))
	var near_count := mini(MAX_SEARCH_ORIGINS / 2, points.size())
	for index in range(near_count):
		result.append(points[index])
	var remaining := points.size() - near_count
	var far_count := mini(MAX_SEARCH_ORIGINS - near_count, remaining)
	for index in range(far_count):
		var sample := near_count + index * remaining / far_count
		result.append(points[sample])
	return result


## The origin (vertex 0) is checked by the caller before any rotation.
func _triangle_clear(body: CharacterBody2D, triangle: PackedVector2Array) -> bool:
	for index in range(3):
		if index > 0 and not _position_clear(body, triangle[index]):
			return false
		if not _segment_clear(body, triangle[index], triangle[(index + 1) % 3]):
			return false
	return true


func _position_clear(body: CharacterBody2D, point: Vector2) -> bool:
	if _sector != null and not _sector.contains(point):
		return false
	var transform := _collision.global_transform
	transform.origin += point - body.global_position
	_query.transform = transform
	return body.get_world_2d().direct_space_state.intersect_shape(_query, 1).is_empty()


func _segment_clear(body: CharacterBody2D, origin: Vector2, destination: Vector2) -> bool:
	if _sector != null and not _sector.permits_segment(origin, destination):
		return false
	var transform := body.global_transform
	transform.origin = origin
	return not body.test_move(transform, destination - origin, null, body.safe_margin, true)


func _path(body: CharacterBody2D, room: Room, origin: Vector2, destination: Vector2) -> PackedVector2Array:
	if origin.distance_to(destination) <= POINT_EPSILON:
		return PackedVector2Array()
	if _segment_clear(body, origin, destination):
		return PackedVector2Array([destination])
	if not is_instance_valid(room):
		return PackedVector2Array()
	if not await _checkpoint():
		return PackedVector2Array()
	var raw := _sector.navigation_path(origin, destination) if _sector != null else room.navigation_path(origin, destination)
	var result := PackedVector2Array()
	var cursor := origin
	var next_index: int = 0
	# Skip grid points whenever the entire body can take a straight shortcut.
	while next_index < raw.size():
		if not await _checkpoint():
			return PackedVector2Array()
		var reachable: int = -1
		for index in range(raw.size() - 1, next_index - 1, -1):
			if _segment_clear(body, cursor, raw[index]):
				reachable = index
				break
		if reachable < 0:
			return PackedVector2Array()
		if cursor.distance_to(raw[reachable]) > POINT_EPSILON:
			result.append(raw[reachable])
		cursor = raw[reachable]
		next_index = reachable + 1
	return result


func _build_navigated_circuit(body: CharacterBody2D, room: Room, side: float, angle: float, turn_sign: float) -> bool:
	if not is_instance_valid(room):
		return false
	var candidates: Array[Vector2] = []
	for point in (_sector.navigation_points() if _sector != null else room.navigation_points()):
		candidates.append(point)
	var origin := body.global_position
	var desired_second := origin + Vector2(side, 0.0).rotated(angle)
	candidates.sort_custom(func(left: Vector2, right: Vector2) -> bool:
		return desired_second.distance_squared_to(left) < desired_second.distance_squared_to(right))
	var second := Vector2.INF
	var outward := PackedVector2Array()
	for point in candidates:
		if point.distance_to(origin) < side * MINIMUM_SPAN_FRACTION:
			continue
		if not await _checkpoint():
			return false
		var path: PackedVector2Array = await _path(body, room, origin, point)
		if not path.is_empty():
			second = point
			outward = path
			break
	if not second.is_finite():
		# A spawn in the middle of a corridor may be close to both ends.
		# Join one end before choosing the other, preserving a useful patrol span.
		candidates.sort_custom(func(left: Vector2, right: Vector2) -> bool:
			return origin.distance_squared_to(left) > origin.distance_squared_to(right))
		for point in candidates:
			if not await _checkpoint():
				return false
			var entry: PackedVector2Array = await _path(body, room, origin, point)
			if entry.is_empty():
				continue
			origin = point
			approach = entry
			break
		for point in candidates:
			if point.distance_to(origin) < side * MINIMUM_SPAN_FRACTION:
				continue
			if not await _checkpoint():
				return false
			var path: PackedVector2Array = await _path(body, room, origin, point)
			if not path.is_empty():
				second = point
				outward = path
				break
		if not second.is_finite():
			approach.clear()
			return false
	var heading := (second - origin).normalized()
	var perpendicular := Vector2(-heading.y, heading.x)
	var desired_third := (origin + second) * 0.5 + perpendicular * side * sqrt(3.0) * 0.5 * turn_sign
	candidates.sort_custom(func(left: Vector2, right: Vector2) -> bool:
		return desired_third.distance_squared_to(left) < desired_third.distance_squared_to(right))
	for point in candidates:
		if point.distance_to(origin) < side * MINIMUM_SPAN_FRACTION or point.distance_to(second) < side * MINIMUM_SPAN_FRACTION:
			continue
		if not await _checkpoint():
			return false
		var next: PackedVector2Array = await _path(body, room, second, point)
		if next.is_empty():
			continue
		var home: PackedVector2Array = await _path(body, room, point, origin)
		if home.is_empty():
			continue
		vertices = PackedVector2Array([origin, second, point])
		circuit.append_array(outward)
		circuit.append_array(next)
		circuit.append_array(home)
		return true
	# A corridor cannot contain a broad triangle: cover its full useful span.
	# Three checkpoints still repeat, with wall-safe detours between them.
	var home: PackedVector2Array = await _path(body, room, second, origin)
	if home.is_empty():
		return false
	var checkpoint := _insert_midpoint(origin, outward)
	vertices = PackedVector2Array([origin, checkpoint, second])
	circuit.append_array(outward)
	circuit.append_array(home)
	return true


func _insert_midpoint(origin: Vector2, path: PackedVector2Array) -> Vector2:
	var length: float = 0.0
	var previous := origin
	for point in path:
		length += previous.distance_to(point)
		previous = point
	var remaining := length * 0.5
	previous = origin
	for index in range(path.size()):
		var distance := previous.distance_to(path[index])
		if remaining <= distance:
			var midpoint := previous.move_toward(path[index], remaining)
			path.insert(index, midpoint)
			return midpoint
		remaining -= distance
		previous = path[index]
	return origin
