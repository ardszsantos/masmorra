extends RefCounted
## File adapter. Geometry, compatibility, and assembly belong to the shared contract.
const Rules = preload("res://scripts/gameplay/piece_rules.gd")

var pieces: Array = []
var last_error := ""
var rng := RandomNumberGenerator.new()
var _library: Dictionary = {}
var _slice_pieces: Array = []
var _slice_pieces_library: Dictionary = {}
const PAIR_CACHE_LIMIT := 32
var _pair_cache: Dictionary = {}
var available_libraries: Dictionary = {}
var enabled_libraries: Array[String] = []


func _init() -> void:
	rng.randomize()


func load_text(text: String) -> bool:
	var parsed := JSON.new()
	if parsed.parse(text) != OK:
		last_error = "JSON inválido: linha %d." % parsed.get_error_line()
		return false
	var decoded := Rules.read_document(parsed.data, true)
	if decoded.has("error"):
		last_error = decoded.error
		return false
	var prepared := Rules.prepare_library(decoded.pieces)
	if not prepared.error.is_empty():
		var title: String = decoded.pieces[prepared.index].name if prepared.index >= 0 else "Biblioteca"
		last_error = "%s: %s" % [title, prepared.error]
		return false
	_library = prepared
	pieces = prepared.pieces
	last_error = ""
	return true


func load_file(path: String) -> bool:
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		last_error = "Não foi possível abrir %s: %s" % [path, error_string(FileAccess.get_open_error())]
		return false
	if file.get_length() > 32 * 1024 * 1024:
		last_error = "Biblioteca maior que 32 MB."
		return false
	return load_text(file.get_as_text())


func load_folder(path: String) -> bool:
	var files := DirAccess.get_files_at(path)
	if DirAccess.get_open_error() != OK:
		last_error = "Pasta de peças não encontrada: " + path
		return false
	available_libraries.clear()
	enabled_libraries.clear()
	var problems: Array[String] = []
	for file_name: String in files:
		# Incomplete projects and legacy files never enter the game's selection.
		if not file_name.to_lower().ends_with(".piece_library.json"):
			continue
		var library = get_script().new()
		if library.load_file(path.path_join(file_name)):
			available_libraries[file_name] = library._library
			enabled_libraries.append(file_name)
		else:
			problems.append("%s: %s" % [file_name, library.last_error])
	if enabled_libraries.is_empty():
		problems.append("Exporte uma biblioteca v2 pelo Room Builder para " + path)
		last_error = "\n".join(problems)
		return false
	_rebuild_selection()
	last_error = "\n".join(problems)
	return true


func set_library_enabled(file_name: String, enabled: bool) -> bool:
	if not available_libraries.has(file_name):
		return false
	if enabled_libraries.has(file_name) == enabled:
		return true
	if enabled:
		enabled_libraries.append(file_name)
	else:
		enabled_libraries.erase(file_name)
	_rebuild_selection()
	return true


func set_all_libraries_enabled(enabled: bool) -> void:
	enabled_libraries.clear()
	if enabled:
		for file_name: String in available_libraries:
			enabled_libraries.append(file_name)
	_rebuild_selection()


func _rebuild_selection() -> void:
	var pooled: Array = []
	var seeds: Array = []
	for file_name: String in available_libraries:
		if enabled_libraries.has(file_name):
			pooled.append_array(available_libraries[file_name].pieces)
			seeds.append_array(available_libraries[file_name].seeds)
	pieces = pooled
	_library = {"pieces": pooled, "seeds": seeds}


## target_pieces <= 0 keeps the shared default piece range.
func assemble(target_pieces: int = 0) -> Dictionary:
	return Rules.assemble(_library, rng, target_pieces)


## The enabled library. Selection changes replace this dictionary instead of editing it, so a
## worker thread may read a snapshot while the main thread keeps running.
func library_snapshot() -> Dictionary:
	return _library


## Pieces a future floor may start with: every seed's first piece, once each, in pool order.
func slice_pieces() -> Array:
	if is_same(_slice_pieces_library, _library):
		return _slice_pieces
	_slice_pieces = []
	_pair_cache.clear()
	for seed_pair: Dictionary in _library.get("seeds", []):
		var piece: Dictionary = seed_pair.placed[0].piece
		var known := false
		for other: Dictionary in _slice_pieces:
			if is_same(other, piece):
				known = true
				break
		if not known:
			_slice_pieces.append(piece)
	_slice_pieces_library = _library
	return _slice_pieces


## Cache only the two-piece prefix, never an unchosen floor or a room-specific fit.
func reserve_continuation(plan: Dictionary, index: int, cells: Dictionary, reserved: Dictionary) -> bool:
	var first := {"piece": plan.piece, "offset": Vector2i.ZERO}
	var arrival := [[0, plan.side]]
	for socket: Dictionary in Rules.open_ports([first], arrival):
		for candidate in range(pieces.size()):
			var next := Rules.attach([first], socket, pieces[candidate], Rules.growth_bounds(4))
			if next.is_empty():
				continue
			var offset := Vector2i(plan.offset) + Vector2i(next.placement.offset)
			if Rules._covers_occupied(pieces[candidate], offset, cells) or Rules._covers_occupied(pieces[candidate], offset, reserved):
				continue
			var key := Vector3i(index, candidate, Rules.SIDES.keys().find(socket.side) * 4 + Rules.SIDES.keys().find(plan.side))
			if not _pair_cache.has(key):
				if _pair_cache.size() >= PAIR_CACHE_LIMIT:
					_pair_cache.erase(_pair_cache.keys()[0])
				var pair := Rules.merge([first, next.placement], [next.join], null, plan.entry)
				_pair_cache[key] = {} if pair.is_empty() else {"rows": pair.rows, "shift": pair._shift,
					"walkable": pair._walkable_cells, "enemy_spawns": pair.enemy_spawns}
			var prefix: Dictionary = _pair_cache[key]
			if not prefix.is_empty() and Rules.extend_preview(plan, prefix, cells, reserved):
				plan.continuation = next
				# Shared, read-only: the destination's least geometry, in prefix cells.
				plan.prefix = prefix
				return true
	return false


## First piece of a future floor; see Rules.start_slice.
func start_slice() -> Dictionary:
	return Rules.start_slice(_library, rng)


func assemble_from_slice(slice: Dictionary, target_pieces: int = 0) -> Dictionary:
	return Rules.assemble_from_slice(_library, rng, slice, target_pieces)


## Saveable form of a slice: [piece id, index in the enabled pool, entry x, entry y].
## Ids repeat across libraries, so the index identifies the piece and the id confirms it.
func slice_record(slice: Dictionary) -> Array:
	if slice.is_empty():
		return []
	for index in range(pieces.size()):
		if is_same(pieces[index], slice.piece):
			return [String(slice.piece.id), index, slice.entry.x, slice.entry.y]
	return []


## Rebuilds a saved slice; empty when its piece is no longer enabled. Accepts [id, x, y] records too.
func restore_slice(record: Array) -> Dictionary:
	if record.size() == 4:
		var index := int(record[1])
		var entry := Vector2i(int(record[2]), int(record[3]))
		if index >= 0 and index < pieces.size() and String(pieces[index].id) == String(record[0]) \
				and pieces[index]._walkable_cells.has(entry):
			return {"piece": pieces[index], "entry": entry}
	elif record.size() == 3:
		var entry := Vector2i(int(record[1]), int(record[2]))
		for piece: Dictionary in pieces:
			if String(piece.id) == String(record[0]) and piece._walkable_cells.has(entry):
				return {"piece": piece, "entry": entry}
	return {}
