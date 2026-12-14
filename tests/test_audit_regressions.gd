extends SceneTree

func _init() -> void:
	call_deferred("_run")

func _make_crafted_exr_huge_data_window(p_path: String) -> void:
	var f := FileAccess.open(p_path, FileAccess.WRITE)
	assert(f != null, "Failed to create crafted EXR temp file")
	# Magic (0x76, 0x2f, 0x31, 0x01) + version 2 + flags 0
	f.store_8(0x76)
	f.store_8(0x2F)
	f.store_8(0x31)
	f.store_8(0x01)
	f.store_32(2)
	# Attribute: "dataWindow\0" "box2i\0" size=16 + (0, 0, 999999, 999999)
	f.store_buffer("dataWindow".to_utf8_buffer())
	f.store_8(0)
	f.store_buffer("box2i".to_utf8_buffer())
	f.store_8(0)
	f.store_32(16)
	f.store_32(0)
	f.store_32(0)
	f.store_32(999999)
	f.store_32(999999)
	f.store_8(0) # End of header
	f.close()

func _run() -> void:
	# 1. IO & Util regressions
	var img_nan := Image.create(8, 8, false, Image.FORMAT_RF)
	img_nan.fill(Color(NAN, 0.0, 0.0, 1.0))
	assert(Terrain3DUtil.get_min_max(img_nan) == Vector2.ZERO, "All-NaN get_min_max should return Vector2.ZERO")

	img_nan.set_pixel(0, 0, Color(0.0, 0.0, 0.0, 1.0))
	img_nan.set_pixel(1, 0, Color(10.0, 0.0, 0.0, 1.0))
	img_nan.set_pixel(2, 0, Color(INF, 0.0, 0.0, 1.0))
	var thumb := Terrain3DUtil.get_thumbnail(img_nan, Vector2i(8, 8))
	assert(thumb != null and not thumb.is_empty(), "Thumbnail should succeed on NaN/Inf image")
	assert(is_finite(thumb.get_pixel(0, 0).r), "Thumbnail pixel must be finite")

	var inv_png := "/tmp/terrain3d_audit_inv.png"
	assert(Terrain3DUtil.save_heightmap_16bit_png(inv_png, img_nan, Vector2(10.0, 5.0)) == ERR_INVALID_PARAMETER,
		"Inverted height range must return ERR_INVALID_PARAMETER")
	assert(Terrain3DUtil.save_heightmap_16bit_png(inv_png, img_nan, Vector2(0.0, 0.0)) == OK,
		"Auto-range PNG save must ignore NaN/Inf pixels")
	var loaded_png := Terrain3DUtil.load_heightmap_16bit_png(inv_png, Vector2(0.0, 10.0))
	assert(loaded_png != null and absf(loaded_png.get_pixel(1, 0).r - 10.0) < 0.05, "PNG reload after NaN/Inf sanitization failed")
	DirAccess.remove_absolute(inv_png)

	var rgb8 := Image.create(8, 8, false, Image.FORMAT_RGB8)
	rgb8.fill(Color(0.5, 0.5, 1.0, 1.0))
	assert(Terrain3DUtil.pack_image(rgb8, rgb8, rgb8, false, false, false, 0, 4) == null, "Invalid ao_channel=4 must fail cleanly")
	assert(Terrain3DUtil.pack_image(rgb8, rgb8, rgb8, false, false, false, 0, -1) == null, "Invalid ao_channel=-1 must fail cleanly")

	var crafted_exr := "/tmp/terrain3d_audit_huge.exr"
	_make_crafted_exr_huge_data_window(crafted_exr)
	var exr_img := Terrain3DUtil.load_heightmap_exr(crafted_exr)
	assert(exr_img == null, "Oversized EXR dataWindow must be rejected before Image::load_from_file")
	assert(Terrain3DUtil.get_last_io_error() == ERR_INVALID_DATA, "Expected ERR_INVALID_DATA for huge EXR dataWindow")
	DirAccess.remove_absolute(crafted_exr)

	# 2. Scene / Lifecycle / Layer Stack / Culling / RVT regressions
	var terrain := Terrain3D.new()
	terrain.region_size = Terrain3D.SIZE_256
	terrain.mesh_lods = 4
	terrain.mesh_size = 32
	terrain.tessellation_level = 1

	var mat := Terrain3DMaterial.new()
	mat.world_background = Terrain3DMaterial.FLAT
	mat.set_shader_param("ground_level", 50.0)
	mat.set_rvt_enabled(true)
	terrain.material = mat
	root.add_child(terrain)

	var cam := Camera3D.new()
	root.add_child(cam)
	cam.position = Vector3(128.0, 60.0, 128.0)
	cam.look_at(Vector3(128.0, 50.0, 0.0), Vector3.UP)
	cam.make_current()
	terrain.set_camera(cam)
	terrain.set_clipmap_target(cam)

	var reg: Terrain3DRegion = terrain.data.add_region_blank(Vector2i(0, 0), true)
	assert(reg != null, "Failed to add region")

	for _i in range(4):
		await physics_frame
		await process_frame

	# Elevated FLAT ground_level=50 must not be false-culled by AABB
	var m_elev: Dictionary = terrain.get_telemetry_metrics()
	assert(int(m_elev["active_chunks"]) > 0, "Elevated ground_level=50 terrain should not be culled")

	# Rotating camera in place with tessellation_level > 0 must refresh culling immediately
	cam.rotation_degrees = Vector3(85.0, 0.0, 0.0)
	for _i in range(2):
		await physics_frame
		await process_frame
	var m_rot_sky: Dictionary = terrain.get_telemetry_metrics()
	assert(int(m_rot_sky["active_chunks"]) == 0, "In-place sky rotation with tessellation_level=1 must cull chunks")

	cam.look_at(Vector3(128.0, 50.0, 0.0), Vector3.UP)
	for _i in range(2):
		await physics_frame
		await process_frame
	var m_rot_back: Dictionary = terrain.get_telemetry_metrics()
	assert(int(m_rot_back["active_chunks"]) > 0, "In-place rotation back toward terrain must un-cull chunks")

	# RVT invalidation on vertex_spacing change
	mat.request_rvt_tile(Vector2i(0, 0), Vector2i(0, 0), 0)
	assert(int(mat.get_rvt_stats()["resident_tiles"]) >= 1, "Expected resident RVT tile")
	terrain.vertex_spacing = 1.5
	assert(int(mat.get_rvt_stats()["resident_tiles"]) == 0, "vertex_spacing change must invalidate RVT cache")
	terrain.vertex_spacing = 1.0

	# GPU Editing & Edit Layer Stack regressions
	var editor := Terrain3DEditor.new()
	editor.set_terrain(terrain)

	# 2a. Spline falloff must NOT double-weight on BLEND_REPLACE
	var layer_rep := editor.add_edit_layer("SplineReplace", 2, 1.0) # BLEND_REPLACE = 2
	var spline_pts := PackedVector3Array([Vector3(40.0, 10.0, 128.0), Vector3(120.0, 10.0, 128.0)])
	editor.apply_spline_deformation(spline_pts, 0.0, 10.0, 0.0, 2, layer_rep)
	editor.bake_edit_layers()
	# At distance 5.0m (midpoint of falloff 10.0m), smoothstep(0, 10, 5) = 0.5 -> height should be ~5.0, NOT 2.5
	var h_mid := terrain.data.get_height(Vector3(80.0, 0.0, 133.0))
	assert(absf(h_mid - 5.0) < 0.75, "Spline BLEND_REPLACE midpoint double-weighted: got %s expected ~5.0" % h_mid)

	# 2b. Partial opacity layer must NOT attenuate prior strokes on second stroke
	var layer_op := editor.add_edit_layer("HalfOpacityReplace", 2, 0.5)
	editor.apply_spline_deformation(PackedVector3Array([Vector3(160.0, 20.0, 160.0), Vector3(200.0, 20.0, 160.0)]), 10.0, 4.0, 0.0, 2, layer_op)
	editor.bake_edit_layers()
	var h_stroke1 := terrain.data.get_height(Vector3(170.0, 0.0, 160.0))
	# Second non-overlapping or edge-touching stroke on same layer
	editor.apply_spline_deformation(PackedVector3Array([Vector3(195.0, 20.0, 160.0), Vector3(220.0, 20.0, 160.0)]), 10.0, 4.0, 0.0, 2, layer_op)
	editor.bake_edit_layers()
	var h_stroke2 := terrain.data.get_height(Vector3(170.0, 0.0, 160.0))
	assert(absf(h_stroke2 - h_stroke1) < 0.05, "Half-opacity layer attenuated prior stroke (%s -> %s)" % [h_stroke1, h_stroke2])

	# 2c. Direct edit (layer_id=-1) after layer snapshot must NOT be erased on next bake
	var direct_pt := Vector3(30.0, 0.0, 30.0)
	editor.gpu_sculpt(direct_pt, 8.0, 7.5, 0, 0.0, -1)
	var h_direct := terrain.data.get_height(direct_pt)
	assert(h_direct > 5.0, "Direct gpu_sculpt should raise height")
	editor.bake_edit_layers()
	var h_after_bake := terrain.data.get_height(direct_pt)
	assert(absf(h_after_bake - h_direct) < 0.1, "Direct edit was erased by stale base snapshot (%s -> %s)" % [h_direct, h_after_bake])

	# 3. Material swap + EXIT_TREE + instancer null safety
	var mat2 := Terrain3DMaterial.new()
	mat2.world_background = Terrain3DMaterial.NONE
	terrain.material = mat2
	await process_frame

	root.remove_child(terrain) # Triggers NOTIFICATION_EXIT_TREE (_destroy_instancer, _destroy_collision)
	var reg_extra := terrain.data.add_region_blank(Vector2i(1, 0), true) # Must not crash with null _instancer
	assert(reg_extra != null, "add_region_blank outside tree should succeed safely")
	terrain.data.remove_region(reg_extra, true)
	root.add_child(terrain)
	await process_frame

	editor.free()
	terrain.queue_free()
	cam.queue_free()
	await process_frame

	print("AUDIT_REGRESSIONS_PASS")
	quit(0)
