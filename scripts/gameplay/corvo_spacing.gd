extends Area2D
## Keeps Corvos from stacking inside each other.
##
## Hunt steering yields before moving into a neighbour. Applying a separate
## nudge after that same pursuit step makes a blocked flock keep undoing its
## own separation, especially at a wall corner.

const SPACING_GROUP := &"corvo_spacing"

## Center-to-center distance the Corvos try to keep between each other.
@export_range(20.0, 200.0, 1.0) var spacing_distance: float = 56.0
## Push speed when two centers coincide; scales down linearly with overlap.
@export_range(50.0, 1000.0, 10.0) var separation_speed: float = 280.0

var _neighbours: Array[CharacterBody2D] = []
var _steered_frame: int = -1
var _wall_probe := KinematicCollision2D.new()
var _lane_start := Vector2.ZERO
var _lane_end := Vector2.ZERO
var _lane_reserved: bool = false
var _waiting_since: int = -1
var _last_request_frame: int = -1
var _lane_yield := Vector2.ZERO
@onready var _host: CharacterBody2D = get_parent() as CharacterBody2D


func _ready() -> void:
	assert(_host != null, "CorvoSpacing must be a direct child of a CharacterBody2D.")
	_host.add_to_group(SPACING_GROUP)
	body_entered.connect(_on_body_entered)
	body_exited.connect(_on_body_exited)


func _exit_tree() -> void:
	_neighbours.clear()
	release_dash_lane()


func _on_body_entered(body: Node2D) -> void:
	var other := body as CharacterBody2D
	if other != null and other != _host and other.is_in_group(SPACING_GROUP) and not _neighbours.has(other):
		_neighbours.append(other)


func _on_body_exited(body: Node2D) -> void:
	var other := body as CharacterBody2D
	if other != null:
		_neighbours.erase(other)


## Children process after their parent, so this runs once the host has moved.
func _physics_process(delta: float) -> void:
	# A committed bird must stay on its telegraph. Its neighbours can yield instead.
	if _lane_reserved or _steered_frame == Engine.get_physics_frames() or _neighbours.is_empty() or not _host_can_be_pushed():
		return
	var push := Vector2.ZERO
	for other in _neighbours:
		if not is_instance_valid(other) or other.is_queued_for_deletion():
			continue
		push += _push_from(other)
	if push.is_zero_approx():
		return
	_move_host(push.limit_length(separation_speed) * delta)


func try_reserve_dash_lane(endpoint: Vector2) -> bool:
	var frame := Engine.get_physics_frames()
	if _last_request_frame < frame - 1 or _waiting_since < 0:
		_waiting_since = frame
	_last_request_frame = frame
	_lane_start = _host.global_position
	_lane_end = endpoint
	_lane_yield = Vector2.ZERO
	var blocked := false
	for body in get_tree().get_nodes_in_group(SPACING_GROUP):
		if body == _host or body.is_queued_for_deletion() or body.get_parent() != _host.get_parent():
			continue
		var other = body.get_node_or_null("Spacing")
		if other == null:
			continue
		var reserved: bool = other._lane_reserved
		# Follow-ups keep burst priority. New bursts yield to older requests
		# on the same lane so physics process order cannot starve the flock.
		var older_request: bool = not _lane_reserved and other._last_request_frame >= frame - 1 \
			and other._waiting_since >= 0 and (other._waiting_since < _waiting_since \
			or (other._waiting_since == _waiting_since and body.get_instance_id() < _host.get_instance_id()))
		if not reserved and not older_request:
			continue
		var distance_squared := _segment_distance_squared(
			_lane_start, _lane_end, other._lane_start, other._lane_end)
		var clearance := maxf(spacing_distance, other.spacing_distance)
		if distance_squared >= clearance * clearance:
			continue
		blocked = true
		if reserved:
			_yield_from_lane(other._lane_start, other._lane_end)
	_lane_reserved = not blocked
	if _lane_reserved:
		_waiting_since = -1
	return _lane_reserved


static func _segment_distance_squared(a: Vector2, b: Vector2, c: Vector2, d: Vector2) -> float:
	if Geometry2D.segment_intersects_segment(a, b, c, d) != null:
		return 0.0
	# Endpoint projections also cover parallel, collinear and zero-length lanes.
	return minf(
		minf(a.distance_squared_to(_project_to_segment(a, c, d)), b.distance_squared_to(_project_to_segment(b, c, d))),
		minf(c.distance_squared_to(_project_to_segment(c, a, b)), d.distance_squared_to(_project_to_segment(d, a, b))))


