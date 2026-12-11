extends SceneTree
## Hit impact categories: interrupting book hits, plain knockback, rejected hits and DoT.

const PLAYER = preload("res://scenes/player.tscn")
const PURPLE_HEAD = preload("res://scenes/purple_head.tscn")
const TRIANGULAR = preload("res://scenes/triangular.tscn")
const WAVE = preload("res://scenes/abilities/book_wave.tscn")
const PurpleHead = preload("res://scripts/gameplay/purple_head.gd")
const HitReaction = preload("res://scripts/gameplay/hit_reaction.gd")
const Bonk = preload("res://scripts/abilities/book_bonk.gd")
const BurnStatus = preload("res://scripts/gameplay/burn_status.gd")
const MAXIMUM_WAIT_FRAMES: int = 240

var failures: int = 0
var checks: int = 0
var world: Node2D
var player: CharacterBody2D


func _init() -> void:
	run.call_deferred()


func check(condition: bool, message: String) -> void:
	checks += 1
	if not condition:
		failures += 1
		push_error(message)


func make_world() -> void:
	if is_instance_valid(world):
		world.free()
	world = Node2D.new()
	root.add_child(world)
	player = PLAYER.instantiate() as CharacterBody2D
	world.add_child(player)
	player.global_position = Vector2.ZERO
	await physics_frame


func make_purple(location: Vector2) -> PurpleHead:
	var enemy := PURPLE_HEAD.instantiate() as PurpleHead
	enemy.position = location
	enemy.target = player
	world.add_child(enemy)
	return enemy


func make_wall(location: Vector2, size: Vector2) -> void:
	var wall := StaticBody2D.new()
	wall.position = location
	wall.collision_layer = 1
	var collision := CollisionShape2D.new()
	var shape := RectangleShape2D.new()
	shape.size = size
	collision.shape = shape
	wall.add_child(collision)
	world.add_child(wall)


func spawn_wave(location: Vector2, direction: Vector2) -> Node2D:
	var wave := WAVE.instantiate()
	wave.actor = player
	wave.direction = direction
	world.add_child(wave)
	wave.global_position = location
	return wave


func wait_for_phase(enemy: PurpleHead, phase: PurpleHead.Phase) -> bool:
	for frame in range(MAXIMUM_WAIT_FRAMES):
		if enemy.phase == phase:
			return true
		await physics_frame
	return enemy.phase == phase


func reaction(body: Node) -> HitReaction:
	return body.get_node("HitReaction") as HitReaction


func run() -> void:
	await test_wave_cancels_telegraph()
	await test_wave_cancels_rush()
	await test_real_bonk_pushes_stationary_patrol()
	await test_push_respects_walls()
	await test_rejected_and_plain_hits_do_not_interrupt()
	await test_player_contact_hit()
	await test_lethal_bonk_cleans_up()
	if is_instance_valid(world):
		world.free()
	print("Hit impact checks: %d, failures: %d" % [checks, failures])
	quit(failures)


func test_wave_cancels_telegraph() -> void:
	await make_world()
	var enemy := make_purple(Vector2(220, 0))
	check(await wait_for_phase(enemy, PurpleHead.Phase.WINDUP), "Purple head must start its telegraph")
	var before := enemy.global_position
	var health_before: float = player.get_node("Health").current
	spawn_wave(enemy.global_position + Vector2(-60, 0), Vector2.RIGHT)
	await physics_frame
	await physics_frame
	check(enemy.phase == PurpleHead.Phase.HUNT, "Book wave must cancel the telegraph")
	check(enemy._dash_count == 0, "A canceled burst must restart from its first dash")
	check(reaction(enemy).is_stunned(), "Interrupted attacker must be stunned")
	var saw_rush_without_windup := false
	var windup_frames := 0
	for frame in range(90):
		await physics_frame
		if enemy.phase == PurpleHead.Phase.WINDUP:
			windup_frames += 1
		if enemy.phase == PurpleHead.Phase.RUSH and windup_frames == 0:
			saw_rush_without_windup = true
		if enemy.phase == PurpleHead.Phase.RUSH:
			break
		if reaction(enemy).is_stunned():
			check(enemy.phase == PurpleHead.Phase.HUNT, "Stunned attacker must not start a new telegraph")
	check(enemy.global_position.x > before.x + 5.0, "Interrupt must push the attacker away from the book")
	check(enemy.global_position.distance_to(before) < 80.0, "Interrupt push must stay light")
	check(not saw_rush_without_windup, "A canceled rush must not resume without a fresh telegraph")
	check(windup_frames * (1.0 / Engine.physics_ticks_per_second) >= enemy.first_windup - 0.05,
		"The next attack must wait for a full first wind-up")
	check(player.get_node("Health").current <= health_before, "Health must not be restored by an interrupt")


func test_wave_cancels_rush() -> void:
	await make_world()
	var enemy := make_purple(Vector2(260, 0))
	check(await wait_for_phase(enemy, PurpleHead.Phase.RUSH), "Purple head must start a rush")
	var health := player.get_node("Health")
	var health_before: float = health.current
	spawn_wave(enemy.global_position + Vector2(-40, 0), Vector2.RIGHT)
	await physics_frame
	await physics_frame
	check(enemy.phase == PurpleHead.Phase.HUNT, "Book wave must cancel a live rush")
	var stunned_frames := 0
	while reaction(enemy).is_stunned() and stunned_frames < 60:
		check(enemy.phase == PurpleHead.Phase.HUNT, "A canceled rush must stay canceled during the stun")
		check(not enemy._dash_particles.emitting, "Stunned attacker must not show rush particles")
		stunned_frames += 1
		await physics_frame
	check(stunned_frames > 0, "Interrupt stun must last at least one frame")
	check(health.current == health_before, "A canceled rush must not deal queued contact damage")


