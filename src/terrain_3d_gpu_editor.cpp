// Copyright © 2023-2026 Cory Petkovsek, Roope Palmroos, and Contributors.

#include "terrain_3d_gpu_editor.h"

#include <algorithm>
#include <cmath>
#include <cstring>

#include <godot_cpp/classes/rd_shader_source.hpp>
#include <godot_cpp/classes/rd_shader_spirv.hpp>
#include <godot_cpp/classes/rd_uniform.hpp>
#include <godot_cpp/classes/rendering_server.hpp>
#include <godot_cpp/classes/time.hpp>
#include <godot_cpp/core/memory.hpp>

#include "logger.h"
#include "terrain_3d.h"
#include "terrain_3d_util.h"

namespace {

float cpu_sample_brush_bilinear(const PackedFloat32Array &p_alpha, int p_w, int p_h, const Vector2 &p_uv) {
	if (p_w <= 0 || p_h <= 0 || p_alpha.size() < p_w * p_h) {
		return 1.0f;
	}
	float u = CLAMP(p_uv.x, 0.0f, 1.0f);
	float v = CLAMP(p_uv.y, 0.0f, 1.0f);
	float fx = u * float(std::max(p_w - 1, 0));
	float fy = v * float(std::max(p_h - 1, 0));
	int x0 = int(std::floor(fx));
	int y0 = int(std::floor(fy));
	int x1 = std::min(x0 + 1, p_w - 1);
	int y1 = std::min(y0 + 1, p_h - 1);
	float tx = fx - float(x0);
	float ty = fy - float(y0);

	const float *ptr = p_alpha.ptr();
	float a00 = ptr[y0 * p_w + x0];
	float a10 = ptr[y0 * p_w + x1];
	float a01 = ptr[y1 * p_w + x0];
	float a11 = ptr[y1 * p_w + x1];

	float ax0 = a00 + (a10 - a00) * tx;
	float ax1 = a01 + (a11 - a01) * tx;
	return ax0 + (ax1 - ax0) * ty;
}

float cpu_load_height_clamped(const float *p_src, int p_x, int p_y, int p_rsize) {
	int cx = CLAMP(p_x, 0, p_rsize - 1);
	int cy = CLAMP(p_y, 0, p_rsize - 1);
	float v = p_src[cy * p_rsize + cx];
	return std::isnan(v) ? 0.0f : v;
}

} // namespace

Terrain3DGpuEditor::~Terrain3DGpuEditor() {
	cleanup();
}

void Terrain3DGpuEditor::set_gpu_compute_enabled(bool p_enabled) {
	if (_gpu_enabled == p_enabled) {
		return;
	}
	_gpu_enabled = p_enabled;
	if (!_gpu_enabled) {
		cleanup();
		_init_attempted = false;
	} else {
		_init_attempted = false;
		ensure_initialized();
	}
}

bool Terrain3DGpuEditor::is_gpu_compute_active() {
	if (!_gpu_enabled) {
		return false;
	}
	if (!_init_attempted) {
		ensure_initialized();
	}
	return _gpu_ready && _rd != nullptr;
}

