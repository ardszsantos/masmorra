shader_type canvas_item;
// Material for passage preview tiles: drifting mist that thickens with walking distance. The
// distance comes from a map with one texel per cell, filtered so the gradient runs across tiles.
render_mode unshaded;

uniform sampler2D depth_map : filter_linear, repeat_disable;
uniform sampler2D noise_texture : repeat_enable, filter_linear;
// Canvas to tile layer space, as the columns of a 2D transform.
uniform vec2 inverse_x = vec2(1.0, 0.0);
uniform vec2 inverse_y = vec2(0.0, 1.0);
uniform vec2 inverse_origin = vec2(0.0);
uniform float tile_size = 32.0;
// First cell and size, in cells, of the area the depth map covers.
uniform vec2 map_origin = vec2(0.0);
uniform vec2 map_size = vec2(1.0);
// Normalized depth that stays untouched, and the one where the art is fully gone.
uniform float clear_depth : hint_range(0.0, 1.0) = 0.2;
uniform float hidden_depth : hint_range(0.0, 1.0) = 0.95;
uniform vec3 mist_color : source_color = vec3(0.17, 0.20, 0.27);
uniform float haze_strength : hint_range(0.0, 1.0) = 0.75;
// Fraction of the gradient that the wisps can pull toward the entrance.
uniform float wisp_strength : hint_range(0.0, 0.6) = 0.3;
// Local units covered by one repeat of the noise texture.
uniform float noise_scale = 300.0;
uniform vec2 drift_speed = vec2(0.018, 0.011);

varying vec2 local_position;

void vertex() {
	vec2 canvas = (MODEL_MATRIX * vec4(VERTEX, 0.0, 1.0)).xy;
	local_position = inverse_x * canvas.x + inverse_y * canvas.y + inverse_origin;
}

void fragment() {
	vec2 map_uv = (local_position / tile_size - map_origin) / map_size;
	float distance_in = texture(depth_map, map_uv).r;
	float depth = clamp((distance_in - clear_depth) / max(hidden_depth - clear_depth, 0.001), 0.0, 1.0);
	float noise = texture(noise_texture, local_position / noise_scale + TIME * drift_speed).r;
	// Noise only adds depth, and none at the entrance.
	depth = clamp(depth + noise * wisp_strength * smoothstep(0.0, 0.4, depth), 0.0, 1.0);

	float haze = smoothstep(0.0, 0.7, depth) * haze_strength;
	COLOR.rgb = mix(COLOR.rgb, mist_color * mix(0.75, 1.25, noise), haze);
	COLOR.a *= 1.0 - smoothstep(0.3, 1.0, depth);
}
