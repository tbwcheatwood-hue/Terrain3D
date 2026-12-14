// Copyright © 2023-2026 Cory Petkovsek, Roope Palmroos, and Contributors.

#include "terrain_3d_collision.h"
#include <godot_cpp/classes/engine.hpp>
#include <godot_cpp/classes/height_map_shape3d.hpp>
#include <godot_cpp/classes/scene_tree.hpp>
#include <godot_cpp/classes/time.hpp>
#include <godot_cpp/classes/world3d.hpp>
#include <godot_cpp/core/object.hpp>

#include <algorithm>
#include <cmath>
#include <cstring>
#include "constants.h"
#include "godot_compat.h"
#include "logger.h"
#include "terrain_3d.h"
#include "terrain_3d_data.h"
#include "terrain_3d_material.h"
#include "terrain_3d_util.h"

namespace {

inline real_t compute_region_blend_pod(const Vector2 &p_uv2, const real_t p_region_blend, const std::array<int32_t, 1024> &p_region_map) {
	auto check_region = [&](const Vector2 &uv2) -> real_t {
		int idx = Terrain3DData::get_region_map_index(Vector2i(Math::floor(uv2.x), Math::floor(uv2.y)));
		return (idx >= 0 && p_region_map[idx] > 0) ? 1.f : 0.f;
	};

	Vector2 uv2 = p_uv2 - Vector2(0.5011f, 0.5011f);
	real_t a = check_region(uv2 + Vector2(0.0f, 1.0f));
	real_t b = check_region(uv2 + Vector2(1.0f, 1.0f));
	real_t c = check_region(uv2 + Vector2(1.0f, 0.0f));
	real_t d = check_region(uv2 + Vector2(0.0f, 0.0f));

	real_t blend_factor = 2.0f + 126.0f * (1.0f - p_region_blend);
	Vector2 f = Vector2(uv2.x - Math::floor(uv2.x), uv2.y - Math::floor(uv2.y));
	f.x = Math::clamp(f.x, real_t(1e-8f), real_t(1.0f - 1e-8f));
	f.y = Math::clamp(f.y, real_t(1e-8f), real_t(1.0f - 1e-8f));
	Vector2 w = Vector2(1.f / (1.f + Math::exp(blend_factor * Math::log((1.f - f.x) / f.x))),
			1.f / (1.f + Math::exp(blend_factor * Math::log((1.f - f.y) / f.y))));
	real_t blend = Math::lerp(Math::lerp(d, c, w.x), Math::lerp(a, b, w.x), w.y);
	return (1.f - blend) * 2.f;
}

} // namespace

///////////////////////////
// Private Functions
///////////////////////////

// Calculates shape data from top left position. Assumes descaled and snapped.
Dictionary Terrain3DCollision::_get_shape_data(const Vector2i &p_position, const int p_size) {
	IS_DATA_INIT_MESG("Terrain not initialized", Dictionary());
	const Terrain3DData *data = _terrain->get_data();

	// Get region_loc of top left corner of descaled and grid snapped collision shape position
	Vector2i region_loc = V2I_DIVIDE_FLOOR(p_position, _terrain->get_region_size());
	const Terrain3DRegion *region = data->get_region_ptr(region_loc);
	if (!region || region->is_deleted()) {
		LOG(EXTREME, "Region not found at: ", region_loc, ". Returning blank");
		return Dictionary();
	}

	int hshape_size = p_size + 1; // Calculate last vertex at end
	const PackedRealArray heights_arr = data->get_modified_heights(Rect2i(p_position, V2I(hshape_size)));
	const real_t *heights = heights_arr.ptr();
	PackedRealArray map_data = PackedRealArray();
	map_data.resize(hshape_size * hshape_size);
	real_t *map_data_ptr = map_data.ptrw();
	real_t min_height = FLT_MAX;
	real_t max_height = -FLT_MAX;

	for (int z = 0; z < hshape_size; z++) {
		for (int x = 0; x < hshape_size; x++) {
			// Choose array indexing to match triangulation of heightmapshape with the mesh
			// https://stackoverflow.com/questions/16684856/rotating-a-2d-pixel-array-by-90-degrees
			// Array Index Rotated Y=-90 - must rotate shape Y=+90 (xform below)
			int index = hshape_size - 1 - z + x * hshape_size;
			real_t height = heights[z * hshape_size + x];
			map_data_ptr[index] = height;
			if (!std::isnan(height)) {
				min_height = MIN(min_height, height);
				max_height = MAX(max_height, height);
			}
		}
	}

	// Rotated shape Y=90 for -90 rotated array index
	Transform3D xform = Transform3D(Basis(V3_UP, Math::PI * .5), v2iv3(p_position + V2I(p_size / 2)));
	Dictionary shape_data;
	shape_data["width"] = hshape_size;
	shape_data["depth"] = hshape_size;
	shape_data["heights"] = map_data;
	shape_data["xform"] = xform;
	shape_data["min_height"] = min_height;
	shape_data["max_height"] = max_height;
	return shape_data;
}

Terrain3DCollision::WorldBgSnapshot Terrain3DCollision::_capture_world_bg() const {
	WorldBgSnapshot snapshot;
	if (!_terrain || !_terrain->get_data()) {
		return snapshot;
	}
	const Ref<Terrain3DMaterial> material = _terrain->get_material();
	if (material.is_valid()) {
		const Terrain3DMaterial::WorldBackground bg_mode = material->get_world_background();
		if (bg_mode == Terrain3DMaterial::WorldBackground::FLAT || bg_mode == Terrain3DMaterial::WorldBackground::NOISE) {
			Variant var_gl = material->get("ground_level");
			Variant var_rb = material->get("region_blend");
			if (var_gl.get_type() != Variant::NIL && var_rb.get_type() != Variant::NIL) {
				snapshot.active = true;
				snapshot.ground_level = var_gl;
				snapshot.region_blend = var_rb;
				snapshot.region_size = _terrain->get_region_size();
				PackedInt32Array region_map = _terrain->get_data()->get_region_map();
				const int copy_count = MIN(int(region_map.size()), int(snapshot.region_map.size()));
				if (copy_count > 0) {
					std::memcpy(snapshot.region_map.data(), region_map.ptr(), copy_count * sizeof(int32_t));
				}
			}
		}
	}
	return snapshot;
}

