extends Node2D
## Passage fog for one exit. It paints no geometry of its own: it gives the landing preview a
## depth-fade material and keeps that preview beneath the active floor and everything on it.
## Drifting runs entirely in the shader.

const SHADER: Shader = preload("res://shaders/passage_fog.gdshader")
const NOISE: Texture2D = preload("res://shaders/fog_noise.tres")
## Absolute layer of the preview: under floor tiles, walls, stairs and actors.
const PREVIEW_Z_INDEX: int = -10

var _material: ShaderMaterial = ShaderMaterial.new()
var _reveal_tween: Tween


func _init() -> void:
	_material.shader = SHADER
	_material.set_shader_parameter(&"noise_texture", NOISE)
	_material.set_shader_parameter(&"haze_strength", 0.7)


## Applies the fade to preview, whose local origin is the landing. direction points toward the
## hidden floor. Distances are in preview local units: the art is untouched up to clear_depth and
## invisible from hidden_depth on, which must not exceed the distance to its nearest cut edge.
func cover(preview: CanvasItem, direction: Vector2, clear_depth: float, hidden_depth: float) -> void:
	var hidden_direction := Vector2.DOWN if direction.is_zero_approx() else direction.normalized()
	_material.set_shader_parameter(&"hidden_direction", hidden_direction)
	_material.set_shader_parameter(&"clear_depth", maxf(0.0, clear_depth))
	_material.set_shader_parameter(&"hidden_depth", maxf(clear_depth + 1.0, hidden_depth))
	preview.material = _material
	preview.z_as_relative = false
	preview.z_index = PREVIEW_Z_INDEX


## Rectangle sizing from the former overlay fog. Nothing is drawn without a covered preview.
func configure(_size: Vector2, _direction: Vector2) -> void:
	pass


## Thins the mist and frees this node. The preview keeps its soft edge. Later calls are ignored.
func reveal(duration: float) -> void:
	if _reveal_tween != null or is_queued_for_deletion():
		return
	if duration <= 0.0 or not is_inside_tree():
		queue_free()
		return
	# A node-bound tween is discarded automatically if the fog is freed early.
	_reveal_tween = create_tween()
	_reveal_tween.tween_property(_material, ^"shader_parameter/haze_strength", 0.0, duration) \
		.set_trans(Tween.TRANS_SINE)
	_reveal_tween.tween_callback(queue_free)
