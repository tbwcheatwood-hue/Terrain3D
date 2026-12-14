extends SceneTree

const GraphicsSettingsScript = preload("res://demo/src/GraphicsSettings.gd")
const GraphicsPanelScript = preload("res://demo/src/GraphicsPanel.gd")

var _failures: int = 0
var _checks: int = 0


## Counts F9 keys that reach unhandled input, i.e. that no earlier _input
## handler (the graphics panel) swallowed.
class UnhandledKeyProbe:
	extends Node
	var f9_count: int = 0

	func _unhandled_key_input(p_event: InputEvent) -> void:
		if p_event is InputEventKey and p_event.pressed and not p_event.echo and p_event.keycode == KEY_F9:
			f9_count += 1


func _init() -> void:
	call_deferred("_run")


func _check(p_cond: bool, p_msg: String) -> void:
	_checks += 1
	if not p_cond:
		_failures += 1
		printerr("FAIL: ", p_msg)


func _run() -> void:
	var world := Node3D.new()
	world.name = "World"
	root.add_child(world)

	var light := DirectionalLight3D.new()
	light.name = "Sun"
	world.add_child(light)

	var world_env := WorldEnvironment.new()
	world_env.name = "WorldEnvironment"
	world_env.environment = Environment.new()
	world.add_child(world_env)

	var terrain := Terrain3D.new()
	terrain.name = "Terrain3D"
	world.add_child(terrain)

	var cam := Camera3D.new()
	cam.name = "Camera3D"
	world.add_child(cam)
	cam.make_current()

	var env: Environment = world_env.environment
	var gs = GraphicsSettingsScript.new()
	gs.name = "GraphicsSettings"
	world.add_child(gs)
	gs.configure(light, world_env, terrain, root)
	await process_frame

	# --- Presets: every preset must differ in shadow cascades, SSAO and AA.
	gs.apply_preset(GraphicsSettingsScript.Preset.LOW)
	await process_frame
	_check(gs.get_preset() == GraphicsSettingsScript.Preset.LOW, "apply_preset(LOW) did not stick")
	_check(not env.ssao_enabled, "LOW must disable SSAO")
	_check(light.shadow_enabled, "LOW must keep sun shadows on by default")
	_check(light.directional_shadow_mode == DirectionalLight3D.SHADOW_ORTHOGONAL,
		"LOW must use a single shadow map, got %d" % light.directional_shadow_mode)
	_check(not light.directional_shadow_blend_splits, "LOW must disable split blending")
	_check(root.msaa_3d == Viewport.MSAA_DISABLED, "LOW must disable MSAA")
	_check(root.screen_space_aa == Viewport.SCREEN_SPACE_AA_DISABLED, "LOW must disable FXAA")
	_check(env.fog_enabled, "LOW must keep cheap fog on")
	_check(gs.get_state()["mesh_size"] == 64, "LOW must request low mesh detail")

	gs.apply_preset(GraphicsSettingsScript.Preset.MEDIUM)
	await process_frame
	_check(env.ssao_enabled, "MEDIUM must enable SSAO")
	_check(light.directional_shadow_mode == DirectionalLight3D.SHADOW_PARALLEL_2_SPLITS,
		"MEDIUM must use 2 shadow splits, got %d" % light.directional_shadow_mode)
	_check(root.msaa_3d == Viewport.MSAA_2X, "MEDIUM must enable 2x MSAA")
	_check(gs.get_state()["mesh_size"] == 96, "MEDIUM must request 96m mesh blocks")

	gs.apply_preset(GraphicsSettingsScript.Preset.HIGH)
	await process_frame
	_check(light.directional_shadow_mode == DirectionalLight3D.SHADOW_PARALLEL_4_SPLITS,
		"HIGH must use 4 shadow splits, got %d" % light.directional_shadow_mode)
	_check(light.directional_shadow_blend_splits, "HIGH must blend shadow splits")

	gs.apply_preset(GraphicsSettingsScript.Preset.ULTRA)
	await process_frame
	var split_1 := light.directional_shadow_split_1
	var split_2 := light.directional_shadow_split_2
	var split_3 := light.directional_shadow_split_3
	_check(env.ssao_enabled, "ULTRA must enable SSAO")
	_check(env.ssao_intensity >= 2.0, "ULTRA SSAO intensity must be strong, got %s" % env.ssao_intensity)
	_check(env.ssao_radius >= 2.0, "ULTRA SSAO radius must be wide, got %s" % env.ssao_radius)
	_check(split_1 > 0.0 and split_1 < split_2 and split_2 < split_3 and split_3 < 1.0,
		"ULTRA cascades must increase: %s %s %s" % [split_1, split_2, split_3])
	_check(light.light_angular_distance >= 1.0, "ULTRA must use a soft sun penumbra")
	_check(light.directional_shadow_max_distance >= 1024.0 - 0.01,
		"ULTRA shadow distance must reach 1024m, got %s" % light.directional_shadow_max_distance)
	_check(env.fog_enabled, "ULTRA must enable fog")
	_check(env.fog_mode == Environment.FOG_MODE_DEPTH, "ULTRA fog must be depth based")
	_check(env.fog_height_density > 0.0, "ULTRA must add height fog")
	_check(env.fog_aerial_perspective > 0.5, "ULTRA must use aerial perspective")
	_check(root.msaa_3d == Viewport.MSAA_2X, "ULTRA must enable 2x MSAA")
	_check(root.screen_space_aa == Viewport.SCREEN_SPACE_AA_FXAA, "ULTRA must enable FXAA")
	_check(env.tonemap_mode == Environment.TONE_MAPPER_ACES, "ULTRA must use ACES tone mapping")
	_check(env.tonemap_exposure > 0.0, "ACES exposure must stay non-zero")
	_check(gs.get_state()["mesh_size"] == 128, "ULTRA must request 128m mesh blocks")

	var state: Dictionary = gs.get_state()
	for key in ["preset", "preset_name", "shadows", "ssao", "fog", "triplanar", "aa",
			"ssao_enabled", "shadow_splits", "shadow_mode", "fog_enabled", "msaa", "taa",
			"mesh_size", "triplanar_enabled", "tonemap_mode", "applied"]:
		_check(state.has(key), "get_state() missing key: %s" % key)
	_check(bool(state["applied"]), "get_state() must report applied=true")
	_check(int(state["shadow_splits"]) == 4, "ULTRA state must report 4 cascades")
	_check(bool(state["triplanar_enabled"]), "ULTRA state must report triplanar on")

	# --- Independent toggles override the preset without changing it.
	gs.set_shadows(false)
	_check(not light.shadow_enabled, "Shadows toggle off did not disable the sun shadow")
	_check(gs.get_preset() == GraphicsSettingsScript.Preset.ULTRA, "Toggle must not change the preset")
	gs.set_shadows(true)
	_check(light.shadow_enabled, "Shadows toggle on did not re-enable the sun shadow")

	gs.set_ssao(false)
	_check(not env.ssao_enabled, "SSAO toggle off did not disable SSAO")
	gs.set_ssao(true)
	_check(env.ssao_enabled, "SSAO toggle on did not re-enable SSAO")

	gs.set_fog(false)
	_check(not env.fog_enabled, "Fog toggle off did not disable fog")
	gs.set_fog(true)
	_check(env.fog_enabled, "Fog toggle on did not re-enable fog")

	gs.set_aa(false)
	_check(root.msaa_3d == Viewport.MSAA_DISABLED, "AA toggle off did not disable MSAA")
	_check(root.screen_space_aa == Viewport.SCREEN_SPACE_AA_DISABLED, "AA toggle off did not disable FXAA")
	_check(not bool(gs.get_state()["taa"]), "AA toggle off must report TAA disabled")
	gs.set_aa(true)
	_check(root.screen_space_aa == Viewport.SCREEN_SPACE_AA_FXAA, "AA toggle on did not re-enable FXAA")

	var terrain_material: Terrain3DMaterial = terrain.material
	_check(terrain_material != null, "Terrain3D material missing")
	gs.set_triplanar(false)
	_check(not terrain_material.projection_enabled, "Triplanar toggle off did not disable projection")
	gs.set_triplanar(true)
	_check(terrain_material.projection_enabled, "Triplanar toggle on did not enable projection")

	# --- Panel builds its UI, drives the settings and hides on F9.
	var panel = GraphicsPanelScript.new()
	panel.name = "GraphicsPanel"
	world.add_child(panel)
	panel.configure(gs)
	await process_frame

	_check(panel.panel != null, "GraphicsPanel did not build its PanelContainer")
	_check(panel.preset_option != null and panel.preset_option.item_count == GraphicsSettingsScript.PRESET_NAMES.size(),
		"Preset OptionButton must list all %d presets" % GraphicsSettingsScript.PRESET_NAMES.size())
	for check_node in [panel.shadows_check, panel.ssao_check, panel.fog_check, panel.triplanar_check, panel.aa_check]:
		_check(check_node != null, "GraphicsPanel missing a quality checkbox")
	_check(panel.fps_label != null, "GraphicsPanel missing the FPS label")

	panel.preset_option.selected = 0
	panel.preset_option.item_selected.emit(0)
	await process_frame
	_check(gs.get_preset() == GraphicsSettingsScript.Preset.LOW, "Panel preset selection did not reach the settings")
	_check(panel.preset_option.selected == 0, "Panel preset option did not sync")

	panel.ssao_check.button_pressed = false
	await process_frame
	_check(not gs.get_toggle("ssao"), "Panel SSAO checkbox did not reach the settings")
	_check(not env.ssao_enabled, "Panel SSAO checkbox did not disable SSAO")
	panel.ssao_check.button_pressed = true
	await process_frame
	_check(gs.get_toggle("ssao"), "Panel SSAO checkbox did not re-enable SSAO")

	panel._process(0.016)
	_check(panel.fps_label.text.begins_with("FPS:"), "Panel FPS label not updated: %s" % panel.fps_label.text)

	# F6 toggles the panel. F9 belongs to the demo UI overlay, so the panel must
	# leave it unhandled instead of swallowing it.
	var key_probe := UnhandledKeyProbe.new()
	key_probe.name = "UnhandledKeyProbe"
	root.add_child(key_probe)
	var f9 := InputEventKey.new()
	f9.keycode = KEY_F9
	f9.pressed = true
	root.push_input(f9)
	await process_frame
	_check(key_probe.f9_count == 1, "Graphics panel swallowed F9, which the demo UI overlay uses")

	var visible_before: bool = panel.panel.visible
	var f6 := InputEventKey.new()
	f6.keycode = KEY_F6
	f6.pressed = true
	root.push_input(f6)
	await process_frame
	_check(panel.panel.visible != visible_before, "F6 did not toggle the graphics panel")
	root.push_input(f6)
	await process_frame
	_check(panel.panel.visible == visible_before, "Second F6 did not restore the panel")
	_check(key_probe.f9_count == 1, "Toggling the panel must not emit an F9 press")
	key_probe.queue_free()

	panel._on_collapse_pressed()
	_check(not panel.body.visible, "Collapse button did not hide the panel body")
	panel._on_collapse_pressed()
	_check(panel.body.visible, "Collapse button did not restore the panel body")

	# --- Node auto-discovery without configure().
	var auto_gs = GraphicsSettingsScript.new()
	auto_gs.name = "AutoGraphicsSettings"
	world.add_child(auto_gs)
	await process_frame
	_check(auto_gs.get_state()["applied"], "GraphicsSettings did not auto-discover demo nodes")

	world.queue_free()
	await process_frame

	if _failures > 0:
		printerr("GRAPHICS_QUALITY_FAIL failures=", _failures, " checks=", _checks)
		quit(1)
		return

	print("GRAPHICS_QUALITY_PASS presets=4 toggles=5 checks=", _checks)
	quit(0)
