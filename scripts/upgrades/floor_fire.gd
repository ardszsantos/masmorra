extends Node2D
## Shared pixel-art floor fire, drawn in world space on the art's texel grid.
## Embers stay where they are placed and cool orange -> red -> soot; a few small upright
## flame tongues lick up; hit flares and sparks appear only where damage actually lands.
## Subclasses own the emission geometry (a ring perimeter, a dash path): each step they call
## `_begin_step`, then place slot embers and tongues. Owns no gameplay state.
## Every "_at_full" knob is the value reached at the owning upgrade's full intensity level;
## level 1 uses the base value.


## An upright flame lick anchored at a floor point, drawn row by row.
class Lick:
	var base: Vector2 = Vector2.ZERO
	var born: float = NEVER
	var life: float = 0.0
	## Full height and base half width, in texels.
	var height: float = 0.0
	var half_width: float = 0.0
	var phase: float = 0.0
	var is_flare: bool = false


## A single-texel spark thrown off an enemy when it is hit.
class Spark:
	var origin: Vector2 = Vector2.ZERO
	var velocity: Vector2 = Vector2.ZERO
	var born: float = NEVER
	var life: float = 0.0


## Sentinel birth time for pool entries that were never used.
const NEVER: float = -1000.0
## Absolute draw layers: embers under actors (their bodies draw at 3), tongues and flares
## also under them so they never hide an enemy, sparks over the hit enemy.
const EMBER_Z: int = 1
const FLAME_Z: int = 2
const SPARK_Z: int = 4
## Ember flicker: how often each ember re-rolls its heat offset, and how far it can swing.
const EMBER_FLICKER_RATE: float = 7.0
const EMBER_FLICKER: float = 0.3
## Below this heat an ember turns to soot.
const EMBER_GLOW_HEAT: float = 0.35
## Forced re-deposit of an ember slot, as a fraction of the ember lifetime.
const REFRESH_MIN: float = 0.45
const REFRESH_MAX: float = 0.75
## Lick shape: how fast the rows sway, how far the top sways (texels) and when it cools.
const LICK_SWAY_SPEED: float = 9.0
const LICK_SWAY_TEXELS: float = 1.4
const LICK_COOLING_AGE: float = 0.65
## Fraction of a lick's height whose middle draws in the hottest tone.
const LICK_CORE_HEIGHT: float = 0.5
## Fraction of a flare's life that shows its single pale core texel.
const FLARE_CORE_AGE: float = 0.3

@export_group("Pixel grid")
## World pixels per art texel. Matches the player sprite (scale 2, nearest filter).
@export_range(1.0, 8.0, 0.5) var texel_size: float = 2.0

@export_group("Embers")
## Seconds a deposited ember takes to cool down and vanish.
@export_range(0.1, 1.5, 0.05) var ember_lifetime: float = 0.4
@export_range(0.1, 1.5, 0.05) var ember_lifetime_at_full: float = 0.55
## Heat above which an ember shows orange; lower means more orange embers.
@export_range(0.0, 2.0, 0.01) var ember_flame_heat: float = 0.8
@export_range(0.0, 2.0, 0.01) var ember_flame_heat_at_full: float = 0.6
## Heat above which an ember shows yellow; above 1.15 it never happens.
@export_range(0.0, 2.0, 0.01) var ember_hot_heat: float = 1.5
@export_range(0.0, 2.0, 0.01) var ember_hot_heat_at_full: float = 0.92
## Cap of cooling embers left behind by moved slots (the trailing smear).
@export_range(0, 1024, 1) var max_smear_embers: int = 320

@export_group("Flame tongues")
## Average seconds between new tongues.
@export_range(0.02, 1.0, 0.01) var tongue_interval: float = 0.1
@export_range(0.02, 1.0, 0.01) var tongue_interval_at_full: float = 0.05
@export_range(0, 12, 1) var max_tongues: int = 4
@export_range(0, 12, 1) var max_tongues_at_full: int = 7
@export_range(0.1, 1.5, 0.01) var tongue_life: float = 0.42
@export_range(2.0, 16.0, 1.0) var tongue_height_texels: float = 6.0
@export_range(2.0, 16.0, 1.0) var tongue_height_texels_at_full: float = 9.0
@export_range(0.0, 4.0, 1.0) var tongue_half_width_texels: float = 1.0

