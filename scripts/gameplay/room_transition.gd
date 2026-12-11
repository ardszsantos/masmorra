extends Node
## Streams connected floors without moving the player. The connector stages a destination;
## walking past the seam commits the crossing and sends the old floor crumbling away.

signal room_entered(room: Node2D)
## Timings of the last completed crossing, in microseconds; see last_descent_profile.
signal descent_profiled(profile: Dictionary)
## A floor's exits and previews exist; maps redraw from here.
signal exits_prepared(room: Node2D)

const Rules = preload("res://scripts/gameplay/piece_rules.gd")
const GeneratedRoom = preload("res://scripts/gameplay/generated_room.gd")
const PieceAssembler = preload("res://scripts/gameplay/piece_assembler.gd")
const RoomRewards = preload("res://scripts/gameplay/room_rewards.gd")
const MAP_SETTINGS_PATH := "user://map_selection.cfg"
## Growth attempts from the previewed slice before a crossing is given up.
const MAX_BUILD_ATTEMPTS := 3
## The previewed slice and its reserved continuation: the least a destination can be.
const PREFIX_PIECES := 2
## Legacy navigation margin for callers that deliberately walk farther from an arrival seam.
const PASS_CELLS := 3
## Opening floors tried until one offers at least OPENING_MIN_BRANCHES separate branches.
const OPENING_ATTEMPTS := 16
const OPENING_MIN_BRANCHES := 2


## Pure-data floor assembly for a worker thread. It owns its RNG and only reads the library
## snapshot and slice, which the main thread never edits.
class AssemblyJob extends RefCounted:
	var library: Dictionary
	var slice: Dictionary
	var target_pieces: int = 0
	var seed_value: int = 0
	var layout: Dictionary = {}
	var layout_text: String = ""
	var elapsed_usec: int = 0

	func run() -> void:
		var started := Time.get_ticks_usec()
		var rng := RandomNumberGenerator.new()
		rng.seed = seed_value
		layout = Rules.assemble_from_slice(library, rng, slice, target_pieces)
		if not layout.is_empty():
			# Canonical cell order and the checkpoint text are computed here, off the main thread.
			layout._walkable_cells = Rules.sorted_cells(layout._walkable_cells)
			layout_text = var_to_str(layout)
		elapsed_usec = Time.get_ticks_usec() - started

@export var room_scene: PackedScene
## Piece libraries exported by the builder and bundled with the game.
@export_dir var pieces_folder: String = "res://piece-libraries"
@export var rooms: Node2D
@export var player: CharacterBody2D
@export var stroke_pad: Control
@export var stroke_gesture: Node
@export_group("Streaming")
## Seconds the floor behind takes to crumble away once the player has passed.
@export_range(0.1, 4.0, 0.05) var collapse_duration: float = 1.2
## Main-thread time a staged floor build may spend per frame.
@export_range(500, 16000, 100) var stage_budget_usec: int = 4000

## Benchmark entry point: target_pieces, attempts, assembly_usec (worker thread), stage_frames,
## max_stage_step_usec, longest_stage_step, live_usec, entry_usec, entry_phases, commit_to_live_usec
## and total_usec.
var last_descent_profile: Dictionary = {}
var _last_preview_usec: int = 0
## var_to_str of current_layout, encoded once per floor for the checkpoint.
var _layout_text: String = ""
var _layout_text_source: Dictionary = {}
var _assembled_text: String = ""
var _assembly_task: int = -1
var _assembly_job: AssemblyJob

var active_room: Node2D
var current_layout: Dictionary = {}
var _transitioning: bool = false
var stopped: bool = false
var _run_started: bool = false
var _assembler = PieceAssembler.new()
## Exit -> slice (first piece and entry). Only the active room's exits.
var _slices: Dictionary = {}
## Saved slice records indexed in the order the exits were prepared.
var _restored_slices: Array = []
## The seam may still have been open when the active floor planned its exits.
var _planning_seam: Array = []
## Passage crossing still in progress: the floor behind, its exit, the seam cells kept open on
## the new floor and that floor's layout. Empty once the player has passed.
var _handoff: Dictionary = {}
## A viable staged destination waiting for the player to cross its seam.
var _pending_crossing: Dictionary = {}
## Exits already requested during the player's current visit beyond their gate.
var _attempted_exits: Dictionary = {}
## Floors crumbling: [{"room", "cells", "index", "elapsed"}].
var _collapsing: Array = []
@onready var rewards: RoomRewards = $"../RoomRewards"
@onready var session: Node = $"../GameSession"
@onready var spawner: Node = $"../EnemySpawner"