bool Terrain3DCollision::_capture_tile_snapshot(const Vector2i &p_position, const int p_size, const WorldBgSnapshot &p_world_bg,
		std::unordered_map<Vector2i, RegionImageView, Vector2iHash> &p_region_cache, TileSnapshot &r_snapshot) const {
	IS_DATA_INIT_MESG("Terrain not initialized", false);
	const Terrain3DData *data = _terrain->get_data();
	const int region_size = _terrain->get_region_size();

	// Top-left corner must lie in a valid, non-deleted region (matches _get_shape_data)
	Vector2i tl_region_loc = V2I_DIVIDE_FLOOR(p_position, region_size);
	const Terrain3DRegion *tl_region = data->get_region_ptr(tl_region_loc);
	if (!tl_region || tl_region->is_deleted()) {
		return false;
	}

	const int hshape_size = p_size + 1;
	const size_t total_px = static_cast<size_t>(hshape_size) * static_cast<size_t>(hshape_size);
	r_snapshot.shape_pos = p_position;
	r_snapshot.shape_size = p_size;
	r_snapshot.hshape_size = hshape_size;
	r_snapshot.world_bg = p_world_bg;
	r_snapshot.raw_heights.assign(total_px, NAN);
	r_snapshot.raw_controls.assign(total_px, as_uint(NAN));

	const int rx_min = int_divide_floor(p_position.x, region_size);
	const int rx_max = int_divide_floor(p_position.x + hshape_size - 1, region_size);
	const int rz_min = int_divide_floor(p_position.y, region_size);
	const int rz_max = int_divide_floor(p_position.y + hshape_size - 1, region_size);

	for (int rz = rz_min; rz <= rz_max; ++rz) {
		for (int rx = rx_min; rx <= rx_max; ++rx) {
			Vector2i rloc(rx, rz);
			auto it = p_region_cache.find(rloc);
			if (it == p_region_cache.end()) {
				RegionImageView view;
				const Terrain3DRegion *reg = data->get_region_ptr(rloc);
				if (reg && !reg->is_deleted()) {
					Image *h_img = reg->get_map_ptr(TYPE_HEIGHT);
					Image *c_img = reg->get_map_ptr(TYPE_CONTROL);
					const size_t expected_bytes = static_cast<size_t>(region_size) * static_cast<size_t>(region_size) * sizeof(float);
					if (h_img && c_img && !h_img->is_empty() && !c_img->is_empty() &&
							h_img->get_format() == Image::FORMAT_RF && c_img->get_format() == Image::FORMAT_RF &&
							h_img->get_width() == region_size && h_img->get_height() == region_size &&
							c_img->get_width() == region_size && c_img->get_height() == region_size) {
						view.height_bytes = h_img->get_data();
						view.control_bytes = c_img->get_data();
						if (static_cast<size_t>(view.height_bytes.size()) >= expected_bytes &&
								static_cast<size_t>(view.control_bytes.size()) >= expected_bytes) {
							view.region_size = region_size;
							view.valid = true;
						}
					}
				}
				it = p_region_cache.emplace(rloc, std::move(view)).first;
			}

			const RegionImageView &view = it->second;
			const int reg_vx0 = rx * region_size;
			const int reg_vz0 = rz * region_size;
			const int vx_start = MAX(p_position.x, reg_vx0);
			const int vx_end = MIN(p_position.x + hshape_size, reg_vx0 + region_size);
			const int vz_start = MAX(p_position.y, reg_vz0);
			const int vz_end = MIN(p_position.y + hshape_size, reg_vz0 + region_size);
			const int span_x = vx_end - vx_start;
			if (span_x <= 0 || vz_end <= vz_start) {
				continue;
			}

			if (view.valid) {
				const float *h_ptr = reinterpret_cast<const float *>(view.height_bytes.ptr());
				const uint32_t *c_ptr = reinterpret_cast<const uint32_t *>(view.control_bytes.ptr());
				const int local_x0 = vx_start - reg_vx0;
				const int dst_x0 = vx_start - p_position.x;
				for (int vz = vz_start; vz < vz_end; ++vz) {
					const int local_z = vz - reg_vz0;
					const int dst_z = vz - p_position.y;
					const size_t src_off = static_cast<size_t>(local_z) * static_cast<size_t>(region_size) + static_cast<size_t>(local_x0);
					const size_t dst_off = static_cast<size_t>(dst_z) * static_cast<size_t>(hshape_size) + static_cast<size_t>(dst_x0);
					std::memcpy(&r_snapshot.raw_heights[dst_off], &h_ptr[src_off], static_cast<size_t>(span_x) * sizeof(float));
					std::memcpy(&r_snapshot.raw_controls[dst_off], &c_ptr[src_off], static_cast<size_t>(span_x) * sizeof(uint32_t));
				}
			} else {
				const Terrain3DRegion *reg = data->get_region_ptr(rloc);
				if (reg && !reg->is_deleted()) {
					Image *h_img = reg->get_map_ptr(TYPE_HEIGHT);
					Image *c_img = reg->get_map_ptr(TYPE_CONTROL);
					for (int vz = vz_start; vz < vz_end; ++vz) {
						const int local_z = vz - reg_vz0;
						const int dst_z = vz - p_position.y;
						for (int vx = vx_start; vx < vx_end; ++vx) {
							const int local_x = vx - reg_vx0;
							const int dst_x = vx - p_position.x;
							const size_t dst_off = static_cast<size_t>(dst_z) * static_cast<size_t>(hshape_size) + static_cast<size_t>(dst_x);
							r_snapshot.raw_heights[dst_off] = h_img ? float(h_img->get_pixel(local_x, local_z).r) : NAN;
							r_snapshot.raw_controls[dst_off] = c_img ? as_uint(float(c_img->get_pixel(local_x, local_z).r)) : as_uint(NAN);
						}
					}
				}
			}
		}
	}
	return true;
}

Terrain3DCollision::CompletedTile Terrain3DCollision::_compute_completed_tile(const TileSnapshot &p_snapshot) {
	CompletedTile result;
	result.epoch = p_snapshot.epoch;
	result.seq = p_snapshot.seq;
	result.shape_id = p_snapshot.shape_id;
	result.shape_pos = p_snapshot.shape_pos;
	result.shape_size = p_snapshot.shape_size;
	result.hshape_size = p_snapshot.hshape_size;
	result.spacing = p_snapshot.spacing;
	result.min_height = FLT_MAX;
	result.max_height = -FLT_MAX;

	const int hshape_size = p_snapshot.hshape_size;
	result.heights.resize(static_cast<size_t>(hshape_size) * static_cast<size_t>(hshape_size));

	const bool apply_bg = p_snapshot.world_bg.active && p_snapshot.world_bg.region_size > 0;
	const real_t region_texel_size = apply_bg ? (1.f / real_t(p_snapshot.world_bg.region_size)) : 0.f;

	for (int z = 0; z < hshape_size; ++z) {
		for (int x = 0; x < hshape_size; ++x) {
			const size_t src_idx = static_cast<size_t>(z) * static_cast<size_t>(hshape_size) + static_cast<size_t>(x);
			const size_t dst_idx = static_cast<size_t>(hshape_size - 1 - z + x * hshape_size);

			real_t height;
			if (is_hole(p_snapshot.raw_controls[src_idx])) {
				height = NAN;
			} else {
				height = static_cast<real_t>(p_snapshot.raw_heights[src_idx]);
				if (apply_bg && !std::isnan(height)) {
					Vector2 uv2 = Vector2(p_snapshot.shape_pos + Vector2i(x, z)) * region_texel_size;
					real_t blend = compute_region_blend_pod(uv2, p_snapshot.world_bg.region_blend, p_snapshot.world_bg.region_map);
					height = Math::lerp(height, p_snapshot.world_bg.ground_level, smoothstep(0.f, 1.f, blend));
				}
			}

			result.heights[dst_idx] = height;
			if (!std::isnan(height)) {
				result.min_height = MIN(result.min_height, height);
				result.max_height = MAX(result.max_height, height);
			}
		}
	}
	return result;
}

