// Copyright © 2023-2026 Cory Petkovsek, Roope Palmroos, and Contributors.

R"(

//INSERT: LOD_MORPH_UNIFORMS
#define LOD_MORPH
uniform float _lod_morph_range : hint_range(0.0, 1.0, 0.01) = 0.15;
uniform float _lod_skirt_depth : hint_range(0.0, 16.0, 0.05) = 0.25;

//INSERT: LOD_MORPH_FUNCTIONS
float compute_lod_morph_weight(const vec2 world_xz, const vec2 target_xz, const float mesh_size,
		const float inv_scale, const float vertex_morph_weight, const float morph_range) {
	float safe_range = clamp(morph_range, 0.001, 1.0);
	float max_xz = max(abs(world_xz.x - target_xz.x), abs(world_xz.y - target_xz.y));
	float ring_norm = clamp((max_xz * inv_scale - mesh_size) / max(mesh_size, 1.0), 0.0, 1.0);
	float ring_morph = smoothstep(1.0 - safe_range, 1.0, ring_norm);
	return clamp(max(ring_morph, vertex_morph_weight * ring_morph), 0.0, 1.0);
}

float apply_lod_height_morph(const float fine_height, const float coarse_height,
		const float morph_weight, const float edge_skirt_flag,
		const float lod_scale, const float skirt_depth) {
	float morphed = mix(fine_height, coarse_height, clamp(morph_weight, 0.0, 1.0));
	float skirt_offset = step(0.5, edge_skirt_flag) * skirt_depth * max(lod_scale, 1.0);
	return morphed - skirt_offset;
}

//INSERT: LOD_MORPH_VERTEX
		{
			float active_morph_range = (INSTANCE_CUSTOM.y > 0.0) ? INSTANCE_CUSTOM.y : _lod_morph_range;
			float lod_morph_w = compute_lod_morph_weight(v_vertex.xz, _target_pos.xz, _mesh_size,
					inv_scale, COLOR.r, active_morph_range);
			float coarse_h = texelFetch(_height_maps, get_index_coord(end_pos), 0).r;
			h = apply_lod_height_morph(h, coarse_h, lod_morph_w, COLOR.g, scale, _lod_skirt_depth);
		}

)"