@export_group("Hit flare")
@export_range(0, 16, 1) var max_flares: int = 6
@export_range(0.1, 1.5, 0.01) var flare_life: float = 0.35
@export_range(4.0, 24.0, 1.0) var flare_height_texels: float = 11.0
@export_range(4.0, 24.0, 1.0) var flare_height_texels_at_full: float = 14.0
@export_range(1.0, 6.0, 1.0) var flare_half_width_texels: float = 2.0
@export_range(0, 16, 1) var sparks_per_hit: int = 5
@export_range(0, 16, 1) var sparks_per_hit_at_full: int = 9
@export_range(0, 128, 1) var max_sparks: int = 48
@export_range(0.05, 1.0, 0.01) var spark_life: float = 0.3
## Upward launch speed range of hit sparks, in world pixels per second.
@export var spark_rise_speed: Vector2 = Vector2(60.0, 120.0)
@export_range(0.0, 200.0, 1.0) var spark_side_speed: float = 40.0

@export_group("Palette")
@export var soot_color: Color = Color(0.22, 0.07, 0.05)
@export var ember_color: Color = Color(0.56, 0.16, 0.07)
@export var flame_color: Color = Color(0.89, 0.42, 0.11)
@export var hot_color: Color = Color(1.0, 0.77, 0.29)
## Only the tiny core of a fresh hit flare uses this.
@export var flare_core_color: Color = Color(1.0, 0.95, 0.8)

## Values in effect for the current level, between the base and "_at_full" knobs.
var _intensity: float = 0.0
var _ember_life: float = 0.4
var _flame_heat: float = 0.8
var _hot_heat: float = 1.5
var _tongue_gap: float = 0.1
var _tongue_cap: int = 4
var _tongue_height: float = 6.0
var _flare_height: float = 11.0
var _spark_count: int = 5

var _time: float = 0.0
var _rng := RandomNumberGenerator.new()
# Persistent ember slots: each holds its latest world-anchored ember.
var _slot_pos := PackedVector2Array()
var _slot_born := PackedFloat32Array()
var _placements: int = 0
var _smear_chance: float = 1.0
# Ring buffer of cooling embers left behind when a slot moves on.
var _smear_pos := PackedVector2Array()
var _smear_born := PackedFloat32Array()
var _smear_head: int = 0
var _licks: Array[Lick] = []
var _sparks: Array[Spark] = []
var _spark_head: int = 0
var _tongue_timer: float = 0.0
var _flame_layer: Node2D
var _spark_layer: Node2D


func _ready() -> void:
	# World-anchored: every draw call uses world coordinates.
	top_level = true
	position = Vector2.ZERO
	z_as_relative = false
	z_index = EMBER_Z
	_rng.randomize()
	_flame_layer = _make_layer(FLAME_Z, _draw_licks)
	_spark_layer = _make_layer(SPARK_Z, _draw_sparks)
	_smear_pos.resize(max_smear_embers)
	_smear_born.resize(max_smear_embers)
	_smear_born.fill(NEVER)
	# Sized for full intensity so a level change never reallocates.
	for _index in maxi(1, maxi(max_tongues, max_tongues_at_full) + max_flares):
		_licks.append(Lick.new())
	for _index in max_sparks:
		_sparks.append(Spark.new())
	_apply_intensity()


## Maps the owning upgrade's level to the 0..1 intensity that drives every "_at_full" knob.
## `full_level` is the owning upgrade's level at which the fire reaches full intensity.
func set_level(level: int, full_level: int) -> void:
	_intensity = intensity_for_level(level, full_level)
	_apply_intensity()


## The single level -> 0..1 intensity mapping shared by every fire presentation.
static func intensity_for_level(level: int, full_level: int) -> float:
	return clampf(float(level - 1) / float(maxi(1, full_level - 1)), 0.0, 1.0)


