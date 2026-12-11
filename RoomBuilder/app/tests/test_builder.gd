extends SceneTree
const Main = preload("res://main.tscn")
const Deck = preload("res://deck.gd")
const Rules = preload("res://piece_rules.gd")
var failures := 0

func _init() -> void:
	run.call_deferred()

func check(ok: bool, message: String) -> void:
	if not ok:
		failures += 1
		push_error(message)

func run() -> void:
	var app = Main.instantiate()
	root.add_child(app)
	await process_frame
	check(app.tool_buttons.size() == 4, "The toolbar contains geometry tools and selection")
	check(app.update_log_button.text == "Notas", "The changelog has a visible button")
	app.update_log_button.pressed.emit()
	await process_frame
	check(app.update_log_dialog.visible, "The changelog button opens its window")
	check(app.update_log_content.text.contains("Seleção persistente") and app.update_log_content.text.contains("Conexões automáticas"), "The changelog describes current editing features")
	app.update_log_dialog.hide()
	var project := "res://../test-output/unfinished.piece_project.json"
	app.write_deck(project)
	check(FileAccess.file_exists(project), "Save does not reject unfinished work")
	app.file_dialog.file_mode = FileDialog.FILE_MODE_OPEN_FILE
	app.file_selected(project)
	check(app.rooms.size() == 1 and app.file_path == project, "Drafts reopen as editable projects")
	Deck.rectangle(app.current_room())
	app.refresh()
	check(app.canvas.analysis._ports.size() == 4, "The canvas displays automatic openings")
	check(app.deck_ready(), "The complete library passes the real assembly contract")
	app.exporting = true
	var exported := "res://../test-output/builder-export.piece_library.json"
	app.write_deck(exported)
	check(app.file_path == project, "Export does not replace the project save target")
	var data: Variant = JSON.parse_string(FileAccess.get_file_as_string(exported))
	check(not Rules.read_document(data, true).has("error"), "The builder emits the game format")
	var valid_rooms: Array = app.rooms.duplicate(true)
	var previous_export := FileAccess.get_file_as_string(exported)
	app.rooms = [Deck.new_room("Incomplete")]
	app.write_deck(exported)
	check(FileAccess.get_file_as_string(exported) == previous_export, "An invalid export cannot overwrite a working library")
	app.error_dialog.hide()
	app.rooms = valid_rooms
	app.refresh()
	app.file_selected(exported)
	check(app.file_path.is_empty(), "Opening a runtime library cannot overwrite it with an unfinished project")
	app.stroke_before = app.snapshot()
	app.brush_field.value = 1
	app.tool = 1
	app.paint_cell(Vector2i(20, 18), false)
	app.finish_paint()
	check(app.current_room().rows[18][20] == "2", "Painting changes geometry")
	app.undo()
	check(app.current_room().rows[18][20] == "1", "Undo restores the geometry and automatic analysis")
	app.redo()
	check(app.current_room().rows[18][20] == "2", "Redo restores the edit")
	app.duplicate_room()
	check(app.rooms.size() == 2 and app.rooms[0].id != app.rooms[1].id, "Duplication gives pieces independent identities")
	app.free()
	await process_frame
	print("Builder workflow tests: %d failures" % failures)
	quit(1 if failures else 0)
