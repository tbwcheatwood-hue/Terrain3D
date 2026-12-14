extends Control

const AvatarDesignerUIScript = preload("res://demo/avatar/AvatarDesignerUI.gd")

var player: Node:
	set(p_val):
		player = p_val
		if designer_ui != null:
			designer_ui.bind_player(player)

var visible_mode: int = 1
var designer_ui: AvatarDesignerUI = null


func _init() -> void:
	RenderingServer.set_debug_generate_wireframes(true)


func _ready() -> void:
	if has_node("DesignerButton"):
		var btn := $DesignerButton as Button
		var sb := StyleBoxFlat.new()
		sb.bg_color = Color(0.10, 0.14, 0.20, 0.90)
		sb.border_color = Color(0.28, 0.62, 0.88, 0.85)
		sb.set_border_width_all(1)
		sb.set_corner_radius_all(6)
		sb.set_content_margin_all(8)
		btn.add_theme_stylebox_override("normal", sb)
		btn.pressed.connect(toggle_avatar_designer)

	designer_ui = AvatarDesignerUIScript.new()
	add_child(designer_ui)
	designer_ui.closed.connect(func() -> void:
		if has_node("DesignerButton"):
			($DesignerButton as Button).visible = true
	)
	if player != null:
		designer_ui.bind_player(player)


func toggle_avatar_designer() -> void:
	if designer_ui == null:
		return
	designer_ui.toggle_designer()
	if has_node("DesignerButton"):
		($DesignerButton as Button).visible = not designer_ui.is_designer_open()


func _format_movement_state(p_raw: String) -> String:
	match p_raw:
		"IDLE":
			return "WALKING (IDLE)"
		"WALK":
			return "WALKING"
		"SPRINT":
			return "WALKING (SPRINT)"
		"CROUCH":
			return "WALKING (CROUCH)"
		"JUMP_START":
			return "JUMPING"
		"FALL":
			return "FALLING"
		"LAND":
			return "LANDING"
		"FLY_HOVER":
			return "HOVERING"
		"FLY_FORWARD":
			return "FLYING"
		"FLY_BOOST":
			return "FLYING (BOOST)"
	return p_raw


func _process(_p_delta: float) -> void:
	var txt := "FPS: %d\n" % Engine.get_frames_per_second()
	var terrain := get_parent().find_child("Terrain3D")
	if terrain and terrain.has_method("get_telemetry_metrics"):
		var m: Dictionary = terrain.get_telemetry_metrics()
		var vram_mb: float = float(m.get("vram_bytes_est", 0)) / (1024.0 * 1024.0)
		var ram_mb: float = float(m.get("ram_bytes_est", 0)) / (1024.0 * 1024.0)
		txt += "Tick: %.2f ms | Draws: %d (Culled: %d)\n" % [
			float(m.get("frame_time_ema_ms", 0.0)),
			int(m.get("draw_calls_total", 0)),
			int(m.get("draw_calls_culled", 0)),
		]
		txt += "LODs: %d | Chunks: %d | Regions: %d\n" % [
			int(m.get("active_lods", 0)),
			int(m.get("active_chunks", 0)),
			int(m.get("resident_regions", 0)),
		]
		txt += "RAM: %.1f MB | VRAM: %.1f MB | Col: %d us\n" % [
			ram_mb,
			vram_mb,
			int(m.get("collision_rebuild_us_last", 0)),
		]

	if visible_mode == 1:
		if player != null:
			var av_name := "Avatar"
			var rig := player.get_node_or_null("AvatarRig")
			if rig != null and rig.get("config") != null:
				av_name = str(rig.config.avatar_name)
			var raw_state: String = str(player.call("get_movement_state_name")) if player.has_method("get_movement_state_name") else "IDLE"
			var spd: float = float(player.call("get_speed")) if player.has_method("get_speed") else 0.0
			var alt: float = float(player.call("get_altitude")) if player.has_method("get_altitude") else 0.0
			var grounded: bool = bool(player.call("is_grounded_state")) if player.has_method("is_grounded_state") else true
			var cam_mgr := player.get_node_or_null("CameraManager")
			var cam_mode: String = str(cam_mgr.call("get_camera_mode_name")) if (cam_mgr and cam_mgr.has_method("get_camera_mode_name")) else "THIRD_PERSON"
			txt += "\nAvatar: %s\n" % av_name
			txt += "State: %s\n" % _format_movement_state(raw_state)
			txt += "Speed: %.1f m/s | Alt: %.1f m\n" % [spd, alt]
			txt += "Grounded: %s | Cam: %s\n" % ["Yes" if grounded else "No", cam_mode]
			txt += "Fly Base Speed: %.1f | Pos: %.1v\n" % [float(player.MOVE_SPEED), player.global_position]
		txt += "\nControls\n"
		txt += "  Move: WASD | Sprint/Boost: Shift\n"
		txt += "  Jump / 2x Flight: Space | Flight: F\n"
		txt += "  Crouch / Descend: Ctrl or C\n"
		txt += "  Camera Mode: V | Zoom: Wheel\n"
		txt += "  Avatar Designer: F5 (or Tab/U)\n"
		txt += "\nWindow\n"
		txt += "  Quit: F8 | UI: F9 | Wire: F10\n"
		txt += "  Fullscreen: F11 | Mouse: Esc / F12\n"

	$Label.text = txt
	if has_node("Label/Panel"):
		$Label/Panel.visible = (visible_mode == 1)
		$Label/Panel.size.y = maxf(220.0, $Label.get_minimum_size().y + 12.0)