void Terrain3DGpuEditor::ensure_initialized() {
	if (_init_attempted || !_gpu_enabled) {
		return;
	}
	_init_attempted = true;

	RenderingServer *rs = RenderingServer::get_singleton();
	if (!rs) {
		_gpu_ready = false;
		return;
	}

	_rd = rs->create_local_rendering_device();
	if (!_rd) {
		LOG(INFO, "No local RenderingDevice available; using deterministic CPU fallback");
		_gpu_ready = false;
		return;
	}

	Ref<RDShaderSource> source;
	source.instantiate();
	String shader_code = String(
#include "shaders/gpu_edit_compute.glsl"
	);
	source->set_stage_source(RenderingDevice::SHADER_STAGE_COMPUTE, shader_code);

	Ref<RDShaderSPIRV> spirv = _rd->shader_compile_spirv_from_source(source);
	if (spirv.is_null()) {
		LOG(ERROR, "Failed to compile GPU edit compute shader SPIR-V (null spirv)");
		cleanup();
		return;
	}
	String compile_err = spirv->get_stage_compile_error(RenderingDevice::SHADER_STAGE_COMPUTE);
	if (!compile_err.is_empty()) {
		LOG(ERROR, "GPU edit compute shader compile error: ", compile_err);
		cleanup();
		return;
	}

	_shader = _rd->shader_create_from_spirv(spirv, "Terrain3DGpuEdit");
	if (!_shader.is_valid()) {
		LOG(ERROR, "Failed to create compute shader from SPIR-V");
		cleanup();
		return;
	}

	_pipeline = _rd->compute_pipeline_create(_shader);
	if (!_pipeline.is_valid() || !_rd->compute_pipeline_is_valid(_pipeline)) {
		LOG(ERROR, "Failed to create compute pipeline");
		cleanup();
		return;
	}

	_gpu_ready = true;
	LOG(INFO, "Terrain3DGpuEditor Vulkan compute pipeline initialized");
}

void Terrain3DGpuEditor::cleanup() {
	_gpu_ready = false;
	if (!_rd) {
		return;
	}

	_invalidate_uniform_set();

	if (_pipeline.is_valid() && _rd->compute_pipeline_is_valid(_pipeline)) {
		_rd->free_rid(_pipeline);
	}
	_pipeline = RID();

	if (_shader.is_valid()) {
		_rd->free_rid(_shader);
	}
	_shader = RID();

	auto free_buf = [this](RID &r_buf, size_t &r_cap) {
		if (r_buf.is_valid()) {
			_rd->free_rid(r_buf);
			r_buf = RID();
		}
		r_cap = 0;
	};

	free_buf(_src_height_buf, _src_height_cap);
	free_buf(_dst_height_buf, _dst_height_cap);
	free_buf(_control_buf, _control_cap);
	free_buf(_brush_buf, _brush_cap);
	free_buf(_spline_buf, _spline_cap);
	free_buf(_ubo_buf, _ubo_cap);

	memdelete(_rd);
	_rd = nullptr;
}

void Terrain3DGpuEditor::_invalidate_uniform_set() {
	if (_rd && _uniform_set.is_valid()) {
		if (_rd->uniform_set_is_valid(_uniform_set)) {
			_rd->free_rid(_uniform_set);
		}
		_uniform_set = RID();
	}
}

bool Terrain3DGpuEditor::_ensure_storage_buffer(RID &r_buf, size_t &r_cap, size_t p_needed_bytes) {
	size_t aligned = std::max<size_t>(16, p_needed_bytes);
	if (r_buf.is_valid() && r_cap >= aligned) {
		return true;
	}
	_invalidate_uniform_set();
	if (r_buf.is_valid()) {
		_rd->free_rid(r_buf);
		r_buf = RID();
	}
	r_buf = _rd->storage_buffer_create(uint32_t(aligned));
	if (!r_buf.is_valid()) {
		r_cap = 0;
		return false;
	}
	r_cap = aligned;
	return true;
}

bool Terrain3DGpuEditor::_ensure_uniform_buffer(RID &r_buf, size_t &r_cap, size_t p_needed_bytes) {
	size_t aligned = std::max<size_t>(16, p_needed_bytes);
	if (r_buf.is_valid() && r_cap >= aligned) {
		return true;
	}
	_invalidate_uniform_set();
	if (r_buf.is_valid()) {
		_rd->free_rid(r_buf);
		r_buf = RID();
	}
	r_buf = _rd->uniform_buffer_create(uint32_t(aligned));
	if (!r_buf.is_valid()) {
		r_cap = 0;
		return false;
	}
	r_cap = aligned;
	return true;
}

