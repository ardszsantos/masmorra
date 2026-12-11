extends Control

const Deck = preload("res://deck.gd")
const Rules = preload("res://piece_rules.gd")
const RoomCanvas = preload("res://room_canvas.gd")
const TOOL_NAMES := ["Chão", "Parede", "Apagar", "Selecionar"]
const TILE_FOR_TOOL := [1, 2, 0]
const SHORTCUTS := [
	["1", "Chão"],
	["2", "Parede"],
	["3", "Apagar"],
	["4", "Selecionar"],
	["Arrastar na seleção", "Mover conteúdo"],
	["Setas / Shift + setas", "Mover 1 / 10 tiles"],
	["Ctrl + A", "Selecionar tudo"],
	["Ctrl + D", "Desmarcar"],
	["Ctrl + C", "Copiar"],
	["Ctrl + X", "Recortar"],
	["Ctrl + V", "Colar"],
	["Delete / Backspace", "Apagar seleção"],
	["G", "Balde"],
	["[", "Aumentar pincel"],
	["]", "Diminuir pincel"],
	["Clique esquerdo", "Pintar"],
	["Clique direito", "Apagar"],
	["Ctrl + clique direito", "Eventos"],
	["Roda do mouse", "Zoom"],
	["Arrastar botão central", "Mover"],
	["Ctrl + S", "Salvar"],
	["Ctrl + Shift + S", "Salvar como"],
	["Ctrl + O", "Abrir"],
	["Ctrl + Z", "Desfazer"],
	["Ctrl + Y", "Refazer"],
	["Ctrl + Shift + Z", "Refazer"],
	["Enter", "Confirmar"],
	["Esc", "Cancelar / Desmarcar / Fechar"],
]
const UPDATE_LOG_TEXT := """UPDATE LOG

• Seleção persistente, movimento e recorte
• Copiar, colar e desfazer seleção
• Conexões automáticas
• Eventos manuais
• Prévia aleatória
• Montagem: 2–4 peças
"""
const BUCKET_MASK := [
	"................",
	".....######.....",
	"....#......#....",
	"...#........#...",
	"..############..",
	"..#oooooooooo#b.",
	"..#oooooooooo#b.",
	"..#oooooooooo#bb",
	"...#oooooooo#.bb",
	"...#oooooooo#.bb",
	"...#oooooooo#...",
	"....#oooooo#....",
	"....########....",
]

var rooms: Array = []
var selected := 0
var tool := 0
var paint_tool := 0
## Com o balde, Chão/Parede/Apagar preenchem a área contígua clicada.
var bucket := false
var stroke_filled := false
var box_start := Vector2i(-1, -1)
var selection_moving := false
var selection_clipboard: Dictionary = {}
var file_path := ""
var saved_content := ""
var undo_stack: Array = []
var redo_stack: Array = []
var stroke_before: Dictionary = {}
var pending_action: Callable
var after_save: Callable
var updating := false

var canvas: RoomCanvas
var catalog: ItemList
var count_label: Label
var title_label: Label
var status: Label
var coordinates: Label
var name_field: LineEdit
var width_field: SpinBox
var height_field: SpinBox
var bucket_toggle: Button
var brush_field: SpinBox
var tool_buttons: Array[Button] = []
var resize_button: Button
var validity: Label
var undo_button: Button
var redo_button: Button
var room_buttons: Array[Button] = []
var exporting := false
var saving_as := false
var export_path := ""
var library_problem := ""
var file_dialog: FileDialog
var confirmation: ConfirmationDialog
var save_before_button: Button
var error_dialog: AcceptDialog
var help_dialog: AcceptDialog
var update_log_dialog: AcceptDialog
var update_log_button: Button
var update_log_content: RichTextLabel
var event_menu: PopupMenu
var event_target := Vector2i(-1, -1)
var open_button: Button
var save_button: Button
var save_as_button: Button
var export_button: Button


func _ready() -> void:
	get_tree().auto_accept_quit = false
	DisplayServer.window_set_min_size(Vector2i(1080, 680))
	build_interface()
	update_brush()
	new_deck()


func _notification(what: int) -> void:
	if what == NOTIFICATION_WM_CLOSE_REQUEST:
		guard_changes(func(): get_tree().quit())


func _input(event: InputEvent) -> void:
	if event is InputEventKey:
		if handle_selection_shortcut(event):
			get_viewport().set_input_as_handled()
			return
		handle_brush_shortcut(event)
		return
	if not event is InputEventMouseButton or not event.pressed:
		return
	if event.button_index not in [MOUSE_BUTTON_LEFT, MOUSE_BUTTON_RIGHT, MOUSE_BUTTON_MIDDLE]:
		return
	if brush_field == null:
		return
	if not Rect2(Vector2.ZERO, brush_field.size).has_point(brush_field.get_local_mouse_position()):
		release_brush_focus()


func handle_selection_shortcut(event: InputEventKey) -> bool:
	if not event.pressed or canvas == null or current_room().is_empty(): return false
	if get_viewport().gui_get_focus_owner() is LineEdit or get_viewport().gui_get_focus_owner() is TextEdit: return false
	if get_viewport().gui_get_focus_owner() is SpinBox: return false
	if file_dialog.visible or confirmation.visible or error_dialog.visible or help_dialog.visible or update_log_dialog.visible or event_menu.visible: return false
	if event.ctrl_pressed:
		if event.echo: return false
		match event.keycode:
			KEY_A: change_selection(Rect2i(0, 0, current_room().width, current_room().height))
			KEY_D: change_selection(Rect2i())
			KEY_C: copy_selection()
			KEY_X: copy_selection(true)
			KEY_V: paste_selection()
			_: return false
		return true
	if event.alt_pressed or event.meta_pressed: return false
	match event.keycode:
		KEY_ESCAPE: cancel_selection()
		KEY_DELETE, KEY_BACKSPACE: delete_selection()
		KEY_LEFT, KEY_RIGHT, KEY_UP, KEY_DOWN:
			if not canvas.selection.has_area() or tool != 3: return false
			var direction: Vector2i = {KEY_LEFT: Vector2i.LEFT, KEY_RIGHT: Vector2i.RIGHT, KEY_UP: Vector2i.UP, KEY_DOWN: Vector2i.DOWN}[event.keycode]
			nudge_selection(direction * (10 if event.shift_pressed else 1))
		_: return false
	return true


