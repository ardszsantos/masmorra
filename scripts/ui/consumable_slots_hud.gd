extends CanvasLayer
## Touch-safe consumable slots in the bottom-right corner, clear of the gesture queue.

signal use_requested(slot: int)

const EMPTY_STYLE = preload("res://scenes/ui/consumable_slot_empty.tres")
const FILLED_STYLE = preload("res://scenes/ui/consumable_slot_filled.tres")
const BREAD_TEXTURE = preload("res://assets/sprites/consumables/bread.png")
const POTION_TEXTURE = preload("res://assets/sprites/consumables/health_potion.png")
const TESSERACT_TEXTURE = preload("res://assets/sprites/consumables/tesseract.png")
const NO_SLOT := -1
## Bites in the order they are taken, in bread texture pixels: center x, center y, radius.
const BITES: Array[Vector3] = [Vector3(15.0, 4.0, 5.5), Vector3(1.0, 7.0, 7.0), Vector3(9.0, 13.0, 8.5)]
## Share of the animation spent biting; the rest only lets the last crumbs fall.
const BITING_SHARE := 0.7
## Every n-th bitten pixel flies off as a crumb.
const CRUMB_STRIDE := 6
## Crumb travel over the whole animation, in bread texture pixels.
const CRUMB_SPREAD := 5.0
const CRUMB_FALL := 7.0

@export_range(0.5, 5.0, 0.1) var message_time: float = 1.6

@export_group("Feedback")
@export_range(0.6, 1.0, 0.01) var press_scale: float = 0.82
@export var press_tint: Color = Color(0.78, 0.72, 0.66, 1.0)
@export_range(0.02, 0.3, 0.01) var release_time: float = 0.1
@export_range(0.2, 1.0, 0.05) var bite_time: float = 0.55

## Touch index to the slot it pressed.
var _touches: Dictionary = {}
var _filled: Array[bool] = []
var _message_tween: Tween
var _release_tweens: Array[Tween] = []
var _bite_tweens: Array[Tween] = []
var _bite_progress: Array[float] = []
var _bread_image: Image

@onready var _slots: Array[Panel] = [$Slots/First, $Slots/Second]
@onready var _icons: Array[TextureRect] = [$Slots/First/Icon, $Slots/Second/Icon]
@onready var _bites: Array[Control] = [$Slots/First/Bite, $Slots/Second/Bite]
@onready var _message: Label = $Message


func _ready() -> void:
	_filled.resize(_slots.size())
	_filled.fill(false)
	_release_tweens.resize(_slots.size())
	_bite_tweens.resize(_slots.size())
	_bite_progress.resize(_slots.size())
	_bite_progress.fill(0.0)
	_bread_image = _icons[0].texture.get_image()
	if _bread_image != null and _bread_image.is_compressed():
		_bread_image.decompress()
	if _bread_image != null:
		_bread_image.resize(16, 16, Image.INTERPOLATE_LANCZOS)
	for slot in range(_slots.size()):
		_bites[slot].draw.connect(_draw_bite.bind(slot))
	visibility_changed.connect(_on_visibility_changed)
	_message.hide()
	hide()


## Replaces the slot contents; any running consumption effect belongs to the old contents.
func show_slots(filled: Array[bool]) -> void:
	var items: Array[StringName] = []
	for occupied: bool in filled:
		items.append(&"bread" if occupied else &"")
	show_items(items)


func show_items(items: Array[StringName]) -> void:
	for slot in range(_slots.size()):
		_stop_bite(slot)
		var item: StringName = items[slot] if slot < items.size() else &""
		_filled[slot] = item != &""
		_slots[slot].add_theme_stylebox_override("panel", FILLED_STYLE if _filled[slot] else EMPTY_STYLE)
		match item:
			&"bread": _icons[slot].texture = BREAD_TEXTURE
			&"health_potion": _icons[slot].texture = POTION_TEXTURE
			&"tesseract": _icons[slot].texture = TESSERACT_TEXTURE
		_icons[slot].visible = _filled[slot]


## Call only after the bread in this slot was really consumed and the slot was emptied.
## Purely cosmetic: the slot is already free while the bread crumbles.
func play_consumed(slot: int) -> void:
	if not visible or slot < 0 or slot >= _slots.size() or _filled[slot] or _bread_image == null:
		return
	_stop_bite(slot)
	_reset_press(slot)
	_bites[slot].show()
	_bite_tweens[slot] = create_tween()
	_bite_tweens[slot].tween_method(_set_bite_progress.bind(slot), 0.0, 1.0, bite_time)
	_bite_tweens[slot].tween_callback(_stop_bite.bind(slot))


func show_message(text: String) -> void:
	if _message_tween != null:
		_message_tween.kill()
	_message.text = text
	_message.show()
	_message_tween = create_tween()
	_message_tween.tween_interval(message_time)
	_message_tween.tween_callback(_message.hide)


