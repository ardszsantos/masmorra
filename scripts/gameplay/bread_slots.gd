extends RefCounted
## Two carried consumables, with legacy bread saves supported.

const CAPACITY := 2

const BREAD := &"bread"
const POTION := &"health_potion"
const TESSERACT := &"tesseract"
const VALID_ITEMS: Array[StringName] = [BREAD, POTION, TESSERACT]

var _items: Array[StringName] = []


func _init() -> void:
	_items.resize(CAPACITY)
	_items.fill(&"")


func has_space() -> bool:
	return _items.has(&"")


func is_filled(slot: int) -> bool:
	return item_at(slot) != &""


func item_at(slot: int) -> StringName:
	return _items[slot] if slot >= 0 and slot < CAPACITY else &""


## Puts an item in the first free slot.
func store(item: StringName = BREAD) -> bool:
	var slot := _items.find(&"")
	if slot < 0 or not VALID_ITEMS.has(item):
		return false
	_items[slot] = item
	return true


## Empties a slot; the other slots keep their position.
func take(slot: int) -> bool:
	if not is_filled(slot):
		return false
	_items[slot] = &""
	return true


func to_save() -> Array[bool]:
	var filled: Array[bool] = []
	for item: StringName in _items:
		filled.append(item == BREAD)
	return filled


func items_to_save() -> Array[String]:
	var saved: Array[String] = []
	for item: StringName in _items:
		saved.append(String(item))
	return saved


## Missing or malformed data, as in older checkpoints, leaves the slots empty.
func restore(data: Variant) -> void:
	_items.fill(&"")
	if not data is Array:
		return
	var saved: Array = data
	for slot in range(mini(saved.size(), CAPACITY)):
		_items[slot] = BREAD if saved[slot] is bool and saved[slot] else &""


func restore_items(data: Variant) -> void:
	_items.fill(&"")
	if not data is Array:
		return
	var saved: Array = data
	for slot in range(mini(saved.size(), CAPACITY)):
		var item := StringName(str(saved[slot]))
		if VALID_ITEMS.has(item):
			_items[slot] = item
