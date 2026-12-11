extends Node2D

const BOOK: Texture2D = preload("res://assets/abilities/nerd_book.svg")
const PlayerVisual = preload("res://scripts/gameplay/player_visual.gd")
const BOOK_SIZE := Vector2(26.0, 18.0)
const HAND_COLOR := Color("c58e75")
const SLEEVE_COLOR := Color("59404a")
const OUTLINE_COLOR := Color("292330")
var _age: float = 0.0
@onready var _visual: PlayerVisual = $"../Visual"
@onready var _knowledge: Node = $"../Knowledge"

func _ready() -> void:
	visible = false
	z_index = 3
	texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	visibility_changed.connect(_on_visibility_changed)
	_knowledge.changed.connect(_on_knowledge_changed)

func _on_visibility_changed() -> void:
	if visible and is_node_ready():
		_age = 0.0
		_visual.face_reading_pose()
		queue_redraw()

func _on_knowledge_changed(_stacks: int, _progress: float, _reading: bool) -> void:
	if visible:
		$"../Visual/HandSocket/ReadingBook".hide()

func _process(delta: float) -> void:
	if not visible:
		return
	_age += delta
	queue_redraw()

func _draw() -> void:
	# A frontal reading stance exposes both grips instead of hiding the prop
	# behind the back-facing sprite. Release still aims from the input stroke.
	var lift := roundf(sin(_age * 3.0) * 0.6)
	var center := Vector2(0.0, 7.0 + lift)
	for side: float in [-1.0, 1.0]:
		var shoulder := Vector2(side * 9.0, 0.0)
		var elbow := Vector2(side * 13.0, 10.0)
		var hand := center + Vector2(side * 10.0, 5.0)
		var arm := PackedVector2Array([shoulder, elbow, hand])
		draw_polyline(arm, OUTLINE_COLOR, 7.0, false)
		draw_polyline(arm, SLEEVE_COLOR, 4.0, false)
	draw_texture_rect(BOOK, Rect2(center - BOOK_SIZE * 0.5, BOOK_SIZE), false)
	for side: float in [-1.0, 1.0]:
		var hand := center + Vector2(side * 10.0, 5.0)
		draw_rect(Rect2(hand - Vector2(3.0, 2.0), Vector2(6.0, 5.0)), OUTLINE_COLOR)
		draw_rect(Rect2(hand - Vector2(2.0, 2.0), Vector2(4.0, 3.0)), HAND_COLOR)
	draw_string(ThemeDB.fallback_font, Vector2(-43, -48), "Bonk pronto", HORIZONTAL_ALIGNMENT_LEFT, -1, 14, Color(0.35, 1.0, 0.48))

func _exit_tree() -> void:
	if is_instance_valid(_knowledge) and _knowledge.changed.is_connected(_on_knowledge_changed):
		_knowledge.changed.disconnect(_on_knowledge_changed)
