extends "res://scripts/gameplay/purple_head.gd"
## Corvo Pombo presentation over the inherited pursue-and-dash moveset.
##
## Hunt and recovery: the perched idle drawing, dragged along behind the player.
## Wind-up: stops and trembles, beating open and closed wings while facing the
## player. Dash: the stretched drawing closest to the dash heading (level, climbing
## or diving). Drawings are never rotated or flipped by code: their perspective
## is part of the art.
## A dash ends at its endpoint or on impact, including hitting the player, and
## the bird drops back to idle before charging the next one.

## Frame order of the scene's SpriteFrames.
enum Pose {
	IDLE_LEFT,
	IDLE_RIGHT,
	FLAP_OPEN_LEFT,
	FLAP_OPEN_RIGHT,
	FLAP_CLOSED_LEFT,
	FLAP_CLOSED_RIGHT,
	DASH_LEFT,
	DASH_RIGHT,
	DASH_UP_LEFT,
	DASH_UP_RIGHT,
	DASH_DOWN_LEFT,
	DASH_DOWN_RIGHT,
}

## Width of the original PNGs. Imports are size-limited, so source-pixel values
## are converted using the loaded texture width.
const SOURCE_ART_WIDTH := 2560.0
## Drawn height of the idle bird in source pixels; all poses share this scale.
const IDLE_ART_HEIGHT := 980.0
## Dashes steeper than this, above or below the facing side, use the climbing
## or diving drawing instead of the level one.
const SLOPED_DASH_ELEVATION := deg_to_rad(20.0)
## Aim directions closer to vertical than this keep the current facing side,
## so the drawing does not flicker between its mirrored versions.
const FACING_DEAD_ZONE := 0.15
## Horizontal distance the target must cross before the idle bird turns around.
const IDLE_TURN_DISTANCE := 8.0
## Texture-space corrections, in source pixels, that center each drawing on the body.
const POSE_OFFSETS: Dictionary[Pose, Vector2] = {
	Pose.IDLE_LEFT: Vector2(-15.0, -202.0),
	Pose.IDLE_RIGHT: Vector2(-13.0, -202.0),
	Pose.FLAP_CLOSED_RIGHT: Vector2(110.0, 45.0),
	Pose.DASH_LEFT: Vector2(-61.0, -80.0),
	Pose.DASH_RIGHT: Vector2(-67.0, -80.0),
	Pose.DASH_UP_LEFT: Vector2(77.0, 85.0),
	Pose.DASH_UP_RIGHT: Vector2(6.0, 85.0),
	Pose.DASH_DOWN_LEFT: Vector2(38.0, 9.0),
	Pose.DASH_DOWN_RIGHT: Vector2(-42.0, 28.0),
}

@export_group("Wind-up")
## Wingbeats per second while trembling before a dash.
@export_range(1.0, 30.0, 0.5) var windup_flaps_per_second: float = 5.0
## Charging pulses per second: the body swells and relaxes while winding up.
@export_range(0.5, 10.0, 0.5) var windup_pulses_per_second: float = 2.5
## Extra size at the peak of a pulse, as a fraction of the normal size.
@export_range(0.0, 0.5, 0.01) var windup_pulse_amount: float = 0.15
## Idle beat at the start of each follow-up wind-up, after the previous dash lands.
@export_range(0.0, 0.3, 0.01) var post_dash_idle_time: float = 0.08

var _facing_right: bool = true


func _ready() -> void:
	super._ready()
	# The contact node is owned by this scene, so the connection lives and dies with it.
	_contact.hit_landed.connect(_on_hit_landed)


func stop_combat() -> void:
	super.stop_combat()
	_update_visual(0.0)


func _enter_hunt(delay: float = 0.0) -> void:
	super._enter_hunt(delay)
	_update_visual(0.0)


## Hitting the player ends the current dash right there.
func _on_hit_landed(_body: Node) -> void:
	if phase == Phase.RUSH and not health.dead:
		_finish_dash(false)


