extends Control

const Rules = preload("res://piece_rules.gd")

signal stroke_started
signal paint_requested(cell: Vector2i, erase: bool)
signal stroke_finished
signal hovered(cell: Vector2i)
signal event_menu_requested(cell: Vector2i, screen_position: Vector2i)
signal analysis_changed
signal interaction_started

const COLORS := [Color("10141d"), Color("dce3ed"), Color("566983")]
const CANVAS_COLORS := [Color("2a3242"), Color("323b4d")]
const OPENING_COLOR := Color("70b7ff")
const SUGGESTION_COLOR := Color("ffb65d")
var analysis: Dictionary = {}
var _analysis_dirty := false
var _analysis_time := 0.0
var room: Dictionary = {}
var tile_size := 25.0
var offset := Vector2.ZERO
## Lado, em tiles, do contorno do cursor (grossura do pincel ativo).
var brush := 1
## Enquanto o usuário não usa zoom/mover, cada redimensionamento reenquadra a sala.
var _auto_fit := true
var _painting := false
var _erasing := false
var _panning := false
var _last_cell := Vector2i(-999, -999)
var _hover := Vector2i(-999, -999)
var marker_mode := ""
var selection := Rect2i()


func _ready() -> void:
	clip_contents = true
	focus_mode = Control.FOCUS_CLICK
	mouse_default_cursor_shape = Control.CURSOR_CROSS
	resized.connect(func():
		if _auto_fit:
			fit_room()
		queue_redraw())
	mouse_exited.connect(func(): _hover = Vector2i(-999, -999); queue_redraw())


func show_room(value: Dictionary) -> void:
	finish_stroke()
	if room.get("id", "") != value.get("id", ""):
		selection = Rect2i()
	room = value
	if not room.is_empty():
		selection = selection.intersection(Rect2i(0, 0, room.width, room.height))
	refresh_analysis()


func fit_room() -> void:
	if room.is_empty():
		return
	_auto_fit = true
	if size.x <= 64 or size.y <= 64:
		return
	tile_size = clampf(minf((size.x - 64) / room.width, (size.y - 64) / room.height), 4, 48)
	offset = (size - Vector2(room.width, room.height) * tile_size) * 0.5
	queue_redraw()


func finish_stroke() -> void:
	if _painting:
		_painting = false
		stroke_finished.emit()
	_panning = false


func _notification(what: int) -> void:
	if what == NOTIFICATION_APPLICATION_FOCUS_OUT:
		finish_stroke()


func _input(event: InputEvent) -> void:
	if event is InputEventMouseButton and not event.pressed:
		if event.button_index == MOUSE_BUTTON_LEFT or event.button_index == MOUSE_BUTTON_RIGHT:
			finish_stroke()
		if event.button_index == MOUSE_BUTTON_MIDDLE:
			_panning = false


func _gui_input(event: InputEvent) -> void:
	if event is InputEventMouseButton and event.pressed:
		if event.button_index == MOUSE_BUTTON_RIGHT and event.ctrl_pressed:
			interaction_started.emit()
			event_menu_requested.emit(cell_at(event.position), DisplayServer.mouse_get_position())
			accept_event()
			return
		if event.button_index in [MOUSE_BUTTON_LEFT, MOUSE_BUTTON_RIGHT, MOUSE_BUTTON_MIDDLE]:
			# O primeiro clique já tira o foco dos campos e ainda pinta/move a grade.
			interaction_started.emit()
			grab_focus()
	if room.is_empty():
		return
	if event is InputEventMouseButton and event.pressed:
		if event.button_index == MOUSE_BUTTON_WHEEL_UP or event.button_index == MOUSE_BUTTON_WHEEL_DOWN:
			var before: Vector2 = (event.position - offset) / tile_size
			_auto_fit = false
			tile_size = clampf(tile_size * (1.15 if event.button_index == MOUSE_BUTTON_WHEEL_UP else 1.0 / 1.15), 4, 80)
			offset = event.position - before * tile_size
			queue_redraw()
		elif event.button_index == MOUSE_BUTTON_MIDDLE:
			_panning = true
		elif event.button_index == MOUSE_BUTTON_LEFT or event.button_index == MOUSE_BUTTON_RIGHT:
			_painting = true
			_erasing = event.button_index == MOUSE_BUTTON_RIGHT
			_last_cell = cell_at(event.position)
			stroke_started.emit()
			paint_requested.emit(_last_cell, _erasing)
		accept_event()
	elif event is InputEventMouseMotion:
		_hover = cell_at(event.position)
		hovered.emit(_hover)
		if _panning:
			_auto_fit = false
			offset += event.relative
		elif _painting:
			if marker_mode == "box" and not _erasing:
				paint_requested.emit(_hover, false)
			else:
				paint_line(_last_cell, _hover)
			_last_cell = _hover
		queue_redraw()


## Quantos tiles o pincel avança para cima/esquerda a partir do cursor.
static func brush_offset(size: int) -> int:
	return floori((size - 1) / 2.0)


func cell_at(point: Vector2) -> Vector2i:
	var relative := (point - offset) / tile_size
	return Vector2i(floori(relative.x), floori(relative.y))


func paint_line(start: Vector2i, end: Vector2i) -> void:
	var distance := maxi(absi(end.x - start.x), absi(end.y - start.y))
	for step in range(1, distance + 1):
		var point := Vector2(start).lerp(Vector2(end), float(step) / distance).round()
		paint_requested.emit(Vector2i(point), _erasing)


