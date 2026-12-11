extends RefCounted
## Contract shared by the editor and game. Source: RoomBuilder/app/piece_rules.gd.
## Changes are published to both projects by tools/publish_to_game.ps1.

const FORMAT := "masmorra.piece_library"
const DRAFT_FORMAT := "masmorra.piece_project"
const VERSION := 2
const RULES_VERSION := 1
const MAX_SIZE := 129
const MAX_PIECES := 500
const DEFAULT_SIZE := Vector2i(47, 37)
const BOUNDS := Vector2i(99, 81)
const CONNECTION_WIDTH := 13
const MAX_ASSEMBLY_PIECES := 2
## Retry budgets per added piece when a target is requested. They bound random retries only:
## when port growth exhausts them, a carved linked module is used instead of stopping.
const MAX_GROWTH_ATTACH_CHECKS := 4096
const MAX_GROWTH_MERGES := 8
const MAX_FALLBACK_MERGES := 6
## Repair passes for 3 × 3 pockets created beside carved passages.
const MAX_REPAIR_PASSES := 32
## Empty tiles between the current extent and a linked module, so their walls never touch.
const MODULE_GAP := 2
const TILE_SIZE := 32
const PLAYER_DISTANCE := 140.0
const DOOR_DISTANCE := 96.0
const SIDES := {"top": Vector2i.UP, "right": Vector2i.RIGHT,
	"bottom": Vector2i.DOWN, "left": Vector2i.LEFT}
const OPPOSITE := {"top": "bottom", "right": "left", "bottom": "top", "left": "right"}
const LABELS := {"top": "Cima", "right": "Direita", "bottom": "Baixo", "left": "Esquerda"}
const DIRECTIONS := [Vector2i.UP, Vector2i.RIGHT, Vector2i.DOWN, Vector2i.LEFT]
## "No cell" marker for optional cell arguments; piece cells are never negative.
const NO_CELL := Vector2i(-1, -1)


static func integer(value: Variant) -> bool:
	return (value is int or value is float) and is_finite(float(value)) and float(value) == floor(float(value))


static func shape_error(raw: Variant) -> String:
	if not raw is Dictionary or not raw.get("id") is String or raw.id.is_empty():
		return "A peça precisa de um identificador."
	if not raw.get("name") is String or raw.name.length() > 120:
		return "O nome deve ter até 120 caracteres."
	for field in ["width", "height"]:
		if not integer(raw.get(field)) or raw[field] < 5 or raw[field] > MAX_SIZE:
			return "Use uma grade entre 5 e %d tiles por lado." % MAX_SIZE
	if not raw.get("rows") is Array or raw.rows.size() != raw.height:
		return "Grade incompleta."
	for row: Variant in raw.rows:
		if not row is String or row.length() != raw.width:
			return "Linha da grade com tamanho incorreto."
		if not row.replace("0", "").replace("1", "").replace("2", "").is_empty():
			return "Use apenas vazio, chão e parede."
	for field: String in ["entry"]:
		if raw.has(field) and not valid_marker(raw[field], raw):
			return "O ponto de entrada precisa estar em um tile de chão."
	for field: String in ["exits", "enemy_spawns"]:
		if raw.has(field):
			if not raw[field] is Array:
				return "Pontos manuais inválidos."
			for point: Variant in raw[field]:
				if not valid_marker(point, raw):
					return "Saídas e spawns precisam estar em tiles de chão."
	return ""


static func valid_marker(point: Variant, piece: Dictionary) -> bool:
	if not point is Array or point.size() != 2 or not integer(point[0]) or not integer(point[1]): return false
	var x := int(point[0]); var y := int(point[1])
	if x < 0 or y < 0 or x >= piece.width or y >= piece.height or piece.rows[y][x] != "1": return false
	for dy in range(-1, 2):
		for dx in range(-1, 2):
			var nx := x + dx; var ny := y + dy
			if nx < 0 or ny < 0 or nx >= piece.width or ny >= piece.height or piece.rows[ny][nx] != "1": return false
	return true


static func document(pieces: Array, playable: bool = false) -> Dictionary:
	var clean: Array = []
	for piece: Dictionary in pieces:
		var saved := {"id": piece.id, "name": piece.name, "width": piece.width,
			"height": piece.height, "rows": piece.rows.duplicate()}
		for field: String in ["entry", "exits", "enemy_spawns"]:
			if piece.has(field): saved[field] = piece[field].duplicate(true)
		clean.append(saved)
	return {"format": FORMAT if playable else DRAFT_FORMAT, "version": VERSION,
		"rules_version": RULES_VERSION, "pieces": clean}


static func read_document(data: Variant, game_only: bool = false) -> Dictionary:
	if not data is Dictionary:
		return {"error": "Arquivo de peças inválido."}
	var formats := [FORMAT] if game_only else [FORMAT, DRAFT_FORMAT]
	if not formats.has(data.get("format")) or data.get("version") != VERSION or data.get("rules_version") != RULES_VERSION:
		return {"error": "Use o novo formato de peças v2. Projetos antigos não são compatíveis."}
	if not data.get("pieces") is Array or data.pieces.size() > MAX_PIECES:
		return {"error": "O arquivo deve conter até %d peças." % MAX_PIECES}
	var ids := {}
	for index in range(data.pieces.size()):
		var piece: Variant = data.pieces[index]
		var problem := shape_error(piece)
		if not problem.is_empty():
			return {"error": "Peça %d: %s" % [index + 1, problem]}
		if ids.has(piece.id):
			return {"error": "Há identificadores de peça repetidos."}
		ids[piece.id] = true
	return {"pieces": document(data.pieces).pieces}


static func connected(cells: Dictionary, start: Vector2i) -> Dictionary:
	if not cells.has(start):
		return {}
	var reached := {start: true}
	var queue: Array[Vector2i] = [start]
	var cursor := 0
	while cursor < queue.size():
		var cell := queue[cursor]
		cursor += 1
		for direction: Vector2i in DIRECTIONS:
			var next := cell + direction
			if cells.has(next) and not reached.has(next):
				reached[next] = true
				queue.append(next)
	return reached


static func spacious_cells(floor_cells: Dictionary) -> Dictionary:
	var result := {}
	for cell: Vector2i in floor_cells:
		var clear := true
		for dy in range(-1, 2):
			for dx in range(-1, 2):
				if not floor_cells.has(cell + Vector2i(dx, dy)):
					clear = false
		if clear:
			result[cell] = true
	return result


static func passage_repair_cells(floor_cells: Dictionary, spacious: Dictionary) -> Dictionary:
	var components: Array[Dictionary] = []
	var remaining := spacious.duplicate()
	while not remaining.is_empty():
		var component := connected(remaining, remaining.keys()[0])
		components.append(component)
		for cell: Vector2i in component:
			remaining.erase(cell)
	if components.size() < 2:
		return {}
	var goals: Dictionary = components[0]
	var queue: Array[Vector2i] = []
	var parents := {}
	for cell: Vector2i in goals:
		queue.append(cell)
		parents[cell] = cell
	var destination := Vector2i(-1, -1)
	var cursor := 0
	while cursor < queue.size() and destination.x < 0:
		var cell := queue[cursor]
		cursor += 1
		for direction: Vector2i in DIRECTIONS:
			var next := cell + direction
			if not floor_cells.has(next) or parents.has(next):
				continue
			parents[next] = cell
			if spacious.has(next) and not goals.has(next):
				destination = next
				break
			queue.append(next)
	if destination.x < 0:
		return {}
	var repair := {}
	var step := destination
	while not goals.has(step):
		if not spacious.has(step):
			for dy in range(-1, 2):
				for dx in range(-1, 2):
					var candidate := step + Vector2i(dx, dy)
					if not floor_cells.has(candidate):
						repair[candidate] = true
		step = parents[step]
	return repair
 

