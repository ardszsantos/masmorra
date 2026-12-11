extends Node

const RoomProgression = preload("res://scripts/gameplay/room_progression.gd")
const MerchantService = preload("res://scripts/gameplay/run_merchant_service.gd")

## Enemies in arena 1.
@export_range(1, 100, 1) var initial_enemies: int = 3
## Enemies added each time the run length doubles (logarithmic, unbounded).
@export_range(0.0, 20.0, 0.5) var enemies_per_depth_doubling: float = 4.0
## Arena span of the first doubling; larger values delay the whole curve.
@export_range(0.5, 100.0, 0.5) var depth_ramp_arenas: float = 2.0
## Arenas before the first extra piece; each following gap is one arena longer.
@export_range(1, 100, 1) var initial_piece_gap: int = 8
## Minimum pieces on every floor.
@export_range(2, 20, 1) var opening_piece_count: int = 5
var score: int = 0
var ended: bool = false
var room_number: int = 0
var completed_rooms: int = 0
var room_cleared: bool = false
## Exit indices of the current room whose sectors are clear.
var unlocked_exits: Array[int] = []
## Checkpoint data applied to the next entered room, then discarded.
var resume_sector_remaining: Array = []
## Initial quotas saved separately so progress does not reset on resume.
var resume_sector_totals: Array = []
## Version 1 saves only kept a room-wide count; it is split across sectors on resume.
var resume_total_remaining: int = -1
var resume_unlocked_exits: Array = []
## Whether the current floor already counts in completed_rooms (also true for a resumed open floor).
var _floor_counted: bool = false
var resume_cleared: bool = false
var resume_offer_ids: Array = []
var merchant: Node
## Microseconds spent in each part of the last room entry: rewards, exits, combat_context,
## merchant, sectors and enemies.
var last_entry_profile: Dictionary = {}
@onready var player = $"../Player"
@onready var spawner = $"../EnemySpawner"
@onready var stats = $"../HUD/StatusHud/Stats"
@onready var transition = $"../RoomTransition"
@onready var rewards = $"../RoomRewards"
@onready var upgrades = $"../Player/Upgrades"

func _ready() -> void:
	merchant = MerchantService.new()
	merchant.name = "RunMerchantService"
	add_child(merchant)
	spawner.sector_cleared.connect(_sector_cleared)
	player.get_node("Health").changed.connect(_health_changed)
	player.get_node("Stamina").changed.connect(_stamina_changed)
	player.get_node("Health").died.connect(_game_over)
	spawner.enemy_spawned.connect(_enemy_spawned)
	spawner.encounter_cleared.connect(_room_completed)
	transition.room_entered.connect(_room_entered)
	_health_changed(player.get_node("Health").current, player.get_node("Health").maximum)
	_stamina_changed(player.get_node("Stamina").current, player.get_node("Stamina").maximum)
	stats.get_node("ScoreLabel").text = "Pontos: 0"
	stats.get_node("RoomLabel").text = "Masmorra"

func _room_entered(room: Node2D) -> void:
	if ended:
		return
	last_entry_profile = {}
	var phase := Time.get_ticks_usec()
	room_number += 1
	room_cleared = false
	stats.get_node("RoomLabel").text = "Sala %d" % room_number
	room.prepare_exits(spawner.minimum_player_distance, spawner.minimum_door_distance)
	phase = _profile_phase("exits", phase)
	if not rewards.prepare_room(room, player, resume_offer_ids):
		_game_over()
		return
	resume_offer_ids.clear()
	phase = _profile_phase("rewards", phase)
	# Only rewarded doors get openings; final sector indices follow the retained doors.
	room.finalize_exits()
	room.set_exits_locked(true)
	unlocked_exits.clear()
	upgrades.set_combat_context(room, true)
	player.get_node("Abilities").set_combat_context(room, true)
	phase = _profile_phase("combat_context", phase)
	merchant.begin_room(room, player, room_number)
	phase = _profile_phase("merchant", phase)
	var sectors: Array[PackedVector2Array] = room.sector_spawn_positions(spawner.minimum_player_distance, spawner.minimum_door_distance)
	phase = _profile_phase("sectors", phase)
	var counts := _sector_counts(sectors, arena_enemy_count(room_number))
	var totals := counts.duplicate()
	# A saved floor with an open exit was counted before the save; reopening it must not recount.
	_floor_counted = resume_cleared or not resume_unlocked_exits.is_empty()
	room_cleared = resume_cleared
	if resume_cleared:
		counts.fill(0)
	elif not resume_sector_remaining.is_empty():
		for index in range(counts.size()):
			counts[index] = maxi(1, int(resume_sector_remaining[index])) if index < resume_sector_remaining.size() else counts[index]
	elif resume_total_remaining >= 0:
		counts = _sector_counts(sectors, maxi(1, resume_total_remaining))
	for index: Variant in resume_unlocked_exits:
		if int(index) >= 0 and int(index) < counts.size():
			counts[int(index)] = 0
	var restored_open: Array[int] = []
	for index in range(counts.size()):
		if counts[index] == 0 and (resume_cleared or resume_unlocked_exits.has(index)):
			restored_open.append(index)
	for index in range(counts.size()):
		if index < resume_sector_totals.size():
			totals[index] = maxi(counts[index], int(resume_sector_totals[index]))
		else:
			totals[index] = maxi(totals[index], counts[index])
	resume_sector_remaining.clear()
	resume_sector_totals.clear()
	resume_total_remaining = -1
	resume_unlocked_exits.clear()
	resume_cleared = false
	spawner.begin_sectors(sectors, counts, totals)
	# The spawner deliberately does not emit kill events for restored clears.
	for index in restored_open:
		_sector_cleared(index)
	_profile_phase("enemies", phase)


