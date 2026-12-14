// Copyright © 2023-2026 Cory Petkovsek, Roope Palmroos, and Contributors.

#include "terrain_3d_edit_layers.h"

#include <algorithm>
#include <cmath>

#include "logger.h"
#include "terrain_3d.h"
#include "terrain_3d_collision.h"
#include "terrain_3d_data.h"
#include "terrain_3d_gpu_editor.h"
#include "terrain_3d_util.h"

int Terrain3DEditLayerStack::_find_layer_index(int p_layer_id) const {
	for (size_t i = 0; i < _layers.size(); ++i) {
		if (_layers[i].id == p_layer_id) {
			return int(i);
		}
	}
	return -1;
}

void Terrain3DEditLayerStack::_push_command(EditCommand &&p_cmd) {
	_redo_stack.clear();
	_undo_stack.push_back(std::move(p_cmd));
	if (_undo_stack.size() > MAX_HISTORY) {
		_undo_stack.erase(_undo_stack.begin());
	}
}

PackedFloat32Array Terrain3DEditLayerStack::_extract_rect(const PackedFloat32Array &p_buf, int p_rsize, const Rect2i &p_rect) {
	PackedFloat32Array patch;
	const int w = p_rect.size.x;
	const int h = p_rect.size.y;
	if (w <= 0 || h <= 0 || p_buf.size() < p_rsize * p_rsize) {
		return patch;
	}
	patch.resize(w * h);
	const float *src = p_buf.ptr();
	float *dst = patch.ptrw();
	for (int y = 0; y < h; ++y) {
		const int sy = p_rect.position.y + y;
		for (int x = 0; x < w; ++x) {
			const int sx = p_rect.position.x + x;
			dst[y * w + x] = src[sy * p_rsize + sx];
		}
	}
	return patch;
}

void Terrain3DEditLayerStack::_write_rect(PackedFloat32Array &r_buf, int p_rsize, const Rect2i &p_rect, const PackedFloat32Array &p_patch) {
	const int w = p_rect.size.x;
	const int h = p_rect.size.y;
	if (w <= 0 || h <= 0 || r_buf.size() < p_rsize * p_rsize || p_patch.size() != w * h) {
		return;
	}
	const float *src = p_patch.ptr();
	float *dst = r_buf.ptrw();
	for (int y = 0; y < h; ++y) {
		const int dy = p_rect.position.y + y;
		for (int x = 0; x < w; ++x) {
			const int dx = p_rect.position.x + x;
			dst[dy * p_rsize + dx] = src[y * w + x];
		}
	}
}

void Terrain3DEditLayerStack::_mark_region_layer_dirty(const EditLayer &p_layer, int p_fallback_rsize) {
	for (const auto &kv : p_layer.regions) {
		int rsize = kv.second.region_size > 0 ? kv.second.region_size : p_fallback_rsize;
		if (rsize > 0) {
			mark_dirty_rect(kv.first, rsize, Rect2i(0, 0, rsize, rsize));
		}
	}
}

void Terrain3DEditLayerStack::_apply_patch_set(EditLayer &p_layer, const std::vector<RegionPatch> &p_patches, bool p_use_after) {
	for (const RegionPatch &patch : p_patches) {
		RegionLayerData &rdata = p_layer.regions[patch.region_loc];
		const int count = patch.region_size * patch.region_size;
		if (rdata.region_size != patch.region_size || rdata.height_delta.size() != count) {
			rdata.region_size = patch.region_size;
			rdata.height_delta.resize(count);
			rdata.height_delta.fill(0.0f);
			rdata.mask.resize(count);
			rdata.mask.fill(0.0f);
		}
		_write_rect(rdata.height_delta, patch.region_size, patch.rect, p_use_after ? patch.after_delta : patch.before_delta);
		_write_rect(rdata.mask, patch.region_size, patch.rect, p_use_after ? patch.after_mask : patch.before_mask);
		mark_dirty_rect(patch.region_loc, patch.region_size, patch.rect);
	}
}

