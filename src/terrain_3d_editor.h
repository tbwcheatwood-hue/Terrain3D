// Copyright © 2023-2026 Cory Petkovsek, Roope Palmroos, and Contributors.

#ifndef TERRAIN3D_EDITOR_CLASS_H
#define TERRAIN3D_EDITOR_CLASS_H

#include "constants.h"
#include <godot_cpp/classes/image.hpp>
#include <godot_cpp/classes/image_texture.hpp>

#include "terrain_3d.h"
#include "terrain_3d_edit_layers.h"
#include "terrain_3d_gpu_editor.h"
#include "terrain_3d_region.h"

class Terrain3D;

class Terrain3DEditor : public Object {
	GDCLASS(Terrain3DEditor, Object);
	CLASS_NAME();

public: // Constants
	enum Tool {
		REGION,
		SCULPT,
		HEIGHT,
		TEXTURE,
		COLOR,
		ROUGHNESS,
		AUTOSHADER,
		HOLES,
		NAVIGATION,
		INSTANCER,
		ANGLE, // used for picking, TODO change to a picking tool
		SCALE, // used for picking
		TOOL_MAX,
	};

	static inline const char *TOOLNAME[] = {
		"Region",
		"Sculpt",
		"Height",
		"Texture",
		"Color",
		"Roughness",
		"Auto Shader",
		"Holes",
		"Navigation",
		"Instancer",
		"Angle",
		"Scale",
		"TOOL_MAX",
	};

	enum Operation {
		ADD,
		SUBTRACT,
		REPLACE,
		AVERAGE,
		GRADIENT,
		ERODE,
		OP_MAX,
	};

	static inline const char *OPNAME[] = {
		"Add",
		"Subtract",
		"Replace",
		"Average",
		"Gradient",
		"Erode",
		"OP_MAX",
	};

	enum AverageMode {
		AVG_HEIGHT,
		AVG_BLEND,
		AVG_ROUGHNESS,
	};

private:
	static inline const int ERODE_RADIUS = 3; // Vertices around each brush vertex that erode reads

	Terrain3D *_terrain = nullptr;

	// Painter settings & variables
	Tool _tool = REGION;
	Operation _operation = ADD;
	Dictionary _brush_data;
	Vector3 _operation_position = V3_ZERO;
	Vector3 _operation_movement = V3_ZERO;
	Array _operation_movement_history;
	bool _is_operating = false;
	uint64_t _last_region_bounds_error = 0;
	TypedArray<Terrain3DRegion> _original_regions; // Queue for undo
	TypedArray<Terrain3DRegion> _edited_regions; // Queue for redo
	TypedArray<Vector2i> _added_removed_locations; // Queue for added/removed locations
	AABB _modified_area;
	Dictionary _undo_data; // See _get_undo_data for definition
	uint64_t _last_pen_tick = 0;

	// GPU Editing & Non-Destructive Layer Stack
	Terrain3DGpuEditor *_gpu_editor = nullptr;
	Terrain3DEditLayerStack *_edit_layers = nullptr;
	TypedArray<Rect2i> _last_dirty_rects;

	bool _dispatch_gpu_height_edit(
			const Terrain3DGpuEditParams &p_base_params,
			const Vector2 &p_world_center_xz,
			const Vector2 &p_world_min_xz,
			const Vector2 &p_world_max_xz,
			const PackedFloat32Array &p_brush_alpha,
			const PackedFloat32Array &p_spline_vec4s,
			int p_iterations,
			int p_layer_id,
			int p_op_blend_mode,
			const PackedVector3Array *p_spline_points = nullptr);

	void _send_region_aabb(const Vector2i &p_region_loc, const Vector2 &p_height_range = V2_ZERO);
	Ref<Terrain3DRegion> _operate_region(const Vector2i &p_region_loc);
	void _operate_map(const Vector3 &p_global_position, const real_t p_camera_direction);
	MapType _get_map_type() const;
	bool _is_in_bounds(const Point2i &p_pixel, const Point2i &p_size) const;
	Vector2 _get_rotated_uv(const Vector2 &p_uv, const real_t p_angle) const;
	void _store_undo();
	void _apply_undo(const Dictionary &p_data);
	float _average(const AverageMode p_mode, const Vector3 &p_global_position, const float p_base, const float p_nan_val = 0.f, bool p_alt = false) const;
	Color _average(const Vector3 &p_global_position, const Color &p_base) const;
	real_t _erode(const PackedRealArray &p_heights, const Rect2i &p_rect, const Vector2i &p_vgrid, const real_t p_base, const real_t p_weight) const;

public:
	Terrain3DEditor();
	~Terrain3DEditor();

