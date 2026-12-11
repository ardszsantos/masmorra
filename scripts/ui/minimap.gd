extends Control
## Map of what the player can see: the current floor and every exit's preview as far as they are
## revealed by walking distance, the passages joining them, the player, exits and living enemies.
## Unrevealed or unconnected floor is not drawn.

@export var transition: Node
@export var player: Node2D
@export var enemies: Node2D
@export var background_color := Color(0.035, 0.045, 0.07, 0.75)
@export var floor_color := Color(0.75, 0.79, 0.85, 0.9)
@export var wall_color := Color(0.34, 0.41, 0.51, 0.9)
@export var player_color := Color(0.3, 0.75, 1.0, 1.0)
@export var enemy_color := Color(1.0, 0.3, 0.3, 1.0)
@export var exit_locked_color := Color(0.55, 0.55, 0.55, 1.0)
@export var exit_open_color := Color(0.35, 1.0, 0.48, 1.0)
## Previewed floor beyond each exit, and the passage route into it.
@export var landing_color := Color(0.45, 0.55, 0.85, 0.85)
@export var route_color := Color(0.95, 0.85, 0.45, 0.95)
@export_range(1.0, 8.0) var dot_radius: float = 3.0
@export_range(0.0, 24.0) var padding: float = 6.0
## Seconds between checks for moving markers and newly revealed floor.
@export_range(0.02, 0.5, 0.01) var refresh_interval: float = 0.1
## World distance the player must move before an otherwise idle map redraws.
@export_range(0.0, 32.0, 0.5) var player_move_threshold: float = 2.0

const SECTOR_COLORS: Array[Color] = [
	Color(0.75, 0.79, 0.85, 0.9),
	Color(0.62, 0.79, 0.72, 0.9),
	Color(0.82, 0.72, 0.63, 0.9),
	Color(0.72, 0.68, 0.84, 0.9),
	Color(0.76, 0.78, 0.58, 0.9),
]

@onready var _spawner: Node = $"../../EnemySpawner"
@onready var _encounter_label: Label = $"../StatusHud/Stats/EncounterLabel"
var _room: Node2D
var _current_sector: int = -1
var _living_enemies: Array[Node2D] = []
var _refresh_remaining: float = 0.0
var _drawn_player_position := Vector2.INF
var _drawn_locked_exits: int = 0
var _layout: ImageTexture
var _used := Rect2i()
var _image_dirty: bool = false
var _watched: Array[Object] = []


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	visible = false
	transition.room_entered.connect(_show_room)
	if transition.has_signal(&"exits_prepared"):
		transition.exits_prepared.connect(_show_room)
	_spawner.sector_progress_changed.connect(_sector_progress_changed)
	enemies.child_entered_tree.connect(_track_enemy)
	enemies.child_exiting_tree.connect(_untrack_enemy)
	for enemy in enemies.get_children():
		_track_enemy(enemy)


func _exit_tree() -> void:
	if is_instance_valid(_spawner) and _spawner.sector_progress_changed.is_connected(_sector_progress_changed):
		_spawner.sector_progress_changed.disconnect(_sector_progress_changed)
	if is_instance_valid(transition):
		if transition.room_entered.is_connected(_show_room):
			transition.room_entered.disconnect(_show_room)
		if transition.has_signal(&"exits_prepared") and transition.exits_prepared.is_connected(_show_room):
			transition.exits_prepared.disconnect(_show_room)
	_unwatch()
	if not is_instance_valid(enemies):
		return
	if enemies.child_entered_tree.is_connected(_track_enemy):
		enemies.child_entered_tree.disconnect(_track_enemy)
		enemies.child_exiting_tree.disconnect(_untrack_enemy)
	for enemy in enemies.get_children():
		_untrack_enemy(enemy)


func _process(delta: float) -> void:
	if not is_instance_valid(_room) or _room != transition.active_room:
		if visible:
			visible = false
		_current_sector = -1
		_encounter_label.text = ""
		return
	_refresh_remaining -= delta
	if _refresh_remaining > 0.0:
		return
	_refresh_remaining = refresh_interval
	var sector: int = _room.sector_index_at(player.global_position)
	var cell: Vector2i = _room.cell_at(player.global_position)
	if not _room._floor_cells.has(cell):
		sector = -1
	elif sector < 0:
		sector = _current_sector
		if sector < 0:
			sector = _neighboring_sector(cell)
	if sector != _current_sector:
		_current_sector = sector
		_update_sector_label()
	if _image_dirty:
		_rebuild_image()
		queue_redraw()
		return
	# Living enemies move continuously; otherwise only redraw on a visible change.
	if not _living_enemies.is_empty() \
			or player.global_position.distance_squared_to(_drawn_player_position) > player_move_threshold * player_move_threshold \
			or _locked_exit_mask() != _drawn_locked_exits:
		queue_redraw()


