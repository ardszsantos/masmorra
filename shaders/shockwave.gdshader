// Screen-space shockwave distortion, adapted from "2D Shockwave / Ripple Distortion"
// on godotshaders.com (MIT license). The screen texture uses filter_linear because
// screen mipmaps are unavailable in the Compatibility renderer.
shader_type canvas_item;

uniform sampler2D screen_texture : hint_screen_texture, filter_linear;
uniform vec2 center = vec2(0.5, 0.5);
uniform float progress : hint_range(0.0, 1.0) = 0.35;
uniform float max_radius : hint_range(0.05, 2.0) = 0.8;
uniform float thickness : hint_range(0.005, 0.5) = 0.08;
uniform float strength : hint_range(-0.2, 0.2) = 0.04;
uniform float chromatic : hint_range(0.0, 1.0) = 0.3;
uniform bool fade_out = true;
uniform vec4 ring_tint : source_color = vec4(1.0, 1.0, 1.0, 0.0);

void fragment() {
	vec2 suv = SCREEN_UV;
	float aspect = SCREEN_PIXEL_SIZE.y / SCREEN_PIXEL_SIZE.x;
	vec2 d = suv - center;
	d.x *= aspect;
	float dist = length(d);
	float radius = progress * max_radius;
	float x = (dist - radius) / max(thickness, 0.0001);
	float ring = 1.0 - smoothstep(0.0, 1.0, abs(x));
	float fade = fade_out ? (1.0 - progress) : 1.0;
	float amount = ring * strength * fade;
	vec2 dir = dist > 0.0001 ? d / dist : vec2(0.0);
	dir.x /= aspect;
	vec2 off = -dir * amount;
	vec3 col;
	if (chromatic > 0.0) {
		vec2 ca = off * chromatic;
		col.r = texture(screen_texture, suv + off + ca).r;
		col.g = texture(screen_texture, suv + off).g;
		col.b = texture(screen_texture, suv + off - ca).b;
	} else {
		col = texture(screen_texture, suv + off).rgb;
	}
	col = mix(col, ring_tint.rgb, ring * ring_tint.a * fade);
	COLOR = vec4(col, 1.0);
}
