extends SceneTree
const Rules = preload("res://piece_rules.gd")
const Deck = preload("res://deck.gd")
var failures := 0

func _init() -> void:
	run.call_deferred()

func check(ok: bool, message: String) -> void:
	if not ok:
		failures += 1
		push_error(message)

func rectangle(width: int = 47, height: int = 37) -> Dictionary:
	var piece := Deck.new_room("Fixture", width, height)
	Deck.rectangle(piece)
	return piece

func run() -> void:
	var piece := rectangle()
	var analyzed := Rules.analyze(piece)
	check(analyzed.error.is_empty() and analyzed._ports.size() == 4, "A rectangle automatically supplies four visible openings")
	check(not piece.has("entry") and not piece.has("connectors"), "Pieces have geometry only")
	var empty := Deck.new_room("Unfinished")
	check(not Rules.read_document(Rules.document([empty])).has("error"), "Unfinished projects can be saved and reopened")
	check(Rules.read_document(Rules.document([empty]), true).has("error"), "The game rejects draft documents")
	check(not Rules.prepare_library([empty]).error.is_empty(), "Empty geometry cannot be exported")
	check(Rules.read_document({"format": Rules.FORMAT, "version": 1, "rooms": []}).has("error"), "Old libraries are rejected explicitly")
	var incompatible_version := Rules.document([piece], true)
	incompatible_version.rules_version = 999
	check(Rules.read_document(incompatible_version, true).has("error"), "Different geometry contracts cannot silently load")
	var fractional := piece.duplicate(true)
	fractional.width = 47.5
	check(not Rules.shape_error(fractional).is_empty(), "Fractional dimensions are invalid")
	check(not Rules.prepare_library([piece, piece]).error.is_empty(), "Duplicate identities are invalid")
	var big := rectangle(99, 81)
	check(not Rules.prepare_library([big]).error.is_empty(), "Full-room dimensions cannot masquerade as a fitting piece")
	var individually_fits := rectangle(60, 50)
	check(Rules.analyze(individually_fits).error.is_empty(), "Large piece has valid local geometry")
	check(not Rules.prepare_library([individually_fits]).error.is_empty(), "Export requires a real fitting pair, not merely valid connectors")
	var small_partner := rectangle(25, 25)
	check(Rules.prepare_library([individually_fits, small_partner]).error.is_empty(), "A complementary smaller partner makes the library usable")
	var narrow := rectangle()
	for y in range(1, 36):
		if y != 18:
			Deck.set_tile(narrow, Vector2i(23, y), 2)
	var narrow_info := Rules.analyze(narrow)
	check(not narrow_info.error.is_empty(), "A one-tile choke point is rejected without requiring entry markers")
	check(not narrow_info._problem_cells.is_empty(), "A rejected narrow passage marks the exact tiles to widen")
	var blocked := rectangle()
	for x in range(1, 46):
		Deck.set_tile(blocked, Vector2i(x, 1), 2)
	var blocked_info := Rules.analyze(blocked)
	check(not blocked_info._ports.has("top") and not blocked_info._hints.top.missing.is_empty(), "Blocked edges show repair cells instead of a false opening")
	var tiny := rectangle(9, 9)
	check(not Rules.prepare_library([tiny]).error.is_empty(), "Pieces too small for the shared connection width cannot export")
	var padded := Deck.new_room("Margin", 65, 55)
	for y in range(piece.height):
		for x in range(piece.width):
			Deck.set_tile(padded, Vector2i(x + 7, y + 8), int(piece.rows[y][x]))
	var padded_info := Rules.analyze(padded)
	check(padded_info.width == 47 and padded_info.height == 37 and padded_info._origin == Vector2i(7, 8), "Blank canvas margins do not affect fitting or overlay coordinates")
	var bare := Deck.new_room("Bare", 20, 20)
	for y in range(20):
		bare.rows[y] = "1".repeat(20)
	check(Rules.analyze(bare)._ports.size() == 4, "Floor painted to the canvas edge receives an automatic external border")
	var library := Rules.prepare_library([piece, small_partner])
	check(library.error.is_empty(), "A geometry-only library must prepare")
	if not library.error.is_empty():
		quit(1)
		return
	var rng := RandomNumberGenerator.new()
	rng.seed = 701
	var fallback := Rules.assemble({"pieces": [], "seeds": library.seeds}, rng)
	check(not fallback.is_empty() and fallback.piece_count == 2, "The approved pair remains available when no random expansion is possible")
	var combinations := {}
	for attempt in range(60):
		var layout := Rules.assemble(library, rng)
		check(not layout.is_empty(), "Accepted libraries must always assemble")
		if layout.is_empty():
			continue
		combinations[str(layout.rows)] = true
		check(layout.piece_count >= 2 and layout.piece_count <= 4, "Assembly produces 2–4 sectors")
		check(layout.width <= 99 and layout.height <= 81, "Assembly respects the total bounds")
		check(layout.exits.size() == 1, "The game creates one final exit")
		check(Rules.connected(layout._walkable_cells, layout._spawn_cell).size() == layout._walkable_cells.size(), "Every playable area is connected")
		check(Rules.has_encounter_space(layout._walkable_cells, layout._spawn_cell, Vector2i(layout.exits[0][0], layout.exits[0][1])), "Every assembly has enemy placement space")
	check(combinations.size() > 1, "Random assembly actually produces layout variety")
	# Wall geometry may only be cut on the outer edge at an approved join.
	var obstacle := rectangle()
	for y in range(14, 19):
		for x in range(18, 22):
			Deck.set_tile(obstacle, Vector2i(x, y), 2)
	var obstacle_library := Rules.prepare_library([obstacle])
	check(obstacle_library.error.is_empty(), "Interior obstacles can be authored")
	if obstacle_library.error.is_empty():
		var seed: Dictionary = obstacle_library.seeds[0]
		var area := Rect2i(Vector2i.ZERO, Vector2i(seed.placed[0].piece.width, seed.placed[0].piece.height))
		for placement: Dictionary in seed.placed:
			area = area.merge(Rect2i(placement.offset, Vector2i(placement.piece.width, placement.piece.height)))
		var shift := Vector2i.ONE - area.position
		for placement: Dictionary in seed.placed:
			for y in range(1, placement.piece.height - 1):
				for x in range(1, placement.piece.width - 1):
					var tile: String = placement.piece.rows[y][x]
					var cell := Vector2i(x, y) + Vector2i(placement.offset) + shift
					if tile != "0":
						check(seed.layout.rows[cell.y][cell.x] == tile, "Assembly preserves interior floor and obstacles")
	print("Piece contract tests: %d failures" % failures)
	quit(1 if failures else 0)