func release_brush_focus() -> void:
	var editor := brush_field.get_line_edit()
	if editor.has_focus() or brush_field.has_focus():
		# Confirma o valor antes que o mesmo clique comece a pintar na grade.
		brush_field.apply()
		editor.deselect()
		editor.release_focus()
		brush_field.release_focus()


func handle_brush_shortcut(event: InputEventKey) -> void:
	if not event.pressed or brush_field == null:
		return
	if file_dialog.visible or confirmation.visible or error_dialog.visible or help_dialog.visible or (event_menu != null and event_menu.visible):
		return
	# Unicode também reconhece colchetes digitados em layouts que usam AltGr.
	var bracket: int = event.unicode
	if bracket != KEY_BRACKETLEFT and bracket != KEY_BRACKETRIGHT:
		if event.unicode != 0 or event.ctrl_pressed or event.alt_pressed or event.shift_pressed:
			return
		bracket = event.keycode
	if event.meta_pressed or (bracket != KEY_BRACKETLEFT and bracket != KEY_BRACKETRIGHT):
		return
	var focused := get_viewport().gui_get_focus_owner()
	if (focused is LineEdit or focused is TextEdit) and focused != brush_field.get_line_edit():
		return
	# Processa antes do campo numérico e dos botões, sem exigir foco neles.
	release_brush_focus()
	brush_field.value += 1 if bracket == KEY_BRACKETLEFT else -1
	get_viewport().set_input_as_handled()


func button(text: String, action: Callable, parent: Node) -> Button:
	var control := Button.new()
	control.text = text
	var shortcuts := {
		"Abrir": "Ctrl + O", "Salvar": "Ctrl + S",
		"Salvar como": "Ctrl + Shift + S", "Desfazer": "Ctrl + Z",
		"Refazer": "Ctrl + Y / Ctrl + Shift + Z", "Desmarcar": "Esc / Ctrl + D",
	}
	control.tooltip_text = shortcuts.get(text, "")
	control.custom_minimum_size.y = 34
	control.pressed.connect(action)
	parent.add_child(control)
	return control


func label(text: String, parent: Node, font_size: int = 15) -> Label:
	var control := Label.new()
	control.text = text
	control.add_theme_font_size_override("font_size", font_size)
	parent.add_child(control)
	return control


func icon_button(texture: Texture2D, tip: String, parent: Node) -> Button:
	var control := Button.new()
	control.icon = texture
	control.tooltip_text = tip
	control.toggle_mode = true
	control.icon_alignment = HORIZONTAL_ALIGNMENT_CENTER
	control.custom_minimum_size = Vector2(44, 40)
	var active_style := StyleBoxFlat.new()
	active_style.bg_color = Color("244f79")
	active_style.border_color = Color("8bd2ff")
	active_style.set_border_width_all(3)
	active_style.set_corner_radius_all(5)
	active_style.shadow_size = 0
	control.add_theme_stylebox_override("pressed", active_style)
	control.add_theme_stylebox_override("hover_pressed", active_style)
	# Keyboard focus must not cover the active tool with the default theme overlay.
	var focus_style := StyleBoxFlat.new()
	focus_style.draw_center = false
	focus_style.border_color = Color("8bd2ff")
	focus_style.set_border_width_all(1)
	focus_style.set_corner_radius_all(5)
	control.add_theme_stylebox_override("focus", focus_style)
	control.add_theme_color_override("icon_pressed_color", Color.WHITE)
	control.add_theme_color_override("icon_hover_pressed_color", Color.WHITE)
	control.add_theme_color_override("icon_focus_color", Color.WHITE)
	parent.add_child(control)
	return control


func tool_icon(index: int) -> Texture2D:
	var image := Image.create(16, 16, false, Image.FORMAT_RGBA8)
	var area := Rect2i(1, 1, 14, 14)
	match index:
		0, 1:
			image.fill_rect(area, RoomCanvas.COLORS[index + 1])
		2:
			# Apagar volta ao vazio, desenhado em xadrez no canvas.
			for y in range(1, 15):
				for x in range(1, 15):
					image.set_pixel(x, y, RoomCanvas.CANVAS_COLORS[(floori(x / 4.0) + floori(y / 4.0)) % 2])
		3:
			image.fill_rect(Rect2i(2, 2, 12, 12), Color("dce3ed"))
			image.fill_rect(Rect2i(5, 5, 6, 6), Color("566983"))
	return scaled_icon(image)


func mask_icon(mask: Array) -> Texture2D:
	var palette := {"#": Color("dce3ed"), "o": Color("566983"), "b": Color("70b7ff")}
	var image := Image.create(16, 16, false, Image.FORMAT_RGBA8)
	for y in range(mask.size()):
		for x in range(mask[y].length()):
			if palette.has(mask[y][x]):
				image.set_pixel(x, y, palette[mask[y][x]])
	return scaled_icon(image)