bool Terrain3DGpuEditor::_ensure_uniform_set() {
	if (_uniform_set.is_valid() && _rd->uniform_set_is_valid(_uniform_set)) {
		return true;
	}

	TypedArray<RDUniform> uniforms;

	auto add_uniform = [&uniforms](RenderingDevice::UniformType p_type, int32_t p_binding, const RID &p_id) {
		Ref<RDUniform> u;
		u.instantiate();
		u->set_uniform_type(p_type);
		u->set_binding(p_binding);
		u->add_id(p_id);
		uniforms.push_back(u);
	};

	add_uniform(RenderingDevice::UNIFORM_TYPE_STORAGE_BUFFER, 0, _src_height_buf);
	add_uniform(RenderingDevice::UNIFORM_TYPE_STORAGE_BUFFER, 1, _dst_height_buf);
	add_uniform(RenderingDevice::UNIFORM_TYPE_STORAGE_BUFFER, 2, _control_buf);
	add_uniform(RenderingDevice::UNIFORM_TYPE_STORAGE_BUFFER, 3, _brush_buf);
	add_uniform(RenderingDevice::UNIFORM_TYPE_STORAGE_BUFFER, 4, _spline_buf);
	add_uniform(RenderingDevice::UNIFORM_TYPE_UNIFORM_BUFFER, 5, _ubo_buf);

	_uniform_set = _rd->uniform_set_create(uniforms, _shader, 0);
	return _uniform_set.is_valid() && _rd->uniform_set_is_valid(_uniform_set);
}

