// Copyright © 2023-2026 Cory Petkovsek, Roope Palmroos, and Contributors.

#include <algorithm>
#include <cmath>
#include <cstring>

#include "logger.h"
#include "terrain_3d.h"
#include "terrain_3d_data.h"
#include "terrain_3d_rvt.h"
#include "terrain_3d_telemetry.h"
#include "terrain_3d_util.h"

namespace {

inline uint8_t float_to_u8(real_t p_v) {
	real_t c = CLAMP(p_v, 0.0f, 1.0f);
	return static_cast<uint8_t>(c * 255.0f + 0.5f);
}

inline void sample_rgba8_wrapped(const uint8_t *p_data, int p_w, int p_h, real_t p_u, real_t p_v, real_t &r_r, real_t &r_g, real_t &r_b, real_t &r_a) {
	if (!p_data || p_w <= 0 || p_h <= 0) {
		return;
	}
	real_t fu = p_u - Math::floor(p_u);
	real_t fv = p_v - Math::floor(p_v);
	int ix = CLAMP(static_cast<int>(fu * real_t(p_w)), 0, p_w - 1);
	int iy = CLAMP(static_cast<int>(fv * real_t(p_h)), 0, p_h - 1);
	const size_t idx = (static_cast<size_t>(iy) * static_cast<size_t>(p_w) + static_cast<size_t>(ix)) * 4ULL;
	constexpr real_t inv255 = 1.0f / 255.0f;
	r_r = real_t(p_data[idx + 0]) * inv255;
	r_g = real_t(p_data[idx + 1]) * inv255;
	r_b = real_t(p_data[idx + 2]) * inv255;
	r_a = real_t(p_data[idx + 3]) * inv255;
}

} // namespace

Terrain3DRvtCache::~Terrain3DRvtCache() {
	destroy();
}

void Terrain3DRvtCache::_ensure_dummy() {
	if (_dummy_tex.is_null()) {
		Ref<Image> img = Image::create_empty(1, 1, false, Image::FORMAT_RGBA8);
		img->fill(Color(0.5f, 0.5f, 1.0f, 0.0f));
		_dummy_tex = ImageTexture::create_from_image(img);
	}
}

void Terrain3DRvtCache::initialize(const int p_atlas_grid, const real_t p_tile_world_size) {
	destroy();
	_atlas_grid_size = CLAMP(p_atlas_grid, 2, 16);
	_tile_world_size = MAX(p_tile_world_size, 8.0f);

	const int total_slots = _atlas_grid_size * _atlas_grid_size;
	_slots.resize(total_slots);
	_free_slots.reserve(total_slots);
	for (int i = total_slots - 1; i >= 0; --i) {
		_slots[i].slot_coords = Vector2i(i % _atlas_grid_size, i / _atlas_grid_size);
		_slots[i].occupied = false;
		_slots[i].last_used = 0;
		_free_slots.push_back(i);
	}
	_tile_to_slot.clear();
	_indirection_origin = Vector2i(-INDIRECTION_SIZE / 2, -INDIRECTION_SIZE / 2);
	_access_counter = 0;
	_hits = 0;
	_misses = 0;
	_evictions = 0;
	_invalidations = 0;
	_bakes = 0;
	_ensure_dummy();
}

void Terrain3DRvtCache::destroy() {
	_slots.clear();
	_free_slots.clear();
	_tile_to_slot.clear();
	_albedo_atlas_tex.unref();
	_normal_atlas_tex.unref();
	_indirection_tex.unref();
	_albedo_atlas_img.unref();
	_normal_atlas_img.unref();
	_indirection_img.unref();
	_dummy_tex.unref();
	_scratch_albedo.clear();
	_scratch_normal.clear();
	_atlas_allocated = false;
	_atlas_dirty = false;
	_indirection_dirty = false;
}

