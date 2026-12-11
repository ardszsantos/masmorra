extends CharacterBody2D
const HitReaction = preload("res://scripts/gameplay/hit_reaction.gd")

@export var speed: float = 300.0
var movement_direction := Vector2.ZERO
## Walking speed multipliers keyed by the node that applies each one.
var _speed_multipliers: Dictionary[Object, float] = {}
@onready var abilities: Node = $Abilities

## Rejected damage (i-frames, blocks) neither pushes nor interrupts the player.
func take_damage(amount: float, source: Vector2 = global_position,
		impact: HitReaction.Impact = HitReaction.Impact.KNOCKBACK) -> void:
	if $Health.take_damage(amount) and not $Health.dead:
		$HitReaction.apply(source, impact)


func set_movement_direction(direction: Vector2) -> void:
	movement_direction = direction


func request_action(trigger: StringName, direction: Vector2) -> void:
	abilities.request_action(trigger, direction)


## Each source owns one multiplier; setting it back to 1 removes it.
func set_speed_multiplier(source: Object, multiplier: float) -> void:
	if is_equal_approx(multiplier, 1.0):
		_speed_multipliers.erase(source)
	else:
		_speed_multipliers[source] = multiplier


func movement_speed() -> float:
	var result := speed
	for multiplier: float in _speed_multipliers.values():
		result *= multiplier
	return result


func _physics_process(delta: float) -> void:
	var direction := movement_direction
	velocity = abilities.resolve_velocity(direction * movement_speed(), delta)
	velocity = $HitReaction.resolve_velocity(velocity, delta)
	move_and_slide()
	abilities.step(delta)