func _draw() -> void:
	draw_rect(Rect2(Vector2.ZERO, size), Color("0b0e15"))
	if room.is_empty():
		return
	var has_geometry := false
	for y in range(room.height):
		var row: String = room.rows[y]
		for x in range(room.width):
			var rect := Rect2(offset + Vector2(x, y) * tile_size, Vector2.ONE * tile_size)
			var tile := int(row.substr(x, 1))
			has_geometry = has_geometry or tile != 0
			# Vazio em xadrez, como tela em branco: a área da sala fica visível antes de pintar.
			draw_rect(rect, CANVAS_COLORS[(x + y) % 2] if tile == 0 else COLORS[tile])
	if tile_size >= 10:
		for x in range(room.width + 1):
			var a := offset + Vector2(x * tile_size, 0)
			draw_line(a, a + Vector2(0, room.height * tile_size), Color(0.1, 0.15, 0.22, 0.35))
		for y in range(room.height + 1):
			var a := offset + Vector2(0, y * tile_size)
			draw_line(a, a + Vector2(room.width * tile_size, 0), Color(0.1, 0.15, 0.22, 0.35))
	draw_connections()
	draw_markers()
	if marker_mode != "box" and _hover.x >= 0 and _hover.y >= 0 and _hover.x < room.width and _hover.y < room.height:
		var corner := _hover - Vector2i.ONE * brush_offset(brush)
		draw_rect(Rect2(offset + Vector2(corner) * tile_size, Vector2.ONE * tile_size * brush), Color("70b7ff"), false, 2)
	draw_rect(Rect2(offset, Vector2(room.width, room.height) * tile_size), Color("566983"), false, 1)
	if selection.has_area():
		var bounds := Rect2(offset + Vector2(selection.position) * tile_size, Vector2(selection.size) * tile_size)
		draw_rect(bounds, Color(0.44, 0.88, 0.69, 0.10))
		draw_rect(bounds, Color("10141d"), false, 3)
		draw_rect(bounds, Color("6fe0b1"), false, 1.5)


func draw_markers() -> void:
	if room.has("entry"):
		draw_marker(Vector2i(room.entry[0], room.entry[1]), Color("55e39f"), "E")
	for point: Array in room.get("exits", []):
		draw_marker(Vector2i(point[0], point[1]), Color("70b7ff"), "S")
	for point: Array in room.get("enemy_spawns", []):
		draw_marker(Vector2i(point[0], point[1]), Color("ff6b52"), "I")


func draw_marker(cell: Vector2i, color: Color, text: String) -> void:
	var center := offset + (Vector2(cell) + Vector2(0.5, 0.5)) * tile_size
	draw_circle(center, maxf(6.0, tile_size * 0.32), color)
	draw_string(ThemeDB.fallback_font, center + Vector2(-4, 4), text, HORIZONTAL_ALIGNMENT_LEFT, -1, 11, Color("10141d"))



func invalidate_analysis() -> void:
	_analysis_dirty = true
	queue_redraw()


func _process(delta: float) -> void:
	_analysis_time += delta
	if _analysis_dirty and _analysis_time >= 0.12:
		refresh_analysis()


func refresh_analysis() -> void:
	_analysis_dirty = false
	_analysis_time = 0.0
	analysis = Rules.analyze(room) if not room.is_empty() else {}
	analysis_changed.emit()
	queue_redraw()


func draw_connections() -> void:
	if not analysis.has("_origin"):
		return
	var origin: Vector2i = analysis._origin
	var bounds := Rect2(offset + Vector2(origin) * tile_size,
		Vector2(analysis.width, analysis.height) * tile_size)
	draw_rect(bounds, Color(0.44, 0.72, 1.0, 0.4), false, 1)
	for problem_cell: Vector2i in analysis.get("_problem_cells", {}):
		var rect := Rect2(offset + Vector2(problem_cell + origin) * tile_size, Vector2.ONE * tile_size)
		draw_rect(rect, Color("ff6b52", 0.72))
		draw_rect(rect, Color("ffb65d"), false, 2)
	for side: String in Rules.SIDES:
		var direction: Vector2i = Rules.SIDES[side]
		var tangent := Vector2i(-direction.y, direction.x)
		var hint: Dictionary = analysis.get("_hints", {}).get(side, {})
		var available: bool = analysis.get("_ports", {}).has(side)
		if not available and not analysis.get("_problem_cells", {}).is_empty():
			continue
		var color := OPENING_COLOR if available else SUGGESTION_COLOR
		if not hint.is_empty():
			var edge: Vector2i = hint.edge + origin
			var edge_cells: Array[Vector2i] = []
			if hint.has("edges"):
				for opening_cell: Vector2i in hint.edges:
					edge_cells.append(opening_cell + origin)
			else:
				for step in range(-Rules.CONNECTION_WIDTH / 2, Rules.CONNECTION_WIDTH / 2 + 1):
					edge_cells.append(edge + tangent * step)
			for edge_cell: Vector2i in edge_cells:
				var rect := Rect2(offset + Vector2(edge_cell) * tile_size, Vector2.ONE * tile_size)
				draw_rect(rect, Color(color, 0.65 if available else 0.15))
				if available:
					draw_rect(rect, color, false, 1)
			for missing: Vector2i in hint.missing:
				var rect := Rect2(offset + Vector2(missing + origin) * tile_size, Vector2.ONE * tile_size)
				draw_rect(rect, Color(color, 0.3))
				draw_rect(rect, color, false, 1)
			if available:
				var tip := offset + (Vector2(edge) + Vector2(0.5, 0.5)) * tile_size
				var tail := tip - Vector2(direction) * tile_size * 1.5
				draw_line(tail, tip, color, 2)
				draw_line(tip, tip - Vector2(direction + tangent) * 5.0, color, 2)
				draw_line(tip, tip - Vector2(direction - tangent) * 5.0, color, 2)