func _ready() -> void:
	player.get_node("Health").died.connect(stop)
	_load_pieces()


func _exit_tree() -> void:
	if not _pending_crossing.is_empty() and is_instance_valid(_pending_crossing.next):
		_pending_crossing.next.queue_free()
	_pending_crossing = {}


func _process(delta: float) -> void:
	if not is_instance_valid(player):
		return
	var point := player.global_position
	if is_instance_valid(active_room):
		active_room.reveal_around(point)
	if not _handoff.is_empty() and is_instance_valid(_handoff.room):
		_handoff.room.reveal_around(point)
	_update_enemy_visibility()
	_recover_passage_entry()
	_check_pending_crossing()
	_check_handoff()
	_advance_collapses(delta)


## saved_origin places a restored room exactly where it was; otherwise the first floor is
## anchored so its entry lies under the player.
func start_run(saved_layout: Dictionary = {}, saved_origin: Vector2 = Vector2.INF,
		saved_planning: Dictionary = {}) -> bool:
	if stopped or _run_started or _transitioning or _assembler.pieces.is_empty():
		return false
	if room_scene == null:
		_report_error("Configure Room Scene no Inspector de RoomTransition.")
		return false
	_run_started = true
	_transitioning = true
	_begin_run.call_deferred(saved_layout, saved_origin, saved_planning)
	return true


func _begin_run(saved_layout: Dictionary, saved_origin: Vector2, saved_planning: Dictionary) -> void:
	if stopped:
		_abort_start()
		return
	var opening := _build_opening() if saved_layout.is_empty() else {}
	var layout: Dictionary = opening.get("layout", saved_layout)
	var room: GeneratedRoom = opening.get("room") if saved_layout.is_empty() else _build_room(layout)
	if room == null:
		_abort_start()
		return
	if saved_origin.is_finite():
		room.position = saved_origin
	else:
		room.anchor_entry_at(player.global_position)
	stroke_pad.reset()
	stroke_gesture.reset()
	player.get_node("Abilities").interrupt()
	player.velocity = Vector2.ZERO
	player.reset_physics_interpolation()
	_activate(room, layout, "", saved_planning.get("reserved", {}))
	var seam: Array = saved_planning.get("seam", [])
	if not seam.is_empty():
		room.open_cells(seam)
	await get_tree().physics_frame
	_finish_entry(room, seam)


## Prefer a floor with multiple fitted, populated routes, not just multiple nominal tips.
func _build_opening() -> Dictionary:
	var best: Dictionary = {}
	var best_branches := 0
	for _attempt in range(OPENING_ATTEMPTS):
		var layout := _assemble_next()
		if layout.is_empty():
			continue
		var room := _build_room(layout)
		if room == null:
			continue
		room.slice_source = _assembler
		room.prepare_exits(spawner.minimum_player_distance, spawner.minimum_door_distance)
		# Rank by primary doors only so remote second doors never change which layout is chosen.
		var branches: int = room.sector_count()
		if branches > best_branches:
			_discard_room(best.get("room"))
			best = {"layout": layout, "room": room}
			best_branches = branches
		else:
			_discard_room(room)
		if branches >= OPENING_MIN_BRANCHES:
			break
	if best.is_empty():
		_report_error("Não foi possível montar uma sala com uma passagem e espaço para inimigos.")
	return best


func _abort_start() -> void:
	_transitioning = false
	_run_started = is_instance_valid(active_room)


func _on_travel_requested(body: CharacterBody2D, source: Area2D) -> void:
	if body != player or not _run_started or stopped or _transitioning or not is_instance_valid(source) or source.locked or not source.enabled:
		return
	if not is_instance_valid(active_room) or not active_room.exit_doors.has(source):
		return
	if not rewards.can_claim(source):
		return
	_transitioning = true
	_attempted_exits[source] = true
	# Build and remove colliders outside the exit's physics callback.
	_commit_passage.call_deferred(source)