## Derived geometry only: authored rows stay untouched. Rooms that already satisfy the 3 × 3
## walkable rule are returned as-is; otherwise every floor tile outside a 3 × 3 area is widened
## to its 3 × 3 neighborhood so thin or bent strokes become continuous, walkable passages.
static func normalized_floor(floor_cells: Dictionary) -> Dictionary:
	if connected(floor_cells, floor_cells.keys()[0]).size() != floor_cells.size():
		return floor_cells
	var spacious := spacious_cells(floor_cells)
	if not spacious.is_empty() and connected(spacious, spacious.keys()[0]).size() == spacious.size():
		return floor_cells
	var covered := {}
	for cell: Vector2i in spacious:
		for dy in range(-1, 2):
			for dx in range(-1, 2):
				covered[cell + Vector2i(dx, dy)] = true
	var widened := floor_cells.duplicate()
	for cell: Vector2i in floor_cells:
		if covered.has(cell):
			continue
		for dy in range(-1, 2):
			for dx in range(-1, 2):
				widened[cell + Vector2i(dx, dy)] = true
	return widened


static func analyze(raw: Dictionary) -> Dictionary:
	var problem := shape_error(raw)
	if not problem.is_empty():
		return {"error": problem}
	# Empty margins take no assembly space. The floor always gets a border.
	var occupied := Rect2i()
	var has_tiles := false
	var source_floor := {}
	for y in range(int(raw.height)):
		for x in range(int(raw.width)):
			var cell := Vector2i(x, y)
			if raw.rows[y][x] != "0":
				var cell_rect := Rect2i(cell, Vector2i.ONE)
				occupied = occupied.merge(cell_rect) if has_tiles else cell_rect
				has_tiles = true
			if raw.rows[y][x] == "1":
				source_floor[cell] = true
	if source_floor.is_empty():
		return {"error": "Pinte chão ou use Criar base retangular.", "_ports": {}, "_hints": {}}
	source_floor = normalized_floor(source_floor)
	for cell: Vector2i in source_floor:
		occupied = occupied.merge(Rect2i(cell - Vector2i.ONE, Vector2i(3, 3)))
	var rows: Array = []
	var floor_cells := {}
	var solid_cells: Array[Vector2i] = []
	for y in range(occupied.size.y):
		var row := ""
		for x in range(occupied.size.x):
			var source := Vector2i(x, y) + occupied.position
			var tile := "0"
			if source_floor.has(source):
				tile = "1"
			elif source.x >= 0 and source.y >= 0 and source.x < raw.width and source.y < raw.height:
				tile = raw.rows[source.y][source.x]
			row += tile
			if tile != "0":
				solid_cells.append(Vector2i(x, y))
			if tile == "1":
				floor_cells[Vector2i(x, y)] = true
		rows.append(row)
	var solid_lookup := {}
	for cell: Vector2i in solid_cells:
		solid_lookup[cell] = true
	for cell: Vector2i in floor_cells:
		for dy in range(-1, 2):
			for dx in range(-1, 2):
				solid_lookup[cell + Vector2i(dx, dy)] = true
	solid_cells.assign(solid_lookup.keys())
	var spacious := spacious_cells(floor_cells)
	var piece := {"id": raw.id, "name": raw.name, "width": occupied.size.x,
		"height": occupied.size.y, "rows": rows, "_origin": occupied.position,
		"_floor_cells": floor_cells, "_solid_cells": solid_cells, "_walkable_cells": spacious, "_ports": {}, "_hints": {}, "_problem_cells": {}, "error": ""}
	for field: String in ["entry", "exits", "enemy_spawns"]:
		if raw.has(field): piece[field] = raw[field].duplicate(true)
	for side: String in SIDES:
		var hint := find_port(piece, side)
		if not hint.is_empty():
			piece._hints[side] = hint
			if hint.missing.is_empty():
				piece._ports[side] = hint
		if not piece._ports.has(side):
			# Any floor tile touching an unwalled border is enough; joins widen it to a usable passage.
			var opening := find_opening(piece, side)
			if not opening.is_empty():
				piece._ports[side] = opening
				piece._hints[side] = opening
	if occupied.size.x + 2 > BOUNDS.x or occupied.size.y + 2 > BOUNDS.y:
		piece.error = "Desenho grande demais: a sala inteira deve caber em %d × %d tiles, com borda." % [BOUNDS.x, BOUNDS.y]
	elif connected(floor_cells, floor_cells.keys()[0]).size() != floor_cells.size():
		piece.error = "Há ilhas de chão. Ligue todas com passagens de pelo menos 3 tiles."
	elif spacious.is_empty():
		piece.error = "Crie uma área de chão livre de pelo menos 3 × 3 tiles."
	elif connected(spacious, spacious.keys()[0]).size() != spacious.size():
		piece._problem_cells = passage_repair_cells(floor_cells, spacious)
		piece.error = "Preencha os tiles laranja para alargar a passagem."
	elif piece._ports.is_empty():
		piece.error = "Sem abertura possível. Pinte chão nas faixas laranja junto ao contorno (13 × 3 tiles). Basta um lado utilizável."
		if piece._hints.is_empty():
			piece.error = "Sem abertura. Deixe ao menos 1 tile de chão encostado em uma borda sem parede."
	return piece


static func find_port(piece: Dictionary, side: String) -> Dictionary:
	var direction: Vector2i = SIDES[side]
	var tangent := Vector2i(-direction.y, direction.x)
	var horizontal: bool = direction.y != 0
	var length: int = piece.width if horizontal else piece.height
	var depth: int = piece.height if horizontal else piece.width
	if length < CONNECTION_WIDTH + 2 or depth < 5:
		return {}
	var half := floori(CONNECTION_WIDTH / 2.0)
	var best_score := INF
	var best := {}
	for coordinate in range(half + 1, length - half - 1):
		var edge := Vector2i(coordinate, 0) if horizontal else Vector2i(0, coordinate)
		if side == "bottom":
			edge.y = piece.height - 1
		elif side == "right":
			edge.x = piece.width - 1
		var missing: Array[Vector2i] = []
		for offset in range(-half, half + 1):
			for inset in range(1, 4):
				var cell := edge - direction * inset + tangent * offset
				if not piece._floor_cells.has(cell):
					missing.append(cell)
		var score := missing.size() * 1000.0 + absf(coordinate - (length - 1) * 0.5)
		if score < best_score:
			best_score = score
			best = {"edge": edge, "inside": edge - direction * 2, "missing": missing}
	return best


## Finds the widest unwalled border opening on one side whose straight inward line reaches walkable floor.
static func find_opening(piece: Dictionary, side: String) -> Dictionary:
	var direction: Vector2i = SIDES[side]
	var length: int = piece.width if direction.y != 0 else piece.height
	var best := {}
	var best_score := INF
	var run_start := -1
	for coordinate in range(length + 1):
		if coordinate < length and is_open_edge(piece, border_cell(piece, side, coordinate), direction):
			if run_start < 0:
				run_start = coordinate
			continue
		if run_start < 0:
			continue
		var width := mini(coordinate - run_start, CONNECTION_WIDTH)
		var first := run_start + floori((coordinate - run_start - width) / 2.0)
		run_start = -1
		var center := first + floori((width - 1) / 2.0)
		var inside := opening_inside(piece, border_cell(piece, side, center), direction)
		if inside.x < 0:
			continue
		var score := -width * 1000.0 + absf(center - (length - 1) * 0.5)
		if score >= best_score:
			continue
		best_score = score
		var edges: Array[Vector2i] = []
		for step in range(first, first + width):
			edges.append(border_cell(piece, side, step))
		best = {"edge": border_cell(piece, side, center), "inside": inside,
			"missing": [], "width": width, "edges": edges}
	return best


