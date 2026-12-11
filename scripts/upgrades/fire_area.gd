extends Node2D
## Stationary patch or player-following ring; damage is limited to the fire area.
## Drawing belongs to the single FireRingVisual child.

## Emitted on each damage tick for every enemy the tick actually hits.
signal enemy_hit(enemy_position: Vector2)

const Targets = preload("res://scripts/upgrades/upgrade_targets.gd")
const FireRingVisual = preload("res://scripts/upgrades/fire_ring_visual.gd")
const FIRE_RING_VISUAL_SCENE = preload("res://scenes/upgrades/fire_ring_visual.tscn")
## Owning upgrade's level; only scales how intense the fire looks.
@export_range(1, 99, 1) var visual_level: int = 1
## Owning upgrade's level at which the fire looks fully intense; set by the upgrade.
@export_range(2, 20, 1) var visual_full_level: int = 5
## Radians per second the formation sweep's start angle drifts.
@export var orbit_speed: float = 0.3

@export var radius: float = 24.0
@export var inner_radius: float = 0.0
@export var damage: float = 6.0
@export var tick_interval: float = 0.3
@export var duration: float = 2.0
@export var follows_actor: bool = false
@export_range(0.0, 2.0, 0.05) var formation_duration: float = 0.0
@export var burn_duration: float = 3.0
@export var burn_damage_per_second: float = 4.0
## Seconds between enemy scans for burn contact. Damage ticks always scan on time.
@export_range(0.0, 0.5, 0.01) var scan_interval: float = 0.1

var actor: CharacterBody2D
var upgrade_owner: Node
var _tick: float = 0.0
var _scan: float = 0.0
var _age: float = 0.0
var _visual: FireRingVisual


func _ready() -> void:
	top_level = true
	z_index = 1
	add_to_group("upgrade_effects")
	_visual = FIRE_RING_VISUAL_SCENE.instantiate() as FireRingVisual
	add_child(_visual)
	# The first advance runs in _physics_process, after the spawner has placed the area.
	_visual.set_level(visual_level, visual_full_level)
	_visual.setup(inner_radius, radius)
	enemy_hit.connect(_visual.show_hit)


func _physics_process(delta: float) -> void:
	if is_queued_for_deletion():
		return
	if not is_instance_valid(actor) or actor.get_node("Health").dead:
		queue_free()
		return
	if follows_actor:
		global_position = actor.global_position
	_age += delta
	if _age >= duration:
		queue_free()
		return
	_visual.advance(delta, global_position, _age, duration, _formation_progress(), orbit_speed)
	_tick -= delta
	_scan -= delta
	var damage_tick := _tick <= 0.0
	if damage_tick:
		_tick = maxf(0.05, tick_interval)
	elif _scan > 0.0:
		return
	_scan = maxf(0.0, scan_interval)
	for enemy in Targets.touching_ring(self, inner_radius, radius):
		if inner_radius > 0.0 and _formation_progress() < 1.0:
			var angle := fposmod((enemy.global_position - global_position).angle() + PI * 0.5 - _age * orbit_speed, TAU)
			if angle > TAU * _formation_progress():
				continue
		if enemy.has_method("apply_burn"):
			enemy.apply_burn(burn_duration, burn_damage_per_second, actor)
		if damage_tick:
			enemy_hit.emit(enemy.global_position)
			enemy.take_damage(damage, global_position)
			# Killing the last enemy may end the encounter and clear all effects.
			if is_queued_for_deletion():
				return


func _formation_progress() -> float:
	return clampf(_age / formation_duration, 0.0, 1.0) if formation_duration > 0.0 else 1.0
