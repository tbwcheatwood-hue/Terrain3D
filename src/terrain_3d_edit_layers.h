// Copyright © 2023-2026 Cory Petkovsek, Roope Palmroos, and Contributors.

#ifndef TERRAIN3D_EDIT_LAYERS_H
#define TERRAIN3D_EDIT_LAYERS_H

#include <cstdint>
#include <unordered_map>
#include <unordered_set>
#include <vector>

#include <godot_cpp/variant/packed_float32_array.hpp>
#include <godot_cpp/variant/rect2i.hpp>
#include <godot_cpp/variant/string.hpp>
#include <godot_cpp/variant/typed_array.hpp>
#include <godot_cpp/variant/vector2i.hpp>

#include "constants.h"
#include "terrain_3d_interfaces.h"
#include "terrain_3d_region.h"

class Terrain3D;

class Terrain3DEditLayerStack {
	CLASS_NAME_STATIC("Terrain3DEditLayerStack");

public:
	static constexpr int TILE_SIZE = 32;
	static constexpr size_t MAX_HISTORY = 128;

	enum BlendMode : int32_t {
		BLEND_ADD = 0,
		BLEND_SUBTRACT = 1,
		BLEND_REPLACE = 2,
		BLEND_MIN = 3,
		BLEND_MAX = 4,
	};

	struct RegionLayerData {
		int region_size = 0;
		PackedFloat32Array height_delta;
		PackedFloat32Array mask;
	};

	struct EditLayer {
		int id = -1;
		String name;
		BlendMode blend_mode = BLEND_ADD;
		float opacity = 1.0f;
		bool visible = true;
		std::unordered_map<Vector2i, RegionLayerData, Vector2iHash> regions;
	};

	struct RegionPatch {
		Vector2i region_loc = V2I_ZERO;
		Rect2i rect;
		int region_size = 0;
		PackedFloat32Array before_delta;
		PackedFloat32Array after_delta;
		PackedFloat32Array before_mask;
		PackedFloat32Array after_mask;
	};

	struct EditCommand {
		enum Type {
			CMD_REGION_DELTA,
			CMD_LAYER_VISIBLE,
			CMD_LAYER_OPACITY,
			CMD_LAYER_BLEND,
			CMD_LAYER_REMOVE,
		};
		Type type = CMD_REGION_DELTA;
		int layer_id = -1;
		int layer_index = -1;
		std::vector<RegionPatch> patches;
		bool old_visible = true;
		bool new_visible = true;
		float old_opacity = 1.0f;
		float new_opacity = 1.0f;
		BlendMode old_blend_mode = BLEND_ADD;
		BlendMode new_blend_mode = BLEND_ADD;
		EditLayer removed_layer;
	};

private:
	int _next_layer_id = 0;
	std::vector<EditLayer> _layers;
	std::unordered_map<Vector2i, PackedFloat32Array, Vector2iHash> _base_snapshots;
	std::unordered_map<Vector2i, std::unordered_set<Vector2i, Vector2iHash>, Vector2iHash> _dirty_tiles;

	std::vector<EditCommand> _undo_stack;
	std::vector<EditCommand> _redo_stack;
	TypedArray<Rect2i> _last_baked_rects;

	int _find_layer_index(int p_layer_id) const;
	void _push_command(EditCommand &&p_cmd);
	void _mark_region_layer_dirty(const EditLayer &p_layer, int p_region_size);
	void _apply_patch_set(EditLayer &p_layer, const std::vector<RegionPatch> &p_patches, bool p_use_after);
	static PackedFloat32Array _extract_rect(const PackedFloat32Array &p_buf, int p_rsize, const Rect2i &p_rect);
	static void _write_rect(PackedFloat32Array &r_buf, int p_rsize, const Rect2i &p_rect, const PackedFloat32Array &p_patch);

public:
	Terrain3DEditLayerStack() = default;
	~Terrain3DEditLayerStack() = default;

	int add_layer(const String &p_name, int p_blend_mode = BLEND_ADD, float p_opacity = 1.0f);
	bool remove_layer(int p_layer_id);
	bool has_layer(int p_layer_id) const { return _find_layer_index(p_layer_id) >= 0; }
	int get_layer_count() const { return int(_layers.size()); }

	bool set_layer_visible(int p_layer_id, bool p_visible);
	bool is_layer_visible(int p_layer_id) const;
	bool set_layer_opacity(int p_layer_id, float p_opacity);
	float get_layer_opacity(int p_layer_id) const;
	bool set_layer_blend_mode(int p_layer_id, int p_blend_mode);

	bool ensure_base_snapshot(const Vector2i &p_region_loc, const Ref<Terrain3DRegion> &p_region);
	void invalidate_base_snapshot(const Vector2i &p_region_loc);
	void invalidate_base_snapshots();

	bool get_composited_heights(const Vector2i &p_region_loc, const Ref<Terrain3DRegion> &p_region, int p_up_to_layer_id, PackedFloat32Array &r_out);
	bool prepare_region_patch(
			int p_layer_id,
			const Vector2i &p_region_loc,
			int p_region_size,
			const Rect2i &p_rect,
			const PackedFloat32Array &p_src_heights,
			const PackedFloat32Array &p_dst_heights,
			int p_op_blend_mode,
			RegionPatch &r_patch,
			const PackedFloat32Array *p_explicit_mask = nullptr);
	bool record_region_edit(
			int p_layer_id,
			const Vector2i &p_region_loc,
			int p_region_size,
			const Rect2i &p_rect,
			const PackedFloat32Array &p_src_heights,
			const PackedFloat32Array &p_dst_heights,
			int p_op_blend_mode,
			const PackedFloat32Array *p_explicit_mask = nullptr);
	bool commit_multi_region_edit(int p_layer_id, std::vector<RegionPatch> &&p_patches);

	void mark_dirty_rect(const Vector2i &p_region_loc, int p_region_size, const Rect2i &p_rect);
	bool has_dirty_tiles() const { return !_dirty_tiles.empty(); }

	bool undo();
	bool redo();
	void clear_history();

	int bake_dirty_tiles(Terrain3D *p_terrain);
	TypedArray<Rect2i> get_last_baked_rects() const { return _last_baked_rects; }
};

#endif // TERRAIN3D_EDIT_LAYERS_H