void Terrain3DRvtCache::ensure_allocated() {
	_ensure_dummy();
	if (_atlas_allocated) {
		return;
	}
	if (_slots.empty()) {
		initialize(_atlas_grid_size, _tile_world_size);
	}
	const int atlas_px = _atlas_grid_size * TILE_SIZE;
	_albedo_atlas_img = Image::create_empty(atlas_px, atlas_px, false, Image::FORMAT_RGBA8);
	_normal_atlas_img = Image::create_empty(atlas_px, atlas_px, false, Image::FORMAT_RGBA8);
	_albedo_atlas_img->fill(Color(0.2f, 0.2f, 0.2f, 0.7f));
	_normal_atlas_img->fill(Color(0.5f, 0.5f, 1.0f, 1.0f));

	_indirection_img = Image::create_empty(INDIRECTION_SIZE, INDIRECTION_SIZE, false, Image::FORMAT_RGBA8);
	_indirection_img->fill(Color(0.0f, 0.0f, 0.0f, 0.0f));

	_albedo_atlas_tex = ImageTexture::create_from_image(_albedo_atlas_img);
	_normal_atlas_tex = ImageTexture::create_from_image(_normal_atlas_img);
	_indirection_tex = ImageTexture::create_from_image(_indirection_img);

	const int64_t tile_bytes = static_cast<int64_t>(TILE_SIZE) * static_cast<int64_t>(TILE_SIZE) * 4LL;
	_scratch_albedo.resize(tile_bytes);
	_scratch_normal.resize(tile_bytes);

	_atlas_allocated = true;
	_atlas_dirty = false;
	_indirection_dirty = false;
}

void Terrain3DRvtCache::set_tile_world_size(const real_t p_size) {
	real_t clamped = MAX(p_size, 8.0f);
	if (Math::is_equal_approx(_tile_world_size, clamped)) {
		return;
	}
	_tile_world_size = clamped;
	invalidate_all();
}

void Terrain3DRvtCache::_set_indirection_entry(const Vector2i &p_global_tile, const Vector2i &p_slot_coords, bool p_valid) {
	if (_indirection_img.is_null()) {
		return;
	}
	const int rx = p_global_tile.x - _indirection_origin.x;
	const int rz = p_global_tile.y - _indirection_origin.y;
	if (rx < 0 || rz < 0 || rx >= INDIRECTION_SIZE || rz >= INDIRECTION_SIZE) {
		return;
	}
	if (p_valid) {
		_indirection_img->set_pixel(rx, rz, Color(real_t(p_slot_coords.x) / 255.0f, real_t(p_slot_coords.y) / 255.0f, 0.0f, 1.0f));
	} else {
		_indirection_img->set_pixel(rx, rz, Color(0.0f, 0.0f, 0.0f, 0.0f));
	}
	_indirection_dirty = true;
}

void Terrain3DRvtCache::_rebuild_indirection_window() {
	if (_indirection_img.is_null()) {
		return;
	}
	_indirection_img->fill(Color(0.0f, 0.0f, 0.0f, 0.0f));
	for (const SlotEntry &slot : _slots) {
		if (slot.occupied && slot.tile_id.lod == 0) {
			_set_indirection_entry(slot.global_tile_coords, slot.slot_coords, true);
		}
	}
	_indirection_dirty = true;
}

int Terrain3DRvtCache::_allocate_slot() {
	if (!_free_slots.empty()) {
		int idx = _free_slots.back();
		_free_slots.pop_back();
		return idx;
	}

	// Evict least-recently-used occupied slot.
	int lru_idx = -1;
	uint64_t oldest_use = UINT64_MAX;
	for (size_t i = 0; i < _slots.size(); ++i) {
		if (_slots[i].occupied && _slots[i].last_used < oldest_use) {
			oldest_use = _slots[i].last_used;
			lru_idx = static_cast<int>(i);
		}
	}
	if (lru_idx < 0) {
		return -1;
	}
	SlotEntry &victim = _slots[lru_idx];
	if (victim.tile_id.lod == 0) {
		_set_indirection_entry(victim.global_tile_coords, victim.slot_coords, false);
	}
	_tile_to_slot.erase(victim.tile_id);
	victim.occupied = false;
	++_evictions;
	return lru_idx;
}

