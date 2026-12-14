// Copyright © 2023-2026 Cory Petkovsek, Roope Palmroos, and Contributors.

#include <algorithm>
#include <cmath>

#include <godot_cpp/classes/file_access.hpp>
#include <godot_cpp/classes/resource_loader.hpp>

#include "logger.h"
#include "terrain_3d.h"
#include "terrain_3d_data.h"
#include "terrain_3d_streamer.h"
#include "terrain_3d_util.h"

namespace {
constexpr uint64_t BYTES_PER_MB = 1024ULL * 1024ULL;
} // namespace

bool Terrain3DStreamer::Frustum::intersects_aabb(const AABB &p_aabb) const {
	if (!active) {
		return true;
	}
	const Vector3 min_pt = p_aabb.position;
	const Vector3 max_pt = p_aabb.position + p_aabb.size;
	for (int i = 0; i < 6; ++i) {
		const Plane &pl = planes[i];
		Vector3 p_vertex(
				(pl.normal.x >= 0.0f) ? max_pt.x : min_pt.x,
				(pl.normal.y >= 0.0f) ? max_pt.y : min_pt.y,
				(pl.normal.z >= 0.0f) ? max_pt.z : min_pt.z);
		if (pl.distance_to(p_vertex) < 0.0f) {
			return false;
		}
	}
	return true;
}

Terrain3DStreamer::~Terrain3DStreamer() {
	stop();
}

void Terrain3DStreamer::initialize(Terrain3DData *p_data, Terrain3D *p_terrain) {
	_data = p_data;
	_terrain = p_terrain;
	if (_config.enabled) {
		_start_worker();
	}
}

void Terrain3DStreamer::reset() {
	stop();
	_available_files.clear();
	_failed_regions.clear();
	_last_used_frame.clear();
	_scanned_directory = String();
	_frame_counter = 0;
	_has_camera_pos = false;
	_last_camera_pos = V3_ZERO;
	_loads_queued = 0;
	_loads_completed = 0;
	_loads_failed = 0;
	_total_evicted = 0;
	_last_frustum_visible_count = 0;
}

void Terrain3DStreamer::stop() {
	{
		std::lock_guard<std::mutex> lock(_queue_mutex);
		_stop_requested.store(true, std::memory_order_release);
		_pending_queue.clear();
	}
	_queue_cv.notify_all();
	if (_worker_thread.joinable()) {
		_worker_thread.join();
	}
	_worker_running = false;
	{
		std::lock_guard<std::mutex> lock(_queue_mutex);
		_in_flight.clear();
		_completed_queue.clear();
	}
}

void Terrain3DStreamer::_start_worker() {
	if (_worker_running) {
		return;
	}
	if (_worker_thread.joinable()) {
		_worker_thread.join();
	}
	_stop_requested.store(false, std::memory_order_release);
	_worker_running = true;
	_worker_thread = std::thread(&Terrain3DStreamer::_worker_loop, this);
}

void Terrain3DStreamer::_worker_loop() {
	while (true) {
		LoadRequest req;
		{
			std::unique_lock<std::mutex> lock(_queue_mutex);
			_queue_cv.wait(lock, [this]() {
				return _stop_requested.load(std::memory_order_acquire) || !_pending_queue.empty();
			});
			if (_stop_requested.load(std::memory_order_acquire)) {
				break;
			}
			// Pop highest-priority (lowest priority value) request.
			auto best_it = std::min_element(_pending_queue.begin(), _pending_queue.end(),
					[](const LoadRequest &a, const LoadRequest &b) {
						if (a.priority != b.priority) {
							return a.priority < b.priority;
						}
						return a.seq < b.seq;
					});
			req = *best_it;
			_pending_queue.erase(best_it);
		}

		if (_stop_requested.load(std::memory_order_acquire)) {
			break;
		}

		LoadedRegion result;
		result.region_loc = req.region_loc;
		result.path = req.path;

		if (!req.path.is_empty() && FileAccess::file_exists(req.path)) {
			ResourceLoader *loader = ResourceLoader::get_singleton();
			if (loader) {
				Ref<Resource> res = loader->load(req.path, "Terrain3DRegion", ResourceLoader::CACHE_MODE_IGNORE);
				Ref<Terrain3DRegion> region = res;
				if (region.is_valid()) {
					region->set_deleted(false);
					region->set_edited(false);
					region->set_modified(false);
					region->set_location(req.region_loc);
					region->set_version(Terrain3DData::CURRENT_DATA_VERSION);
					result.region = region;
					result.success = true;
				}
			}
		}

		{
			std::lock_guard<std::mutex> lock(_queue_mutex);
			_in_flight.erase(req.region_loc);
			if (!_stop_requested.load(std::memory_order_acquire)) {
				_completed_queue.push_back(std::move(result));
			}
		}
	}
}

