extends Node2D
## Nonblocking body contact, including the swept path of each rush step.

## Emitted after this contact damages a player.
signal hit_landed(body: Node)

@export var damage: float = 10.0
@export_range(0.05, 5.0, 0.05) var interval: float = 0.6
## Distance beyond this body's own shape reach at which physics queries start.
## Must cover the target's collision extent plus one physics step of its movement.
@export_range(64.0, 512.0, 1.0) var broad_phase_padding: float = 128.0
var _remaining: float = 0.0
var _query := PhysicsShapeQueryParameters2D.new()
var _ray := PhysicsRayQueryParameters2D.new()
@onready var _body: CharacterBody2D = get_parent()
@onready var _collision: CollisionShape2D = $"../Collision"
@onready var _health: Node = $"../Health"


func _ready() -> void:
	_query.collision_mask = 4
	# Only a subpixel tolerance for bodies separated by the physics safe margin.
	_query.margin = 0.1
	_ray.collision_mask = 1


func _physics_process(delta: float) -> void:
	if _body.has_method("is_frozen") and _body.is_frozen():
		return
	_remaining = maxf(0.0, _remaining - delta)
	if _remaining > 0.0 or _health.dead:
		return
	var current := _collision.global_transform
	if not _target_may_be_reached(current, 0.0):
		return
	_query.shape = _collision.shape
	_query.transform = current
	for result in _body.get_world_2d().direct_space_state.intersect_shape(_query):
		try_hit(result.collider)

func sweep(start: Transform2D, motion: Vector2) -> void:
	if _body.has_method("is_frozen") and _body.is_frozen():
		return
	if not is_physics_processing() or _remaining > 0.0 or _health.dead:
		return
	if not _target_may_be_reached(start, motion.length()):
		return
	_query.shape = _collision.shape
	_query.transform = start
	var space := _body.get_world_2d().direct_space_state
	# cast_motion ignores bodies already overlapping at the start.
	for result in space.intersect_shape(_query):
		try_hit(result.collider)
	_query.motion = motion
	var fractions := space.cast_motion(_query)
	if fractions[0] < 1.0:
		_query.transform.origin += motion * fractions[1]
	else:
		_query.transform.origin += motion
	# The query is shared with the stationary check, so leave no motion behind.
	_query.motion = Vector2.ZERO
	for result in space.intersect_shape(_query):
		try_hit(result.collider)


func try_hit(body: Node) -> void:
	if _body.has_method("is_hitstunned") and _body.is_hitstunned():
		return
	if _body.has_method("is_frozen") and _body.is_frozen():
		return
	if not is_physics_processing() or _remaining > 0.0 or _health.dead:
		return
	if not body.is_in_group("player") or not body.has_method("take_damage"):
		return
	_ray.from = _body.global_position
	_ray.to = body.global_position
	if not _body.get_world_2d().direct_space_state.intersect_ray(_ray).is_empty():
		return
	_remaining = interval
	body.take_damage(damage, _body.global_position)
	hit_landed.emit(body)


## Cheap rejection before querying physics. Without a known target, always query.
func _target_may_be_reached(origin: Transform2D, travel: float) -> bool:
	var target: Variant = _body.get(&"target")
	if not is_instance_valid(target):
		return true
	var bounds := _collision.shape.get_rect()
	# Farthest corner of the scaled and rotated shape bounds from the shape origin.
	var shape_reach := sqrt(maxf(
		maxf(origin.basis_xform(bounds.position).length_squared(), origin.basis_xform(bounds.end).length_squared()),
		maxf(origin.basis_xform(Vector2(bounds.position.x, bounds.end.y)).length_squared(),
			origin.basis_xform(Vector2(bounds.end.x, bounds.position.y)).length_squared())))
	var maximum_range := shape_reach + travel + broad_phase_padding
	return origin.origin.distance_squared_to((target as Node2D).global_position) <= maximum_range * maximum_range
