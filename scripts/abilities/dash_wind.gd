extends Node2D
## Wind outline of the dash damage circle. Presentation only: it reads the owning dash ability.
## Its parent is not a CanvasItem, so sprite offsets, scale and tint never affect it.
## `heat` is a neutral presentation input: 0 is the plain wind, 1 a fully fire-infused wind
## that sheds a few ember specks. Whoever wants a hotter wind sets it; the wind never asks why.

const DashAbility = preload("res://scripts/abilities/dash_ability.gd")
## Sentinel birth time for speck pool entries that are not alive.
const NEVER: float = -1000.0
## Streak lanes the specks shed from, as fractions of the hit radius (matches the shader).
const SPECK_LANES: Array[float] = [1.0, -1.0, 0.62, -0.4]

@export_range(0.02, 0.4, 0.01) var fade_duration: float = 0.1
@export_range(0.0, 120.0, 1.0) var tail_length: float = 44.0

@export_group("Heat")
## 0 = plain wind, 1 = fully fire-infused.
@export_range(0.0, 1.0, 0.01) var heat: float = 0.0:
	set = set_heat
## Fire palette written into the wind shader and used by the specks.
@export var ember_color: Color = Color(0.56, 0.16, 0.07)
@export var flame_color: Color = Color(0.89, 0.42, 0.11)
@export var hot_color: Color = Color(1.0, 0.77, 0.29)

@export_group("Ember specks")
## Heat below which no specks are shed.
@export_range(0.0, 1.0, 0.01) var speck_min_heat: float = 0.5
## Specks shed per second at heat 1; scales down to zero at `speck_min_heat`.
@export_range(0.0, 200.0, 1.0) var specks_per_second_at_full: float = 40.0
@export_range(0, 64, 1) var max_specks: int = 16
@export_range(0.05, 1.0, 0.01) var speck_life: float = 0.3
## World pixels per art texel (the 2x scaled character art).
@export_range(1.0, 8.0, 0.5) var speck_texel: float = 2.0
## Backward drift and upward rise speed ranges of a speck, in world pixels per second.
@export var speck_back_speed: Vector2 = Vector2(10.0, 40.0)
@export var speck_rise_speed: Vector2 = Vector2(10.0, 30.0)

var _elapsed: float = 0.0
var _fade_tween: Tween
var _rng := RandomNumberGenerator.new()
var _speck_time: float = 0.0
var _speck_budget: float = 0.0
var _speck_head: int = 0
var _speck_origin := PackedVector2Array()
var _speck_velocity := PackedVector2Array()
var _speck_born := PackedFloat32Array()
var _speck_layer: Node2D
@onready var _dash: DashAbility = get_parent() as DashAbility
@onready var _controller: Node = _dash.get_parent()
@onready var _body: Node2D = _controller.get_parent() as Node2D
@onready var _material: ShaderMaterial = material as ShaderMaterial


func _ready() -> void:
	_rng.randomize()
	_material.set_shader_parameter(&"ember_color", ember_color)
	_material.set_shader_parameter(&"flame_color", flame_color)
	_material.set_shader_parameter(&"hot_color", hot_color)
	set_heat(heat)
	_speck_origin.resize(max_specks)
	_speck_velocity.resize(max_specks)
	_speck_born.resize(max_specks)
	_speck_born.fill(NEVER)
	# Specks stay where they were shed, so they draw in world space without the wind shader.
	_speck_layer = Node2D.new()
	_speck_layer.top_level = true
	_speck_layer.draw.connect(_draw_specks)
	add_child(_speck_layer)
	_clear()
	_controller.connect("ability_started", _on_ability_started)
	_dash.dash_finished.connect(_on_dash_finished)


func set_heat(value: float) -> void:
	heat = clampf(value, 0.0, 1.0)
	var shader_material := material as ShaderMaterial
	if shader_material != null:
		shader_material.set_shader_parameter(&"heat", heat)


