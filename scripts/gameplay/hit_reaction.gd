extends Node
## How an accepted hit may disturb its receiver. Each attack chooses one deliberately.
enum Impact {
	## Feedback only: no push, no stun and no interruption.
	FLASH,
	## The receiver's own knockback tuning, which committed attackers may set to zero.
	KNOCKBACK,
	## A guaranteed light push and stun that also cancels the receiver's current attack.
	INTERRUPT,
}
@export var stun_duration: float = 0.25
@export var knockback_speed: float = 260.0
@export var deceleration: float = 1100.0
@export var flash_color := Color(1.0, 0.3, 0.3, 1.0)
@export var flash_duration: float = 0.22
@export_group("Interrupt")
## Minimum stun of an interrupting hit, even on receivers tuned to ignore knockback.
@export_range(0.05, 1.0, 0.01) var interrupt_stun_duration: float = 0.22
## Minimum initial push speed of an interrupting hit. Deceleration bounds the distance.
@export_range(0.0, 600.0, 10.0) var interrupt_knockback_speed: float = 240.0
var remaining: float = 0.0
var hitstun_remaining: float = 0.0
var impulse := Vector2.ZERO
var _flash: Tween
@onready var _visual: CanvasItem = get_parent().get_node("Visual")
@onready var _original_color: Color = _visual.self_modulate

func apply(source: Vector2, impact: Impact = Impact.KNOCKBACK) -> void:
	flash()
	if impact == Impact.FLASH:
		return
	var speed := knockback_speed
	var stun := stun_duration
	if impact == Impact.INTERRUPT:
		speed = maxf(speed, interrupt_knockback_speed)
		stun = maxf(stun, interrupt_stun_duration)
	if stun <= 0.0:
		return
	var direction: Vector2 = get_parent().global_position - source
	if direction.is_zero_approx():
		direction = Vector2.DOWN
	impulse = direction.normalized() * speed
	remaining = stun
	var abilities = get_parent().get_node_or_null("Abilities")
	if abilities != null:
		abilities.interrupt(false)

func flash() -> void:
	if _flash != null and _flash.is_valid():
		_flash.kill()
	_visual.self_modulate = _original_color * flash_color
	_flash = create_tween()
	_flash.tween_property(_visual, "self_modulate", _original_color, flash_duration)

func is_stunned() -> bool:
	return remaining > 0.0 or hitstun_remaining > 0.0

func apply_hitstun(duration: float) -> void:
	hitstun_remaining = maxf(hitstun_remaining, duration)
	flash()

func _physics_process(delta: float) -> void:
	hitstun_remaining = maxf(0.0, hitstun_remaining - delta)

func resolve_velocity(base: Vector2, delta: float) -> Vector2:
	if not is_stunned():
		return base
	var result := impulse
	impulse = impulse.move_toward(Vector2.ZERO, deceleration * delta)
	remaining = maxf(0.0, remaining - delta)
	if remaining <= 0.0:
		impulse = Vector2.ZERO
	return result