## Handles raw touches so that a second finger can eat while another one moves.
## Empty slots let touches through to the stroke pad.
func _input(event: InputEvent) -> void:
	var touch := event as InputEventScreenTouch
	if touch == null:
		var drag := event as InputEventScreenDrag
		if drag != null and _touches.has(drag.index):
			get_viewport().set_input_as_handled()
		return
	if touch.pressed and not touch.canceled:
		var slot := _filled_slot_at(touch.position)
		if slot != NO_SLOT:
			_touches[touch.index] = slot
			_press(slot)
			get_viewport().set_input_as_handled()
	elif _touches.has(touch.index):
		var slot: int = _touches[touch.index]
		_touches.erase(touch.index)
		if not _touches.values().has(slot):
			_release(slot)
		get_viewport().set_input_as_handled()
		if not touch.canceled and _filled_slot_at(touch.position) == slot:
			use_requested.emit(slot)


func _notification(what: int) -> void:
	if what == NOTIFICATION_APPLICATION_FOCUS_OUT or what == Node.NOTIFICATION_PAUSED:
		_cancel_feedback()


func _exit_tree() -> void:
	_cancel_feedback()


func _on_visibility_changed() -> void:
	if not visible:
		_cancel_feedback()


## Forgets held fingers and puts every slot back to its resting look.
func _cancel_feedback() -> void:
	_touches.clear()
	for slot in range(_bite_tweens.size()):
		_reset_press(slot)
		_stop_bite(slot)


func _press(slot: int) -> void:
	_reset_press(slot)
	var icon := _icons[slot]
	icon.pivot_offset = icon.size * 0.5
	icon.scale = Vector2.ONE * press_scale
	icon.self_modulate = press_tint


func _release(slot: int) -> void:
	_kill_release(slot)
	var icon := _icons[slot]
	_release_tweens[slot] = create_tween().set_parallel()
	_release_tweens[slot].tween_property(icon, "scale", Vector2.ONE, release_time)
	_release_tweens[slot].tween_property(icon, "self_modulate", Color.WHITE, release_time)


func _reset_press(slot: int) -> void:
	_kill_release(slot)
	_icons[slot].scale = Vector2.ONE
	_icons[slot].self_modulate = Color.WHITE


func _kill_release(slot: int) -> void:
	if _release_tweens[slot] != null:
		_release_tweens[slot].kill()
		_release_tweens[slot] = null


func _set_bite_progress(progress: float, slot: int) -> void:
	_bite_progress[slot] = progress
	_bites[slot].queue_redraw()


func _stop_bite(slot: int) -> void:
	if _bite_tweens[slot] != null:
		_bite_tweens[slot].kill()
		_bite_tweens[slot] = null
	_bite_progress[slot] = 0.0
	_bites[slot].hide()
	_bites[slot].queue_redraw()


## Redraws the bread pixel by pixel: bitten pixels disappear in steps and some fall as crumbs.
func _draw_bite(slot: int) -> void:
	var canvas := _bites[slot]
	var progress := _bite_progress[slot]
	var texture_size := Vector2(_bread_image.get_size())
	var pixel := minf(canvas.size.x / texture_size.x, canvas.size.y / texture_size.y)
	var origin := (canvas.size - texture_size * pixel) * 0.5
	var step := BITING_SHARE / BITES.size()
	for y in range(_bread_image.get_height()):
		for x in range(_bread_image.get_width()):
			var color := _bread_image.get_pixel(x, y)
			if color.a <= 0.0:
				continue
			var point := Vector2(x, y)
			# The first bite lands immediately; whatever survives them all goes last.
			var bite := 0
			while bite < BITES.size() and point.distance_to(Vector2(BITES[bite].x, BITES[bite].y)) > BITES[bite].z:
				bite += 1
			var bitten_at := step * bite
			if progress < bitten_at:
				canvas.draw_rect(Rect2(origin + point * pixel, Vector2.ONE * pixel), color)
			elif (x + y * 3) % CRUMB_STRIDE == 0:
				var age := (progress - bitten_at) / (1.0 - bitten_at)
				var away := (point - texture_size * 0.5).normalized()
				var offset := away * CRUMB_SPREAD * age + Vector2(0.0, CRUMB_FALL * age * age)
				color.a *= 1.0 - age * age
				canvas.draw_rect(Rect2(origin + (point + offset).round() * pixel, Vector2.ONE * pixel), color)


func _filled_slot_at(viewport_position: Vector2) -> int:
	if not visible:
		return NO_SLOT
	for slot in range(_slots.size()):
		var panel := _slots[slot]
		var local := panel.get_global_transform_with_canvas().affine_inverse() * viewport_position
		if _filled[slot] and Rect2(Vector2.ZERO, panel.size).has_point(local):
			return slot
	return NO_SLOT