bool Terrain3DGpuEditor::execute_edit(
		Terrain3D *p_terrain,
		const Terrain3DGpuEditParams &p_params,
		const PackedFloat32Array &p_src_heights,
		PackedFloat32Array &r_dst_heights,
		PackedByteArray *p_control_bytes,
		const PackedFloat32Array &p_brush_alpha,
		const PackedFloat32Array &p_spline_vec4s,
		int p_iterations) {
	const int64_t expected_count = int64_t(p_params.region_size) * int64_t(p_params.region_size);
	if (p_params.region_size <= 0 || p_src_heights.size() != expected_count) {
		LOG(ERROR, "Invalid region size or source height buffer length");
		return false;
	}
	if (p_params.dirty_w <= 0 || p_params.dirty_h <= 0) {
		r_dst_heights = p_src_heights;
		return true;
	}

	if (p_params.op_mode == GPU_OP_SPLAT_TEXTURE) {
		if (!p_control_bytes || p_control_bytes->size() != expected_count * int64_t(sizeof(uint32_t))) {
			LOG(ERROR, "Invalid control buffer size for GPU_OP_SPLAT_TEXTURE");
			return false;
		}
	}
	if (p_params.op_mode == GPU_OP_SPLINE_DEFORM && p_params.spline_count > 0) {
		if (p_spline_vec4s.size() < int64_t(p_params.spline_count) * 4) {
			LOG(ERROR, "Spline buffer smaller than spline_count * 4");
			return false;
		}
	}

	Terrain3DGpuEditParams params = p_params;
	if (params.brush_w > 0 && params.brush_h > 0 &&
			p_brush_alpha.size() < int64_t(params.brush_w) * int64_t(params.brush_h)) {
		params.brush_w = 0;
		params.brush_h = 0;
	}

	Time *time = Time::get_singleton();
	const uint64_t start_us = time ? time->get_ticks_usec() : 0;

	if (is_gpu_compute_active()) {
		const size_t height_bytes = size_t(expected_count) * sizeof(float);
		const size_t control_bytes = (p_control_bytes && !p_control_bytes->is_empty())
				? size_t(p_control_bytes->size())
				: 16;
		const size_t brush_bytes = !p_brush_alpha.is_empty()
				? size_t(p_brush_alpha.size()) * sizeof(float)
				: 16;
		const size_t spline_bytes = !p_spline_vec4s.is_empty()
				? size_t(p_spline_vec4s.size()) * sizeof(float)
				: 16;

		if (!_ensure_storage_buffer(_src_height_buf, _src_height_cap, height_bytes) ||
				!_ensure_storage_buffer(_dst_height_buf, _dst_height_cap, height_bytes) ||
				!_ensure_storage_buffer(_control_buf, _control_cap, control_bytes) ||
				!_ensure_storage_buffer(_brush_buf, _brush_cap, brush_bytes) ||
				!_ensure_storage_buffer(_spline_buf, _spline_cap, spline_bytes) ||
				!_ensure_uniform_buffer(_ubo_buf, _ubo_cap, sizeof(Terrain3DGpuEditParams))) {
			LOG(ERROR, "Failed to allocate GPU compute buffers");
			return false;
		}

		if (_ensure_uniform_buffer(_ubo_buf, _ubo_cap, sizeof(Terrain3DGpuEditParams))) {
			// Ensure _ubo_buf holds sanitized params copy
		}
		if (!_ensure_uniform_set()) {
			LOG(ERROR, "Failed to create GPU compute uniform set");
			return false;
		}

		PackedByteArray src_bytes;
		src_bytes.resize(int64_t(height_bytes));
		std::memcpy(src_bytes.ptrw(), p_src_heights.ptr(), height_bytes);
		_rd->buffer_update(_src_height_buf, 0, uint32_t(height_bytes), src_bytes);
		_rd->buffer_copy(_src_height_buf, _dst_height_buf, 0, 0, uint32_t(height_bytes));

		if (p_control_bytes && !p_control_bytes->is_empty()) {
			_rd->buffer_update(_control_buf, 0, uint32_t(p_control_bytes->size()), *p_control_bytes);
		}

		if (!p_brush_alpha.is_empty()) {
			PackedByteArray b_bytes;
			b_bytes.resize(int64_t(p_brush_alpha.size()) * sizeof(float));
			std::memcpy(b_bytes.ptrw(), p_brush_alpha.ptr(), size_t(p_brush_alpha.size()) * sizeof(float));
			_rd->buffer_update(_brush_buf, 0, uint32_t(b_bytes.size()), b_bytes);
		}

		if (!p_spline_vec4s.is_empty()) {
			PackedByteArray s_bytes;
			s_bytes.resize(int64_t(p_spline_vec4s.size()) * sizeof(float));
			std::memcpy(s_bytes.ptrw(), p_spline_vec4s.ptr(), size_t(p_spline_vec4s.size()) * sizeof(float));
			_rd->buffer_update(_spline_buf, 0, uint32_t(s_bytes.size()), s_bytes);
		}

		PackedByteArray ubo_bytes;
		ubo_bytes.resize(sizeof(Terrain3DGpuEditParams));
		std::memcpy(ubo_bytes.ptrw(), &params, sizeof(Terrain3DGpuEditParams));
		_rd->buffer_update(_ubo_buf, 0, sizeof(Terrain3DGpuEditParams), ubo_bytes);

		const int32_t gx = (p_params.dirty_w + 7) / 8;
		const int32_t gy = (p_params.dirty_h + 7) / 8;
		const int iters = std::max(1, p_iterations);

		for (int iter = 0; iter < iters; ++iter) {
			int64_t cl = _rd->compute_list_begin();
			_rd->compute_list_bind_compute_pipeline(cl, _pipeline);
			_rd->compute_list_bind_uniform_set(cl, _uniform_set, 0);
			_rd->compute_list_dispatch(cl, gx, gy, 1);
			_rd->compute_list_end();

			if (iter + 1 < iters) {
				_rd->buffer_copy(_dst_height_buf, _src_height_buf, 0, 0, uint32_t(height_bytes));
			}
		}

		_rd->submit();
		_rd->sync();

		PackedByteArray out_bytes = _rd->buffer_get_data(_dst_height_buf, 0, uint32_t(height_bytes));
		if (out_bytes.size() == int64_t(height_bytes)) {
			r_dst_heights.resize(expected_count);
			std::memcpy(r_dst_heights.ptrw(), out_bytes.ptr(), height_bytes);
		} else {
			LOG(ERROR, "GPU readback size mismatch");
			return false;
		}

		if (p_control_bytes && !p_control_bytes->is_empty() && p_params.op_mode == GPU_OP_SPLAT_TEXTURE) {
			PackedByteArray ctrl_out = _rd->buffer_get_data(_control_buf, 0, uint32_t(p_control_bytes->size()));
			if (ctrl_out.size() == p_control_bytes->size()) {
				*p_control_bytes = ctrl_out;
			}
		}
	} else {
		_execute_cpu_fallback(p_params, p_src_heights, r_dst_heights, p_control_bytes, p_brush_alpha, p_spline_vec4s, p_iterations);
	}

	const uint64_t end_us = time ? time->get_ticks_usec() : start_us;
	const uint64_t elapsed_us = std::max<uint64_t>(1, end_us >= start_us ? (end_us - start_us) : 1);
	if (p_terrain) {
		p_terrain->get_telemetry().record_gpu_edit_us(elapsed_us);
	}
	return true;
}

