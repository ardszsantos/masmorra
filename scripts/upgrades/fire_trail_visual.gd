extends "res://scripts/upgrades/floor_fire.gd"
## Jetpack dash trail look: lanes of ember slots laid along the dash path as it is drawn.
## Each slot keeps re-depositing embers at its own floor point until the trail's burn
## duration runs out, so the streak ignites at the dash head and dies out from the tail.
## Owns no gameplay state: the owning fire trail feeds it path points and hit events.

@export_group("Trail")
## Distance between ember columns along the dash path, in world pixels.
@export_range(2.0, 16.0, 0.5) var ember_spacing: float = 4.0
## Parallel ember lines across the trail.
@export_range(1, 5, 1) var lanes: int = 3
## Half width covered by the outer lanes, as a fraction of the damage radius.
@export_range(0.0, 1.0, 0.05) var lane_spread: float = 0.5
## Cap of ember slots; a longer path reuses the oldest slots at the tail.
@export_range(16, 1024, 1) var max_trail_slots: int = 480
## Seconds before a point's burn ends during which it stops re-depositing and dissolves.
@export_range(0.0, 1.5, 0.05) var fade_time: float = 0.4

var _radius: float = 0.0
var _duration: float = 0.0
var _last_point: Vector2 = Vector2.ZERO
var _has_point: bool = false
# Path distance travelled since the last ember column.
var _carry: float = 0.0
var _laid_slots: int = 0
var _slot_head: int = 0
var _slot_base := PackedVector2Array()
var _slot_laid := PackedFloat32Array()
var _slot_due := PackedFloat32Array()


## `radius` is the damage radius of the trail's patches; `duration` their burn time.
func setup(radius: float, duration: float) -> void:
	_radius = radius
	_duration = duration
	_reserve_slots(max_trail_slots)
	_slot_base.resize(max_trail_slots)
	_slot_laid.resize(max_trail_slots)
	_slot_laid.fill(NEVER)
	_slot_due.resize(max_trail_slots)
	_tongue_timer = 0.0


## Extends the burning path, laying ember columns every `ember_spacing` along it.
func extend_to(point: Vector2) -> void:
	if not _has_point:
		_has_point = true
		_last_point = point
		# The first segment lays a column at its start.
		_carry = ember_spacing
		return
	var segment := point - _last_point
	var length := segment.length()
	if length < 0.01:
		return
	var direction := segment / length
	var normal := direction.orthogonal()
	var distance := ember_spacing - _carry
	while distance <= length:
		_lay_column(_last_point + direction * distance, normal)
		distance += ember_spacing
	_carry = length - (distance - ember_spacing)
	_last_point = point


func advance(delta: float) -> void:
	_begin_step(delta)
	for slot in _slot_base.size():
		var laid := _slot_laid[slot]
		if laid <= NEVER or _time < _slot_due[slot]:
			continue
		var age := _time - laid
		if age >= _duration:
			continue
		_slot_due[slot] = _next_refresh()
		if _rng.randf() <= _fade_at(age):
			_place_slot_ember(slot, _slot_base[slot] + _texel_jitter(), false)
	if _tongue_ready(delta, 1.0):
		_spawn_tongue()


## Flare at the trail point nearest the enemy, plus sparks on the enemy itself.
func show_hit(enemy_position: Vector2, fire_position: Vector2) -> void:
	var reach := (enemy_position - fire_position).limit_length(_radius * lane_spread)
	_show_hit(fire_position + reach, enemy_position)


func _lay_column(point: Vector2, normal: Vector2) -> void:
	if _slot_base.is_empty():
		return
	var half := float(lanes - 1) * 0.5
	for lane in lanes:
		var across := 0.0 if half <= 0.0 else (float(lane) - half) / half * _radius * lane_spread
		var slot := _slot_head
		_slot_head = (_slot_head + 1) % _slot_base.size()
		_laid_slots = mini(_laid_slots + 1, _slot_base.size())
		_slot_base[slot] = point + normal * across
		_slot_laid[slot] = _time
		_slot_due[slot] = _next_refresh()
		# Ignite immediately so the dash head is hot.
		_place_slot_ember(slot, _slot_base[slot] + _texel_jitter(), false)


func _fade_at(age: float) -> float:
	return clampf((_duration - age) / fade_time, 0.0, 1.0) if fade_time > 0.0 else 1.0


## Tries a few random laid slots so tongues favour the parts of the path still burning.
func _spawn_tongue() -> void:
	if _laid_slots == 0:
		return
	for _attempt in 3:
		var slot := _rng.randi_range(0, _laid_slots - 1)
		var age := _time - _slot_laid[slot]
		if age < _duration and _rng.randf() <= _fade_at(age):
			_start_tongue(_slot_base[slot])
			return
