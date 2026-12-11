extends Node
## Owns temporary effects from consumables carried by the player.

signal state_changed

@onready var _health: Node = get_parent().get_node("Health")

var _potion_times: Array[float] = []
var _tesseract_time: float = 0.0
var _potion_heal: float = 20.0
var _potion_duration: float = 10.0


func use_potion(heal_amount: float, duration: float) -> void:
	_potion_heal = heal_amount
	_potion_duration = duration
	_potion_times.append(duration)
	state_changed.emit()


func use_tesseract(duration: float) -> void:
	_tesseract_time = maxf(_tesseract_time, duration)
	_health.set_damage_blocked(self, true)
	state_changed.emit()


func save_state() -> Dictionary:
	return {"potion_times": _potion_times.duplicate(), "potion_heal": _potion_heal,
		"potion_duration": _potion_duration, "tesseract_time": _tesseract_time}


func restore_state(data: Dictionary) -> void:
	_potion_times.clear()
	var saved: Variant = data.get("potion_times", [])
	if saved is Array:
		for value: Variant in saved:
			var remaining := maxf(0.0, float(value))
			if remaining > 0.0:
				_potion_times.append(remaining)
	_potion_heal = maxf(0.0, float(data.get("potion_heal", 20.0)))
	_potion_duration = maxf(0.01, float(data.get("potion_duration", 10.0)))
	_tesseract_time = maxf(0.0, float(data.get("tesseract_time", 0.0)))
	_health.set_damage_blocked(self, _tesseract_time > 0.0)
	state_changed.emit()


func _physics_process(delta: float) -> void:
	if _health.dead:
		if not _potion_times.is_empty() or _tesseract_time > 0.0:
			clear()
		return
	for index in range(_potion_times.size() - 1, -1, -1):
		var elapsed := minf(delta, _potion_times[index])
		if _health.current < _health.maximum:
			_health.heal(_potion_heal * elapsed / _potion_duration)
		_potion_times[index] -= elapsed
		if _potion_times[index] <= 0.0:
			_potion_times.remove_at(index)
			state_changed.emit()
	if _tesseract_time > 0.0:
		_tesseract_time = maxf(0.0, _tesseract_time - delta)
		if _tesseract_time == 0.0:
			_health.set_damage_blocked(self, false)
			state_changed.emit()


func clear() -> void:
	_potion_times.clear()
	_tesseract_time = 0.0
	if is_instance_valid(_health):
		_health.set_damage_blocked(self, false)
	state_changed.emit()


func _exit_tree() -> void:
	clear()