int Terrain3DEditLayerStack::add_layer(const String &p_name, int p_blend_mode, float p_opacity) {
	if (int(_layers.size()) >= Terrain3DShaderContract::MAX_EDIT_LAYERS) {
		LOG(ERROR, "Cannot add edit layer: reached MAX_EDIT_LAYERS (", Terrain3DShaderContract::MAX_EDIT_LAYERS, ")");
		return -1;
	}
	EditLayer layer;
	layer.id = _next_layer_id++;
	layer.name = p_name;
	layer.blend_mode = static_cast<BlendMode>(CLAMP(p_blend_mode, int(BLEND_ADD), int(BLEND_MAX)));
	layer.opacity = CLAMP(p_opacity, 0.0f, 1.0f);
	layer.visible = true;
	_layers.push_back(std::move(layer));
	return _layers.back().id;
}

bool Terrain3DEditLayerStack::remove_layer(int p_layer_id) {
	int idx = _find_layer_index(p_layer_id);
	if (idx < 0) {
		return false;
	}
	EditCommand cmd;
	cmd.type = EditCommand::CMD_LAYER_REMOVE;
	cmd.layer_id = p_layer_id;
	cmd.layer_index = idx;
	cmd.removed_layer = _layers[size_t(idx)];

	_mark_region_layer_dirty(_layers[size_t(idx)], 0);
	_layers.erase(_layers.begin() + idx);
	_push_command(std::move(cmd));
	return true;
}

bool Terrain3DEditLayerStack::set_layer_visible(int p_layer_id, bool p_visible) {
	int idx = _find_layer_index(p_layer_id);
	if (idx < 0) {
		return false;
	}
	EditLayer &layer = _layers[size_t(idx)];
	if (layer.visible == p_visible) {
		return true;
	}
	EditCommand cmd;
	cmd.type = EditCommand::CMD_LAYER_VISIBLE;
	cmd.layer_id = p_layer_id;
	cmd.old_visible = layer.visible;
	cmd.new_visible = p_visible;
	layer.visible = p_visible;
	_mark_region_layer_dirty(layer, 0);
	_push_command(std::move(cmd));
	return true;
}

bool Terrain3DEditLayerStack::is_layer_visible(int p_layer_id) const {
	int idx = _find_layer_index(p_layer_id);
	if (idx < 0) {
		return false;
	}
	return _layers[size_t(idx)].visible;
}

bool Terrain3DEditLayerStack::set_layer_opacity(int p_layer_id, float p_opacity) {
	int idx = _find_layer_index(p_layer_id);
	if (idx < 0) {
		return false;
	}
	float clamped = CLAMP(p_opacity, 0.0f, 1.0f);
	EditLayer &layer = _layers[size_t(idx)];
	if (Math::is_equal_approx(layer.opacity, clamped)) {
		return true;
	}
	EditCommand cmd;
	cmd.type = EditCommand::CMD_LAYER_OPACITY;
	cmd.layer_id = p_layer_id;
	cmd.old_opacity = layer.opacity;
	cmd.new_opacity = clamped;
	layer.opacity = clamped;
	_mark_region_layer_dirty(layer, 0);
	_push_command(std::move(cmd));
	return true;
}

float Terrain3DEditLayerStack::get_layer_opacity(int p_layer_id) const {
	int idx = _find_layer_index(p_layer_id);
	if (idx < 0) {
		return 0.0f;
	}
	return _layers[size_t(idx)].opacity;
}

bool Terrain3DEditLayerStack::set_layer_blend_mode(int p_layer_id, int p_blend_mode) {
	int idx = _find_layer_index(p_layer_id);
	if (idx < 0) {
		return false;
	}
	BlendMode clamped = static_cast<BlendMode>(CLAMP(p_blend_mode, int(BLEND_ADD), int(BLEND_MAX)));
	EditLayer &layer = _layers[size_t(idx)];
	if (layer.blend_mode == clamped) {
		return true;
	}
	EditCommand cmd;
	cmd.type = EditCommand::CMD_LAYER_BLEND;
	cmd.layer_id = p_layer_id;
	cmd.old_blend_mode = layer.blend_mode;
	cmd.new_blend_mode = clamped;
	layer.blend_mode = clamped;
	_mark_region_layer_dirty(layer, 0);
	_push_command(std::move(cmd));
	return true;
}