void Terrain3DGpuEditor::_execute_cpu_fallback(
		const Terrain3DGpuEditParams &p_params,
		const PackedFloat32Array &p_src_heights,
		PackedFloat32Array &r_dst_heights,
		PackedByteArray *p_control_bytes,
		const PackedFloat32Array &p_brush_alpha,
		const PackedFloat32Array &p_spline_vec4s,
		int p_iterations) const {
	const int rsize = p_params.region_size;
	const int iters = std::max(1, p_iterations);

	PackedFloat32Array cur = p_src_heights;
	r_dst_heights = p_src_heights;

	const int min_x = std::max(0, p_params.dirty_x);
	const int min_y = std::max(0, p_params.dirty_y);
	const int max_x = std::min(rsize, p_params.dirty_x + p_params.dirty_w);
	const int max_y = std::min(rsize, p_params.dirty_y + p_params.dirty_h);

	const float radius = std::max(p_params.radius_px, 0.0001f);
	const float strength = p_params.strength;

	const int64_t expected_count = int64_t(rsize) * int64_t(rsize);
	uint32_t *ctrl_ptr = (p_control_bytes && p_control_bytes->size() == expected_count * int64_t(sizeof(uint32_t)))
			? reinterpret_cast<uint32_t *>(p_control_bytes->ptrw())
			: nullptr;

	for (int iter = 0; iter < iters; ++iter) {
		const float *src_ptr = cur.ptr();
		float *dst_ptr = r_dst_heights.ptrw();

		for (int py = min_y; py < max_y; ++py) {
			for (int px = min_x; px < max_x; ++px) {
				const int idx = py * rsize + px;
				float h = src_ptr[idx];
				if (std::isnan(h)) {
					h = 0.0f;
				}

				const float dx = float(px) - p_params.center_px_x;
				const float dz = float(py) - p_params.center_px_z;
				const float dist = std::sqrt(dx * dx + dz * dz);
				const float radial_w = 1.0f - smoothstep(0.0f, 1.0f, CLAMP(dist / radius, 0.0f, 1.0f));

				switch (p_params.op_mode) {
					case GPU_OP_SCULPT_ADD: {
						float w = radial_w;
						if (p_params.brush_w > 0 && p_params.brush_h > 0) {
							Vector2 uv(dx / (2.0f * radius) + 0.5f, dz / (2.0f * radius) + 0.5f);
							w *= cpu_sample_brush_bilinear(p_brush_alpha, p_params.brush_w, p_params.brush_h, uv);
						}
						dst_ptr[idx] = h + strength * w;
						break;
					}
					case GPU_OP_SCULPT_SUBTRACT: {
						float w = radial_w;
						if (p_params.brush_w > 0 && p_params.brush_h > 0) {
							Vector2 uv(dx / (2.0f * radius) + 0.5f, dz / (2.0f * radius) + 0.5f);
							w *= cpu_sample_brush_bilinear(p_brush_alpha, p_params.brush_w, p_params.brush_h, uv);
						}
						dst_ptr[idx] = h - strength * w;
						break;
					}
					case GPU_OP_SCULPT_FLATTEN: {
						float t = CLAMP(strength * radial_w, 0.0f, 1.0f);
						dst_ptr[idx] = h + (p_params.extra_x - h) * t;
						break;
					}
					case GPU_OP_SMOOTH_BOX: {
						float sum = 0.0f;
						for (int oy = -1; oy <= 1; ++oy) {
							for (int ox = -1; ox <= 1; ++ox) {
								sum += cpu_load_height_clamped(src_ptr, px + ox, py + oy, rsize);
							}
						}
						float avg = sum / 9.0f;
						float t = CLAMP(strength * radial_w, 0.0f, 1.0f);
						dst_ptr[idx] = h + (avg - h) * t;
						break;
					}
					case GPU_OP_ERODE_THERMAL: {
						float talus = std::max(p_params.extra_z, 0.0001f);
						float mask_w = (p_params.radius_px > 0.0f) ? radial_w : 1.0f;
						if (mask_w <= 0.0f) {
							dst_ptr[idx] = h;
							break;
						}
						float diffs[4] = {
							h - cpu_load_height_clamped(src_ptr, px - 1, py, rsize),
							h - cpu_load_height_clamped(src_ptr, px + 1, py, rsize),
							h - cpu_load_height_clamped(src_ptr, px, py - 1, rsize),
							h - cpu_load_height_clamped(src_ptr, px, py + 1, rsize),
						};
						float flux = 0.0f;
						float clamped_s = CLAMP(strength, 0.0f, 1.0f);
						for (int n = 0; n < 4; ++n) {
							float df = diffs[n];
							if (df > talus) {
								flux -= 0.25f * clamped_s * (df - talus);
							} else if (-df > talus) {
								flux += 0.25f * clamped_s * ((-df) - talus);
							}
						}
						dst_ptr[idx] = h + flux * mask_w;
						break;
					}
					case GPU_OP_SPLAT_TEXTURE: {
						dst_ptr[idx] = h;
						if (!ctrl_ptr || radial_w <= 0.0f) {
							break;
						}
						uint32_t ctrl = ctrl_ptr[idx];
						uint32_t base_id = (ctrl >> 27) & 0x1Fu;
						uint32_t overlay_id = (ctrl >> 22) & 0x1Fu;
						float blend_f = float((ctrl >> 14) & 0xFFu) / 255.0f;
						uint32_t auto_flag = ctrl & 0x1u;
						uint32_t tex_id = uint32_t(p_params.tex_id) & 0x1Fu;

						if (p_params.blend_mode == 2) {
							if (radial_w > 0.5f) {
								base_id = tex_id;
								overlay_id = tex_id;
								blend_f = 0.0f;
								auto_flag = 0u;
							}
						} else {
							float delta = CLAMP(radial_w * strength, 0.0f, 1.0f);
							if (p_params.blend_mode == 1) {
								if (base_id == tex_id) {
									blend_f = CLAMP(blend_f + delta, 0.0f, 1.0f);
								}
								if (overlay_id == tex_id) {
									blend_f = CLAMP(blend_f - delta, 0.0f, 1.0f);
								}
							} else {
								if (tex_id != base_id && tex_id != overlay_id) {
									if (blend_f < 0.5f) {
										overlay_id = tex_id;
									} else {
										base_id = tex_id;
									}
								}
								if (base_id == tex_id) {
									blend_f = CLAMP(blend_f - delta, 0.0f, 1.0f);
									if (radial_w > 0.5f && blend_f < 0.5f) {
										auto_flag = 0u;
									}
								}
								if (overlay_id == tex_id) {
									blend_f = CLAMP(blend_f + delta, 0.0f, 1.0f);
									if (radial_w > 0.5f && blend_f >= 0.5f) {
										auto_flag = 0u;
									}
								}
							}
						}

						uint32_t blend_u = uint32_t(CLAMP(std::round(blend_f * 255.0f), 0.0f, 255.0f));
						uint32_t clear_mask = ~((0x1Fu << 27) | (0x1Fu << 22) | (0xFFu << 14) | 0x1u);
						ctrl_ptr[idx] = (ctrl & clear_mask) | (base_id << 27) | (overlay_id << 22) | (blend_u << 14) | auto_flag;
						break;
					}
					case GPU_OP_ALPHA_STAMP: {
						float rel_x = dx / (2.0f * radius);
						float rel_y = dz / (2.0f * radius);
						float c = std::cos(-p_params.angle_rad);
						float s = std::sin(-p_params.angle_rad);
						float u = rel_x * c - rel_y * s + 0.5f;
						float v = rel_x * s + rel_y * c + 0.5f;
						if (u < 0.0f || u > 1.0f || v < 0.0f || v > 1.0f) {
							dst_ptr[idx] = h;
							break;
						}
						float alpha = cpu_sample_brush_bilinear(p_brush_alpha, p_params.brush_w, p_params.brush_h, Vector2(u, v));
						if (p_params.gamma > 0.0f) {
							alpha = std::pow(std::max(alpha, 0.0f), p_params.gamma);
						}
						switch (p_params.blend_mode) {
							case 1:
								dst_ptr[idx] = h - alpha * strength;
								break;
							case 2: {
								float t = CLAMP(alpha * strength, 0.0f, 1.0f);
								dst_ptr[idx] = h + (p_params.extra_x - h) * t;
								break;
							}
							case 3:
								dst_ptr[idx] = std::min(h, h + alpha * strength);
								break;
							case 4:
								dst_ptr[idx] = std::max(h, h + alpha * strength);
								break;
							default:
								dst_ptr[idx] = h + alpha * strength;
								break;
						}
						break;
					}
					case GPU_OP_SPLINE_DEFORM: {
						int scount = p_params.spline_count;
						if (scount <= 0 || p_spline_vec4s.size() < scount * 4) {
							dst_ptr[idx] = h;
							break;
						}
						const float *sp = p_spline_vec4s.ptr();
						float world_x = p_params.region_origin_x + float(px) * p_params.vertex_spacing;
						float world_z = p_params.region_origin_z + float(py) * p_params.vertex_spacing;

						float min_dist = 1e20f;
						float target_y = sp[1] + p_params.extra_x;

						if (scount == 1) {
							float sdx = world_x - sp[0];
							float sdz = world_z - sp[2];
							min_dist = std::sqrt(sdx * sdx + sdz * sdz);
						} else {
							for (int i = 0; i < scount - 1; ++i) {
								float ax = sp[i * 4 + 0];
								float ay = sp[i * 4 + 1];
								float az = sp[i * 4 + 2];
								float bx = sp[(i + 1) * 4 + 0];
								float by = sp[(i + 1) * 4 + 1];
								float bz = sp[(i + 1) * 4 + 2];

								float abx = bx - ax;
								float abz = bz - az;
								float ab_len2 = abx * abx + abz * abz;
								float seg_t = (ab_len2 > 1e-6f)
										? CLAMP(((world_x - ax) * abx + (world_z - az) * abz) / ab_len2, 0.0f, 1.0f)
										: 0.0f;
								float cx = ax + abx * seg_t;
								float cz = az + abz * seg_t;
								float ddx = world_x - cx;
								float ddz = world_z - cz;
								float seg_dist = std::sqrt(ddx * ddx + ddz * ddz);
								if (seg_dist < min_dist) {
									min_dist = seg_dist;
									target_y = (ay + (by - ay) * seg_t) + p_params.extra_x;
								}
							}
						}

						float half_w = std::max(p_params.radius_px, 0.0f) * 0.5f;
						float falloff_w = std::max(p_params.extra_z, std::max(0.0001f, half_w * 1e-5f));
						float weight = (min_dist <= half_w)
								? 1.0f
								: (1.0f - smoothstep(half_w, half_w + falloff_w, min_dist));

						switch (p_params.blend_mode) {
							case 0:
								dst_ptr[idx] = h + target_y * weight;
								break;
							case 1:
								dst_ptr[idx] = h - target_y * weight;
								break;
							case 2:
								dst_ptr[idx] = h + (target_y - h) * weight;
								break;
							case 3:
								dst_ptr[idx] = h + (std::min(h, target_y) - h) * weight;
								break;
							case 4:
								dst_ptr[idx] = h + (std::max(h, target_y) - h) * weight;
								break;
							default:
								dst_ptr[idx] = h + (target_y - h) * weight;
								break;
						}
						break;
					}
					default:
						dst_ptr[idx] = h;
						break;
				}
			}
		}

		if (iter + 1 < iters) {
			cur = r_dst_heights;
		}
	}
}

