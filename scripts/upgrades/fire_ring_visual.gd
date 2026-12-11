extends "res://scripts/upgrades/floor_fire.gd"
## Fire ring look: a dim ember line deposited at the middle of the damage band. Embers stay
## where they were placed, so moving leaves a short fading smear instead of a rigid hoop.
## Tongues pop at random perimeter points; hit flares rise at the point nearest the enemy.

## Radial scatter of tongue bases inside the damage band, as a fraction of its thickness.
const TONGUE_BAND_SCATTER: float = 0.25

@export_group("Ring")
## Arc distance between ember slots around the ring, in world pixels.
@export_range(2.0, 12.0, 0.5) var ember_spacing: float = 3.0
## How far the perimeter must move before a slot deposits a fresh ember, in world pixels.
@export_range(2.0, 24.0, 0.5) var ember_step_distance: float = 4.0
## Seconds the ember line takes to sweep around the ring when the fire lights up.
@export_range(0.0, 1.0, 0.01) var ignite_time: float = 0.25
## Seconds before the end during which slots stop re-depositing and the ring dissolves.
@export_range(0.0, 1.5, 0.05) var fade_time: float = 0.4

var _radius: float = 0.0
var _band: float = 0.0
var _center: Vector2 = Vector2.ZERO
# Ember slots at fixed world angles.
var _slot_angle := PackedFloat32Array()
var _slot_dir := PackedVector2Array()
var _slot_target := PackedVector2Array()
var _slot_due := PackedFloat32Array()


func setup(inner_radius: float, outer_radius: float) -> void:
	_radius = (inner_radius + outer_radius) * 0.5
	_band = maxf(0.0, outer_radius - inner_radius)
	var slots := maxi(12, roundi(TAU * _radius / ember_spacing))
	_reserve_slots(slots)
	_slot_angle.resize(slots)
	_slot_dir.resize(slots)
	_slot_target.resize(slots)
	_slot_due.resize(slots)
	for slot in slots:
		var angle := TAU * float(slot) / float(slots)
		_slot_angle[slot] = angle
		_slot_dir[slot] = Vector2.from_angle(angle)
		_slot_due[slot] = 0.0
	_tongue_timer = 0.0


## Advances the effect one step. `formation` and `orbit_speed` mirror the gameplay sweep so
## the line never shows fire where the area does not burn yet.
func advance(delta: float, center: Vector2, age: float, duration: float, formation: float, orbit_speed: float) -> void:
	_begin_step(delta)
	_center = center
	var fade := clampf((duration - age) / fade_time, 0.0, 1.0) if fade_time > 0.0 else 1.0
	var ignite := clampf(age / ignite_time, 0.0, 1.0) if ignite_time > 0.0 else 1.0
	var formed := minf(formation, ignite)
	var sweep := age * orbit_speed
	_refresh_embers(center, formed, sweep, fade)
	if _tongue_ready(delta, fade):
		# While igniting, tongues lick up at the head of the sweep.
		var angle := TAU * formed - PI * 0.5 + sweep if formed < 1.0 else _rng.randf() * TAU
		var radial := _radius + _rng.randf_range(-TONGUE_BAND_SCATTER, TONGUE_BAND_SCATTER) * _band
		_start_tongue(center + Vector2.from_angle(angle) * radial)


## Flare at the perimeter point nearest the hit enemy, plus sparks on the enemy itself.
func show_hit(enemy_position: Vector2) -> void:
	var offset := enemy_position - _center
	var direction := offset.normalized() if offset.length_squared() > 0.01 else Vector2.UP
	_show_hit(_center + direction * _radius, enemy_position)


func _is_formed(angle: float, formed: float, sweep: float) -> bool:
	return formed >= 1.0 or fposmod(angle + PI * 0.5 - sweep, TAU) <= TAU * formed


## A slot re-deposits when the perimeter has moved past it or its ember has cooled enough.
func _refresh_embers(center: Vector2, formed: float, sweep: float, fade: float) -> void:
	var step_squared := ember_step_distance * ember_step_distance
	for slot in _slot_dir.size():
		if not _is_formed(_slot_angle[slot], formed, sweep):
			continue
		var target := center + _slot_dir[slot] * _radius
		if _slot_born[slot] > NEVER and _time < _slot_due[slot] and target.distance_squared_to(_slot_target[slot]) < step_squared:
			continue
		_slot_target[slot] = target
		_slot_due[slot] = _next_refresh()
		# While dissolving, skipped slots keep their old ember, which cools where it lies.
		if _rng.randf() > fade:
			continue
		var jitter := float(_rng.randi_range(-1, 1)) * texel_size
		_place_slot_ember(slot, target + _slot_dir[slot] * jitter, true)
