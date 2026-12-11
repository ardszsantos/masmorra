extends Area2D
## Room exit: a gate, a connector, and a same-plane preview of the next floor.

const ExitPassage = preload("res://scripts/gameplay/exit_passage.gd")
const PassagePreview = preload("res://scripts/gameplay/passage_preview.gd")

## Emitted when the player enters the connector past an unlocked gate.
signal travel_requested(body: CharacterBody2D)

@export var enabled: bool = true
@export var locked: bool = false

## First piece of the next floor: {"piece", "entry", optional "entry_side"}.
var slice: Dictionary = {}
var gate: ExitPassage
var preview: PassagePreview
var _threshold: CollisionShape2D


func _ready() -> void:
	_threshold = get_node_or_null("CollisionShape2D") as CollisionShape2D
	set_locked(locked)
	if not body_entered.is_connected(_on_body_entered):
		body_entered.connect(_on_body_entered)


## Builds the passage: the gate at this exit, and the previewed piece beyond the wall in room.
func configure_passage(plan: Dictionary, room: Node2D, tile: float, wall_collision_layer: int) -> void:
	slice = {"piece": plan.piece, "entry": plan.entry, "entry_side": plan.side}
	var direction: Vector2i = plan.opening.direction
	gate = ExitPassage.new()
	gate.name = "Gate"
	add_child(gate)
	gate.configure(direction, tile, wall_collision_layer)
	preview = PassagePreview.new()
	room.add_child(preview)
	preview.configure(plan, room)
	# The connector starts preparing the destination; the commit line is farther inside.
	_place_threshold(to_local(room.cell_world(plan.opening.outside)), Vector2(direction),
		Vector2(tile * 0.75, tile * 3.0 - 8.0))
	set_locked(locked)


## Global point where the next floor's entry lies.
func landing_global() -> Vector2:
	return preview.data_floor.to_global(preview.data_floor.map_to_local(preview.plan.landing)) \
		if is_instance_valid(preview) else global_position


func is_passage() -> bool:
	return is_instance_valid(gate)


func set_locked(value: bool) -> void:
	locked = value
	if is_instance_valid(gate):
		gate.set_locked(value)
	var status := get_node_or_null("Status") as Label
	if status != null:
		status.text = "Trancada" if locked else "Seguir"


## What the minimap draws for this exit, in the room's cells: revealed preview floor and walls
## with their visibility levels, the connector route, and whether the destination is stacked.
func preview_footprint() -> Dictionary:
	if is_instance_valid(preview):
		return {"floor": preview.streamer.revealed_floor(), "walls": preview.streamer.revealed_walls(),
			"route": preview.plan.route, "stacked": false}
	return {"floor": {}, "walls": {}, "route": {}, "stacked": false}


func _place_threshold(local_position: Vector2, direction: Vector2, size: Vector2) -> void:
	if _threshold == null:
		return
	var shape := RectangleShape2D.new()
	shape.size = size
	_threshold.shape = shape
	_threshold.rotation = direction.angle()
	_threshold.position = local_position


func _on_body_entered(body: Node2D) -> void:
	if not enabled or locked:
		return
	if not body is CharacterBody2D or not body.is_in_group("player"):
		return
	travel_requested.emit(body)