## The threshold reports an entry only once, so one made while the gate was locked or a crossing
## was in progress is lost. Standing beyond a gate requests it, once until the player leaves.
func _recover_passage_entry() -> void:
	if not _run_started or stopped or not is_instance_valid(active_room):
		return
	var body := player.get_node("Collision") as CollisionShape2D
	var cell: Vector2i = active_room.cell_at(body.global_position)
	for portal: Area2D in active_room.exit_doors:
		if not is_instance_valid(portal) or not is_instance_valid(portal.preview):
			continue
		if portal.preview.plan.floor.has(cell):
			if not _attempted_exits.has(portal):
				_on_travel_requested(player, portal)
		elif not portal.preview.plan.route.has(cell):
			_attempted_exits.erase(portal)


## Stage and reserve the destination while the player walks through the connector.
func _commit_passage(portal: Area2D) -> void:
	if not _descent_alive(portal, active_room) or not is_instance_valid(portal.preview):
		_transitioning = false
		return
	if not portal.slice.has("continuation"):
		_transitioning = false
		return
	var started := Time.get_ticks_usec()
	var previous: Node2D = active_room
	var plan: Dictionary = portal.preview.plan
	var landing: Vector2 = portal.landing_global()
	var slice: Dictionary = portal.slice.duplicate()
	# New pieces stay clear of the floor that is still standing.
	slice.occupied = _occupied_in_slice(previous, portal, plan)
	var profile := {"target_pieces": _target_pieces(), "assembly_usec": 0, "stage_frames": 0,
		"max_stage_step_usec": 0, "attempts": 0, "kind": "passage"}
	var layout := {}
	var next_room: GeneratedRoom = null
	var seam: Array = []
	var reservation := {}
	var layout_text := ""
	var best_choices := 0
	# A full-size floor wins; a smaller one with a way forward beats failing the crossing.
	var best_full := false
	var destination_layout := {}
	for attempt in range(MAX_BUILD_ATTEMPTS + 1):
		# Growth can consume or wall off every way onward, so the bare previewed prefix, which
		# had room for a passage when the gate was offered, is tried last. It is still rejected
		# unless one of its own gates passes the onward proof.
		var bare := attempt == MAX_BUILD_ATTEMPTS
		if bare and next_room != null:
			break
		profile.attempts += 1
		var request := profile.merged({"target_pieces": PREFIX_PIECES}, true) if bare else profile
		layout = await _assemble_off_thread(slice, request)
		profile.assembly_usec = request.assembly_usec
		if not _crossing_alive(previous):
			_transitioning = false
			return
		if layout.is_empty():
			continue
		var full := int(layout.get("piece_count", 0)) >= int(profile.target_pieces)
		if best_full and not full:
			continue
		var candidate := await _stage_room(layout, landing, profile)
		if not _crossing_alive(previous):
			_discard_room(candidate)
			_discard_room(next_room)
			_transitioning = false
			return
		if candidate == null:
			continue
		var candidate_seam := _open_entry_seam(candidate, previous, plan, landing)
		var candidate_reservation := _occupancy_in(previous, candidate, portal)
		candidate.slice_source = _assembler
		candidate.planning_reserved = candidate_reservation
		candidate.prepare_exits(spawner.minimum_player_distance, spawner.minimum_door_distance)
		var choices: int = candidate.sector_count()
		if choices == 0 or (full == best_full and choices <= best_choices):
			_discard_room(candidate)
			continue
		_discard_room(next_room)
		next_room = candidate
		seam = candidate_seam
		reservation = candidate_reservation
		layout_text = _assembled_text
		best_choices = choices
		best_full = full
		destination_layout = layout
		if full and choices >= OPENING_MIN_BRANCHES:
			break
	if next_room == null:
		_report_error("Não foi possível continuar o andar além desta passagem.")
		_transitioning = false
		return
	_pending_crossing = {"previous": previous, "portal": portal, "plan": plan, "landing": landing,
		"next": next_room, "seam": seam, "reservation": reservation, "text": layout_text,
		"layout": destination_layout, "profile": profile, "started": started}


func _check_pending_crossing() -> void:
	if _pending_crossing.is_empty():
		return
	var crossing := _pending_crossing
	var previous: Node2D = crossing.previous
	var portal: Area2D = crossing.portal
	var next_room: GeneratedRoom = crossing.next
	if not _descent_alive(portal, previous):
		_cancel_pending_crossing()
		return
	var plan: Dictionary = crossing.plan
	var body := player.get_node("Collision") as CollisionShape2D
	var player_cell: Vector2i = previous.cell_at(body.global_position)
	if not plan.floor.has(player_cell) and not plan.route.has(player_cell):
		_cancel_pending_crossing()
		return
	if not plan.floor.has(player_cell) or not _past_seam(next_room, crossing.seam, body):
		return
	_pending_crossing = {}
	if not rewards.claim(portal, player):
		_cancel_descent(next_room)
		return
	_install_crossing(crossing)


