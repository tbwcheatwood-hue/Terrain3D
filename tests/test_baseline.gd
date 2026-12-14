extends SceneTree

func _init() -> void:
	call_deferred("_run")

func _run() -> void:
	assert(ClassDB.class_exists(&"Terrain3D"), "Terrain3D class missing")
	assert(ClassDB.class_exists(&"Terrain3DData"), "Terrain3DData class missing")
	assert(ClassDB.class_exists(&"Terrain3DCollision"), "Terrain3DCollision class missing")
	assert(ClassDB.class_exists(&"Terrain3DEditor"), "Terrain3DEditor class missing")
	assert(ClassDB.class_exists(&"Terrain3DMaterial"), "Terrain3DMaterial class missing")

	var terrain := Terrain3D.new()
	root.add_child(terrain)
	await process_frame

	var metrics: Dictionary = terrain.get_telemetry_metrics()
	var required_keys := [
		"frame_time_ms",
		"frame_time_ema_ms",
		"draw_calls_total",
		"draw_calls_culled",
		"active_lods",
		"active_chunks",
		"resident_regions",
		"evicted_regions",
		"vram_bytes_est",
		"ram_bytes_est",
		"collision_rebuild_us_last",
		"collision_rebuild_us_max",
		"collision_pending_jobs",
		"gpu_edit_us_last",
		"rvt_cache_hits",
		"rvt_cache_misses",
	]
	for k in required_keys:
		assert(metrics.has(k), "Missing telemetry key: %s" % k)

	terrain.reset_telemetry_metrics()
	var demo_res := ResourceLoader.exists("res://demo/Demo.tscn")
	assert(demo_res, "Demo.tscn missing")

	print("BASELINE_PASS keys=", metrics.size())
	terrain.queue_free()
	quit(0)