func scaled_icon(image: Image) -> Texture2D:
	image.resize(32, 32, Image.INTERPOLATE_NEAREST)
	return ImageTexture.create_from_image(image)


func build_interface() -> void:
	var margin := MarginContainer.new()
	margin.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	for side in ["left", "right", "top", "bottom"]:
		margin.add_theme_constant_override("margin_" + side, 16)
	add_child(margin)
	var layout := VBoxContainer.new()
	layout.add_theme_constant_override("separation", 12)
	margin.add_child(layout)
	var top := HBoxContainer.new()
	top.add_theme_constant_override("separation", 8)
	layout.add_child(top)
	label("ROOM BUILDER", top, 23)
	title_label = label("", top)
	title_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	title_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	title_label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	button("Novo", func(): guard_changes(new_deck), top)
	open_button = button("Abrir", func(): guard_changes(show_open), top)
	save_button = button("Salvar", save_deck, top)
	save_as_button = button("Salvar como", show_save_as, top)
	export_button = button("Exportar", show_export, top)
	button("Prévia", show_preview, top)
	var body := HBoxContainer.new()
	body.size_flags_vertical = Control.SIZE_EXPAND_FILL
	body.add_theme_constant_override("separation", 16)
	layout.add_child(body)
	var left := VBoxContainer.new()
	left.custom_minimum_size.x = 230
	body.add_child(left)
	count_label = label("PEÇAS", left, 17)
	catalog = ItemList.new()
	catalog.size_flags_vertical = Control.SIZE_EXPAND_FILL
	catalog.fixed_icon_size = Vector2i(48, 48)
	catalog.add_theme_constant_override("v_separation", 8)
	catalog.item_selected.connect(select_room)
	left.add_child(catalog)
	button("Nova", add_room, left)
	var catalog_actions := HBoxContainer.new()
	left.add_child(catalog_actions)
	room_buttons.append(button("Duplicar", duplicate_room, catalog_actions))
	room_buttons.append(button("Excluir", request_delete, catalog_actions))
	var center := VBoxContainer.new()
	center.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	body.add_child(center)
	var toolbar := HBoxContainer.new()
	center.add_child(toolbar)
	var group := ButtonGroup.new()
	for index in range(TOOL_NAMES.size()):
		var tool_button := icon_button(tool_icon(index), str(index + 1), toolbar)
		tool_button.toggled.connect(func(on: bool):
			if canvas != null: canvas.finish_stroke()
			if on:
				tool = index
				if index < 3: paint_tool = index
				update_brush())
		tool_button.button_group = group
		tool_button.button_pressed = index == 0
		tool_buttons.append(tool_button)
	toolbar.add_child(VSeparator.new())
	bucket_toggle = icon_button(mask_icon(BUCKET_MASK), "G", toolbar)
	bucket_toggle.toggled.connect(func(value: bool):
		canvas.finish_stroke()
		bucket = value
		if value and tool == 3: tool_buttons[paint_tool].button_pressed = true
		update_brush())
	brush_field = SpinBox.new()
	brush_field.min_value = 1
	brush_field.max_value = 15
	brush_field.value = 4
	brush_field.tooltip_text = "[ / ]"
	brush_field.get_line_edit().tooltip_text = "[ / ]"
	brush_field.value_changed.connect(func(_value: float): update_brush())
	brush_field.get_line_edit().focus_exited.connect(func(): brush_field.get_line_edit().deselect())
	toolbar.add_child(brush_field)
	var editbar := HBoxContainer.new()
	center.add_child(editbar)
	undo_button = button("Desfazer", undo, editbar)
	redo_button = button("Refazer", redo, editbar)
	button("Ajustar", func(): canvas.fit_room(), editbar)
	button("Desmarcar", func(): change_selection(Rect2i()), editbar)
	canvas = RoomCanvas.new()
	canvas.interaction_started.connect(release_brush_focus)
	canvas.analysis_changed.connect(refresh_inspector)
	canvas.size_flags_vertical = Control.SIZE_EXPAND_FILL
	canvas.custom_minimum_size = Vector2(380, 350)
	canvas.stroke_started.connect(func():
		stroke_before = snapshot()
		stroke_filled = false)
	canvas.paint_requested.connect(paint_cell)
	canvas.stroke_finished.connect(finish_paint)
	canvas.event_menu_requested.connect(open_event_menu)
	canvas.hovered.connect(func(cell: Vector2i): coordinates.text = "%d, %d" % [cell.x, cell.y])
	center.add_child(canvas)
	var right_scroll := ScrollContainer.new()
	right_scroll.custom_minimum_size.x = 250
	right_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	body.add_child(right_scroll)
	var right := VBoxContainer.new()
	right.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	right.size_flags_vertical = Control.SIZE_EXPAND_FILL
	right_scroll.add_child(right)
	label("PEÇA", right, 17)
	name_field = LineEdit.new()
	name_field.max_length = 120
	name_field.placeholder_text = "Nome"
	name_field.text_changed.connect(rename_room)
	right.add_child(name_field)
	label("Tamanho", right, 13)
	var dimensions := HBoxContainer.new()
	right.add_child(dimensions)
	width_field = dimension_field(dimensions)
	height_field = dimension_field(dimensions)
	resize_button = button("Aplicar", request_resize, right)
	right.add_child(HSeparator.new())
	label("EVENTOS", right, 13)
	label("Ctrl + direito", right, 11)
	right.add_child(HSeparator.new())
	room_buttons.append(button("Base", request_rectangle, right))
	room_buttons.append(button("Limpar", request_clear, right))
	validity = label("", right, 14)
	validity.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	button("Atalhos", show_help, right)
	update_log_button = button("Notas", show_update_log, right)
	var bottom := HBoxContainer.new()
	layout.add_child(bottom)
	status = label("", bottom, 13)
	status.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	status.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	coordinates = label("", bottom, 13)
	file_dialog = FileDialog.new()
	file_dialog.access = FileDialog.ACCESS_FILESYSTEM
	file_dialog.use_native_dialog = true
	file_dialog.filters = PackedStringArray(["*.json ; Biblioteca de peças"])
	file_dialog.file_selected.connect(file_selected)
	file_dialog.canceled.connect(func(): after_save = Callable(); saving_as = false)
	add_child(file_dialog)
	event_menu = PopupMenu.new()
	event_menu.add_item("Entrada", 0)
	event_menu.add_item("Saída", 1)
	event_menu.add_item("Inimigos", 2)
	event_menu.add_separator()
	event_menu.add_item("Limpar", 3)
	event_menu.id_pressed.connect(apply_event_menu_action)
	add_child(event_menu)
	confirmation = ConfirmationDialog.new()
	confirmation.title = "Confirmar"
	confirmation.ok_button_text = "OK"
	confirmation.cancel_button_text = "Cancelar"
	confirmation.confirmed.connect(run_pending_action)
	confirmation.get_ok_button().tooltip_text = "Enter"
	confirmation.get_cancel_button().tooltip_text = "Esc"
	confirmation.canceled.connect(func(): pending_action = Callable())
	save_before_button = confirmation.add_button("Salvar", false, "save")
	confirmation.custom_action.connect(func(action: StringName):
		if action == &"save":
			confirmation.hide()
			after_save = pending_action
			pending_action = Callable()
			save_deck())
	add_child(confirmation)
	error_dialog = AcceptDialog.new()
	error_dialog.title = "Room Builder"
	error_dialog.get_ok_button().tooltip_text = "Enter / Esc"
	add_child(error_dialog)
	help_dialog = AcceptDialog.new()
	help_dialog.title = "Atalhos"
	help_dialog.ok_button_text = "Fechar"
	help_dialog.get_ok_button().tooltip_text = "Enter / Esc"
	var shortcuts_grid := GridContainer.new()
	shortcuts_grid.columns = 2
	shortcuts_grid.add_theme_constant_override("h_separation", 32)
	shortcuts_grid.add_theme_constant_override("v_separation", 3)
	for shortcut: Array in SHORTCUTS:
		var key_label := label(shortcut[0], shortcuts_grid, 14)
		key_label.add_theme_color_override("font_color", Color("8bd2ff"))
		label(shortcut[1], shortcuts_grid, 14)
	var shortcuts_scroll := ScrollContainer.new()
	shortcuts_scroll.custom_minimum_size = Vector2(480, 440)
	shortcuts_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	shortcuts_scroll.add_child(shortcuts_grid)
	help_dialog.add_child(shortcuts_scroll)
	add_child(help_dialog)
	update_log_dialog = AcceptDialog.new()
	update_log_dialog.title = "Notas"
	update_log_dialog.ok_button_text = "Fechar"
	update_log_dialog.get_ok_button().tooltip_text = "Enter / Esc"
	update_log_content = RichTextLabel.new()
	update_log_content.custom_minimum_size = Vector2(420, 180)
	update_log_content.text = UPDATE_LOG_TEXT
	update_log_content.scroll_active = true
	update_log_dialog.add_child(update_log_content)
	add_child(update_log_dialog)


