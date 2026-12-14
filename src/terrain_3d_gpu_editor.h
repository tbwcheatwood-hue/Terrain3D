// Copyright © 2023-2026 Cory Petkovsek, Roope Palmroos, and Contributors.

#ifndef TERRAIN3D_GPU_EDITOR_H
#define TERRAIN3D_GPU_EDITOR_H

#include <cstdint>

#include <godot_cpp/classes/image.hpp>
#include <godot_cpp/classes/rendering_device.hpp>
#include <godot_cpp/variant/packed_byte_array.hpp>
#include <godot_cpp/variant/packed_float32_array.hpp>
#include <godot_cpp/variant/packed_vector3_array.hpp>
#include <godot_cpp/variant/rid.hpp>

#include "constants.h"

class Terrain3D;

enum Terrain3DGpuEditOp : int32_t {
	GPU_OP_SCULPT_ADD = 0,
	GPU_OP_SCULPT_SUBTRACT = 1,
	GPU_OP_SCULPT_FLATTEN = 2,
	GPU_OP_SMOOTH_BOX = 3,
	GPU_OP_ERODE_THERMAL = 4,
	GPU_OP_SPLAT_TEXTURE = 5,
	GPU_OP_ALPHA_STAMP = 6,
	GPU_OP_SPLINE_DEFORM = 7,
};

struct alignas(16) Terrain3DGpuEditParams {
	int32_t region_size = 256;
	int32_t op_mode = GPU_OP_SCULPT_ADD;
	int32_t blend_mode = 0;
	int32_t spline_count = 0;

	int32_t dirty_x = 0;
	int32_t dirty_y = 0;
	int32_t dirty_w = 0;
	int32_t dirty_h = 0;

	int32_t brush_w = 0;
	int32_t brush_h = 0;
	int32_t tex_id = 0;
	int32_t is_overlay = 0;

	float center_px_x = 0.0f;
	float center_px_z = 0.0f;
	float radius_px = 0.0f;
	float strength = 0.0f;

	float extra_x = 0.0f;
	float angle_rad = 0.0f;
	float extra_z = 0.0f;
	float vertex_spacing = 1.0f;

	float region_origin_x = 0.0f;
	float region_origin_z = 0.0f;
	float gamma = 1.0f;
	float reserved = 0.0f;
};
static_assert(sizeof(Terrain3DGpuEditParams) == 96, "Terrain3DGpuEditParams must be 96 bytes for std140 UBO");

class Terrain3DGpuEditor {
	CLASS_NAME_STATIC("Terrain3DGpuEditor");

private:
	bool _gpu_enabled = true;
	bool _init_attempted = false;
	bool _gpu_ready = false;

	RenderingDevice *_rd = nullptr;
	RID _shader;
	RID _pipeline;
	RID _uniform_set;

	RID _src_height_buf;
	RID _dst_height_buf;
	RID _control_buf;
	RID _brush_buf;
	RID _spline_buf;
	RID _ubo_buf;

	size_t _src_height_cap = 0;
	size_t _dst_height_cap = 0;
	size_t _control_cap = 0;
	size_t _brush_cap = 0;
	size_t _spline_cap = 0;
	size_t _ubo_cap = 0;

	bool _ensure_storage_buffer(RID &r_buf, size_t &r_cap, size_t p_needed_bytes);
	bool _ensure_uniform_buffer(RID &r_buf, size_t &r_cap, size_t p_needed_bytes);
	bool _ensure_uniform_set();
	void _invalidate_uniform_set();

	void _execute_cpu_fallback(
			const Terrain3DGpuEditParams &p_params,
			const PackedFloat32Array &p_src_heights,
			PackedFloat32Array &r_dst_heights,
			PackedByteArray *p_control_bytes,
			const PackedFloat32Array &p_brush_alpha,
			const PackedFloat32Array &p_spline_vec4s,
			int p_iterations) const;

public:
	Terrain3DGpuEditor() = default;
	~Terrain3DGpuEditor();

	Terrain3DGpuEditor(const Terrain3DGpuEditor &) = delete;
	Terrain3DGpuEditor &operator=(const Terrain3DGpuEditor &) = delete;

	void set_gpu_compute_enabled(bool p_enabled);
	bool is_gpu_compute_enabled() const { return _gpu_enabled; }
	bool is_gpu_compute_active();

	void ensure_initialized();
	void cleanup();

	bool execute_edit(
			Terrain3D *p_terrain,
			const Terrain3DGpuEditParams &p_params,
			const PackedFloat32Array &p_src_heights,
			PackedFloat32Array &r_dst_heights,
			PackedByteArray *p_control_bytes,
			const PackedFloat32Array &p_brush_alpha,
			const PackedFloat32Array &p_spline_vec4s,
			int p_iterations = 1);

	static bool extract_rf_floats(const Ref<Image> &p_image, PackedFloat32Array &r_out);
	static bool write_rf_floats(const Ref<Image> &p_image, const PackedFloat32Array &p_floats);
	static bool extract_alpha_floats(const Ref<Image> &p_alpha_img, PackedFloat32Array &r_out, int &r_w, int &r_h);
	static void pack_spline_vec4s(const PackedVector3Array &p_points, PackedFloat32Array &r_out);
};

#endif // TERRAIN3D_GPU_EDITOR_H
