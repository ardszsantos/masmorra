extends Node2D
## Gate across a passage cut through the floor's wall. Closed while the exit is locked.
## The local origin is the center of the last floor cell before the cut; +direction leads out.

## Thin enough that cells on both sides keep clearance for the player body.
const GATE_THICKNESS := 4.0
const BAR_WIDTH := 4.0
const BAR_COUNT := 7

@export var bar_color := Color(0.62, 0.64, 0.7, 1.0)
@export var locked_color := Color(0.55, 0.2, 0.2, 1.0)

var direction := Vector2.RIGHT
var tile_size: float = 32.0
var _gate: CollisionShape2D
var _locked: bool = true


func configure(outward: Vector2i, tile: float, collision_layer: int) -> void:
	direction = Vector2(outward)
	tile_size = tile
	var body := StaticBody2D.new()
	body.name = "GateBody"
	body.collision_layer = collision_layer
	body.collision_mask = 0
	add_child(body)
	var shape := RectangleShape2D.new()
	shape.size = Vector2(GATE_THICKNESS, tile * 3.0)
	_gate = CollisionShape2D.new()
	_gate.shape = shape
	_gate.position = direction * tile * 0.5
	_gate.rotation = direction.angle()
	body.add_child(_gate)
	set_locked(_locked)


func set_locked(value: bool) -> void:
	_locked = value
	if is_instance_valid(_gate):
		_gate.set_deferred("disabled", not value)
	queue_redraw()


func _draw() -> void:
	if not _locked:
		return
	var across := Vector2(-direction.y, direction.x)
	var center := direction * tile_size * 0.5
	var half := tile_size * 1.5
	draw_line(center - across * half, center + across * half, locked_color, BAR_WIDTH)
	for index in range(BAR_COUNT):
		var offset := lerpf(-half, half, (index + 0.5) / BAR_COUNT)
		draw_line(center + across * offset - direction * 6.0, center + across * offset + direction * 6.0, bar_color, BAR_WIDTH)
