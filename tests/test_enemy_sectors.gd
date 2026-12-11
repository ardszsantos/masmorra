extends SceneTree

const RoomScene := preload("res://scenes/generated_room.tscn")
const CrowScene := preload("res://scenes/corvo_pombo.tscn")
const TriangleScene := preload("res://scenes/triangular.tscn")
const PurpleScene := preload("res://scenes/purple_head.tscn")
const Spawner := preload("res://scripts/gameplay/enemy_spawner.gd")
const SectorNavigation := preload("res://scripts/gameplay/enemy_sector_navigation.gd")

class TestTransition extends Node:
	var active_room: Node2D

var _failures: int = 0
var _cleared: Array[int] = []
var _progress: Array[Vector3i] = []


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	var world := Node2D.new()
	root.add_child(world)
	var room := RoomScene.instantiate()
	world.add_child(room)
	for x in range(-18, 18):
		for y in range(-12, 12):
			room._sector_of[Vector2i(x, y)] = 0 if x < 0 else 1
	# An internal notch makes two legal endpoints insufficient for a legal dash.
	room._sector_of[Vector2i(-5, 0)] = 1
	var sector := SectorNavigation.new(room, 0)
	var across_notch: Vector2 = room.cell_world(Vector2i(-4, 0))
	var before_notch: Vector2 = room.cell_world(Vector2i(-6, 0))
	_check(not sector.permits_segment(before_notch, across_notch), "A dash cannot tunnel across another sector")
	_check(sector.contains(before_notch + sector.constrain_motion(before_notch, across_notch - before_notch)),
		"A clipped dash stops in its own sector")
	var path := sector.navigation_path(before_notch, across_notch)
	_check(path.size() >= 4, "Pursuit finds a detour entirely within the sector")

	var player := CharacterBody2D.new()
	player.name = "Player"
	world.add_child(player)
	player.global_position = room.cell_world(Vector2i(1, 3))
	var container := Node2D.new()
	container.name = "Enemies"
	world.add_child(container)
	var transition := TestTransition.new()
	transition.name = "RoomTransition"
	transition.active_room = room
	world.add_child(transition)
	var spawner := Spawner.new()
	var timer := Timer.new()
	timer.name = "SpawnTimer"
	spawner.add_child(timer)
	world.add_child(spawner)
	spawner.minimum_player_distance = 0.0
	spawner.maximum_alive = 1
	spawner.enemy_scene = CrowScene
	spawner.sector_cleared.connect(func(index: int) -> void: _cleared.append(index))
	spawner.sector_progress_changed.connect(
		func(index: int, alive: int, total: int) -> void: _progress.append(Vector3i(index, alive, total)))
	var spawns: Array[PackedVector2Array] = [
		PackedVector2Array([room.cell_world(Vector2i(-2, 3))]),
		PackedVector2Array([room.cell_world(Vector2i(8, 3))]), PackedVector2Array(),
		PackedVector2Array([room.cell_world(Vector2i(8, 3))])]
	spawner.begin_sectors(spawns, PackedInt32Array([1, 0, 1, 0]), PackedInt32Array([2, 2, 1, 0]))
	_check(spawner.sector_progress(0) == Vector2i(1, 2), "A resumed live enemy retains the initial quota")
	_check(spawner.sector_progress(1) == Vector2i(0, 2) and spawner.is_sector_cleared(1),
		"A saved clear remains clear without replaying a kill")
	_check(spawner.sector_progress(2) == Vector2i.ZERO and not spawner.is_sector_cleared(2),
		"An empty group is not cleared")
	_check(not spawner.is_sector_cleared(3), "A populated spawn group with no quota is unassigned")
	_check(_progress.has(Vector3i(0, 1, 2)) and _progress.has(Vector3i(1, 0, 2)),
		"Progress delivers remaining and initial quota separately on encounter start")
	var crow := container.get_child(0)
	var start: Vector2 = crow.global_position
	for _frame in range(120):
		await physics_frame
	_check(crow.global_position.is_equal_approx(start) and crow.phase == crow.Phase.HUNT,
		"A real crow idles rather than hunting a stationary player in the neighboring sector")
	player.global_position = room.cell_world(Vector2i(-1, 3))
	var did_rush := false
	for _frame in range(180):
		await physics_frame
		did_rush = did_rush or crow.phase == crow.Phase.RUSH
		_check(sector.contains(crow.global_position), "Crow rush stays within its own sector")
	_check(did_rush, "A player returning to the sector can still be rushed")
	crow.queue_free()
	await physics_frame
	_check(_cleared.is_empty() and spawner.sector_progress(0) == Vector2i(1, 2),
		"A non-kill removal keeps the kill outstanding")
	await physics_frame
	timer.stop()
	spawner.spawn_enemy()
	container.get_child(0).take_damage(1000.0)
	_check(_cleared == [0] and spawner.sector_progress(0) == Vector2i(0, 2),
		"Only the last actual defeat emits a sector clear")
	_check(_progress.back() == Vector3i(0, 0, 2), "A kill updates the same sector without rewriting its quota")

	var triangle := TriangleScene.instantiate()
	triangle.navigation_room = room
	triangle.sector_navigation = sector
	triangle.target = player
	triangle.position = room.cell_world(Vector2i(-4, -5))
	container.add_child(triangle)
	var purple := PurpleScene.instantiate()
	purple.navigation_room = room
	purple.sector_navigation = sector
	purple.target = player
	purple.position = room.cell_world(Vector2i(-4, 3))
	container.add_child(purple)
	var purple_rushed := false
	for _frame in range(240):
		await physics_frame
		_check(sector.contains(triangle.global_position), "Triangle patrol cannot leave its sector")
		_check(sector.contains(purple.global_position), "Purple Head cannot leave with a lunging attack")
		if purple.phase == purple.Phase.RUSH:
			purple_rushed = true
			player.global_position = room.cell_world(Vector2i(1, 3))
	_check(not triangle._route.circuit.is_empty(), "Triangle retains an in-sector patrol")
	_check(purple_rushed and purple.phase == purple.Phase.HUNT,
		"Purple Head aborts an active rush when the player crosses out")
	world.queue_free()
	await physics_frame
	await _check_crow_spacing()
	print("Enemy sectors: %d failure(s)" % _failures)
	quit(1 if _failures else 0)