func show_help() -> void:
	canvas.finish_stroke()
	help_dialog.popup_centered(Vector2i(450, 550))


func show_update_log() -> void:
	canvas.finish_stroke()
	update_log_dialog.popup_centered(Vector2i(500, 260))


func dimension_field(parent: Node) -> SpinBox:
	var field := SpinBox.new()
	field.min_value = 5
	field.max_value = Deck.MAX_SIZE
	field.step = 1
	field.value = Rules.DEFAULT_SIZE.x
	field.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	parent.add_child(field)
	return field


func current_room() -> Dictionary:
	return rooms[selected] if selected >= 0 and selected < rooms.size() else {}


func snapshot() -> Dictionary:
	return {"rooms": rooms.duplicate(true), "selected": selected, "selection": canvas.selection}


func record_change(before: Dictionary) -> void:
	if before.rooms == rooms and before.get("selection", Rect2i()) == canvas.selection:
		return
	undo_stack.append(before)
	if undo_stack.size() > 40:
		undo_stack.pop_front()
	redo_stack.clear()


func restore(state: Dictionary) -> void:
	rooms = state.rooms.duplicate(true)
	selected = state.selected
	refresh()
	canvas.selection = state.get("selection", Rect2i())
	canvas.queue_redraw()


func undo() -> void:
	canvas.finish_stroke()
	if not undo_stack.is_empty():
		redo_stack.append(snapshot())
		restore(undo_stack.pop_back())


func redo() -> void:
	canvas.finish_stroke()
	if not redo_stack.is_empty():
		undo_stack.append(snapshot())
		restore(redo_stack.pop_back())


func new_deck() -> void:
	canvas.finish_stroke()
	canvas.selection = Rect2i()
	rooms = [Deck.new_room("Peça 01")]
	selected = 0
	file_path = ""
	export_path = ""
	undo_stack.clear()
	redo_stack.clear()
	saved_content = Deck.encode(rooms)
	refresh()
	canvas.fit_room.call_deferred()


func add_room() -> void:
	if rooms.size() >= Deck.MAX_ROOMS:
		show_error("Esta biblioteca aceita até %d peças." % Deck.MAX_ROOMS)
		return
	var before := snapshot()
	rooms.append(Deck.new_room("Peça %02d" % (rooms.size() + 1)))
	selected = rooms.size() - 1
	record_change(before)
	stroke_before = {}
	refresh()
	canvas.fit_room()


