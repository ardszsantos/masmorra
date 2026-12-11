extends Node2D
## The first piece of the stacked floor below a stair, anchored at the stair landing.
## Visual only and drawn in natural colors; the passage fog material thins it with distance and
## keeps it beneath the active floor, so it shows through the stairwell. The floor below is grown
## from this same slice, so its cells land exactly where they were drawn.
## The local origin is the landing cell center; one cell is tile_size local units.

const Rules = preload("res://scripts/gameplay/piece_rules.gd")

## Walking distance drawn from the landing; the fog hides cells before this edge.
@export_range(1, 16, 1) var radius_cells: int = 6
## Walking distance from the landing that keeps full opacity.
@export_range(0, 16, 1) var clear_cells: int = 2
## Opacity of the farthest drawn cells, before the fog material applies.
@export_range(0.0, 1.0, 0.05) var far_alpha: float = 0.35
@export var wall_color := Color(0.1, 0.11, 0.16, 1.0)

var floor_texture: Texture2D
var tile_size: float = 32.0
## Visible cells as offsets from the slice entry, in cells.
var floor_offsets: Array[Vector2i] = []
var wall_offsets: Array[Vector2i] = []
## Walking distance from the entry per visible offset; walls take their nearest floor's.
var _depths: Dictionary = {}


func configure(slice: Dictionary, tile: float, texture: Texture2D) -> void:
	tile_size = tile
	floor_texture = texture
	floor_offsets.clear()
	wall_offsets.clear()
	var piece: Dictionary = slice.piece
	var entry: Vector2i = slice.entry
	var floor_cells: Dictionary = piece._floor_cells
	_depths.clear()
	# Only floor reachable from the entry shows, however close other floor lies.
	var reached: Dictionary = Rules.path_depths(floor_cells, [entry], radius_cells)
	for cell: Vector2i in reached:
		floor_offsets.append(cell - entry)
		_depths[cell - entry] = reached[cell]
	# The generator rings every floor cell with walls; mirror that around the visible floor.
	var walls := {}
	for offset: Vector2i in floor_offsets:
		for dy in range(-1, 2):
			for dx in range(-1, 2):
				var neighbor := entry + offset + Vector2i(dx, dy)
				if not floor_cells.has(neighbor):
					var wall := neighbor - entry
					walls[wall] = mini(int(walls.get(wall, radius_cells)), int(_depths[offset]))
	wall_offsets.assign(walls.keys())
	_depths.merge(walls)
	queue_redraw()


## World centers of the visible floor cells.
func floor_points() -> PackedVector2Array:
	var points := PackedVector2Array()
	for offset: Vector2i in floor_offsets:
		points.append(to_global(Vector2(offset) * tile_size))
	return points


func _draw() -> void:
	var size := Vector2.ONE * tile_size
	var half := size * 0.5
	for offset: Vector2i in wall_offsets:
		var color := wall_color
		color.a *= _path_alpha(offset)
		draw_rect(Rect2(Vector2(offset) * tile_size - half, size), color)
	for offset: Vector2i in floor_offsets:
		var cell_rect := Rect2(Vector2(offset) * tile_size - half, size)
		var tint := Color(1.0, 1.0, 1.0, _path_alpha(offset))
		if floor_texture != null:
			draw_texture_rect(floor_texture, cell_rect, false, tint)
		else:
			draw_rect(cell_rect, tint)


func _path_alpha(offset: Vector2i) -> float:
	var span := maxf(1.0, float(radius_cells - clear_cells))
	return lerpf(1.0, far_alpha, clampf((int(_depths[offset]) - clear_cells) / span, 0.0, 1.0))
