extends Node2D
## The first piece of the next floor beyond an exit, on the same plane and grid as the current
## floor. It is real geometry: the room's tile set and art, wall collision, and the connector from
## the exit's wall cut to the piece. It is drawn by walking distance from the passage, so the near
## part is clear, the far part thins into rings and floor that is not connected never shows.
## Cell coordinates are the current floor's own.

const TileArt = preload("res://scripts/gameplay/tile_art.gd")
const StreamedTiles = preload("res://scripts/gameplay/streamed_tiles.gd")
## Walking distance from the passage drawn in full before the player enters it.
const PREVIEW_CLEAR_DEPTH := 9

var plan: Dictionary = {}
var data_floor: TileMapLayer
var data_walls: TileMapLayer
var streamer: StreamedTiles
## Cells the passage starts from: the connector row next to the wall cut.
var origins: Array[Vector2i] = []
## The current floor's view while the way to this passage is still unrevealed.
var _approach_view: StreamedTiles
## Walkable cell on the active side of the gate.
var _threshold_cell := Vector2i.ZERO


func configure(passage: Dictionary, room: Node2D) -> void:
	plan = passage
	name = "PassagePreview"
	var room_floor: TileMapLayer = room.floor_layer
	var room_walls: TileMapLayer = room.wall_layer
	data_floor = _data_layer(room_floor, "Floor")
	data_walls = _data_layer(room_walls, "Walls")
	for cell: Vector2i in passage.floor:
		data_floor.set_cell(cell, room.floor_source_id, room.floor_atlas_coords)
	for cell: Vector2i in passage.walls:
		data_walls.set_cell(cell, room.wall_source_id, room.wall_atlas_coords)
	var art_seed := hash("%s:%s" % [String(passage.piece.id), passage.landing])
	TileArt.apply(data_floor, data_walls, art_seed, room.floor_wear_coverage, room.floor_patch_radius)
	data_floor.update_internals()
	data_walls.update_internals()
	streamer = StreamedTiles.new()
	streamer.name = "View"
	add_child(streamer)
	streamer.clear_depth = PREVIEW_CLEAR_DEPTH
	streamer.mist_clear_depth = PREVIEW_CLEAR_DEPTH
	streamer.mist = true
	streamer.setup(data_floor, data_walls, passage.floor)
	var direction: Vector2i = passage.opening.direction
	var across := Vector2i(-direction.y, direction.x)
	for side in range(-1, 2):
		origins.append(Vector2i(passage.opening.outside) + across * side)
	_threshold_cell = passage.opening.mouth
	_approach_view = room.streamer
	if _approach_view == null:
		streamer.reveal_from(origins)
		return
	_approach_view.revealed_changed.connect(_check_approach)
	_check_approach()


## Reveals from the player as well while they walk through the passage.
func reveal_toward(player_cell: Vector2i) -> void:
	if _approach_view == null and streamer.revealed_floor().has(player_cell):
		var from: Array = origins.duplicate()
		from.append(player_cell)
		streamer.reveal_from(from)


## Shows the preview only once the current floor is revealed all the way up to it.
func _check_approach() -> void:
	if _approach_view.revealed_floor().has(_threshold_cell):
		_stop_watching()
		streamer.reveal_from(origins)


func _stop_watching() -> void:
	if is_instance_valid(_approach_view) and _approach_view.revealed_changed.is_connected(_check_approach):
		_approach_view.revealed_changed.disconnect(_check_approach)
	_approach_view = null


## Removes walls where the grown floor joins the slice, so only one set of walls stands there.
func clear_walls(cells: Array) -> void:
	for cell: Vector2i in cells:
		data_walls.erase_cell(cell)
	streamer.refresh_cells(cells)


## Floor cells per tile: [source id, atlas coords, alternative], for copying the art exactly.
func floor_art() -> Dictionary:
	return _art(data_floor)


func wall_art() -> Dictionary:
	return _art(data_walls)


func _art(layer: TileMapLayer) -> Dictionary:
	var result := {}
	for cell: Vector2i in layer.get_used_cells():
		result[cell] = [layer.get_cell_source_id(cell), layer.get_cell_atlas_coords(cell), layer.get_cell_alternative_tile(cell)]
	return result


func _data_layer(source: TileMapLayer, layer_name: String) -> TileMapLayer:
	var layer := TileMapLayer.new()
	layer.name = layer_name
	layer.tile_set = source.tile_set
	layer.position = source.position
	# Data layers keep collision but are drawn through the streamer only.
	layer.visible = false
	add_child(layer)
	return layer