void Terrain3DStreamer::configure(const Dictionary &p_config) {
	String prev_dir = _config.data_directory;
	if (p_config.has("load_radius")) {
		_config.load_radius = MAX(real_t(p_config["load_radius"]), 0.0f);
	}
	if (p_config.has("unload_radius")) {
		_config.unload_radius = MAX(real_t(p_config["unload_radius"]), 0.0f);
	}
	if (p_config.has("max_resident_regions")) {
		_config.max_resident_regions = MAX(int32_t(p_config["max_resident_regions"]), 1);
	}
	if (p_config.has("ram_budget_mb")) {
		_config.ram_budget_mb = MAX(int64_t(p_config["ram_budget_mb"]), int64_t(0));
	}
	if (p_config.has("vram_budget_mb")) {
		_config.vram_budget_mb = MAX(int64_t(p_config["vram_budget_mb"]), int64_t(0));
	}
	if (p_config.has("max_async_queue")) {
		_config.max_async_queue = MAX(int32_t(p_config["max_async_queue"]), 1);
	}
	if (p_config.has("max_loads_per_frame")) {
		_config.max_loads_per_frame = MAX(int32_t(p_config["max_loads_per_frame"]), 1);
	}
	if (p_config.has("frustum_culling")) {
		_config.frustum_culling = bool(p_config["frustum_culling"]);
	}
	if (p_config.has("data_directory")) {
		_config.data_directory = String(p_config["data_directory"]);
	}
	if (p_config.has("enabled")) {
		set_enabled(bool(p_config["enabled"]));
	}
	if (_config.data_directory != prev_dir) {
		_scanned_directory = String();
		_failed_regions.clear();
		scan_directory();
	}
}

Dictionary Terrain3DStreamer::get_config() const {
	Dictionary d;
	d["enabled"] = _config.enabled;
	d["load_radius"] = _config.load_radius;
	d["unload_radius"] = _config.unload_radius;
	d["max_resident_regions"] = _config.max_resident_regions;
	d["ram_budget_mb"] = _config.ram_budget_mb;
	d["vram_budget_mb"] = _config.vram_budget_mb;
	d["max_async_queue"] = _config.max_async_queue;
	d["max_loads_per_frame"] = _config.max_loads_per_frame;
	d["frustum_culling"] = _config.frustum_culling;
	d["data_directory"] = _resolve_data_directory();
	return d;
}

void Terrain3DStreamer::set_enabled(const bool p_enabled) {
	if (_config.enabled == p_enabled) {
		return;
	}
	_config.enabled = p_enabled;
	if (_config.enabled) {
		scan_directory();
		_start_worker();
	} else {
		stop();
	}
}

String Terrain3DStreamer::_resolve_data_directory() const {
	if (!_config.data_directory.is_empty()) {
		return _config.data_directory;
	}
	if (_terrain) {
		return _terrain->get_data_directory();
	}
	return String();
}

void Terrain3DStreamer::scan_directory() {
	String dir = _resolve_data_directory();
	_available_files.clear();
	_failed_regions.clear();
	_scanned_directory = dir;
	if (dir.is_empty()) {
		return;
	}
	PackedStringArray files = Util::get_files(dir, "terrain3d*.res");
	for (int i = 0; i < files.size(); ++i) {
		const String &fname = files[i];
		Vector2i loc = Util::filename_to_location(fname);
		if (loc.x == INT32_MAX || Terrain3DData::get_region_map_index(loc) < 0) {
			continue;
		}
		String full_path = dir.ends_with("/") ? (dir + fname) : (dir + String("/") + fname);
		_available_files[loc] = full_path;
	}
	LOG(INFO, "Streamer discovered ", static_cast<uint64_t>(_available_files.size()), " region files in ", dir);
}

