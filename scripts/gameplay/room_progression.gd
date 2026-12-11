extends RefCounted
## Unbounded, slowly growing arena difficulty.
## Depth grows with the logarithm of the arena number, so every doubling of the run length adds
## the same amount of challenge and there is no ceiling. Enemy count follows depth. The number of
## pieces follows the arena number directly, with each extra piece one arena further apart than
## the previous one.

const MIN_PIECES := 2
## Guards float rounding at exact milestones such as log2(4) evaluating to 1.9999999.
const EPSILON := 0.000001


## Continuous depth: 0 at arena 1, +1 each time (arena - 1) / ramp + 1 doubles.
static func depth(arena: int, ramp_arenas: float) -> float:
	var steps: float = float(maxi(arena, 1) - 1) / maxf(ramp_arenas, 0.001)
	return log(1.0 + steps) / log(2.0) + EPSILON


static func enemy_count(arena: int, base_enemies: int, enemies_per_doubling: float, ramp_arenas: float) -> int:
	return maxi(1, base_enemies + floori(enemies_per_doubling * depth(arena, ramp_arenas)))


## Target piece count; the assembler may place fewer when bounds or compatibility run out.
## The nth extra piece unlocks at arena 1 + gap * n + n * (n - 1) / 2, where gap is the first one.
static func piece_count(arena: int, initial_gap: int) -> int:
	var elapsed: float = float(maxi(arena, 1) - 1)
	var linear: float = float(2 * maxi(initial_gap, 1) - 1)
	# Positive root of n^2 + linear * n - 2 * elapsed, rationalized to avoid cancellation.
	var extra: float = 4.0 * elapsed / (sqrt(linear * linear + 8.0 * elapsed) + linear)
	return MIN_PIECES + floori(extra + EPSILON)