func _physics_process(delta: float) -> void:
	# Runs after the player's physics step, so this is the position the damage query used.
	_elapsed += delta
	global_position = _body.global_position
	_material.set_shader_parameter(&"travel", minf(1.0, _elapsed / _dash.duration))
	_update_specks(delta)


func _draw() -> void:
	var extent: float = _dash.hit_radius + tail_length
	draw_rect(Rect2(-Vector2.ONE * extent, Vector2.ONE * extent * 2.0), Color.WHITE)


func _on_ability_started(ability: Node) -> void:
	if ability != _dash:
		return
	_clear()
	_elapsed = 0.0
	global_position = _body.global_position
	_material.set_shader_parameter(&"hit_radius", _dash.hit_radius)
	_material.set_shader_parameter(&"tail_length", tail_length)
	_material.set_shader_parameter(&"direction", _dash.get_dash_direction())
	_material.set_shader_parameter(&"travel", 0.0)
	_material.set_shader_parameter(&"fade", 1.0)
	queue_redraw()
	show()
	set_physics_process(true)


func _on_dash_finished() -> void:
	var step_time: float = get_physics_process_delta_time()
	# A dash cut short (death, stun, room change) removes the wind at once.
	if _elapsed + step_time < _dash.duration - 0.001:
		_clear()
		return
	set_physics_process(false)
	global_position = _body.global_position
	_material.set_shader_parameter(&"travel", 1.0)
	# The wind stays where the dash ended while it dissolves.
	_fade_tween = create_tween()
	_fade_tween.tween_property(_material, "shader_parameter/fade", 0.0, fade_duration)
	_fade_tween.tween_callback(hide)


## Sheds specks from the trailing streaks at a rate that grows with heat above the threshold.
func _update_specks(delta: float) -> void:
	_speck_time += delta
	if _speck_born.is_empty():
		return
	var rate := specks_per_second_at_full * clampf(inverse_lerp(speck_min_heat, 1.0, heat), 0.0, 1.0) if heat > speck_min_heat else 0.0
	_speck_budget += rate * delta
	var direction: Vector2 = _dash.get_dash_direction()
	var normal := direction.orthogonal()
	var radius: float = _dash.hit_radius
	while _speck_budget >= 1.0:
		_speck_budget -= 1.0
		var lane: float = SPECK_LANES[_rng.randi_range(0, SPECK_LANES.size() - 1)]
		var behind := _rng.randf_range(radius * 0.3, radius * 0.3 + tail_length)
		_speck_origin[_speck_head] = _body.global_position - direction * behind + normal * lane * radius
		_speck_velocity[_speck_head] = -direction * _rng.randf_range(speck_back_speed.x, speck_back_speed.y) + Vector2.UP * _rng.randf_range(speck_rise_speed.x, speck_rise_speed.y)
		_speck_born[_speck_head] = _speck_time
		_speck_head = (_speck_head + 1) % _speck_born.size()
	_speck_layer.queue_redraw()


func _draw_specks() -> void:
	var texel := Vector2.ONE * speck_texel
	for index in _speck_born.size():
		var age := _speck_time - _speck_born[index]
		if age < 0.0 or age >= speck_life:
			continue
		var progress := age / speck_life
		var tone := hot_color if progress < 0.3 else (flame_color if progress < 0.65 else ember_color)
		var point := _speck_origin[index] + _speck_velocity[index] * age
		_speck_layer.draw_rect(Rect2((point / speck_texel).floor() * speck_texel, texel), tone)


func _clear() -> void:
	if _fade_tween != null:
		_fade_tween.kill()
		_fade_tween = null
	set_physics_process(false)
	_speck_born.fill(NEVER)
	_speck_budget = 0.0
	if is_instance_valid(_speck_layer):
		_speck_layer.queue_redraw()
	hide()


func _exit_tree() -> void:
	_clear()
	if is_instance_valid(_controller) and _controller.is_connected("ability_started", _on_ability_started):
		_controller.disconnect("ability_started", _on_ability_started)
	if is_instance_valid(_dash) and _dash.dash_finished.is_connected(_on_dash_finished):
		_dash.dash_finished.disconnect(_on_dash_finished)