static func border_cell(piece: Dictionary, side: String, coordinate: int) -> Vector2i:
	match side:
		"top": return Vector2i(coordinate, 0)
		"bottom": return Vector2i(coordinate, piece.height - 1)
		"left": return Vector2i(0, coordinate)
	return Vector2i(piece.width - 1, coordinate)


static func is_open_edge(piece: Dictionary, edge: Vector2i, direction: Vector2i) -> bool:
	return piece.rows[edge.y][edge.x] == "0" and piece._floor_cells.has(edge - direction)


## Returns the first walkable cell on the straight floor line behind an opening, or (-1, -1).
static func opening_inside(piece: Dictionary, edge: Vector2i, direction: Vector2i) -> Vector2i:
	var cell := edge - direction
	while piece._floor_cells.has(cell):
		if piece._walkable_cells.has(cell):
			return cell
		cell -= direction
	return Vector2i(-1, -1)


static func join_width(first: int, second: int) -> int:
	# Narrow openings still get a corridor wide enough for the 3 × 3 walkable rule.
	var width := clampi(mini(first, second), 3, CONNECTION_WIDTH)
	return width if width % 2 == 1 else width - 1


static func open_ports(placed: Array, used: Array) -> Array:
	var result: Array = []
	for owner in range(placed.size()):
		var placement: Dictionary = placed[owner]
		for side: String in placement.piece._ports:
			if used.has([owner, side]):
				continue
			var port: Dictionary = placement.piece._ports[side]
			result.append({"side": side, "owner": owner, "edge": port.edge + placement.offset,
				"inside": port.inside + placement.offset, "width": port.get("width", CONNECTION_WIDTH)})
	return result


## bounds limits the whole assembly; reserved holds carved passage footprints that pieces must avoid;
## occupied holds single cells of a standing floor that the piece must keep clear of.
static func attach(placed: Array, socket: Dictionary, piece: Dictionary,
		bounds: Vector2i = BOUNDS, reserved: Array = [], occupied: Dictionary = {}) -> Dictionary:
	var opposite: String = OPPOSITE[socket.side]
	if not piece._ports.has(opposite):
		return {}
	var port: Dictionary = piece._ports[opposite]
	var offset: Vector2i = socket.edge + SIDES[socket.side] - port.edge
	var rectangle := Rect2i(offset, Vector2i(piece.width, piece.height))
	var area := rectangle
	for other: Dictionary in placed:
		var footprint := Rect2i(other.offset, Vector2i(other.piece.width, other.piece.height))
		if footprint.intersects(rectangle):
			return {}
		area = area.merge(footprint)
	for blocked: Rect2i in reserved:
		if blocked.intersects(rectangle):
			return {}
	if area.size.x + 2 > bounds.x or area.size.y + 2 > bounds.y:
		return {}
	if not occupied.is_empty() and _covers_occupied(piece, offset, occupied):
		return {}
	return {"placement": {"piece": piece, "offset": offset},
		"join": {"from": socket.inside, "to": port.inside + offset,
			"width": join_width(socket.get("width", CONNECTION_WIDTH), port.get("width", CONNECTION_WIDTH))},
		"used": [[socket.owner, socket.side], [placed.size(), opposite]]}


static func _covers_occupied(piece: Dictionary, offset: Vector2i, occupied: Dictionary) -> bool:
	if occupied.is_empty():
		return false
	if piece.has("_solid_cells"):
		for cell: Vector2i in piece._solid_cells:
			if occupied.has(offset + cell):
				return true
		return false
	for y in range(piece.height):
		var row: String = piece.rows[y]
		for x in range(piece.width):
			if row[x] != "0" and occupied.has(offset + Vector2i(x, y)):
				return true
	return false


## Validate the entire prefix (including generated walls and the widened join) before
## mutating the preview. Its arrival cut stays open until the old floor retires.
static func extend_preview(plan: Dictionary, prefix: Dictionary, cells: Dictionary, reserved: Dictionary) -> bool:
	var origin := Vector2i(plan.offset) - Vector2i(prefix.shift)
	var floor := {}
	var walls := {}
	for y in range(prefix.rows.size()):
		var row: String = prefix.rows[y]
		for x in range(row.length()):
			var tile := row[x]
			if tile == "0":
				continue
			var cell := origin + Vector2i(x, y)
			if reserved.has(cell):
				return false
			if cells.has(cell):
				return false
			if tile == "1":
				floor[cell] = true
			elif not plan.floor.has(cell):
				walls[cell] = true
	plan.floor.merge(floor)
	plan.walls.merge(walls)
	for cell: Vector2i in floor:
		plan.walls.erase(cell)
	return true


static func prepare_library(raw_pieces: Array) -> Dictionary:
	if raw_pieces.is_empty() or raw_pieces.size() > MAX_PIECES:
		return {"error": "Adicione de 1 a %d peças." % MAX_PIECES, "index": -1}
	var pieces: Array = []
	var ids := {}
	for index in range(raw_pieces.size()):
		var shape_problem := shape_error(raw_pieces[index])
		if not shape_problem.is_empty():
			return {"error": shape_problem, "index": index}
		var piece := analyze(raw_pieces[index])
		if not piece.error.is_empty():
			return {"error": piece.error, "index": index}
		if ids.has(piece.id):
			return {"error": "Identificador repetido.", "index": index}
		ids[piece.id] = true
		pieces.append(piece)
	# Build a concrete assembly for each piece instead of sampling random attempts.
	# Every exported piece belongs to at least one playable pair within the bounds.
	var seeds: Array = []
	for index in range(pieces.size()):
		var placed := [{"piece": pieces[index], "offset": Vector2i.ZERO}]
		var found := {}
		for socket: Dictionary in open_ports(placed, []):
			for candidate in range(pieces.size()):
				var next := attach(placed, socket, pieces[(index + candidate) % pieces.size()])
				if next.is_empty():
					continue
				var pair := [placed[0], next.placement]
				var joins := [next.join]
				var layout := merge(pair, joins)
				if not layout.is_empty():
					found = {"placed": pair, "joins": joins, "used": next.used, "layout": layout}
					break
			if not found.is_empty():
				break
		if found.is_empty():
			return {"error": "Nenhuma peça desta biblioteca encaixa aqui dentro de 99 × 81 tiles. Crie uma peça com abertura no lado oposto ou reduza o desenho.", "index": index}
		seeds.append(found)
	return {"pieces": pieces, "seeds": seeds, "error": ""}


