extends Node2D
## Damage for one jetpack dash: fire patches laid along the path, each burning for its own
## lifetime with its own damage tick, exactly like separate patches. Drawing belongs to the
## single FireTrailVisual child.

## Emitted on each damage tick for every enemy a patch actually hits.
signal enemy_hit(enemy_position: Vector2, fire_position: Vector2)

const Targets = preload("res://scripts/upgrades/upgrade_targets.gd")
const FireTrailVisual = preload("res://scripts/upgrades/fire_trail_visual.gd")
const FIRE_TRAIL_VISUAL_SCENE = preload("res://scenes/upgrades/fire_trail_visual.tscn")

## Owning upgrade's level; only scales how intense the fire looks.
@export_range(1, 99, 1) var visual_level: int = 1
## Owning upgrade's level at which the fire looks fully intense; set by the upgrade.
@export_range(2, 20, 1) var visual_full_level: int = 5

@export var radius: float = 24.0
@export var damage: float = 6.0
@export var tick_interval: float = 0.3
@export var duration: float = 1.8
@export var burn_duration: float = 3.0
@export var burn_damage_per_second: float = 4.0
## Seconds between enemy scans for burn contact. Damage ticks always scan on time.
@export_range(0.0, 0.5, 0.01) var scan_interval: float = 0.1

var actor: CharacterBody2D
var upgrade_owner: Node
var _patch_positions := PackedVector2Array()
var _patch_ages := PackedFloat32Array()
var _patch_ticks := PackedFloat32Array()
var _patch_due := PackedByteArray()
var _age: float = 0.0
var _laying: bool = true
var _scan: float = 0.0
var _visual: FireTrailVisual


func _ready() -> void:
	top_level = true
	# Path points are global, so the trail sits at the world origin.
	global_position = Vector2.ZERO
	z_index = 1
	add_to_group("upgrade_effects")
	_visual = FIRE_TRAIL_VISUAL_SCENE.instantiate() as FireTrailVisual
	add_child(_visual)
	_visual.set_level(visual_level, visual_full_level)
	_visual.setup(radius, duration)
	enemy_hit.connect(_visual.show_hit)


## Adds a damaging patch; its first damage tick happens on the next physics step.
func add_patch(point: Vector2) -> void:
	_patch_positions.append(point)
	_patch_ages.append(0.0)
	_patch_ticks.append(0.0)
	_patch_due.append(0)


## Extends the drawn path without adding damage.
func extend_path(point: Vector2) -> void:
	_visual.extend_to(point)


func finish_laying() -> void:
	_laying = false


func _physics_process(delta: float) -> void:
	if is_queued_for_deletion():
		return
	if not is_instance_valid(actor) or actor.get_node("Health").dead:
		queue_free()
		return
	_age += delta
	var any_due := _advance_patches(delta)
	if _patch_positions.is_empty():
		if not _laying:
			queue_free()
		return
	_visual.advance(delta)
	_scan -= delta
	var full_scan := _scan <= 0.0
	if full_scan:
		_scan = maxf(0.0, scan_interval)
	elif not any_due:
		return
	_burn_and_damage(full_scan)


## Ages patches, drops expired ones and returns whether any patch has a damage tick now.
func _advance_patches(delta: float) -> bool:
	var any_due := false
	for index in range(_patch_positions.size() - 1, -1, -1):
		_patch_ages[index] += delta
		if _patch_ages[index] >= duration:
			_patch_positions.remove_at(index)
			_patch_ages.remove_at(index)
			_patch_ticks.remove_at(index)
			_patch_due.remove_at(index)
			continue
		_patch_ticks[index] -= delta
		var due := _patch_ticks[index] <= 0.0
		if due:
			_patch_ticks[index] = maxf(0.05, tick_interval)
			any_due = true
		_patch_due[index] = 1 if due else 0
	return any_due


## Queries every patch on a full scan; otherwise only patches whose damage tick is due.
func _burn_and_damage(full_scan: bool) -> void:
	for index in range(_patch_positions.size()):
		var damage_tick := _patch_due[index] == 1
		if not full_scan and not damage_tick:
			continue
		var origin := _patch_positions[index]
		for enemy in Targets.touching_ring_at(self, origin, 0.0, radius):
			if enemy.has_method("apply_burn"):
				enemy.apply_burn(burn_duration, burn_damage_per_second, actor)
			if damage_tick:
				enemy_hit.emit(enemy.global_position, origin)
				enemy.take_damage(damage, origin)
				# Killing the last enemy may end the encounter and clear all effects.
				if is_queued_for_deletion():
					return
