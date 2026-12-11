extends SceneTree
const Main = preload("res://main.tscn")
const Deck = preload("res://deck.gd")
var failures := 0

func _init() -> void:
	run.call_deferred()

func check(ok: bool, message: String) -> void:
	if not ok:
		failures += 1
		push_error(message)

func drag(app, start: Vector2i, end: Vector2i) -> void:
	var press := InputEventMouseButton.new()
	press.button_index = MOUSE_BUTTON_LEFT
	press.pressed = true
	press.position = app.canvas.offset + (Vector2(start) + Vector2(0.5, 0.5)) * app.canvas.tile_size
	app.canvas._gui_input(press)
	var motion := InputEventMouseMotion.new()
	motion.position = app.canvas.offset + (Vector2(end) + Vector2(0.5, 0.5)) * app.canvas.tile_size
	app.canvas._gui_input(motion)
	press.pressed = false
	app.canvas._input(press)

func run() -> void:
	var app = Main.instantiate()
	root.add_child(app)
	await process_frame
	app.rooms = [Deck.new_room("Selection", 12, 12)]
	app.refresh()
	app.canvas.fit_room()
	app.tool_buttons[3].button_pressed = true
	var original: Array = app.current_room().rows.duplicate()
	drag(app, Vector2i(4, 4), Vector2i(2, 2))
	var area := Rect2i(2, 2, 3, 3)
	check(app.canvas.selection == area, "Reverse drag creates persistent inclusive rectangle")
	check(app.current_room().rows == original, "Selecting never paints")
	app.undo()
	check(not app.canvas.selection.has_area(), "Undo selection")
	app.redo()
	check(app.canvas.selection == area, "Redo selection")
	app.bucket_toggle.button_pressed = true
	check(app.tool == 0 and app.canvas.selection == area, "Activating bucket leaves selection tool but preserves mask")
	app.bucket_toggle.button_pressed = false
	app.tool_buttons[0].button_pressed = true
	app.brush_field.value = 5
	drag(app, Vector2i(2, 2), Vector2i(2, 2))
	check(Deck.tile_at(app.current_room(), Vector2i(1, 2)) == "0", "Large brush clipped at boundary")
	check(Deck.tile_at(app.current_room(), Vector2i(4, 4)) == "1", "Brush paints inside")
	app.tool_buttons[1].button_pressed = true
	app.bucket_toggle.button_pressed = true
	drag(app, Vector2i(2, 2), Vector2i(2, 2))
	check(Deck.tile_at(app.current_room(), Vector2i(4, 4)) == "2", "Bucket fills selection")
	app.undo()
	app.change_selection(Rect2i())
	app.rooms[0] = Deck.new_room("Selection", 12, 12)
	app.refresh()
	app.change_selection(area)
	drag(app, Vector2i(2, 2), Vector2i(2, 2))
	check(Deck.tile_at(app.current_room(), Vector2i(5, 4)) == "0", "Bucket cannot escape through matching exterior")
	check(Deck.tile_at(app.current_room(), Vector2i(4, 4)) == "2", "Bucket fills connected interior")
	app.bucket_toggle.button_pressed = false
	Deck.set_tile(app.current_room(), Vector2i(2, 2), 1)
	app.current_room().entry = [2, 2]
	app.current_room().exits = [[2, 2]]
	app.current_room().enemy_spawns = [[2, 2]]
	var before: Dictionary = app.current_room().duplicate(true)
	app.event_target = Vector2i(0, 0)
	app.apply_event_menu_action(3)
	check(app.current_room() == before, "Event edits outside selection are ignored")
	app.tool_buttons[3].button_pressed = true
	app.stroke_before = app.snapshot()
	app.preview_selection_move(Vector2i(1, 0))
	app.preview_selection_move(Vector2i.ZERO)
	check(app.current_room() == before, "Backtracking an overlapping move restores original content")
	app.finish_paint()
	var history: int = app.undo_stack.size()
	drag(app, Vector2i(2, 2), Vector2i(3, 2))
	check(app.undo_stack.size() == history + 1, "Drag is one history action")
	check(app.canvas.selection == Rect2i(3, 2, 3, 3), "Move updates selection")
	check(Deck.tile_at(app.current_room(), Vector2i(2, 2)) == "0", "Move clears source")
	check(app.current_room().entry == [3, 2] and app.current_room().exits == [[3, 2]] and app.current_room().enemy_spawns == [[3, 2]], "All event types move with tiles")
	app.undo()
	check(app.current_room() == before and app.canvas.selection == area, "Undo restores source and selection")
	app.redo()
	app.nudge_selection(Vector2i(999, 999))
	check(app.canvas.selection.end == Vector2i(12, 12), "Move clamps without losing content")
	app.copy_selection()
	app.delete_selection()
	check(not app.current_room().has("entry"), "Delete includes markers")
	app.paste_selection()
	check(app.current_room().entry == [9, 9], "Paste includes markers")
	app.copy_selection(true)
	check(Deck.tile_at(app.current_room(), Vector2i(9, 9)) == "0", "Cut clears selection")
	app.undo()
	check(app.current_room().entry == [9, 9], "Cut is undoable")
	app.stroke_before = app.snapshot()
	app.canvas._painting = true
	app.preview_selection_move(Vector2i(-4, -4))
	app.cancel_selection()
	check(app.current_room().entry == [9, 9], "Escape cancels drag without loss")
	app.add_room()
	check(not app.canvas.selection.has_area(), "Selection does not leak between pieces")
	app.undo()
	check(app.canvas.selection == Rect2i(9, 9, 3, 3), "History restores selection across room changes")
	app.free()
	await process_frame
	print("Selection tests: %d failures" % failures)
	quit(1 if failures else 0)