## forced_entry, in the cells of placed[0], pins the entry and ignores authored entry markers.
static func merge(placed: Array, joins: Array, rng: RandomNumberGenerator = null,
		forced_entry: Vector2i = NO_CELL) -> Dictionary:
	var area := Rect2i(placed[0].offset, Vector2i(placed[0].piece.width, placed[0].piece.height))
	for placement: Dictionary in placed:
		area = area.merge(Rect2i(placement.offset, Vector2i(placement.piece.width, placement.piece.height)))
	# Geometry is built in placement coordinates and shifted once the final extent is known.
	var raw_floor := {}
	var raw_walls := {}
	for placement: Dictionary in placed:
		var piece: Dictionary = placement.piece
		for y in range(piece.height):
			for x in range(piece.width):
				var cell := Vector2i(x, y) + Vector2i(placement.offset)
				match piece.rows[y][x]:
					"1": raw_floor[cell] = true
					"2": raw_walls[cell] = true
	var carved := false
	for join: Dictionary in joins:
		if join.has("points"):
			carve_path(raw_floor, join.points, int(join.width))
			carved = true
			continue
		var cell: Vector2i = join.from
		var destination: Vector2i = join.to
		var direction := (destination - cell).sign()
		var tangent := Vector2i(-direction.y, direction.x)
		var half := floori(int(join.get("width", CONNECTION_WIDTH)) / 2.0)
		while true:
			for offset in range(-half, half + 1):
				raw_floor[cell + tangent * offset] = true
			if cell == destination:
				break
			cell += direction
	var raw_walkable := spacious_cells(raw_floor)
	if carved:
		raw_walkable = repair_walkable(raw_floor, raw_walkable)
	if raw_walkable.is_empty() or connected(raw_walkable, raw_walkable.keys()[0]).size() != raw_walkable.size():
		return {}
	for cell: Vector2i in raw_floor:
		for dy in range(-1, 2):
			for dx in range(-1, 2):
				var neighbor := cell + Vector2i(dx, dy)
				if not raw_floor.has(neighbor):
					raw_walls[neighbor] = true
					# Carved passages may leave the piece footprints; pieces alone never do.
					if carved:
						area = area.merge(Rect2i(neighbor, Vector2i.ONE))
	var shift := Vector2i.ONE - area.position
	var floor_cells := shifted_cells(raw_floor, shift)
	var walls := shifted_cells(raw_walls, shift)
	var walkable := shifted_cells(raw_walkable, shift)
	var starts: Array = placed[0].piece._walkable_cells.keys()
	var start_index := 0 if rng == null else rng.randi_range(0, starts.size() - 1)
	var forced := forced_entry != NO_CELL
	var spawn: Vector2i = (forced_entry if forced else starts[start_index]) + Vector2i(placed[0].offset) + shift
	var manual_entry := forced
	var manual_exits: Array = []
	var enemy_spawns: Array = []
	for placement: Dictionary in placed:
		var source: Dictionary = placement.piece
		var origin: Vector2i = source._origin
		if source.has("entry") and not manual_entry:
			var marker: Array = source.entry
			spawn = Vector2i(marker[0], marker[1]) - origin + Vector2i(placement.offset) + shift
			manual_entry = true
		for marker: Array in source.get("exits", []):
			manual_exits.append(Vector2i(marker[0], marker[1]) - origin + Vector2i(placement.offset) + shift)
		for marker: Array in source.get("enemy_spawns", []):
			enemy_spawns.append(Vector2i(marker[0], marker[1]) - origin + Vector2i(placement.offset) + shift)
	var exit_cell := farthest(walkable, spawn)
	if not manual_exits.is_empty(): exit_cell = manual_exits[0]
	if not has_encounter_space(walkable, spawn, exit_cell):
		if manual_entry or not manual_exits.is_empty(): return {}
		# The starting layout approved during export remains available during gameplay.
		spawn = starts[0] + Vector2i(placed[0].offset) + shift
		exit_cell = farthest(walkable, spawn)
		if not has_encounter_space(walkable, spawn, exit_cell):
			return {}
	var size := area.size + Vector2i(2, 2)
	var rows: Array = []
	for y in range(size.y):
		var row := ""
		for x in range(size.x):
			var cell := Vector2i(x, y)
			row += "1" if floor_cells.has(cell) else ("2" if walls.has(cell) else "0")
		rows.append(row)
	return {"id": "assembled", "name": "Combinação de %d peças" % placed.size(),
		"width": size.x, "height": size.y, "rows": rows,
		"entry": [spawn.x, spawn.y], "exits": (points_as_arrays(manual_exits) if not manual_exits.is_empty() else [[exit_cell.x, exit_cell.y]]),
		"enemy_spawns": points_as_arrays(enemy_spawns),
		"_spawn_cell": spawn, "_floor_cells": floor_cells, "_walkable_cells": walkable,
		"_shift": shift, "piece_count": placed.size()}


static func shifted_cells(cells: Dictionary, shift: Vector2i) -> Dictionary:
	var result := {}
	for cell: Vector2i in cells:
		result[cell + shift] = true
	return result


## Stamps a square brush along axis-aligned segments; diagonal steps are split into an elbow.
static func carve_path(floor_cells: Dictionary, points: Array, width: int) -> void:
	var half := floori(maxi(width, 3) / 2.0)
	for index in range(points.size()):
		var corner: Vector2i = points[index]
		for dy in range(-half, half + 1):
			for dx in range(-half, half + 1):
				floor_cells[corner + Vector2i(dx, dy)] = true
		if index == 0:
			continue
		var start: Vector2i = points[index - 1]
		var elbow := Vector2i(corner.x, start.y)
		carve_segment(floor_cells, start, elbow, half)
		carve_segment(floor_cells, elbow, corner, half)


static func carve_segment(floor_cells: Dictionary, start: Vector2i, destination: Vector2i, half: int) -> void:
	var direction := (destination - start).sign()
	var tangent := Vector2i(-direction.y, direction.x)
	var cell := start
	while cell != destination:
		for offset in range(-half, half + 1):
			floor_cells[cell + tangent * offset] = true
		cell += direction
	for dy in range(-half, half + 1):
		for dx in range(-half, half + 1):
			floor_cells[destination + Vector2i(dx, dy)] = true


## Carving can create isolated 3 × 3 pockets beside a passage; widen floor until one walkable area remains.
static func repair_walkable(floor_cells: Dictionary, walkable: Dictionary) -> Dictionary:
	for _pass in range(MAX_REPAIR_PASSES):
		if walkable.is_empty() or connected(walkable, walkable.keys()[0]).size() == walkable.size():
			break
		var repair := passage_repair_cells(floor_cells, walkable)
		if repair.is_empty():
			break
		for cell: Vector2i in repair:
			floor_cells[cell] = true
		walkable = spacious_cells(floor_cells)
	return walkable


static func points_as_arrays(points: Array) -> Array:
	var result: Array = []
	for point: Vector2i in points: result.append([point.x, point.y])
	return result


static func farthest(cells: Dictionary, start: Vector2i) -> Vector2i:
	var queue: Array[Vector2i] = [start]
	var seen := {start: true}
	var cursor := 0
	while cursor < queue.size():
		var cell := queue[cursor]
		cursor += 1
		for direction: Vector2i in DIRECTIONS:
			var next := cell + direction
			if cells.has(next) and not seen.has(next):
				seen[next] = true
				queue.append(next)
	return queue.back()


static func has_encounter_space(cells: Dictionary, spawn: Vector2i, exit_cell: Vector2i) -> bool:
	for cell: Vector2i in cells:
		if Vector2(cell - spawn).length() * TILE_SIZE >= PLAYER_DISTANCE and Vector2(cell - exit_cell).length() * TILE_SIZE >= DOOR_DISTANCE:
			return true
	return false


## Exits a floor offers from its branch topology, before rewards trim them.
const MAX_BRANCH_EXITS := 4
## Walking distance, in cells, between the entry and any exit.
const EXIT_MIN_DISTANCE := 8
## Cells two exits must follow different routes for before they count as separate branches.
const BRANCH_MIN_CELLS := 8
## Farthest dead-end cells examined as branch tips.
const BRANCH_CANDIDATES := 64
## Cells walked back along the approach to read the direction a player arrives from.
const APPROACH_STEPS := 8
## Floor cells a passage may cross toward its wall, wall thickness it may cut, walkable cells
## around a tip tried as its mouth, and connector cells between the wall and the next slice.
const OPENING_FLOOR_REACH := 6
const OPENING_MAX_WALL := 2
const OPENING_SEARCH_CELLS := 24
const CONNECTOR_CELLS := 3


