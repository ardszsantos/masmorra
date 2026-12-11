extends "res://scripts/upgrades/passive_upgrade.gd"
## Walking without stopping for a while breaks into a run: movement speed ramps
## up and a faint breeze trails the player. Stopping resets the run.

## Time of continuous walking before the run starts.
@export_range(0.1, 5.0, 0.05) var walk_time_to_run: float = 1.0
## Movement speed while fully running, as a multiple of walking speed.
@export_range(1.0, 3.0, 0.05) var run_speed_multiplier: float = 1.4
## Time to reach full running speed, and to fall back to walking.
@export_range(0.05, 1.0, 0.05) var run_ramp_time: float = 0.3
## A release shorter than this still counts as walking, so touch jitter does not reset the run.
@export_range(0.0, 0.5, 0.01) var stop_grace_time: float = 0.12
## Squared speed below which the player counts as stopped, such as when pressed against a wall.
@export_range(0.0, 400.0, 1.0) var stopped_speed_squared: float = 25.0

@export_group("Run breeze")
## Breeze opacity at full running speed; the shader colour sets the base strength.
@export_range(0.0, 1.0, 0.05) var breeze_fade: float = 0.6
## How fast the breeze turns to follow a new heading, in radians per second.
@export_range(1.0, 40.0, 1.0) var breeze_turn_speed: float = 12.0
## Breathing of the trailing strokes, in cycles per second.
@export_range(0.0, 10.0, 0.5) var breeze_pulse_rate: float = 3.0

var _walk_time: float = 0.0
var _stop_time: float = 0.0
## 0 while walking, 1 at full running speed.
var _run_blend: float = 0.0
var _breeze_direction := Vector2.ZERO
var _breeze_time: float = 0.0
@onready var _breeze: Node2D = $RunWind
@onready var _breeze_material: ShaderMaterial = _breeze.material as ShaderMaterial


func _ready() -> void:
	_breeze.draw.connect(_draw_breeze)


func details() -> String:
	return "Ande sem parar por %.1f s para começar a correr: velocidade +%d%%.\nParar a corrida faz ela recomeçar do zero." % [walk_time_to_run, roundi((run_speed_multiplier - 1.0) * 100.0)]


func set_combat_context(room: Node2D, active: bool) -> void:
	super.set_combat_context(room, active)
	# A new room starts from a walk.
	_reset_run()


func unequip() -> void:
	_reset_run()
	super.unequip()


func _exit_tree() -> void:
	_reset_run()
	super._exit_tree()


func _physics_process(delta: float) -> void:
	if not is_instance_valid(actor):
		return
	var direction: Vector2 = actor.movement_direction
	var walking := not direction.is_zero_approx() and actor.get_real_velocity().length_squared() > stopped_speed_squared
	if walking:
		_stop_time = 0.0
		_walk_time += delta
	else:
		_stop_time += delta
		if _stop_time >= stop_grace_time:
			_walk_time = 0.0
	var running := _walk_time >= walk_time_to_run
	_run_blend = move_toward(_run_blend, 1.0 if running else 0.0, delta / run_ramp_time)
	actor.set_speed_multiplier(self, lerpf(1.0, run_speed_multiplier, _run_blend))
	_update_breeze(direction, delta)


func _update_breeze(direction: Vector2, delta: float) -> void:
	if _run_blend <= 0.0:
		_breeze.visible = false
		_breeze_direction = Vector2.ZERO
		return
	if not direction.is_zero_approx():
		var heading := direction.normalized()
		if _breeze_direction.is_zero_approx():
			_breeze_direction = heading
		else:
			_breeze_direction = Vector2.from_angle(rotate_toward(_breeze_direction.angle(), heading.angle(), breeze_turn_speed * delta))
	_breeze_time += delta
	_breeze_material.set_shader_parameter(&"direction", _breeze_direction)
	_breeze_material.set_shader_parameter(&"travel", 0.75 + 0.25 * sin(_breeze_time * TAU * breeze_pulse_rate))
	_breeze_material.set_shader_parameter(&"fade", breeze_fade * _run_blend)
	if not _breeze.visible:
		_breeze.visible = true
		_breeze.queue_redraw()


## The shader draws the breeze inside this square around the player.
func _draw_breeze() -> void:
	var extent := float(_breeze_material.get_shader_parameter(&"hit_radius")) + float(_breeze_material.get_shader_parameter(&"tail_length"))
	_breeze.draw_rect(Rect2(-Vector2.ONE * extent, Vector2.ONE * extent * 2.0), Color.WHITE)


func _reset_run() -> void:
	_walk_time = 0.0
	_stop_time = 0.0
	_run_blend = 0.0
	if is_instance_valid(actor):
		actor.set_speed_multiplier(self, 1.0)
	if is_instance_valid(_breeze):
		_breeze.visible = false
	_breeze_direction = Vector2.ZERO
