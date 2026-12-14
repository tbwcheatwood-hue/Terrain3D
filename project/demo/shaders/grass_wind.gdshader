// Copyright © 2023-2026 Cory Petkovsek, Roope Palmroos, and Contributors.
// Wind animated grass blades for the FoliageScatter instancer.
// All motion is computed in vertex(); no texture and no CPU work per frame.

shader_type spatial;
render_mode cull_disabled, diffuse_burley, specular_schlick_ggx;

uniform vec3 grass_base_color : source_color = vec3(0.085, 0.135, 0.040);
uniform vec3 grass_tip_color : source_color = vec3(0.330, 0.420, 0.130);
uniform float wind_strength : hint_range(0.0, 1.5, 0.01) = 0.20;
uniform float wind_speed : hint_range(0.0, 8.0, 0.01) = 1.5;
uniform vec2 wind_direction = vec2(1.0, 0.35);
uniform float wind_scale : hint_range(0.01, 2.0, 0.01) = 0.35;
uniform float wind_gust : hint_range(0.0, 1.0, 0.01) = 0.35;
uniform float translucency : hint_range(0.0, 1.0, 0.01) = 0.35;

varying float blade_height;
varying float wind_bend;

void vertex() {
	// VERTEX.y is 0 at the blade root and blade_height at the tip.
	float h = clamp(VERTEX.y, 0.0, 1.0);
	blade_height = h;

	vec3 world = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	vec2 dir = normalize(wind_direction);
	vec3 local_dir = normalize(inverse(mat3(MODEL_MATRIX)) * vec3(dir.x, 0.0, dir.y));

	float phase = dot(world.xz, vec2(wind_scale, wind_scale * 0.7));
	float gust = sin(TIME * wind_speed + phase) * 0.6
			+ sin(TIME * wind_speed * 2.37 + phase * 1.9) * 0.4;
	float bend = pow(h, 1.6) * wind_strength * (0.7 + gust * wind_gust);
	wind_bend = bend;

	VERTEX -= local_dir * bend;
	VERTEX.y -= bend * bend * 0.5;
	NORMAL = normalize(NORMAL + local_dir * bend * 0.9);
}

void fragment() {
	float h = clamp(blade_height, 0.0, 1.0);
	vec3 grass = mix(grass_base_color, grass_tip_color, h * 0.9);
	ALBEDO = clamp(grass * COLOR.rgb, vec3(0.0), vec3(1.0));
	ROUGHNESS = mix(0.95, 0.78, h);
	SPECULAR = 0.12;
	BACKLIGHT = grass_tip_color * translucency;
	AO = mix(0.55, 1.0, h);
	AO_LIGHT_AFFECT = 0.25;
}