void Terrain3DStreamer::notify_region_added(const Vector2i &p_region_loc) {
	_last_used_frame[p_region_loc] = _frame_counter;
}

void Terrain3DStreamer::notify_region_removed(const Vector2i &p_region_loc) {
	_last_used_frame.erase(p_region_loc);
}

real_t Terrain3DStreamer::_region_distance_xz(const Vector2i &p_region_loc, const Vector3 &p_camera_pos, real_t p_region_world_size) const {
	const real_t min_x = real_t(p_region_loc.x) * p_region_world_size;
	const real_t max_x = min_x + p_region_world_size;
	const real_t min_z = real_t(p_region_loc.y) * p_region_world_size;
	const real_t max_z = min_z + p_region_world_size;
	const real_t dx = MAX(MAX(min_x - p_camera_pos.x, p_camera_pos.x - max_x), 0.0f);
	const real_t dz = MAX(MAX(min_z - p_camera_pos.z, p_camera_pos.z - max_z), 0.0f);
	return Math::sqrt(dx * dx + dz * dz);
}

Terrain3DStreamer::Frustum Terrain3DStreamer::_build_frustum(const Vector3 &p_pos, const Vector3 &p_forward, real_t p_fov_deg, real_t p_aspect, real_t p_far) const {
	Frustum f;
	if (!_config.frustum_culling || p_forward.is_zero_approx()) {
		f.active = false;
		return f;
	}
	Vector3 fwd = p_forward.normalized();
	Vector3 up_ref = (std::abs(fwd.y) > 0.99f) ? Vector3(0.0f, 0.0f, 1.0f) : V3_UP;
	Vector3 right = fwd.cross(up_ref).normalized();
	Vector3 up = right.cross(fwd).normalized();

	const real_t fov_rad = Math::deg_to_rad(CLAMP(p_fov_deg, 10.0f, 170.0f));
	const real_t tan_half_y = Math::tan(fov_rad * 0.5f);
	const real_t aspect = MAX(p_aspect, 0.1f);
	const real_t tan_half_x = tan_half_y * aspect;
	const real_t near_dist = 0.1f;
	const real_t far_dist = MAX(p_far, 10.0f);

	// Inward-pointing normals
	f.planes[0] = Plane(fwd, p_pos + fwd * near_dist);
	f.planes[1] = Plane(-fwd, p_pos + fwd * far_dist);
	f.planes[2] = Plane((fwd * tan_half_x + right).normalized(), p_pos);
	f.planes[3] = Plane((fwd * tan_half_x - right).normalized(), p_pos);
	f.planes[4] = Plane((fwd * tan_half_y + up).normalized(), p_pos);
	f.planes[5] = Plane((fwd * tan_half_y - up).normalized(), p_pos);
	f.active = true;
	return f;
}

void Terrain3DStreamer::_compute_memory_bytes(uint32_t &r_resident, uint64_t &r_ram_bytes, uint64_t &r_vram_bytes) const {
	if (!_data || !_terrain) {
		r_resident = 0;
		r_ram_bytes = 0;
		r_vram_bytes = 0;
		return;
	}
	r_resident = static_cast<uint32_t>(_data->get_region_count());
	const uint64_t region_px = static_cast<uint64_t>(_terrain->get_region_size()) * static_cast<uint64_t>(_terrain->get_region_size());
	const uint64_t bytes_per_region = region_px * 12ULL; // height (4B) + control (4B) + color (4B)
	r_ram_bytes = static_cast<uint64_t>(r_resident) * bytes_per_region;
	r_vram_bytes = r_ram_bytes;
}

void Terrain3DStreamer::_update_telemetry(uint32_t p_resident, uint64_t p_ram_bytes, uint64_t p_vram_bytes) const {
	if (_terrain) {
		_terrain->get_telemetry().set_memory_stats(p_resident, p_ram_bytes, p_vram_bytes);
	}
}