void Terrain3DRvtCache::_compute_tile_world_bounds(const Terrain3DTileId &p_tile_id, const Terrain3DData *p_data,
		real_t &r_x0, real_t &r_z0, real_t &r_span, Vector2i &r_global_tile) const {
	int region_size = 256;
	real_t vertex_spacing = 1.0f;
	if (p_data && p_data->_region_size > 0) {
		region_size = p_data->_region_size;
		vertex_spacing = p_data->_vertex_spacing;
	}
	const real_t region_world_size = real_t(region_size) * vertex_spacing;
	r_span = _tile_world_size * real_t(1 << CLAMP(p_tile_id.lod, 0, 6));
	const real_t approx_x = real_t(p_tile_id.region_loc.x) * region_world_size + (real_t(p_tile_id.tile_coords.x) + 0.5f) * r_span;
	const real_t approx_z = real_t(p_tile_id.region_loc.y) * region_world_size + (real_t(p_tile_id.tile_coords.y) + 0.5f) * r_span;
	r_global_tile = Vector2i(
			static_cast<int32_t>(Math::floor(approx_x / r_span)),
			static_cast<int32_t>(Math::floor(approx_z / r_span)));
	r_x0 = real_t(r_global_tile.x) * r_span;
	r_z0 = real_t(r_global_tile.y) * r_span;
}

void Terrain3DRvtCache::_prepare_cpu_assets(const Ref<Terrain3DAssets> &p_assets, std::vector<CachedCpuAsset> &r_out) const {
	r_out.clear();
	if (p_assets.is_null()) {
		return;
	}
	const int count = MIN(p_assets->get_texture_count(), Terrain3DAssets::MAX_TEXTURES);
	r_out.resize(count);
	for (int i = 0; i < count; ++i) {
		CachedCpuAsset &dst = r_out[i];
		Ref<Terrain3DTextureAsset> tex = p_assets->get_texture_asset(i);
		if (tex.is_null()) {
			continue;
		}
		dst.albedo_color = tex->get_albedo_color();
		dst.roughness_mod = tex->get_roughness();
		dst.ao_strength = tex->get_ao_strength();
		dst.uv_scale = tex->get_uv_scale();

		Ref<Texture2D> alb_tex = tex->get_albedo_texture();
		if (alb_tex.is_valid()) {
			Ref<Image> img = alb_tex->get_image();
			if (img.is_valid() && !img->is_empty()) {
				if (img->is_compressed() || img->get_format() != Image::FORMAT_RGBA8) {
					img = img->duplicate();
					if (img->is_compressed()) {
						img->decompress();
					}
					if (img->get_format() != Image::FORMAT_RGBA8) {
						img->convert(Image::FORMAT_RGBA8);
					}
				}
				if (img->get_format() == Image::FORMAT_RGBA8) {
					dst.albedo_img = img;
					dst.albedo_w = img->get_width();
					dst.albedo_h = img->get_height();
					dst.albedo_ptr = img->get_data().ptr();
				}
			}
		}

		Ref<Texture2D> nrm_tex = tex->get_normal_texture();
		if (nrm_tex.is_valid()) {
			Ref<Image> img = nrm_tex->get_image();
			if (img.is_valid() && !img->is_empty()) {
				if (img->is_compressed() || img->get_format() != Image::FORMAT_RGBA8) {
					img = img->duplicate();
					if (img->is_compressed()) {
						img->decompress();
					}
					if (img->get_format() != Image::FORMAT_RGBA8) {
						img->convert(Image::FORMAT_RGBA8);
					}
				}
				if (img->get_format() == Image::FORMAT_RGBA8) {
					dst.normal_img = img;
					dst.normal_w = img->get_width();
					dst.normal_h = img->get_height();
					dst.normal_ptr = img->get_data().ptr();
				}
			}
		}
	}
}