bool Terrain3DEditLayerStack::ensure_base_snapshot(const Vector2i &p_region_loc, const Ref<Terrain3DRegion> &p_region) {
	if (p_region.is_null()) {
		return false;
	}
	Ref<Image> hmap = p_region->get_height_map();
	if (hmap.is_null() || hmap->is_empty()) {
		return false;
	}
	int expected = p_region->get_region_size() * p_region->get_region_size();
	auto it = _base_snapshots.find(p_region_loc);
	if (it != _base_snapshots.end() && it->second.size() == expected) {
		return true;
	}
	PackedFloat32Array base;
	if (!Terrain3DGpuEditor::extract_rf_floats(hmap, base)) {
		return false;
	}
	_base_snapshots[p_region_loc] = std::move(base);
	return true;
}

void Terrain3DEditLayerStack::invalidate_base_snapshot(const Vector2i &p_region_loc) {
	_base_snapshots.erase(p_region_loc);
}

void Terrain3DEditLayerStack::invalidate_base_snapshots() {
	_base_snapshots.clear();
}

bool Terrain3DEditLayerStack::get_composited_heights(const Vector2i &p_region_loc, const Ref<Terrain3DRegion> &p_region, int p_up_to_layer_id, PackedFloat32Array &r_out) {
	if (!ensure_base_snapshot(p_region_loc, p_region)) {
		return false;
	}
	const PackedFloat32Array &base = _base_snapshots[p_region_loc];
	const int count = base.size();
	r_out = base;
	float *out_ptr = r_out.ptrw();

	for (const EditLayer &layer : _layers) {
		if (p_up_to_layer_id >= 0 && layer.id == p_up_to_layer_id) {
			// Composite up to and including this layer's existing state
		}
		if (layer.visible && layer.opacity > 0.0f) {
			auto rit = layer.regions.find(p_region_loc);
			if (rit != layer.regions.end() && rit->second.height_delta.size() == count) {
				const float *delta_ptr = rit->second.height_delta.ptr();
				const float *mask_ptr = rit->second.mask.ptr();
				// When querying the target layer's own current state for an edit stroke, use full opacity
				// so subsequent strokes do not attenuate prior strokes on that layer.
				const float op = (p_up_to_layer_id >= 0 && layer.id == p_up_to_layer_id)
						? 1.0f
						: CLAMP(layer.opacity, 0.0f, 1.0f);
				for (int i = 0; i < count; ++i) {
					float h = out_ptr[i];
					float d = delta_ptr[i];
					float m = mask_ptr[i];
					switch (layer.blend_mode) {
						case BLEND_ADD:
							h += d * op;
							break;
						case BLEND_SUBTRACT:
							h -= d * op;
							break;
						case BLEND_REPLACE:
							if (m > 0.0f) {
								float w = CLAMP(m * op, 0.0f, 1.0f);
								h = h + (d - h) * w;
							}
							break;
						case BLEND_MIN:
							if (m > 0.0f) {
								float w = CLAMP(m * op, 0.0f, 1.0f);
								h = h + (std::min(h, d) - h) * w;
							}
							break;
						case BLEND_MAX:
							if (m > 0.0f) {
								float w = CLAMP(m * op, 0.0f, 1.0f);
								h = h + (std::max(h, d) - h) * w;
							}
							break;
					}
					out_ptr[i] = h;
				}
			}
		}
		if (p_up_to_layer_id >= 0 && layer.id == p_up_to_layer_id) {
			break;
		}
	}
	return true;
}

