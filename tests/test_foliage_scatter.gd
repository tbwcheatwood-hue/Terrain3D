extends SceneTree

# Verifies the procedural foliage scatter: meshes built in code, LODs registered,
# transforms placed by slope and splatmap weights, and quality scaling.

var _failed := false


func _init() -> void:
	call_deferred("_run")


func _check(cond: bool, msg: String) -> void:
	if not cond:
		_failed = true
		printerr("TEST_FAIL: ", msg)


func _wait_frames(n: int) -> void:
	for _i in range(n):
		await process_frame


func _run() -> void:
	var demo_packed := load("res://demo/Demo.tscn") as PackedScene
	_check(demo_packed != null, "Failed to load Demo.tscn")
	if demo_packed == null:
		quit(1)
		return
	var demo := demo_packed.instantiate()
	root.add_child(demo)
	await _wait_frames(6)

	var terrain: Terrain3D = demo.get_node_or_null("Terrain3D")
	_check(terrain != null, "Demo.tscn missing Terrain3D")
	if terrain == null:
		quit(1)
		return
	var data: Terrain3DData = terrain.get_data()
	var assets: Terrain3DAssets = terrain.get_assets()
	_check(data != null and assets != null, "Terrain data/assets missing")

	var script := load("res://demo/src/FoliageScatter.gd") as GDScript
	_check(script != null, "Missing FoliageScatter.gd")
	if script == null:
		quit(1)
		return

	var scatter := Node3D.new()
	scatter.set_script(script)
	demo.add_child(scatter)
	scatter.call("set_terrain", terrain)
	scatter.call("scatter")
	await _wait_frames(4)

	var stats: Dictionary = scatter.call("get_stats")
	print("FOLIAGE_STATS ", stats)
	_check(int(stats.get("grass", 0)) > 0, "Expected grass instances > 0")
	_check(int(stats.get("shrub", 0)) > 0, "Expected shrub instances > 0")
	_check(int(stats.get("rock", 0)) > 0, "Expected rock instances > 0")
	_check(int(stats.get("total", 0)) > 0, "Expected total instances > 0")
	_check(bool(scatter.call("is_scattered")), "is_scattered() should be true")

	# Slope rules: rocks must sit on steeper ground than grass on average.
	var grass_slope := float(stats.get("grass_avg_slope", 0.0))
	var rock_slope := float(stats.get("rock_avg_slope", 0.0))
	print("FOLIAGE_SLOPE grass=", grass_slope, " rock=", rock_slope)
	_check(rock_slope > grass_slope, "Rocks should be placed on steeper ground than grass")

	# Re-sample a few placed instances to confirm they sit on the terrain surface.
	var ids: Array = scatter.call("get_mesh_ids")
	_check(ids.size() == 3, "Expected 3 generated mesh ids")
	var grass_asset: Terrain3DMeshAsset = assets.get_mesh_asset(int(ids[0]))
	var rock_asset: Terrain3DMeshAsset = assets.get_mesh_asset(int(ids[2]))
	_check(grass_asset != null, "Grass mesh asset missing")
	_check(int(stats.get("grass_lod_count", 0)) >= 2, "Grass mesh asset should have >= 2 LODs")
	_check(grass_asset.get_lod_count() == 3, "Grass should register 3 LODs, got %d" % grass_asset.get_lod_count())
	_check(rock_asset != null and rock_asset.get_lod_count() == 3, "Rock should register 3 LODs")
	_check(grass_asset.get_mesh(0) != null, "Grass LOD0 mesh is null")
	_check(rock_asset.get_mesh(0) != null, "Rock LOD0 mesh is null")
	_check(rock_asset.get_lod_range(0) < rock_asset.get_lod_range(1)
			and rock_asset.get_lod_range(1) < rock_asset.get_lod_range(2),
			"Rock LOD ranges must increase with distance")
	_check(grass_asset.get_mesh(0).get_surface_count() > 0, "Grass LOD0 has no surfaces")
	var grass_material: Material = grass_asset.get_mesh(0).surface_get_material(0)
	_check(grass_material is ShaderMaterial, "Grass LOD0 surface should use the wind ShaderMaterial")

	# Every placed transform must be stored in a terrain region for the instancer.
	var stored := 0
	for loc in data.get_region_locations():
		var region: Terrain3DRegion = data.get_region(loc)
		if region == null:
			continue
		var inst: Dictionary = region.get_instances()
		for id in ids:
			if not inst.has(int(id)):
				continue
			var cells: Dictionary = inst[int(id)]
			for cell_key in cells:
				var cell_data = cells[cell_key]
				stored += (cell_data[0] as Array).size()
	_check(stored == int(stats.get("total", -1)),
			"Stored instance count %d != scatter total %d" % [stored, int(stats.get("total", -1))])

	# Height samples should be finite where instances were placed.
	var placed: Dictionary = scatter.get("_placed")
	for type_id in [0, 1, 2]:
		var xforms: Array = placed[type_id]
		var step: int = maxi(1, int(xforms.size() / 8))
		for i in range(0, xforms.size(), step):
			var xf: Transform3D = xforms[i]
			var h := data.get_height(xf.origin)
			_check(not is_nan(h), "Instance placed on a hole or outside a region")

	# Quality scaling: Low must place fewer instances than Ultra and shorten grass LODs.
	var ultra_total := int(stats.get("total", 0))
	var grass_lod0_ultra := grass_asset.get_lod_range(0)
	scatter.call("set_quality", 0)
	await _wait_frames(4)
	var low_stats: Dictionary = scatter.call("get_stats")
	print("FOLIAGE_QUALITY ultra=", ultra_total, " low=", low_stats.get("total", 0))
	_check(int(low_stats.get("total", 0)) < ultra_total, "Low quality should lower the instance count")
	_check(int(low_stats.get("quality", -1)) == 0, "Quality should be 0 after set_quality(0)")

	var grass_low: Terrain3DMeshAsset = assets.get_mesh_asset(int(ids[0]))
	_check(grass_low.get_lod_range(0) < grass_lod0_ultra, "Low quality should shorten the grass LOD0 range")
	_check(int(low_stats.get("grass_lod_count", 0)) == 3, "Low quality must keep the 3 grass LOD levels")

	scatter.queue_free()
	demo.queue_free()
	await _wait_frames(2)

	if _failed:
		printerr("FOLIAGE_SCATTER_TEST_FAIL")
		quit(1)
	else:
		print("FOLIAGE_PASS grass=", stats.get("grass", 0), " shrubs=", stats.get("shrub", 0),
				" rocks=", stats.get("rock", 0))
		quit(0)