void Terrain3DRvtCache::_bake_tile(const SlotEntry &p_slot, const Terrain3DData *p_data, const std::vector<CachedCpuAsset> &p_assets) {
	ensure_allocated();

	uint8_t *out_alb = _scratch_albedo.ptrw();
	uint8_t *out_nrm = _scratch_normal.ptrw();

	const int region_size = (p_data && p_data->_region_size > 0) ? p_data->_region_size : 256;
	const real_t vertex_spacing = (p_data && p_data->_vertex_spacing > 0.0f) ? p_data->_vertex_spacing : 1.0f;
	const real_t inv_spacing = 1.0f / vertex_spacing;
	const real_t step_world = p_slot.world_span / real_t(TILE_SIZE);

	Vector2i cached_rloc = V2I_MAX;
	const Terrain3DRegion *cached_region = nullptr;
	Ref<Image> cached_ctrl_img;
	Ref<Image> cached_color_img;
	const uint32_t *cached_ctrl_ptr = nullptr;
	const uint8_t *cached_color_ptr = nullptr;
	bool color_is_rgba8 = false;

	const int asset_count = static_cast<int>(p_assets.size());

	for (int py = 0; py < TILE_SIZE; ++py) {
		const real_t wz = p_slot.world_z0 + (real_t(py) + 0.5f) * step_world;
		const int32_t vgrid_z = static_cast<int32_t>(Math::floor(wz * inv_spacing));
		const int32_t rloc_z = int_divide_floor(vgrid_z, int32_t(region_size));
		const int lpy = Math::posmod(vgrid_z, region_size);

		for (int px = 0; px < TILE_SIZE; ++px) {
			const real_t wx = p_slot.world_x0 + (real_t(px) + 0.5f) * step_world;
			const int32_t vgrid_x = static_cast<int32_t>(Math::floor(wx * inv_spacing));
			const int32_t rloc_x = int_divide_floor(vgrid_x, int32_t(region_size));
			const Vector2i rloc(rloc_x, rloc_z);

			if (rloc != cached_rloc) {
				cached_rloc = rloc;
				cached_region = p_data ? p_data->get_region_ptr(rloc) : nullptr;
				cached_ctrl_ptr = nullptr;
				cached_color_ptr = nullptr;
				color_is_rgba8 = false;
				if (cached_region && !cached_region->is_deleted()) {
					cached_ctrl_img = cached_region->get_control_map();
					if (cached_ctrl_img.is_valid() && cached_ctrl_img->get_format() == Image::FORMAT_RF) {
						cached_ctrl_ptr = reinterpret_cast<const uint32_t *>(cached_ctrl_img->get_data().ptr());
					}
					cached_color_img = cached_region->get_active_color_map();
					if (cached_color_img.is_valid() && !cached_color_img->is_empty()) {
						if (cached_color_img->is_compressed()) {
							cached_color_img = cached_color_img->duplicate();
							cached_color_img->decompress();
						}
						if (cached_color_img->get_format() != Image::FORMAT_RGBA8) {
							if (cached_color_img == cached_region->get_active_color_map()) {
								cached_color_img = cached_color_img->duplicate();
							}
							cached_color_img->convert(Image::FORMAT_RGBA8);
						}
						if (cached_color_img->get_format() == Image::FORMAT_RGBA8) {
							cached_color_ptr = cached_color_img->get_data().ptr();
							color_is_rgba8 = true;
						}
					}
				}
			}

			const size_t out_idx = (static_cast<size_t>(py) * static_cast<size_t>(TILE_SIZE) + static_cast<size_t>(px)) * 4ULL;

			if (!cached_region || cached_region->is_deleted()) {
				out_alb[out_idx + 0] = 51;
				out_alb[out_idx + 1] = 51;
				out_alb[out_idx + 2] = 51;
				out_alb[out_idx + 3] = 179;
				out_nrm[out_idx + 0] = 128;
				out_nrm[out_idx + 1] = 128;
				out_nrm[out_idx + 2] = 255;
				out_nrm[out_idx + 3] = 255;
				continue;
			}

			const int lpx = Math::posmod(vgrid_x, region_size);
			const size_t map_idx = static_cast<size_t>(lpy) * static_cast<size_t>(region_size) + static_cast<size_t>(lpx);

			uint32_t control = cached_ctrl_ptr ? cached_ctrl_ptr[map_idx] : 0u;
			Color cmap = COLOR_ROUGHNESS;
			if (cached_color_ptr && color_is_rgba8) {
				const size_t c_idx = map_idx * 4ULL;
				constexpr real_t inv255 = 1.0f / 255.0f;
				cmap = Color(
						real_t(cached_color_ptr[c_idx + 0]) * inv255,
						real_t(cached_color_ptr[c_idx + 1]) * inv255,
						real_t(cached_color_ptr[c_idx + 2]) * inv255,
						real_t(cached_color_ptr[c_idx + 3]) * inv255);
			}

			const int base_id = static_cast<int>(get_base(control));
			const int over_id = static_cast<int>(get_overlay(control));
			const real_t blend = real_t(get_blend(control)) / 255.0f;
			const real_t angle = real_t(get_uv_rotation(control)) * (-Math::TAU / 16.0f);
			const int scale_bits = static_cast<int>(get_uv_scale(control));
			const real_t ctrl_scale = 0.9f - real_t(((scale_bits + 3) % 8) + 1) * 0.1f;

			const real_t ca = Math::cos(angle);
			const real_t sa = Math::sin(angle);
			const real_t sx = wx * ctrl_scale;
			const real_t sz = wz * ctrl_scale;
			const real_t rx = ca * sx + sa * sz;
			const real_t rz = ca * sz - sa * sx;

			auto eval_layer = [&](int id, real_t &r_r, real_t &r_g, real_t &r_b, real_t &r_h,
									  real_t &r_nx, real_t &r_ny, real_t &r_nz, real_t &r_rough, real_t &r_ao) {
				r_r = 0.5f;
				r_g = 0.5f;
				r_b = 0.5f;
				r_h = 0.5f;
				r_nx = 0.5f;
				r_ny = 0.5f;
				r_nz = 1.0f;
				r_rough = 0.7f;
				r_ao = 1.0f;
				if (id < 0 || id >= asset_count) {
					return;
				}
				const CachedCpuAsset &a = p_assets[id];
				const real_t u = rx * a.uv_scale;
				const real_t v = rz * a.uv_scale;
				if (a.albedo_ptr) {
					sample_rgba8_wrapped(a.albedo_ptr, a.albedo_w, a.albedo_h, u, v, r_r, r_g, r_b, r_h);
				} else {
					r_r = 1.0f;
					r_g = 1.0f;
					r_b = 1.0f;
				}
				r_r *= a.albedo_color.r;
				r_g *= a.albedo_color.g;
				r_b *= a.albedo_color.b;

				if (a.normal_ptr) {
					real_t nr_z = 1.0f;
					sample_rgba8_wrapped(a.normal_ptr, a.normal_w, a.normal_h, u, v, r_nx, r_ny, nr_z, r_rough);
					real_t tx = r_nx * 2.0f - 1.0f;
					real_t ty = r_ny * 2.0f - 1.0f;
					real_t tz = nr_z * 2.0f - 1.0f;
					real_t len = Math::sqrt(tx * tx + ty * ty + tz * tz);
					real_t ao_raw = len * 2.0f - 1.0f;
					r_ao = Math::lerp(ao_raw * ao_raw * a.ao_strength + 1.0f - a.ao_strength, 1.0f, r_h * r_h);
					if (len > 1e-4f) {
						real_t inv_l = 1.0f / len;
						tx *= inv_l;
						ty *= inv_l;
						tz *= inv_l;
					} else {
						tx = 0.0f;
						ty = 0.0f;
						tz = 1.0f;
					}
					r_nx = tx * 0.5f + 0.5f;
					r_ny = ty * 0.5f + 0.5f;
					r_nz = tz * 0.5f + 0.5f;
				}
				r_rough = CLAMP(r_rough + a.roughness_mod, 0.0f, 1.0f);
			};

			real_t r0, g0, b0, h0, nx0, ny0, nz0, rgh0, ao0;
			eval_layer(base_id, r0, g0, b0, h0, nx0, ny0, nz0, rgh0, ao0);

			real_t out_r = r0, out_g = g0, out_b = b0;
			real_t out_nx = nx0, out_ny = ny0, out_nz = nz0;
			real_t out_rgh = rgh0, out_ao = ao0;

			if (blend > 0.0f && over_id != base_id) {
				real_t r1, g1, b1, h1, nx1, ny1, nz1, rgh1, ao1;
				eval_layer(over_id, r1, g1, b1, h1, nx1, ny1, nz1, rgh1, ao1);
				// Height-biased blend
				real_t w0 = Math::exp(8.0f * ((1.0f - blend) + h0));
				real_t w1 = Math::exp(8.0f * (blend + h1));
				real_t w_sum = MAX(w0 + w1, 1e-6f);
				real_t t = w1 / w_sum;
				out_r = Math::lerp(r0, r1, t);
				out_g = Math::lerp(g0, g1, t);
				out_b = Math::lerp(b0, b1, t);
				out_nx = Math::lerp(nx0, nx1, t);
				out_ny = Math::lerp(ny0, ny1, t);
				out_nz = Math::lerp(nz0, nz1, t);
				out_rgh = Math::lerp(rgh0, rgh1, t);
				out_ao = Math::lerp(ao0, ao1, t);
			}

			out_r *= cmap.r;
			out_g *= cmap.g;
			out_b *= cmap.b;
			const real_t wetness = cmap.a * -2.0f + 1.0f;
			out_rgh = CLAMP(out_rgh - wetness, 0.0f, 1.0f);

			out_alb[out_idx + 0] = float_to_u8(out_r);
			out_alb[out_idx + 1] = float_to_u8(out_g);
			out_alb[out_idx + 2] = float_to_u8(out_b);
			out_alb[out_idx + 3] = float_to_u8(out_rgh);

			out_nrm[out_idx + 0] = float_to_u8(out_nx);
			out_nrm[out_idx + 1] = float_to_u8(out_ny);
			out_nrm[out_idx + 2] = float_to_u8(out_nz);
			out_nrm[out_idx + 3] = float_to_u8(out_ao);
		}
	}

	Ref<Image> tile_alb = Image::create_from_data(TILE_SIZE, TILE_SIZE, false, Image::FORMAT_RGBA8, _scratch_albedo);
	Ref<Image> tile_nrm = Image::create_from_data(TILE_SIZE, TILE_SIZE, false, Image::FORMAT_RGBA8, _scratch_normal);
	const Vector2i dst_px = p_slot.slot_coords * TILE_SIZE;
	const Rect2i src_rect(0, 0, TILE_SIZE, TILE_SIZE);
	_albedo_atlas_img->blit_rect(tile_alb, src_rect, dst_px);
	_normal_atlas_img->blit_rect(tile_nrm, src_rect, dst_px);
	_atlas_dirty = true;
	++_bakes;
}