bool Terrain3DEditLayerStack::prepare_region_patch(
		int p_layer_id,
		const Vector2i &p_region_loc,
		int p_region_size,
		const Rect2i &p_rect,
		const PackedFloat32Array &p_src_heights,
		const PackedFloat32Array &p_dst_heights,
		int p_op_blend_mode,
		RegionPatch &r_patch,
		const PackedFloat32Array *p_explicit_mask) {
	int idx = _find_layer_index(p_layer_id);
	if (idx < 0 || p_region_size <= 0) {
		return false;
	}
	const int count = p_region_size * p_region_size;
	if (p_src_heights.size() != count || p_dst_heights.size() != count) {
		return false;
	}

	const int x0 = std::max(0, p_rect.position.x);
	const int y0 = std::max(0, p_rect.position.y);
	const int end_x = std::min(p_region_size, p_rect.position.x + p_rect.size.x);
	const int end_y = std::min(p_region_size, p_rect.position.y + p_rect.size.y);
	if (end_x <= x0 || end_y <= y0) {
		return false;
	}
	Rect2i clamped(x0, y0, end_x - x0, end_y - y0);

	EditLayer &layer = _layers[size_t(idx)];
	RegionLayerData &rdata = layer.regions[p_region_loc];
	if (rdata.region_size != p_region_size || rdata.height_delta.size() != count) {
		rdata.region_size = p_region_size;
		rdata.height_delta.resize(count);
		rdata.height_delta.fill(0.0f);
		rdata.mask.resize(count);
		rdata.mask.fill(0.0f);
	}

	r_patch.region_loc = p_region_loc;
	r_patch.rect = clamped;
	r_patch.region_size = p_region_size;
	r_patch.before_delta = _extract_rect(rdata.height_delta, p_region_size, clamped);
	r_patch.before_mask = _extract_rect(rdata.mask, p_region_size, clamped);

	const float *src_ptr = p_src_heights.ptr();
	const float *dst_ptr = p_dst_heights.ptr();
	const float *exp_mask = (p_explicit_mask && p_explicit_mask->size() == count) ? p_explicit_mask->ptr() : nullptr;
	float *delta_ptr = rdata.height_delta.ptrw();
	float *mask_ptr = rdata.mask.ptrw();

	for (int py = clamped.position.y; py < end_y; ++py) {
		for (int px = clamped.position.x; px < end_x; ++px) {
			const int i = py * p_region_size + px;
			const float diff = dst_ptr[i] - src_ptr[i];
			const bool touched = (exp_mask && exp_mask[i] > 0.0f) || (std::abs(diff) > 1e-6f);
			if (!touched) {
				continue;
			}
			switch (layer.blend_mode) {
				case BLEND_ADD:
					delta_ptr[i] += diff;
					mask_ptr[i] = 1.0f;
					break;
				case BLEND_SUBTRACT:
					if (p_op_blend_mode == BLEND_SUBTRACT) {
						delta_ptr[i] += -diff;
					} else {
						delta_ptr[i] += diff;
					}
					mask_ptr[i] = 1.0f;
					break;
				case BLEND_REPLACE:
				case BLEND_MIN:
				case BLEND_MAX:
					delta_ptr[i] = dst_ptr[i];
					mask_ptr[i] = exp_mask ? CLAMP(std::max(mask_ptr[i], exp_mask[i]), 0.0f, 1.0f) : 1.0f;
					break;
			}
		}
	}

	r_patch.after_delta = _extract_rect(rdata.height_delta, p_region_size, clamped);
	r_patch.after_mask = _extract_rect(rdata.mask, p_region_size, clamped);
	mark_dirty_rect(p_region_loc, p_region_size, clamped);
	return true;
}

bool Terrain3DEditLayerStack::record_region_edit(
		int p_layer_id,
		const Vector2i &p_region_loc,
		int p_region_size,
		const Rect2i &p_rect,
		const PackedFloat32Array &p_src_heights,
		const PackedFloat32Array &p_dst_heights,
		int p_op_blend_mode,
		const PackedFloat32Array *p_explicit_mask) {
	RegionPatch patch;
	if (!prepare_region_patch(p_layer_id, p_region_loc, p_region_size, p_rect, p_src_heights, p_dst_heights, p_op_blend_mode, patch, p_explicit_mask)) {
		return false;
	}
	std::vector<RegionPatch> patches;
	patches.push_back(std::move(patch));
	return commit_multi_region_edit(p_layer_id, std::move(patches));
}