	void set_terrain(Terrain3D *p_terrain);
	Terrain3D *get_terrain() const { return _terrain; }

	void set_brush_data(const Dictionary &p_data);
	Dictionary get_brush_data() const { return _brush_data; }
	void set_tool(const Tool p_tool);
	Tool get_tool() const { return _tool; }
	void set_operation(const Operation p_operation);
	Operation get_operation() const { return _operation; }

	void start_operation(const Vector3 &p_global_position);
	bool is_operating() const { return _is_operating; }
	void operate(const Vector3 &p_global_position, const real_t p_camera_direction);
	void backup_region(const Ref<Terrain3DRegion> &p_region);
	void stop_operation();

	// GPU Compute Editing & Edit Layer Stack
	void set_gpu_compute_enabled(const bool p_enabled);
	bool is_gpu_compute_active();
	bool gpu_sculpt(const Vector3 &p_pos, const float p_radius, const float p_strength, const int p_op, const float p_target_height = 0.0f, const int p_layer_id = -1);
	bool gpu_erode(const Vector3 &p_pos, const float p_radius, const float p_strength, const int p_iterations = 4, const float p_talus_angle = 35.0f, const int p_layer_id = -1);
	bool gpu_splat(const Vector3 &p_pos, const float p_radius, const float p_strength, const int p_texture_id, const int p_op = 0);

	int add_edit_layer(const String &p_name, const int p_blend_mode = 0, const float p_opacity = 1.0f);
	bool remove_edit_layer(const int p_layer_id);
	bool set_layer_visible(const int p_layer_id, const bool p_visible);
	bool set_layer_opacity(const int p_layer_id, const float p_opacity);
	int get_layer_count() const;
	bool undo_layer_edit();
	bool redo_layer_edit();
	int bake_edit_layers();

	bool apply_alpha_stamp(const Vector3 &p_pos, const Ref<Image> &p_alpha_img, const float p_radius, const float p_strength, const float p_angle = 0.0f, const int p_layer_id = -1);
	bool apply_spline_deformation(const PackedVector3Array &p_points, const float p_width, const float p_falloff, const float p_height_offset, const int p_blend_mode = 2, const int p_layer_id = -1);
	TypedArray<Rect2i> get_last_dirty_rects() const { return _last_dirty_rects; }

protected:
	static void _bind_methods();
};

VARIANT_ENUM_CAST(Terrain3DEditor::Operation);
VARIANT_ENUM_CAST(Terrain3DEditor::Tool);

// Inline functions

inline MapType Terrain3DEditor::_get_map_type() const {
	switch (_tool) {
		case SCULPT:
		case HEIGHT:
		case INSTANCER:
			return TYPE_HEIGHT;
			break;
		case TEXTURE:
		case AUTOSHADER:
		case HOLES:
		case NAVIGATION:
		case ANGLE:
		case SCALE:
			return TYPE_CONTROL;
			break;
		case COLOR:
		case ROUGHNESS:
			return TYPE_COLOR;
			break;
		default:
			return TYPE_MAX;
	}
}

inline bool Terrain3DEditor::_is_in_bounds(const Point2i &p_pixel, const Point2i &p_size) const {
	bool positive = p_pixel.x >= 0 && p_pixel.y >= 0;
	bool less_than_max = p_pixel.x < p_size.x && p_pixel.y < p_size.y;
	return positive && less_than_max;
}

inline Vector2 Terrain3DEditor::_get_rotated_uv(const Vector2 &p_uv, const real_t p_angle) const {
	Vector2 rotation_offset = V2(0.5f);
	Vector2 uv = (p_uv - rotation_offset).rotated(p_angle) + rotation_offset;
	return uv.clamp(V2_ZERO, V2(1.f));
}

#endif // TERRAIN3D_EDITOR_CLASS_H
