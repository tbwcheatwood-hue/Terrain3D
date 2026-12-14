// Copyright © 2023-2026 Cory Petkovsek, Roope Palmroos, and Contributors.

R"(

//INSERT: LOD_MORPH_UNIFORMS
#define LOD_MORPH
uniform float _lod_morph_range : hint_range(0.0, 1.0, 0.01) = 0.15;
uniform float _lod_skirt_depth : hint_range(0.0, 16.0, 0.05) = 0.25;

//INSERT: LOD_MORPH_FUNCTIONS
float compute_lod_morph_weight(vec2 world_xz, vec2 target_xz, float mesh_size,
		float inv_scale, float vertex_morph_weight, float morph_range) {
	float safe_range = clamp(morph_range, 0.001, 1.0);
	float max_xz = max(abs(world_xz.x - target_xz.x), abs(world_xz.y - target_xz.y));
	float ring_norm = clamp((max_xz * inv_scale - mesh_size) / max(mesh_size, 1.0), 0.0, 1.0);
	float ring_morph = smoothstep(1.0 - safe_range, 1.0, ring_norm);
	return clamp(max(ring_morph, vertex_morph_weight * ring_morph), 0.0, 1.0);
}

float apply_lod_height_morph(float fine_height, float coarse_height,
		float morph_weight, float edge_skirt_flag,
		float lod_scale, float skirt_depth) {
	float morphed = mix(fine_height, coarse_height, clamp(morph_weight, 0.0, 1.0));
	float skirt_offset = step(0.5, edge_skirt_flag) * skirt_depth * max(lod_scale, 1.0);
	return morphed - skirt_offset;
}

//INSERT: LOD_MORPH_VERTEX
		{
			float active_morph_range = (INSTANCE_CUSTOM.y > 0.0) ? INSTANCE_CUSTOM.y : _lod_morph_range;
			vec2 morph_v_xz = v_vertex.xz;
			vec2 morph_t_xz = _target_pos.xz;
			float morph_mesh_size = _mesh_size;
			float morph_color_r = COLOR.r;
			float morph_color_g = COLOR.g;
			float morph_skirt_depth = _lod_skirt_depth;
			float lod_morph_w = compute_lod_morph_weight(morph_v_xz, morph_t_xz, morph_mesh_size,
					inv_scale, morph_color_r, active_morph_range);
			float coarse_h = h;
			if (scale < _vertex_spacing) {
				coarse_h = interpolated_height(end_pos);
			} else {
				ivec3 morph_coord = get_index_coord(end_pos);
				coarse_h = (morph_coord.z >= 0) ? texelFetch(_height_maps, morph_coord, 0).r : h;
			}
			h = apply_lod_height_morph(h, coarse_h, lod_morph_w, morph_color_g, scale, morph_skirt_depth);
		}

)"