func duplicate_room() -> void:
	if current_room().is_empty() or rooms.size() >= Deck.MAX_ROOMS:
		return
	var before := snapshot()
	var copy: Dictionary = current_room().duplicate(true)
	copy.id = "%s_%s" % [Time.get_ticks_usec(), randi()]
	copy.name = (str(copy.name).left(112) + " (cópia)").left(120)
	rooms.append(copy)
	selected = rooms.size() - 1
	record_change(before)
	refresh()
	canvas.fit_room()


func select_room(index: int) -> void:
	canvas.finish_stroke()
	selected = index
	library_problem = ""
	canvas.show_room(current_room())
	refresh_inspector()
	canvas.fit_room()


func rename_room(value: String) -> void:
	if updating or current_room().is_empty():
		return
	var before := snapshot()
	current_room().name = value
	record_change(before)
	catalog.set_item_text(selected, value if not value.is_empty() else "Sem nome")
	refresh_title()


func request_delete() -> void:
	if current_room().is_empty():
		return
	confirm_action("Excluir peça?", func():
		var before := snapshot()
		rooms.remove_at(selected)
		selected = mini(selected, rooms.size() - 1)
		record_change(before)
		refresh())


func request_resize() -> void:
	if current_room().is_empty():
		return
	var width := int(width_field.value)
	var height := int(height_field.value)
	if width == current_room().width and height == current_room().height:
		return
	var action := func():
		var before := snapshot()
		Deck.resize_room(current_room(), width, height)
		record_change(before)
		refresh()
		canvas.fit_room()
	if width < current_room().width or height < current_room().height:
		confirm_action("Recortar desenho?", action)
	else:
		action.call()


func request_rectangle() -> void:
	if current_room().is_empty():
		return
	confirm_action("Criar base?", func():
		var before := snapshot()
		if canvas.selection.has_area():
			var area := canvas.selection
			for y in range(area.position.y, area.end.y):
				for x in range(area.position.x, area.end.x):
					Deck.set_tile(current_room(), Vector2i(x, y), 2 if x == area.position.x or y == area.position.y or x == area.end.x - 1 or y == area.end.y - 1 else 1)
		else:
			Deck.rectangle(current_room())
		record_change(before)
		refresh())


func request_clear() -> void:
	if current_room().is_empty():
		return
	if canvas.selection.has_area():
		delete_selection()
		return
	confirm_action("Limpar desenho?", func():
		var before := snapshot()
		var room := current_room()
		for y in range(room.height):
			room.rows[y] = "0".repeat(room.width)
		room.erase("entry")
		room.erase("exits")
		room.erase("enemy_spawns")
		record_change(before)
		refresh())


func paint_cell(cell: Vector2i, erase: bool) -> void:
	var room := current_room()
	if room.is_empty():
		return
	library_problem = ""
	var active_tool := 2 if erase else tool
	if tool == 3 and not erase:
		if box_start.x < 0:
			box_start = cell.clamp(Vector2i.ZERO, Vector2i(room.width - 1, room.height - 1))
			selection_moving = canvas.selection.has_point(cell) and canvas.selection.has_area()
		if selection_moving:
			preview_selection_move(cell - box_start)
		else:
			var end := cell.clamp(Vector2i.ZERO, Vector2i(room.width - 1, room.height - 1))
			canvas.selection = Rect2i(box_start.min(end), (end - box_start).abs() + Vector2i.ONE)
		canvas.queue_redraw()
		return
	if not Deck.contains(room, cell):
		return
	if bucket:
		if not stroke_filled:
			stroke_filled = true
			Deck.fill(room, cell, TILE_FOR_TOOL[active_tool], canvas.selection)
	else:
		var width := canvas.brush
		var corner := cell - Vector2i.ONE * RoomCanvas.brush_offset(width)
		for dy in range(width):
			for dx in range(width):
				if editable_cell(corner + Vector2i(dx, dy)):
					Deck.set_tile(room, corner + Vector2i(dx, dy), TILE_FOR_TOOL[active_tool])
	canvas.invalidate_analysis()


func editable_cell(cell: Vector2i) -> bool:
	return not current_room().is_empty() and Deck.contains(current_room(), cell) and (not canvas.selection.has_area() or canvas.selection.has_point(cell))


func change_selection(area: Rect2i) -> void:
	canvas.finish_stroke()
	var before := snapshot()
	canvas.selection = area
	record_change(before)
	canvas.queue_redraw()
	refresh_title()


func selection_payload(room: Dictionary, area: Rect2i) -> Dictionary:
	var data := {"size": area.size, "rows": [], "markers": {}}
	for y in range(area.position.y, area.end.y):
		data.rows.append(room.rows[y].substr(area.position.x, area.size.x))
	for field: String in ["entry", "exits", "enemy_spawns"]:
		var points: Array = [room.entry] if field == "entry" and room.has(field) else room.get(field, [])
		data.markers[field] = []
		for point: Array in points:
			var cell := Vector2i(point[0], point[1])
			if area.has_point(cell): data.markers[field].append(cell - area.position)
	return data


func clear_area(room: Dictionary, area: Rect2i) -> void:
	for y in range(area.position.y, area.end.y):
		for x in range(area.position.x, area.end.x):
			Deck.set_tile(room, Vector2i(x, y), 0)