## Picks exits from the floor's branches: dead ends of the walking distance from the entry,
## farthest first, kept only when their routes split from every chosen exit for BRANCH_MIN_CELLS.
## Returns [{"cell": Vector2i, "approach": Vector2i}]; approach is the cardinal arrival direction.
static func branch_tips(walkable: Dictionary, entry: Vector2i, max_tips: int = MAX_BRANCH_EXITS) -> Array:
	var start := nearest_cell(walkable, entry)
	if not walkable.has(start):
		return []
	var distance := {start: 0}
	var parent := {start: start}
	var order: Array[Vector2i] = [start]
	var cursor := 0
	while cursor < order.size():
		var cell := order[cursor]
		cursor += 1
		for direction: Vector2i in DIRECTIONS:
			var next := cell + direction
			if walkable.has(next) and not distance.has(next):
				distance[next] = int(distance[cell]) + 1
				parent[next] = cell
				order.append(next)
	var candidates: Array[Vector2i] = []
	for index in range(order.size() - 1, -1, -1):
		var cell := order[index]
		if int(distance[cell]) < EXIT_MIN_DISTANCE:
			break
		var peak := true
		for direction: Vector2i in DIRECTIONS:
			if int(distance.get(cell + direction, -1)) > int(distance[cell]):
				peak = false
				break
		if peak:
			candidates.append(cell)
			if candidates.size() >= BRANCH_CANDIDATES:
				break
	var tips: Array = []
	var routes: Array[Dictionary] = []
	for cell: Vector2i in candidates:
		var route := {}
		var meets := {}
		var walk := cell
		while true:
			route[walk] = true
			for index in range(routes.size()):
				if not meets.has(index) and routes[index].has(walk):
					meets[index] = int(distance[walk])
			if walk == start:
				break
			walk = parent[walk]
		var distinct := true
		for index in range(routes.size()):
			var meet: int = meets.get(index, 0)
			if int(distance[cell]) - meet < BRANCH_MIN_CELLS or int(distance[tips[index].cell]) - meet < BRANCH_MIN_CELLS:
				distinct = false
				break
		if not distinct:
			continue
		routes.append(route)
		tips.append({"cell": cell, "approach": _approach_direction(parent, cell, start)})
		if tips.size() >= max_tips:
			break
	return tips


static func _approach_direction(parent: Dictionary, cell: Vector2i, start: Vector2i) -> Vector2i:
	var back := cell
	for _step in range(APPROACH_STEPS):
		if back == start:
			break
		back = parent[back]
	var delta := cell - back
	if delta == Vector2i.ZERO:
		return Vector2i.DOWN
	if absi(delta.x) >= absi(delta.y):
		return Vector2i(signi(delta.x), 0)
	return Vector2i(0, signi(delta.y))


## Straight routes out of the floor near a tip, at most one per direction: the approach first,
## then the two sideways directions; never back toward the entry.
## occupancy maps every floor cell to "1" and every wall or edge cell to "2".
static func outward_openings(occupancy: Dictionary, walkable: Dictionary, tip: Vector2i, approach: Vector2i) -> Array:
	var near: Array[Vector2i] = [tip]
	var seen := {tip: true}
	var cursor := 0
	while cursor < near.size() and near.size() < OPENING_SEARCH_CELLS:
		var cell := near[cursor]
		cursor += 1
		for direction: Vector2i in DIRECTIONS:
			var next := cell + direction
			if walkable.has(next) and not seen.has(next):
				seen[next] = true
				near.append(next)
	var across := Vector2i(-approach.y, approach.x)
	var result: Array = []
	for direction: Vector2i in [approach, across, -across]:
		for cell: Vector2i in near:
			var opening := _opening_at(occupancy, cell, direction)
			if not opening.is_empty():
				result.append(opening)
				break
	return result


## A 3-cell-wide straight run of floor that meets a thin wall with empty space behind it.
static func _opening_at(occupancy: Dictionary, start: Vector2i, direction: Vector2i) -> Dictionary:
	var across := Vector2i(-direction.y, direction.x)
	var step := 1
	while step <= OPENING_FLOOR_REACH and occupancy.get(start + direction * step, "0") == "1":
		step += 1
	if occupancy.get(start + direction * step, "0") != "2":
		return {}
	var wall_start := step
	while step - wall_start < OPENING_MAX_WALL and occupancy.get(start + direction * step, "0") == "2":
		step += 1
	var void_start := step
	if void_start == wall_start:
		return {}
	var cut: Array[Vector2i] = []
	for side in range(-1, 2):
		for along in range(1, void_start):
			var cell := start + direction * along + across * side
			var expected := "1" if along < wall_start else "2"
			if occupancy.get(cell, "0") != expected:
				return {}
			if along >= wall_start:
				cut.append(cell)
		if occupancy.has(start + direction * void_start + across * side):
			return {}
	return {"mouth": start + direction * (wall_start - 1), "direction": direction, "cut": cut,
		"outside": start + direction * void_start}


static func side_facing(direction: Vector2i) -> String:
	for side: String in SIDES:
		if SIDES[side] == direction:
			return side
	return ""


## Fits piece beyond an opening: a connector leaves the wall and joins the piece's port that
## faces back. Fails when anything would overlap the current floor, its walls or reserved cells.
## Returns {"piece", "offset", "entry", "landing", "floor", "walls", "route", "side"}; cell sets are
## in the current floor's cells, entry in the piece's own cells.
static func fit_slice(occupancy: Dictionary, reserved: Dictionary, opening: Dictionary, piece: Dictionary,
		with_continuation: bool = false) -> Dictionary:
	var direction: Vector2i = opening.direction
	var across := Vector2i(-direction.y, direction.x)
	var side := side_facing(-direction)
	if not piece._ports.has(side):
		return {}
	var port: Dictionary = piece._ports[side]
	var outside: Vector2i = opening.outside
	var offset: Vector2i = outside + direction * CONNECTOR_CELLS - Vector2i(port.edge)
	if _covers_occupied(piece, offset, occupancy) or _covers_occupied(piece, offset, reserved):
		return {}
	var floor := {}
	var walls := {}
	for y in range(piece.height):
		var row: String = piece.rows[y]
		for x in range(piece.width):
			var tile := row[x]
			if tile == "0":
				continue
			var cell := Vector2i(x, y) + offset
			if tile == "1":
				floor[cell] = true
			else:
				walls[cell] = true
	var route := {}
	for cell: Vector2i in opening.cut:
		route[cell] = true
	for step in range(CONNECTOR_CELLS):
		for side_offset in range(-1, 2):
			var cell := outside + direction * step + across * side_offset
			if occupancy.has(cell) or reserved.has(cell):
				return {}
			floor[cell] = true
			route[cell] = true
	# Open the port: from its edge inward to the first walkable cell, as the generator joins pieces.
	var carve: Vector2i = Vector2i(port.edge) + offset
	var inside: Vector2i = Vector2i(port.inside) + offset
	for _step in range(piece.width + piece.height):
		for side_offset in range(-1, 2):
			floor[carve + across * side_offset] = true
			walls.erase(carve + across * side_offset)
			route[carve + across * side_offset] = true
		if carve == inside:
			break
		carve += direction
	# Close every open edge with walls, except where the cut joins the current floor.
	for cell: Vector2i in floor.keys():
		for dy in range(-1, 2):
			for dx in range(-1, 2):
				var neighbor := cell + Vector2i(dx, dy)
				if floor.has(neighbor) or walls.has(neighbor) or route.has(neighbor):
					continue
				if occupancy.has(neighbor):
					if occupancy[neighbor] == "1":
						return {}
					continue
				if reserved.has(neighbor):
					return {}
				walls[neighbor] = true
	var entry := nearest_cell(piece._walkable_cells, Vector2i(port.inside))
	if not piece._walkable_cells.has(entry):
		return {}
	if not with_continuation and not has_encounter_space(piece._walkable_cells, entry, farthest(piece._walkable_cells, entry)):
		return {}
	return {"piece": piece, "offset": offset, "entry": entry, "landing": entry + offset,
		"floor": floor, "walls": walls, "route": route, "side": side}