void Terrain3DCollision::_enqueue_tile(const int p_shape_id, const Vector2i &p_position, const int p_size, const real_t p_spacing,
		const WorldBgSnapshot &p_world_bg, std::unordered_map<Vector2i, RegionImageView, Vector2iHash> &p_region_cache,
		const bool p_preserve_valid_flag) {
	if (p_shape_id < 0 || static_cast<size_t>(p_shape_id) >= _shape_slots.size()) {
		return;
	}

	TileSnapshot snapshot;
	if (!_capture_tile_snapshot(p_position, p_size, p_world_bg, p_region_cache, snapshot)) {
		return;
	}

	ShapeSlot &slot = _shape_slots[p_shape_id];
	if (slot.pending_job) {
		slot.pending_job->request_cancel();
		slot.pending_job.reset();
	}

	const uint64_t seq = _next_seq++;
	snapshot.epoch = _build_epoch;
	snapshot.seq = seq;
	snapshot.shape_id = p_shape_id;
	snapshot.spacing = p_spacing;

	slot.shape_pos = p_position;
	slot.pending_seq = seq;
	slot.active = true;
	if (!p_preserve_valid_flag) {
		slot.has_valid_data = false;
	}

	auto snap_ptr = std::make_shared<TileSnapshot>(std::move(snapshot));
	Terrain3DAsyncJobPtr job = _worker_pool.submit([this, snap_ptr]() {
		CompletedTile completed = _compute_completed_tile(*snap_ptr);
		std::lock_guard<std::mutex> lock(_ready_mutex);
		_ready_back.push_back(std::move(completed));
	});
	slot.pending_job = std::move(job);
}

void Terrain3DCollision::_apply_completed_tile(const CompletedTile &p_tile) {
	if (!_initialized || !is_enabled()) {
		return;
	}
	if (p_tile.epoch != _build_epoch) {
		return;
	}
	if (p_tile.shape_id < 0 || static_cast<size_t>(p_tile.shape_id) >= _shape_slots.size()) {
		return;
	}

	ShapeSlot &slot = _shape_slots[p_tile.shape_id];
	if (!slot.active || slot.pending_seq != p_tile.seq) {
		return;
	}

	PackedRealArray map_data;
	map_data.resize(static_cast<int64_t>(p_tile.heights.size()));
	if (!p_tile.heights.empty()) {
		std::memcpy(map_data.ptrw(), p_tile.heights.data(), p_tile.heights.size() * sizeof(real_t));
	}

	Transform3D xform = Transform3D(Basis(V3_UP, Math::PI * .5), v2iv3(p_tile.shape_pos + V2I(p_tile.shape_size / 2)));
	xform.scale(Vector3(p_tile.spacing, 1.f, p_tile.spacing));

	if (is_editor_mode()) {
		if (static_cast<size_t>(p_tile.shape_id) >= _shapes.size()) {
			return;
		}
		_shape_set_transform(p_tile.shape_id, xform);
		CollisionShape3D *shape = _shapes[p_tile.shape_id];
		Ref<HeightMapShape3D> hshape = shape->get_shape();
		if (hshape.is_valid()) {
			hshape->set_map_data(map_data);
		}
		_shape_set_disabled(p_tile.shape_id, false);
	} else {
		if (!_static_body_rid.is_valid()) {
			return;
		}
		Dictionary shape_data;
		shape_data["width"] = p_tile.hshape_size;
		shape_data["depth"] = p_tile.hshape_size;
		shape_data["heights"] = map_data;
		shape_data["xform"] = xform;
		shape_data["min_height"] = p_tile.min_height;
		shape_data["max_height"] = p_tile.max_height;
		_shape_set_transform(p_tile.shape_id, xform);
		_shape_set_data(p_tile.shape_id, shape_data);
		_shape_set_disabled(p_tile.shape_id, false);
	}

	slot.has_valid_data = true;
	slot.pending_job.reset();
}

void Terrain3DCollision::_cancel_shape_slot(const int p_shape_id) {
	if (p_shape_id < 0 || static_cast<size_t>(p_shape_id) >= _shape_slots.size()) {
		return;
	}
	ShapeSlot &slot = _shape_slots[p_shape_id];
	if (slot.pending_job) {
		slot.pending_job->request_cancel();
		slot.pending_job.reset();
	}
	slot.active = false;
	slot.shape_pos = V2I_MAX;
	slot.has_valid_data = false;
	++slot.pending_seq;
}

void Terrain3DCollision::_update_telemetry_pending() const {
	if (_terrain) {
		_terrain->get_telemetry().set_collision_pending_jobs(get_pending_job_count());
	}
}

void Terrain3DCollision::_shape_set_disabled(const int p_shape_id, const bool p_disabled) {
	if (static_cast<size_t>(p_shape_id) < _shape_slots.size()) {
		if (_shape_slots[p_shape_id].disabled == p_disabled) {
			return;
		}
		_shape_slots[p_shape_id].disabled = p_disabled;
	}
	if (is_editor_mode()) {
		CollisionShape3D *shape = _shapes[p_shape_id];
		shape->set_disabled(p_disabled);
		shape->set_visible(!p_disabled);
	} else {
		PS->body_set_shape_disabled(_static_body_rid, p_shape_id, p_disabled);
	}
}

void Terrain3DCollision::_shape_set_transform(const int p_shape_id, const Transform3D &p_xform) {
	if (is_editor_mode()) {
		CollisionShape3D *shape = _shapes[p_shape_id];
		shape->set_transform(p_xform);
	} else {
		PS->body_set_shape_transform(_static_body_rid, p_shape_id, p_xform);
	}
}