## Records the microseconds since start under name in last_entry_profile; returns the new start.
func _profile_phase(name: String, start: int) -> int:
	var now := Time.get_ticks_usec()
	last_entry_profile[name] = now - start
	return now


## Splits the arena's enemy total across sectors in proportion to their spawn space.
## Every spawnable sector receives at least one enemy.
func _sector_counts(sectors: Array[PackedVector2Array], total: int) -> PackedInt32Array:
	var counts := PackedInt32Array()
	counts.resize(sectors.size())
	counts.fill(0)
	var space: int = 0
	var populated: int = 0
	for positions in sectors:
		space += positions.size()
		if not positions.is_empty():
			populated += 1
	if space == 0:
		return counts
	total = maxi(total, populated)
	var remainders: Array[Vector2] = []
	var assigned: int = populated
	var extra := total - populated
	for index in range(sectors.size()):
		if sectors[index].is_empty():
			continue
		var exact := float(extra) * sectors[index].size() / space
		counts[index] = 1 + floori(exact)
		assigned += floori(exact)
		remainders.append(Vector2(exact - floori(exact), index))
	remainders.sort_custom(func(a: Vector2, b: Vector2) -> bool: return a.x > b.x)
	for entry in remainders:
		if assigned >= total:
			break
		counts[int(entry.y)] += 1
		assigned += 1
	return counts


func _sector_cleared(sector: int) -> void:
	if ended or room_number == 0 or not is_instance_valid(transition.active_room):
		return
	var room: Node2D = transition.active_room
	if sector < 0 or sector >= room.sector_count() or unlocked_exits.has(sector):
		return
	if not _floor_counted:
		_floor_counted = true
		completed_rooms += 1
	# unlocked_exits holds sector indices; a remote second door opens with its sector's primary.
	unlocked_exits.append(sector)
	var exits: Array = room.exit_doors
	for index in range(exits.size()):
		if room.exit_sector(index) != sector:
			continue
		var portal: Area2D = exits[index]
		rewards.unlock_exit(portal)
		portal.set_locked(false)

## Arena numbers count entered arenas (room_number), not cleared rooms or claimed rewards.
func arena_enemy_count(arena: int) -> int:
	return RoomProgression.enemy_count(arena, initial_enemies, enemies_per_depth_doubling, depth_ramp_arenas)


func arena_piece_count(arena: int) -> int:
	return opening_piece_count + RoomProgression.piece_count(arena, initial_piece_gap) - RoomProgression.MIN_PIECES


## The arena that the next freshly assembled layout will become.
func next_arena_number() -> int:
	return room_number + 1


func _room_completed() -> void:
	if ended or room_cleared or room_number == 0:
		return
	# Every sector has already opened its own exit; this only marks the room as fully cleared.
	room_cleared = true

func _health_changed(value: float, maximum: float) -> void:
	stats.get_node("HealthBar").max_value = maximum
	stats.get_node("HealthBar").value = value

func _stamina_changed(value: float, maximum: float) -> void:
	stats.get_node("StaminaBar").max_value = maximum
	stats.get_node("StaminaBar").value = value

func _enemy_spawned(enemy: Node) -> void:
	enemy.defeated.connect(_enemy_defeated, CONNECT_ONE_SHOT)
	merchant.track_enemy(enemy)

func _enemy_defeated(_enemy: Node) -> void:
	if not ended:
		score += 1
		stats.get_node("ScoreLabel").text = "Pontos: %d" % score

func _game_over() -> void:
	ended = true
	$"../RunCheckpoint".clear_checkpoint()
	rewards.hide_choices()
	spawner.stop()
	transition.stop()
	upgrades.shutdown()
	var pad = $"../HUD/StrokePad"
	pad.reset()
	pad.set_process_input(false)
	pad.set_process_unhandled_input(false)
	player.set_physics_process(false)
	player.get_node("Abilities").shutdown()
	player.get_node("Stamina").set_physics_process(false)
	for enemy in $"../Enemies".get_children():
		enemy.stop_combat()
	stats.get_node("ScoreLabel").text = "Fim de jogo — Pontos: %d" % score
	var restart := Button.new()
	restart.text = "Jogar novamente"
	restart.custom_minimum_size.y = 56
	stats.add_child(restart)
	restart.pressed.connect(func(): get_tree().reload_current_scene())
