extends Node2D
## Shows a floor by walking distance instead of all at once. The data layers keep every tile and
## all collision but are not drawn; this node draws only floor connected to its origins: cells
## within clear_depth in full, then fading rings, nothing farther. Revealed cells only ever get
## clearer, so the view recedes ahead of the player and never re-fogs behind.
## Place it as a sibling of the data layers, with the same position.

const Rules = preload("res://scripts/gameplay/piece_rules.gd")
## Opacity of each ring past clear_depth, nearest first. Floor past the last ring is not drawn.
const RING_ALPHAS: Array[float] = [0.72, 0.44, 0.2]
const HIDDEN := 1 << 20
const MIST_SHADER: Shader = preload("res://shaders/passage_mist.gdshader")
const MIST_NOISE: Texture2D = preload("res://shaders/fog_noise.tres")
## Empty cells kept around the depth map so its filtered edge never wraps onto tiles.
const MIST_MARGIN := 2

signal revealed_changed

## Walking distance, in cells, drawn in full.
@export_range(1, 64, 1) var clear_depth: int = 12
## Replaces the ring opacities with a continuous drifting mist. Set before setup().
@export var mist: bool = false
## Walking distance, in cells, that the mist leaves untouched.
@export_range(0, 32, 1) var mist_clear_depth: int = 3

var data_floor: TileMapLayer
var data_walls: TileMapLayer
## Cells that can be walked through; depth spreads over these only.
var floor_cells: Dictionary = {}
## Last walking distance from the origins per cell, up to the last ring. Exposed for fog and maps.
var depth: Dictionary = {}
var _floor_layers: Array[TileMapLayer] = []
var _wall_layers: Array[TileMapLayer] = []
var _floor_level: Dictionary = {}
var _wall_level: Dictionary = {}
var _excluded: Dictionary = {}
var _mist_material: ShaderMaterial
## Shortest walking distance each cell has been revealed at.
var _mist_depths: Dictionary = {}
var _mist_area := Rect2i()
var _mist_texture: ImageTexture


func setup(floor_data: TileMapLayer, wall_data: TileMapLayer, cells: Dictionary) -> void:
	data_floor = floor_data
	data_walls = wall_data
	floor_cells = cells
	position = floor_data.position
	if mist:
		_setup_mist()
	for level in range(RING_ALPHAS.size() + 1):
		_floor_layers.append(_visual_layer(floor_data, level))
	for level in range(RING_ALPHAS.size() + 1):
		_wall_layers.append(_visual_layer(wall_data, level))


## Reveals floor by walking distance from origins (cells in the data layers' coordinates).
func reveal_from(origins: Array) -> void:
	depth = Rules.path_depths(floor_cells, origins, clear_depth + RING_ALPHAS.size())
	var changed := false
	for cell: Vector2i in depth:
		var level := maxi(0, int(depth[cell]) - clear_depth)
		if _show(cell, level, data_floor, _floor_layers, _floor_level):
			changed = true
		for dy in range(-1, 2):
			for dx in range(-1, 2):
				var neighbor := cell + Vector2i(dx, dy)
				if data_walls.get_cell_source_id(neighbor) != -1 and _show(neighbor, level, data_walls, _wall_layers, _wall_level):
					changed = true
	if mist:
		_update_mist()
	if changed:
		revealed_changed.emit()


## Copies the current data of cells again, after the floor itself changed there.
func refresh_cells(cells: Array) -> void:
	for cell: Vector2i in cells:
		_refresh(cell, data_floor, _floor_layers, _floor_level)
		_refresh(cell, data_walls, _wall_layers, _wall_level)
	revealed_changed.emit()


## Cells never drawn by this floor, for example under a stairwell.
func exclude(cells: Array) -> void:
	for cell: Vector2i in cells:
		_excluded[cell] = true
		_erase(cell, _floor_layers, _floor_level)
		_erase(cell, _wall_layers, _wall_level)
	revealed_changed.emit()


## Removes cells from view for good, for example while the floor collapses.
func drop(cells: Array) -> void:
	exclude(cells)


## Revealed floor cells mapped to their level: 0 is clear, higher levels are fainter rings.
func revealed_floor() -> Dictionary:
	return _floor_level


func revealed_walls() -> Dictionary:
	return _wall_level


func is_revealed(cell: Vector2i) -> bool:
	return _floor_level.has(cell) or _wall_level.has(cell)


func level_count() -> int:
	return RING_ALPHAS.size() + 1


