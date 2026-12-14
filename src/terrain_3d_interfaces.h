// Copyright © 2023-2026 Cory Petkovsek, Roope Palmroos, and Contributors.

#ifndef TERRAIN3D_INTERFACES_H
#define TERRAIN3D_INTERFACES_H

#include <atomic>
#include <cstdint>
#include <functional>
#include <memory>

#include <godot_cpp/variant/aabb.hpp>
#include <godot_cpp/variant/rect2i.hpp>
#include <godot_cpp/variant/vector2i.hpp>

#include "constants.h"

enum Terrain3DMapMask : uint32_t {
	MAP_MASK_NONE = 0,
	MAP_MASK_HEIGHT = 1 << 0,
	MAP_MASK_CONTROL = 1 << 1,
	MAP_MASK_COLOR = 1 << 2,
	MAP_MASK_ALL = MAP_MASK_HEIGHT | MAP_MASK_CONTROL | MAP_MASK_COLOR,
};

enum Terrain3DDirtySource : uint32_t {
	DIRTY_SOURCE_EDITOR = 0,
	DIRTY_SOURCE_GPU_EDIT = 1,
	DIRTY_SOURCE_LAYER_BAKE = 2,
	DIRTY_SOURCE_STREAMER = 3,
	DIRTY_SOURCE_IO = 4,
};

struct Terrain3DDirtyRegionEvent {
	Vector2i region_loc = V2I_ZERO;
	AABB world_aabb;
	Rect2i pixel_rect;
	uint32_t map_mask = MAP_MASK_ALL;
	uint32_t source = DIRTY_SOURCE_EDITOR;
	uint64_t revision_id = 0;
};

struct Terrain3DTileId {
	Vector2i region_loc = V2I_ZERO;
	Vector2i tile_coords = V2I_ZERO;
	int32_t lod = 0;

	bool operator==(const Terrain3DTileId &p_other) const {
		return region_loc == p_other.region_loc &&
				tile_coords == p_other.tile_coords &&
				lod == p_other.lod;
	}
};

struct Terrain3DTileIdHash {
	std::size_t operator()(const Terrain3DTileId &p_id) const {
		std::size_t h1 = Vector2iHash{}(p_id.region_loc);
		std::size_t h2 = Vector2iHash{}(p_id.tile_coords);
		std::size_t h3 = std::hash<int32_t>{}(p_id.lod);
		return h1 ^ (h2 << 1) ^ (h3 << 2);
	}
};

struct Terrain3DAsyncJobHandle {
	enum State : uint8_t {
		PENDING = 0,
		RUNNING = 1,
		COMPLETED = 2,
		CANCELLED = 3,
		FAILED = 4,
	};

	uint64_t id = 0;
	std::atomic<uint8_t> state{ PENDING };
	std::atomic<uint64_t> latency_us{ 0 };
	std::atomic<bool> cancel_requested{ false };

	void request_cancel() {
		cancel_requested.store(true, std::memory_order_release);
	}

	State get_state() const {
		return static_cast<State>(state.load(std::memory_order_acquire));
	}

	bool is_done() const {
		State s = get_state();
		return s == COMPLETED || s == CANCELLED || s == FAILED;
	}
};

using Terrain3DAsyncJobPtr = std::shared_ptr<Terrain3DAsyncJobHandle>;
using Terrain3DDirtyCallback = std::function<void(const Terrain3DDirtyRegionEvent &)>;

namespace Terrain3DShaderContract {
static constexpr const char *UNIFORM_RVT_ENABLED = "_rvt_enabled";
static constexpr const char *UNIFORM_RVT_ALBEDO_ATLAS = "_rvt_albedo_atlas";
static constexpr const char *UNIFORM_RVT_NORMAL_ATLAS = "_rvt_normal_atlas";
static constexpr const char *UNIFORM_RVT_PARAMS = "_rvt_params";
static constexpr const char *UNIFORM_LOD_MORPH_RANGE = "_lod_morph_range";
static constexpr const char *UNIFORM_OCEAN_CULL_HEIGHT = "_ocean_cull_height";
static constexpr int MAX_EDIT_LAYERS = 16;
static constexpr int RVT_TILE_SIZE = 256;
} // namespace Terrain3DShaderContract

#endif // TERRAIN3D_INTERFACES_H