func _apply_intensity() -> void:
	_ember_life = lerpf(ember_lifetime, ember_lifetime_at_full, _intensity)
	_flame_heat = lerpf(ember_flame_heat, ember_flame_heat_at_full, _intensity)
	_hot_heat = lerpf(ember_hot_heat, ember_hot_heat_at_full, _intensity)
	_tongue_gap = lerpf(tongue_interval, tongue_interval_at_full, _intensity)
	_tongue_cap = roundi(lerpf(float(max_tongues), float(max_tongues_at_full), _intensity))
	_tongue_height = lerpf(tongue_height_texels, tongue_height_texels_at_full, _intensity)
	_flare_height = lerpf(flare_height_texels, flare_height_texels_at_full, _intensity)
	_spark_count = roundi(lerpf(float(sparks_per_hit), float(sparks_per_hit_at_full), _intensity))


func _make_layer(layer_z: int, painter: Callable) -> Node2D:
	var layer := Node2D.new()
	layer.z_as_relative = false
	layer.z_index = layer_z
	layer.draw.connect(painter)
	add_child(layer)
	return layer


func _reserve_slots(count: int) -> void:
	_slot_pos.resize(count)
	_slot_born.resize(count)
	_slot_born.fill(NEVER)


## Starts a step: advances the clock, schedules redraws and sets how many replaced embers the
## smear pool can take this step while still holding each one for a full lifetime.
func _begin_step(delta: float) -> void:
	_time += delta
	var budget := float(_smear_pos.size()) * delta / maxf(_ember_life, 0.01)
	_smear_chance = clampf(budget / maxf(1.0, float(_placements)), 0.0, 1.0)
	_placements = 0
	queue_redraw()
	_flame_layer.queue_redraw()
	_spark_layer.queue_redraw()


## Time at which a slot that has not moved should be re-deposited.
func _next_refresh() -> float:
	return _time + _ember_life * _rng.randf_range(REFRESH_MIN, REFRESH_MAX)


## A fresh ember in `slot`. With `leave_smear`, the replaced ember may stay behind cooling.
func _place_slot_ember(slot: int, point: Vector2, leave_smear: bool) -> void:
	var born := _slot_born[slot]
	if leave_smear and born > NEVER and _smear_pos.size() > 0 and _rng.randf() < _smear_chance:
		_smear_pos[_smear_head] = _slot_pos[slot]
		_smear_born[_smear_head] = born
		_smear_head = (_smear_head + 1) % _smear_pos.size()
	_slot_pos[slot] = _snap(point)
	_slot_born[slot] = _time
	_placements += 1


## One random texel of offset on each axis, for organic ember placement.
func _texel_jitter() -> Vector2:
	return Vector2(float(_rng.randi_range(-1, 1)), float(_rng.randi_range(-1, 1))) * texel_size


## Counts down the tongue timer; true when the caller should place a tongue this step.
func _tongue_ready(delta: float, fade: float) -> bool:
	_tongue_timer -= delta
	if _tongue_timer > 0.0:
		return false
	_tongue_timer = _tongue_gap * _rng.randf_range(0.5, 1.5)
	return _rng.randf() <= fade and _alive_tongues() < _tongue_cap


func _start_tongue(base: Vector2) -> void:
	var lick := _reusable_lick()
	if lick.is_flare and _time - lick.born < lick.life:
		return
	_start_lick(lick, base, tongue_life * _rng.randf_range(0.75, 1.25), _tongue_height * _rng.randf_range(0.7, 1.2), tongue_half_width_texels, false)


## A flare rising from the fire at `flare_base`, plus sparks thrown off the hit enemy.
func _show_hit(flare_base: Vector2, enemy_position: Vector2) -> void:
	_start_lick(_reusable_lick(), flare_base, flare_life, _flare_height, flare_half_width_texels, true)
	if _sparks.is_empty():
		return
	for _index in mini(_spark_count, _sparks.size()):
		var spark := _sparks[_spark_head]
		_spark_head = (_spark_head + 1) % _sparks.size()
		spark.origin = enemy_position
		spark.velocity = Vector2(_rng.randf_range(-spark_side_speed, spark_side_speed), -_rng.randf_range(spark_rise_speed.x, spark_rise_speed.y))
		spark.born = _time
		spark.life = spark_life * _rng.randf_range(0.7, 1.15)


func _alive_tongues() -> int:
	var count := 0
	for lick in _licks:
		if not lick.is_flare and _time - lick.born < lick.life:
			count += 1
	return count