void Terrain3DStreamer::update(const Vector3 &p_camera_pos, const Vector3 &p_camera_forward,
		const real_t p_fov_degrees, const real_t p_aspect, const real_t p_far) {
	if (!_data || !_terrain) {
		return;
	}
	if (!_config.enabled) {
		uint32_t resident = 0;
		uint64_t ram_bytes = 0;
		uint64_t vram_bytes = 0;
		_compute_memory_bytes(resident, ram_bytes, vram_bytes);
		_update_telemetry(resident, ram_bytes, vram_bytes);
		return;
	}

	_start_worker();

	String dir = _resolve_data_directory();
	if (dir != _scanned_directory && !dir.is_empty()) {
		scan_directory();
	}

	++_frame_counter;
	_last_camera_pos = p_camera_pos;
	_has_camera_pos = true;

	const real_t region_world_size = real_t(_terrain->get_region_size()) * _terrain->get_vertex_spacing();
	const real_t safety_radius = MIN(_config.load_radius, region_world_size * 0.75f);
	const Vector2 h_range = _data->get_height_range();
	const real_t min_h = MIN(h_range.x, -512.0f) - 64.0f;
	const real_t max_h = MAX(h_range.y, 512.0f) + 64.0f;
	const Frustum frustum = _build_frustum(p_camera_pos, p_camera_forward, p_fov_degrees, p_aspect, p_far);

	// 1. Update LRU timestamps for currently resident regions within load_radius.
	TypedArray<Vector2i> active_locs = _data->get_region_locations();
	for (int i = 0; i < active_locs.size(); ++i) {
		Vector2i loc = active_locs[i];
		if (_last_used_frame.find(loc) == _last_used_frame.end()) {
			_last_used_frame[loc] = _frame_counter;
		}
		real_t dist = _region_distance_xz(loc, p_camera_pos, region_world_size);
		if (dist <= _config.load_radius) {
			_last_used_frame[loc] = _frame_counter;
		}
	}

	// 2. Finalize completed async loads on the main thread (bounded per frame).
	bool maps_changed = false;
	std::vector<LoadedRegion> ready_batch;
	{
		std::lock_guard<std::mutex> lock(_queue_mutex);
		if (!_completed_queue.empty()) {
			size_t count = MIN(static_cast<size_t>(_config.max_loads_per_frame), _completed_queue.size());
			ready_batch.insert(ready_batch.end(),
					std::make_move_iterator(_completed_queue.begin()),
					std::make_move_iterator(_completed_queue.begin() + static_cast<ptrdiff_t>(count)));
			_completed_queue.erase(_completed_queue.begin(), _completed_queue.begin() + static_cast<ptrdiff_t>(count));
		}
	}

	for (LoadedRegion &res : ready_batch) {
		if (!res.success || res.region.is_null()) {
			_failed_regions.insert(res.region_loc);
			++_loads_failed;
			continue;
		}
		if (_data->has_region(res.region_loc)) {
			continue;
		}
		real_t dist = _region_distance_xz(res.region_loc, p_camera_pos, region_world_size);
		real_t keep_limit = (_config.unload_radius > _config.load_radius) ? _config.unload_radius : _config.load_radius;
		if (dist > keep_limit && _data->get_region_count() >= _config.max_resident_regions) {
			continue;
		}
		if (_data->get_region_count() == 0 && res.region->get_region_size() != _terrain->get_region_size()) {
			_terrain->set_region_size(static_cast<Terrain3D::RegionSize>(res.region->get_region_size()));
		} else if (res.region->get_region_size() != _terrain->get_region_size()) {
			LOG(ERROR, "Streamed region size mismatch at ", res.region_loc, ": ", res.region->get_region_size());
			_failed_regions.insert(res.region_loc);
			++_loads_failed;
			continue;
		}
		res.region->take_over_path(res.path);
		res.region->set_deleted(false);
		res.region->set_edited(false);
		res.region->set_modified(false);
		res.region->set_location(res.region_loc);
		if (_data->add_region(res.region, false) == OK) {
			_last_used_frame[res.region_loc] = _frame_counter;
			++_loads_completed;
			maps_changed = true;
		}
	}

	// 3. Queue desired regions from disk based on distance and camera frustum.
	std::vector<LoadRequest> desired;
	uint32_t frustum_visible = 0;
	for (const auto &kv : _available_files) {
		const Vector2i &loc = kv.first;
		const real_t dist = _region_distance_xz(loc, p_camera_pos, region_world_size);
		if (dist > _config.load_radius) {
			continue;
		}
		AABB region_aabb(
				Vector3(real_t(loc.x) * region_world_size, min_h, real_t(loc.y) * region_world_size),
				Vector3(region_world_size, max_h - min_h, region_world_size));
		const bool in_frustum = frustum.intersects_aabb(region_aabb);
		if (in_frustum) {
			++frustum_visible;
		}
		// Frustum culling skips distant behind-camera regions while always keeping safety radius around camera.
		if (frustum.active && !in_frustum && dist > safety_radius) {
			continue;
		}
		if (_data->has_region(loc) || _failed_regions.find(loc) != _failed_regions.end()) {
			continue;
		}
		LoadRequest req;
		req.region_loc = loc;
		req.path = kv.second;
		req.priority = in_frustum ? (static_cast<float>(dist) * 0.5f) : static_cast<float>(dist);
		desired.push_back(std::move(req));
	}
	_last_frustum_visible_count = frustum_visible;

	if (!desired.empty()) {
		std::sort(desired.begin(), desired.end(), [](const LoadRequest &a, const LoadRequest &b) {
			return a.priority < b.priority;
		});
		bool added_any = false;
		{
			std::lock_guard<std::mutex> lock(_queue_mutex);
			for (LoadRequest &req : desired) {
				if (_in_flight.find(req.region_loc) != _in_flight.end()) {
					continue;
				}
				if (static_cast<int32_t>(_pending_queue.size()) >= _config.max_async_queue) {
					// Replace worst-priority pending item if this candidate is higher priority.
					auto worst_it = std::max_element(_pending_queue.begin(), _pending_queue.end(),
							[](const LoadRequest &a, const LoadRequest &b) {
								return a.priority < b.priority;
							});
					if (worst_it != _pending_queue.end() && req.priority < worst_it->priority) {
						_in_flight.erase(worst_it->region_loc);
						req.seq = ++_request_seq;
						_in_flight.insert(req.region_loc);
						*worst_it = std::move(req);
						++_loads_queued;
						added_any = true;
					} else {
						break;
					}
				} else {
					req.seq = ++_request_seq;
					_in_flight.insert(req.region_loc);
					_pending_queue.push_back(std::move(req));
					++_loads_queued;
					added_any = true;
				}
			}
		}
		if (added_any) {
			_queue_cv.notify_one();
		}
	}

	// 4. Evict LRU regions if resident count or RAM/VRAM budget exceeded (or beyond unload_radius).
	const int evicted = evict_lru_regions(-1);
	if (evicted > 0) {
		maps_changed = true;
	}

	if (maps_changed) {
		_data->update_maps(TYPE_MAX, true, false);
		if (_terrain->get_instancer()) {
			_terrain->get_instancer()->update_mmis(-1, V2I_MAX, true);
		}
	}

	uint32_t resident = 0;
	uint64_t ram_bytes = 0;
	uint64_t vram_bytes = 0;
	_compute_memory_bytes(resident, ram_bytes, vram_bytes);
	_update_telemetry(resident, ram_bytes, vram_bytes);
}