func _track_enemy(node: Node) -> void:
	var enemy := node as Node2D
	if enemy == null:
		return
	var health := enemy.get_node_or_null(^"Health")
	if health == null or health.dead or _living_enemies.has(enemy):
		return
	_living_enemies.append(enemy)
	health.died.connect(_untrack_enemy.bind(enemy))
	queue_redraw()


func _untrack_enemy(node: Node) -> void:
	var enemy := node as Node2D
	if enemy == null or not _living_enemies.has(enemy):
		return
	_living_enemies.erase(enemy)
	var health := enemy.get_node_or_null(^"Health")
	if health != null and health.died.is_connected(_untrack_enemy):
		health.died.disconnect(_untrack_enemy.bind(enemy))
	queue_redraw()


func _locked_exit_mask() -> int:
	var mask: int = 0
	var bit: int = 1
	for portal: Area2D in _room.exit_doors:
		if is_instance_valid(portal) and portal.locked:
			mask |= bit
		bit <<= 1
	return mask


func _show_room(room: Node2D) -> void:
	_unwatch()
	if room != _room:
		_current_sector = -1
		_encounter_label.text = ""
	_room = room
	_watch(room.get("streamer"))
	for portal: Area2D in room.exit_doors:
		if is_instance_valid(portal) and is_instance_valid(portal.get("preview")):
			_watch(portal.preview.streamer)
	_rebuild_image()
	visible = true
	queue_redraw()


func _watch(streamer: Object) -> void:
	if streamer != null and is_instance_valid(streamer) and streamer.has_signal(&"revealed_changed"):
		streamer.revealed_changed.connect(_mark_dirty)
		_watched.append(streamer)


func _unwatch() -> void:
	for streamer in _watched:
		if is_instance_valid(streamer) and streamer.revealed_changed.is_connected(_mark_dirty):
			streamer.revealed_changed.disconnect(_mark_dirty)
	_watched.clear()


func _mark_dirty() -> void:
	_image_dirty = true


func _sector_progress_changed(sector: int, _alive: int, _total: int) -> void:
	if is_instance_valid(_room) and _room == transition.active_room and sector == _current_sector:
		_update_sector_label()


func _neighboring_sector(cell: Vector2i) -> int:
	var floor_layer: TileMapLayer = _room.floor_layer
	var closest_distance := INF
	var closest_sector := -1
	for offset: Vector2i in [Vector2i.LEFT, Vector2i.RIGHT, Vector2i.UP, Vector2i.DOWN,
			Vector2i(-1, -1), Vector2i(1, -1), Vector2i(-1, 1), Vector2i(1, 1)]:
		var world: Vector2 = floor_layer.to_global(floor_layer.map_to_local(cell + offset))
		var sector: int = _room.sector_index_at(world)
		var distance := player.global_position.distance_squared_to(world)
		if sector >= 0 and distance < closest_distance:
			closest_distance = distance
			closest_sector = sector
	return closest_sector


func _update_sector_label() -> void:
	if _current_sector < 0:
		_encounter_label.text = ""
		return
	var progress: Vector2i = _spawner.sector_progress(_current_sector)
	_encounter_label.text = "Setor %d · %d/%d vivos" % [_current_sector + 1, progress.x, progress.y]