func _install_crossing(crossing: Dictionary) -> void:
	var live_started := Time.get_ticks_usec()
	var next_room: GeneratedRoom = crossing.next
	var previous: Node2D = crossing.previous
	var portal: Area2D = crossing.portal
	var landing: Vector2 = crossing.landing
	var profile: Dictionary = crossing.profile
	var delta: Vector2i = next_room.cell_at(landing) - previous.cell_at(landing)
	next_room.adopt_art(portal.preview.floor_art(), portal.preview.wall_art(), delta)
	next_room.set_live(true)
	# Where the grown floor continues past the slice, its walls replace the preview's.
	var joins: Array = []
	for cell: Vector2i in portal.preview.data_walls.get_used_cells():
		if next_room.floor_layer.get_cell_source_id(cell + delta) != -1:
			joins.append(cell)
	portal.preview.clear_walls(joins)
	next_room.reveal_around(player.global_position)
	spawner.retire_encounter(previous)
	player.get_node("Upgrades").set_combat_context(null, false)
	player.get_node("Abilities").set_combat_context(null, false)
	_slices.clear()
	_handoff = {"room": previous, "portal": portal, "next": next_room, "seam": crossing.seam, "layout": crossing.layout, "ready": false}
	_activate(next_room, crossing.layout, crossing.text, crossing.reservation)
	profile.live_usec = Time.get_ticks_usec() - live_started
	profile.commit_to_live_usec = Time.get_ticks_usec() - int(crossing.started)
	get_tree().physics_frame.connect(_finish_crossing.bind(next_room, profile, crossing.started), CONNECT_ONE_SHOT)


func _finish_crossing(next_room: GeneratedRoom, profile: Dictionary, started: int) -> void:
	if not is_inside_tree() or not is_instance_valid(next_room):
		return
	_record_entry(next_room, profile, started)
	if not _handoff.is_empty():
		_handoff.ready = true
		_check_handoff()


func _open_entry_seam(room: GeneratedRoom, previous: Node2D, plan: Dictionary, landing: Vector2) -> Array:
	var seam: Array = []
	var entry := room.cell_at(landing)
	var delta: Vector2i = entry - previous.cell_at(landing)
	for cell: Vector2i in plan.route:
		var target := cell + delta
		if room.floor_layer.get_cell_source_id(target) == -1:
			seam.append(target)
	room.open_cells(seam, [room.floor_layer.get_cell_source_id(entry), room.floor_layer.get_cell_atlas_coords(entry)])
	return seam


## Enemies need a 3x3 navigation clearance; the player's actual collision circle does not.
## Commit when the body is on permanent floor and can no longer overlap any closing tile.
func _past_seam(room: GeneratedRoom, seam: Array, body: CollisionShape2D) -> bool:
	var floor_layer := room.floor_layer
	var center := floor_layer.to_local(body.global_position)
	var cell := floor_layer.local_to_map(center)
	if not room._floor_cells.has(cell) or seam.has(cell):
		return false
	var circle := body.shape as CircleShape2D
	var body_scale := (body.global_scale / floor_layer.global_scale).abs()
	var radius := (circle.radius if circle != null else Rules.TILE_SIZE * 0.5) * maxf(body_scale.x, body_scale.y)
	var half_tile := Vector2(floor_layer.tile_set.tile_size) * 0.5
	for seam_cell: Vector2i in seam:
		var offset := (center - floor_layer.map_to_local(seam_cell)).abs() - half_tile
		if offset.max(Vector2.ZERO).length_squared() <= radius * radius:
			return false
	return true


func _cancel_pending_crossing() -> void:
	if not _pending_crossing.is_empty():
		var staged: Node2D = _pending_crossing.next
		_pending_crossing = {}
		_cancel_descent(staged)


func _record_entry(room: GeneratedRoom, profile: Dictionary, started: int) -> void:
	var entry_started := Time.get_ticks_usec()
	_finish_entry(room)
	profile.entry_usec = Time.get_ticks_usec() - entry_started
	profile.entry_phases = session.last_entry_profile.duplicate()
	profile.entry_phases.previews = _last_preview_usec
	profile.total_usec = Time.get_ticks_usec() - started
	last_descent_profile = profile
	descent_profiled.emit(profile)


