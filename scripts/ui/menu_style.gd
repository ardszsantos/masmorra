class_name MenuStyle
extends RefCounted
## Single source for the menu look. The start menu and the in-run settings menu
## share these colours, strips and font so they cannot drift apart.

const FONT: Font = preload("res://assets/fonts/biz-udmincho/BIZUDMincho-Regular.ttf")
const BACKGROUND := Color("000000")
const STRIP := Color("898485")
const STRIP_HOVER := Color("a19b9c")
const STRIP_PRESSED := Color("706b6c")
const STRIP_DISABLED := Color("555152")
const PAPER := Color("f0eeee")
## Panels sit over gameplay, so they need their own dark plate and a thick
## paper border instead of the start menu's flat black background.
const PANEL_FILL := Color(0.043, 0.043, 0.047, 0.95)
const PANEL_BORDER_WIDTH := 6
const ENTRY_TEXT_INSET := 48.0
## HUD plates: the gear, the backpack toggle and the inventory slots are the
## same kind of square button, so they share one plate and one icon padding.
const PLATE_FILL := Color(0.12, 0.11, 0.12, 0.92)
const PLATE_HOVER := Color(0.2, 0.19, 0.2, 0.94)
const PLATE_PRESSED := Color(0.3, 0.29, 0.3, 0.96)
const PLATE_BORDER := Color(0.5, 0.47, 0.48)
const PLATE_BORDER_WIDTH := 2
const ICON_BUTTON_SIZE := 72.0
const ICON_BUTTON_PADDING := 12.0


static func strip_style(color: Color) -> StyleBoxFlat:
	var style := StyleBoxFlat.new()
	style.bg_color = color
	style.set_corner_radius_all(0)
	style.content_margin_left = 0.0
	style.content_margin_right = 0.0
	style.content_margin_top = 0.0
	style.content_margin_bottom = 0.0
	return style


static func panel_style() -> StyleBoxFlat:
	var style := strip_style(PANEL_FILL)
	style.border_color = PAPER
	style.set_border_width_all(PANEL_BORDER_WIDTH)
	return style


## Entry strips read as a list: text starts past a fixed inset so the rows line
## up under the title instead of floating in the middle of the button.
static func entry_style(color: Color) -> StyleBoxFlat:
	var style := strip_style(color)
	style.content_margin_left = ENTRY_TEXT_INSET
	style.content_margin_right = 16.0
	return style


static func plate_style(fill: Color, padding: float = ICON_BUTTON_PADDING) -> StyleBoxFlat:
	var style := strip_style(fill)
	style.border_color = PLATE_BORDER
	style.set_border_width_all(PLATE_BORDER_WIDTH)
	style.content_margin_left = padding
	style.content_margin_right = padding
	style.content_margin_top = padding
	style.content_margin_bottom = padding
	return style


## Square HUD button holding a single icon. The padding is what keeps the icon
## from filling the plate edge to edge, and expand_icon centres and scales it to
## the remaining area no matter the icon's own resolution.
static func apply_icon_button(button: Button, icon: Texture2D) -> void:
	button.icon = icon
	button.text = ""
	button.focus_mode = Control.FOCUS_NONE
	button.expand_icon = true
	button.icon_alignment = HORIZONTAL_ALIGNMENT_CENTER
	button.vertical_icon_alignment = VERTICAL_ALIGNMENT_CENTER
	button.custom_minimum_size = Vector2(ICON_BUTTON_SIZE, ICON_BUTTON_SIZE)
	button.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	button.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	button.add_theme_stylebox_override("normal", plate_style(PLATE_FILL))
	button.add_theme_stylebox_override("hover", plate_style(PLATE_HOVER))
	button.add_theme_stylebox_override("pressed", plate_style(PLATE_PRESSED))
	button.add_theme_stylebox_override("focus", plate_style(PLATE_FILL))
	button.add_theme_stylebox_override("disabled", plate_style(PLATE_FILL))