func _visual_layer(source: TileMapLayer, level: int) -> TileMapLayer:
	var layer := TileMapLayer.new()
	layer.tile_set = source.tile_set
	layer.texture_filter = source.texture_filter
	layer.collision_enabled = false
	if mist:
		layer.material = _mist_material
	elif level > 0:
		layer.modulate = Color(1.0, 1.0, 1.0, RING_ALPHAS[level - 1])
	add_child(layer)
	return layer


func _notification(what: int) -> void:
	if what == NOTIFICATION_TRANSFORM_CHANGED or what == NOTIFICATION_ENTER_TREE:
		_sync_mist_transform()


func _setup_mist() -> void:
	_mist_area = data_floor.get_used_rect().merge(data_walls.get_used_rect()).grow(MIST_MARGIN)
	var limit := float(clear_depth + RING_ALPHAS.size() + 1)
	_mist_material = ShaderMaterial.new()
	_mist_material.shader = MIST_SHADER
	_mist_material.set_shader_parameter(&"noise_texture", MIST_NOISE)
	_mist_material.set_shader_parameter(&"tile_size", float(data_floor.tile_set.tile_size.x))
	_mist_material.set_shader_parameter(&"map_origin", Vector2(_mist_area.position))
	_mist_material.set_shader_parameter(&"map_size", Vector2(_mist_area.size))
	_mist_material.set_shader_parameter(&"clear_depth", mist_clear_depth / limit)
	_mist_texture = ImageTexture.create_from_image(_mist_image())
	_mist_material.set_shader_parameter(&"depth_map", _mist_texture)
	set_notify_transform(true)
	_sync_mist_transform()


## The shader locates each pixel on the depth map wherever this floor stands.
func _sync_mist_transform() -> void:
	if _mist_material == null or not is_inside_tree():
		return
	var inverse := global_transform.affine_inverse()
	_mist_material.set_shader_parameter(&"inverse_x", inverse.x)
	_mist_material.set_shader_parameter(&"inverse_y", inverse.y)
	_mist_material.set_shader_parameter(&"inverse_origin", inverse.origin)


func _update_mist() -> void:
	var changed := false
	for cell: Vector2i in depth:
		if int(depth[cell]) < int(_mist_depths.get(cell, HIDDEN)):
			_mist_depths[cell] = depth[cell]
			changed = true
	if changed:
		_mist_texture.update(_mist_image())


## Depth per cell as a fraction of the reveal limit; unreached cells are fully hidden. Walls and
## empty cells take their nearest neighbor's depth, so filtering does not darken the edges.
func _mist_image() -> Image:
	var limit := clear_depth + RING_ALPHAS.size() + 1
	var spread := {}
	for cell: Vector2i in _mist_depths:
		for dy in range(-2, 3):
			for dx in range(-2, 3):
				var neighbor := cell + Vector2i(dx, dy)
				if not floor_cells.has(neighbor):
					spread[neighbor] = mini(int(spread.get(neighbor, limit)), int(_mist_depths[cell]))
	spread.merge(_mist_depths, true)
	var image := Image.create(maxi(1, _mist_area.size.x), maxi(1, _mist_area.size.y), false, Image.FORMAT_R8)
	image.fill(Color.WHITE)
	for cell: Vector2i in spread:
		if _mist_area.has_point(cell):
			image.set_pixelv(cell - _mist_area.position, Color(float(spread[cell]) / limit, 0.0, 0.0))
	return image


func _show(cell: Vector2i, level: int, source: TileMapLayer, layers: Array[TileMapLayer], levels: Dictionary) -> bool:
	if _excluded.has(cell):
		return false
	var current: int = levels.get(cell, HIDDEN)
	if level >= current:
		return false
	if current != HIDDEN:
		layers[current].erase_cell(cell)
	layers[level].set_cell(cell, source.get_cell_source_id(cell), source.get_cell_atlas_coords(cell),
		source.get_cell_alternative_tile(cell))
	levels[cell] = level
	return true


func _refresh(cell: Vector2i, source: TileMapLayer, layers: Array[TileMapLayer], levels: Dictionary) -> void:
	if not levels.has(cell):
		return
	var level: int = levels[cell]
	if source.get_cell_source_id(cell) == -1:
		layers[level].erase_cell(cell)
		levels.erase(cell)
		return
	layers[level].set_cell(cell, source.get_cell_source_id(cell), source.get_cell_atlas_coords(cell),
		source.get_cell_alternative_tile(cell))


func _erase(cell: Vector2i, layers: Array[TileMapLayer], levels: Dictionary) -> void:
	if levels.has(cell):
		layers[int(levels[cell])].erase_cell(cell)
		levels.erase(cell)
