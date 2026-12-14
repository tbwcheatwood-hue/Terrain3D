extends SceneTree

## Runtime render check for the graphics upgrade. Loads the demo, hides the UI,
## drives a few viewpoints and saves PNGs so the terrain, PBR cliffs, shadows,
## fog and foliage can be inspected. Needs a real rendering device (not headless).
##
## Usage (from the repo root):
##   godot --path project --script ../scripts/render_check.gd

const OUT_DIR := "/tmp/t3d_graphics"

var _demo: Node = null
var _terrain: Terrain3D = null
var _cam: Camera3D = null
var _light: DirectionalLight3D = null


func _init() -> void:
	RenderingServer.set_debug_generate_wireframes(true)


func _initialize() -> void:
	call_deferred("_run")


func _wait_frames(n: int) -> void:
	for _i in range(n):
		await process_frame


func _save(filename: String) -> void:
	await RenderingServer.frame_post_draw
	var img: Image = root.get_texture().get_image()
	var path := OUT_DIR.path_join(filename)
	var err := img.save_png(path)
	print("SAVED ", path, " ", img.get_width(), "x", img.get_height(), " err=", err)


func _pick_camera(pos: Vector3, target: Vector3, fov: float = 62.0) -> void:
	_cam.global_position = pos
	_cam.look_at(target, Vector3.UP)
	_cam.fov = fov
	_cam.make_current()