## After committing and handing off the new floor, close the seam and crumble the way back.
func _check_handoff() -> void:
	if _handoff.is_empty() or not _handoff.ready:
		return
	var next_room: Node2D = _handoff.next
	var previous: Node2D = _handoff.room
	if not is_instance_valid(next_room) or next_room != active_room:
		_handoff = {}
		_transitioning = false
		return
	next_room.seal_cells(_handoff.seam, _handoff.layout)
	if is_instance_valid(previous):
		var origin: Vector2i = previous.cell_at(_handoff.portal.global_position) if is_instance_valid(_handoff.portal) else Vector2i.ZERO
		var tail: Array[Vector2i] = []
		var nearest := INF
		for seam_cell: Vector2i in _handoff.seam:
			var world: Vector2 = next_room.cell_world(seam_cell)
			var cell: Vector2i = previous.cell_at(world)
			tail.append(cell)
			var distance := world.distance_squared_to(player.global_position)
			if distance < nearest:
				origin = cell
				nearest = distance
		if is_instance_valid(_handoff.portal):
			previous.take_collapse_tail(_handoff.portal.preview, tail)
		for portal: Area2D in previous.exit_doors:
			if is_instance_valid(portal) and is_instance_valid(portal.preview):
				portal.preview.queue_free()
		previous.retire()
		_start_collapse(previous, origin)
	_handoff = {}
	_transitioning = false


## The floor falls cell by cell from origin outward over collapse_duration; no fading.
func _start_collapse(room: Node2D, origin: Vector2i) -> void:
	var cells: Array[Vector2i] = room.collapse_order(origin)
	room.begin_tile_collapse()
	_collapsing.append({"room": room, "cells": cells, "index": 0, "elapsed": 0.0})


func _advance_collapses(delta: float) -> void:
	for index in range(_collapsing.size() - 1, -1, -1):
		var collapse: Dictionary = _collapsing[index]
		var room: Node2D = collapse.room
		if not is_instance_valid(room):
			_collapsing.remove_at(index)
			continue
		var cells: Array[Vector2i] = collapse.cells
		var fragments_finished: bool = room.advance_tile_collapse(delta)
		collapse.elapsed += delta
		var end := mini(cells.size(), ceili(cells.size() * float(collapse.elapsed) / collapse_duration))
		if end > int(collapse.index):
			room.drop_cells(cells.slice(int(collapse.index), end))
			collapse.index = end
		elif end >= cells.size() and fragments_finished:
			_collapsing.remove_at(index)
			_discard_room(room)


## Living enemies are drawn only where the floor is revealed.
func _update_enemy_visibility() -> void:
	if not is_instance_valid(active_room) or not is_instance_valid(active_room.streamer):
		return
	for enemy: Node in spawner.container.get_children():
		var body := enemy as Node2D
		if body != null:
			body.visible = active_room.streamer.is_revealed(active_room.cell_at(body.global_position))


## Keep the standing floor, sibling previews and the approach clear of further growth.
func _occupied_in_slice(room: Node2D, chosen: Area2D, plan: Dictionary) -> Dictionary:
	var cells: Dictionary = room.occupancy()
	cells.merge(room.planning_reserved)
	for portal: Area2D in room.exit_doors:
		if portal != chosen and is_instance_valid(portal.preview):
			cells.merge(portal.preview.plan.floor)
			cells.merge(portal.preview.plan.walls)
	for cell: Vector2i in plan.route:
		if not Rect2i(plan.offset, Vector2i(plan.piece.width, plan.piece.height)).has_point(cell):
			cells[cell] = true
	return Rules.shifted_cells(cells, -Vector2i(plan.offset))


## Every cell of room, mapped into next_room's cells, so exits planned there avoid it.
func _occupancy_in(room: Node2D, next_room: Node2D, chosen: Area2D = null) -> Dictionary:
	var probe := Vector2i.ZERO
	var delta: Vector2i = next_room.cell_at(room.cell_world(probe)) - probe
	var cells: Dictionary = room.occupancy()
	for portal: Area2D in room.exit_doors:
		if portal != chosen and is_instance_valid(portal.preview):
			cells.merge(portal.preview.plan.floor)
			cells.merge(portal.preview.plan.walls)
	return Rules.shifted_cells(cells, delta)


