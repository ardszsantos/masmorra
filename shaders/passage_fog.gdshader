shader_type canvas_item;
// Material for the landing preview art: natural at the landing, dissolving through drifting mist
// into nothing before the preview runs out. It only affects the pixels the preview itself draws.
// VERTEX must be in the preview's local space, with the origin on the landing cell center.
render_mode unshaded;

uniform sampler2D noise_texture : repeat_enable, filter_linear;
uniform vec2 hidden_direction = vec2(0.0, 1.0);
// Distance from the landing, in local units, that stays untouched.
uniform float clear_depth = 48.0;
// Distance from the landing, in local units, where the art is fully gone.
uniform float hidden_depth = 176.0;
uniform vec3 mist_color : source_color = vec3(0.17, 0.20, 0.27);
uniform float haze_strength : hint_range(0.0, 1.0) = 0.7;
// How much sideways distance counts compared with distance along the descent.
uniform float side_weight : hint_range(1.0, 2.0) = 1.0;
// Fraction of the gradient that the wisps can pull toward the landing.
uniform float wisp_strength : hint_range(0.0, 0.6) = 0.35;
// Local units covered by one repeat of the noise texture.
uniform float noise_scale = 300.0;
uniform vec2 drift_speed = vec2(0.018, 0.011);

varying vec2 local_position;

void vertex() {
	local_position = VERTEX;
}

void fragment() {
	vec2 across_axis = vec2(-hidden_direction.y, hidden_direction.x);
	// Rounded around the landing, so every cut edge of the preview fades, not only the far one.
	float distance_in = length(vec2(dot(local_position, hidden_direction),
		dot(local_position, across_axis) * side_weight));
	float depth = (distance_in - clear_depth) / max(hidden_depth - clear_depth, 1.0);
	float noise = texture(noise_texture, local_position / noise_scale + TIME * drift_speed).r;
	// Noise only adds depth: nothing past hidden_depth can ever show through.
	depth = clamp(depth + noise * wisp_strength * smoothstep(0.0, 0.5, depth), 0.0, 1.0);

	// COLOR already holds the preview texture, its tint and the inherited modulate.
	float haze = smoothstep(0.0, 0.65, depth) * haze_strength;
	COLOR.rgb = mix(COLOR.rgb, mist_color * mix(0.75, 1.25, noise), haze);
	COLOR.a *= 1.0 - smoothstep(0.25, 1.0, depth);
}