bool Terrain3DEditLayerStack::commit_multi_region_edit(int p_layer_id, std::vector<RegionPatch> &&p_patches) {
	if (p_patches.empty() || _find_layer_index(p_layer_id) < 0) {
		return false;
	}
	EditCommand cmd;
	cmd.type = EditCommand::CMD_REGION_DELTA;
	cmd.layer_id = p_layer_id;
	cmd.patches = std::move(p_patches);
	_push_command(std::move(cmd));
	return true;
}

void Terrain3DEditLayerStack::mark_dirty_rect(const Vector2i &p_region_loc, int p_region_size, const Rect2i &p_rect) {
	if (p_region_size <= 0 || p_rect.size.x <= 0 || p_rect.size.y <= 0) {
		return;
	}
	const int x0 = std::max(0, p_rect.position.x);
	const int y0 = std::max(0, p_rect.position.y);
	const int end_x = std::min(p_region_size, p_rect.position.x + p_rect.size.x);
	const int end_y = std::min(p_region_size, p_rect.position.y + p_rect.size.y);
	if (end_x <= x0 || end_y <= y0) {
		return;
	}
	const int x1 = end_x - 1;
	const int y1 = end_y - 1;

	const int tx0 = x0 / TILE_SIZE;
	const int ty0 = y0 / TILE_SIZE;
	const int tx1 = x1 / TILE_SIZE;
	const int ty1 = y1 / TILE_SIZE;

	auto &tile_set = _dirty_tiles[p_region_loc];
	for (int ty = ty0; ty <= ty1; ++ty) {
		for (int tx = tx0; tx <= tx1; ++tx) {
			tile_set.insert(Vector2i(tx, ty));
		}
	}
}

bool Terrain3DEditLayerStack::undo() {
	if (_undo_stack.empty()) {
		return false;
	}
	EditCommand cmd = std::move(_undo_stack.back());
	_undo_stack.pop_back();

	switch (cmd.type) {
		case EditCommand::CMD_REGION_DELTA: {
			int idx = _find_layer_index(cmd.layer_id);
			if (idx >= 0) {
				_apply_patch_set(_layers[size_t(idx)], cmd.patches, false);
			}
			break;
		}
		case EditCommand::CMD_LAYER_VISIBLE: {
			int idx = _find_layer_index(cmd.layer_id);
			if (idx >= 0) {
				_layers[size_t(idx)].visible = cmd.old_visible;
				_mark_region_layer_dirty(_layers[size_t(idx)], 0);
			}
			break;
		}
		case EditCommand::CMD_LAYER_OPACITY: {
			int idx = _find_layer_index(cmd.layer_id);
			if (idx >= 0) {
				_layers[size_t(idx)].opacity = cmd.old_opacity;
				_mark_region_layer_dirty(_layers[size_t(idx)], 0);
			}
			break;
		}
		case EditCommand::CMD_LAYER_BLEND: {
			int idx = _find_layer_index(cmd.layer_id);
			if (idx >= 0) {
				_layers[size_t(idx)].blend_mode = cmd.old_blend_mode;
				_mark_region_layer_dirty(_layers[size_t(idx)], 0);
			}
			break;
		}
		case EditCommand::CMD_LAYER_REMOVE: {
			int insert_idx = CLAMP(cmd.layer_index, 0, int(_layers.size()));
			_layers.insert(_layers.begin() + insert_idx, cmd.removed_layer);
			_mark_region_layer_dirty(_layers[size_t(insert_idx)], 0);
			break;
		}
	}

	_redo_stack.push_back(std::move(cmd));
	return true;
}