func _run() -> void:
	DirAccess.make_dir_recursive_absolute(OUT_DIR)
	var packed := load("res://demo/Demo.tscn") as PackedScene
	if packed == null:
		printerr("RENDER_CHECK_FAIL: Demo.tscn did not load")
		quit(1)
		return
	_demo = packed.instantiate()
	root.add_child(_demo)
	Input.set_mouse_mode(Input.MOUSE_MODE_VISIBLE)

	var player: Node = _demo.get_node_or_null("Player")
	if player:
		player.set("gravity_enabled", false)
		player.set_physics_process(false)
	var ui: CanvasItem = _demo.get_node_or_null("UI")
	if ui:
		ui.visible = false
	var panel: Node = _demo.find_child("GraphicsPanel", true, false)
	if panel is CanvasLayer:
		(panel as CanvasLayer).visible = true

	_terrain = _demo.get_node_or_null("Terrain3D") as Terrain3D
	_light = _demo.find_child("DirectionalLight3D", true, false) as DirectionalLight3D

	# Let the terrain, procedural materials and foliage settle.
	await _wait_frames(150)

	_cam = Camera3D.new()
	_cam.fov = 62.0
	_cam.far = 12000.0
	_demo.add_child(_cam)

	# 1. Ground level hero shot: smooth foreground hills, PBR materials, foliage.
	var spawn := Vector3(223.0, 0.0, -1833.0)
	if _terrain and _terrain.data:
		var h: float = _terrain.data.get_height(spawn)
		if not is_nan(h):
			spawn.y = h
	if player:
		player.global_position = spawn
	var hero_pos := spawn + Vector3(0.0, 9.0, 0.0)
	_pick_camera(hero_pos, spawn + Vector3(45.0, 2.0, -35.0), 68.0)
	await _wait_frames(45)
	await _save("01_hero.png")

	# 2. Elevated vista: atmospheric depth, shadow cascades, distant ridges.
	var vista_pos := Vector3(140.0, 210.0, -1620.0)
	var look_target := Vector3(520.0, 20.0, -2120.0)
	if _terrain and _terrain.data:
		var h2: float = _terrain.data.get_height(Vector3(vista_pos.x, 0.0, vista_pos.z))
		if not is_nan(h2):
			vista_pos.y = maxf(vista_pos.y, h2 + 95.0)
	_pick_camera(vista_pos, look_target, 65.0)
	await _wait_frames(35)
	await _save("02_vista.png")

	# 3. Same vista with triplanar disabled: cliffs stretch, which proves the
	#    projection toggle is wired to the material shader.
	var mat: Terrain3DMaterial = _terrain.get_material() if _terrain else null
	if mat:
		mat.projection_enabled = false
		await _wait_frames(20)
		await _save("03_vista_no_triplanar.png")
		mat.projection_enabled = true
		await _wait_frames(20)

	# 4. Wireframe: clipmap density and crack-free LOD boundaries.
	root.debug_draw = Viewport.DEBUG_DRAW_WIREFRAME
	await _wait_frames(15)
	await _save("04_wireframe.png")
	root.debug_draw = Viewport.DEBUG_DRAW_DISABLED

	# 5. Low sun over the same undulating hills: smooth normal roll-off, long
	#    shadow cascades and no triangle faceting on the lit slopes.
	var sun_spot := spawn + Vector3(0.0, 4.0, 0.0)
	if _terrain and _terrain.data:
		var spot_h: float = _terrain.data.get_height(sun_spot)
		if not is_nan(spot_h):
			sun_spot.y = spot_h + 4.0
	if _light:
		_light.rotation_degrees = Vector3(-9.0, -38.0, 0.0)
	_pick_camera(sun_spot, sun_spot + Vector3(70.0, -6.0, -55.0), 62.0)
	await _wait_frames(30)
	await _save("05_hills_lowsun.png")

	# 6. Same view with the central-difference heightmap normals off, to compare
	#    the low-sun roll-off against the interpolated per-index normals.
	if mat:
		mat.set_shader_param(&"smooth_height_normals", false)
		await _wait_frames(20)
		await _save("06_hills_lowsun_flat_normals.png")
		mat.set_shader_param(&"smooth_height_normals", true)
		await _wait_frames(15)

	# 7. CodeGeneratedDemo has no authored texture files, so the procedural PBR
	#    library is its only material source. This proves the offline fallback.
	var code_packed := load("res://demo/CodeGeneratedDemo.tscn") as PackedScene
	var code_scene: Node = code_packed.instantiate()
	root.add_child(code_scene)
	var code_ui := code_scene.get_node_or_null("UI") as CanvasItem
	if code_ui:
		code_ui.visible = false
	var code_terrain: Terrain3D = null
	for _i in range(240):
		code_terrain = code_scene.get("terrain") as Terrain3D
		if code_terrain != null:
			break
		await process_frame
	var code_cam := Camera3D.new()
	code_cam.fov = 65.0
	code_cam.far = 8000.0
	code_scene.add_child(code_cam)
	var cg_pos := Vector3(-40.0, 65.0, 55.0)
	if code_terrain != null and code_terrain.data != null:
		var ch: float = code_terrain.data.get_height(Vector3(cg_pos.x, 0.0, cg_pos.z))
		if not is_nan(ch):
			cg_pos.y = ch + 24.0
	code_cam.global_position = cg_pos
	code_cam.look_at(Vector3(10.0, cg_pos.y - 18.0, -25.0), Vector3.UP)
	code_cam.make_current()
	await _wait_frames(45)
	await _save("07_codegen_procedural.png")
	if code_terrain != null and code_terrain.get_assets() != null:
		print("RENDER_CHECK_PROCEDURAL textures=", code_terrain.get_assets().get_texture_count(),
			" meshes=", code_terrain.get_assets().get_mesh_count())
	# Stop the runtime navigation bake before freeing the scene so its async
	# callback does not fire on a freed object.
	var baker := code_scene.get_node_or_null("RuntimeNavigationBaker")
	if baker:
		baker.set("enabled", false)
	await _wait_frames(30)
	code_scene.queue_free()
	await _wait_frames(10)

	# 6. Frame pacing sample at the vista.
	_pick_camera(vista_pos, look_target, 65.0)
	await _wait_frames(20)
	var t0: int = Time.get_ticks_usec()
	var frames := 90
	await _wait_frames(frames)
	var dt := float(Time.get_ticks_usec() - t0) / float(frames) / 1000.0

	var foliage: Node = _demo.get_node_or_null("FoliageScatter")
	var counts := {}
	if foliage and foliage.has_method("get_stats"):
		counts = foliage.call("get_stats")
	if _terrain:
		var metrics: Dictionary = _terrain.get_telemetry_metrics()
		print("RENDER_CHECK_TELEMETRY draws=", metrics.get("draw_calls_total", -1),
			" culled=", metrics.get("draw_calls_culled", -1),
			" lods=", metrics.get("active_lods", -1),
			" chunks=", metrics.get("active_chunks", -1),
			" regions=", metrics.get("resident_regions", -1))
	print("RENDER_CHECK_FOLIAGE ", counts)
	print("RENDER_CHECK_PACING avg_frame_ms=%.2f fps=%.1f" % [dt, 1000.0 / maxf(dt, 0.001)])
	print("RENDER_CHECK_DONE spawn=%s sun=%s" % [spawn, sun_spot])
	quit(0)
