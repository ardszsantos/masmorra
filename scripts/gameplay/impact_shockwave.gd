extends CanvasLayer
## Distorts the world around a book contact point. It sits on canvas layer 0, after the
## world in tree order, so every HUD layer stays undistorted.

const Bonk = preload("res://scripts/abilities/book_bonk.gd")
const RoomTransition = preload("res://scripts/gameplay/room_transition.gd")

@export var abilities: Node
@export var transition: RoomTransition
@export_group("Wave")
@export_range(0.05, 2.0, 0.01) var duration: float = 0.45
## Final ring radius as a fraction of the screen height.
@export_range(0.05, 2.0, 0.01) var max_radius: float = 0.35
@export_range(0.005, 0.5, 0.005) var thickness: float = 0.06
@export_range(-0.2, 0.2, 0.001) var strength: float = 0.018
@export_range(0.0, 1.0, 0.01) var chromatic: float = 0.1
@export var fade_out: bool = true
@export var ring_tint := Color(1.0, 1.0, 1.0, 0.0)

var _world_position := Vector2.ZERO
var _tween: Tween
@onready var _screen: ColorRect = $Screen
@onready var _material: ShaderMaterial = _screen.material as ShaderMaterial

func _ready() -> void:
	_screen.hide()
	for ability: Node in abilities.get_children():
		_watch_ability(ability)
	abilities.child_entered_tree.connect(_watch_ability)
	transition.room_entered.connect(_on_room_entered)

func play(world_position: Vector2) -> void:
	stop()
	_world_position = world_position
	_material.set_shader_parameter(&"max_radius", max_radius)
	_material.set_shader_parameter(&"thickness", thickness)
	_material.set_shader_parameter(&"strength", strength)
	_material.set_shader_parameter(&"chromatic", chromatic)
	_material.set_shader_parameter(&"fade_out", fade_out)
	_material.set_shader_parameter(&"ring_tint", ring_tint)
	_apply_progress(0.0)
	_screen.show()
	_tween = create_tween()
	_tween.tween_method(_apply_progress, 0.0, 1.0, duration)
	_tween.tween_callback(stop)

func stop() -> void:
	if _tween != null:
		_tween.kill()
		_tween = null
	if is_instance_valid(_screen):
		_screen.hide()

## The center is projected on every step so the ring stays on the contact point while
## the camera follows the player.
func _apply_progress(progress: float) -> void:
	var viewport := get_viewport()
	var screen_position: Vector2 = viewport.canvas_transform * _world_position
	_material.set_shader_parameter(&"center", screen_position / viewport.get_visible_rect().size)
	_material.set_shader_parameter(&"progress", progress)

func _watch_ability(ability: Node) -> void:
	var bonk := ability as Bonk
	if bonk != null and not bonk.impacted.is_connected(play):
		bonk.impacted.connect(play)

func _on_room_entered(_room: Node2D) -> void:
	stop()

func _exit_tree() -> void:
	stop()
	if is_instance_valid(abilities):
		if abilities.child_entered_tree.is_connected(_watch_ability):
			abilities.child_entered_tree.disconnect(_watch_ability)
		for ability: Node in abilities.get_children():
			var bonk := ability as Bonk
			if bonk != null and bonk.impacted.is_connected(play):
				bonk.impacted.disconnect(play)
	if is_instance_valid(transition) and transition.room_entered.is_connected(_on_room_entered):
		transition.room_entered.disconnect(_on_room_entered)
