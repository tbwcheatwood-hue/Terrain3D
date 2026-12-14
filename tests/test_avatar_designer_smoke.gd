extends SceneTree

const AvatarCfgScript = preload("res://demo/avatar/AvatarConfig.gd")
const PlayerScene = preload("res://demo/components/Player.tscn")


func _init() -> void:
	call_deferred("_run")


func _check(p_cond: bool, p_msg: String) -> void:
	if not p_cond:
		printerr("FAIL: ", p_msg)
		quit(1)


func _step(p_frames: int = 8) -> void:
	for _i in range(p_frames):
		await physics_frame
		await process_frame


func _run() -> void:
	var backup_active := ""
	var had_active := FileAccess.file_exists(AvatarCfgScript.ACTIVE_AVATAR_FILE)
	if had_active:
		backup_active = FileAccess.get_file_as_string(AvatarCfgScript.ACTIVE_AVATAR_FILE)

	var demo := (load("res://demo/Demo.tscn") as PackedScene).instantiate()
	root.add_child(demo)
	await _step(6)

	var player := demo.get_node_or_null("Player")
	var terrain := demo.get_node_or_null("Terrain3D") as Terrain3D
	var ui := demo.get_node_or_null("UI")
	_check(player != null and terrain != null and ui != null, "Demo.tscn core nodes missing")
	_check(player.get_node_or_null("Body") == null, "Cylinder placeholder Body must not exist")

	var rig := player.get_node_or_null("AvatarRig") as AvatarRig
	_check(rig != null and rig.get_skeleton() != null, "AvatarRig missing")

	var designer := ui.get("designer_ui") as AvatarDesignerUI
	_check(designer != null, "AvatarDesignerUI not attached to UI")
	_check(not designer.is_designer_open(), "Designer should start closed")

	# 1. Open designer via F5 key event (and verify Tab toggle also closes/opens)
	var f5_ev := InputEventKey.new()
	f5_ev.keycode = KEY_F5
	f5_ev.pressed = true
	ui.call("_input", f5_ev)
	_check(designer.is_designer_open(), "F5 key should open AvatarDesignerUI")
	ui.call("_input", f5_ev)
	_check(not designer.is_designer_open(), "Second F5 press should close AvatarDesignerUI")

	var tab_ev := InputEventKey.new()
	tab_ev.keycode = KEY_TAB
	tab_ev.pressed = true
	ui.call("_input", tab_ev)
	_check(designer.is_designer_open(), "Tab key should open AvatarDesignerUI")
	_check(bool(player.get("input_locked")), "Player input must be locked while designer is open")
	_check(designer.get_tab_count() == 7, "Expected 7 tabs in AvatarDesignerUI, got %d" % designer.get_tab_count())

	# 2. Switch all 7 tabs & all 4 turntable poses
	for t_i in range(7):
		designer.select_tab(t_i)
		await process_frame
	for pose in ["stand", "walk", "hover", "fly_boost", "stand"]:
		designer.select_pose(pose)
		await _step(3)

	# 3. Modify morphs, wardrobe slots, PBR materials/patterns, Flight FX & save named preset
	var custom_cfg := designer.get_config()
	custom_cfg.avatar_name = "SmokeHero"
	custom_cfg.body["height"] = 2.04
	custom_cfg.body["muscle_mass"] = 0.85
	custom_cfg.face["jaw_width"] = 0.80
	custom_cfg.slots["top"]["mesh_id"] = "chest_armor"
	custom_cfg.slots["back"]["mesh_id"] = "aero_wings"
	custom_cfg.materials["primary"]["pattern"] = "carbon"
	custom_cfg.materials["primary"]["color"] = "#1c64f2"
	custom_cfg.flight_fx["thruster_style"] = "wings"
	custom_cfg.flight_fx["thruster_color"] = "#00e5ff"
	designer.apply_and_sync(true)

	var test_preset_path := "res://avatars/_smoke_hero_tmp.json"
	_check(custom_cfg.save_to_file(test_preset_path) == OK, "Failed saving named test preset")
	var reload_cfg := AvatarCfgScript.new()
	_check(reload_cfg.load_from_file(test_preset_path) == OK, "Failed reloading named test preset")
	_check(reload_cfg.avatar_name == "SmokeHero" and absf(float(reload_cfg.body["height"]) - 2.04) < 0.01, "Preset values mismatch")
	DirAccess.remove_absolute(ProjectSettings.globalize_path(test_preset_path))

	# Verify live player rig & collision capsule updated from designer
	_check(rig.config.avatar_name == "SmokeHero", "Player AvatarRig did not sync name from Designer")
	var cap := (player.get_node("CollisionShapeBody") as CollisionShape3D).shape as CapsuleShape3D
	_check(absf(cap.height - 2.04) < 0.02, "Collision capsule height did not update to 2.04")

	# 4. Close designer, test HUD inspector label & restart persistence on fresh Player
	designer.close_designer()
	_check(not designer.is_designer_open(), "Designer failed to close")
	_check(not bool(player.get("input_locked")), "Player input remained locked after closing designer")
	await _step(4)

	var lbl_text: String = (ui.get_node("%Label") as Label).text
	_check(lbl_text.contains("Avatar: SmokeHero"), "HUD inspector missing Avatar name")
	_check(lbl_text.contains("State:"), "HUD inspector missing movement state")
	_check(lbl_text.contains("Speed:") and lbl_text.contains("Alt:") and lbl_text.contains("Grounded:"), "HUD inspector missing telemetry fields")

	# Simulate restart: instantiate a fresh Player node reading _active_avatar.json
	var fresh_player := PlayerScene.instantiate()
	root.add_child(fresh_player)
	await process_frame
	var fresh_rig := fresh_player.get_node("AvatarRig") as AvatarRig
	_check(fresh_rig.config.avatar_name == "SmokeHero", "Active avatar did not persist across restart")
	_check(fresh_rig.config.slots["back"]["mesh_id"] == "aero_wings", "Slot selection did not persist across restart")
	fresh_player.queue_free()

	# 5. Live flight + boost + terrain landing smoke on Demo player
	var ppos: Vector3 = player.global_position
	var th := terrain.data.get_height(ppos)
	if is_finite(th):
		player.global_position = Vector3(ppos.x, th + 0.05, ppos.z)
	player.velocity = Vector3.ZERO
	await _step(6)
	player.call("set_test_inputs", {"forward": true})
	await _step(8)
	_check(str(player.call("get_movement_state_name")) == "WALK", "Expected WALK state")

	player.call("set_flight_mode", true)
	player.call("set_test_inputs", {"forward": true, "sprint": true, "ascend": true})
	await _step(18)
	_check(bool(player.call("is_flying")) and float(player.call("get_altitude")) > 1.5, "Expected ascending flight over terrain")

	player.call("set_flight_mode", false)
	player.call("set_test_inputs", {})
	for _land_i in range(240):
		await _step(1)
		if bool(player.call("is_grounded_state")):
			break
	_check(bool(player.call("is_grounded_state")), "Expected clean terrain landing (alt=%.2f)" % float(player.call("get_altitude")))

	# Restore original active avatar file state
	var abs_active := ProjectSettings.globalize_path(AvatarCfgScript.ACTIVE_AVATAR_FILE)
	if had_active:
		var f := FileAccess.open(abs_active, FileAccess.WRITE)
		if f:
			f.store_string(backup_active)
			f.close()
	else:
		DirAccess.remove_absolute(abs_active)

	var tab_cnt := designer.get_tab_count()
	demo.queue_free()
	await process_frame

	print("AVATAR_DESIGNER_SMOKE_PASS tabs=%d presets=%d" % [tab_cnt, AvatarCfgScript.list_presets().size()])
	quit(0)