## Walking distance in cells from the nearest origin, over cells, up to limit.
## Only connected cells get a depth, so floor that cannot be walked to never shows.
static func path_depths(cells: Dictionary, origins: Array, limit: int) -> Dictionary:
	var depth := {}
	var queue: Array[Vector2i] = []
	for origin: Vector2i in origins:
		if cells.has(origin) and not depth.has(origin):
			depth[origin] = 0
			queue.append(origin)
	var cursor := 0
	while cursor < queue.size():
		var cell := queue[cursor]
		cursor += 1
		var next_depth: int = int(depth[cell]) + 1
		if next_depth > limit:
			continue
		for direction: Vector2i in DIRECTIONS:
			var next := cell + direction
			if cells.has(next) and not depth.has(next):
				depth[next] = next_depth
				queue.append(next)
	return depth


## Straight walkable cells a descending exit stair needs after its top cell.
const STAIR_LENGTH := 3
## Descent directions in preference order; down matches the camera-facing front of the old doors.
const STAIR_PREFERENCE := [Vector2i.DOWN, Vector2i.RIGHT, Vector2i.LEFT, Vector2i.UP]
## Walkable cells around an exit considered as stair tops, and connectivity searches allowed per stair.
const STAIR_SEARCH_CELLS := 48
const STAIR_CONNECTIVITY_CHECKS := 12
## Whole-floor searches allowed per stair when the local window cannot prove connectivity,
## and the margin in cells of that window around the stair.
const STAIR_GLOBAL_CHECKS := 2
const STAIR_LOCAL_MARGIN := 6
## Values in a stair blocked set: reserved cells stay walkable, stair cells are walled off by rails.
const RESERVED_CELL := 0
const STAIR_CELL := 1


## Returns the walkable cell closest to cell, or cell itself when it is walkable or none exist.
static func nearest_cell(cells: Dictionary, cell: Vector2i) -> Vector2i:
	if cells.has(cell) or cells.is_empty():
		return cell
	var nearest := cell
	var best := INF
	for candidate: Vector2i in cells:
		var distance := Vector2(candidate - cell).length_squared()
		if distance < best:
			best = distance
			nearest = candidate
	return nearest


## Assigns each walkable cell to the exit with the shortest walking path from it.
## Exits are snapped to walkable cells; ties keep the exit listed first. Keys are cells, values exit indices.
static func exit_sectors(walkable: Dictionary, exits: Array) -> Dictionary:
	var owners := {}
	var queue: Array[Vector2i] = []
	for index in range(exits.size()):
		var cell := nearest_cell(walkable, exits[index])
		if walkable.has(cell) and not owners.has(cell):
			owners[cell] = index
			queue.append(cell)
	var cursor := 0
	while cursor < queue.size():
		var cell := queue[cursor]
		cursor += 1
		for direction: Vector2i in DIRECTIONS:
			var neighbor := cell + direction
			if walkable.has(neighbor) and not owners.has(neighbor):
				owners[neighbor] = owners[cell]
				queue.append(neighbor)
	return owners


## Places an exit stair near exit_cell. The stair occupies a 3-cell-wide band from its top cell
## down length cells; its rails make that band impassable from the sides and the bottom.
## A valid stair has a floor cell in front of its top and leaves the rest of the floor connected.
## blocked holds cells no stair may cover (entry, manual spawns, earlier stairs).
## Returns {"cell", "direction", "length", "footprint"}; footprint is a cell set.
static func place_stair(floor_cells: Dictionary, walkable: Dictionary, exit_cell: Vector2i,
		blocked: Dictionary, length: int = STAIR_LENGTH, arrival: Vector2i = Vector2i.ZERO) -> Dictionary:
	var start := nearest_cell(walkable, exit_cell)
	var candidates: Array[Vector2i] = [start]
	var seen := {start: true}
	var cursor := 0
	while cursor < candidates.size() and candidates.size() < STAIR_SEARCH_CELLS:
		var cell := candidates[cursor]
		cursor += 1
		for direction: Vector2i in DIRECTIONS:
			var next := cell + direction
			if walkable.has(next) and not seen.has(next):
				seen[next] = true
				candidates.append(next)
	# With a known arrival direction the stair continues it; turning comes next and
	# descending back toward the entry is the last resort.
	var passes: Array = [STAIR_PREFERENCE]
	var preferred: Vector2i = STAIR_PREFERENCE[0]
	if arrival != Vector2i.ZERO:
		var across := Vector2i(-arrival.y, arrival.x)
		passes = [[arrival], [across, -across], [-arrival]]
		preferred = arrival
	var fallback := {}
	var shorter := {}
	var global_budget := [STAIR_GLOBAL_CHECKS]
	for directions: Array in passes:
		var checks := 0
		for cell: Vector2i in candidates:
			for direction: Vector2i in directions:
				var run := 0
				while run < length and walkable.has(cell + direction * (run + 1)):
					run += 1
				var approach := cell - direction
				# The approach must be walkable so the player body fits squarely in front of the gate.
				if run < 1 or not walkable.has(approach) or int(blocked.get(approach, RESERVED_CELL)) == STAIR_CELL:
					continue
				var footprint := stair_footprint(cell, direction, run)
				if _intersects(footprint, blocked) or footprint.has(approach):
					continue
				var placement := {"cell": cell, "direction": direction, "length": run, "footprint": footprint}
				if fallback.is_empty():
					fallback = placement
				if checks >= STAIR_CONNECTIVITY_CHECKS or (run < length and not shorter.is_empty()):
					continue
				checks += 1
				if not _floor_stays_connected(floor_cells, blocked, footprint, approach, global_budget):
					continue
				if run == length:
					return placement
				shorter = placement
		if not shorter.is_empty():
			return shorter
	if not fallback.is_empty():
		return fallback
	return {"cell": start, "direction": preferred, "length": 1,
		"footprint": stair_footprint(start, preferred, 1)}


## Cells covered by a stair band: its top cell, length cells below, one cell to each side.
static func stair_footprint(top: Vector2i, direction: Vector2i, length: int) -> Dictionary:
	var across := Vector2i(-direction.y, direction.x)
	var cells := {}
	for step in range(length + 1):
		for side in range(-1, 2):
			cells[top + direction * step + across * side] = true
	return cells


## True when every floor cell outside the stairs remains reachable from start.
## The floor is connected before this stair, so it stays connected exactly when the floor cells
## around the footprint still reach each other. Most stairs prove that inside a small window;
## only the rest pay for a search over the whole floor, and at most STAIR_GLOBAL_CHECKS times.
static func _floor_stays_connected(floor_cells: Dictionary, blocked: Dictionary, footprint: Dictionary,
		start: Vector2i, global_budget: Array) -> bool:
	var ring := _footprint_ring(floor_cells, blocked, footprint)
	if ring.is_empty() or _ring_connected_locally(floor_cells, blocked, footprint, ring, start):
		return true
	if global_budget[0] <= 0:
		return false
	global_budget[0] -= 1
	return _floor_connected_globally(floor_cells, blocked, footprint, start)


## Open floor cells touching the footprint, four-connected.
static func _footprint_ring(floor_cells: Dictionary, blocked: Dictionary, footprint: Dictionary) -> Array[Vector2i]:
	var ring: Array[Vector2i] = []
	var seen := {}
	for cell: Vector2i in footprint:
		for direction: Vector2i in DIRECTIONS:
			var next := cell + direction
			if seen.has(next) or footprint.has(next) or not floor_cells.has(next):
				continue
			seen[next] = true
			if int(blocked.get(next, RESERVED_CELL)) != STAIR_CELL:
				ring.append(next)
	return ring


