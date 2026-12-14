extends SceneTree

func _init() -> void:
	call_deferred("_run")

func _check(cond: bool, msg: String) -> void:
	if not cond:
		printerr("TEST_FAIL: ", msg)
		quit(1)

func _step_physics(frames: int = 3) -> void:
	for i in frames:
		await physics_frame

func _fill_region_height(region: Terrain3DRegion, height_val: float) -> void:
	var hmap: Image = region.get_height_map()
	hmap.fill(Color(height_val, 0.0, 0.0, 1.0))
	region.calc_height_range()

func _run() -> void:
	# 1. Verify lod_morph.glsl shader insert exists and is valid
	var glsl_path := ProjectSettings.globalize_path("res://../src/shaders/lod_morph.glsl")
	_check(FileAccess.file_exists(glsl_path), "Missing src/shaders/lod_morph.glsl")
	var glsl_src := FileAccess.get_file_as_string(glsl_path)
	_check(glsl_src.contains("//INSERT: LOD_MORPH_VERTEX"), "lod_morph.glsl missing //INSERT: LOD_MORPH_VERTEX")
	_check(glsl_src.contains("_lod_morph_range"), "lod_morph.glsl missing _lod_morph_range")

	# 2. Controlled MultiMesh batching & frustum culling test
	var cam := Camera3D.new()
	cam.position = Vector3(128.0, 60.0, 128.0)
	cam.far = 4000.0
	root.add_child(cam)
	cam.make_current()

	var terrain := Terrain3D.new()
	terrain.mesh_lods = 7
	terrain.tessellation_level = 0 # 7 LODs => 144 individual segments without batching
	terrain.mesh_size = 48
	var mat := Terrain3DMaterial.new()
	mat.world_background = Terrain3DMaterial.NONE
	terrain.material = mat
	root.add_child(terrain)

	terrain.set_camera(cam)
	terrain.set_clipmap_target(cam)

	var reg_high: Terrain3DRegion = terrain.data.add_region_blank(Vector2i(-1, 0), false)
	_fill_region_height(reg_high, 25.0)
	var reg_sub: Terrain3DRegion = terrain.data.add_region_blank(Vector2i(0, 0), false)
	_fill_region_height(reg_sub, -25.0)
	terrain.data.update_maps(Terrain3DRegion.TYPE_MAX, true, false)
	terrain.data.calc_height_range(false)

	# Aim camera across reg_sub [0..256] (foreground) toward reg_high [-256..0] (background)
	cam.position = Vector3(128.0, 60.0, 128.0)
	cam.look_at(Vector3(-64.0, 0.0, 128.0), Vector3.UP)
	await _step_physics(4)

	var metrics_looking: Dictionary = terrain.get_telemetry_metrics()
	var dc_looking: int = int(metrics_looking["draw_calls_total"])
	var chunks_no_ocean: int = int(metrics_looking["active_chunks"])
	var culled_no_ocean: int = int(metrics_looking["draw_calls_culled"])
	var lods_looking: int = int(metrics_looking["active_lods"])
	print("LOOKING_AT_TERRAIN dc=", dc_looking, " chunks=", chunks_no_ocean, " culled=", culled_no_ocean, " lods=", lods_looking)

	_check(dc_looking > 0 and dc_looking <= 16, "Expected batched draw_calls_total in (0, 16], got %d" % dc_looking)
	_check(chunks_no_ocean > 0, "Expected visible terrain chunks when looking at regions")
	_check(lods_looking > 0, "Expected active_lods > 0")
	_check(culled_no_ocean > 0, "Expected WorldBackground.NONE + frustum culling to cull outside segments")

	# 3. Sub-water / ocean occlusion culling test (camera above ocean Y > 0 + margin)
	terrain.ocean_enabled = true
	await _step_physics(4)

	var metrics_ocean: Dictionary = terrain.get_telemetry_metrics()
	var chunks_with_ocean: int = int(metrics_ocean["active_chunks"])
	var culled_with_ocean: int = int(metrics_ocean["draw_calls_culled"])
	print("WITH_OCEAN dc=", metrics_ocean["draw_calls_total"], " chunks=", chunks_with_ocean, " culled=", culled_with_ocean)

	_check(chunks_with_ocean < chunks_no_ocean, "Sub-water culling should skip submerged region (-25m) tiles: %d vs %d" % [chunks_with_ocean, chunks_no_ocean])
	_check(culled_with_ocean > culled_no_ocean, "draw_calls_culled should increase with ocean culling: %d vs %d" % [culled_with_ocean, culled_no_ocean])

	# When camera goes underwater (y = -10.0), sub-water culling must NOT cull submerged terrain
	cam.position = Vector3(128.0, -10.0, 128.0)
	cam.look_at(Vector3(-64.0, -20.0, 128.0), Vector3.UP)
	await _step_physics(4)
	var metrics_underwater: Dictionary = terrain.get_telemetry_metrics()
	print("UNDERWATER chunks=", metrics_underwater["active_chunks"], " culled=", metrics_underwater["draw_calls_culled"])
	_check(int(metrics_underwater["active_chunks"]) > chunks_with_ocean, "Underwater camera should see submerged tiles again")

	# 4. Frustum culling when camera tilts away / faces sky (+85 deg) without moving
	cam.position = Vector3(128.0, 80.0, 128.0)
	await _step_physics(3)
	cam.rotation_degrees = Vector3(85.0, 0.0, 0.0)
	await _step_physics(4)

	var metrics_sky: Dictionary = terrain.get_telemetry_metrics()
	print("TILT_SKY dc=", metrics_sky["draw_calls_total"], " chunks=", metrics_sky["active_chunks"], " culled=", metrics_sky["draw_calls_culled"])
	_check(int(metrics_sky["draw_calls_culled"]) > culled_with_ocean, "Tilting camera away should cull more tiles")
	_check(int(metrics_sky["active_chunks"]) == 0, "Looking at sky above terrain should cull all terrain chunks, got %d" % int(metrics_sky["active_chunks"]))
	_check(int(metrics_sky["draw_calls_total"]) == 0, "All chunks culled -> 0 draw calls")

	terrain.queue_free()
	cam.queue_free()
	await _step_physics(2)

	# 5. Demo.tscn integration check
	var demo_packed: PackedScene = load("res://demo/Demo.tscn")
	_check(demo_packed != null, "Failed to load res://demo/Demo.tscn")
	var demo_inst: Node = demo_packed.instantiate()
	root.add_child(demo_inst)
	await _step_physics(5)

	var demo_terrain: Terrain3D = demo_inst.get_node("Terrain3D")
	_check(demo_terrain != null, "Demo.tscn missing Terrain3D node")
	var demo_metrics: Dictionary = demo_terrain.get_telemetry_metrics()
	print("DEMO_SCENE dc=", demo_metrics["draw_calls_total"], " chunks=", demo_metrics["active_chunks"], " culled=", demo_metrics["draw_calls_culled"], " lods=", demo_metrics["active_lods"])
	_check(int(demo_metrics["draw_calls_total"]) > 0 and int(demo_metrics["draw_calls_total"]) <= 16, "Demo draw_calls_total <= 16")
	_check(int(demo_metrics["active_chunks"]) > 0, "Demo active_chunks > 0")
	_check(int(demo_metrics["active_lods"]) > 0, "Demo active_lods > 0")

	demo_inst.queue_free()
	await _step_physics(2)

	print("LOD_CULLING_TEST_PASS")
	quit(0)
