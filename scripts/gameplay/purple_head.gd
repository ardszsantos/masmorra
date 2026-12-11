extends "res://scripts/gameplay/enemy.gd"
## Pursue, commit to three separately aimed dashes, then expose a recovery window.
enum Phase { HUNT, WINDUP, RUSH, RECOVER, STOPPED }
const CrowSpacing = preload("res://scripts/gameplay/corvo_spacing.gd")
## A locked dash counts as arrived within this distance of its endpoint.
const LOCKED_ARRIVAL_DISTANCE := 1.0
## A locked dash step that covers less than this share of its planned travel is
## pressed against a wall with no way closer, so the dash ends there.
const LOCKED_STUCK_RATIO := 0.2

@export_group("Visual")
@export var visual_height: float = 90.0

@export_group("Hunt")
@export_range(50.0, 600.0, 10.0) var pursuit_speed: float = 220.0
@export_range(80.0, 600.0, 10.0) var attack_range: float = 300.0
@export_range(0.05, 1.0, 0.05) var wall_reposition_time: float = 0.2

@export_group("Dash burst")
@export_range(1, 6, 1) var dashes_per_burst: int = 3
@export_range(0.1, 1.5, 0.05) var first_windup: float = 0.35
@export_range(0.1, 1.5, 0.05) var followup_windup: float = 0.22
@export_range(0.1, 2.0, 0.05) var recovery_duration: float = 0.65
@export_range(100.0, 10000.0, 50.0) var acceleration: float = 5000.0
@export_range(0.0, 250.0, 10.0) var overshoot_distance: float = 100.0
@export_range(40.0, 600.0, 10.0) var minimum_dash_distance: float = 140.0
@export_range(80.0, 1000.0, 10.0) var maximum_dash_distance: float = 480.0
## Once locked on, the wind-up and dash always play out to the locked endpoint:
## the target walking away does not cancel them, and walls are slid along
## instead of ending the burst.
@export var keep_dash_lock: bool = false

var phase: Phase = Phase.HUNT
var _dash_count: int = 0
var _remaining: float = 0.0
var _rush_speed: float = 0.0
var _dash_distance: float = 0.0
var _dash_direction := Vector2.RIGHT
var _dash_start := Vector2.ZERO
var _dash_endpoint := Vector2.ZERO
var _facing_angle: float = 0.0
@onready var _collision: CollisionShape2D = $Collision
@onready var _feedback = $RouteFeedback
@onready var _contact = $MeleeAttack
@onready var _visual: AnimatedSprite2D = $Visual
@onready var _dash_particles: CPUParticles2D = $DashParticles
@onready var _spacing: CrowSpacing = get_node_or_null("Spacing") as CrowSpacing


func _ready() -> void:
	super._ready()
	_visual.stop()
	_visual.animation = &"default"
	_visual.frame = 0
	_facing_angle = _visual.global_rotation
	phase = Phase.RECOVER
	_remaining = recovery_duration
	_update_visual(0.0)


func _physics_process(delta: float) -> void:
	if health.dead or phase == Phase.STOPPED:
		return
	if is_frozen():
		_dash_particles.emitting = false
		velocity = Vector2.ZERO
		return
	if _resolve_hit_reaction(delta):
		_dash_particles.emitting = false
		return
	if not keep_dash_lock and not _can_pursue_target() and (phase == Phase.WINDUP or phase == Phase.RUSH):
		_enter_hunt()
	match phase:
		Phase.HUNT:
			_remaining = maxf(0.0, _remaining - delta)
			_hunt(delta)
		Phase.WINDUP:
			_remaining = maxf(0.0, _remaining - delta)
			if _remaining <= 0.0:
				phase = Phase.RUSH
				if _spacing == null:
					_visual.frame = 2
				_feedback.set_contracting(false)
				_dash_start = global_position
				_rush_speed = 0.0
		Phase.RUSH:
			if keep_dash_lock:
				_rush_to_lock(delta)
			else:
				_rush(delta)
		Phase.RECOVER:
			_remaining = maxf(0.0, _remaining - delta)
			if _remaining <= 0.0:
				_dash_count = 0
				_enter_hunt()
	_update_visual(delta)
	_dash_particles.position = -_dash_direction * 14.0
	_dash_particles.direction = -_dash_direction
	_dash_particles.emitting = phase == Phase.RUSH


func _update_visual(_delta: float) -> void:
	_visual.rotation = 0.0
	_visual.flip_v = false
	var direction := velocity.normalized() if phase == Phase.HUNT else _dash_direction
	var pose := 0
	if phase != Phase.RECOVER and phase != Phase.STOPPED and not direction.is_zero_approx():
		if absf(direction.x) > absf(direction.y):
			pose = 3 if direction.x > 0.0 else 2
		else:
			pose = 1 if direction.y > 0.0 else 4
	if _visual.frame != pose:
		_visual.frame = pose
	var texture := _visual.sprite_frames.get_frame_texture(&"default", _visual.frame)
	_visual.scale = Vector2.ONE * visual_height / texture.get_height()


func _can_attack() -> bool:
	if not _can_pursue_target():
		return false
	var offset := target.global_position - global_position
	# Check the actual body width, not just a ray that can fit through a crack.
	return offset.length() <= attack_range \
		and (sector_navigation == null or sector_navigation.permits_segment(global_position, target.global_position)) \
		and not test_move(global_transform, offset)