int Terrain3DStreamer::evict_lru_regions(const int p_max_to_evict) {
	if (!_data || !_terrain) {
		return 0;
	}

	struct EvictCandidate {
		Vector2i loc;
		uint64_t last_used;
		real_t dist;
		bool beyond_unload;
	};

	const real_t region_world_size = real_t(_terrain->get_region_size()) * _terrain->get_vertex_spacing();
	const uint64_t region_px = static_cast<uint64_t>(_terrain->get_region_size()) * static_cast<uint64_t>(_terrain->get_region_size());
	const uint64_t bytes_per_region = region_px * 12ULL;
	const uint64_t ram_budget_bytes = static_cast<uint64_t>(_config.ram_budget_mb) * BYTES_PER_MB;
	const uint64_t vram_budget_bytes = static_cast<uint64_t>(_config.vram_budget_mb) * BYTES_PER_MB;

	std::vector<EvictCandidate> candidates;
	TypedArray<Vector2i> active_locs = _data->get_region_locations();
	candidates.reserve(active_locs.size());

	for (int i = 0; i < active_locs.size(); ++i) {
		Vector2i loc = active_locs[i];
		const Terrain3DRegion *region = _data->get_region_ptr(loc);
		if (!region || region->is_deleted() || region->is_modified()) {
			continue; // Never evict modified regions
		}
		real_t dist = _has_camera_pos ? _region_distance_xz(loc, _last_camera_pos, region_world_size) : (_config.load_radius + 1.0f);
		if (_has_camera_pos && dist <= _config.load_radius) {
			continue; // Never evict regions within load_radius
		}
		uint64_t last_used = 0;
		auto it = _last_used_frame.find(loc);
		if (it != _last_used_frame.end()) {
			last_used = it->second;
		}
		bool beyond_unload = (_has_camera_pos && _config.unload_radius > _config.load_radius && dist > _config.unload_radius);
		candidates.push_back(EvictCandidate{ loc, last_used, dist, beyond_unload });
	}

	std::sort(candidates.begin(), candidates.end(), [](const EvictCandidate &a, const EvictCandidate &b) {
		if (a.last_used != b.last_used) {
			return a.last_used < b.last_used; // Oldest (LRU) first
		}
		return a.dist > b.dist; // Farthest first on tie
	});

	uint32_t resident = 0;
	uint64_t ram_bytes = 0;
	uint64_t vram_bytes = 0;
	_compute_memory_bytes(resident, ram_bytes, vram_bytes);

	int evicted = 0;
	for (const EvictCandidate &c : candidates) {
		if (p_max_to_evict >= 0) {
			if (evicted >= p_max_to_evict) {
				break;
			}
		} else {
			bool over_count = static_cast<int32_t>(resident) > _config.max_resident_regions;
			bool over_ram = (_config.ram_budget_mb > 0) && (ram_bytes > ram_budget_bytes);
			bool over_vram = (_config.vram_budget_mb > 0) && (vram_bytes > vram_budget_bytes);
			if (!over_count && !over_ram && !over_vram && !c.beyond_unload) {
				continue;
			}
		}

		if (_data->_evict_region_internal(c.loc)) {
			_last_used_frame.erase(c.loc);
			++evicted;
			++_total_evicted;
			if (resident > 0) {
				--resident;
			}
			ram_bytes = (ram_bytes >= bytes_per_region) ? (ram_bytes - bytes_per_region) : 0ULL;
			vram_bytes = (vram_bytes >= bytes_per_region) ? (vram_bytes - bytes_per_region) : 0ULL;
		}
	}

	if (evicted > 0) {
		_terrain->get_telemetry().increment_evicted_regions(static_cast<uint64_t>(evicted));
		if (p_max_to_evict >= 0) {
			// Direct caller (not inside update()), rebuild maps immediately.
			_data->update_maps(TYPE_MAX, true, false);
			if (_terrain->get_instancer()) {
				_terrain->get_instancer()->update_mmis(-1, V2I_MAX, true);
			}
		}
	}
	_update_telemetry(resident, ram_bytes, vram_bytes);
	return evicted;
}

