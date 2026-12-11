extends Control
## Reward artwork remains on the doors; no screen-space guides are shown.

@export var rewards: Node
@export var player: Node2D
@export_range(0.2, 1.0, 0.05) var distant_scale: float = 0.45
@export_range(0.2, 1.0, 0.05) var nearby_scale: float = 0.7
@export var nearby_distance: float = 120.0
@export var distant_distance: float = 900.0


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
