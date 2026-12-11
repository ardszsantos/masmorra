extends "res://scripts/upgrades/passive_upgrade.gd"

func details() -> String:
	return "Seu dash deixa um rastro de fogo que causa dano por contato e aplica queimadura.\n\nAtual: %.1f de dano por pulso; fogo dura %.1f s. Queimadura: %.1f de dano/s por %.1f s após o contato.\nPor nível: +%.1f de dano por pulso, +%.1f de dano/s na queimadura e +0,2 s de duração do fogo.\nNovo contato renova a queimadura sem empilhar seu dano." % [damage_per_tick + damage_per_level * (level - 1), fire_duration + 0.2 * (level - 1), burn_damage_per_second + damage_per_level * (level - 1), burn_duration, damage_per_level, damage_per_level]

const Dash = preload("res://scripts/abilities/dash_ability.gd")
const FireTrail = preload("res://scripts/upgrades/fire_trail.gd")
const FloorFire = preload("res://scripts/upgrades/floor_fire.gd")
const DashWind = preload("res://scripts/abilities/dash_wind.gd")

## Distance between damaging fire patches along the dash path.
@export_range(8.0, 80.0, 1.0) var trail_spacing: float = 30.0
@export var fire_radius: float = 24.0
@export var fire_duration: float = 1.8
@export var damage_per_tick: float = 6.0
@export var damage_per_level: float = 2.0
@export var burn_duration: float = 3.0
@export var burn_damage_per_second: float = 4.0
## Level at which the trail fire and the dash wind look fully intense. Visual only: levels
## have no cap.
@export_range(2, 20, 1) var full_intensity_level: int = 5
## Dash wind heat while equipped, at level 1 and at the fire's full intensity level.
@export_range(0.0, 1.0, 0.01) var wind_heat: float = 0.45
@export_range(0.0, 1.0, 0.01) var wind_heat_at_full: float = 1.0

var _abilities: Node
var _warned_missing_wind: bool = false
var _dash: Dash
var _trail: FireTrail
var _trail_position := Vector2.ZERO


func equip(body: CharacterBody2D, rank: int) -> void:
	super.equip(body, rank)
	_abilities = body.get_node("Abilities")
	_abilities.ability_started.connect(_on_ability_started)
	_apply_wind_heat()


func set_level(rank: int) -> void:
	super.set_level(rank)
	_apply_wind_heat()


func _on_ability_started(ability: Node) -> void:
	# Also covers a dash granted after the jetpack was equipped.
	if ability is Dash:
		_apply_wind_heat()
	if not combat_active or not is_instance_valid(combat_room) or not ability is Dash:
		return
	if is_instance_valid(_trail):
		_trail.finish_laying()
	_dash = ability as Dash
	_trail_position = actor.global_position
	_trail = _spawn_trail()
	_trail.add_patch(_trail_position)
	_trail.extend_path(_trail_position)


func _physics_process(_delta: float) -> void:
	if not combat_active or not is_instance_valid(_dash) or not is_instance_valid(actor):
		return
	if not is_instance_valid(_trail) or _trail.is_queued_for_deletion():
		_dash = null
		_trail = null
		return
	var finish := actor.global_position
	# Sample the final movement step even if the dash ends this frame.
	var distance := _trail_position.distance_to(finish)
	if distance < 1000.0:
		while _trail_position.distance_to(finish) >= trail_spacing:
			_trail_position = _trail_position.move_toward(finish, trail_spacing)
			_trail.add_patch(_trail_position)
		_trail.extend_path(finish)
	if not _dash.active:
		_trail.finish_laying()
		_dash = null
		_trail = null


func _spawn_trail() -> FireTrail:
	var trail := FireTrail.new()
	trail.actor = actor
	trail.upgrade_owner = self
	# Read at each dash, so a level-up shows on the next trail.
	trail.visual_level = level
	trail.visual_full_level = full_intensity_level
	trail.radius = fire_radius
	trail.duration = fire_duration + 0.2 * (level - 1)
	trail.damage = damage_per_tick + damage_per_level * (level - 1)
	trail.burn_duration = burn_duration
	trail.burn_damage_per_second = burn_damage_per_second + damage_per_level * (level - 1)
	combat_room.add_child(trail)
	return trail


func set_combat_context(room: Node2D, active: bool) -> void:
	super.set_combat_context(room, active)
	if is_instance_valid(_trail):
		_trail.finish_laying()
	_dash = null
	_trail = null
	visible = is_instance_valid(room)


func unequip() -> void:
	_set_wind_heat(0.0)
	if is_instance_valid(_abilities) and _abilities.ability_started.is_connected(_on_ability_started):
		_abilities.ability_started.disconnect(_on_ability_started)
	_abilities = null
	super.unequip()


## Heats the dash wind with the same level -> intensity mapping as the fire trail.
func _apply_wind_heat() -> void:
	_set_wind_heat(lerpf(wind_heat, wind_heat_at_full, FloorFire.intensity_for_level(level, full_intensity_level)))


func _set_wind_heat(value: float) -> void:
	var wind := _dash_wind()
	if wind != null:
		wind.heat = value


## The dash ability's wind, found by type. Warns once if a dash has no wind to heat.
func _dash_wind() -> DashWind:
	if not is_instance_valid(_abilities):
		return null
	for ability in _abilities.get_children():
		if not ability is Dash:
			continue
		for child in ability.get_children():
			if child is DashWind:
				return child as DashWind
		if not _warned_missing_wind:
			_warned_missing_wind = true
			push_warning("Jetpack: the dash ability has no DashWind child; the wind will not heat up.")
		return null
	return null


func _draw() -> void:
	for x in [-7.0, 7.0]:
		draw_rect(Rect2(x - 5.0, -10.0, 10.0, 22.0), Color(0.5, 0.55, 0.65))
		draw_rect(Rect2(x - 3.0, 7.0, 6.0, 8.0), Color(1.0, 0.4, 0.1))