static func _ring_connected_locally(floor_cells: Dictionary, blocked: Dictionary, footprint: Dictionary,
		ring: Array[Vector2i], start: Vector2i) -> bool:
	var window := Rect2i(ring[0], Vector2i.ONE)
	for cell: Vector2i in ring:
		window = window.expand(cell)
	window = window.grow(STAIR_LOCAL_MARGIN)
	var origin: Vector2i = start if ring.has(start) else ring[0]
	var remaining := {}
	for cell: Vector2i in ring:
		remaining[cell] = true
	remaining.erase(origin)
	var queue: Array[Vector2i] = [origin]
	var seen := {origin: true}
	var cursor := 0
	while cursor < queue.size() and not remaining.is_empty():
		var cell := queue[cursor]
		cursor += 1
		for direction: Vector2i in DIRECTIONS:
			var next := cell + direction
			if seen.has(next) or not window.has_point(next) or not floor_cells.has(next) or footprint.has(next):
				continue
			if int(blocked.get(next, RESERVED_CELL)) == STAIR_CELL:
				continue
			seen[next] = true
			remaining.erase(next)
			queue.append(next)
	return remaining.is_empty()


static func _floor_connected_globally(floor_cells: Dictionary, blocked: Dictionary, footprint: Dictionary,
		start: Vector2i) -> bool:
	var open_count := 0
	for cell: Vector2i in floor_cells:
		if not footprint.has(cell) and not (blocked.has(cell) and blocked[cell] == STAIR_CELL):
			open_count += 1
	var queue: Array[Vector2i] = [start]
	var seen := {start: true}
	var cursor := 0
	while cursor < queue.size():
		var cell := queue[cursor]
		cursor += 1
		for direction: Vector2i in DIRECTIONS:
			var next := cell + direction
			if seen.has(next) or not floor_cells.has(next) or footprint.has(next):
				continue
			if blocked.has(next) and blocked[next] == STAIR_CELL:
				continue
			seen[next] = true
			queue.append(next)
	return queue.size() == open_count


static func _intersects(cells: Dictionary, other: Dictionary) -> bool:
	for cell: Vector2i in cells:
		if other.has(cell):
			return true
	return false


## Floor cells in row-major order. Saved layouts lose dictionary order, and spawn lists,
## nearest-cell ties and stair placement must not depend on it.
static func sorted_cells(cells: Dictionary) -> Dictionary:
	var keys: Array = cells.keys()
	keys.sort_custom(func(a: Vector2i, b: Vector2i) -> bool: return a.y < b.y or (a.y == b.y and a.x < b.x))
	var result := {}
	for cell: Vector2i in keys:
		result[cell] = cells[cell]
	return result


static func shuffled_indices(count: int, rng: RandomNumberGenerator) -> Array:
	var indices: Array = range(count)
	for index in range(count - 1, 0, -1):
		var other := rng.randi_range(0, index)
		var saved: int = indices[index]
		indices[index] = indices[other]
		indices[other] = saved
	return indices


## target_pieces <= 0 picks a random count in [2, MAX_ASSEMBLY_PIECES]; a positive value is a target
## that growth pursues until the bounds, compatibility or budgets stop it.
static func assemble(library: Dictionary, rng: RandomNumberGenerator, target_pieces: int = 0) -> Dictionary:
	if library.get("seeds", []).is_empty():
		return {}
	var pieces: Array = library.pieces
	var start: Dictionary = library.seeds[rng.randi_range(0, library.seeds.size() - 1)]
	# Vary the starting pair; the approved pair is always the fallback.
	var first: Array = [start.placed[0]]
	var sockets := open_ports(first, [])
	var chosen := false
	for slot: int in shuffled_indices(sockets.size(), rng):
		for candidate: int in shuffled_indices(pieces.size(), rng):
			var next := attach(first, sockets[slot], pieces[candidate])
			if next.is_empty():
				continue
			var pair := [first[0], next.placement]
			var layout := merge(pair, [next.join], rng)
			if not layout.is_empty():
				start = {"placed": pair, "joins": [next.join], "used": next.used, "layout": layout}
				chosen = true
				break
		if chosen:
			break
	var grown := grow_assembly(start.placed.duplicate(), start.joins.duplicate(), start.used.duplicate(),
		start.layout, pieces, target_pieces, rng)
	var result: Dictionary = grown.layout.duplicate(true)
	result.erase("_shift")
	result.id = "assembled_%d" % rng.randi()
	return result


## The first piece of a future floor, shown beyond an exit before the player picks it.
## Returns {"piece": Dictionary, "entry": Vector2i}; entry is a walkable cell of the piece.
## Seed pieces are used because each one is proven to join a playable pair.
static func start_slice(library: Dictionary, rng: RandomNumberGenerator) -> Dictionary:
	if library.get("seeds", []).is_empty():
		return {}
	var seed_pair: Dictionary = library.seeds[rng.randi_range(0, library.seeds.size() - 1)]
	var piece: Dictionary = seed_pair.placed[0].piece
	return {"piece": piece, "entry": slice_entry(piece, rng)}


static func slice_entry(piece: Dictionary, rng: RandomNumberGenerator) -> Vector2i:
	if piece.has("entry"):
		var marker: Array = piece.entry
		return nearest_cell(piece._walkable_cells, Vector2i(int(marker[0]), int(marker[1])) - Vector2i(piece._origin))
	var cells: Array = piece._walkable_cells.keys()
	return cells[rng.randi_range(0, cells.size() - 1)]


## Grows the floor below an exit from its previewed slice. The slice stays at offset zero with its
## entry pinned, so anchoring that entry where the preview was anchored reproduces the preview.
## Growth is dropped one piece at a time if the pinned entry leaves no encounter space.
## Optional slice keys: "entry_side" names the port the player arrives through, which never grows;
## "reserved" lists Rect2i areas, in slice cells, that new pieces must stay out of.
static func assemble_from_slice(library: Dictionary, rng: RandomNumberGenerator, slice: Dictionary,
		target_pieces: int = 0) -> Dictionary:
	var pieces: Array = library.get("pieces", [])
	if slice.is_empty() or pieces.is_empty():
		return {}
	var first := {"piece": slice.piece, "offset": Vector2i.ZERO}
	var placed: Array = [first]
	var joins: Array = []
	var arrival: Array = []
	if not String(slice.get("entry_side", "")).is_empty():
		arrival.append([0, String(slice.entry_side)])
	var reserved: Array = slice.get("reserved", [])
	var used: Array = arrival.duplicate()
	if slice.has("continuation"):
		var prefix: Dictionary = slice.continuation
		placed.append(prefix.placement)
		joins.append(prefix.join)
		used.append_array(prefix.used)
		var pinned := merge(placed, joins, rng, slice.entry)
		if pinned.is_empty():
			return {}
		var grown := grow_assembly(placed, joins, used, pinned, pieces, target_pieces, rng, reserved,
			slice.get("occupied", {}), slice.entry)
		var final_layout: Dictionary = grown.layout
		final_layout.erase("_shift")
		final_layout.id = "assembled_%d" % rng.randi()
		return final_layout
	var layout := {}
	var sockets := open_ports(placed, arrival)
	for slot: int in shuffled_indices(sockets.size(), rng):
		for candidate: int in shuffled_indices(pieces.size(), rng):
			var next := attach(placed, sockets[slot], pieces[candidate], BOUNDS, reserved)
			if next.is_empty():
				continue
			var pair := [first, next.placement]
			var pair_layout := merge(pair, [next.join], rng)
			if not pair_layout.is_empty():
				placed = pair
				joins = [next.join]
				used = arrival + next.used
				layout = pair_layout
				break
		if not layout.is_empty():
			break
	if not layout.is_empty():
		var grown := grow_assembly(placed, joins, used, layout, pieces, target_pieces, rng, reserved)
		placed = grown.placed
		joins = grown.joins
	var result := {}
	while result.is_empty() and not placed.is_empty():
		result = merge(placed, joins, rng, slice.entry)
		if result.is_empty():
			placed = placed.slice(0, placed.size() - 1)
			joins = joins.slice(0, maxi(0, placed.size() - 1))
	if result.is_empty():
		return {}
	result = result.duplicate(true)
	result.erase("_shift")
	result.id = "assembled_%d" % rng.randi()
	return result