func _input(p_event: InputEvent) -> void:
	if p_event is InputEventKey and p_event.pressed and not p_event.echo:
		if p_event.keycode == KEY_F5 or p_event.keycode == KEY_TAB or p_event.keycode == KEY_U:
			# Allow typing 'u' inside LineEdit when renaming avatar
			var focus_owner := get_viewport().gui_get_focus_owner()
			if p_event.keycode == KEY_U and focus_owner is LineEdit:
				return
			toggle_avatar_designer()
			get_viewport().set_input_as_handled()
			return
		elif p_event.keycode == KEY_ESCAPE and designer_ui != null and designer_ui.is_designer_open():
			toggle_avatar_designer()
			get_viewport().set_input_as_handled()
			return


func _unhandled_key_input(p_event: InputEvent) -> void:
	if p_event is InputEventKey and p_event.pressed and not p_event.echo:
		match p_event.keycode:
			KEY_F8:
				get_tree().quit()
			KEY_F9:
				visible_mode = (visible_mode + 1) % 3
				visible = visible_mode > 0
			KEY_F10:
				var vp := get_viewport()
				vp.debug_draw = (vp.debug_draw + 1) % 6
				get_viewport().set_input_as_handled()
			KEY_F11:
				toggle_fullscreen()
				get_viewport().set_input_as_handled()
			KEY_ESCAPE, KEY_F12:
				if DisplayServer.get_name() != "headless":
					if Input.get_mouse_mode() == Input.MOUSE_MODE_VISIBLE:
						Input.set_mouse_mode(Input.MOUSE_MODE_CAPTURED)
					else:
						Input.set_mouse_mode(Input.MOUSE_MODE_VISIBLE)
				get_viewport().set_input_as_handled()


func toggle_fullscreen() -> void:
	if DisplayServer.window_get_mode() == DisplayServer.WINDOW_MODE_EXCLUSIVE_FULLSCREEN or \
		DisplayServer.window_get_mode() == DisplayServer.WINDOW_MODE_FULLSCREEN:
		DisplayServer.window_set_mode(DisplayServer.WINDOW_MODE_WINDOWED)
		DisplayServer.window_set_size(Vector2(1280, 720))
	else:
		DisplayServer.window_set_mode(DisplayServer.WINDOW_MODE_EXCLUSIVE_FULLSCREEN)