bool Terrain3DRvtCache::has_tile(const Terrain3DTileId &p_tile_id) const {
	return _tile_to_slot.find(p_tile_id) != _tile_to_slot.end();
}

bool Terrain3DRvtCache::request_tile(const Terrain3DTileId &p_tile_id, const Terrain3DData *p_data,
		const Ref<Terrain3DAssets> &p_assets, Terrain3DTelemetry *p_telemetry, bool p_upload_immediately) {
	ensure_allocated();

	auto it = _tile_to_slot.find(p_tile_id);
	if (it != _tile_to_slot.end()) {
		SlotEntry &slot = _slots[it->second];
		slot.last_used = ++_access_counter;
		++_hits;
		if (p_telemetry) {
			p_telemetry->record_rvt_hit();
		}
		return true;
	}

	++_misses;
	if (p_telemetry) {
		p_telemetry->record_rvt_miss();
	}

	int slot_idx = _allocate_slot();
	if (slot_idx < 0) {
		return false;
	}

	SlotEntry &slot = _slots[slot_idx];
	slot.tile_id = p_tile_id;
	slot.occupied = true;
	slot.last_used = ++_access_counter;
	_compute_tile_world_bounds(p_tile_id, p_data, slot.world_x0, slot.world_z0, slot.world_span, slot.global_tile_coords);

	std::vector<CachedCpuAsset> cpu_assets;
	_prepare_cpu_assets(p_assets, cpu_assets);
	_bake_tile(slot, p_data, cpu_assets);

	_tile_to_slot[p_tile_id] = slot_idx;
	if (p_tile_id.lod == 0) {
		_set_indirection_entry(slot.global_tile_coords, slot.slot_coords, true);
	}

	if (p_upload_immediately) {
		flush_uploads();
	}
	return true;
}