func _descent_alive(portal: Area2D, room: Node2D) -> bool:
	return not stopped and is_inside_tree() and is_instance_valid(portal) and is_instance_valid(room) \
		and room == active_room and not player.get_node("Health").dead


func _crossing_alive(room: Node2D) -> bool:
	return not stopped and is_inside_tree() and is_instance_valid(room) and room == active_room \
		and not player.get_node("Health").dead


func _cancel_descent(staged: Node2D) -> void:
	_discard_room(staged)
	_transitioning = false


## Runs Rules.assemble_from_slice on a worker thread and waits for it frame by frame.
func _assemble_off_thread(slice: Dictionary, profile: Dictionary) -> Dictionary:
	var job := AssemblyJob.new()
	job.library = _assembler.library_snapshot()
	job.slice = slice
	job.target_pieces = int(profile.target_pieces)
	job.seed_value = _assembler.rng.randi()
	_assembly_job = job
	_assembly_task = WorkerThreadPool.add_task(job.run, false, "Masmorra floor assembly")
	while not WorkerThreadPool.is_task_completed(_assembly_task):
		await get_tree().process_frame
	_finish_assembly_task()
	profile.assembly_usec += job.elapsed_usec
	_assembled_text = job.layout_text
	return job.layout


func _finish_assembly_task() -> void:
	if _assembly_task >= 0:
		WorkerThreadPool.wait_for_task_completion(_assembly_task)
	_assembly_task = -1
	_assembly_job = null


## Builds the floor hidden and outside physics, anchored with its entry on the landing.
func _stage_room(layout: Dictionary, landing: Vector2, profile: Dictionary) -> GeneratedRoom:
	var instance := room_scene.instantiate()
	var room := instance as GeneratedRoom
	if room == null:
		instance.free()
		_report_error("Room Scene precisa usar generated_room.gd.")
		return null
	room.visible = false
	room.process_mode = Node.PROCESS_MODE_DISABLED
	rooms.add_child(room)
	var built: bool = await room.build_from_layout_staged(layout, stage_budget_usec, true)
	if not is_instance_valid(room):
		return null
	profile.stage_frames += int(room.build_profile.get("frames", 0))
	if int(room.build_profile.get("max_step_usec", 0)) > int(profile.max_stage_step_usec):
		profile.max_stage_step_usec = int(room.build_profile.max_step_usec)
		profile.longest_stage_step = room.build_profile.longest_step
	if not built:
		_discard_room(room)
		return null
	room.anchor_entry_at(landing)
	# Warm the world-point cache on a staging frame; merchant placement reads it after entry.
	await get_tree().process_frame
	if not is_instance_valid(room) or not room.is_inside_tree():
		return null
	room.navigation_points()
	return room


func _notification(what: int) -> void:
	# The worker only reads its own job, but the job must outlive it.
	if what == NOTIFICATION_PREDELETE:
		_finish_assembly_task()


func _activate(room: GeneratedRoom, layout: Dictionary, text: String = "", reserved: Dictionary = {}) -> void:
	active_room = room
	current_layout = layout
	_layout_text = text
	_layout_text_source = layout if not text.is_empty() else {}
	_planning_seam = []
	_attempted_exits.clear()
	room.slice_source = _assembler
	room.planning_reserved = reserved
	print("Andar montado: %s [%s], tamanho=%s, peças=%d" % [room.layout_name, room.layout_id,
		room.generated_size, int(layout.get("piece_count", 0))])


func _finish_entry(room: GeneratedRoom, restored_seam: Array = []) -> void:
	if not stopped and room == active_room:
		# Reproduce the same inputs to the seeded exit planner, then close the restored
		# seam immediately: a checkpoint is only saved after the live seam has sealed.
		_planning_seam = restored_seam if _handoff.is_empty() else _handoff.seam
		room_entered.emit(room)
		if not restored_seam.is_empty():
			room.seal_cells(restored_seam, current_layout)
	# A passage crossing stays in progress until the player has passed its seam.
	_transitioning = not _handoff.is_empty()
	if not stopped and room == active_room:
		_create_slices(room)
		for portal: Area2D in room.exit_doors:
			portal.travel_requested.connect(_on_travel_requested.bind(portal))
		room.reveal_around(player.global_position)
		exits_prepared.emit(room)


