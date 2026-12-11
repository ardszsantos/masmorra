extends Node2D
## A single canvas item draws pieces of the real floor atlas as they fall apart.

const MAX_TILES := 128
const TILE_LIFETIME := 0.42
const SCREEN_MARGIN := 100.0

var _pieces: Array[Fragment] = []
var _time := 0.0
var _tiles_emitted := 0


class Fragment extends RefCounted:
	var texture: Texture2D
	var region: Rect2
	var center: Vector2
	var velocity: Vector2
	var spin: float
	var born: float


func emit_tiles(layer: TileMapLayer, cells: Array) -> void:
	var screen := get_viewport_rect().grow(SCREEN_MARGIN)
	var to_screen := layer.get_global_transform_with_canvas()
	for cell: Vector2i in cells:
		if _tiles_emitted >= MAX_TILES:
			break
		var center := layer.map_to_local(cell)
		if not screen.has_point(to_screen * center):
			continue
		var source_id := layer.get_cell_source_id(cell)
		if source_id == -1:
			continue
		var atlas := layer.tile_set.get_source(source_id) as TileSetAtlasSource
		if atlas == null:
			continue
		var region := Rect2(atlas.get_tile_texture_region(layer.get_cell_atlas_coords(cell)))
		var local_center := to_local(layer.to_global(center))
		var half_width := floorf(region.size.x * 0.5)
		var split := floorf(lerpf(half_width * 0.65, half_width * 1.35, posmod(hash(cell), 29) / 28.0))
		_add_fragment(atlas.texture, Rect2(region.position, Vector2(split, region.size.y)),
			local_center + Vector2((split - region.size.x) * 0.5, 0.0), -1.0)
		_add_fragment(atlas.texture, Rect2(region.position + Vector2(split, 0.0), Vector2(region.size.x - split, region.size.y)),
			local_center + Vector2(split * 0.5, 0.0), 1.0)
		_tiles_emitted += 1


func _add_fragment(texture: Texture2D, region: Rect2, center: Vector2, direction: float) -> void:
	var fragment := Fragment.new()
	fragment.texture = texture
	fragment.region = region
	fragment.center = center
	fragment.velocity = Vector2(direction * 24.0, -18.0)
	fragment.spin = direction * 3.5
	fragment.born = _time
	_pieces.append(fragment)


func advance(delta: float) -> void:
	_time += delta
	for index in range(_pieces.size() - 1, -1, -1):
		if _time - _pieces[index].born >= TILE_LIFETIME:
			_pieces.remove_at(index)
	queue_redraw()


func is_finished() -> bool:
	return _pieces.is_empty()


func _draw() -> void:
	for fragment: Fragment in _pieces:
		var age := _time - fragment.born
		var position_offset := fragment.velocity * age + Vector2(0.0, 330.0) * age * age
		var shrink := 1.0 - 0.8 * pow(age / TILE_LIFETIME, 2.0)
		var shade := 1.0 - 0.55 * age / TILE_LIFETIME
		draw_set_transform(fragment.center + position_offset, fragment.spin * age, Vector2.ONE * shrink)
		draw_texture_rect_region(fragment.texture, Rect2(-fragment.region.size * 0.5, fragment.region.size),
			fragment.region, Color(shade, shade, shade))
