extends SceneTree

const V2I_MAX := Vector2i(2147483647, 2147483647)

func _init() -> void:
	call_deferred("_run")

func _check(cond: bool, msg: String) -> void:
	if not cond:
		push_error("TEST_FAIL: %s" % msg)
		quit(1)

func _populate_region(data: Terrain3DData, region_loc: Vector2i, region_size: int, spacing: float) -> void:
	var region: Terrain3DRegion = data.add_region_blank(region_loc, false)
	_check(region != null, "Failed to create region at %s" % [region_loc])
	var hmap: Image = region.get_height_map()
	for z in range(region_size):
		for x in range(region_size):
			var gx := region_loc.x * region_size + x
			var gz := region_loc.y * region_size + z
			var h := sin(float(gx) * 0.08) * 6.0 + cos(float(gz) * 0.07) * 4.5 + float(gx + gz) * 0.02
			hmap.set_pixel(x, z, Color(h, 0.0, 0.0, 1.0))
	data.update_maps(Terrain3DRegion.TYPE_MAX, true, false)

	var base_world := Vector3(float(region_loc.x * region_size) * spacing, 0.0, float(region_loc.y * region_size) * spacing)
	data.set_control_hole(base_world + Vector3(12.0 * spacing, 0.0, 12.0 * spacing), true)
	data.set_control_hole(base_world + Vector3(13.0 * spacing, 0.0, 12.0 * spacing), true)
	data.set_control_hole(base_world + Vector3(float(region_size - 1) * spacing, 0.0, 10.0 * spacing), true)

func _snapshot_ps_shapes(body_rid: RID) -> Dictionary:
	var count := PhysicsServer3D.body_get_shape_count(body_rid)
	var out := {}
	for i in range(count):
		var xform := PhysicsServer3D.body_get_shape_transform(body_rid, i)
		if xform.origin.x > 1e20:
			continue
		var shape_rid := PhysicsServer3D.body_get_shape(body_rid, i)
		var sdata: Dictionary = PhysicsServer3D.shape_get_data(shape_rid)
		var key := "%d_%d" % [roundi(xform.origin.x * 100.0), roundi(xform.origin.z * 100.0)]
		out[key] = {
			"xform": xform,
			"width": sdata["width"],
			"depth": sdata["depth"],
			"min_height": sdata["min_height"],
			"max_height": sdata["max_height"],
			"heights": sdata["heights"],
		}
	return out

func _compare_shape_maps(async_map: Dictionary, sync_map: Dictionary, label: String) -> void:
	_check(async_map.size() > 0, "%s: expected non-empty active shapes" % label)
	_check(async_map.size() == sync_map.size(), "%s: active shape count mismatch async=%d sync=%d" % [label, async_map.size(), sync_map.size()])
	for key in sync_map.keys():
		_check(async_map.has(key), "%s: async missing shape key %s" % [label, key])
		var a: Dictionary = async_map[key]
		var s: Dictionary = sync_map[key]
		_check(a["xform"].is_equal_approx(s["xform"]), "%s: transform mismatch at %s" % [label, key])
		_check(a["width"] == s["width"], "%s: width mismatch at %s" % [label, key])
		_check(a["depth"] == s["depth"], "%s: depth mismatch at %s" % [label, key])
		_check(absf(float(a["min_height"]) - float(s["min_height"])) <= 1e-5, "%s: min_height mismatch at %s" % [label, key])
		_check(absf(float(a["max_height"]) - float(s["max_height"])) <= 1e-5, "%s: max_height mismatch at %s" % [label, key])
		var ah: PackedFloat32Array = a["heights"]
		var sh: PackedFloat32Array = s["heights"]
		_check(ah.size() == sh.size(), "%s: heights size mismatch at %s" % [label, key])
		for idx in range(sh.size()):
			var av := ah[idx]
			var sv := sh[idx]
			if is_nan(sv):
				_check(is_nan(av), "%s: expected NaN hole at %s[%d], got %f" % [label, key, idx, av])
			else:
				_check(not is_nan(av), "%s: unexpected NaN at %s[%d], expected %f" % [label, key, idx, sv])
				_check(absf(av - sv) <= 1e-5, "%s: height mismatch at %s[%d] async=%f sync=%f" % [label, key, idx, av, sv])