int Terrain3DRvtCache::update_for_position(const Vector3 &p_world_pos, const real_t p_radius, const int p_lod,
		const Terrain3DData *p_data, const Ref<Terrain3DAssets> &p_assets,
		Terrain3DTelemetry *p_telemetry, const int p_max_bakes) {
	ensure_allocated();

	const int32_t lod = CLAMP(p_lod, 0, 6);
	const real_t span = _tile_world_size * real_t(1 << lod);
	const Vector2i center_global(
			static_cast<int32_t>(Math::floor(p_world_pos.x / span)),
			static_cast<int32_t>(Math::floor(p_world_pos.z / span)));

	if (lod == 0) {
		Vector2i desired_origin = center_global - Vector2i(INDIRECTION_SIZE / 2, INDIRECTION_SIZE / 2);
		if (desired_origin != _indirection_origin) {
			_indirection_origin = desired_origin;
			_rebuild_indirection_window();
		}
	}

	const int tile_rad = MAX(0, static_cast<int>(Math::ceil(p_radius / span)));
	struct TileCandidate {
		Terrain3DTileId id;
		real_t dist_sq;
	};
	std::vector<TileCandidate> candidates;

	const int region_size = (p_data && p_data->_region_size > 0) ? p_data->_region_size : 256;
	const real_t vertex_spacing = (p_data && p_data->_vertex_spacing > 0.0f) ? p_data->_vertex_spacing : 1.0f;
	const real_t region_world = real_t(region_size) * vertex_spacing;

	for (int dz = -tile_rad; dz <= tile_rad; ++dz) {
		for (int dx = -tile_rad; dx <= tile_rad; ++dx) {
			const int gx = center_global.x + dx;
			const int gz = center_global.y + dz;
			const real_t cx = (real_t(gx) + 0.5f) * span;
			const real_t cz = (real_t(gz) + 0.5f) * span;
			const real_t ddx = cx - p_world_pos.x;
			const real_t ddz = cz - p_world_pos.z;
			const real_t d2 = ddx * ddx + ddz * ddz;
			if (d2 > (p_radius + span) * (p_radius + span)) {
				continue;
			}
			const Vector2i rloc(
					static_cast<int32_t>(Math::floor(cx / region_world)),
					static_cast<int32_t>(Math::floor(cz / region_world)));
			if (p_data && !p_data->has_region(rloc)) {
				continue;
			}
			const real_t r_x0 = real_t(rloc.x) * region_world;
			const real_t r_z0 = real_t(rloc.y) * region_world;
			const Vector2i local_tile(
					static_cast<int32_t>(Math::floor((cx - r_x0) / span)),
					static_cast<int32_t>(Math::floor((cz - r_z0) / span)));
			Terrain3DTileId tid{ rloc, local_tile, lod };
			candidates.push_back(TileCandidate{ tid, d2 });
		}
	}

	std::sort(candidates.begin(), candidates.end(), [](const TileCandidate &a, const TileCandidate &b) {
		return a.dist_sq < b.dist_sq;
	});

	std::vector<CachedCpuAsset> cpu_assets;
	bool prepared_assets = false;
	int baked_count = 0;

	for (const TileCandidate &c : candidates) {
		if (has_tile(c.id)) {
			request_tile(c.id, p_data, p_assets, p_telemetry, false);
		} else if (baked_count < p_max_bakes) {
			if (!prepared_assets) {
				_prepare_cpu_assets(p_assets, cpu_assets);
				prepared_assets = true;
			}
			++_misses;
			if (p_telemetry) {
				p_telemetry->record_rvt_miss();
			}
			int slot_idx = _allocate_slot();
			if (slot_idx >= 0) {
				SlotEntry &slot = _slots[slot_idx];
				slot.tile_id = c.id;
				slot.occupied = true;
				slot.last_used = ++_access_counter;
				_compute_tile_world_bounds(c.id, p_data, slot.world_x0, slot.world_z0, slot.world_span, slot.global_tile_coords);
				_bake_tile(slot, p_data, cpu_assets);
				_tile_to_slot[c.id] = slot_idx;
				if (c.id.lod == 0) {
					_set_indirection_entry(slot.global_tile_coords, slot.slot_coords, true);
				}
				++baked_count;
			}
		}
	}

	flush_uploads();
	return baked_count;
}

