extends Control
## In-run menu. The gear button opens a centred panel over the paused game, and
## that panel leads to the settings page, back to the start menu, or to the
## character kit. Pages are built in code so they share MenuStyle with the start
## menu instead of drifting into a second look.

signal pause_changed(open: bool)

const PANEL_WIDTH: float = 600.0
const TITLE_FONT_SIZE: int = 48
const ENTRY_FONT_SIZE: int = 34
const NOTE_FONT_SIZE: int = 26
const ENTRY_HEIGHT: float = 88.0
const PAGE_SEPARATION: int = 10
const RULE_HEIGHT: float = 3.0
const BACKDROP := Color(0.0, 0.0, 0.0, 0.72)
const GEAR_ICON: Texture2D = preload("res://assets/ui/settings.svg")

@onready var settings_button: Button = $SettingsButton

var _backdrop: ColorRect
var _menu_page: CenterContainer
var _options_page: CenterContainer
var _option_list: VBoxContainer
var _character_info: Control


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	_style_gear()
	_build_backdrop()
	_build_menu_page()
	_build_options_page()
	settings_button.pressed.connect(_open_menu)
	$"../../RoomTransition".room_entered.connect(_on_room_entered)


func _on_room_entered(_room: Node2D) -> void:
	show()


func _style_gear() -> void:
	MenuStyle.apply_icon_button(settings_button, GEAR_ICON)
	settings_button.tooltip_text = "Menu"


func _build_backdrop() -> void:
	_backdrop = ColorRect.new()
	_backdrop.color = BACKDROP
	_backdrop.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_backdrop.mouse_filter = Control.MOUSE_FILTER_STOP
	_backdrop.hide()
	add_child(_backdrop)


func _build_menu_page() -> void:
	var entries := _new_page("MENU")
	_menu_page = entries[0]
	var column: VBoxContainer = entries[1]
	_add_entry(column, "Configurações", _open_options)
	_add_entry(column, "Voltar ao menu", _return_to_menu)
	_add_entry(column, "Info do personagem", _open_character_info)
	_add_entry(column, "Fechar", _close_menu)


func _build_options_page() -> void:
	var entries := _new_page("CONFIGURAÇÕES")
	_options_page = entries[0]
	var column: VBoxContainer = entries[1]
	_option_list = VBoxContainer.new()
	_option_list.add_theme_constant_override("separation", PAGE_SEPARATION)
	column.add_child(_option_list)
	_add_note(_option_list, "Nenhuma configuração disponível ainda.")
	_add_rule(column)
	_add_entry(column, "Voltar", _open_menu)


## Returns the page root and the column new rows are appended to.
func _new_page(title: String) -> Array:
	var page := CenterContainer.new()
	page.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	page.mouse_filter = Control.MOUSE_FILTER_IGNORE
	page.hide()
	add_child(page)
	var panel := PanelContainer.new()
	panel.add_theme_stylebox_override("panel", MenuStyle.panel_style())
	page.add_child(panel)
	var margin := MarginContainer.new()
	for side in ["left", "right"]:
		margin.add_theme_constant_override("margin_%s" % side, 18)
	for side in ["top", "bottom"]:
		margin.add_theme_constant_override("margin_%s" % side, 22)
	panel.add_child(margin)
	var column := VBoxContainer.new()
	column.custom_minimum_size = Vector2(PANEL_WIDTH, 0.0)
	column.add_theme_constant_override("separation", PAGE_SEPARATION)
	margin.add_child(column)
	var heading := Label.new()
	heading.text = title
	heading.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	heading.add_theme_font_override("font", MenuStyle.FONT)
	heading.add_theme_font_size_override("font_size", TITLE_FONT_SIZE)
	heading.add_theme_color_override("font_color", MenuStyle.PAPER)
	column.add_child(heading)
	_add_rule(column)
	return [page, column]


func _add_rule(column: VBoxContainer) -> void:
	var rule := ColorRect.new()
	rule.color = MenuStyle.STRIP
	rule.custom_minimum_size = Vector2(0.0, RULE_HEIGHT)
	rule.mouse_filter = Control.MOUSE_FILTER_IGNORE
	column.add_child(rule)


func _add_entry(column: VBoxContainer, text: String, action: Callable) -> Button:
	var button := Button.new()
	button.text = text
	button.custom_minimum_size = Vector2(0.0, ENTRY_HEIGHT)
	button.alignment = HORIZONTAL_ALIGNMENT_LEFT
	button.focus_mode = Control.FOCUS_NONE
	button.add_theme_font_override("font", MenuStyle.FONT)
	button.add_theme_font_size_override("font_size", ENTRY_FONT_SIZE)
	button.add_theme_color_override("font_color", MenuStyle.PAPER)
	button.add_theme_color_override("font_hover_color", MenuStyle.PAPER)
	button.add_theme_color_override("font_pressed_color", MenuStyle.PAPER)
	button.add_theme_stylebox_override("normal", MenuStyle.entry_style(MenuStyle.STRIP))
	button.add_theme_stylebox_override("hover", MenuStyle.entry_style(MenuStyle.STRIP_HOVER))
	button.add_theme_stylebox_override("pressed", MenuStyle.entry_style(MenuStyle.STRIP_PRESSED))
	button.pressed.connect(action)
	column.add_child(button)
	return button


func _add_note(column: VBoxContainer, text: String) -> void:
	var note := Label.new()
	note.text = text
	note.custom_minimum_size = Vector2(0.0, ENTRY_HEIGHT)
	note.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	note.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	note.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	note.add_theme_font_override("font", MenuStyle.FONT)
	note.add_theme_font_size_override("font_size", NOTE_FONT_SIZE)
	note.add_theme_color_override("font_color", MenuStyle.STRIP_HOVER)
	note.mouse_filter = Control.MOUSE_FILTER_IGNORE
	column.add_child(note)


func _open_menu() -> void:
	_options_page.hide()
	_menu_page.show()
	_set_modal(true)


func _open_options() -> void:
	_menu_page.hide()
	_options_page.show()
	_set_modal(true)


func _close_menu() -> void:
	_menu_page.hide()
	_options_page.hide()
	_set_modal(false)


func _set_modal(open: bool) -> void:
	_backdrop.visible = open
	settings_button.visible = not open
	pause_changed.emit(open)


func _open_character_info() -> void:
	_character_info = $"../StartMenu".create_selected_character_info()
	if _character_info == null:
		return
	_character_info.connect("closed", _close_character_info)
	$GuideLayer.add_child(_character_info)
	_menu_page.hide()
	_options_page.hide()
	_backdrop.hide()
	settings_button.hide()
	_character_info.show()
	pause_changed.emit(true)


func _close_character_info() -> void:
	if is_instance_valid(_character_info):
		_character_info.queue_free()
	_character_info = null
	_open_menu()


func _return_to_menu() -> void:
	get_tree().paused = false
	get_tree().reload_current_scene()
