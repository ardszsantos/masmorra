extends Node2D
## A walkable stair that descends from an exit cell to the floor below.
## Owns the stair art, its side rails, the lock gate at the top and the cap at the bottom.
## Coordinates are local to the owning exit, whose origin is the center of the top cell.

## Cells across the stair; matches the 3 × 3 walkable rule of the room generator.
const WIDTH_CELLS := 3
## Colliders straddle the band edge; at 4 px every adjacent cell center, inside or outside,
## keeps 14 local px (about 18 world px) of clearance for the 16.5 px player body.
const RAIL_THICKNESS := 4.0
const RAIL_DRAW_WIDTH := 6.0

@export var top_color := Color(0.42, 0.44, 0.5, 1.0)
@export var bottom_color := Color(0.05, 0.05, 0.08, 1.0)
@export var edge_color := Color(0.18, 0.2, 0.25, 1.0)
@export var rail_color := Color(0.62, 0.64, 0.7, 1.0)
@export var locked_gate_color := Color(0.55, 0.2, 0.2, 1.0)
@export_range(2, 12, 1) var steps_per_cell: int = 3
@export_range(0.0, 1.0, 0.05) var step_opacity: float = 0.4

var direction := Vector2.DOWN
var length_cells: int = 1
var tile_size: float = 32.0
var _body: StaticBody2D
var _gate: CollisionShape2D
var _locked: bool = true


## Builds the stair along direction. collision_layer matches the room walls.
func configure(descent: Vector2i, cells: int, tile: float, collision_layer: int) -> void:
	direction = Vector2(descent)
	length_cells = maxi(1, cells)
	tile_size = tile
	if is_instance_valid(_body):
		_body.free()
	_body = StaticBody2D.new()
	_body.name = "StairBody"
	_body.collision_layer = collision_layer
	_body.collision_mask = 0
	add_child(_body)
	# Colliders are centered on the band edges so cells on both sides keep equal clearance.
	var half_width := half_width_local()
	var start := -tile_size * 0.5
	var end := bottom_edge_local()
	var middle := (start + end) * 0.5
	var span := end - start
	var across := Vector2(-direction.y, direction.x)
	# Side rails keep walkers from stepping off the ramp onto the floor above.
	_add_box(direction * middle + across * half_width, span, RAIL_THICKNESS)
	_add_box(direction * middle - across * half_width, span, RAIL_THICKNESS)
	# The bottom cap is removed with the room collision once the descent commits.
	_add_box(direction * end, RAIL_THICKNESS, half_width * 2.0)
	_gate = _add_box(direction * start, RAIL_THICKNESS, half_width * 2.0)
	set_locked(_locked)
	queue_redraw()


func set_locked(value: bool) -> void:
	_locked = value
	if is_instance_valid(_gate):
		_gate.set_deferred("disabled", not value)
	queue_redraw()


func half_width_local() -> float:
	return tile_size * WIDTH_CELLS * 0.5


## Distance along the descent from the top cell center to the bottom edge of the stair.
func bottom_edge_local() -> float:
	return tile_size * (length_cells + 0.5)


## Cells under the stair band, as offsets from the top cell; the floor above is not drawn there.
func footprint_offsets() -> Array[Vector2i]:
	var cells: Array[Vector2i] = []
	var along := Vector2i(direction)
	var across := Vector2i(-along.y, along.x)
	for step in range(length_cells + 1):
		for side in range(-1, 2):
			cells.append(along * step + across * side)
	return cells


## Local point where the floor below begins; the next room's entry is anchored here.
func landing_local() -> Vector2:
	return direction * tile_size * length_cells


func _add_box(center: Vector2, along: float, across_size: float) -> CollisionShape2D:
	var shape := RectangleShape2D.new()
	# The rectangle is authored with x along the descent and rotated into place.
	shape.size = Vector2(along, across_size)
	var collision := CollisionShape2D.new()
	collision.shape = shape
	collision.position = center
	collision.rotation = direction.angle()
	_body.add_child(collision)
	return collision


func _draw() -> void:
	var across := Vector2(-direction.y, direction.x)
	var half_width := half_width_local()
	var start := -tile_size * 0.5
	var end := bottom_edge_local()
	var count := maxi(1, (length_cells + 1) * steps_per_cell)
	var step := (end - start) / count
	for index in range(count):
		var near := start + step * index
		var far := near + step
		var shade := top_color.lerp(bottom_color, float(index) / maxf(1.0, count - 1.0))
		# The stairwell is open: the floor below shows through thin steps.
		shade.a = step_opacity
		var points := PackedVector2Array([
			direction * near + across * half_width,
			direction * far + across * half_width,
			direction * far - across * half_width,
			direction * near - across * half_width])
		draw_colored_polygon(points, shade)
		# A darker lip on the far edge of each step reads as a drop.
		draw_line(direction * far + across * half_width, direction * far - across * half_width, edge_color, 2.0)
	draw_line(direction * start + across * half_width, direction * end + across * half_width, rail_color, RAIL_DRAW_WIDTH)
	draw_line(direction * start - across * half_width, direction * end - across * half_width, rail_color, RAIL_DRAW_WIDTH)
	if _locked:
		draw_line(direction * start + across * half_width, direction * start - across * half_width, locked_gate_color, RAIL_DRAW_WIDTH)