## A finished lick if any, otherwise the oldest one.
func _reusable_lick() -> Lick:
	var oldest := _licks[0]
	for lick in _licks:
		if _time - lick.born >= lick.life:
			return lick
		if lick.born < oldest.born:
			oldest = lick
	return oldest


func _start_lick(lick: Lick, base: Vector2, life: float, height: float, half_width: float, is_flare: bool) -> void:
	lick.base = _snap(base)
	lick.born = _time
	lick.life = life
	lick.height = height
	lick.half_width = half_width
	lick.phase = _rng.randf() * TAU
	lick.is_flare = is_flare


func _draw() -> void:
	var texel := Vector2.ONE * texel_size
	for offset in _smear_pos.size():
		var index := (_smear_head + offset) % _smear_pos.size()
		var age := _time - _smear_born[index]
		if age < _ember_life:
			draw_rect(Rect2(_smear_pos[index], texel), _ember_tone(age, float(index) * 1.93 + 101.0))
	for slot in _slot_pos.size():
		var age := _time - _slot_born[slot]
		if age < _ember_life:
			draw_rect(Rect2(_slot_pos[slot], texel), _ember_tone(age, float(slot) * 3.17))


func _ember_tone(age: float, flicker_seed: float) -> Color:
	var heat := 1.0 - age / _ember_life
	heat += (_hash(flicker_seed + floorf(_time * EMBER_FLICKER_RATE)) - 0.5) * EMBER_FLICKER
	if heat > _hot_heat:
		return hot_color
	if heat > _flame_heat:
		return flame_color
	if heat > EMBER_GLOW_HEAT:
		return ember_color
	return soot_color


func _draw_licks() -> void:
	for lick in _licks:
		_draw_lick(lick)


## Upright pixel flame: rows narrow toward the top and sway, with a dark outline, an
## orange body and a hot lower core. It grows in, then shrinks and cools.
func _draw_lick(lick: Lick) -> void:
	var progress := (_time - lick.born) / maxf(lick.life, 0.01)
	if progress < 0.0 or progress >= 1.0:
		return
	var rows := roundi(lick.height * pow(sin(progress * PI), 0.6))
	if rows <= 0:
		return
	var cooling := progress > LICK_COOLING_AGE
	var body := ember_color if cooling else flame_color
	var t := texel_size
	var x := lick.base.x
	var y := lick.base.y
	for row in rows:
		var height_fraction := float(row) / float(rows)
		var half := roundi(lick.half_width * pow(1.0 - height_fraction, 0.8))
		var sway := roundf(sin(_time * LICK_SWAY_SPEED + lick.phase + float(row) * 0.9) * height_fraction * LICK_SWAY_TEXELS)
		x = lick.base.x + sway * t
		y = lick.base.y - float(row + 1) * t
		_flame_layer.draw_rect(Rect2(x - float(half + 1) * t, y, float(2 * half + 3) * t, t), soot_color)
		_flame_layer.draw_rect(Rect2(x - float(half) * t, y, float(2 * half + 1) * t, t), body)
		if not cooling and half >= 1 and height_fraction < LICK_CORE_HEIGHT:
			_flame_layer.draw_rect(Rect2(x - float(half - 1) * t, y, float(2 * half - 1) * t, t), hot_color)
	# Outline cap over the tip.
	_flame_layer.draw_rect(Rect2(x, y - t, t, t), soot_color)
	if lick.is_flare and progress < FLARE_CORE_AGE:
		_flame_layer.draw_rect(Rect2(lick.base.x, lick.base.y - 2.0 * t, t, t), flare_core_color)


func _draw_sparks() -> void:
	var texel := Vector2.ONE * texel_size
	for spark in _sparks:
		var age := _time - spark.born
		if age < 0.0 or age >= spark.life:
			continue
		var progress := age / spark.life
		var tone := hot_color if progress < 0.3 else (flame_color if progress < 0.65 else ember_color)
		_spark_layer.draw_rect(Rect2(_snap(spark.origin + spark.velocity * age), texel), tone)


func _snap(point: Vector2) -> Vector2:
	return (point / texel_size).floor() * texel_size


static func _hash(value: float) -> float:
	var s := sin(value * 12.9898) * 43758.5453
	return s - floorf(s)
