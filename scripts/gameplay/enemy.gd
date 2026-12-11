extends CharacterBody2D
const SectorNavigation = preload("res://scripts/gameplay/enemy_sector_navigation.gd")
const HitReaction = preload("res://scripts/gameplay/hit_reaction.gd")
signal defeated(enemy: Node)
@export var speed: float = 100.0
var target: CharacterBody2D
var navigation_room: Node2D
var sector_navigation: SectorNavigation
@onready var health = $Health

func _ready() -> void:
	add_to_group("enemies")
	health.died.connect(_die)

func _physics_process(delta: float) -> void:
	if is_frozen():
		velocity = Vector2.ZERO
		return
	if health.dead:
		velocity = $HitReaction.resolve_velocity(Vector2.ZERO, delta)
		_slide_in_sector(delta)
		return
	if _resolve_hit_reaction(delta):
		return
	velocity = Vector2.ZERO
	if _can_pursue_target() and global_position.distance_to(target.global_position) > 35.0:
		var offset := _pursuit_point(target.global_position) - global_position
		velocity = offset.normalized() * minf(speed, offset.length() / maxf(delta, 0.001))
	velocity = $HitReaction.resolve_velocity(velocity, delta)
	_slide_in_sector(delta)

func _can_pursue_target() -> bool:
	return is_instance_valid(target) and (sector_navigation == null or sector_navigation.contains(target.global_position))

func _pursuit_point(destination: Vector2) -> Vector2:
	if sector_navigation != null:
		return sector_navigation.pursuit_point(global_position, destination)
	if is_instance_valid(navigation_room):
		return navigation_room.pursuit_point(global_position, destination)
	return destination

func limit_sector_motion(motion: Vector2) -> Vector2:
	return sector_navigation.constrain_motion(global_position, motion) if sector_navigation != null else motion

func move_in_sector(motion: Vector2) -> KinematicCollision2D:
	var origin := global_position
	var collision := move_and_collide(limit_sector_motion(motion))
	# Collision recovery can move the body independently of the requested step.
	if sector_navigation != null and not sector_navigation.permits_segment(origin, global_position):
		global_position = origin + sector_navigation.constrain_motion(origin, global_position - origin)
	return collision

func _slide_in_sector(delta: float) -> void:
	if sector_navigation == null:
		move_and_slide()
		return
	var origin := global_position
	var collision := move_in_sector(velocity * delta)
	if collision != null:
		move_in_sector(collision.get_remainder().slide(collision.get_normal()))
	velocity = (global_position - origin) / maxf(delta, 0.001)

## Rejected damage (i-frames, blocks, death) never pushes, stuns or interrupts.
func take_damage(amount: float, source: Vector2 = global_position,
		impact: HitReaction.Impact = HitReaction.Impact.KNOCKBACK) -> void:
	if not health.take_damage(amount):
		return
	$HitReaction.apply(source, impact)
	if impact == HitReaction.Impact.INTERRUPT and not health.dead:
		_interrupt_attack()

## Cancels the attack in progress. Attackers with committed moves override this.
func _interrupt_attack() -> void:
	pass

## Plays the push of an accepted hit through walls and sector bounds.
## True while the hit still stuns this body, which then must not act.
func _resolve_hit_reaction(delta: float) -> bool:
	if not is_hitstunned():
		return false
	velocity = $HitReaction.resolve_velocity(Vector2.ZERO, delta)
	_slide_in_sector(delta)
	return true

func apply_freeze(duration: float) -> void:
	$FreezeStatus.apply(duration)
	velocity = Vector2.ZERO

func apply_hitstun(duration: float) -> void:
	if health.dead:
		return
	$HitReaction.apply_hitstun(duration)
	velocity = Vector2.ZERO

func is_hitstunned() -> bool:
	return $HitReaction.is_stunned()

func apply_burn(duration: float, damage_per_second: float, source: Node2D) -> void:
	var burn = get_node_or_null("BurnStatus")
	if burn == null:
		burn = preload("res://scripts/gameplay/burn_status.gd").new()
		burn.name = "BurnStatus"
		add_child(burn)
	burn.apply(duration, damage_per_second, source)

func is_frozen() -> bool:
	var status = get_node_or_null("FreezeStatus")
	return status != null and status.active()

func stop_combat() -> void:
	velocity = Vector2.ZERO
	set_physics_process(false)
	$MeleeAttack.set_physics_process(false)

func _die() -> void:
	$MeleeAttack.set_physics_process(false)
	defeated.emit(self)
	set_deferred("collision_layer", 0)
	set_deferred("collision_mask", 1)
	var tween := create_tween()
	tween.tween_property($Visual, "modulate:a", 0.0, 0.2)
	tween.tween_callback(queue_free)