func stamp_selection(room: Dictionary, data: Dictionary, origin: Vector2i) -> void:
	# Replace the complete rectangle, including empty tiles and destination events.
	var area := Rect2i(origin, data.size)
	clear_area(room, area)
	for y in range(data.size.y):
		for x in range(data.size.x):
			Deck.set_tile(room, origin + Vector2i(x, y), int(data.rows[y][x]))
	for field: String in data.markers:
		for relative: Vector2i in data.markers[field]:
			var cell := origin + relative
			var point := [cell.x, cell.y]
			if field == "entry":
				room.entry = point
			else:
				if not room.has(field): room[field] = []
				if not room[field].has(point): room[field].append(point)


func preview_selection_move(delta: Vector2i) -> void:
	if stroke_before.is_empty(): return
	var source: Dictionary = stroke_before.rooms[selected]
	var area: Rect2i = stroke_before.selection
	var origin := (area.position + delta).clamp(Vector2i.ZERO, Vector2i(source.width, source.height) - area.size)
	var room := current_room()
	# Rebuild every preview from the untouched source: overlap and backtracking are lossless.
	room.clear()
	room.merge(source.duplicate(true))
	if origin != area.position:
		var data := selection_payload(source, area)
		clear_area(room, area)
		stamp_selection(room, data, origin)
	canvas.selection = Rect2i(origin, area.size)
	canvas.invalidate_analysis()


func delete_selection() -> void:
	canvas.finish_stroke()
	if not canvas.selection.has_area(): return
	var before := snapshot()
	clear_area(current_room(), canvas.selection)
	record_change(before)
	refresh()


func copy_selection(cut: bool = false) -> void:
	canvas.finish_stroke()
	if not canvas.selection.has_area(): return
	selection_clipboard = selection_payload(current_room(), canvas.selection)
	if cut: delete_selection()


func paste_selection() -> void:
	canvas.finish_stroke()
	var room := current_room()
	if room.is_empty() or selection_clipboard.is_empty(): return
	if selection_clipboard.size.x > room.width or selection_clipboard.size.y > room.height:
		show_error("A seleção não cabe nesta peça.")
		return
	var before := snapshot()
	var origin := canvas.selection.position if canvas.selection.has_area() else Vector2i.ZERO
	origin = origin.clamp(Vector2i.ZERO, Vector2i(room.width, room.height) - selection_clipboard.size)
	stamp_selection(room, selection_clipboard, origin)
	canvas.selection = Rect2i(origin, selection_clipboard.size)
	record_change(before)
	tool_buttons[3].button_pressed = true
	refresh()


func nudge_selection(delta: Vector2i) -> void:
	canvas.finish_stroke()
	if not canvas.selection.has_area(): return
	stroke_before = snapshot()
	preview_selection_move(delta)
	finish_paint()


func cancel_selection() -> void:
	if canvas._painting and not stroke_before.is_empty():
		var before := stroke_before
		stroke_before = {}
		canvas.finish_stroke()
		restore(before)
	else:
		change_selection(Rect2i())


func update_brush() -> void:
	if brush_field == null or canvas == null:
		return
	canvas.brush = int(brush_field.value) if not bucket else 1
	canvas.marker_mode = "box" if tool == 3 else ""
	canvas.queue_redraw()


func finish_paint() -> void:
	box_start = Vector2i(-1, -1)
	selection_moving = false
	if not stroke_before.is_empty():
		record_change(stroke_before)
		stroke_before = {}
		canvas.refresh_analysis()
		refresh_catalog()
		refresh_inspector()
		refresh_title()


func open_event_menu(cell: Vector2i, screen_position: Vector2i) -> void:
	if not editable_cell(cell): return
	event_target = cell
	var popup_position := screen_position
	if get_viewport().gui_embed_subwindows:
		popup_position -= get_window().position
	event_menu.position = popup_position
	event_menu.popup()


func apply_event_menu_action(action: int) -> void:
	var room := current_room()
	if room.is_empty() or not editable_cell(event_target): return
	var point := [event_target.x, event_target.y]
	if action != 3 and Deck.tile_at(room, event_target) != "1":
		status.text = "Só no chão."
		return
	var before := snapshot()
	match action:
		0:
			room["entry"] = point
		1:
			var exits: Array = room.get("exits", []).duplicate(true)
			if not exits.has(point): exits.append(point)
			room["exits"] = exits
		2:
			var spawns: Array = room.get("enemy_spawns", []).duplicate(true)
			if not spawns.has(point): spawns.append(point)
			room["enemy_spawns"] = spawns
		3:
			if room.get("entry", []) == point: room.erase("entry")
			for field: String in ["exits", "enemy_spawns"]:
				if room.has(field):
					var events: Array = room[field].duplicate(true)
					events.erase(point)
					room[field] = events
	record_change(before)
	canvas.queue_redraw()
	refresh_title()


func show_preview() -> void:
	var result := Rules.prepare_library(rooms)
	if not result.error.is_empty():
		show_error(result.error)
		return
	var rng := RandomNumberGenerator.new()
	rng.randomize()
	var assembled: Dictionary = Rules.assemble(result, rng)
	if assembled.is_empty():
		show_error("Sem prévia.")
		return
	var dialog := AcceptDialog.new()
	dialog.title = "Prévia"
	dialog.ok_button_text = "Fechar"
	dialog.get_ok_button().tooltip_text = "Enter / Esc"
	var shuffle_button := dialog.add_button("Sortear", false, "reshuffle")
	shuffle_button.add_theme_font_size_override("font_size", 12)
	shuffle_button.custom_minimum_size.y = 28
	var preview := RoomCanvas.new()
	preview.show_room(assembled)
	preview.marker_mode = ""
	preview.custom_minimum_size = Vector2(650, 570)
	preview.size_flags_vertical = Control.SIZE_EXPAND_FILL
	var content := HBoxContainer.new()
	content.add_theme_constant_override("separation", 12)
	content.add_child(preview)
	var pieces_column := VBoxContainer.new()
	pieces_column.custom_minimum_size.x = 135
	pieces_column.add_theme_constant_override("separation", 5)
	content.add_child(pieces_column)
	populate_preview_piece_names(pieces_column, assembled)
	dialog.custom_minimum_size = Vector2(830, 620)
	dialog.add_child(content)
	add_child(dialog)
	dialog.custom_action.connect(func(action: StringName):
		if action != &"reshuffle": return
		var next_layout: Dictionary = Rules.assemble(result, rng)
		if not next_layout.is_empty():
			populate_preview_piece_names(pieces_column, next_layout)
			preview.show_room(next_layout)
			preview.fit_room())
	dialog.popup_centered(Vector2i(850, 650))