func _check(condition: bool, message: String) -> void:
	if not condition:
		_failures += 1
		push_error(message)


func _check_crow_spacing() -> void:
	var world := Node2D.new()
	root.add_child(world)
	var wall := StaticBody2D.new()
	wall.position = Vector2(360, 640)
	for size in [Vector2(12, 1000), Vector2(1000, 12)]:
		var wall_collision := CollisionShape2D.new()
		var wall_shape := RectangleShape2D.new()
		wall_shape.size = size
		wall_collision.shape = wall_shape
		wall.add_child(wall_collision)
	world.add_child(wall)
	var player := CharacterBody2D.new()
	player.collision_layer = 4
	player.position = Vector2(405, 685)
	world.add_child(player)
	var crows: Array[CharacterBody2D] = []
	for index in range(5):
		var crow := CrowScene.instantiate() as CharacterBody2D
		crow.set("target", player)
		crow.position = Vector2(210 - 24 * index, 522 + 9 * index)
		world.add_child(crow)
		crows.append(crow)
	var crowded_frames := 0
	var pose_changes := 0
	var last_poses := [-1, -1, -1, -1, -1]
	for frame in range(480):
		await physics_frame
		if frame < 300:
			continue
		var crowded := false
		for index in range(crows.size()):
			for other in range(index):
				crowded = crowded or crows[index].position.distance_to(crows[other].position) < 22.0
			var sprite := crows[index].get_node("Visual") as AnimatedSprite2D
			if last_poses[index] != -1 and sprite.frame != last_poses[index]:
				pose_changes += 1
			last_poses[index] = sprite.frame
		if crowded:
			crowded_frames += 1
	print("Stationary target: %d/180 deeply overlapping frames, %d pose changes" % [crowded_frames, pose_changes])
	_check(crowded_frames <= 12, "Crows do not stay piled up at a shared chase goal")
	_check(pose_changes <= 12, "Wall recovery does not flicker between flight poses every frame")
	world.queue_free()