Vector3 Terrain3DCollision::_shape_get_position(const int p_shape_id) const {
	if (is_editor_mode()) {
		return _shapes[p_shape_id]->get_global_position();
	} else {
		return PS->body_get_shape_transform(_static_body_rid, p_shape_id).origin;
	}
}

void Terrain3DCollision::_shape_set_data(const int p_shape_id, const Dictionary &p_dict) {
	if (is_editor_mode()) {
		CollisionShape3D *shape = _shapes[p_shape_id];
		Ref<HeightMapShape3D> hshape = shape->get_shape();
		hshape->set_map_data(p_dict["heights"]);
	} else {
		RID shape_rid = PS->body_get_shape(_static_body_rid, p_shape_id);
		PS->shape_set_data(shape_rid, p_dict);
	}
}

void Terrain3DCollision::_reload_physics_material() {
	if (is_editor_mode()) {
		if (_static_body) {
			_static_body->set_physics_material_override(_physics_material);
		}
	} else {
		if (_static_body_rid.is_valid()) {
			if (_physics_material.is_null()) {
				PS->body_set_param(_static_body_rid, PhysicsServer3D::BODY_PARAM_BOUNCE, 0.f);
				PS->body_set_param(_static_body_rid, PhysicsServer3D::BODY_PARAM_FRICTION, 1.f);
			} else {
				real_t computed_bounce = _physics_material->get_bounce() * (_physics_material->is_absorbent() ? -1.f : 1.f);
				real_t computed_friction = _physics_material->get_friction() * (_physics_material->is_rough() ? -1.f : 1.f);
				PS->body_set_param(_static_body_rid, PhysicsServer3D::BODY_PARAM_BOUNCE, computed_bounce);
				PS->body_set_param(_static_body_rid, PhysicsServer3D::BODY_PARAM_FRICTION, computed_friction);
			}
		}
	}
	if (_physics_material.is_valid()) {
		LOG(DEBUG, "Setting PhysicsMaterial bounce: ", _physics_material->get_bounce(), ", friction: ", _physics_material->get_friction());
	}
}

///////////////////////////
// Public Functions
///////////////////////////

Terrain3DCollision::~Terrain3DCollision() {
	destroy();
	_worker_pool.shutdown();
	_terrain = nullptr;
}

void Terrain3DCollision::initialize(Terrain3D *p_terrain) {
	if (p_terrain) {
		_terrain = p_terrain;
	} else {
		return;
	}
	if (!_dirty_observer_registered) {
		_dirty_observer_registered = true;
		const uint64_t self_id = get_instance_id();
		_terrain->register_dirty_observer([self_id](const Terrain3DDirtyRegionEvent &p_event) {
			Terrain3DCollision *col = Object::cast_to<Terrain3DCollision>(ObjectDB::get_instance(self_id));
			if (col) {
				col->invalidate_dirty_region(p_event);
			}
		});
	}
	if (!IS_EDITOR && is_editor_mode()) {
		LOG(WARN, "Change collision mode to a non-editor mode for releases");
	}
	build();
}

void Terrain3DCollision::build() {
	IS_DATA_INIT(VOID);
	if (!_terrain->is_inside_world()) {
		LOG(ERROR, "Terrain isn't inside world. Returning.");
		return;
	}

	// Clear collision as the user might change modes in the editor
	destroy();

	// Build only in applicable modes
	if (!is_enabled() || (IS_EDITOR && !is_editor_mode())) {
		return;
	}

	// Create StaticBody3D
	if (is_editor_mode()) {
		LOG(INFO, "Building editor collision");
		_static_body = memnew(StaticBody3D);
		_static_body->set_name("StaticBody3D");
		_static_body->set_as_top_level(true);
		_terrain->add_child(_static_body, true);
		_static_body->set_owner(_terrain);
		_static_body->set_collision_mask(_mask);
		_static_body->set_collision_layer(_layer);
		_static_body->set_collision_priority(_priority);
	} else {
		LOG(INFO, "Building collision with Physics Server");
		_static_body_rid = PS->body_create();
		PS->body_set_mode(_static_body_rid, PhysicsServer3D::BODY_MODE_STATIC);
		PS->body_set_space(_static_body_rid, _terrain->get_world_3d()->get_space());
		PS->body_attach_object_instance_id(_static_body_rid, _terrain->get_instance_id());
		PS->body_set_collision_mask(_static_body_rid, _mask);
		PS->body_set_collision_layer(_static_body_rid, _layer);
		PS->body_set_collision_priority(_static_body_rid, _priority);
	}
	_reload_physics_material();

	// Create CollisionShape3Ds
	int shape_count;
	int hshape_size;
	if (is_dynamic_mode()) {
		int grid_width = _radius * 2 / _shape_size;
		grid_width = int_ceil_pow2(grid_width, 4);
		shape_count = grid_width * grid_width;
		hshape_size = _shape_size + 1;
		LOG(DEBUG, "Grid width: ", grid_width);
	} else {
		shape_count = _terrain->get_data()->get_region_count();
		hshape_size = _terrain->get_region_size() + 1;
	}
	// Preallocate memory for push_back()
	if (is_editor_mode()) {
		_shapes.reserve(shape_count);
	}
	_shape_slots.assign(static_cast<size_t>(shape_count), ShapeSlot{});
	LOG(DEBUG, "Shape count: ", shape_count);
	LOG(DEBUG, "Shape size: ", _shape_size, ", hshape_size: ", hshape_size);
	Transform3D xform(Basis(), V3_MAX);
	for (int i = 0; i < shape_count; i++) {
		if (is_editor_mode()) {
			CollisionShape3D *col_shape = memnew(CollisionShape3D);
			_shapes.push_back(col_shape);
			col_shape->set_name("CollisionShape3D");
			col_shape->set_disabled(true);
			col_shape->set_visible(true);
			col_shape->set_enable_debug_fill(false);
			Ref<HeightMapShape3D> hshape;
			hshape.instantiate();
			hshape->set_map_width(hshape_size);
			hshape->set_map_depth(hshape_size);
			col_shape->set_shape(hshape);
			_static_body->add_child(col_shape, true);
			col_shape->set_owner(_static_body);
			col_shape->set_transform(xform);
		} else {
			RID shape_rid = PS->heightmap_shape_create();
			PS->body_add_shape(_static_body_rid, shape_rid, xform, true);
			LOG(DEBUG, "Adding shape: ", i, ", rid: ", shape_rid.get_id(), " pos: ", _shape_get_position(i));
		}
	}

	_initialized = true;
	update();
	if (_async_enabled && !is_dynamic_mode()) {
		flush_async_updates();
	}
}

