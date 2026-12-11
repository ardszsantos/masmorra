extends "res://scripts/gameplay/enemy.gd"
## Predictable obstacle: repeat a room-owned patrol without reacting to the player.

const PatrolRoute = preload("res://scripts/gameplay/triangular_patrol_route.gd")
const Room = preload("res://scripts/gameplay/generated_room.gd")
const ContactDamage = preload("res://scripts/gameplay/contact_damage.gd")
const Feedback = preload("res://scripts/gameplay/triangular_feedback.gd")
const MINIMUM_CIRCUIT_SIDE: float = 240.0
const ROUTE_RETRY_INTERVAL: float = 0.5
const WAYPOINT_EPSILON: float = 0.5

@export_range(240.0, 600.0, 10.0) var circuit_side: float = 280.0
@export_range(0.0, 360.0, 15.0) var circuit_angle: float = 0.0
@export var clockwise: bool = true
## Time spent standing and shaking at each corner of the pattern before the next side.
@export_range(0.0, 1.5, 0.05) var corner_pause_time: float = 0.4

@export_group("Visual")
## Horizontal distance to the next waypoint below which the drawing keeps its facing.
@export_range(0.0, 100.0, 1.0) var facing_dead_zone: float = 10.0

## Walk cycle of the scene's SpriteFrames; its first frame doubles as the standing pose.
const WALK_ANIMATION: StringName = &"walk"
const CORNER_EPSILON: float = 1.0

var _route: PatrolRoute = PatrolRoute.new()
var _pause_remaining: float = 0.0
var _waypoint_index: int = 0
var _joining_circuit: bool = false
var _retry_remaining: float = 0.0
var _stopped: bool = false
var _completed_laps: int = 0
@onready var _visual: AnimatedSprite2D = $Visual
@onready var _collision: CollisionShape2D = $Collision
@onready var _contact: ContactDamage = $MeleeAttack
@onready var _feedback: Feedback = $RouteFeedback


func _ready() -> void:
	super._ready()
	_show_standing()
	_feedback.clear()


func _physics_process(delta: float) -> void:
	if health.dead or _stopped or is_frozen():
		velocity = Vector2.ZERO
		return
	if _resolve_hit_reaction(delta):
		return
	if _route.circuit.is_empty() and not _advance_route_search(delta):
		return
	if _pause_remaining > 0.0:
		_resolve_corner_pause(delta)
		return
	var remaining_distance := maxf(0.0, speed * delta)
	var waypoint_budget := _route.approach.size() + _route.circuit.size() + 1
	while remaining_distance > WAYPOINT_EPSILON and waypoint_budget > 0:
		var points := _route.approach if _joining_circuit else _route.circuit
		var offset := points[_waypoint_index] - global_position
		if offset.length() <= WAYPOINT_EPSILON:
			_advance_waypoint(points)
			waypoint_budget -= 1
			if _pause_remaining > 0.0:
				return
			continue
		var direction := offset.normalized()
		var travel := minf(remaining_distance, offset.length())
		velocity = direction * speed
		var start_transform := _collision.global_transform
		var start_position := global_position
		var motion := direction * travel
		var blocked := not limit_sector_motion(motion).is_equal_approx(motion)
		var collision := move_in_sector(motion)
		_contact.sweep(start_transform, global_position - start_position)
		if health.dead or _stopped or is_queued_for_deletion():
			return
		if collision != null or blocked:
			# Rebuild for changed geometry instead of repeatedly bumping the same wall.
			_route.circuit.clear()
			_route.approach.clear()
			_feedback.clear()
			_retry_remaining = ROUTE_RETRY_INTERVAL
			velocity = Vector2.ZERO
			return
		remaining_distance = maxf(0.0, remaining_distance - travel)
		if travel >= offset.length() - WAYPOINT_EPSILON:
			_advance_waypoint(points)
			waypoint_budget -= 1
			if _pause_remaining > 0.0:
				return


## Start or continue the patrol search; true once a route is ready to follow.
## The body stays still while searching, so a paused search sees the same geometry.
func _advance_route_search(delta: float) -> bool:
	var room := navigation_room as Room
	if _route.searching:
		_route.resume(PatrolRoute.shared_deadline())
	else:
		velocity = Vector2.ZERO
		_retry_remaining = maxf(0.0, _retry_remaining - delta)
		if _retry_remaining > 0.0:
			return false
		# Resolve an initial overlap before using this position as a patrol origin.
		move_in_sector(Vector2.ZERO)
		_route.begin(self, room, maxf(MINIMUM_CIRCUIT_SIDE, circuit_side), deg_to_rad(circuit_angle),
			clockwise, PatrolRoute.shared_deadline())
	if _route.searching:
		velocity = Vector2.ZERO
		return false
	if not _route.succeeded:
		_retry_remaining = ROUTE_RETRY_INTERVAL
		return false
	_waypoint_index = 0
	_joining_circuit = not _route.approach.is_empty()
	if _joining_circuit:
		_face(_route.approach[0])
	else:
		_enter_pattern()
	return true


## Walks while travelling and stands on the first frame while still, never rotated.
## Facing only changes at waypoints (see `_face`), never mid-stride.
func _process(_delta: float) -> void:
	var still: bool = _stopped or health.dead or is_frozen() or is_hitstunned() \
		or _pause_remaining > 0.0 or velocity.is_zero_approx()
	if still:
		_show_standing()
		return
	if not _visual.is_playing():
		_visual.play(WALK_ANIMATION)


## Mirror horizontally toward a target, since every drawing faces right.
func _face(target: Vector2) -> void:
	var horizontal := target.x - global_position.x
	if absf(horizontal) > facing_dead_zone:
		_visual.flip_h = horizontal < 0.0


func _show_standing() -> void:
	if _visual.is_playing() or _visual.frame != 0:
		_visual.stop()
		_visual.frame = 0


func _advance_waypoint(points: PackedVector2Array) -> void:
	var reached := points[_waypoint_index]
	_waypoint_index += 1
	if _waypoint_index >= points.size():
		_waypoint_index = 0
		if _joining_circuit:
			_joining_circuit = false
			_enter_pattern()
			return
		_completed_laps += 1
	var next_points := _route.approach if _joining_circuit else _route.circuit
	if not _joining_circuit and _is_corner(reached):
		_begin_corner_pause()
	_face(next_points[_waypoint_index])


## The approach ended on the pattern's first corner: pause there before the first side.
func _enter_pattern() -> void:
	_begin_corner_pause()
	_face(_route.circuit[_waypoint_index])


## Corners are the triangle's vertices; other circuit points are wall detours.
func _is_corner(point: Vector2) -> bool:
	for vertex in _route.vertices:
		if vertex.distance_to(point) <= CORNER_EPSILON:
			return true
	return false


func _begin_corner_pause() -> void:
	if corner_pause_time <= 0.0:
		return
	_pause_remaining = corner_pause_time
	velocity = Vector2.ZERO
	_feedback.set_contracting(true)


func _resolve_corner_pause(delta: float) -> void:
	velocity = Vector2.ZERO
	_pause_remaining = maxf(0.0, _pause_remaining - delta)
	if _pause_remaining <= 0.0:
		_feedback.set_contracting(false)


func stop_combat() -> void:
	super.stop_combat()
	_stopped = true
	_pause_remaining = 0.0
	_show_standing()
	_feedback.clear()


func _die() -> void:
	stop_combat()
	super._die()