## Adds pieces toward target_pieces and returns the last valid {"placed", "joins", "layout"}.
static func grow_assembly(placed: Array, joins: Array, used: Array, result: Dictionary, pieces: Array,
		target_pieces: int, rng: RandomNumberGenerator, initial_reserved: Array = [],
		occupied: Dictionary = {}, pinned_entry: Vector2i = NO_CELL) -> Dictionary:
	# An explicit target has no ceiling. Port growth runs inside bounds that scale with the target;
	# when ports, bounds or retry budgets run out, a linked module is carved outside the extent.
	var progressive := target_pieces > 0
	var target := maxi(2, target_pieces) if progressive else rng.randi_range(2, MAX_ASSEMBLY_PIECES)
	var bounds := growth_bounds(target) if progressive else BOUNDS
	var reserved: Array = initial_reserved.duplicate()
	var extent := Rect2i(placed[0].offset, Vector2i(placed[0].piece.width, placed[0].piece.height))
	for placement: Dictionary in placed:
		extent = extent.merge(footprint_of(placement))
	# Linked modules are carved outside the extent, so it also covers the reserved areas.
	for area: Rect2i in initial_reserved:
		extent = extent.merge(area)
	while placed.size() < target:
		var grown := grow_through_ports(placed, joins, used, pieces, bounds, reserved, progressive, rng, occupied, pinned_entry)
		if grown.is_empty() and progressive:
			grown = grow_linked_module(placed, joins, pieces, extent, result, rng, occupied, pinned_entry)
		# Outside progressive calls the last valid layout is kept when no further piece fits.
		if grown.is_empty():
			break
		placed = placed + [grown.placement]
		joins = joins + [grown.join]
		used.append_array(grown.used)
		result = grown.layout
		extent = extent.merge(footprint_of(grown.placement))
		if grown.has("reserved"):
			reserved.append(grown.reserved)
			extent = extent.merge(grown.reserved)
	return {"placed": placed, "joins": joins, "layout": result}


## Port-growth limit for a target piece count: grows with sqrt(target / 2), so it never caps the count.
static func growth_bounds(target: int) -> Vector2i:
	return BOUNDS * ceili(sqrt(maxf(1.0, target / 2.0)))


static func footprint_of(placement: Dictionary) -> Rect2i:
	return Rect2i(placement.offset, Vector2i(placement.piece.width, placement.piece.height))


## Attaches one piece directly to an open port. Budgets apply only to progressive calls.
static func grow_through_ports(placed: Array, joins: Array, used: Array, pieces: Array,
		bounds: Vector2i, reserved: Array, budgeted: bool, rng: RandomNumberGenerator,
		occupied: Dictionary = {}, pinned_entry: Vector2i = NO_CELL) -> Dictionary:
	var sockets := open_ports(placed, used)
	var attach_checks := 0
	var merges := 0
	for slot: int in shuffled_indices(sockets.size(), rng):
		for candidate: int in shuffled_indices(pieces.size(), rng):
			attach_checks += 1
			if budgeted and attach_checks > MAX_GROWTH_ATTACH_CHECKS:
				return {}
			var next := attach(placed, sockets[slot], pieces[candidate], bounds, reserved, occupied)
			if next.is_empty():
				continue
			merges += 1
			if budgeted and merges > MAX_GROWTH_MERGES:
				return {}
			var layout := merge(placed + [next.placement], joins + [next.join], rng, pinned_entry)
			if not layout.is_empty() and _growth_clear(layout, occupied):
				next.layout = layout
				return next
	return {}


## Fallback when ports are exhausted, blocked or over budget, including dead-end-only libraries:
## any validated piece (repeats allowed) is placed beyond the current extent, facing it with one
## of its own ports, and joined by a straight carved passage. Smaller resulting extents go first.
static func _growth_clear(layout: Dictionary, occupied: Dictionary) -> bool:
	var shift: Vector2i = layout._shift
	for cell: Vector2i in occupied:
		var target := cell + shift
		if target.x >= 0 and target.y >= 0 and target.x < layout.width and target.y < layout.height:
			if layout.rows[target.y][target.x] != "0":
				return false
	return true


static func grow_linked_module(placed: Array, joins: Array, pieces: Array, extent: Rect2i,
		current: Dictionary, rng: RandomNumberGenerator, occupied: Dictionary = {},
		pinned_entry: Vector2i = NO_CELL) -> Dictionary:
	var options: Array = []
	for index: int in shuffled_indices(pieces.size(), rng):
		for side: String in pieces[index]._ports:
			var piece: Dictionary = pieces[index]
			var horizontal: bool = SIDES[side].x != 0
			var grown := extent.size + (Vector2i(piece.width + MODULE_GAP, 0) if horizontal else Vector2i(0, piece.height + MODULE_GAP))
			grown = Vector2i(maxi(grown.x, piece.width), maxi(grown.y, piece.height))
			var score: float = maxi(grown.x, grown.y) * 4.0 + float(grown.x * grown.y) / 1024.0
			options.append({"index": index, "side": side, "score": score})
	options.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return a.score < b.score)
	var frontiers := {}
	for option_index in range(mini(options.size(), MAX_FALLBACK_MERGES)):
		var option: Dictionary = options[option_index]
		if not frontiers.has(option.side):
			frontiers[option.side] = frontier_cells(current, SIDES[option.side])
		var linked := link_module(placed.size(), extent, frontiers[option.side], pieces[option.index], option.side, rng)
		if linked.is_empty():
			continue
		var layout := merge(placed + [linked.placement], joins + [linked.join], rng, pinned_entry)
		if not layout.is_empty() and _growth_clear(layout, occupied):
			linked.layout = layout
			return linked
	return {}


## Walkable cells of the current layout, in placement coordinates, closest to the side the module
## will occupy. direction points from the module toward the assembly.
static func frontier_cells(current: Dictionary, direction: Vector2i) -> Array:
	var shift: Vector2i = current._shift
	var best := -2147483647
	var frontier: Array = []
	for cell: Vector2i in current._walkable_cells:
		var projection := -(cell.x * direction.x + cell.y * direction.y)
		if projection > best:
			best = projection
			frontier = [cell - shift]
		elif projection == best:
			frontier.append(cell - shift)
	return frontier


static func link_module(owner: int, extent: Rect2i, frontier: Array, piece: Dictionary, side: String,
		rng: RandomNumberGenerator) -> Dictionary:
	if frontier.is_empty() or not piece._ports.has(side):
		return {}
	var port: Dictionary = piece._ports[side]
	var direction: Vector2i = SIDES[side]
	var target: Vector2i = frontier[rng.randi_range(0, frontier.size() - 1)]
	var inside: Vector2i = port.inside
	var offset := Vector2i.ZERO
	# Align the port with the frontier cell so the passage is one straight segment.
	if direction.x != 0:
		offset.y = target.y - inside.y
		offset.x = extent.end.x + MODULE_GAP if direction.x < 0 else extent.position.x - MODULE_GAP - piece.width
	else:
		offset.x = target.x - inside.x
		offset.y = extent.end.y + MODULE_GAP if direction.y < 0 else extent.position.y - MODULE_GAP - piece.height
	var start := inside + offset
	var width := join_width(port.get("width", CONNECTION_WIDTH), CONNECTION_WIDTH)
	var half := floori(width / 2.0) + 1
	var passage := Rect2i(Vector2i(mini(start.x, target.x), mini(start.y, target.y)) - Vector2i.ONE * half,
		(start - target).abs() + Vector2i.ONE * (half * 2 + 1))
	return {"placement": {"piece": piece, "offset": offset},
		"join": {"points": [start, target], "width": width},
		"used": [[owner, side]], "reserved": passage}
