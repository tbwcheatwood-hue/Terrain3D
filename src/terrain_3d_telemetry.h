// Copyright © 2023-2026 Cory Petkovsek, Roope Palmroos, and Contributors.

#ifndef TERRAIN3D_TELEMETRY_H
#define TERRAIN3D_TELEMETRY_H

#include <atomic>
#include <cstdint>

#include <godot_cpp/variant/dictionary.hpp>

#include "constants.h"

class Terrain3DTelemetry {
private:
	std::atomic<uint64_t> _frame_time_us_last{ 0 };
	std::atomic<uint64_t> _frame_time_us_ema{ 0 };
	std::atomic<uint32_t> _draw_calls_total{ 0 };
	std::atomic<uint32_t> _draw_calls_culled{ 0 };
	std::atomic<uint32_t> _active_lods{ 0 };
	std::atomic<uint32_t> _active_chunks{ 0 };
	std::atomic<uint32_t> _resident_regions{ 0 };
	std::atomic<uint64_t> _evicted_regions{ 0 };
	std::atomic<uint64_t> _vram_bytes_est{ 0 };
	std::atomic<uint64_t> _ram_bytes_est{ 0 };
	std::atomic<uint64_t> _collision_rebuild_us_last{ 0 };
	std::atomic<uint64_t> _collision_rebuild_us_max{ 0 };
	std::atomic<uint32_t> _collision_pending_jobs{ 0 };
	std::atomic<uint64_t> _gpu_edit_us_last{ 0 };
	std::atomic<uint64_t> _rvt_cache_hits{ 0 };
	std::atomic<uint64_t> _rvt_cache_misses{ 0 };

public:
	void reset();

	void record_frame_time_us(const uint64_t p_us);
	void set_draw_stats(const uint32_t p_total, const uint32_t p_culled, const uint32_t p_lods, const uint32_t p_chunks);
	void set_memory_stats(const uint32_t p_resident_regions, const uint64_t p_ram_bytes, const uint64_t p_vram_bytes);
	void increment_evicted_regions(const uint64_t p_count = 1);
	void record_collision_rebuild_us(const uint64_t p_us);
	void set_collision_pending_jobs(const uint32_t p_pending);
	void record_gpu_edit_us(const uint64_t p_us);
	void record_rvt_hit();
	void record_rvt_miss();

	double get_frame_time_ms() const;
	double get_frame_time_ema_ms() const;
	uint32_t get_draw_calls_total() const { return _draw_calls_total.load(std::memory_order_relaxed); }
	uint32_t get_draw_calls_culled() const { return _draw_calls_culled.load(std::memory_order_relaxed); }
	uint32_t get_active_lods() const { return _active_lods.load(std::memory_order_relaxed); }
	uint32_t get_active_chunks() const { return _active_chunks.load(std::memory_order_relaxed); }
	uint32_t get_resident_regions() const { return _resident_regions.load(std::memory_order_relaxed); }
	uint64_t get_evicted_regions() const { return _evicted_regions.load(std::memory_order_relaxed); }
	uint64_t get_vram_bytes_est() const { return _vram_bytes_est.load(std::memory_order_relaxed); }
	uint64_t get_ram_bytes_est() const { return _ram_bytes_est.load(std::memory_order_relaxed); }
	uint64_t get_collision_rebuild_us_last() const { return _collision_rebuild_us_last.load(std::memory_order_relaxed); }
	uint64_t get_collision_rebuild_us_max() const { return _collision_rebuild_us_max.load(std::memory_order_relaxed); }
	uint32_t get_collision_pending_jobs() const { return _collision_pending_jobs.load(std::memory_order_relaxed); }
	uint64_t get_gpu_edit_us_last() const { return _gpu_edit_us_last.load(std::memory_order_relaxed); }
	uint64_t get_rvt_cache_hits() const { return _rvt_cache_hits.load(std::memory_order_relaxed); }
	uint64_t get_rvt_cache_misses() const { return _rvt_cache_misses.load(std::memory_order_relaxed); }

	Dictionary to_dictionary() const;
};

#endif // TERRAIN3D_TELEMETRY_H
