extends SceneTree
## Render the fire ring and dash trail at level 1 and full intensity for visual verification.
## Usage: --fixed-fps 60 -s res://tests/render_fire_effects.gd -- <output directory>

const RingVisual = preload("res://scripts/upgrades/fire_ring_visual.gd")
const RING_VISUAL_SCENE = preload("res://scenes/upgrades/fire_ring_visual.tscn")
const TrailVisual = preload("res://scripts/upgrades/fire_trail_visual.gd")
const TRAIL_VISUAL_SCENE = preload("res://scenes/upgrades/fire_trail_visual.tscn")
const FPS: int = 60
const SAMPLE_TIMES: Array[float] = [0.3, 0.9, 1.5]
## Frames at which a damage tick hits an enemy, so flares and sparks show in the samples.
const HIT_TIMES: Array[float] = [0.25, 0.8, 1.4]
const DARK_FLOOR := Color(0.1, 0.12, 0.16)
const LIGHT_FLOOR := Color(0.86, 0.82, 0.72)
# Gameplay geometry, mirrored from fire_ring_upgrade.gd, fire_area.gd and jetpack_upgrade.gd.
const RING_OUTER: float = 105.0
const RING_INNER: float = 73.0
const ORBIT_SPEED: float = 0.3
const RING_DURATION: float = 2.2
const TRAIL_RADIUS: float = 24.0
const TRAIL_DURATION: float = 1.8
## Player walking speed, used to show the ember smear of a moving ring.
const MOVING_SPEED: float = 300.0
## Seconds the dash takes to lay the trail path.
const LAY_TIME: float = 0.25
## Level that reaches full intensity with the default visual tuning.
const MAX_LEVEL: int = 5

var _viewports: Dictionary = {}
## Ring visual -> whether its center walks back and forth.
var _rings: Dictionary = {}
## Trail visual -> its dash path, laid progressively over LAY_TIME.
var _trails: Dictionary = {}
## Trail visual -> number of path points already passed to it.
var _trails_laid: Dictionary = {}


func _init() -> void:
	run.call_deferred()


func run() -> void:
	var arguments := OS.get_cmdline_user_args()
	if arguments.is_empty():
		printerr("Missing output directory argument.")
		quit(1)
		return
	var output: String = arguments[0]
	DirAccess.make_dir_recursive_absolute(output)
	DisplayServer.window_set_flag(DisplayServer.WINDOW_FLAG_NO_FOCUS, true)
	DisplayServer.window_set_position(Vector2i(-10000, -10000))
	for level: int in [1, MAX_LEVEL]:
		_add_ring(StringName("ring_dark_lv%d" % level), DARK_FLOOR, false, level)
		_add_ring(StringName("ring_moving_lv%d" % level), DARK_FLOOR, true, level)
		_add_trail(StringName("trail_dark_lv%d" % level), DARK_FLOOR, level)
	_add_ring(&"ring_light_lv1", LIGHT_FLOOR, false, 1)
	_add_trail(&"trail_light_lv1", LIGHT_FLOOR, 1)
	var failed := false
	for time in SAMPLE_TIMES:
		while Engine.get_process_frames() < roundi(time * FPS):
			_step_effects()
			await process_frame
		await RenderingServer.frame_post_draw
		for id: StringName in _viewports:
			var viewport: SubViewport = _viewports[id]
			var path := output.path_join("%s_t%03d.png" % [id, roundi(time * 100.0)])
			var result := viewport.get_texture().get_image().save_png(path)
			print(path, " frame=", Engine.get_process_frames(), " ", error_string(result))
			failed = failed or result != OK
	for viewport: SubViewport in _viewports.values():
		viewport.free()
	quit(1 if failed else 0)


func _add_viewport(id: StringName, size: Vector2i, floor_color: Color, zoom: float, focus: Vector2) -> SubViewport:
	var viewport := SubViewport.new()
	viewport.size = size
	viewport.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	# Visuals draw in world space; the canvas transform zooms and centers `focus`.
	viewport.canvas_transform = Transform2D(0.0, Vector2.ONE * zoom, 0.0, Vector2(size) * 0.5 - focus * zoom)
	root.add_child(viewport)
	var backdrop := ColorRect.new()
	backdrop.size = Vector2(size) / zoom
	backdrop.position = focus - backdrop.size * 0.5
	backdrop.color = floor_color
	viewport.add_child(backdrop)
	_viewports[id] = viewport
	return viewport


## The moving ring walks left and right at player speed.
func _add_ring(id: StringName, floor_color: Color, moving: bool, level: int) -> void:
	var viewport := _add_viewport(id, Vector2i(768, 768), floor_color, 2.0 if moving else 3.0, Vector2.ZERO)
	var ring := RING_VISUAL_SCENE.instantiate() as RingVisual
	viewport.add_child(ring)
	ring.set_level(level, MAX_LEVEL)
	ring.setup(RING_INNER, RING_OUTER)
	_rings[ring] = moving


## A 480 px dash: straight to the right, then curving upward. The first point is the tail.
func _add_trail(id: StringName, floor_color: Color, level: int) -> void:
	var viewport := _add_viewport(id, Vector2i(1200, 800), floor_color, 2.0, Vector2(320, 200))
	var trail := TRAIL_VISUAL_SCENE.instantiate() as TrailVisual
	viewport.add_child(trail)
	trail.set_level(level, MAX_LEVEL)
	trail.setup(TRAIL_RADIUS, TRAIL_DURATION)
	var path := PackedVector2Array()
	var point := Vector2(70, 310)
	path.append(point)
	for step in range(48):
		var heading := -PI * 0.5 * clampf((step - 22) / 22.0, 0.0, 1.0)
		point += Vector2.from_angle(heading) * 10.0
		path.append(point)
	_trails[trail] = path
	var label := Label.new()
	label.text = "dash start (tail)"
	label.position = Vector2(40, 330)
	label.add_theme_color_override(&"font_color", Color.WHITE)
	viewport.add_child(label)


## Steps every effect by one frame, laying trail paths and injecting hits on schedule.
func _step_effects() -> void:
	var frame := Engine.get_process_frames()
	var time := float(frame) / float(FPS)
	var delta := 1.0 / float(FPS)
	var hit := false
	for hit_time in HIT_TIMES:
		hit = hit or frame == roundi(hit_time * FPS)
	var age := fmod(time, RING_DURATION)
	for ring: RingVisual in _rings:
		var center := Vector2.ZERO
		if _rings[ring]:
			center.x = pingpong(time * MOVING_SPEED, 120.0) - 60.0
		ring.advance(delta, center, age, RING_DURATION, 1.0, ORBIT_SPEED)
		if hit:
			ring.show_hit(center + Vector2(RING_OUTER - 8.0, 0.0))
	for trail: TrailVisual in _trails:
		var path: PackedVector2Array = _trails[trail]
		var laid := mini(path.size(), ceili(time / LAY_TIME * float(path.size())))
		var already: int = _trails_laid.get(trail, 0)
		for index in range(already, laid):
			trail.extend_to(path[index])
		_trails_laid[trail] = laid
		trail.advance(delta)
		if hit:
			var fire := path[int(path.size() / 3.0)]
			trail.show_hit(fire + Vector2(0.0, -18.0), fire)
