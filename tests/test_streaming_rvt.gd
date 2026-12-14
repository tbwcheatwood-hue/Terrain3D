extends SceneTree

const TEST_DATA_DIR := "user://test_streaming_rvt_data"
var _failed := false

func _init() -> void:
	call_deferred("_run")

func _check(cond: bool, msg: String) -> bool:
	if not cond:
		printerr("ASSERT_FAIL: ", msg)
		_failed = true
		_cleanup_test_dir()
		quit(1)
		return false
	return true

func _cleanup_test_dir() -> void:
	var dir := DirAccess.open(TEST_DATA_DIR)
	if dir:
		dir.list_dir_begin()
		var fname := dir.get_next()
		while fname != "":
			if not dir.current_is_dir():
				dir.remove(fname)
			fname = dir.get_next()
		dir.list_dir_end()
		DirAccess.remove_absolute(ProjectSettings.globalize_path(TEST_DATA_DIR))

func _run() -> void:
	_cleanup_test_dir()
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(TEST_DATA_DIR))

	var terrain := Terrain3D.new()
	terrain.region_size = Terrain3D.SIZE_256
	terrain.vertex_spacing = 1.0
	if ResourceLoader.exists("res://demo/data/assets.tres"):
		var assets: Terrain3DAssets = ResourceLoader.load("res://demo/data/assets.tres")
		if assets:
			terrain.assets = assets
	root.add_child(terrain)

	var cam := Camera3D.new()
	root.add_child(cam)
	cam.look_at_from_position(Vector3(128.0, 40.0, 128.0), Vector3(128.0, 0.0, 0.0), Vector3.UP)
	cam.make_current()
	terrain.set_camera(cam)

	var light := DirectionalLight3D.new()
	light.rotation_degrees = Vector3(-45.0, 30.0, 0.0)
	root.add_child(light)
	terrain.set_light_target(light)

	await process_frame
	await process_frame

	var data: Terrain3DData = terrain.data
	var mat: Terrain3DMaterial = terrain.material
	if not _check(data != null, "Terrain3DData is null"): return
	if not _check(mat != null, "Terrain3DMaterial is null"): return

	# 1. Verify shader compiles cleanly with rvt_enabled = false
	mat.set_rvt_enabled(false)
	await process_frame
	if not _check(not mat.get_rvt_enabled(), "rvt_enabled should be false"): return
	if not _check(mat.get_shader_rid().is_valid(), "Shader RID invalid with rvt_enabled=false"): return
	if DisplayServer.get_name() != "headless":
		if not _check(mat.get_shader_param("_rvt_enabled") == false, "_rvt_enabled uniform mismatch: %s" % str(mat.get_shader_param("_rvt_enabled"))): return

	# 2. Populate 3x3 regions and save to TEST_DATA_DIR
	for rz in range(-1, 2):
		for rx in range(-1, 2):
			var rloc := Vector2i(rx, rz)
			var reg: Terrain3DRegion = data.add_region_blank(rloc, false)
			if not _check(reg != null, "Failed to add blank region %s" % rloc): return
			var center_pos := Vector3((rx + 0.5) * 256.0, 0.0, (rz + 0.5) * 256.0)
			data.set_height(center_pos, float(rx * 3 + rz) * 2.0)
			data.set_color(center_pos, Color(0.4 + 0.1 * (rx + 1), 0.6, 0.3 + 0.1 * (rz + 1), 0.5))
	data.update_maps(Terrain3DRegion.TYPE_MAX, true, false)
	data.save_directory(TEST_DATA_DIR)

	# Clear all regions from memory so streaming loads them asynchronously from disk
	for rz in range(-1, 2):
		for rx in range(-1, 2):
			var r := data.get_region(Vector2i(rx, rz))
			if r:
				data.remove_region(r, false)
	# Load a single initial region
	data.load_region(Vector2i(0, 0), TEST_DATA_DIR, true)
	if not _check(data.get_region_count() == 1, "Expected 1 initial region"): return

	# 3. Configure Terrain3DStreamer with strict max_resident_regions = 4
	data.configure_streaming({
		"enabled": true,
		"data_directory": TEST_DATA_DIR,
		"load_radius": 96.0,
		"unload_radius": 160.0,
		"max_resident_regions": 4,
		"ram_budget_mb": 64,
		"vram_budget_mb": 64,
		"max_async_queue": 16,
		"max_loads_per_frame": 4,
		"frustum_culling": true,
	})
	assert(data.is_streaming_enabled(), "Streaming should be enabled")

	# Traverse across all 9 regions; wait a few ticks at each stop for async thread
	var waypoints := [
		Vector3(-128.0, 30.0, -128.0),
		Vector3(128.0, 30.0, -128.0),
		Vector3(384.0, 30.0, -128.0),
		Vector3(384.0, 30.0, 128.0),
		Vector3(384.0, 30.0, 384.0),
		Vector3(128.0, 30.0, 384.0),
		Vector3(-128.0, 30.0, 384.0),
		Vector3(-128.0, 30.0, 128.0),
		Vector3(128.0, 30.0, 128.0),
	]
	for wp in waypoints:
		cam.position = wp
		for _step in range(8):
			data.update_streaming(wp, Vector3(0.0, 0.0, -1.0), 75.0, 16.0 / 9.0, 1024.0)
			OS.delay_msec(5)
			await process_frame

	var s_stats: Dictionary = data.get_streaming_stats()
	var t_metrics: Dictionary = terrain.get_telemetry_metrics()
	print("STREAM_STATS=", s_stats)
	if not _check(int(s_stats["resident_regions"]) <= 4, "Resident regions exceeded max_resident_regions=4: %s" % s_stats["resident_regions"]): return
	if not _check(int(s_stats["loads_completed"]) > 0, "Expected async loads_completed > 0"): return
	if not _check(int(s_stats["evicted_regions"]) > 0, "Expected LRU evicted_regions > 0"): return
	if not _check(int(t_metrics["evicted_regions"]) == int(s_stats["evicted_regions"]), "Telemetry evicted_regions mismatch"): return
	if not _check(int(t_metrics["resident_regions"]) == data.get_region_count(), "Telemetry resident_regions mismatch"): return
	if not _check(int(t_metrics["ram_bytes_est"]) > 0, "Telemetry ram_bytes_est should be > 0"): return

	# 4. Verify modified regions and regions within load_radius are NEVER evicted
	var protected_loc := Vector2i(0, 0)
	if not data.has_region(protected_loc):
		data.load_region(protected_loc, TEST_DATA_DIR, true)
	data.set_region_modified(protected_loc, true)
	# Move camera far away and force aggressive eviction
	cam.position = Vector3(384.0, 30.0, 384.0)
	data.update_streaming(Vector3(384.0, 30.0, 384.0), Vector3.ZERO)
	data.evict_lru_regions(100)
	if not _check(data.has_region(protected_loc), "Modified region (0,0) must NEVER be evicted"): return
	data.set_region_modified(protected_loc, false)

	# Region under camera (1, 1) within load_radius must also remain resident
	for _s in range(10):
		data.update_streaming(Vector3(384.0, 30.0, 384.0), Vector3.ZERO)
		if data.has_region(Vector2i(1, 1)):
			break
		OS.delay_msec(5)
		await process_frame
	if not _check(data.has_region(Vector2i(1, 1)), "Region within load_radius must be resident"): return
	data.evict_lru_regions(100)
	if not _check(data.has_region(Vector2i(1, 1)), "Region within load_radius must NEVER be evicted"): return

	# 5. Test RVT cache + shader compilation with rvt_enabled = true
	if not data.has_region(Vector2i(0, 0)):
		data.load_region(Vector2i(0, 0), TEST_DATA_DIR, true)
	cam.position = Vector3(128.0, 40.0, 128.0)

	mat.set_rvt_enabled(true)
	await process_frame
	await process_frame
	if not _check(mat.get_rvt_enabled(), "rvt_enabled should be true"): return
	if not _check(mat.get_shader_rid().is_valid(), "Shader RID invalid with rvt_enabled=true"): return
	if DisplayServer.get_name() != "headless":
		if not _check(mat.get_shader_param("_rvt_enabled") == true, "_rvt_enabled uniform should be true"): return
		if not _check(mat.get_shader_param("_rvt_albedo_atlas") != null, "_rvt_albedo_atlas missing"): return
		if not _check(mat.get_shader_param("_rvt_normal_atlas") != null, "_rvt_normal_atlas missing"): return
		if not _check(mat.get_shader_param("_rvt_params") != null, "_rvt_params missing"): return

	var rvt_before: Dictionary = mat.get_rvt_stats()
	var miss_before := int(rvt_before["misses"])
	var hit_before := int(rvt_before["hits"])

	# Request cold tile (0, 0) -> miss then hit
	if not _check(mat.request_rvt_tile(Vector2i(0, 0), Vector2i(0, 0), 0), "request_rvt_tile failed"): return
	var rvt_after_miss: Dictionary = mat.get_rvt_stats()
	if not _check(int(rvt_after_miss["misses"]) == miss_before + 1, "Expected 1 RVT miss on cold tile"): return

	if not _check(mat.request_rvt_tile(Vector2i(0, 0), Vector2i(0, 0), 0), "request_rvt_tile hit failed"): return
	var rvt_after_hit: Dictionary = mat.get_rvt_stats()
	if not _check(int(rvt_after_hit["hits"]) == hit_before + 1, "Expected 1 RVT hit on warm tile"): return
	if not _check(int(rvt_after_hit["misses"]) == miss_before + 1, "Miss count should not increase on cache hit"): return

	# Invalidate overlapping region [0, 64) x [0, 64) and verify miss on re-request
	var inv_count: int = mat.invalidate_rvt_region(Vector2i(0, 0), AABB(Vector3(0.0, -10.0, 0.0), Vector3(64.0, 20.0, 64.0)))
	if not _check(inv_count >= 1, "Expected >= 1 tile invalidated, got %d" % inv_count): return
	if not _check(mat.request_rvt_tile(Vector2i(0, 0), Vector2i(0, 0), 0), "re-bake after invalidate failed"): return
	var rvt_after_inv: Dictionary = mat.get_rvt_stats()
	if not _check(int(rvt_after_inv["misses"]) == miss_before + 2, "Expected new miss after RVT invalidation"): return
	if not _check(int(rvt_after_inv["invalidations"]) >= 1, "Expected invalidations >= 1"): return

	# Exercise RVT LRU eviction by requesting > capacity (64) distinct tiles
	var cap := int(rvt_after_inv["capacity"])
	for i in range(cap + 12):
		var tx := i % 10
		var tz := i / 10
		mat.request_rvt_tile(Vector2i(0, 0), Vector2i(tx, tz), 0)
	var rvt_full: Dictionary = mat.get_rvt_stats()
	print("RVT_STATS=", rvt_full)
	if not _check(int(rvt_full["resident_tiles"]) <= cap, "RVT resident_tiles exceeded capacity"): return
	if not _check(int(rvt_full["evictions"]) >= 12, "Expected RVT LRU evictions >= 12"): return

	var final_metrics: Dictionary = terrain.get_telemetry_metrics()
	print("FINAL_TELEMETRY=", final_metrics)
	if not _check(int(final_metrics["rvt_cache_hits"]) >= 1, "Telemetry rvt_cache_hits must be >= 1"): return
	if not _check(int(final_metrics["rvt_cache_misses"]) >= 2, "Telemetry rvt_cache_misses must be >= 2"): return

	# Toggle RVT back to false and render one more frame to verify clean switch
	mat.set_rvt_enabled(false)
	await process_frame
	if not _check(not mat.get_rvt_enabled(), "rvt_enabled toggle back to false failed"): return

	data.set_streaming_enabled(false)
	terrain.queue_free()
	cam.queue_free()
	light.queue_free()
	await process_frame
	_cleanup_test_dir()

	print("STREAMING_RVT_PASS hits=%d misses=%d rvt_evictions=%d stream_evicted=%d" % [
		int(final_metrics["rvt_cache_hits"]),
		int(final_metrics["rvt_cache_misses"]),
		int(rvt_full["evictions"]),
		int(s_stats["evicted_regions"]),
	])
	quit(0)