bool Terrain3DEditLayerStack::redo() {
	if (_redo_stack.empty()) {
		return false;
	}
	EditCommand cmd = std::move(_redo_stack.back());
	_redo_stack.pop_back();

	switch (cmd.type) {
		case EditCommand::CMD_REGION_DELTA: {
			int idx = _find_layer_index(cmd.layer_id);
			if (idx >= 0) {
				_apply_patch_set(_layers[size_t(idx)], cmd.patches, true);
			}
			break;
		}
		case EditCommand::CMD_LAYER_VISIBLE: {
			int idx = _find_layer_index(cmd.layer_id);
			if (idx >= 0) {
				_layers[size_t(idx)].visible = cmd.new_visible;
				_mark_region_layer_dirty(_layers[size_t(idx)], 0);
			}
			break;
		}
		case EditCommand::CMD_LAYER_OPACITY: {
			int idx = _find_layer_index(cmd.layer_id);
			if (idx >= 0) {
				_layers[size_t(idx)].opacity = cmd.new_opacity;
				_mark_region_layer_dirty(_layers[size_t(idx)], 0);
			}
			break;
		}
		case EditCommand::CMD_LAYER_BLEND: {
			int idx = _find_layer_index(cmd.layer_id);
			if (idx >= 0) {
				_layers[size_t(idx)].blend_mode = cmd.new_blend_mode;
				_mark_region_layer_dirty(_layers[size_t(idx)], 0);
			}
			break;
		}
		case EditCommand::CMD_LAYER_REMOVE: {
			int idx = _find_layer_index(cmd.layer_id);
			if (idx >= 0) {
				_mark_region_layer_dirty(_layers[size_t(idx)], 0);
				_layers.erase(_layers.begin() + idx);
			}
			break;
		}
	}

	_undo_stack.push_back(std::move(cmd));
	return true;
}

void Terrain3DEditLayerStack::clear_history() {
	_undo_stack.clear();
	_redo_stack.clear();
}