static func _project_to_segment(point: Vector2, start: Vector2, end: Vector2) -> Vector2:
	var axis := end - start
	var length_squared := axis.length_squared()
	if length_squared == 0.0:
		return start
	return start + axis * clampf((point - start).dot(axis) / length_squared, 0.0, 1.0)


func release_dash_lane() -> void:
	_lane_reserved = false
	_waiting_since = -1
	_lane_yield = Vector2.ZERO


func waiting_motion(delta: float) -> Vector2:
	return _lane_yield.limit_length(separation_speed * delta)


func _yield_from_lane(start: Vector2, end: Vector2) -> void:
	var closest := _project_to_segment(_lane_start, start, end)
	var offset := _lane_start - closest
	var distance := offset.length()
	if distance >= spacing_distance:
		return
	var away := offset.normalized()
	if distance < 0.5:
		away = (end - start).normalized().orthogonal()
		if away.is_zero_approx():
			away = Vector2.RIGHT
		if _host.get_instance_id() % 2 == 0:
			away = -away
	_lane_yield += away * (spacing_distance - distance)


func steer_hunt(motion: Vector2, delta: float) -> Vector2:
	_steered_frame = Engine.get_physics_frames()
	if _neighbours.is_empty():
		return motion
	# Resolve the wall first: steering against an intended movement the wall
	# would prevent can otherwise invent a different lateral step every frame.
	var desired := _wall_slide(motion)
	# Leave a two-body step of slack inside the sensor, so a neighbour does not
	# repeatedly enter and exit detection while both birds are yielding.
	var clearance := maxf(0.0, spacing_distance - motion.length() * 2.0)
	for other in _neighbours:
		if not is_instance_valid(other) or other.is_queued_for_deletion():
			continue
		var offset := _host.global_position - other.global_position
		var distance := offset.length()
		if distance >= spacing_distance:
			continue
		var away := _away_direction(other, offset, distance)
		# Brake before entering the reserved space. Do not push away throughout
		# that space: the next pursuit step would simply undo the correction.
		var normal_motion := desired.dot(away)
		var minimum_motion := minf(clearance - distance, separation_speed * delta)
		if normal_motion < minimum_motion:
			desired += away * (minimum_motion - normal_motion)
	# A step smaller than entering and leaving contact tolerance is not
	# progress. Rest instead of alternating recovery directions in a corner.
	return Vector2.ZERO if desired.length() <= _host.safe_margin * 2.0 else desired


func _wall_slide(motion: Vector2) -> Vector2:
	if not _host.test_move(_host.global_transform, motion, _wall_probe):
		return motion
	var slide := _wall_probe.get_travel() + _wall_probe.get_remainder().slide(_wall_probe.get_normal())
	if _host.test_move(_host.global_transform, slide, _wall_probe):
		return _wall_probe.get_travel()
	return slide


func _host_can_be_pushed() -> bool:
	if _host.health.dead or not _host.is_physics_processing():
		return false
	return not _host.is_frozen() and not _host.is_hitstunned()


func _push_from(other: CharacterBody2D) -> Vector2:
	var offset := _host.global_position - other.global_position
	var distance := offset.length()
	if distance >= spacing_distance:
		return Vector2.ZERO
	var overlap := 1.0 - distance / spacing_distance
	return _away_direction(other, offset, distance) * separation_speed * overlap


## Coincident centers have no direction; derive one from the pair's ids so both
## Corvos agree on the split axis and push in exactly opposite directions.
func _away_direction(other: CharacterBody2D, offset: Vector2, distance: float) -> Vector2:
	if distance > 0.5:
		return offset / distance
	var own_id := _host.get_instance_id()
	var other_id := other.get_instance_id()
	var pair_angle := float(absi(mini(own_id, other_id) ^ maxi(own_id, other_id)) % 360) * PI / 180.0
	var direction := Vector2.from_angle(pair_angle)
	return direction if own_id < other_id else -direction


## Slide once along a wall so Corvos pinned against it can still spread apart.
func _move_host(motion: Vector2) -> void:
	var collision: KinematicCollision2D = _host.move_in_sector(motion)
	if collision == null:
		return
	var remainder := collision.get_remainder().slide(collision.get_normal())
	# Release the result so the engine can reuse it instead of allocating another.
	collision = null
	if not remainder.is_zero_approx():
		_host.move_in_sector(remainder)