func test_real_bonk_pushes_stationary_patrol() -> void:
	await make_world()
	var bonk: Bonk
	for ability in player.get_node("Abilities").get_children():
		if ability is Bonk:
			bonk = ability
	check(bonk != null, "Player must start with the book bonk")
	if bonk == null:
		return
	var impact := Vector2(bonk.impact_distance, 18.0)
	var enemy := TRIANGULAR.instantiate()
	enemy.position = impact + Vector2(20, 0)
	world.add_child(enemy)
	await physics_frame
	enemy.set_physics_process(true)
	var start := Vector2.ZERO
	var health_before: float = enemy.health.current
	check(bonk.try_activate(Vector2.RIGHT), "Bonk must activate")
	var hit_time := -1.0
	var elapsed := 0.0
	var push := 0.0
	for frame in range(60):
		await physics_frame
		elapsed += 1.0 / Engine.physics_ticks_per_second
		if hit_time >= 0.0 and push == 0.0 and not reaction(enemy).is_stunned():
			push = enemy.global_position.x - start.x
		if hit_time < 0.0 and enemy.health.current < health_before:
			hit_time = elapsed
			# The patrol moves before contact; measure the push from the contact frame.
			start = enemy.global_position
			check(reaction(enemy).is_stunned(), "Book contact must stun even a patrol obstacle")
			check(not enemy._contact.is_physics_processing() or enemy.is_hitstunned(),
				"Stunned patrol must not deal contact damage")
	check(hit_time >= bonk.windup + bonk.air_time - 0.02, "Damage must land at book contact, not before")
	check(hit_time <= bonk.windup + bonk.air_time + 0.1, "Damage must land right at book contact")
	check(push > 5.0, "Book contact must push a stationary target away")
	check(push < 80.0, "Book contact push must stay bounded")


func test_push_respects_walls() -> void:
	await make_world()
	var enemy := make_purple(Vector2(300, 0))
	enemy.target = null
	make_wall(Vector2(340, 0), Vector2(20, 400))
	await physics_frame
	spawn_wave(enemy.global_position + Vector2(-40, 0), Vector2.RIGHT)
	for frame in range(30):
		await physics_frame
	var shape := enemy.get_node("Collision") as CollisionShape2D
	var reach: float = shape.shape.get_rect().end.x * shape.global_scale.x
	check(enemy.global_position.x + reach <= 330.0 + 1.0, "Interrupt push must stop at walls")


func test_rejected_and_plain_hits_do_not_interrupt() -> void:
	await make_world()
	var enemy := make_purple(Vector2(220, 0))
	check(await wait_for_phase(enemy, PurpleHead.Phase.WINDUP), "Purple head must start its telegraph")
	enemy.take_damage(1.0, Vector2(100, 0))
	check(enemy.phase == PurpleHead.Phase.WINDUP, "A plain hit must not cancel a committed attack")
	check(not reaction(enemy).is_stunned(), "A plain hit must not stun a committed attacker")
	enemy.health.set_damage_blocked(world, true)
	var before := enemy.global_position
	enemy.take_damage(1.0, Vector2(100, 0), HitReaction.Impact.INTERRUPT)
	check(enemy.phase == PurpleHead.Phase.WINDUP and not reaction(enemy).is_stunned(),
		"Rejected damage must not interrupt or stun")
	check(reaction(enemy).impulse.is_zero_approx() and enemy.global_position == before, "Rejected damage must not shove")
	enemy.health.set_damage_blocked(world, false)
	var burn := BurnStatus.new()
	burn.name = "BurnStatus"
	enemy.add_child(burn)
	burn.apply(0.3, 50.0, player)
	burn._physics_process(0.3)
	check(enemy.phase == PurpleHead.Phase.WINDUP and not reaction(enemy).is_stunned(),
		"Damage over time must not interrupt or stun")


func test_player_contact_hit() -> void:
	await make_world()
	var health := player.get_node("Health")
	var before: float = health.current
	var enemy := TRIANGULAR.instantiate()
	enemy.position = Vector2(30, 0)
	world.add_child(enemy)
	enemy.set_physics_process(false)
	await physics_frame
	await physics_frame
	check(health.current < before, "Contact must damage the player")
	check(reaction(player).is_stunned(), "Player must enter a light hitstun on contact")
	check(reaction(player).impulse.x < 0.0, "Player must be knocked away from the contact")
	var after_first: float = health.current
	var stun := reaction(player).remaining
	enemy._contact._remaining = 0.0
	enemy._contact.try_hit(player)
	check(health.current == after_first and reaction(player).remaining == stun,
		"Invulnerable player must not be hit or shoved again")
	enemy.free()
	for frame in range(30):
		await physics_frame
	check(not reaction(player).is_stunned() and player.global_position.x < -5.0 and player.global_position.x > -80.0,
		"Player knockback must be light and end")

func test_lethal_bonk_cleans_up() -> void:
	await make_world()
	var enemy := make_purple(Vector2(260, 0))
	check(await wait_for_phase(enemy, PurpleHead.Phase.RUSH), "Purple head must start a rush")
	enemy.health.current = 1.0
	spawn_wave(enemy.global_position + Vector2(-40, 0), Vector2.RIGHT)
	for frame in range(60):
		await physics_frame
		if not is_instance_valid(enemy):
			break
	check(not is_instance_valid(enemy), "A lethal interrupt must still finish death cleanup")