int Terrain3DEditLayerStack::bake_dirty_tiles(Terrain3D *p_terrain) {
	if (!p_terrain || !p_terrain->get_data() || _dirty_tiles.empty()) {
		return 0;
	}

	Terrain3DData *data = p_terrain->get_data();
	const real_t vs = p_terrain->get_vertex_spacing();
	int baked_tiles = 0;
	_last_baked_rects.clear();

	std::vector<Terrain3DDirtyRegionEvent> dirty_events;
	std::vector<Ref<Terrain3DRegion>> edited_regions;

	for (const auto &entry : _dirty_tiles) {
		const Vector2i &region_loc = entry.first;
		const auto &tiles = entry.second;
		if (tiles.empty()) {
			continue;
		}

		Ref<Terrain3DRegion> region = data->get_region(region_loc);
		if (region.is_null() || region->is_deleted()) {
			continue;
		}
		if (!ensure_base_snapshot(region_loc, region)) {
			continue;
		}

		const int rsize = region->get_region_size();
		const PackedFloat32Array &base = _base_snapshots[region_loc];
		const float *base_ptr = base.ptr();

		PackedFloat32Array out_heights;
		if (!Terrain3DGpuEditor::extract_rf_floats(region->get_height_map(), out_heights)) {
			continue;
		}
		float *out_ptr = out_heights.ptrw();

		// Pre-collect active layer pointers for this region
		struct ActiveLayerRef {
			BlendMode blend_mode;
			float opacity;
			const float *delta;
			const float *mask;
		};
		std::vector<ActiveLayerRef> active_layers;
		active_layers.reserve(_layers.size());
		for (const EditLayer &layer : _layers) {
			if (!layer.visible || layer.opacity <= 0.0f) {
				continue;
			}
			auto rit = layer.regions.find(region_loc);
			if (rit == layer.regions.end() || rit->second.height_delta.size() != base.size()) {
				continue;
			}
			active_layers.push_back({
					layer.blend_mode,
					CLAMP(layer.opacity, 0.0f, 1.0f),
					rit->second.height_delta.ptr(),
					rit->second.mask.ptr(),
			});
		}

		int min_rx = rsize;
		int min_ry = rsize;
		int max_rx = 0;
		int max_ry = 0;

		for (const Vector2i &tile : tiles) {
			const int x0 = tile.x * TILE_SIZE;
			const int y0 = tile.y * TILE_SIZE;
			if (x0 >= rsize || y0 >= rsize || x0 < 0 || y0 < 0) {
				continue;
			}
			const int x1 = std::min(x0 + TILE_SIZE, rsize);
			const int y1 = std::min(y0 + TILE_SIZE, rsize);

			for (int py = y0; py < y1; ++py) {
				for (int px = x0; px < x1; ++px) {
					const int idx = py * rsize + px;
					float h = base_ptr[idx];
					for (const ActiveLayerRef &al : active_layers) {
						const float d = al.delta[idx];
						const float m = al.mask[idx];
						switch (al.blend_mode) {
							case BLEND_ADD:
								h += d * al.opacity;
								break;
							case BLEND_SUBTRACT:
								h -= d * al.opacity;
								break;
							case BLEND_REPLACE:
								if (m > 0.0f) {
									float w = CLAMP(m * al.opacity, 0.0f, 1.0f);
									h = h + (d - h) * w;
								}
								break;
							case BLEND_MIN:
								if (m > 0.0f) {
									float w = CLAMP(m * al.opacity, 0.0f, 1.0f);
									h = h + (std::min(h, d) - h) * w;
								}
								break;
							case BLEND_MAX:
								if (m > 0.0f) {
									float w = CLAMP(m * al.opacity, 0.0f, 1.0f);
									h = h + (std::max(h, d) - h) * w;
								}
								break;
						}
					}
					out_ptr[idx] = h;
				}
			}

			Rect2i tile_rect(x0, y0, x1 - x0, y1 - y0);
			_last_baked_rects.push_back(tile_rect);
			min_rx = std::min(min_rx, x0);
			min_ry = std::min(min_ry, y0);
			max_rx = std::max(max_rx, x1);
			max_ry = std::max(max_ry, y1);
			++baked_tiles;
		}

		if (min_rx < max_rx && min_ry < max_ry) {
			Terrain3DGpuEditor::write_rf_floats(region->get_height_map(), out_heights);
			region->set_edited(true);
			region->set_modified(true);
			region->calc_height_range();
			edited_regions.push_back(region);

			Rect2i region_dirty_rect(min_rx, min_ry, max_rx - min_rx, max_ry - min_ry);
			Vector2 hrange = region->get_height_range();
			Vector2i world_px_origin = region_loc * rsize + region_dirty_rect.position;
			AABB dirty_aabb(
					Vector3(world_px_origin.x * vs, hrange.x, world_px_origin.y * vs),
					Vector3(region_dirty_rect.size.x * vs, std::max(0.01f, hrange.y - hrange.x), region_dirty_rect.size.y * vs));
			data->add_edited_area(dirty_aabb);

			Terrain3DDirtyRegionEvent evt;
			evt.region_loc = region_loc;
			evt.pixel_rect = region_dirty_rect;
			evt.world_aabb = dirty_aabb;
			evt.map_mask = MAP_MASK_HEIGHT;
			evt.source = DIRTY_SOURCE_LAYER_BAKE;
			dirty_events.push_back(evt);
		}
	}

	_dirty_tiles.clear();

	if (!edited_regions.empty()) {
		data->update_maps(TYPE_HEIGHT, false, false);
		for (Ref<Terrain3DRegion> &region : edited_regions) {
			region->set_edited(false);
		}
		data->calc_height_range();
		for (const Terrain3DDirtyRegionEvent &evt : dirty_events) {
			p_terrain->notify_dirty_region(evt);
		}
		if (p_terrain->get_collision_mode() == Terrain3DCollision::DYNAMIC_EDITOR) {
			p_terrain->get_collision()->update(V2I_MAX, true);
		}
		p_terrain->snap();
	}

	return baked_tiles;
}
