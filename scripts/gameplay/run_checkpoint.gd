extends Node

const SAVE_PATH := "user://run_checkpoint.cfg"
## Version 4 also stores the exit planner's room-local inputs for a passage arrival.
## Version 3 stores the layout as text encoded once per floor, so frequent saves stay cheap.
## Version 2 stored the same layout as a dictionary. Version 1 also lacked the world anchor,
## per-exit sectors, slices and economy; its floor was always built at the world origin.
const SAVE_VERSION := 4
const TEXT_LAYOUT_VERSION := 3
const DICTIONARY_LAYOUT_VERSION := 2
const LEGACY_SAVE_VERSION := 1
const Reward = preload("res://scripts/gameplay/room_reward.gd")

@onready var transition: Node = $"../RoomTransition"
@onready var session: Node = $"../GameSession"
@onready var player: CharacterBody2D = $"../Player"
@onready var spawner: Node = $"../EnemySpawner"
@onready var rewards: Node = $"../RoomRewards"
@onready var upgrades: Node = $"../Player/Upgrades"
@onready var knowledge: Node = $"../Player/Knowledge"

var _restoring: bool = false
var _saved_position: Vector2 = Vector2.ZERO

func _ready() -> void:
	transition.room_entered.connect(_room_entered)
	player.get_node("Health").died.connect(clear_checkpoint)
	session.merchant.state_changed.connect(_merchant_changed)
	var timer := Timer.new()
	timer.wait_time = 5.0
	timer.autostart = true
	timer.timeout.connect(save_checkpoint)
	add_child(timer)

func has_checkpoint() -> bool:
	var config := ConfigFile.new()
	return config.load(SAVE_PATH) == OK and _valid_checkpoint(config)

func saved_character() -> StringName:
	var config := ConfigFile.new()
	if config.load(SAVE_PATH) != OK or not _valid_checkpoint(config):
		return &""
	return &"Nerd"

func start_new_run() -> bool:
	if not transition.can_start_run():
		return false
	clear_checkpoint()
	player.get_node("ConsumableEffects").restore_state({})
	# An empty state resets the run economy before the first floor exists.
	session.merchant.restore_state({})
	return transition.start_run()

func continue_run() -> bool:
	if not transition.can_start_run():
		return false
	var config := ConfigFile.new()
	if config.load(SAVE_PATH) != OK or not _valid_checkpoint(config):
		return false
	var state: Dictionary = _migrated_state(config)
	var layout: Dictionary = state["layout"]
	$"../CharacterSelection".select_character(StringName(state.get("character", "Nerd")))
	session.room_number = int(state["room_number"]) - 1
	session.completed_rooms = int(state.get("completed_rooms", 0))
	session.score = int(state.get("score", 0))
	session.stats.get_node("ScoreLabel").text = "Pontos: %d" % session.score
	session.resume_cleared = bool(state.get("room_cleared", false))
	session.resume_sector_remaining = state.get("sector_remaining", [])
	session.resume_sector_totals = state.get("sector_totals", [])
	session.resume_total_remaining = int(state.get("remaining_enemies", -1))
	session.resume_unlocked_exits = state.get("unlocked_exits", [])
	transition.restore_slices(state.get("slices", []))
	session.resume_offer_ids = state.get("offer_ids", [])
	# Restored before the floor exists so begin_room keeps the saved merchant instead of rerolling.
	session.merchant.restore_state(state.get("merchant", {}))
	_restore_upgrades(state.get("upgrades", []))
	var health: Node = player.get_node("Health")
	health.maximum = float(state.get("health_maximum", health.maximum))
	health.current = clampf(float(state.get("health_current", health.current)), 1.0, health.maximum)
	health.changed.emit(health.current, health.maximum)
	var stamina: Node = player.get_node("Stamina")
	stamina.maximum = float(state.get("stamina_maximum", stamina.maximum))
	stamina.current = clampf(float(state.get("stamina_current", stamina.current)), 0.0, stamina.maximum)
	stamina.changed.emit(stamina.current, stamina.maximum)
	player.get_node("ConsumableEffects").restore_state(state.get("consumable_effects", {}))
	knowledge.restore(int(state.get("knowledge_stacks", 0)), float(state.get("knowledge_progress", 0.0)))
	_saved_position = state.get("position", Vector2.ZERO)
	# Place the player before the floor is built so encounter spacing uses the saved spot.
	player.global_position = _saved_position
	player.reset_physics_interpolation()
	_restoring = true
	if not transition.start_run(layout, state["room_origin"], state.get("planning", {})):
		_restoring = false
		return false
	return true