Dictionary Terrain3DStreamer::get_stats() const {
	uint32_t resident = 0;
	uint64_t ram_bytes = 0;
	uint64_t vram_bytes = 0;
	_compute_memory_bytes(resident, ram_bytes, vram_bytes);

	size_t pending_count = 0;
	size_t in_flight_count = 0;
	size_t completed_pending = 0;
	{
		std::lock_guard<std::mutex> lock(_queue_mutex);
		pending_count = _pending_queue.size();
		in_flight_count = _in_flight.size();
		completed_pending = _completed_queue.size();
	}

	Dictionary d;
	d["enabled"] = _config.enabled;
	d["resident_regions"] = resident;
	d["max_resident_regions"] = _config.max_resident_regions;
	d["available_disk_regions"] = static_cast<uint64_t>(_available_files.size());
	d["ram_bytes_est"] = ram_bytes;
	d["vram_bytes_est"] = vram_bytes;
	d["ram_budget_bytes"] = static_cast<uint64_t>(_config.ram_budget_mb) * BYTES_PER_MB;
	d["vram_budget_bytes"] = static_cast<uint64_t>(_config.vram_budget_mb) * BYTES_PER_MB;
	d["evicted_regions"] = _total_evicted;
	d["loads_queued"] = _loads_queued;
	d["loads_completed"] = _loads_completed;
	d["loads_failed"] = _loads_failed;
	d["pending_queue_size"] = static_cast<uint64_t>(pending_count);
	d["in_flight_count"] = static_cast<uint64_t>(in_flight_count);
	d["completed_pending"] = static_cast<uint64_t>(completed_pending);
	d["frustum_visible_regions"] = _last_frustum_visible_count;
	d["worker_running"] = _worker_running;
	return d;
}
