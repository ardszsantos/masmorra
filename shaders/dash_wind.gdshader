shader_type canvas_item;
// Broken wind arcs that trace the dash damage circle, with fine strokes trailing behind.
// Nothing opaque is drawn outside hit_radius to the sides or ahead of the dash.
render_mode unshaded;

uniform float hit_radius = 48.0;
uniform vec2 direction = vec2(1.0, 0.0);
// Normalized dash time; the trailing strokes stretch as it advances.
uniform float travel : hint_range(0.0, 1.0) = 1.0;
uniform float fade : hint_range(0.0, 1.0) = 1.0;
uniform float tail_length = 44.0;
// Matches the on-screen texel of the 2x scaled character art.
uniform float pixel_size = 2.0;
uniform vec4 wind_color : source_color = vec4(0.87, 0.95, 1.0, 0.62);
// Fire infusion, written by GDScript. At heat 0 the output is exactly the plain wind.
uniform float heat : hint_range(0.0, 1.0) = 0.0;
// Share of fire colour at heat 1; the rest stays wind.
uniform float max_blend : hint_range(0.0, 1.0) = 0.9;
// Heat at which the leading arcs turn from orange to yellow.
uniform float hot_heat : hint_range(0.0, 1.0) = 0.6;
// Opacity of fully fire-infused strokes.
uniform float fire_alpha : hint_range(0.0, 1.0) = 0.9;
// Floor-fire palette: deep red tails, orange body, yellow head.
uniform vec3 ember_color : source_color = vec3(0.56, 0.16, 0.07);
uniform vec3 flame_color : source_color = vec3(0.89, 0.42, 0.11);
uniform vec3 hot_color : source_color = vec3(1.0, 0.77, 0.29);

varying vec2 local_position;

void vertex() {
	local_position = VERTEX;
}

// Arc segment centered on an angle, with both tips thinning out.
float segment(float angle, float center, float half_span) {
	return 1.0 - smoothstep(0.45, 1.0, abs(angle - center) / half_span);
}

// Stroke running backwards from start, bending slightly toward the dash axis.
float streak(vec2 point, float lane, float start, float stroke_length) {
	float t = (start - point.x) / max(stroke_length, 0.001);
	if (t < 0.0 || t > 1.0 || (t > 0.56 && t < 0.68)) {
		return 0.0;
	}
	float offset = point.y - lane * (1.0 - 0.14 * t * t);
	float on_line = step(-pixel_size * 0.5, offset) * (1.0 - step(pixel_size * 0.5, offset));
	return on_line * pow(1.0 - t, 1.3) * smoothstep(0.0, 0.12, t);
}

void fragment() {
	vec2 snapped = (floor(local_position / pixel_size) + 0.5) * pixel_size;
	vec2 point = vec2(dot(snapped, direction), dot(snapped, vec2(-direction.y, direction.x)));
	float radius = length(point);
	float angle = atan(point.y, point.x);

	float rim = step(hit_radius - pixel_size, radius) * (1.0 - step(hit_radius, radius));
	float arcs = max(segment(angle, -0.48, 0.46), segment(angle, 0.52, 0.40));
	arcs = max(arcs, 0.65 * max(segment(angle, -1.50, 0.30), segment(angle, 1.45, 0.26)));
	arcs = max(arcs, 0.4 * max(segment(angle, -2.50, 0.30), segment(angle, 2.42, 0.26)));
	float inner_radius = hit_radius - pixel_size * 4.0;
	float inner = step(inner_radius - pixel_size, radius) * (1.0 - step(inner_radius, radius));
	float echoes = 0.4 * max(segment(angle, -1.05, 0.28), segment(angle, 1.00, 0.22));

	float reach = tail_length * mix(0.5, 1.0, travel);
	float edge = hit_radius - pixel_size * 0.5;
	float tail = streak(point, edge, -hit_radius * 0.32, hit_radius * 0.3 + reach);
	tail = max(tail, streak(point, -edge, -hit_radius * 0.45, hit_radius * 0.2 + reach * 0.85));
	tail = max(tail, 0.8 * streak(point, hit_radius * 0.62, -hit_radius * 0.68, reach));
	tail = max(tail, 0.7 * streak(point, -hit_radius * 0.40, -hit_radius * 0.86, reach * 0.9));

	float alpha = max(max(rim * arcs, inner * echoes), tail * 0.85);

	// Fire tone in flat bands by distance behind the dash: head, body, then deep red tail ends.
	float behind = clamp(-point.x / max(hit_radius + tail_length, 1.0), 0.0, 1.0);
	vec3 head = heat >= hot_heat ? hot_color : flame_color;
	vec3 fire = behind < 0.35 ? head : (behind < 0.7 ? flame_color : ember_color);
	float blend = heat * max_blend;
	vec3 color = mix(wind_color.rgb, fire, blend);
	float base_alpha = mix(wind_color.a, fire_alpha, blend);
	COLOR = vec4(color, base_alpha * alpha * fade);
}