func _run() -> void:
	var target := Node3D.new()
	root.add_child(target)

	var terrain := Terrain3D.new()
	terrain.free_editor_textures = false
	terrain.set_clipmap_target(target)
	terrain.set_collision_target(target)
	root.add_child(terrain)
	await process_frame

	var col: Terrain3DCollision = terrain.get_collision()
	_check(col != null, "Terrain3DCollision is null")
	for m in [
		&"set_async_enabled",
		&"is_async_enabled",
		&"poll_async_updates",
		&"flush_async_updates",
		&"get_pending_job_count",
		&"get_worker_thread_count",
	]:
		_check(col.has_method(m), "Missing bound method: %s" % m)

	_check(col.is_async_enabled(), "async_enabled should default to true")
	var worker_threads := col.get_worker_thread_count()
	_check(worker_threads >= 1, "worker thread count must be >= 1")

	# Populate 4 regions around origin with non-unit vertex spacing
	terrain.region_size = Terrain3D.SIZE_128
	terrain.vertex_spacing = 1.5
	terrain.collision_shape_size = 16
	terrain.collision_radius = 64
	terrain.collision_mode = Terrain3DCollision.DYNAMIC_GAME

	var data: Terrain3DData = terrain.get_data()
	_populate_region(data, Vector2i(0, 0), 128, 1.5)
	_populate_region(data, Vector2i(-1, 0), 128, 1.5)
	_populate_region(data, Vector2i(0, -1), 128, 1.5)
	_populate_region(data, Vector2i(-1, -1), 128, 1.5)

	# Rapid dynamic target sweeps across all 4 regions + measure non-blocking main-thread time
	var max_update_us: int = 0
	var total_update_us: int = 0
	var max_poll_us: int = 0
	var total_poll_us: int = 0
	var max_pending_seen: int = 0
	var sweep_positions := [
		Vector3(-90.0, 0.0, -90.0),
		Vector3(-60.0, 0.0, -90.0),
		Vector3(-30.0, 0.0, -90.0),
		Vector3(0.0, 0.0, -90.0),
		Vector3(30.0, 0.0, -90.0),
		Vector3(60.0, 0.0, -90.0),
		Vector3(90.0, 0.0, -60.0),
		Vector3(90.0, 0.0, -30.0),
		Vector3(90.0, 0.0, 0.0),
		Vector3(90.0, 0.0, 30.0),
		Vector3(90.0, 0.0, 60.0),
		Vector3(90.0, 0.0, 90.0),
		Vector3(60.0, 0.0, 90.0),
		Vector3(30.0, 0.0, 90.0),
		Vector3(0.0, 0.0, 90.0),
		Vector3(-30.0, 0.0, 90.0),
		Vector3(-60.0, 0.0, 90.0),
		Vector3(-90.0, 0.0, 60.0),
		Vector3(-90.0, 0.0, 30.0),
		Vector3(-90.0, 0.0, 0.0),
		Vector3(-48.0, 0.0, 0.0),
		Vector3(0.0, 0.0, 0.0),
		Vector3(48.0, 0.0, 0.0),
		Vector3(10.0, 0.0, 10.0),
	]
	for pos in sweep_positions:
		target.global_position = pos
		var t0 := Time.get_ticks_usec()
		col.update(V2I_MAX, false)
		var dt_update := Time.get_ticks_usec() - t0
		var pending_now := col.get_pending_job_count()
		var t1 := Time.get_ticks_usec()
		col.poll_async_updates()
		var dt_poll := Time.get_ticks_usec() - t1
		max_update_us = maxi(max_update_us, dt_update)
		total_update_us += dt_update
		max_poll_us = maxi(max_poll_us, dt_poll)
		total_poll_us += dt_poll
		max_pending_seen = maxi(max_pending_seen, pending_now)

	var avg_update_us := float(total_update_us) / float(sweep_positions.size())
	var avg_poll_us := float(total_poll_us) / float(sweep_positions.size())
	print("SWEEP_METRICS max_pending=%d avg_update_us=%.1f max_update_us=%d avg_poll_us=%.1f max_poll_us=%d" % [
		max_pending_seen, avg_update_us, max_update_us, avg_poll_us, max_poll_us
	])
	_check(max_pending_seen > 0, "Expected async jobs to be queued during rapid target sweeps")
	_check(avg_update_us < 1000.0, "Expected sub-millisecond avg main-thread update(), got %.1f us" % avg_update_us)
	_check(avg_poll_us < 1000.0, "Expected sub-millisecond avg main-thread poll_async_updates(), got %.1f us" % avg_poll_us)

	col.flush_async_updates()
	_check(col.get_pending_job_count() == 0, "Expected 0 pending jobs after flush_async_updates")

	var metrics: Dictionary = terrain.get_telemetry_metrics()
	_check(int(metrics["collision_pending_jobs"]) == 0, "Expected telemetry collision_pending_jobs == 0 after flush")
	_check(int(metrics["collision_rebuild_us_max"]) >= int(metrics["collision_rebuild_us_last"]), "Telemetry max < last")

	# Exact parity check: DYNAMIC_GAME async vs sync (with shape_size=16, radius=64)
	terrain.collision_shape_size = 16
	terrain.collision_radius = 64
	target.global_position = Vector3(4.0, 0.0, 4.0)
	col.build()
	col.flush_async_updates()
	var body_rid := col.get_rid()
	_check(body_rid.is_valid(), "StaticBody RID invalid")
	var async_dynamic_shapes := _snapshot_ps_shapes(body_rid)

	# Verify physics raycast hits solid terrain and passes through painted hole
	await physics_frame
	var hit_solid: Dictionary = terrain.get_raycast_result(Vector3(6.0, 100.0, 6.0), Vector3(0.0, -200.0, 0.0))
	_check(not hit_solid.is_empty(), "Expected raycast hit on solid terrain")
	var expected_h: float = data.get_height(Vector3(6.0, 0.0, 6.0))
	_check(absf(float(hit_solid["position"].y) - expected_h) < 0.25, "Raycast height mismatch")
	var hit_hole: Dictionary = terrain.get_raycast_result(Vector3(18.0, 100.0, 18.0), Vector3(0.0, -200.0, 0.0))
	_check(hit_hole.is_empty(), "Expected raycast to pass through painted hole at (18, 18)")

	col.set_async_enabled(false)
	_check(not col.is_async_enabled(), "Expected async_enabled == false")
	col.build()
	var sync_dynamic_shapes := _snapshot_ps_shapes(col.get_rid())
	_compare_shape_maps(async_dynamic_shapes, sync_dynamic_shapes, "DYNAMIC_GAME")

	# Exact parity check: FULL_GAME async vs sync
	col.set_async_enabled(true)
	terrain.collision_mode = Terrain3DCollision.FULL_GAME
	_check(col.get_pending_job_count() == 0, "FULL_GAME build() should flush async updates")
	var async_full_shapes := _snapshot_ps_shapes(col.get_rid())

	col.set_async_enabled(false)
	col.build()
	var sync_full_shapes := _snapshot_ps_shapes(col.get_rid())
	_compare_shape_maps(async_full_shapes, sync_full_shapes, "FULL_GAME")

	# Partial region update in FULL_GAME async mode
	col.set_async_enabled(true)
	data.set_height(Vector3(30.0, 0.0, 30.0), 42.5)
	col.update(Vector2i(0, 0), false)
	col.flush_async_updates()
	await physics_frame
	var hit_edited: Dictionary = terrain.get_raycast_result(Vector3(30.0, 100.0, 30.0), Vector3(0.0, -200.0, 0.0))
	_check(not hit_edited.is_empty() and absf(float(hit_edited["position"].y) - 42.5) < 0.25, "Expected edited FULL_GAME height 42.5 after async region update")

	# Exact parity check: DYNAMIC_EDITOR (HeightMapShape3D::set_map_data path)
	col.set_async_enabled(true)
	terrain.collision_mode = Terrain3DCollision.DYNAMIC_EDITOR
	col.flush_async_updates()
	var sb := terrain.get_node_or_null("StaticBody3D") as StaticBody3D
	_check(sb != null, "Expected StaticBody3D in DYNAMIC_EDITOR mode")
	var async_editor_heights := {}
	for child in sb.get_children():
		var cs := child as CollisionShape3D
		if cs and not cs.disabled:
			var hshape := cs.shape as HeightMapShape3D
			var key := "%d_%d" % [roundi(cs.position.x * 100.0), roundi(cs.position.z * 100.0)]
			async_editor_heights[key] = hshape.get_map_data()
	_check(async_editor_heights.size() > 0, "Expected active editor CollisionShape3Ds")

	col.set_async_enabled(false)
	col.update(V2I_MAX, true)
	var sb_sync := terrain.get_node_or_null("StaticBody3D") as StaticBody3D
	var sync_editor_count := 0
	for child in sb_sync.get_children():
		var cs := child as CollisionShape3D
		if cs and not cs.disabled:
			sync_editor_count += 1
			var hshape := cs.shape as HeightMapShape3D
			var key := "%d_%d" % [roundi(cs.position.x * 100.0), roundi(cs.position.z * 100.0)]
			_check(async_editor_heights.has(key), "DYNAMIC_EDITOR missing key %s" % key)
			var ah: PackedFloat32Array = async_editor_heights[key]
			var sh: PackedFloat32Array = hshape.get_map_data()
			_check(ah.size() == sh.size(), "DYNAMIC_EDITOR map_data size mismatch")
			for idx in range(sh.size()):
				if is_nan(sh[idx]):
					_check(is_nan(ah[idx]), "DYNAMIC_EDITOR expected NaN at %s[%d]" % [key, idx])
				else:
					_check(absf(ah[idx] - sh[idx]) <= 1e-5, "DYNAMIC_EDITOR height mismatch at %s[%d]" % [key, idx])
	_check(sync_editor_count == async_editor_heights.size(), "DYNAMIC_EDITOR active shape count mismatch")

	terrain.queue_free()
	target.queue_free()
	await process_frame

	# Rapid destruction while async jobs are queued
	for iter in range(8):
		var t := Terrain3D.new()
		t.free_editor_textures = false
		var tgt := Node3D.new()
		root.add_child(tgt)
		t.set_clipmap_target(tgt)
		t.set_collision_target(tgt)
		root.add_child(t)
		t.region_size = Terrain3D.SIZE_128
		t.collision_shape_size = 8
		t.collision_radius = 128
		t.collision_mode = Terrain3DCollision.DYNAMIC_GAME
		t.get_data().add_region_blank(Vector2i(0, 0), true)
		var c: Terrain3DCollision = t.get_collision()
		tgt.global_position = Vector3(64.0, 0.0, 64.0)
		c.update(V2I_MAX, true)
		tgt.global_position = Vector3(32.0, 0.0, 32.0)
		c.update(V2I_MAX, false)
		t.queue_free()
		tgt.queue_free()
		await process_frame

	print("ASYNC_COLLISION_PASS workers=%d max_pending=%d avg_update_us=%.1f max_update_us=%d dynamic_shapes=%d full_shapes=%d" % [
		worker_threads,
		max_pending_seen,
		avg_update_us,
		max_update_us,
		async_dynamic_shapes.size(),
		async_full_shapes.size(),
	])
	quit(0)
