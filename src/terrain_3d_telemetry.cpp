// Copyright © 2023-2026 Cory Petkovsek, Roope Palmroos, and Contributors.

#include "terrain_3d_telemetry.h"

void Terrain3DTelemetry::reset() {
	_frame_time_us_last.store(0, std::memory_order_relaxed);
	_frame_time_us_ema.store(0, std::memory_order_relaxed);
	_draw_calls_total.store(0, std::memory_order_relaxed);
	_draw_calls_culled.store(0, std::memory_order_relaxed);
	_active_lods.store(0, std::memory_order_relaxed);
	_active_chunks.store(0, std::memory_order_relaxed);
	_resident_regions.store(0, std::memory_order_relaxed);
	_evicted_regions.store(0, std::memory_order_relaxed);
	_vram_bytes_est.store(0, std::memory_order_relaxed);
	_ram_bytes_est.store(0, std::memory_order_relaxed);
	_collision_rebuild_us_last.store(0, std::memory_order_relaxed);
	_collision_rebuild_us_max.store(0, std::memory_order_relaxed);
	_collision_pending_jobs.store(0, std::memory_order_relaxed);
	_gpu_edit_us_last.store(0, std::memory_order_relaxed);
	_rvt_cache_hits.store(0, std::memory_order_relaxed);
	_rvt_cache_misses.store(0, std::memory_order_relaxed);
}

void Terrain3DTelemetry::record_frame_time_us(const uint64_t p_us) {
	_frame_time_us_last.store(p_us, std::memory_order_relaxed);
	uint64_t prev = _frame_time_us_ema.load(std::memory_order_relaxed);
	uint64_t next = (prev == 0) ? p_us : ((prev * 7 + p_us) / 8);
	_frame_time_us_ema.store(next, std::memory_order_relaxed);
}

void Terrain3DTelemetry::set_draw_stats(const uint32_t p_total, const uint32_t p_culled, const uint32_t p_lods, const uint32_t p_chunks) {
	_draw_calls_total.store(p_total, std::memory_order_relaxed);
	_draw_calls_culled.store(p_culled, std::memory_order_relaxed);
	_active_lods.store(p_lods, std::memory_order_relaxed);
	_active_chunks.store(p_chunks, std::memory_order_relaxed);
}

void Terrain3DTelemetry::set_memory_stats(const uint32_t p_resident_regions, const uint64_t p_ram_bytes, const uint64_t p_vram_bytes) {
	_resident_regions.store(p_resident_regions, std::memory_order_relaxed);
	_ram_bytes_est.store(p_ram_bytes, std::memory_order_relaxed);
	_vram_bytes_est.store(p_vram_bytes, std::memory_order_relaxed);
}

void Terrain3DTelemetry::increment_evicted_regions(const uint64_t p_count) {
	_evicted_regions.fetch_add(p_count, std::memory_order_relaxed);
}

void Terrain3DTelemetry::record_collision_rebuild_us(const uint64_t p_us) {
	_collision_rebuild_us_last.store(p_us, std::memory_order_relaxed);
	uint64_t prev = _collision_rebuild_us_max.load(std::memory_order_relaxed);
	while (p_us > prev && !_collision_rebuild_us_max.compare_exchange_weak(prev, p_us, std::memory_order_relaxed)) {
	}
}

void Terrain3DTelemetry::set_collision_pending_jobs(const uint32_t p_pending) {
	_collision_pending_jobs.store(p_pending, std::memory_order_relaxed);
}

void Terrain3DTelemetry::record_gpu_edit_us(const uint64_t p_us) {
	_gpu_edit_us_last.store(p_us, std::memory_order_relaxed);
}

void Terrain3DTelemetry::record_rvt_hit() {
	_rvt_cache_hits.fetch_add(1, std::memory_order_relaxed);
}

void Terrain3DTelemetry::record_rvt_miss() {
	_rvt_cache_misses.fetch_add(1, std::memory_order_relaxed);
}

double Terrain3DTelemetry::get_frame_time_ms() const {
	return static_cast<double>(_frame_time_us_last.load(std::memory_order_relaxed)) / 1000.0;
}

double Terrain3DTelemetry::get_frame_time_ema_ms() const {
	return static_cast<double>(_frame_time_us_ema.load(std::memory_order_relaxed)) / 1000.0;
}

Dictionary Terrain3DTelemetry::to_dictionary() const {
	Dictionary d;
	d["frame_time_ms"] = get_frame_time_ms();
	d["frame_time_ema_ms"] = get_frame_time_ema_ms();
	d["draw_calls_total"] = _draw_calls_total.load(std::memory_order_relaxed);
	d["draw_calls_culled"] = _draw_calls_culled.load(std::memory_order_relaxed);
	d["active_lods"] = _active_lods.load(std::memory_order_relaxed);
	d["active_chunks"] = _active_chunks.load(std::memory_order_relaxed);
	d["resident_regions"] = _resident_regions.load(std::memory_order_relaxed);
	d["evicted_regions"] = _evicted_regions.load(std::memory_order_relaxed);
	d["vram_bytes_est"] = _vram_bytes_est.load(std::memory_order_relaxed);
	d["ram_bytes_est"] = _ram_bytes_est.load(std::memory_order_relaxed);
	d["collision_rebuild_us_last"] = _collision_rebuild_us_last.load(std::memory_order_relaxed);
	d["collision_rebuild_us_max"] = _collision_rebuild_us_max.load(std::memory_order_relaxed);
	d["collision_pending_jobs"] = _collision_pending_jobs.load(std::memory_order_relaxed);
	d["gpu_edit_us_last"] = _gpu_edit_us_last.load(std::memory_order_relaxed);
	d["rvt_cache_hits"] = _rvt_cache_hits.load(std::memory_order_relaxed);
	d["rvt_cache_misses"] = _rvt_cache_misses.load(std::memory_order_relaxed);
	return d;
}