void Terrain3DCollision::update(const Vector2i &p_region_loc, const bool p_rebuild) {
	IS_INIT(VOID);
	if (!_initialized) {
		return;
	}
	if (p_rebuild && !is_dynamic_mode()) {
		build();
		return;
	}
	if (!p_rebuild && _async_enabled) {
		poll_async_updates();
	}

	const uint64_t time = Time::get_singleton()->get_ticks_usec();
	const real_t spacing = _terrain->get_vertex_spacing();

	if (is_dynamic_mode()) {
		// Snap descaled position to a _shape_size grid (eg. multiples of 16)
		Vector2i snapped_pos = _snap_to_grid(_terrain->get_collision_target_position() / spacing);
		LOG(EXTREME, "Updating collision at ", snapped_pos);

		// Return if target hasn't moved to next grid slot
		if (!p_rebuild && (_last_snapped_pos - snapped_pos).length_squared() == 0) {
			return;
		}

		LOG(EXTREME, "---- 1. Defining area as a radius on a grid ----");
		// Create a 0-N grid, center on snapped_pos
		PackedInt32Array grid;
		int grid_width = _radius * 2 / _shape_size; // 64*2/16 = 8
		grid_width = int_ceil_pow2(grid_width, 4);
		grid.resize(grid_width * grid_width);
		grid.fill(-1);
		int32_t *grid_ptr = grid.ptrw();
		Vector2i grid_offset = -V2I(grid_width / 2); // offset # cells to center of grid
		Vector2i grid_corner = snapped_pos + grid_offset * _shape_size; // Top left of grid
		LOG(EXTREME, "New snapped_pos: ", snapped_pos);
		LOG(EXTREME, "grid_corner: ", grid_corner);
		LOG(EXTREME, "radius: ", _radius, ", grid_width: ", grid_width, ", grid_offset: ", grid_offset, ", # cells: ", grid.size());
		LOG(EXTREME, "shape_size: ", _shape_size);

		LOG(EXTREME, "---- 2. Checking existing shapes ----");
		std::vector<int> inactive_shape_ids;
		const int shape_count = is_editor_mode() ? static_cast<int>(_shapes.size()) : PS->body_get_shape_count(_static_body_rid);
		inactive_shape_ids.reserve(static_cast<size_t>(shape_count));

		if (p_rebuild) {
			++_build_epoch;
		}

		const real_t radius_sqr = real_t(_radius * _radius);
		const Vector2i shape_offset = V2I(_shape_size / 2); // offset meters to top left corner of shape
		for (int i = 0; i < shape_count; i++) {
			const ShapeSlot &slot = _shape_slots[i];
			if (p_rebuild || !slot.active || slot.shape_pos.x == INT32_MAX) {
				_cancel_shape_slot(i);
				_shape_set_disabled(i, true);
				inactive_shape_ids.push_back(i);
				LOG(EXTREME, "Shape ", i, " marked inactive (rebuild or out of bounds)");
				continue;
			}

			Vector2i shape_pos = slot.shape_pos;
			Vector2i shape_center = shape_pos + shape_offset;
			if (shape_center.distance_squared_to(snapped_pos) <= radius_sqr) {
				Vector2i grid_loc = (shape_pos - grid_corner) / _shape_size;
				int idx = grid_loc.y * grid_width + grid_loc.x;
				if (idx >= 0 && idx < grid.size()) {
					grid_ptr[idx] = i;
					if (slot.has_valid_data) {
						_shape_set_disabled(i, false);
					}
					LOG(EXTREME, "Shape ", i, ": shape_center: ", shape_center, ", shape_pos: ", shape_pos, ", grid_loc: ",
							grid_loc, ", index: ", idx, " active");
					continue;
				}
			}

			_cancel_shape_slot(i);
			_shape_set_disabled(i, true);
			inactive_shape_ids.push_back(i);
			LOG(EXTREME, "Shape ", i, ": shape_pos: ", shape_pos, " out of bounds, marking inactive");
		}
		LOG(EXTREME, "_inactive_shapes size: ", inactive_shape_ids.size());

		LOG(EXTREME, "---- 3. Review grid cells in area ----");
		const Terrain3DData *data = _terrain->get_data();
		const int region_size = _terrain->get_region_size();
		WorldBgSnapshot world_bg;
		bool world_bg_captured = false;
		std::unordered_map<Vector2i, RegionImageView, Vector2iHash> region_cache;

		for (int i = 0; i < grid.size(); i++) {
			Vector2i grid_loc(i % grid_width, i / grid_width);
			if (!p_rebuild && grid[i] >= 0) {
				LOG(EXTREME, "grid[", i, ":", grid_loc, "] already active, skipping");
				continue;
			}

			// Unique key: Top left corner of shape, snapped to grid
			Vector2i shape_pos = grid_corner + grid_loc * _shape_size;
			Vector2i shape_center = shape_pos + shape_offset;
			if (shape_center.distance_squared_to(snapped_pos) > radius_sqr) {
				LOG(EXTREME, "grid[", i, ":", grid_loc, "] shape_pos : ", shape_pos, " out of circle, skipping");
				continue;
			}
			if (inactive_shape_ids.empty()) {
				LOG(ERROR, "No more unused shapes! Aborting!");
				break;
			}

			if (_async_enabled) {
				Vector2i tl_region_loc = V2I_DIVIDE_FLOOR(shape_pos, region_size);
				const Terrain3DRegion *region = data ? data->get_region_ptr(tl_region_loc) : nullptr;
				if (!region || region->is_deleted()) {
					LOG(EXTREME, "grid[", i, ":", grid_loc, "] shape_pos : ", shape_pos, " No region found");
					continue;
				}
				if (!world_bg_captured) {
					world_bg = _capture_world_bg();
					world_bg_captured = true;
				}
				int shape_id = inactive_shape_ids.back();
				inactive_shape_ids.pop_back();
				Transform3D xform = Transform3D(Basis(V3_UP, Math::PI * .5), v2iv3(shape_pos + shape_offset));
				xform.scale(Vector3(spacing, 1.f, spacing));
				_shape_set_transform(shape_id, xform);
				_shape_set_disabled(shape_id, true);
				_enqueue_tile(shape_id, shape_pos, _shape_size, spacing, world_bg, region_cache, false);
			} else {
				Dictionary shape_data = _get_shape_data(shape_pos, _shape_size);
				if (shape_data.is_empty()) {
					LOG(EXTREME, "grid[", i, ":", grid_loc, "] shape_pos : ", shape_pos, " No region found");
					continue;
				}
				int shape_id = inactive_shape_ids.back();
				inactive_shape_ids.pop_back();
				Transform3D xform = shape_data["xform"];
				LOG(EXTREME, "grid[", i, ":", grid_loc, "] shape_pos : ", shape_pos, " act ", v3v2i(xform.origin) - shape_offset, " placing shape id ", shape_id);
				xform.scale(Vector3(spacing, 1.f, spacing));
				_shape_set_transform(shape_id, xform);
				_shape_set_disabled(shape_id, false);
				_shape_set_data(shape_id, shape_data);
				_shape_slots[shape_id].shape_pos = shape_pos;
				_shape_slots[shape_id].active = true;
				_shape_slots[shape_id].has_valid_data = true;
			}
		}
		_last_snapped_pos = snapped_pos;
		LOG(EXTREME, "Setting _last_snapped_pos: ", _last_snapped_pos);
		LOG(EXTREME, "inactive_shape_ids size: ", inactive_shape_ids.size());

	} else {
		// Full collision
		const int region_size = _terrain->get_region_size();
		TypedArray<Vector2i> region_locs = _terrain->get_data()->get_region_locations();
		WorldBgSnapshot world_bg;
		bool world_bg_captured = false;
		std::unordered_map<Vector2i, RegionImageView, Vector2iHash> region_cache;

		for (int i = 0; i < region_locs.size(); i++) {
			Vector2i region_loc = region_locs[i];
			if (p_region_loc != V2I_MAX && region_loc != p_region_loc) {
				continue;
			}
			if (static_cast<size_t>(i) >= _shape_slots.size()) {
				break;
			}
			Vector2i shape_pos = region_loc * region_size;
			if (_async_enabled) {
				const Terrain3DRegion *region = _terrain->get_data()->get_region_ptr(region_loc);
				if (!region || region->is_deleted()) {
					LOG(ERROR, "Can't get shape data for ", region_loc);
					continue;
				}
				if (!world_bg_captured) {
					world_bg = _capture_world_bg();
					world_bg_captured = true;
				}
				Transform3D xform = Transform3D(Basis(V3_UP, Math::PI * .5), v2iv3(shape_pos + V2I(region_size / 2)));
				xform.scale(Vector3(spacing, 1.f, spacing));
				_shape_set_transform(i, xform);
				if (!_shape_slots[i].has_valid_data) {
					_shape_set_disabled(i, true);
				}
				_enqueue_tile(i, shape_pos, region_size, spacing, world_bg, region_cache, _shape_slots[i].has_valid_data);
			} else {
				Dictionary shape_data = _get_shape_data(shape_pos, region_size);
				if (shape_data.is_empty()) {
					LOG(ERROR, "Can't get shape data for ", region_loc);
					continue;
				}
				Transform3D xform = shape_data["xform"];
				xform.scale(Vector3(spacing, 1.f, spacing));
				_shape_set_transform(i, xform);
				_shape_set_disabled(i, false);
				_shape_set_data(i, shape_data);
				_shape_slots[i].shape_pos = shape_pos;
				_shape_slots[i].active = true;
				_shape_slots[i].has_valid_data = true;
			}
		}
	}

	// Rebuild means "make collision match the data before you return". Moves the
	// dynamic target makes pass false and stay asynchronous.
	if (p_rebuild && _async_enabled) {
		flush_async_updates();
	}

	const uint64_t elapsed_us = Time::get_singleton()->get_ticks_usec() - time;
	if (_terrain) {
		_terrain->get_telemetry().record_collision_rebuild_us(elapsed_us);
		_terrain->get_telemetry().set_collision_pending_jobs(get_pending_job_count());
	}
	LOG(EXTREME, "Collision update time: ", elapsed_us, " us");
}