func _hunt(delta: float) -> void:
	if not _can_pursue_target():
		if _spacing != null:
			_spacing.release_dash_lane()
		velocity = Vector2.ZERO
		return
	if _remaining <= 0.0 and _can_attack():
		if not _prepare_dash():
			# The target is already in attack range. Wait off the leader's lane
			# instead of chasing into the same point while the lane is occupied.
			_move_hunt(_spacing.waiting_motion(delta), delta)
		return
	if _spacing != null:
		_spacing.release_dash_lane()
	var destination := _pursuit_point(target.global_position)
	var offset := destination - global_position
	_move_hunt(offset.limit_length(pursuit_speed * maxf(delta, 0.001)), delta)


func _move_hunt(motion: Vector2, delta: float) -> void:
	if _spacing != null:
		motion = _spacing.steer_hunt(motion, delta)
	velocity = motion / maxf(delta, 0.001)
	if _spacing != null and velocity.is_zero_approx():
		return
	if not velocity.is_zero_approx():
		_facing_angle = velocity.angle()
	_slide_in_sector(delta)


func _prepare_dash() -> bool:
	# Aim once. Neither the wind-up nor the rush tracks subsequent player movement.
	var offset := target.global_position - global_position
	var direction := offset.normalized() if not offset.is_zero_approx() else Vector2.from_angle(_facing_angle)
	var distance := clampf(offset.length() + overshoot_distance, minimum_dash_distance, maxf(minimum_dash_distance, maximum_dash_distance))
	var motion := limit_sector_motion(direction * distance)
	var endpoint := global_position + direction * motion.length()
	if _spacing != null and not _spacing.try_reserve_dash_lane(endpoint):
		return false
	_dash_direction = direction
	_dash_distance = motion.length()
	_dash_endpoint = endpoint
	_facing_angle = _dash_direction.angle()
	_remaining = first_windup if _dash_count == 0 else followup_windup
	phase = Phase.WINDUP
	velocity = Vector2.ZERO
	if _spacing == null:
		_visual.frame = 1
	_feedback.announce(endpoint)
	return true


func _rush(delta: float) -> void:
	_rush_speed = move_toward(_rush_speed, speed, acceleration * delta)
	var travel := minf(_dash_distance, _rush_speed * delta)
	velocity = _dash_direction * _rush_speed
	var start_transform := _collision.global_transform
	var start_position := global_position
	var motion := _dash_direction * travel
	var bounded_motion := limit_sector_motion(motion)
	var collision := move_in_sector(bounded_motion)
	_contact.sweep(start_transform, global_position - start_position)
	# Damage may synchronously end the encounter, or a subclass may end the dash on impact.
	if health.dead or phase != Phase.RUSH:
		return
	_dash_distance = maxf(0.0, _dash_distance - travel)
	_feedback.rush(_dash_start, global_position)
	var blocked := collision != null or not bounded_motion.is_equal_approx(motion)
	if blocked or _dash_distance <= 0.0:
		_finish_dash(blocked)


## Rush to the locked endpoint, sliding along walls on the way. The dash ends
## on arrival, or where a wall leaves no way to get any closer.
func _rush_to_lock(delta: float) -> void:
	_rush_speed = move_toward(_rush_speed, speed, acceleration * delta)
	var offset := _dash_endpoint - global_position
	var travel := minf(offset.length(), _rush_speed * delta)
	if travel <= 0.0:
		_finish_dash(false)
		return
	_dash_direction = offset.normalized()
	var start_transform := _collision.global_transform
	var start_position := global_position
	var collision := move_in_sector(_dash_direction * travel)
	if collision != null:
		move_in_sector(collision.get_remainder().slide(collision.get_normal()))
	var moved := global_position - start_position
	velocity = moved / maxf(delta, 0.001)
	_contact.sweep(start_transform, moved)
	# Damage may synchronously end the encounter, or a subclass may end the dash on impact.
	if health.dead or phase != Phase.RUSH:
		return
	_feedback.rush(_dash_start, global_position)
	var arrived := global_position.distance_to(_dash_endpoint) <= LOCKED_ARRIVAL_DISTANCE
	var stuck := moved.length() < travel * LOCKED_STUCK_RATIO
	if arrived or stuck:
		# A wall in the way ends this dash, not the burst: the next one still follows.
		_finish_dash(false)


func _finish_dash(hit_wall: bool) -> void:
	_dash_count += 1
	velocity = Vector2.ZERO
	_rush_speed = 0.0
	_feedback.clear()
	if _dash_count >= dashes_per_burst:
		if _spacing != null:
			_spacing.release_dash_lane()
		phase = Phase.RECOVER
		if _spacing == null:
			_visual.frame = 0
		_remaining = recovery_duration
	elif hit_wall or not _can_attack():
		_enter_hunt(wall_reposition_time if hit_wall else 0.0)
	elif not _prepare_dash():
		_enter_hunt()


func _enter_hunt(delay: float = 0.0) -> void:
	if _spacing != null:
		_spacing.release_dash_lane()
	_dash_particles.emitting = false
	phase = Phase.HUNT
	_remaining = delay
	velocity = Vector2.ZERO
	if _spacing == null:
		_visual.frame = 0
	_feedback.clear()


## A canceled wind-up or rush is dropped, not resumed: the burst restarts from a full wind-up.
## Recovery is a vulnerability window, not an attack, so it keeps running.
func _interrupt_attack() -> void:
	if phase == Phase.WINDUP or phase == Phase.RUSH:
		_dash_count = 0
		_rush_speed = 0.0
		_enter_hunt()


func stop_combat() -> void:
	super.stop_combat()
	if _spacing != null:
		_spacing.release_dash_lane()
	_dash_particles.emitting = false
	phase = Phase.STOPPED
	_visual.frame = 0
	_feedback.clear()


func _die() -> void:
	stop_combat()
	super._die()
