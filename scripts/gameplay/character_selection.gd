extends Node

const ReadyPose = preload("res://scripts/gameplay/nerd_b_ready_pose.gd")
@export_range(0.1, 5.0) var preparation_seconds: float = 1.0
var character_id: StringName = &"Nerd"
@onready var knowledge: Node = $"../Player/Knowledge"
@onready var gesture: Node = $"../StrokeGesture"
@onready var abilities: Node = $"../Player/Abilities"
var _pose: Node2D

func _ready() -> void:
	knowledge.preparation_changed.connect(_preparation_changed)

func select_character(_id: StringName) -> void:
	# Every requested id, including legacy "Nerd B" saves, resolves to the only character.
	character_id = &"Nerd"
	gesture.reset()
	gesture.prepared_bonk_mode = true
	gesture.bonk_prepared = false
	knowledge.reading_delay = preparation_seconds
	for ability in abilities.get_children():
		if ability.ability_id == &"book_bonk":
			ability.trigger_id = &"prepared_bonk"
	if is_instance_valid(_pose):
		_pose.queue_free()
	_pose = ReadyPose.new()
	$"../Player".add_child(_pose)

func _preparation_changed(ready: bool) -> void:
	gesture.bonk_prepared = ready and gesture.prepared_bonk_mode
	if is_instance_valid(_pose):
		_pose.visible = gesture.bonk_prepared