void Terrain3DCollision::poll_async_updates() {
	if (!_initialized || !is_enabled()) {
		return;
	}

	_ready_front.clear();
	{
		std::lock_guard<std::mutex> lock(_ready_mutex);
		_ready_front.swap(_ready_back);
	}

	if (!_ready_front.empty()) {
		const uint64_t start_us = Time::get_singleton()->get_ticks_usec();
		for (const CompletedTile &tile : _ready_front) {
			_apply_completed_tile(tile);
		}
		_ready_front.clear();
		const uint64_t elapsed_us = Time::get_singleton()->get_ticks_usec() - start_us;
		if (_terrain) {
			_terrain->get_telemetry().record_collision_rebuild_us(elapsed_us);
		}
	}

	_update_telemetry_pending();
}

void Terrain3DCollision::flush_async_updates() {
	_worker_pool.wait_idle();
	poll_async_updates();
}

void Terrain3DCollision::invalidate_dirty_region(const Terrain3DDirtyRegionEvent &p_event) {
	IS_DATA_INIT(VOID);
	if (!_initialized || !is_enabled()) {
		return;
	}
	if ((p_event.map_mask & (MAP_MASK_HEIGHT | MAP_MASK_CONTROL)) == 0) {
		return;
	}

	const uint64_t start_us = Time::get_singleton()->get_ticks_usec();
	const int region_size = _terrain->get_region_size();
	const real_t spacing = _terrain->get_vertex_spacing();

	Rect2i dirty_vgrid;
	if (p_event.pixel_rect.has_area()) {
		dirty_vgrid = Rect2i(p_event.region_loc * region_size + p_event.pixel_rect.position, p_event.pixel_rect.size);
	} else if (p_event.world_aabb.size.x > 0.f || p_event.world_aabb.size.z > 0.f) {
		const int32_t min_vx = static_cast<int32_t>(Math::floor(p_event.world_aabb.position.x / spacing));
		const int32_t min_vz = static_cast<int32_t>(Math::floor(p_event.world_aabb.position.z / spacing));
		const int32_t max_vx = static_cast<int32_t>(Math::ceil((p_event.world_aabb.position.x + p_event.world_aabb.size.x) / spacing));
		const int32_t max_vz = static_cast<int32_t>(Math::ceil((p_event.world_aabb.position.z + p_event.world_aabb.size.z) / spacing));
		dirty_vgrid = Rect2i(min_vx, min_vz, MAX(1, max_vx - min_vx), MAX(1, max_vz - min_vz));
	} else {
		dirty_vgrid = Rect2i(p_event.region_loc * region_size, V2I(region_size));
	}

	const int32_t dx0 = dirty_vgrid.position.x;
	const int32_t dz0 = dirty_vgrid.position.y;
	const int32_t dx1 = dx0 + dirty_vgrid.size.x;
	const int32_t dz1 = dz0 + dirty_vgrid.size.y;

	WorldBgSnapshot world_bg;
	bool world_bg_captured = false;
	std::unordered_map<Vector2i, RegionImageView, Vector2iHash> region_cache;

	if (is_dynamic_mode()) {
		const int tile_size = static_cast<int>(_shape_size);
		for (size_t i = 0; i < _shape_slots.size(); ++i) {
			const ShapeSlot &slot = _shape_slots[i];
			if (!slot.active || slot.shape_pos.x == INT32_MAX) {
				continue;
			}
			const Vector2i shape_pos = slot.shape_pos;
			if (shape_pos.x < dx1 && (shape_pos.x + tile_size) >= dx0 &&
					shape_pos.y < dz1 && (shape_pos.y + tile_size) >= dz0) {
				if (_async_enabled) {
					if (!world_bg_captured) {
						world_bg = _capture_world_bg();
						world_bg_captured = true;
					}
					_enqueue_tile(static_cast<int>(i), shape_pos, tile_size, spacing, world_bg, region_cache, slot.has_valid_data);
				} else {
					Dictionary shape_data = _get_shape_data(shape_pos, tile_size);
					if (!shape_data.is_empty()) {
						Transform3D xform = shape_data["xform"];
						xform.scale(Vector3(spacing, 1.f, spacing));
						_shape_set_transform(static_cast<int>(i), xform);
						_shape_set_disabled(static_cast<int>(i), false);
						_shape_set_data(static_cast<int>(i), shape_data);
					}
				}
			}
		}
	} else {
		TypedArray<Vector2i> region_locs = _terrain->get_data()->get_region_locations();
		for (int i = 0; i < region_locs.size(); ++i) {
			if (static_cast<size_t>(i) >= _shape_slots.size()) {
				break;
			}
			Vector2i region_loc = region_locs[i];
			Vector2i shape_pos = region_loc * region_size;
			if (shape_pos.x < dx1 && (shape_pos.x + region_size) >= dx0 &&
					shape_pos.y < dz1 && (shape_pos.y + region_size) >= dz0) {
				if (_async_enabled) {
					if (!world_bg_captured) {
						world_bg = _capture_world_bg();
						world_bg_captured = true;
					}
					_enqueue_tile(i, shape_pos, region_size, spacing, world_bg, region_cache, _shape_slots[i].has_valid_data);
				} else {
					Dictionary shape_data = _get_shape_data(shape_pos, region_size);
					if (!shape_data.is_empty()) {
						Transform3D xform = shape_data["xform"];
						xform.scale(Vector3(spacing, 1.f, spacing));
						_shape_set_transform(i, xform);
						_shape_set_disabled(i, false);
						_shape_set_data(i, shape_data);
						_shape_slots[i].shape_pos = shape_pos;
						_shape_slots[i].active = true;
						_shape_slots[i].has_valid_data = true;
					}
				}
			}
		}
	}

	const uint64_t elapsed_us = Time::get_singleton()->get_ticks_usec() - start_us;
	if (_terrain) {
		_terrain->get_telemetry().record_collision_rebuild_us(elapsed_us);
		_terrain->get_telemetry().set_collision_pending_jobs(get_pending_job_count());
	}
}

