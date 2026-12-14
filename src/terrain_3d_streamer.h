// Copyright © 2023-2026 Cory Petkovsek, Roope Palmroos, and Contributors.

#ifndef TERRAIN3D_STREAMER_H
#define TERRAIN3D_STREAMER_H

#include <atomic>
#include <condition_variable>
#include <cstdint>
#include <mutex>
#include <thread>
#include <unordered_map>
#include <unordered_set>
#include <vector>

#include <godot_cpp/variant/aabb.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/plane.hpp>
#include <godot_cpp/variant/vector2i.hpp>
#include <godot_cpp/variant/vector3.hpp>

#include "constants.h"
#include "terrain_3d_region.h"

class Terrain3D;
class Terrain3DData;

class Terrain3DStreamer {
	CLASS_NAME_STATIC("Terrain3DStreamer");

public:
	struct Config {
		bool enabled = false;
		real_t load_radius = 1024.0f;
		real_t unload_radius = 1536.0f;
		int32_t max_resident_regions = 16;
		int64_t ram_budget_mb = 512;
		int64_t vram_budget_mb = 512;
		int32_t max_async_queue = 32;
		int32_t max_loads_per_frame = 4;
		bool frustum_culling = true;
		String data_directory;
	};

private:
	struct LoadRequest {
		Vector2i region_loc = V2I_ZERO;
		String path;
		float priority = 0.0f;
		uint64_t seq = 0;
	};

	struct LoadedRegion {
		Vector2i region_loc = V2I_ZERO;
		String path;
		Ref<Terrain3DRegion> region;
		bool success = false;
	};

	struct Frustum {
		bool active = false;
		Plane planes[6];
		bool intersects_aabb(const AABB &p_aabb) const;
	};

	Terrain3DData *_data = nullptr;
	Terrain3D *_terrain = nullptr;
	Config _config;

	// Disk discovery cache
	String _scanned_directory;
	std::unordered_map<Vector2i, String, Vector2iHash> _available_files;
	std::unordered_set<Vector2i, Vector2iHash> _failed_regions;

	// LRU tracking
	std::unordered_map<Vector2i, uint64_t, Vector2iHash> _last_used_frame;
	uint64_t _frame_counter = 0;
	Vector3 _last_camera_pos = V3_ZERO;
	bool _has_camera_pos = false;

	// Stats
	uint64_t _loads_queued = 0;
	uint64_t _loads_completed = 0;
	uint64_t _loads_failed = 0;
	uint64_t _total_evicted = 0;
	uint32_t _last_frustum_visible_count = 0;

	// Background async loader
	std::thread _worker_thread;
	mutable std::mutex _queue_mutex;
	std::condition_variable _queue_cv;
	std::atomic<bool> _stop_requested{ false };
	bool _worker_running = false;
	uint64_t _request_seq = 0;
	std::vector<LoadRequest> _pending_queue;
	std::unordered_set<Vector2i, Vector2iHash> _in_flight;
	std::vector<LoadedRegion> _completed_queue;

	void _start_worker();
	void _worker_loop();
	String _resolve_data_directory() const;
	real_t _region_distance_xz(const Vector2i &p_region_loc, const Vector3 &p_camera_pos, real_t p_region_world_size) const;
	Frustum _build_frustum(const Vector3 &p_pos, const Vector3 &p_forward, real_t p_fov_deg, real_t p_aspect, real_t p_far) const;
	void _compute_memory_bytes(uint32_t &r_resident, uint64_t &r_ram_bytes, uint64_t &r_vram_bytes) const;
	void _update_telemetry(uint32_t p_resident, uint64_t p_ram_bytes, uint64_t p_vram_bytes) const;

public:
	Terrain3DStreamer() = default;
	~Terrain3DStreamer();

	void initialize(Terrain3DData *p_data, Terrain3D *p_terrain);
	void reset();
	void stop();

	void configure(const Dictionary &p_config);
	Dictionary get_config() const;
	void set_enabled(const bool p_enabled);
	bool is_enabled() const { return _config.enabled; }

	void scan_directory();
	void notify_region_added(const Vector2i &p_region_loc);
	void notify_region_removed(const Vector2i &p_region_loc);

	void update(const Vector3 &p_camera_pos,
			const Vector3 &p_camera_forward = V3_ZERO,
			const real_t p_fov_degrees = 75.0f,
			const real_t p_aspect = 1.777778f,
			const real_t p_far = 4096.0f);

	int evict_lru_regions(const int p_max_to_evict = -1);
	Dictionary get_stats() const;
};

#endif // TERRAIN3D_STREAMER_H