func save_checkpoint() -> void:
	if session.ended or not transition._run_started or transition._transitioning or not is_instance_valid(transition.active_room):
		return
	if transition.current_layout.is_empty():
		return
	var upgrade_levels: Array[Dictionary] = []
	for resource: Resource in upgrades.equipped_rewards():
		var reward := resource as Reward
		if reward != null:
			upgrade_levels.append({"id": String(reward.reward_id), "level": upgrades.level_of(reward.reward_id)})
	var health: Node = player.get_node("Health")
	var stamina: Node = player.get_node("Stamina")
	var sector_totals: Array[int] = []
	for index in range(transition.active_room.sector_count()):
		var progress: Vector2i = spawner.sector_progress(index)
		sector_totals.append(progress.y)
	var state := {
		"character": String($"../CharacterSelection".character_id),
		"layout_text": transition.layout_text(),
		"room_origin": transition.active_room.position,
		"room_number": session.room_number,
		"completed_rooms": session.completed_rooms,
		"score": session.score,
		"room_cleared": session.room_cleared,
		"sector_remaining": spawner.sector_remaining(),
		"sector_totals": sector_totals,
		"unlocked_exits": session.unlocked_exits.duplicate(),
		"merchant": session.merchant.save_state(),
		"slices": transition.slice_records(),
		"planning": transition.planning_record(),
		"position": player.global_position,
		"health_maximum": health.maximum,
		"health_current": health.current,
		"stamina_maximum": stamina.maximum,
		"stamina_current": stamina.current,
		"consumable_effects": player.get_node("ConsumableEffects").save_state(),
		"knowledge_stacks": knowledge.stacks,
		"knowledge_progress": knowledge.progress,
		"upgrades": upgrade_levels,
		"offer_ids": rewards.offered_ids(transition.active_room),
	}
	var config := ConfigFile.new()
	config.set_value("run", "version", SAVE_VERSION)
	config.set_value("run", "state", state)
	var error: Error = config.save(SAVE_PATH)
	if error != OK:
		push_warning("RunCheckpoint: could not save run: %s" % error_string(error))

func clear_checkpoint() -> void:
	if FileAccess.file_exists(SAVE_PATH):
		var error: Error = DirAccess.remove_absolute(ProjectSettings.globalize_path(SAVE_PATH))
		if error != OK:
			push_warning("RunCheckpoint: could not remove save: %s" % error_string(error))

func _room_entered(_room: Node2D) -> void:
	if _restoring:
		player.global_position = _saved_position
		player.reset_physics_interpolation()
		_restoring = false
	save_checkpoint.call_deferred()

func _merchant_changed() -> void:
	save_checkpoint.call_deferred()

func _restore_upgrades(saved_upgrades: Array) -> void:
	# Upgrades come from room exits or from the merchant.
	var pool: Array[Resource] = rewards.reward_pool.duplicate()
	pool.append_array(session.merchant.sold_rewards())
	for entry: Dictionary in saved_upgrades:
		var id := StringName(entry.get("id", ""))
		var level := clampi(int(entry.get("level", 0)), 0, 99)
		for resource: Resource in pool:
			var reward := resource as Reward
			if reward != null and reward.reward_id == id:
				for _index in range(level):
					if not upgrades.grant_upgrade(reward):
						break
				break

## Returns the saved state in the current schema.
func _migrated_state(config: ConfigFile) -> Dictionary:
	var state: Dictionary = config.get_value("run", "state", {})
	var version := int(config.get_value("run", "version", -1))
	if state.get("layout_text") is String:
		state = state.duplicate()
		state["layout"] = str_to_var(state["layout_text"])
		state.erase("layout_text")
	if version < SAVE_VERSION and state.get("layout") is Dictionary:
		var layout: Dictionary = state["layout"]
		if layout.get("_floor_cells") is Dictionary and layout.get("rows") is Array:
			state = state.duplicate()
			layout = layout.duplicate()
			# Old saves may have included passage cuts in the cached cell set, but not in the rows.
			var floor_cells: Dictionary = layout["_floor_cells"].duplicate()
			var rows: Array = layout["rows"]
			for cell: Vector2i in floor_cells.keys():
				if cell.y < 0 or cell.y >= rows.size() or not rows[cell.y] is String \
						or cell.x < 0 or cell.x >= rows[cell.y].length() or rows[cell.y][cell.x] != "1":
					floor_cells.erase(cell)
			layout["_floor_cells"] = floor_cells
			state["layout"] = layout
	if version == LEGACY_SAVE_VERSION:
		state = state.duplicate()
		# Version 1 floors sat at the origin, so saved world positions still match.
		state["room_origin"] = Vector2.ZERO
		if bool(state.get("room_cleared", false)):
			state.erase("remaining_enemies")
	return state

func _valid_checkpoint(config: ConfigFile) -> bool:
	var version := int(config.get_value("run", "version", -1))
	if version not in [SAVE_VERSION, TEXT_LAYOUT_VERSION, DICTIONARY_LAYOUT_VERSION, LEGACY_SAVE_VERSION]:
		return false
	if not config.get_value("run", "state", {}) is Dictionary:
		return false
	var state: Dictionary = _migrated_state(config)
	var layout: Variant = state.get("layout", {})
	var planning: Variant = state.get("planning", {})
	return layout is Dictionary and layout.has("_walkable_cells") and layout.has("_floor_cells") and layout.has("rows") \
		and planning is Dictionary and planning.get("reserved", {}) is Dictionary and planning.get("seam", []) is Array \
		and state.get("room_origin") is Vector2 and int(state.get("room_number", 0)) > 0

func _notification(what: int) -> void:
	if what == NOTIFICATION_APPLICATION_PAUSED or what == NOTIFICATION_APPLICATION_FOCUS_OUT:
		if is_node_ready():
			save_checkpoint()