void Terrain3DCollision::destroy() {
	_initialized = false;
	_last_snapped_pos = V2I_MAX;
	++_build_epoch;

	for (size_t i = 0; i < _shape_slots.size(); ++i) {
		_cancel_shape_slot(static_cast<int>(i));
	}
	_shape_slots.clear();

	_worker_pool.cancel_pending();
	_worker_pool.wait_idle();

	_ready_front.clear();
	{
		std::lock_guard<std::mutex> lock(_ready_mutex);
		_ready_back.clear();
	}
	_update_telemetry_pending();

	// Physics Server
	if (_static_body_rid.is_valid()) {
		// Shape IDs change as they are freed, so it's not safe to iterate over them while freeing.
		while (PS->body_get_shape_count(_static_body_rid) > 0) {
			RID rid = PS->body_get_shape(_static_body_rid, 0);
			LOG(DEBUG, "Freeing CollisionShape RID ", rid);
			PS->free_rid(rid);
		}

		LOG(DEBUG, "Freeing StaticBody RID");
		PS->free_rid(_static_body_rid);
		_static_body_rid = RID();
	}

	// Scene Tree
	for (int i = 0; i < static_cast<int>(_shapes.size()); i++) {
		CollisionShape3D *shape = _shapes[i];
		LOG(DEBUG, "Freeing CollisionShape3D ", i, " ", shape->get_name());
		remove_from_tree(shape);
		memdelete_safely(shape);
	}
	_shapes.clear();
	if (_static_body) {
		LOG(DEBUG, "Freeing StaticBody3D");
		remove_from_tree(_static_body);
		memdelete_safely(_static_body);
	}
}

void Terrain3DCollision::set_async_enabled(const bool p_enabled) {
	if (_async_enabled == p_enabled) {
		return;
	}
	if (!p_enabled) {
		flush_async_updates();
	}
	_async_enabled = p_enabled;
}

void Terrain3DCollision::set_mode(const CollisionMode p_mode) {
	SET_IF_DIFF(_mode, p_mode);
	LOG(INFO, "Setting collision mode: ", p_mode);
	if (is_enabled()) {
		build();
	} else {
		destroy();
	}
}

void Terrain3DCollision::set_shape_size(const uint16_t p_size) {
	uint16_t size = CLAMP(p_size, 8, 64);
	size = int_round_mult(size, uint16_t(8));
	SET_IF_DIFF(_shape_size, size);
	LOG(INFO, "Setting collision dynamic shape size: ", _shape_size);
	// Ensure size:radius always results in at least one valid shape
	if (_shape_size > _radius - 8) {
		set_radius(_shape_size + 16);
	} else if (is_dynamic_mode()) {
		build();
	}
}

void Terrain3DCollision::set_radius(const uint16_t p_radius) {
	uint16_t radius = CLAMP(p_radius, 16, 256);
	radius = int_ceil_pow2(radius, uint16_t(16));
	SET_IF_DIFF(_radius, radius);
	LOG(INFO, "Setting collision dynamic radius: ", _radius);
	// Ensure size:radius always results in at least one valid shape
	if (_radius < _shape_size + 8) {
		set_shape_size(_radius - 8);
	} else if (_shape_size < 16 && _radius > 128) {
		set_shape_size(16);
	} else if (is_dynamic_mode()) {
		build();
	}
}

void Terrain3DCollision::set_layer(const uint32_t p_layers) {
	SET_IF_DIFF(_layer, p_layers);
	LOG(INFO, "Setting collision layers: ", p_layers);
	if (is_editor_mode()) {
		if (_static_body) {
			_static_body->set_collision_layer(_layer);
		}
	} else {
		if (_static_body_rid.is_valid()) {
			PS->body_set_collision_layer(_static_body_rid, _layer);
		}
	}
}

void Terrain3DCollision::set_mask(const uint32_t p_mask) {
	SET_IF_DIFF(_mask, p_mask);
	LOG(INFO, "Setting collision mask: ", p_mask);
	if (is_editor_mode()) {
		if (_static_body) {
			_static_body->set_collision_mask(_mask);
		}
	} else {
		if (_static_body_rid.is_valid()) {
			PS->body_set_collision_mask(_static_body_rid, _mask);
		}
	}
}