## One pixel per cell, framed around everything revealed: floor, walls and every preview.
func _rebuild_image() -> void:
	_image_dirty = false
	if not is_instance_valid(_room):
		return
	var layers: Array = []
	var streamer: Object = _room.get("streamer")
	if streamer != null and is_instance_valid(streamer):
		layers.append([streamer.revealed_walls(), wall_color])
		layers.append([streamer.revealed_floor(), floor_color])
	else:
		var walls := {}
		for cell in _room.wall_layer.get_used_cells():
			walls[cell] = 0
		var floor := {}
		for cell in _room.floor_layer.get_used_cells():
			floor[cell] = 0
		layers.append([walls, wall_color])
		layers.append([floor, floor_color])
	var room_floor: Dictionary = layers[1][0]
	var stacked_layers: Array = []
	for portal: Area2D in _room.exit_doors:
		if not is_instance_valid(portal) or not portal.has_method("preview_footprint"):
			continue
		# A preview appears only once the walk to its exit is revealed, and fades with it.
		var exit_level := _exit_level(portal, room_floor)
		if exit_level < 0:
			continue
		var footprint: Dictionary = portal.preview_footprint()
		if footprint.stacked:
			var landing := {}
			for point: Vector2 in portal.landing_points():
				landing[_room.floor_layer.local_to_map(_room.floor_layer.to_local(point))] = exit_level + 1
			stacked_layers.append([landing, landing_color])
			continue
		if footprint.floor.is_empty():
			continue
		layers.append([footprint.walls, wall_color])
		layers.append([footprint.floor, landing_color])
		var route := {}
		for cell: Vector2i in footprint.route:
			if footprint.floor.has(cell):
				route[cell] = footprint.floor[cell]
			elif room_floor.has(cell):
				route[cell] = room_floor[cell]
		layers.append([route, route_color])
	# The floor below lies under everything on this floor.
	layers = stacked_layers + layers
	var bounds := Rect2i()
	var has_cells := false
	for entry: Array in layers:
		for cell: Vector2i in entry[0]:
			var cell_rect := Rect2i(cell, Vector2i.ONE)
			bounds = bounds.merge(cell_rect) if has_cells else cell_rect
			has_cells = true
	if not has_cells:
		bounds = _room.floor_layer.get_used_rect()
	_used = bounds
	var image := Image.create(maxi(1, _used.size.x), maxi(1, _used.size.y), false, Image.FORMAT_RGBA8)
	for entry: Array in layers:
		var cells: Dictionary = entry[0]
		var color: Color = entry[1]
		for cell: Vector2i in cells:
			# Fainter visibility rings draw fainter on the map too.
			var faded := color
			if is_same(cells, room_floor):
				var world: Vector2 = _room.floor_layer.to_global(_room.floor_layer.map_to_local(cell))
				var sector: int = _room.sector_index_at(world)
				if sector > 0:
					faded = SECTOR_COLORS[sector % SECTOR_COLORS.size()]
			faded.a *= 1.0 / (1.0 + float(int(cells[cell])))
			image.set_pixelv(cell - _used.position, faded)
	_layout = ImageTexture.create_from_image(image)


## Faintest revealed level on the way into an exit: the best of its cell and the cells beside
## it, since a stairwell hides its own. Negative while none of them is revealed.
func _exit_level(portal: Area2D, room_floor: Dictionary) -> int:
	var cell: Vector2i = _room.floor_layer.local_to_map(_room.floor_layer.to_local(portal.global_position))
	var best := -1
	for offset: Vector2i in [Vector2i.ZERO, Vector2i.LEFT, Vector2i.RIGHT, Vector2i.UP, Vector2i.DOWN]:
		if room_floor.has(cell + offset):
			var level := int(room_floor[cell + offset])
			best = level if best < 0 else mini(best, level)
	return best


func _draw() -> void:
	if not is_instance_valid(_room) or _layout == null:
		return
	draw_rect(Rect2(Vector2.ZERO, size), background_color)
	var area := size - Vector2.ONE * padding * 2.0
	var scale_factor := minf(area.x / maxi(1, _used.size.x), area.y / maxi(1, _used.size.y))
	var map_size := Vector2(_used.size) * scale_factor
	var origin := Vector2.ONE * padding + (area - map_size) * 0.5
	draw_texture_rect(_layout, Rect2(origin, map_size), false)
	var streamer: Object = _room.get("streamer")
	var room_floor: Dictionary = streamer.revealed_floor() if is_instance_valid(streamer) else {}
	for portal: Area2D in _room.exit_doors:
		if not is_instance_valid(portal) or portal.is_queued_for_deletion():
			continue
		if is_instance_valid(streamer) and _exit_level(portal, room_floor) < 0:
			continue
		var color := exit_locked_color if portal.locked else exit_open_color
		var top := _to_map(portal.global_position, origin, scale_factor)
		draw_circle(top, dot_radius + 2.5, background_color.lightened(0.15))
		draw_circle(top, dot_radius + 1.0, color)
		if portal.locked:
			draw_line(top + Vector2(-2.0, -2.0), top + Vector2(2.0, 2.0), Color.WHITE, 1.5)
			draw_line(top + Vector2(2.0, -2.0), top + Vector2(-2.0, 2.0), Color.WHITE, 1.5)
		else:
			draw_circle(top, 1.5, Color.WHITE)
	for enemy in _living_enemies:
		if enemy.visible:
			draw_circle(_to_map(enemy.global_position, origin, scale_factor), dot_radius, enemy_color)
	_drawn_player_position = player.global_position
	_drawn_locked_exits = _locked_exit_mask()
	draw_circle(_to_map(player.global_position, origin, scale_factor), dot_radius + 0.5, player_color)


func _to_map(world: Vector2, origin: Vector2, scale_factor: float) -> Vector2:
	var floor_layer: TileMapLayer = _room.floor_layer
	var cell := floor_layer.to_local(world) / Vector2(floor_layer.tile_set.tile_size)
	return origin + (cell - Vector2(_used.position)) * scale_factor