func populate_preview_piece_names(column: VBoxContainer, layout: Dictionary) -> void:
	for child: Node in column.get_children():
		column.remove_child(child)
		child.queue_free()
	for piece_name: Variant in layout.get("piece_names", []):
		var name_label := Label.new()
		name_label.text = str(piece_name)
		name_label.tooltip_text = name_label.text
		name_label.add_theme_font_size_override("font_size", 12)
		name_label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		name_label.custom_minimum_size.y = 20
		name_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
		column.add_child(name_label)


func flash_button(control: Button, feedback: String) -> void:
	if control == null or not is_instance_valid(control): return
	var original_text := control.text
	control.text = feedback
	var success_style := StyleBoxFlat.new()
	success_style.bg_color = Color("14543e")
	success_style.border_color = Color("58dfa2")
	success_style.set_border_width_all(2)
	success_style.set_corner_radius_all(4)
	control.add_theme_stylebox_override("normal", success_style)
	control.add_theme_stylebox_override("hover", success_style)
	get_tree().create_timer(1.2).timeout.connect(func():
		if is_instance_valid(control):
			control.text = original_text
			control.remove_theme_stylebox_override("normal")
			control.remove_theme_stylebox_override("hover"))


func thumbnail(room: Dictionary) -> Texture2D:
	var image := Image.create(room.width, room.height, false, Image.FORMAT_RGB8)
	image.fill(Color("10141d"))
	for y in range(room.height):
		for x in range(room.width):
			var value := int(room.rows[y].substr(x, 1))
			if value != 0:
				image.set_pixel(x, y, RoomCanvas.COLORS[value])
	# Reduz também salas maiores que a miniatura, preservando a proporção.
	var ratio := 76.0 / maxi(room.width, room.height)
	image.resize(maxi(1, roundi(room.width * ratio)), maxi(1, roundi(room.height * ratio)), Image.INTERPOLATE_NEAREST)
	var preview := Image.create(80, 80, false, Image.FORMAT_RGB8)
	preview.fill(Color("10141d"))
	var origin := Vector2i(floori((80 - image.get_width()) / 2.0), floori((80 - image.get_height()) / 2.0))
	preview.blit_rect(image, Rect2i(Vector2i.ZERO, image.get_size()), origin)
	return ImageTexture.create_from_image(preview)


func refresh_catalog() -> void:
	catalog.clear()
	for room: Dictionary in rooms:
		var index := catalog.add_item(room.name if not room.name.is_empty() else "Sem nome", thumbnail(room))
		catalog.set_item_tooltip(index, "%s · %d × %d tiles" % [room.name, room.width, room.height])
	if selected >= 0 and selected < rooms.size():
		catalog.select(selected)
		catalog.ensure_current_is_visible()
	count_label.text = "PEÇAS · %d" % rooms.size()


func refresh_inspector() -> void:
	if validity == null:
		return
	updating = true
	var room := current_room()
	var empty := room.is_empty()
	name_field.editable = not empty
	width_field.editable = not empty
	height_field.editable = not empty
	resize_button.disabled = empty
	for control in room_buttons:
		control.disabled = empty
	name_field.text = "" if empty else room.name
	validity.visible = not empty
	if empty:
		validity.text = ""
	else:
		width_field.value = room.width
		height_field.value = room.height
		var info: Dictionary = canvas.analysis
		var reason: String = info.get("error", "")
		if reason.is_empty():
			reason = library_problem
		validity.visible = not reason.is_empty()
		validity.text = reason
		validity.add_theme_color_override("font_color", Color("53dfb1") if reason.is_empty() else Color("ffb65d"))
	updating = false


func deck_ready() -> bool:
	var result := Rules.prepare_library(rooms)
	if not result.error.is_empty():
		if result.index >= 0:
			selected = result.index
		refresh()
		library_problem = result.error
		refresh_inspector()
		canvas.fit_room()
		show_error(result.error)
		return false
	library_problem = ""
	return true


func refresh_title() -> void:
	var dirty := Deck.encode(rooms) != saved_content
	var title := "Sem arquivo" if file_path.is_empty() else file_path.get_file()
	title_label.text = title + (" *" if dirty else "")
	DisplayServer.window_set_title("Room Builder — " + title_label.text)
	undo_button.disabled = undo_stack.is_empty()
	redo_button.disabled = redo_stack.is_empty()
	status.text = "Pendente" if dirty else ("Salvo" if not file_path.is_empty() else "Novo")


func refresh() -> void:
	library_problem = ""
	refresh_catalog()
	canvas.show_room(current_room())
	refresh_inspector()
	refresh_title()


func confirm_action(text: String, action: Callable, offer_save: bool = false) -> void:
	canvas.finish_stroke()
	pending_action = action
	confirmation.dialog_text = text
	confirmation.ok_button_text = "Descartar" if offer_save else "OK"
	save_before_button.visible = offer_save
	confirmation.popup_centered(Vector2i(480, 150))


