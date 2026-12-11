extends RefCounted

const Rules = preload("res://piece_rules.gd")
const MAX_SIZE := Rules.MAX_SIZE
const MAX_ROOMS := Rules.MAX_PIECES

static func new_room(title: String, width: int = 47, height: int = 37) -> Dictionary:
	var rows: Array = []
	for y in range(height):
		rows.append("0".repeat(width))
	return {"id": "%s_%s" % [Time.get_ticks_usec(), randi()], "name": title,
		"width": width, "height": height, "rows": rows}


static func contains(room: Dictionary, cell: Vector2i) -> bool:
	return cell.x >= 0 and cell.y >= 0 and cell.x < room.width and cell.y < room.height


static func tile_at(room: Dictionary, cell: Vector2i) -> String:
	return room.rows[cell.y].substr(cell.x, 1)


static func set_tile(room: Dictionary, cell: Vector2i, tile: int) -> void:
	var row: String = room.rows[cell.y]
	room.rows[cell.y] = row.substr(0, cell.x) + str(tile) + row.substr(cell.x + 1)
	if tile != 1:
		if room.get("entry", []) == [cell.x, cell.y]: room.erase("entry")
		for field: String in ["exits", "enemy_spawns"]:
			if room.has(field):
				var points: Array = room[field]
				points.erase([cell.x, cell.y])
				room[field] = points


static func fill(room: Dictionary, start: Vector2i, tile: int, selection: Rect2i = Rect2i()) -> void:
	if not contains(room, start) or (selection.has_area() and not selection.has_point(start)):
		return
	var source := tile_at(room, start)
	if source == str(tile):
		return
	var grid := PackedStringArray()
	for row: String in room.rows:
		for x in range(room.width):
			grid.append(row[x])
	var pending: Array[Vector2i] = [start]
	grid[start.y * room.width + start.x] = str(tile)
	while not pending.is_empty():
		var cell: Vector2i = pending.pop_back()
		for direction in [Vector2i.LEFT, Vector2i.RIGHT, Vector2i.UP, Vector2i.DOWN]:
			var next: Vector2i = cell + direction
			var index: int = next.y * room.width + next.x
			if contains(room, next) and (not selection.has_area() or selection.has_point(next)) and grid[index] == source:
				grid[index] = str(tile)
				pending.append(next)
	for y in range(room.height):
		room.rows[y] = "".join(grid.slice(y * room.width, (y + 1) * room.width))
	cleanup_markers(room)


static func cleanup_markers(room: Dictionary) -> void:
	if room.has("entry"):
		var point: Array = room.entry
		if point[0] < 0 or point[1] < 0 or point[0] >= room.width or point[1] >= room.height or room.rows[point[1]][point[0]] != "1":
			room.erase("entry")
	for field: String in ["exits", "enemy_spawns"]:
		if not room.has(field): continue
		var points: Array = room[field]
		for point: Array in points.duplicate():
			if point[0] < 0 or point[1] < 0 or point[0] >= room.width or point[1] >= room.height or room.rows[point[1]][point[0]] != "1":
				points.erase(point)
		room[field] = points


static func resize_room(room: Dictionary, width: int, height: int) -> void:
	var rows: Array = []
	for y in range(height):
		var row := "0".repeat(width)
		if y < room.height:
			var old: String = room.rows[y]
			row = old.substr(0, mini(old.length(), width))
			row += "0".repeat(width - row.length())
		rows.append(row)
	room.width = width
	room.height = height
	room.rows = rows
	cleanup_markers(room)


static func rectangle(room: Dictionary) -> void:
	for y in range(room.height):
		var row := ""
		for x in range(room.width):
			row += "2" if x == 0 or y == 0 or x == room.width - 1 or y == room.height - 1 else "1"
		room.rows[y] = row
	cleanup_markers(room)


static func decode(value: Variant) -> Dictionary:
	var result := Rules.read_document(value)
	return result if result.has("error") else {"rooms": result.pieces}


static func encode(rooms: Array, playable: bool = false) -> String:
	return JSON.stringify(Rules.document(rooms, playable), "\t")
