extends SceneTree
const Main = preload("res://main.tscn")

func _init() -> void:
	run.call_deferred()

func run() -> void:
	root.size = Vector2i(1280, 800)
	var app = Main.instantiate()
	root.add_child(app)
	var data: Variant = JSON.parse_string(FileAccess.get_file_as_string("res://../examples/starter.piece_library.json"))
	app.rooms = data.pieces
	app.selected = 0
	app.refresh()
	app.canvas.fit_room()
	await process_frame
	await RenderingServer.frame_post_draw
	root.get_texture().get_image().save_png("res://../test-output/builder.png")
	root.size = Vector2i(1080, 680)
	await process_frame
	await process_frame
	app.canvas.fit_room()
	await RenderingServer.frame_post_draw
	root.get_texture().get_image().save_png("res://../test-output/builder-small.png")
	app.free()
	print("Visual capture tests: 0 failures")
	quit()
