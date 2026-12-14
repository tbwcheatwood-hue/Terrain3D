// Copyright © 2023-2026 Cory Petkovsek, Roope Palmroos, and Contributors.

R"(

//INSERT: RVT_UNIFORMS
group_uniforms private;
uniform bool _rvt_enabled = false;
uniform highp sampler2D _rvt_albedo_atlas : source_color, filter_linear, repeat_disable;
uniform highp sampler2D _rvt_normal_atlas : hint_normal, filter_linear, repeat_disable;
uniform highp sampler2D _rvt_indirection : filter_nearest, repeat_disable;
uniform vec4 _rvt_params = vec4(64.0, 8.0, 0.125, 0.001953125);
uniform vec4 _rvt_indirection_params = vec4(-16.0, -16.0, 32.0, 0.03125);
group_uniforms;

//INSERT: RVT_FUNCTIONS
bool sample_rvt_cache(const vec2 world_xz, out vec4 out_albedo_rough, out vec4 out_normal_ao) {
	out_albedo_rough = vec4(0.0);
	out_normal_ao = vec4(0.5, 0.5, 1.0, 1.0);
	if (!_rvt_enabled) {
		return false;
	}
	float tile_world = max(_rvt_params.x, 1e-4);
	vec2 tile_coord = floor(world_xz / tile_world);
	vec2 rel = tile_coord - _rvt_indirection_params.xy;
	float ind_size = _rvt_indirection_params.z;
	if (rel.x < 0.0 || rel.y < 0.0 || rel.x >= ind_size || rel.y >= ind_size) {
		return false;
	}
	vec2 ind_uv = (rel + 0.5) * _rvt_indirection_params.w;
	vec4 page = textureLod(_rvt_indirection, ind_uv, 0.0);
	if (page.a < 0.5) {
		return false;
	}
	float inv_grid = _rvt_params.z;
	float inset = _rvt_params.w;
	vec2 slot = floor(page.rg * 255.0 + 0.5);
	vec2 local_uv = clamp(fract(world_xz / tile_world), vec2(inset), vec2(1.0 - inset));
	vec2 atlas_uv = (slot + local_uv) * inv_grid;
	out_albedo_rough = textureLod(_rvt_albedo_atlas, atlas_uv, 0.0);
	out_normal_ao = textureLod(_rvt_normal_atlas, atlas_uv, 0.0);
	return true;
}

//INSERT: RVT_FRAGMENT
	{
		vec4 __rvt_alb_rgh;
		vec4 __rvt_nrm_ao;
		if (sample_rvt_cache(v_vertex.xz, __rvt_alb_rgh, __rvt_nrm_ao)) {
			rvt_hit = true;
			mat.albedo_height = vec4(__rvt_alb_rgh.rgb, 1.0);
			vec3 __rvt_nrm = fma(__rvt_nrm_ao.rgb, vec3(2.0), vec3(-1.0));
			mat.normal_rough = vec4(__rvt_nrm.x, __rvt_nrm.z, __rvt_nrm.y, __rvt_alb_rgh.a);
			mat.normal_map_depth = 1.0;
			mat.ao = __rvt_nrm_ao.a;
			mat.ao_affect = 0.5;
			mat.total_weight = 1.0;
			color_map = COLOR_MAP_DEF;
		}
	}

)"
