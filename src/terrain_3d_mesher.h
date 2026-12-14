// Copyright © 2023-2026 Cory Petkovsek, Roope Palmroos, and Contributors.

#ifndef TERRAIN3D_MESHER_CLASS_H
#define TERRAIN3D_MESHER_CLASS_H

#include <array>
#include <vector>

#include <godot_cpp/variant/aabb.hpp>
#include <godot_cpp/variant/color.hpp>
#include <godot_cpp/variant/plane.hpp>
#include <godot_cpp/variant/transform3d.hpp>

#include "constants.h"

class Terrain3D;

class Terrain3DMesher {
	CLASS_NAME_STATIC("Terrain3DMesher");

public: // Constants
	enum MeshType {
		TILE,
		EDGE_A,
		EDGE_B,
		FILL_A,
		FILL_B,
		STANDARD_TRIM_A,
		STANDARD_TRIM_B,
		STANDARD_TILE,
		STANDARD_EDGE_A,
		STANDARD_EDGE_B,
	};
	static constexpr int MESH_TYPE_COUNT = 10;

private:
	struct MultiMeshBatch {
		RID multimesh;
		RID instance;
		int capacity = 0;
		int visible_count = 0;
		AABB local_mesh_aabb;
	};

	struct ClipmapSegment {
		MeshType mesh_type = TILE;
		int lod = 0;
		Vector2i grid_size = V2I_ZERO;
		Transform3D transform;
		Color custom_data = COLOR_BLACK;
		AABB world_aabb;
	};

	Terrain3D *_terrain = nullptr;
	RID _scenario = RID();
	Vector2 _last_target_position = V2_MAX;

	Array _mesh_rids;
	std::array<MultiMeshBatch, MESH_TYPE_COUNT> _batches;
	std::vector<ClipmapSegment> _segments;
	std::vector<AABB> _lod_ring_aabbs;
	std::vector<std::pair<int, int>> _lod_segment_ranges; // [start, end) per LOD

	// Mesh offset data
	// LOD0 only
	PackedVector3Array _trim_a_pos;
	PackedVector3Array _trim_b_pos;
	PackedVector3Array _tile_pos_lod_0;
	// LOD1 +
	PackedVector3Array _fill_a_pos;
	PackedVector3Array _fill_b_pos;
	PackedVector3Array _tile_pos;
	// All LOD Levels
	real_t _offset_a = 0.f;
	real_t _offset_b = 0.f;
	real_t _offset_c = 0.f;
	PackedVector3Array _edge_pos;

	RID _material;
	int _tessellation_level = 0;
	int _lods = 0;
	int _mesh_size = 0;
	real_t _vertex_spacing = 1.f;
	uint32_t _render_layers = 1u; // Bit 1 only

	// LOD transition, morph, and culling parameters
	real_t _lod_distance_scale = 1.0f;
	real_t _lod_morph_range = 0.15f;
	real_t _ocean_cull_height = 0.0f;
	real_t _subwater_cull_margin = 2.0f;
	Vector2 _vertical_bounds = Vector2(-1.f, 1.f);

	// Cached draw metrics
	int _last_batched_draw_calls = 0;
	int _last_visible_segments = 0;
	int _last_culled_segments = 0;

	void _generate_mesh_types();
	RID _generate_mesh(const Vector2i &p_size, const bool p_standard_grid = false);
	RID _instantiate_mesh(const PackedVector3Array &p_vertices, const PackedInt32Array &p_indices,
			const PackedColorArray &p_colors, const AABB &p_aabb);
	void _generate_clipmap();
	void _generate_offset_data();
	void _rebuild_segment_bounds();
	void _cull_and_upload_batches();

	void _clear_clipmap();
	void _clear_mesh_types();

	bool _is_ocean_mesher() const;
	Vector2i _get_mesh_grid_size(const MeshType p_type) const;

public:
	Terrain3DMesher() {}
	~Terrain3DMesher() { destroy(); }

	void initialize(Terrain3D *p_terrain, const int p_mesh_size, const int p_lods, const int p_tessellation_level,
			const real_t p_vertex_spacing, const RID &p_material, const uint32_t p_render_layers);
	void destroy();

	void snap();
	void refresh_culling() { _cull_and_upload_batches(); }
	void reset_target_position() { _last_target_position = V2_MAX; }
	void update();
	void update_aabbs(const real_t p_cull_margin = -1.f, const Vector2 &p_height_range = V2_MAX);

	void set_material(const RID &p_material);
	RID get_material() const { return _material; }
	void set_lods(const int p_lods) { _lods = p_lods; }
	int get_lods() const { return _lods; }
	void set_tessellation_level(const int p_level) { _tessellation_level = p_level; }
	int get_tessellation_level() const { return _tessellation_level; }
	void set_mesh_size(const int p_size) { _mesh_size = p_size; }
	int get_mesh_size() const { return _mesh_size; }
	void set_vertex_spacing(const real_t p_spacing) { _vertex_spacing = p_spacing; }
	real_t get_vertex_spacing() const { return _vertex_spacing; }
	void set_render_layers(const uint32_t p_layers) { _render_layers = p_layers; }
	uint32_t get_render_layers() const { return _render_layers; }

	void set_lod_distance_scale(const real_t p_scale);
	real_t get_lod_distance_scale() const { return _lod_distance_scale; }
	void set_lod_morph_range(const real_t p_range);
	real_t get_lod_morph_range() const { return _lod_morph_range; }
	void set_ocean_cull_height(const real_t p_height) { _ocean_cull_height = p_height; }
	real_t get_ocean_cull_height() const { return _ocean_cull_height; }
	void set_subwater_cull_margin(const real_t p_margin) { _subwater_cull_margin = MAX(p_margin, 0.0f); }
	real_t get_subwater_cull_margin() const { return _subwater_cull_margin; }

	int get_batched_draw_call_count() const { return _last_batched_draw_calls; }
	int get_visible_segment_count() const { return _last_visible_segments; }
	int get_culled_segment_count() const { return _last_culled_segments; }
};

#endif // TERRAIN3D_MESHER_CLASS_H
