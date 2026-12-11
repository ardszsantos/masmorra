extends Node
## Keeps HUD controls clear of front cameras, notches and rounded screen edges.
## Each listed control keeps its authored offsets; edges anchored to the top of
## the screen move down by the top inset, and edges anchored to the bottom move
## up by the bottom inset. Updates when the viewport size changes.

## Padding always applied, in viewport pixels, even where the device reports no
## cutout. The larger of this and the reported cutout is used.
const MINIMUM_TOP_PADDING := 24.0
const MINIMUM_BOTTOM_PADDING := 12.0

@export var controls: Array[Control] = []

## Authored offset_top and offset_bottom of each control, before any padding.
var _base_offsets: Dictionary[Control, Vector2] = {}


func _ready() -> void:
	get_viewport().size_changed.connect(_apply)
	_apply.call_deferred()


## Adds a control created at runtime. Call after its offsets are set.
func add_control(control: Control) -> void:
	if control == null or controls.has(control):
		return
	controls.append(control)
	_apply()


## Top and bottom insets in viewport pixels.
static func insets(viewport: Viewport) -> Vector2:
	var cutout := Vector2.ZERO
	# Desktop safe areas describe the whole screen, not the game window.
	if OS.has_feature("mobile"):
		var screen := Vector2(DisplayServer.screen_get_size())
		var safe := Rect2(DisplayServer.get_display_safe_area())
		if screen.y > 0.0 and safe.size.y > 0.0:
			var to_viewport := viewport.get_visible_rect().size.y / screen.y
			cutout = Vector2(safe.position.y, screen.y - safe.end.y) * to_viewport
	return Vector2(maxf(cutout.x, MINIMUM_TOP_PADDING), maxf(cutout.y, MINIMUM_BOTTOM_PADDING))


func _apply() -> void:
	var padding := insets(get_viewport())
	for control in controls:
		if not is_instance_valid(control):
			continue
		if not _base_offsets.has(control):
			_base_offsets[control] = Vector2(control.offset_top, control.offset_bottom)
		var base: Vector2 = _base_offsets[control]
		control.offset_top = base.x + _edge_shift(control.anchor_top, padding)
		control.offset_bottom = base.y + _edge_shift(control.anchor_bottom, padding)


## Edges anchored at the top move down, at the bottom move up, elsewhere stay.
func _edge_shift(anchor: float, padding: Vector2) -> float:
	if is_zero_approx(anchor):
		return padding.x
	if is_equal_approx(anchor, 1.0):
		return -padding.y
	return 0.0
