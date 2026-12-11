extends SceneTree

const CrowScene := preload("res://scenes/corvo_pombo.tscn")
const Crow := preload("res://scripts/gameplay/purple_head.gd")

var _failures: int = 0


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	var world := Node2D.new()
	root.add_child(world)
	var player := CharacterBody2D.new()
	player.position = Vector2(360.0, 640.0)
	player.collision_layer = 4
	world.add_child(player)

	var solo := _spawn_crow(world, player, Vector2(-140.0, 0.0))
	var previous_phase := solo.phase
	var rushes := 0
	var completed_burst := false
	# The live scene starts in recovery and has longer wind-ups than the script defaults.
	for _frame in range(6 * Engine.physics_ticks_per_second):
		await physics_frame
		if solo.phase == Crow.Phase.RUSH and previous_phase != Crow.Phase.RUSH:
			rushes += 1
		if solo.phase == Crow.Phase.RECOVER and rushes > 0:
			completed_burst = true
			break
		previous_phase = solo.phase
	_check(completed_burst and rushes == solo.dashes_per_burst,
		"A lone crow completes its normal three-rush burst")
	solo.queue_free()
	await process_frame

	var flock: Array[Crow] = []
	for index in range(8):
		flock.append(_spawn_crow(world, player, Vector2.from_angle(TAU * index / 8.0) * 140.0))

	var rushed := {}
	var concurrent_commitments := false
	for _frame in range(1800):
		await physics_frame
		var committed := 0
		for crow in flock:
			if crow.phase == Crow.Phase.WINDUP or crow.phase == Crow.Phase.RUSH:
				committed += 1
			if crow.phase == Crow.Phase.RUSH:
				rushed[crow] = true
		concurrent_commitments = concurrent_commitments or committed > 1
		if rushed.size() == flock.size():
			break
	_check(not concurrent_commitments, "Crossing lanes are not committed simultaneously")
	_check(rushed.size() == flock.size(), "Waiting crows all get a turn to rush")
	world.queue_free()
	print("Crow dash lanes: %d failure(s)" % _failures)
	quit(1 if _failures else 0)


func _spawn_crow(world: Node2D, player: CharacterBody2D, offset: Vector2) -> Crow:
	var crow := CrowScene.instantiate() as Crow
	crow.target = player
	crow.position = player.position + offset
	world.add_child(crow)
	return crow


func _check(condition: bool, message: String) -> void:
	if not condition:
		_failures += 1
		push_error(message)
