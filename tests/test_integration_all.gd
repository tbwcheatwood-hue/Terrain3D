extends SceneTree

func _init() -> void:
	call_deferred("_run")

func _run() -> void:
	# 1. Load live Demo.tscn with Camera3D, Ocean, Terrain3D, Assets, and Data
	var demo_packed := load("res://demo/Demo.tscn") as PackedScene
	assert(demo_packed != null, "Failed to load Demo.tscn")
	var demo := demo_packed.instantiate()
	root.add_child(demo)

	var player: Node = demo.get_node_or_null("Player")
	if player:
		player.set("gravity_enabled", false)
		player.set_physics_process(false)

	var terrain: Terrain3D = demo.get_node_or_null("Terrain3D")
	assert(terrain != null, "Demo Terrain3D node missing")

	# Wait a few frames for initialization, MultiMesh batching, and initial collision
	for _i in range(6):
		await process_frame

	var m0: Dictionary = terrain.get_telemetry_metrics()
	assert(int(m0["draw_calls_total"]) > 0 and int(m0["draw_calls_total"]) <= 32,
		"Expected MultiMesh batched draw_calls_total <= 32, got %s" % str(m0["draw_calls_total"]))
	assert(int(m0["active_chunks"]) > 0, "Expected active_chunks > 0")
	assert(int(m0["resident_regions"]) >= 1, "Expected resident_regions >= 1")

	# 2. Exercise RVT cache + shader toggle
	var mat: Terrain3DMaterial = terrain.get_material()
	assert(mat != null, "Terrain3DMaterial missing")
	mat.set_rvt_enabled(true)
	mat.update_rvt_tiles(Vector3(223.0, 105.0, -1833.0), 128.0, 0, 8)
	await process_frame
	var rvt_before: Dictionary = mat.get_rvt_stats()
	assert(bool(rvt_before.get("rvt_enabled", false)), "RVT should be enabled")

	# 3. Exercise GPU Editor + Edit Layer Stack -> DirtyRegionEvent -> Async Collision + RVT Invalidation
	var editor := Terrain3DEditor.new()
	editor.set_terrain(terrain)
	var test_pos := Vector3(223.0, 0.0, -1833.0)
	var h_before := terrain.get_data().get_height(test_pos)

	var layer_id := editor.add_edit_layer("IntegrationRaise", 0, 1.0)
	assert(layer_id >= 0, "Failed to add edit layer")
	editor.gpu_sculpt(test_pos, 16.0, 6.0, 0, 0.0, layer_id)
	var dirty_rects: Array = editor.get_last_dirty_rects()
	assert(dirty_rects.size() > 0, "Expected dirty rects after gpu_sculpt")

	# Bake layers: emits Terrain3DDirtyRegionEvent -> triggers async collision rebuild + RVT invalidation + mesher AABB update
	editor.bake_edit_layers()
	var h_after := terrain.get_data().get_height(test_pos)
	assert(h_after > h_before + 0.5, "Expected terrain height increase after bake_edit_layers (before=%s after=%s)" % [h_before, h_after])

	# Verify telemetry recorded GPU edit latency & collision async rebuild settled cleanly
	terrain.get_collision().flush_async_updates()
	await process_frame
	var m1: Dictionary = terrain.get_telemetry_metrics()
	assert(int(m1["gpu_edit_us_last"]) > 0, "Expected gpu_edit_us_last > 0")
	assert(int(m1["collision_pending_jobs"]) == 0, "Expected collision_pending_jobs == 0 after flush")

	# Undo & re-bake restores original height
	assert(editor.undo_layer_edit(), "Expected undo_layer_edit to succeed")
	editor.bake_edit_layers()
	var h_undone := terrain.get_data().get_height(test_pos)
	assert(absf(h_undone - h_before) < 0.05, "Expected undo to restore original height (%s vs %s)" % [h_undone, h_before])

	# 4. Exercise Streaming LRU config & update without crashing
	var data: Terrain3DData = terrain.get_data()
	data.configure_streaming({
		"max_resident_regions": 4,
		"load_radius": 512.0,
		"evict_radius": 2048.0,
		"ram_budget_mb": 256,
		"vram_budget_mb": 256,
	})
	data.set_streaming_enabled(true)
	await process_frame
	var st_stats: Dictionary = data.get_streaming_stats()
	assert(bool(st_stats.get("enabled", false)), "Expected streaming enabled")

	# 5. Exercise hardened 16-bit PNG export/import round-trip via Terrain3DUtil
	var img := Image.create(64, 64, false, Image.FORMAT_RF)
	for y in range(64):
		for x in range(64):
			img.set_pixel(x, y, Color(float(x + y) * 0.5, 0.0, 0.0, 1.0))
	var tmp_png := "/tmp/terrain3d_integration_test_16bit.png"
	var save_err := Terrain3DUtil.save_heightmap_16bit_png(tmp_png, img, Vector2(0.0, 64.0))
	assert(save_err == OK, "save_heightmap_16bit_png failed: %s" % str(save_err))
	var loaded := Terrain3DUtil.load_heightmap_16bit_png(tmp_png, Vector2(0.0, 64.0))
	assert(loaded != null and loaded.get_width() == 64 and loaded.get_height() == 64, "load_heightmap_16bit_png failed")
	assert(absf(loaded.get_pixel(10, 20).r - 15.0) < 0.05, "16-bit PNG height mismatch")
	DirAccess.remove_absolute(tmp_png)

	# Cleanup
	data.set_streaming_enabled(false)
	mat.set_rvt_enabled(false)
	editor.free()
	demo.queue_free()
	await process_frame

	print("INTEGRATION_ALL_PASS draws=", m0["draw_calls_total"], " culled=", m0["draw_calls_culled"], " gpu_us=", m1["gpu_edit_us_last"])
	quit(0)