bool Terrain3DGpuEditor::extract_rf_floats(const Ref<Image> &p_image, PackedFloat32Array &r_out) {
	if (p_image.is_null() || p_image->is_empty()) {
		return false;
	}
	int w = p_image->get_width();
	int h = p_image->get_height();
	int count = w * h;
	r_out.resize(count);

	if (p_image->get_format() == Image::FORMAT_RF) {
		PackedByteArray bytes = p_image->get_data();
		if (bytes.size() == int64_t(count) * int64_t(sizeof(float))) {
			std::memcpy(r_out.ptrw(), bytes.ptr(), size_t(count) * sizeof(float));
			return true;
		}
	}

	float *dst = r_out.ptrw();
	for (int y = 0; y < h; ++y) {
		for (int x = 0; x < w; ++x) {
			dst[y * w + x] = p_image->get_pixel(x, y).r;
		}
	}
	return true;
}

bool Terrain3DGpuEditor::write_rf_floats(const Ref<Image> &p_image, const PackedFloat32Array &p_floats) {
	if (p_image.is_null() || p_image->is_empty()) {
		return false;
	}
	int w = p_image->get_width();
	int h = p_image->get_height();
	int count = w * h;
	if (p_floats.size() != count) {
		return false;
	}

	PackedByteArray bytes;
	bytes.resize(int64_t(count) * int64_t(sizeof(float)));
	std::memcpy(bytes.ptrw(), p_floats.ptr(), size_t(count) * sizeof(float));
	p_image->set_data(w, h, false, Image::FORMAT_RF, bytes);
	return true;
}

