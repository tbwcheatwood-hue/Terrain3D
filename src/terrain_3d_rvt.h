// Copyright © 2023-2026 Cory Petkovsek, Roope Palmroos, and Contributors.

#ifndef TERRAIN3D_RVT_H
#define TERRAIN3D_RVT_H

#include <cstdint>
#include <unordered_map>
#include <vector>

#include <godot_cpp/classes/image.hpp>
#include <godot_cpp/classes/image_texture.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/vector2i.hpp>
#include <godot_cpp/variant/vector3.hpp>
#include <godot_cpp/variant/vector4.hpp>

#include "constants.h"
#include "terrain_3d_assets.h"
#include "terrain_3d_interfaces.h"

class Terrain3DData;
class Terrain3DTelemetry;

class Terrain3DRvtCache {
	CLASS_NAME_STATIC("Terrain3DRvtCache");

public:
	static constexpr int TILE_SIZE = Terrain3DShaderContract::RVT_TILE_SIZE;
	static constexpr int DEFAULT_ATLAS_GRID = 8;
	static constexpr int INDIRECTION_SIZE = 32;
	static constexpr real_t DEFAULT_TILE_WORLD_SIZE = 64.0f;

private:
	struct SlotEntry {
		Terrain3DTileId tile_id;
		Vector2i slot_coords = V2I_ZERO;
		Vector2i global_tile_coords = V2I_ZERO;
		real_t world_x0 = 0.0f;
		real_t world_z0 = 0.0f;
		real_t world_span = DEFAULT_TILE_WORLD_SIZE;
		uint64_t last_used = 0;
		bool occupied = false;
	};

	struct CachedCpuAsset {
		Color albedo_color = COLOR_WHITE;
		real_t roughness_mod = 0.0f;
		real_t ao_strength = 0.5f;
		real_t uv_scale = 0.1f;
		Ref<Image> albedo_img;
		Ref<Image> normal_img;
		const uint8_t *albedo_ptr = nullptr;
		const uint8_t *normal_ptr = nullptr;
		int albedo_w = 0;
		int albedo_h = 0;
		int normal_w = 0;
		int normal_h = 0;
	};

	int _atlas_grid_size = DEFAULT_ATLAS_GRID;
	real_t _tile_world_size = DEFAULT_TILE_WORLD_SIZE;
	bool _atlas_allocated = false;

	std::vector<SlotEntry> _slots;
	std::vector<int> _free_slots;
	std::unordered_map<Terrain3DTileId, int, Terrain3DTileIdHash> _tile_to_slot;

	Vector2i _indirection_origin = Vector2i(-INDIRECTION_SIZE / 2, -INDIRECTION_SIZE / 2);
	bool _atlas_dirty = false;
	bool _indirection_dirty = false;

	uint64_t _access_counter = 0;
	uint64_t _hits = 0;
	uint64_t _misses = 0;
	uint64_t _evictions = 0;
	uint64_t _invalidations = 0;
	uint64_t _bakes = 0;

	Ref<Image> _albedo_atlas_img;
	Ref<Image> _normal_atlas_img;
	Ref<Image> _indirection_img;
	Ref<ImageTexture> _albedo_atlas_tex;
	Ref<ImageTexture> _normal_atlas_tex;
	Ref<ImageTexture> _indirection_tex;
	Ref<ImageTexture> _dummy_tex;

	PackedByteArray _scratch_albedo;
	PackedByteArray _scratch_normal;

	void _ensure_dummy();
	void _set_indirection_entry(const Vector2i &p_global_tile, const Vector2i &p_slot_coords, bool p_valid);
	void _rebuild_indirection_window();
	int _allocate_slot();
	void _compute_tile_world_bounds(const Terrain3DTileId &p_tile_id, const Terrain3DData *p_data,
			real_t &r_x0, real_t &r_z0, real_t &r_span, Vector2i &r_global_tile) const;
	void _prepare_cpu_assets(const Ref<Terrain3DAssets> &p_assets, std::vector<CachedCpuAsset> &r_out) const;
	void _bake_tile(const SlotEntry &p_slot, const Terrain3DData *p_data, const std::vector<CachedCpuAsset> &p_assets);

public:
	Terrain3DRvtCache() = default;
	~Terrain3DRvtCache();

	void initialize(const int p_atlas_grid = DEFAULT_ATLAS_GRID, const real_t p_tile_world_size = DEFAULT_TILE_WORLD_SIZE);
	void destroy();
	void ensure_allocated();

	void set_tile_world_size(const real_t p_size);
	real_t get_tile_world_size() const { return _tile_world_size; }
	int get_atlas_grid_size() const { return _atlas_grid_size; }
	int get_capacity() const { return _atlas_grid_size * _atlas_grid_size; }
	int get_resident_tile_count() const { return static_cast<int>(_tile_to_slot.size()); }

	bool has_tile(const Terrain3DTileId &p_tile_id) const;
	bool request_tile(const Terrain3DTileId &p_tile_id, const Terrain3DData *p_data,
			const Ref<Terrain3DAssets> &p_assets, Terrain3DTelemetry *p_telemetry, bool p_upload_immediately = true);
	int update_for_position(const Vector3 &p_world_pos, const real_t p_radius, const int p_lod,
			const Terrain3DData *p_data, const Ref<Terrain3DAssets> &p_assets,
			Terrain3DTelemetry *p_telemetry, const int p_max_bakes = 8);
	void flush_uploads();

	int invalidate_region(const Terrain3DDirtyRegionEvent &p_event);
	void invalidate_all();

	RID get_albedo_atlas_rid() const;
	RID get_normal_atlas_rid() const;
	RID get_indirection_rid() const;
	Vector4 get_rvt_params() const;
	Vector4 get_indirection_params() const;
	Dictionary get_stats() const;
};

#endif // TERRAIN3D_RVT_H