func _build_room(layout: Dictionary) -> GeneratedRoom:
	if layout.is_empty():
		_report_error(_assembler.last_error)
		return null
	var instance := room_scene.instantiate()
	var room := instance as GeneratedRoom
	if room == null:
		instance.free()
		_report_error("Room Scene precisa usar generated_room.gd.")
		return null
	rooms.add_child(room)
	if not room.build_from_layout(layout):
		_discard_room(room)
		_report_error("Não foi possível montar a sala %s." % layout.get("name", ""))
		return null
	return room


func _discard_room(room: Node2D) -> void:
	if is_instance_valid(room):
		if room.get_parent() == rooms:
			rooms.remove_child(room)
		room.queue_free()


func _target_pieces() -> int:
	return session.arena_piece_count(session.next_arena_number())


func _assemble_next() -> Dictionary:
	var target_pieces := _target_pieces()
	var layout: Dictionary = _assembler.assemble(target_pieces)
	if not layout.is_empty() and int(layout.get("piece_count", 0)) < target_pieces:
		push_warning("RoomTransition: sala com %d de %d peças pedidas." % [int(layout.piece_count), target_pieces])
	return layout


## Collects records from the passages that survived reward registration.
func _create_slices(room: GeneratedRoom) -> void:
	var started := Time.get_ticks_usec()
	_slices.clear()
	for portal: Area2D in room.exit_doors:
		_slices[portal] = portal.slice
	_restored_slices.clear()
	_last_preview_usec = Time.get_ticks_usec() - started


## current_layout as text for the checkpoint. Crossings encode it on the worker; other floors
## encode it on first use. Either way a floor is encoded once.
func layout_text() -> String:
	if not is_same(_layout_text_source, current_layout) or _layout_text.is_empty():
		_layout_text = var_to_str(current_layout)
		_layout_text_source = current_layout
	return _layout_text


## Slice records for the checkpoint, indexed like the active room's exits.
func slice_records() -> Array:
	var records: Array = []
	if not is_instance_valid(active_room):
		return records
	for portal: Area2D in active_room.exit_doors:
		records.append(_assembler.slice_record(_slices.get(portal, {})))
	return records


## Only planning inputs in this floor's cell coordinates; no neighboring floor is saved.
func planning_record() -> Dictionary:
	return {"reserved": active_room.planning_reserved, "seam": _planning_seam}


func restore_slices(records: Array) -> void:
	_restored_slices = records.duplicate()


func stop() -> void:
	stopped = true
	_cancel_pending_crossing()
	if is_instance_valid(active_room):
		active_room.set_exits_locked(true)


func can_select_libraries() -> bool:
	return not stopped and not _run_started and not _transitioning


func can_start_run() -> bool:
	return can_select_libraries() and not _assembler.pieces.is_empty()


func get_available_libraries() -> Array:
	return _assembler.available_libraries.keys()


func is_library_enabled(file_name: String) -> bool:
	return _assembler.enabled_libraries.has(file_name)


func set_library_enabled(file_name: String, enabled: bool) -> bool:
	if not can_select_libraries():
		return false
	if not _assembler.set_library_enabled(file_name, enabled):
		return false
	_save_map_selection()
	return true


func set_all_libraries_enabled(enabled: bool) -> void:
	if not can_select_libraries():
		return
	_assembler.set_all_libraries_enabled(enabled)
	_save_map_selection()


func _save_map_selection() -> void:
	var config := ConfigFile.new()
	for file_name: String in _assembler.available_libraries:
		config.set_value("maps", file_name, is_library_enabled(file_name))
	var error := config.save(MAP_SETTINGS_PATH)
	if error != OK:
		push_warning("Não foi possível salvar a seleção de mapas: " + error_string(error))


func _restore_map_selection() -> void:
	var config := ConfigFile.new()
	if config.load(MAP_SETTINGS_PATH) != OK:
		return
	for file_name: String in _assembler.available_libraries:
		var enabled: bool = bool(config.get_value("maps", file_name, true))
		_assembler.set_library_enabled(file_name, enabled)


func _load_pieces() -> void:
	if not _assembler.load_folder(pieces_folder):
		_report_error(_assembler.last_error)
		return
	if not _assembler.last_error.is_empty():
		_report_error(_assembler.last_error)
	_restore_map_selection()
	print("Peças disponíveis: %d (%s)" % [_assembler.pieces.size(), pieces_folder])


func _report_error(message: String) -> void:
	push_error("RoomTransition: %s" % message)