void Terrain3DRvtCache::flush_uploads() {
	if (!_atlas_allocated) {
		return;
	}
	if (_atlas_dirty) {
		if (_albedo_atlas_tex.is_valid() && _albedo_atlas_img.is_valid()) {
			_albedo_atlas_tex->update(_albedo_atlas_img);
		}
		if (_normal_atlas_tex.is_valid() && _normal_atlas_img.is_valid()) {
			_normal_atlas_tex->update(_normal_atlas_img);
		}
		_atlas_dirty = false;
	}
	if (_indirection_dirty) {
		if (_indirection_tex.is_valid() && _indirection_img.is_valid()) {
			_indirection_tex->update(_indirection_img);
		}
		_indirection_dirty = false;
	}
}

int Terrain3DRvtCache::invalidate_region(const Terrain3DDirtyRegionEvent &p_event) {
	if (p_event.map_mask == MAP_MASK_NONE || _tile_to_slot.empty()) {
		return 0;
	}

	const bool has_aabb = (p_event.world_aabb.size.x > 0.0f && p_event.world_aabb.size.z > 0.0f);
	const real_t ev_min_x = p_event.world_aabb.position.x;
	const real_t ev_max_x = p_event.world_aabb.position.x + p_event.world_aabb.size.x;
	const real_t ev_min_z = p_event.world_aabb.position.z;
	const real_t ev_max_z = p_event.world_aabb.position.z + p_event.world_aabb.size.z;

	int removed = 0;
	for (size_t i = 0; i < _slots.size(); ++i) {
		SlotEntry &slot = _slots[i];
		if (!slot.occupied) {
			continue;
		}
		bool overlaps = false;
		if (has_aabb) {
			const real_t t_min_x = slot.world_x0;
			const real_t t_max_x = slot.world_x0 + slot.world_span;
			const real_t t_min_z = slot.world_z0;
			const real_t t_max_z = slot.world_z0 + slot.world_span;
			if (t_max_x >= ev_min_x && t_min_x <= ev_max_x && t_max_z >= ev_min_z && t_min_z <= ev_max_z) {
				overlaps = true;
			}
		} else if (slot.tile_id.region_loc == p_event.region_loc) {
			overlaps = true;
		}

		if (overlaps) {
			if (slot.tile_id.lod == 0) {
				_set_indirection_entry(slot.global_tile_coords, slot.slot_coords, false);
			}
			_tile_to_slot.erase(slot.tile_id);
			slot.occupied = false;
			slot.last_used = 0;
			_free_slots.push_back(static_cast<int>(i));
			++removed;
			++_invalidations;
		}
	}

	if (removed > 0) {
		flush_uploads();
	}
	return removed;
}