void Terrain3DCollision::set_priority(const real_t p_priority) {
	SET_IF_DIFF(_priority, p_priority);
	LOG(INFO, "Setting collision priority: ", p_priority);
	if (is_editor_mode()) {
		if (_static_body) {
			_static_body->set_collision_priority(_priority);
		}
	} else {
		if (_static_body_rid.is_valid()) {
			PS->body_set_collision_priority(_static_body_rid, _priority);
		}
	}
}

void Terrain3DCollision::set_physics_material(const Ref<PhysicsMaterial> &p_mat) {
	if (_physics_material == p_mat) {
		return;
	}
	if (_physics_material.is_valid()) {
		if (_physics_material->is_connected("changed", callable_mp(this, &Terrain3DCollision::_reload_physics_material))) {
			LOG(DEBUG, "Disconnecting _physics_material::changed signal to _reload_physics_material()");
			_physics_material->disconnect("changed", callable_mp(this, &Terrain3DCollision::_reload_physics_material));
		}
	}
	_physics_material = p_mat;
	LOG(INFO, "Setting physics material: ", p_mat);
	if (_physics_material.is_valid()) {
		LOG(DEBUG, "Connecting _physics_material::changed signal to _reload_physics_material()");
		_physics_material->connect("changed", callable_mp(this, &Terrain3DCollision::_reload_physics_material));
	}
	_reload_physics_material();
}

RID Terrain3DCollision::get_rid() const {
	if (!is_editor_mode()) {
		return _static_body_rid;
	} else {
		if (_static_body) {
			return _static_body->get_rid();
		}
	}
	return RID();
}

///////////////////////////
// Protected Functions
///////////////////////////

void Terrain3DCollision::_bind_methods() {
	BIND_ENUM_CONSTANT(DISABLED);
	BIND_ENUM_CONSTANT(DYNAMIC_GAME);
	BIND_ENUM_CONSTANT(DYNAMIC_EDITOR);
	BIND_ENUM_CONSTANT(FULL_GAME);
	BIND_ENUM_CONSTANT(FULL_EDITOR);

	ClassDB::bind_method(D_METHOD("build"), &Terrain3DCollision::build);
	ClassDB::bind_method(D_METHOD("update", "region_location", "rebuild"), &Terrain3DCollision::update, DEFVAL(V2I_MAX), DEFVAL(false));
	ClassDB::bind_method(D_METHOD("destroy"), &Terrain3DCollision::destroy);

	ClassDB::bind_method(D_METHOD("set_async_enabled", "enabled"), &Terrain3DCollision::set_async_enabled);
	ClassDB::bind_method(D_METHOD("is_async_enabled"), &Terrain3DCollision::is_async_enabled);
	ClassDB::bind_method(D_METHOD("poll_async_updates"), &Terrain3DCollision::poll_async_updates);
	ClassDB::bind_method(D_METHOD("flush_async_updates"), &Terrain3DCollision::flush_async_updates);
	ClassDB::bind_method(D_METHOD("get_pending_job_count"), &Terrain3DCollision::get_pending_job_count);
	ClassDB::bind_method(D_METHOD("get_worker_thread_count"), &Terrain3DCollision::get_worker_thread_count);

	ClassDB::bind_method(D_METHOD("set_mode", "mode"), &Terrain3DCollision::set_mode);
	ClassDB::bind_method(D_METHOD("get_mode"), &Terrain3DCollision::get_mode);
	ClassDB::bind_method(D_METHOD("is_enabled"), &Terrain3DCollision::is_enabled);
	ClassDB::bind_method(D_METHOD("is_editor_mode"), &Terrain3DCollision::is_editor_mode);
	ClassDB::bind_method(D_METHOD("is_dynamic_mode"), &Terrain3DCollision::is_dynamic_mode);

	ClassDB::bind_method(D_METHOD("set_shape_size", "size"), &Terrain3DCollision::set_shape_size);
	ClassDB::bind_method(D_METHOD("get_shape_size"), &Terrain3DCollision::get_shape_size);
	ClassDB::bind_method(D_METHOD("set_radius", "radius"), &Terrain3DCollision::set_radius);
	ClassDB::bind_method(D_METHOD("get_radius"), &Terrain3DCollision::get_radius);
	ClassDB::bind_method(D_METHOD("set_layer", "layers"), &Terrain3DCollision::set_layer);
	ClassDB::bind_method(D_METHOD("get_layer"), &Terrain3DCollision::get_layer);
	ClassDB::bind_method(D_METHOD("set_mask", "mask"), &Terrain3DCollision::set_mask);
	ClassDB::bind_method(D_METHOD("get_mask"), &Terrain3DCollision::get_mask);
	ClassDB::bind_method(D_METHOD("set_priority", "priority"), &Terrain3DCollision::set_priority);
	ClassDB::bind_method(D_METHOD("get_priority"), &Terrain3DCollision::get_priority);
	ClassDB::bind_method(D_METHOD("set_physics_material", "material"), &Terrain3DCollision::set_physics_material);
	ClassDB::bind_method(D_METHOD("get_physics_material"), &Terrain3DCollision::get_physics_material);
	ClassDB::bind_method(D_METHOD("get_rid"), &Terrain3DCollision::get_rid);

	ADD_PROPERTY(PropertyInfo(Variant::INT, "mode", PROPERTY_HINT_ENUM, "Disabled,Dynamic / Game,Dynamic / Editor,Full / Game,Full / Editor"), "set_mode", "get_mode");
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "async_enabled"), "set_async_enabled", "is_async_enabled");
	ADD_PROPERTY(PropertyInfo(Variant::INT, "shape_size", PROPERTY_HINT_RANGE, "8,64,8"), "set_shape_size", "get_shape_size");
	ADD_PROPERTY(PropertyInfo(Variant::INT, "radius", PROPERTY_HINT_RANGE, "16,256,16"), "set_radius", "get_radius");
	ADD_PROPERTY(PropertyInfo(Variant::INT, "layer", PROPERTY_HINT_LAYERS_3D_PHYSICS), "set_layer", "get_layer");
	ADD_PROPERTY(PropertyInfo(Variant::INT, "mask", PROPERTY_HINT_LAYERS_3D_PHYSICS), "set_mask", "get_mask");
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "priority", PROPERTY_HINT_RANGE, "0.1,256,.1"), "set_priority", "get_priority");
	ADD_PROPERTY(PropertyInfo(Variant::OBJECT, "physics_material", PROPERTY_HINT_RESOURCE_TYPE, "PhysicsMaterial"), "set_physics_material", "get_physics_material");
}
