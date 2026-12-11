extends Node
## Spawns a room's enemies sector by sector. Each sector belongs to one exit and reports
## sector_cleared on its own, so an exit opens without waiting for the whole room.

const Rules = preload("res://scripts/gameplay/piece_rules.gd")
const Room = preload("res://scripts/gameplay/generated_room.gd")
const SectorNavigation = preload("res://scripts/gameplay/enemy_sector_navigation.gd")

signal enemy_spawned(enemy: Node)
signal progress_changed(defeated: int, total: int)
signal sector_progress_changed(index: int, alive: int, total: int)
signal sector_cleared(sector: int)
signal encounter_cleared

@export var enemy_scene: PackedScene
@export var enemy_variants: Array[PackedScene] = []
@export_range(1, 100, 1) var maximum_alive: int = 30
var minimum_player_distance: float = Rules.PLAYER_DISTANCE
var minimum_door_distance: float = Rules.DOOR_DISTANCE
@export var clearance_radius: float = 24.0
@export_range(0.05, 5.0, 0.05) var spawn_interval: float = 0.35

var enabled: bool = false
var active: bool = false
var total_count: int = 0
var pending_count: int = 0
var defeated_count: int = 0
var _sector_positions: Array[PackedVector2Array] = []
var _sector_quota := PackedInt32Array()
var _sector_navigation: Array[SectorNavigation] = []
var _sector_pending := PackedInt32Array()
var _sector_living := PackedInt32Array()
var _sector_done: Array[bool] = []
var _next_sector: int = 0
## Instance id -> enemy, and instance id -> owning sector.
var _living: Dictionary = {}
var _enemy_sector: Dictionary = {}
var _query := PhysicsShapeQueryParameters2D.new()
@onready var container: Node2D = $"../Enemies"
@onready var player: CharacterBody2D = $"../Player"

func _ready() -> void:
	$SpawnTimer.timeout.connect(spawn_enemy)
	var shape := CircleShape2D.new()
	shape.radius = clearance_radius
	_query.shape = shape
	_query.collision_mask = 7

func _exit_tree() -> void:
	stop()

## Single-sector encounter kept for callers that do not split the room.
func begin_encounter(positions: PackedVector2Array, count: int) -> bool:
	var sectors: Array[PackedVector2Array] = [positions]
	return _begin_sectors(sectors, PackedInt32Array([count]), PackedInt32Array(), false)

## counts[i] enemies remain to spawn. Restored clears never replay a kill notification.
func begin_sectors(sector_positions: Array[PackedVector2Array], counts: PackedInt32Array,
		initial_quotas: PackedInt32Array = PackedInt32Array()) -> bool:
	return _begin_sectors(sector_positions, counts, initial_quotas, true)

func _begin_sectors(sector_positions: Array[PackedVector2Array], counts: PackedInt32Array,
		initial_quotas: PackedInt32Array, use_sector_navigation: bool) -> bool:
	reset_encounter()
	if enemy_scene == null or sector_positions.size() != counts.size() or counts.is_empty():
		push_error("EnemySpawner: encounter requires an enemy scene and one count per sector.")
		return false
	_sector_positions = sector_positions
	_sector_pending = counts.duplicate()
	_sector_quota.resize(counts.size())
	_sector_navigation.resize(counts.size())
	_sector_living.resize(counts.size())
	_sector_living.fill(0)
	_sector_done.resize(counts.size())
	_sector_done.fill(false)
	var room := $"../RoomTransition".active_room as Room
	for index in range(counts.size()):
		if sector_positions[index].is_empty():
			_sector_pending[index] = 0
			continue
		if use_sector_navigation and is_instance_valid(room):
			_sector_navigation[index] = SectorNavigation.new(room, index)
		_sector_pending[index] = maxi(0, counts[index])
		var quota := initial_quotas[index] if index < initial_quotas.size() else counts[index]
		_sector_quota[index] = maxi(_sector_pending[index], quota)
		_sector_done[index] = _sector_quota[index] > 0 and _sector_pending[index] == 0
		total_count += _sector_pending[index]
	pending_count = total_count
	active = true
	enabled = pending_count > 0
	progress_changed.emit(0, total_count)
	for index in range(counts.size()):
		_emit_sector_progress(index)
	if enabled:
		$SpawnTimer.wait_time = spawn_interval
		$SpawnTimer.start()
		for _index in range(mini(total_count, maximum_alive)):
			if not spawn_enemy():
				break
	return true

func stop() -> void:
	active = false
	enabled = false
	$SpawnTimer.stop()

func reset_encounter() -> void:
	stop()
	_clear_state()
	for enemy in container.get_children():
		container.remove_child(enemy)
		enemy.queue_free()

