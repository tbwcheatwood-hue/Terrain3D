extends SceneTree

func _init() -> void:
	call_deferred("_run")

func _fail(msg: String) -> void:
	printerr("GPU_EDIT_TEST_FAIL: ", msg)
	quit(1)

func _check(cond: bool, msg: String) -> void:
	if not cond:
		_fail(msg)

func _make_radial_alpha_image(size: int) -> Image:
	var img := Image.create(size, size, false, Image.FORMAT_RF)
	var half := float(size - 1) * 0.5
	for y in range(size):
		for x in range(size):
			var dx := (float(x) - half) / half
			var dy := (float(y) - half) / half
			var r := sqrt(dx * dx + dy * dy)
			var a := clampf(1.0 - r, 0.0, 1.0)
			img.set_pixel(x, y, Color(a, 0.0, 0.0, 1.0))
	return img

func _run() -> void:
	_check(ClassDB.class_exists(&"Terrain3DEditor"), "Terrain3DEditor missing")
	var required_methods := [
		&"set_gpu_compute_enabled",
		&"is_gpu_compute_active",
		&"gpu_sculpt",
		&"gpu_erode",
		&"gpu_splat",
		&"add_edit_layer",
		&"remove_edit_layer",
		&"set_layer_visible",
		&"set_layer_opacity",
		&"get_layer_count",
		&"undo_layer_edit",
		&"redo_layer_edit",
		&"bake_edit_layers",
		&"apply_alpha_stamp",
		&"apply_spline_deformation",
		&"get_last_dirty_rects",
	]
	for m in required_methods:
		_check(ClassDB.class_has_method(&"Terrain3DEditor", m), "Missing method on Terrain3DEditor: %s" % String(m))

	var terrain := Terrain3D.new()
	root.add_child(terrain)
	await process_frame
	terrain.change_region_size(Terrain3D.SIZE_128)

	var data := terrain.get_data()
	_check(data != null, "Terrain3DData null")
	data.add_region_blank(Vector2i(0, 0), false)
	data.add_region_blank(Vector2i(-1, 0), true)

	var editor := Terrain3DEditor.new()
	editor.set_terrain(terrain)
	terrain.set_editor(editor)

	var is_headless := DisplayServer.get_name() == "headless"
	var gpu_active := editor.is_gpu_compute_active()
	if not is_headless:
		_check(gpu_active, "Expected GPU compute active in live Vulkan mode")
	else:
		_check(not gpu_active, "Expected CPU fallback active in headless mode")

	# 1. Direct GPU sculpt: ADD, SUBTRACT, FLATTEN, SMOOTH
	terrain.reset_telemetry_metrics()
	_check(editor.gpu_sculpt(Vector3(64.0, 0.0, 64.0), 16.0, 10.0, Terrain3DEditor.ADD), "gpu_sculpt ADD failed")
	var metrics := terrain.get_telemetry_metrics()
	var gpu_us := int(metrics.get("gpu_edit_us_last", 0))
	_check(gpu_us > 0, "Expected gpu_edit_us_last > 0, got %d" % gpu_us)
	_check(editor.get_last_dirty_rects().size() > 0, "Expected non-empty last_dirty_rects")

	var h_peak := data.get_height(Vector3(64.0, 0.0, 64.0))
	var h_out := data.get_height(Vector3(100.0, 0.0, 100.0))
	_check(h_peak > 9.0, "Sculpt ADD center height too low: %f" % h_peak)
	_check(absf(h_out) < 0.01, "Sculpt ADD leaked outside radius: %f" % h_out)

	_check(editor.gpu_sculpt(Vector3(64.0, 0.0, 64.0), 16.0, 4.0, Terrain3DEditor.SUBTRACT), "gpu_sculpt SUBTRACT failed")
	var h_sub := data.get_height(Vector3(64.0, 0.0, 64.0))
	_check(absf(h_sub - (h_peak - 4.0)) < 0.2, "Sculpt SUBTRACT mismatch: %f" % h_sub)

	_check(editor.gpu_sculpt(Vector3(64.0, 0.0, 64.0), 16.0, 1.0, Terrain3DEditor.REPLACE, 3.0), "gpu_sculpt FLATTEN failed")
	var h_flat := data.get_height(Vector3(64.0, 0.0, 64.0))
	_check(absf(h_flat - 3.0) < 0.05, "Sculpt FLATTEN mismatch: %f" % h_flat)

	_check(editor.gpu_sculpt(Vector3(64.0, 0.0, 64.0), 16.0, 0.5, Terrain3DEditor.AVERAGE), "gpu_sculpt SMOOTH failed")

	# 2. Thermal Erosion test on sharp spike
	data.set_height(Vector3(32.0, 0.0, 32.0), 20.0)
	var reg0 := data.get_region(Vector2i(0, 0))
	reg0.set_edited(true)
	data.update_maps(Terrain3DRegion.TYPE_HEIGHT, false, false)
	reg0.set_edited(false)

	_check(editor.gpu_erode(Vector3(32.0, 0.0, 32.0), 12.0, 0.8, 6, 20.0), "gpu_erode failed")
	var h_eroded_peak := data.get_height(Vector3(32.0, 0.0, 32.0))
	var h_eroded_nbr := data.get_height(Vector3(33.0, 0.0, 32.0))
	_check(h_eroded_peak < 19.5, "Thermal erosion did not lower spike: %f" % h_eroded_peak)
	_check(h_eroded_nbr > 0.1, "Thermal erosion did not deposit talus to neighbor: %f" % h_eroded_nbr)

	# 3. Texture Splat on GPU
	_check(editor.gpu_splat(Vector3(64.0, 0.0, 64.0), 12.0, 1.0, 5, Terrain3DEditor.REPLACE), "gpu_splat failed")
	var tex_base := data.get_control_base_id(Vector3(64.0, 0.0, 64.0))
	_check(tex_base == 5, "gpu_splat base texture expected 5, got %d" % tex_base)

	# 4. Non-destructive Edit Layer Stack + Alpha Stamp + Undo/Redo + Bake
	var clean_terrain := Terrain3D.new()
	root.add_child(clean_terrain)
	await process_frame
	clean_terrain.change_region_size(Terrain3D.SIZE_128)
	var cdata := clean_terrain.get_data()
	cdata.add_region_blank(Vector2i(0, 0), false)
	cdata.add_region_blank(Vector2i(-1, 0), true)

	var ceditor := Terrain3DEditor.new()
	ceditor.set_terrain(clean_terrain)
	clean_terrain.set_editor(ceditor)

	var l0 := ceditor.add_edit_layer("BaseStamp", 0, 1.0) # BLEND_ADD
	var l1 := ceditor.add_edit_layer("SubStamp", 1, 1.0)  # BLEND_SUBTRACT
	_check(l0 >= 0 and l1 >= 0, "Failed to add edit layers")
	_check(ceditor.get_layer_count() == 2, "Expected 2 edit layers")

	var stamp_img := _make_radial_alpha_image(33)
	_check(ceditor.apply_alpha_stamp(Vector3(40.0, 0.0, 40.0), stamp_img, 12.0, 8.0, 0.5, l0), "apply_alpha_stamp l0 failed")
	_check(absf(cdata.get_height(Vector3(40.0, 0.0, 40.0))) < 0.001, "Layer edit leaked before bake_edit_layers()")

	var baked_tiles := ceditor.bake_edit_layers()
	_check(baked_tiles > 0, "Expected baked_tiles > 0")
	var h_after_l0 := cdata.get_height(Vector3(40.0, 0.0, 40.0))
	_check(absf(h_after_l0 - 8.0) < 0.25, "Expected stamped height ~8.0, got %f" % h_after_l0)

	_check(ceditor.apply_alpha_stamp(Vector3(40.0, 0.0, 40.0), stamp_img, 12.0, 3.0, 0.0, l1), "apply_alpha_stamp l1 failed")
	ceditor.bake_edit_layers()
	var h_after_l1 := cdata.get_height(Vector3(40.0, 0.0, 40.0))
	_check(absf(h_after_l1 - 5.0) < 0.25, "Expected layered height ~5.0 (8-3), got %f" % h_after_l1)

	# Mute l1
	_check(ceditor.set_layer_visible(l1, false), "set_layer_visible false failed")
	ceditor.bake_edit_layers()
	var h_muted := cdata.get_height(Vector3(40.0, 0.0, 40.0))
	_check(absf(h_muted - 8.0) < 0.25, "Expected muted height ~8.0, got %f" % h_muted)

	# Undo mute -> back to 5.0; Redo mute -> back to 8.0
	_check(ceditor.undo_layer_edit(), "undo_layer_edit (mute) failed")
	ceditor.bake_edit_layers()
	_check(absf(cdata.get_height(Vector3(40.0, 0.0, 40.0)) - 5.0) < 0.25, "Expected undo mute -> ~5.0")

	_check(ceditor.redo_layer_edit(), "redo_layer_edit (mute) failed")
	ceditor.bake_edit_layers()
	_check(absf(cdata.get_height(Vector3(40.0, 0.0, 40.0)) - 8.0) < 0.25, "Expected redo mute -> ~8.0")

	# Unmute and test opacity 0.5 -> 8 - 3*0.5 = 6.5
	ceditor.set_layer_visible(l1, true)
	ceditor.set_layer_opacity(l1, 0.5)
	ceditor.bake_edit_layers()
	var h_half := cdata.get_height(Vector3(40.0, 0.0, 40.0))
	_check(absf(h_half - 6.5) < 0.25, "Expected opacity 0.5 height ~6.5, got %f" % h_half)

	# Undo opacity -> back to 5.0
	_check(ceditor.undo_layer_edit(), "undo opacity failed")
	ceditor.bake_edit_layers()
	_check(absf(cdata.get_height(Vector3(40.0, 0.0, 40.0)) - 5.0) < 0.25, "Expected undo opacity -> ~5.0")

	# Test MAX_EDIT_LAYERS cap (16) and remove_edit_layer
	var extra_ids: Array[int] = []
	for i in range(14):
		var eid := ceditor.add_edit_layer("Extra_%d" % i, 0, 1.0)
		_check(eid >= 0, "Failed adding layer %d" % i)
		extra_ids.append(eid)
	_check(ceditor.get_layer_count() == 16, "Expected 16 layers")
	_check(ceditor.add_edit_layer("Overflow", 0, 1.0) == -1, "Expected 17th layer to fail")
	_check(ceditor.remove_edit_layer(extra_ids[0]), "remove_edit_layer failed")
	_check(ceditor.get_layer_count() == 15, "Expected 15 layers after remove")

	# 5. Spline Deformation across region boundary (-1,0) and (0,0)
	var spline := PackedVector3Array([
		Vector3(-20.0, 0.0, 80.0),
		Vector3(20.0, 0.0, 80.0),
	])
	_check(ceditor.apply_spline_deformation(spline, 10.0, 8.0, 6.0, 2, -1), "apply_spline_deformation failed")
	var h_left_reg := cdata.get_height(Vector3(-10.0, 0.0, 80.0))
	var h_right_reg := cdata.get_height(Vector3(10.0, 0.0, 80.0))
	var h_falloff := cdata.get_height(Vector3(0.0, 0.0, 89.0))
	var h_outside := cdata.get_height(Vector3(0.0, 0.0, 105.0))
	_check(absf(h_left_reg - 6.0) < 0.05, "Spline left region height expected 6.0, got %f" % h_left_reg)
	_check(absf(h_right_reg - 6.0) < 0.05, "Spline right region height expected 6.0, got %f" % h_right_reg)
	_check(h_falloff > 0.1 and h_falloff < 5.9, "Spline falloff height invalid: %f" % h_falloff)
	_check(absf(h_outside) < 0.01, "Spline leaked outside falloff: %f" % h_outside)

	# 6. GPU vs CPU equivalence check when GPU is active
	if gpu_active:
		ceditor.set_gpu_compute_enabled(true)
		_check(ceditor.apply_alpha_stamp(Vector3(90.0, 0.0, 40.0), stamp_img, 10.0, 4.0, 0.25, -1), "GPU equiv stamp failed")
		var gpu_h := cdata.get_height(Vector3(90.0, 0.0, 40.0))

		ceditor.set_gpu_compute_enabled(false)
		_check(not ceditor.is_gpu_compute_active(), "Expected GPU compute inactive when disabled")
		_check(ceditor.apply_alpha_stamp(Vector3(90.0, 0.0, 90.0), stamp_img, 10.0, 4.0, 0.25, -1), "CPU fallback equiv stamp failed")
		var cpu_h := cdata.get_height(Vector3(90.0, 0.0, 90.0))
		_check(absf(gpu_h - cpu_h) < 0.01, "GPU vs CPU mismatch: gpu=%f cpu=%f" % [gpu_h, cpu_h])

	ceditor.free()
	editor.free()
	clean_terrain.queue_free()
	terrain.queue_free()
	await process_frame

	print("GPU_EDIT_TEST_PASS mode=%s gpu_active=%s gpu_edit_us_last=%d baked_tiles=%d" % [
		DisplayServer.get_name(), str(gpu_active), gpu_us, baked_tiles
	])
	quit(0)