func run_pending_action() -> void:
	var action := pending_action
	pending_action = Callable()
	if action.is_valid():
		action.call()


func guard_changes(action: Callable) -> void:
	canvas.finish_stroke()
	if Deck.encode(rooms) != saved_content:
		confirm_action("Salvar alterações?", action, true)
	else:
		action.call()


func show_open() -> void:
	exporting = false
	saving_as = false
	file_dialog.filters = PackedStringArray(["*.json ; JSON"])
	file_dialog.file_mode = FileDialog.FILE_MODE_OPEN_FILE
	file_dialog.title = "Abrir"
	file_dialog.popup_centered_ratio(0.75)


func show_save_as() -> void:
	canvas.finish_stroke()
	exporting = false
	saving_as = true
	file_dialog.filters = PackedStringArray(["*.piece_project.json ; Projeto"])
	file_dialog.file_mode = FileDialog.FILE_MODE_SAVE_FILE
	file_dialog.title = "Salvar como"
	file_dialog.current_file = "PROJETO_EDITAVEL.piece_project.json" if file_path.is_empty() else file_path.get_file()
	file_dialog.popup_centered_ratio(0.75)


func show_export() -> void:
	canvas.finish_stroke()
	if not deck_ready():
		return
	exporting = true
	saving_as = false
	file_dialog.filters = PackedStringArray(["*.piece_library.json ; Biblioteca"])
	file_dialog.file_mode = FileDialog.FILE_MODE_SAVE_FILE
	file_dialog.title = "Exportar"
	file_dialog.current_file = "EXPORTACAO_PARA_JOGO.piece_library.json" if export_path.is_empty() else export_path.get_file()
	file_dialog.popup_centered_ratio(0.75)


func save_deck() -> void:
	canvas.finish_stroke()
	exporting = false
	if file_path.is_empty():
		show_save_as()
	else:
		write_deck(file_path)


func file_selected(path: String) -> void:
	if file_dialog.file_mode == FileDialog.FILE_MODE_SAVE_FILE:
		var suffix := ".piece_library.json" if exporting else ".piece_project.json"
		var target := path
		if not target.to_lower().ends_with(suffix):
			target = target.trim_suffix(".json").trim_suffix(".piece_library").trim_suffix(".piece_project") + suffix
		write_deck(target)
		return
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		show_error("Abrir: %s" % error_string(FileAccess.get_open_error()))
		return
	if file.get_length() > 32 * 1024 * 1024:
		show_error("Arquivo grande demais.")
		return
	var parser := JSON.new()
	if parser.parse(file.get_as_text()) != OK:
		show_error("JSON · linha %d: %s" % [parser.get_error_line(), parser.get_error_message()])
		return
	var decoded := Deck.decode(parser.data)
	if decoded.has("error"):
		show_error(decoded.error)
		return
	canvas.finish_stroke()
	canvas.selection = Rect2i()
	rooms = decoded.rooms
	selected = 0 if not rooms.is_empty() else -1
	file_path = path if parser.data.format == Rules.DRAFT_FORMAT else ""
	export_path = path if parser.data.format == Rules.FORMAT else ""
	saved_content = Deck.encode(rooms) if not file_path.is_empty() else ""
	undo_stack.clear()
	redo_stack.clear()
	refresh()
	canvas.fit_room()
	flash_button(open_button, "✓")


func write_deck(path: String) -> void:
	if exporting and not deck_ready():
		return
	var text := Deck.encode(rooms, exporting)
	# Grava primeiro um temporário para preservar o deck anterior se a escrita falhar.
	var temporary := path + ".tmp"
	var file := FileAccess.open(temporary, FileAccess.WRITE)
	if file == null:
		show_error("Salvar: %s" % error_string(FileAccess.get_open_error()))
		after_save = Callable()
		return
	file.store_string(text)
	file.flush()
	var error := file.get_error()
	file.close()
	if error == OK:
		error = DirAccess.rename_absolute(temporary, path)
	if error != OK:
		show_error("Salvar: %s" % error_string(error))
		after_save = Callable()
		return
	if exporting:
		export_path = path
		status.text = "Exportado"
		flash_button(export_button, "✓")
		return
	file_path = path
	saved_content = text
	refresh_title()
	flash_button(save_as_button if saving_as else save_button, "✓")
	saving_as = false
	var action := after_save
	after_save = Callable()
	if action.is_valid():
		action.call()


func show_error(message: String) -> void:
	error_dialog.dialog_text = message
	error_dialog.popup_centered(Vector2i(520, 180))


func _unhandled_key_input(event: InputEvent) -> void:
	if file_dialog.visible or confirmation.visible or error_dialog.visible or help_dialog.visible or update_log_dialog.visible or event_menu.visible:
		return
	if not event is InputEventKey or not event.pressed or event.echo:
		return
	if event.keycode == KEY_G and not event.ctrl_pressed:
		bucket_toggle.button_pressed = not bucket_toggle.button_pressed
		get_viewport().set_input_as_handled()
		return
	var number: int = event.keycode - KEY_1
	if number >= 0 and number < tool_buttons.size() and not event.ctrl_pressed:
		tool_buttons[number].button_pressed = true
		get_viewport().set_input_as_handled()
		return
	if not event.ctrl_pressed:
		return
	match event.keycode:
		KEY_S:
			if event.shift_pressed:
				show_save_as()
			else:
				save_deck()
		KEY_O:
			guard_changes(show_open)
		KEY_Z:
			if event.shift_pressed:
				redo()
			else:
				undo()
		KEY_Y:
			redo()
		_:
			return
	get_viewport().set_input_as_handled()