bool Terrain3DGpuEditor::extract_alpha_floats(const Ref<Image> &p_alpha_img, PackedFloat32Array &r_out, int &r_w, int &r_h) {
	if (p_alpha_img.is_null() || p_alpha_img->is_empty()) {
		return false;
	}
	r_w = p_alpha_img->get_width();
	r_h = p_alpha_img->get_height();
	int count = r_w * r_h;
	r_out.resize(count);

	if (p_alpha_img->get_format() == Image::FORMAT_RF) {
		PackedByteArray bytes = p_alpha_img->get_data();
		if (bytes.size() == int64_t(count) * int64_t(sizeof(float))) {
			std::memcpy(r_out.ptrw(), bytes.ptr(), size_t(count) * sizeof(float));
			return true;
		}
	}

	float *dst = r_out.ptrw();
	for (int y = 0; y < r_h; ++y) {
		for (int x = 0; x < r_w; ++x) {
			dst[y * r_w + x] = p_alpha_img->get_pixel(x, y).r;
		}
	}
	return true;
}

void Terrain3DGpuEditor::pack_spline_vec4s(const PackedVector3Array &p_points, PackedFloat32Array &r_out) {
	const int count = p_points.size();
	r_out.resize(count * 4);
	float *dst = r_out.ptrw();
	for (int i = 0; i < count; ++i) {
		const Vector3 &pt = p_points[i];
		dst[i * 4 + 0] = pt.x;
		dst[i * 4 + 1] = pt.y;
		dst[i * 4 + 2] = pt.z;
		dst[i * 4 + 3] = 0.0f;
	}
}