void Terrain3DRvtCache::invalidate_all() {
	if (_slots.empty()) {
		return;
	}
	_free_slots.clear();
	for (int i = static_cast<int>(_slots.size()) - 1; i >= 0; --i) {
		if (_slots[i].occupied) {
			++_invalidations;
		}
		_slots[i].occupied = false;
		_slots[i].last_used = 0;
		_free_slots.push_back(i);
	}
	_tile_to_slot.clear();
	if (_indirection_img.is_valid()) {
		_indirection_img->fill(Color(0.0f, 0.0f, 0.0f, 0.0f));
		_indirection_dirty = true;
	}
	flush_uploads();
}

RID Terrain3DRvtCache::get_albedo_atlas_rid() const {
	if (_atlas_allocated && _albedo_atlas_tex.is_valid()) {
		return _albedo_atlas_tex->get_rid();
	}
	return _dummy_tex.is_valid() ? _dummy_tex->get_rid() : RID();
}

RID Terrain3DRvtCache::get_normal_atlas_rid() const {
	if (_atlas_allocated && _normal_atlas_tex.is_valid()) {
		return _normal_atlas_tex->get_rid();
	}
	return _dummy_tex.is_valid() ? _dummy_tex->get_rid() : RID();
}

RID Terrain3DRvtCache::get_indirection_rid() const {
	if (_atlas_allocated && _indirection_tex.is_valid()) {
		return _indirection_tex->get_rid();
	}
	return _dummy_tex.is_valid() ? _dummy_tex->get_rid() : RID();
}

Vector4 Terrain3DRvtCache::get_rvt_params() const {
	const real_t inv_grid = 1.0f / real_t(MAX(_atlas_grid_size, 1));
	const real_t inset = 0.5f / real_t(TILE_SIZE);
	return Vector4(_tile_world_size, real_t(_atlas_grid_size), inv_grid, inset);
}

Vector4 Terrain3DRvtCache::get_indirection_params() const {
	return Vector4(
			real_t(_indirection_origin.x),
			real_t(_indirection_origin.y),
			real_t(INDIRECTION_SIZE),
			1.0f / real_t(INDIRECTION_SIZE));
}

Dictionary Terrain3DRvtCache::get_stats() const {
	Dictionary d;
	d["hits"] = _hits;
	d["misses"] = _misses;
	d["evictions"] = _evictions;
	d["invalidations"] = _invalidations;
	d["bakes"] = _bakes;
	d["resident_tiles"] = get_resident_tile_count();
	d["capacity"] = get_capacity();
	d["tile_size"] = TILE_SIZE;
	d["tile_world_size"] = _tile_world_size;
	d["atlas_grid_size"] = _atlas_grid_size;
	d["allocated"] = _atlas_allocated;
	return d;
}
