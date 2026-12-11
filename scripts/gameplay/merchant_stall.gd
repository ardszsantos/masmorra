extends Node2D
## Merchant NPC sprite and its call-out bubble. It has no collision, so it can never block a path.

const MENU_FONT = preload("res://assets/fonts/biz-udmincho/BIZUDMincho-Regular.ttf")
const DEFAULT_TEXTURE_PATH := "res://assets/sprites/purple-head/merchant-idle.png"
## Width over height of the merchant art, used for the touch area if the texture is missing.
const FALLBACK_ASPECT := 0.51
const CALL_OUT := "Ei! Pães quentinhos!!"
const BUBBLE_FILL := Color(0.025, 0.025, 0.03, 0.93)
const BUBBLE_BORDER := Color(1.0, 0.84, 0.35)
const BUBBLE_TEXT := Color(0.96, 0.92, 0.82)
const BUBBLE_PADDING := Vector2(14.0, 8.0)
const BUBBLE_TAIL := Vector2(9.0, 10.0)
const POP_START_SCALE := 0.7

## Leave empty to use the default merchant art.
@export var texture: Texture2D
## On-screen height in world pixels, matching the purple head enemy.
@export_range(32.0, 240.0, 1.0) var visual_height: float = 90.0
## Extra tappable margin around the sprite, in world pixels.
@export_range(0.0, 64.0, 1.0) var touch_padding: float = 16.0

@export_group("Speech Bubble")
@export_range(12, 40, 1) var bubble_font_size: int = 22
## Space between the head and the bubble tail, in world pixels.
@export_range(0.0, 48.0, 1.0) var bubble_gap: float = 6.0
@export_range(0.0, 1.0, 0.05) var bubble_pop_time: float = 0.2

var _bubble := Node2D.new()
var _bubble_style := StyleBoxFlat.new()
var _bubble_tween: Tween


func _ready() -> void:
	if texture == null and ResourceLoader.exists(DEFAULT_TEXTURE_PATH):
		texture = load(DEFAULT_TEXTURE_PATH) as Texture2D
	if texture == null:
		push_warning("MerchantStall: merchant texture is missing.")
	else:
		var sprite := Sprite2D.new()
		sprite.texture = texture
		# The room is scaled; the merchant keeps the same world size as other characters.
		sprite.scale = Vector2.ONE * visual_height / texture.get_height() / global_scale.abs()
		add_child(sprite)
	_bubble_style.bg_color = BUBBLE_FILL
	_bubble_style.border_color = BUBBLE_BORDER
	_bubble_style.set_border_width_all(2)
	_bubble_style.set_corner_radius_all(10)
	_bubble.z_index = 20
	_bubble.visible = false
	_bubble.draw.connect(_draw_bubble)
	add_child(_bubble)


func set_speaking(speaking: bool) -> void:
	if _bubble.visible == speaking:
		return
	if _bubble_tween != null:
		_bubble_tween.kill()
	_bubble.visible = speaking
	if not speaking:
		return
	_bubble.position = Vector2(0.0, -(visual_height * 0.5 + bubble_gap) / absf(global_scale.y))
	# Cancels room scale and camera zoom, so the text is laid out in viewport pixels.
	var full_scale := Vector2.ONE / get_global_transform_with_canvas().get_scale().abs()
	_bubble.scale = full_scale * POP_START_SCALE
	_bubble_tween = create_tween()
	_bubble_tween.tween_property(_bubble, "scale", full_scale, bubble_pop_time) \
		.set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT)


## Whether a viewport position falls on the merchant, including the tolerance margin.
func is_touched(viewport_position: Vector2) -> bool:
	var aspect := FALLBACK_ASPECT if texture == null else float(texture.get_width()) / texture.get_height()
	var size := Vector2(visual_height * aspect, visual_height)
	var area := Rect2(-size * 0.5, size).grow(touch_padding)
	var local := get_global_transform_with_canvas().affine_inverse() * viewport_position
	return area.has_point(local * global_scale.abs())


## Drawn with the tail tip at the bubble origin.
func _draw_bubble() -> void:
	var text_size := MENU_FONT.get_string_size(CALL_OUT, HORIZONTAL_ALIGNMENT_LEFT, -1, bubble_font_size)
	var box_size := text_size + BUBBLE_PADDING * 2.0
	var box := Rect2(Vector2(-box_size.x * 0.5, -box_size.y - BUBBLE_TAIL.y), box_size)
	_bubble.draw_style_box(_bubble_style, box)
	var left := Vector2(-BUBBLE_TAIL.x, -BUBBLE_TAIL.y - 2.0)
	var right := Vector2(BUBBLE_TAIL.x, -BUBBLE_TAIL.y - 2.0)
	_bubble.draw_colored_polygon(PackedVector2Array([left, right, Vector2.ZERO]), BUBBLE_FILL)
	_bubble.draw_polyline(PackedVector2Array([left, Vector2.ZERO, right]), BUBBLE_BORDER, 2.0, true)
	var baseline := box.position + BUBBLE_PADDING + Vector2(0.0, MENU_FONT.get_ascent(bubble_font_size))
	_bubble.draw_string(MENU_FONT, baseline, CALL_OUT, HORIZONTAL_ALIGNMENT_LEFT, -1, bubble_font_size, BUBBLE_TEXT)