## Moves every enemy into holder, frozen, so it disappears with a retiring room.
func retire_encounter(holder: Node) -> void:
	stop()
	_clear_state()
	for enemy in container.get_children():
		if enemy.has_method("stop_combat"):
			enemy.stop_combat()
		if is_instance_valid(holder):
			enemy.reparent(holder, true)
		else:
			container.remove_child(enemy)
			enemy.queue_free()

## Enemies still owed by each sector (pending plus alive), indexed like the room's exits.
func sector_remaining() -> Array[int]:
	var remaining: Array[int] = []
	for index in range(_sector_pending.size()):
		remaining.append(_sector_pending[index] + _sector_living[index])
	return remaining

func sector_progress(index: int) -> Vector2i:
	if index < 0 or index >= _sector_quota.size():
		return Vector2i.ZERO
	return Vector2i(_sector_pending[index] + _sector_living[index], _sector_quota[index])

func is_sector_cleared(sector: int) -> bool:
	return sector >= 0 and sector < _sector_done.size() and _sector_done[sector]

func spawn_enemy() -> bool:
	if not active or not enabled or pending_count <= 0 or _living.size() >= maximum_alive:
		return false
	# Round-robin keeps every sector populated instead of filling one first.
	for attempt in range(_sector_pending.size()):
		var sector := (_next_sector + attempt) % _sector_pending.size()
		if _sector_pending[sector] <= 0:
			continue
		if _spawn_in_sector(sector):
			_next_sector = (sector + 1) % _sector_pending.size()
			return true
	return false

func _spawn_in_sector(sector: int) -> bool:
	var positions: PackedVector2Array = _sector_positions[sector]
	var indices := range(positions.size())
	indices.shuffle()
	var space := player.get_world_2d().direct_space_state
	var navigation := _sector_navigation[sector]
	for index in indices:
		var location := positions[index]
		if navigation != null and not navigation.contains(location):
			continue
		if location.distance_to(player.global_position) < minimum_player_distance:
			continue
		# New bodies may not be visible to physics queries until the next frame.
		var occupied := false
		for enemy in _living.values():
			if location.distance_to(enemy.global_position) < clearance_radius * 2.0:
				occupied = true
				break
		if occupied:
			continue
		_query.transform = Transform2D(0.0, location)
		if not space.intersect_shape(_query).is_empty():
			continue
		var chosen_scene: PackedScene = enemy_scene
		if not enemy_variants.is_empty():
			var variant: PackedScene = enemy_variants.pick_random()
			if variant != null:
				chosen_scene = variant
		var enemy = chosen_scene.instantiate()
		enemy.position = container.to_local(location)
		enemy.target = player
		enemy.navigation_room = $"../RoomTransition".active_room
		enemy.sector_navigation = navigation
		container.add_child(enemy)
		var id := enemy.get_instance_id()
		_living[id] = enemy
		_enemy_sector[id] = sector
		_sector_pending[sector] -= 1
		_sector_living[sector] += 1
		pending_count -= 1
		enemy.defeated.connect(_enemy_defeated, CONNECT_ONE_SHOT)
		enemy.tree_exiting.connect(_enemy_removed.bind(id), CONNECT_ONE_SHOT)
		enemy_spawned.emit(enemy)
		if pending_count == 0:
			enabled = false
			$SpawnTimer.stop()
		return true
	return false

func _enemy_defeated(enemy: Node) -> void:
	var id := enemy.get_instance_id()
	if not active or not _living.erase(id):
		return
	var sector: int = _enemy_sector.get(id, 0)
	_enemy_sector.erase(id)
	_sector_living[sector] -= 1
	defeated_count += 1
	progress_changed.emit(defeated_count, total_count)
	_emit_sector_progress(sector)
	if _sector_quota[sector] > 0 and not _sector_done[sector] and sector_progress(sector).x == 0:
		_sector_done[sector] = true
		sector_cleared.emit(sector)
	if pending_count == 0 and _living.is_empty() and active:
		stop()
		encounter_cleared.emit()

func _enemy_removed(id: int) -> void:
	if not active or not _living.erase(id):
		return
	# Removal without defeated does not cancel the sector's outstanding kill.
	var sector: int = _enemy_sector[id]
	_enemy_sector.erase(id)
	_sector_living[sector] -= 1
	_sector_pending[sector] += 1
	pending_count += 1
	if not enabled:
		enabled = true
		if $SpawnTimer.is_inside_tree():
			$SpawnTimer.start()

func _emit_sector_progress(index: int) -> void:
	var progress := sector_progress(index)
	sector_progress_changed.emit(index, progress.x, progress.y)

func _clear_state() -> void:
	_living.clear()
	_enemy_sector.clear()
	_sector_positions.clear()
	_sector_quota = PackedInt32Array()
	_sector_navigation.clear()
	_sector_pending = PackedInt32Array()
	_sector_living = PackedInt32Array()
	_sector_done.clear()
	_next_sector = 0
	total_count = 0
	pending_count = 0
	defeated_count = 0