func _update_visual(_delta: float) -> void:
	var pose: Pose
	var pulse := 1.0
	match phase:
		Phase.WINDUP:
			_face_direction(_dash_direction)
			if _is_post_dash_idle():
				pose = _idle_pose()
			else:
				pose = _flap_pose(_windup_wings_open())
				pulse = _windup_pulse()
		Phase.RUSH:
			_face_direction(_dash_direction)
			pose = _dash_pose(_dash_direction)
		_:
			_face_target()
			pose = _idle_pose()
	_apply_pose(pose, pulse)


func _apply_pose(pose: Pose, size_multiplier: float) -> void:
	# Compare with the node itself: the inherited moveset also writes the frame.
	if _visual.frame != pose:
		_visual.frame = pose
	var texture := _visual.sprite_frames.get_frame_texture(&"default", pose)
	var import_ratio := texture.get_width() / SOURCE_ART_WIDTH
	# Keep every drawing at the angle it was drawn.
	_visual.flip_v = false
	_visual.rotation = 0.0
	# Offset rather than position: the wind-up shake owns the node position.
	_visual.offset = POSE_OFFSETS.get(pose, Vector2.ZERO) * import_ratio
	_visual.scale = Vector2.ONE * size_multiplier * visual_height / (IDLE_ART_HEIGHT * import_ratio)


func _windup_elapsed() -> float:
	var duration := first_windup if _dash_count == 0 else followup_windup
	return duration - _remaining


func _is_post_dash_idle() -> bool:
	return _windup_elapsed() < _post_dash_idle_offset()


## Size multiplier that swells smoothly from normal size and back on each pulse,
## starting at rest so the drawing does not jump when the wind-up begins.
func _windup_pulse() -> float:
	var cycle := _charge_elapsed() * windup_pulses_per_second
	return 1.0 + windup_pulse_amount * (0.5 - 0.5 * cos(TAU * cycle))


## Time spent charging, after the idle beat that follows a landed dash.
func _charge_elapsed() -> float:
	return maxf(0.0, _windup_elapsed() - _post_dash_idle_offset())


func _post_dash_idle_offset() -> float:
	return post_dash_idle_time if _dash_count > 0 else 0.0


func _windup_wings_open() -> bool:
	return fmod(_charge_elapsed() * windup_flaps_per_second, 1.0) < 0.5


func _face_direction(direction: Vector2) -> void:
	if absf(direction.x) > FACING_DEAD_ZONE:
		_facing_right = direction.x > 0.0


## The idle bird looks at the player while it is dragged along or recovering.
func _face_target() -> void:
	if not is_instance_valid(target):
		return
	var offset_x := target.global_position.x - global_position.x
	if absf(offset_x) > IDLE_TURN_DISTANCE:
		_facing_right = offset_x > 0.0


func _idle_pose() -> Pose:
	return Pose.IDLE_RIGHT if _facing_right else Pose.IDLE_LEFT


func _flap_pose(open: bool) -> Pose:
	if open:
		return Pose.FLAP_OPEN_RIGHT if _facing_right else Pose.FLAP_OPEN_LEFT
	return Pose.FLAP_CLOSED_RIGHT if _facing_right else Pose.FLAP_CLOSED_LEFT


## Picks the drawn dash angle closest to the heading: climbing, level or diving.
func _dash_pose(direction: Vector2) -> Pose:
	var elevation := _elevation(direction)
	if elevation > SLOPED_DASH_ELEVATION:
		return Pose.DASH_UP_RIGHT if _facing_right else Pose.DASH_UP_LEFT
	if elevation < -SLOPED_DASH_ELEVATION:
		return Pose.DASH_DOWN_RIGHT if _facing_right else Pose.DASH_DOWN_LEFT
	return Pose.DASH_RIGHT if _facing_right else Pose.DASH_LEFT


## Positive elevation points up the screen, measured from the facing side.
func _elevation(direction: Vector2) -> float:
	return atan2(-direction.y, direction.x if _facing_right else -direction.x)
