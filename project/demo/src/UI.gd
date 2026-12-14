extends Control


var player: Node
var visible_mode: int = 1


func _init() -> void:
	RenderingServer.set_debug_generate_wireframes(true)


func _process(_p_delta: float) -> void:
	$Label.text = "FPS: %d\n" % Engine.get_frames_per_second()
	var terrain := get_parent().find_child("Terrain3D")
	if terrain and terrain.has_method("get_telemetry_metrics"):
		var m: Dictionary = terrain.get_telemetry_metrics()
		var vram_mb: float = float(m.get("vram_bytes_est", 0)) / (1024.0 * 1024.0)
		var ram_mb: float = float(m.get("ram_bytes_est", 0)) / (1024.0 * 1024.0)
		$Label.text += "Tick: %.2f ms | Draws: %d (Culled: %d)\n" % [
			float(m.get("frame_time_ema_ms", 0.0)),
			int(m.get("draw_calls_total", 0)),
			int(m.get("draw_calls_culled", 0)),
		]
		$Label.text += "LODs: %d | Chunks: %d | Regions: %d\n" % [
			int(m.get("active_lods", 0)),
			int(m.get("active_chunks", 0)),
			int(m.get("resident_regions", 0)),
		]
		$Label.text += "RAM: %.1f MB | VRAM: %.1f MB | Col: %d us\n" % [
			ram_mb,
			vram_mb,
			int(m.get("collision_rebuild_us_last", 0)),
		]
	if(visible_mode == 1):
		$Label.text += "Move Speed: %.1f\n" % player.MOVE_SPEED if player else ""
		$Label.text += "Position: %.1v\n" % player.global_position if player else ""
		$Label.text += """
			Player
			Move: WASDEQ,Space,Mouse
			Move speed: Wheel,+/-,Shift
			Camera View: V
			Gravity toggle: G
			Collision toggle: C

			Window
			Quit: F8
			UI toggle: F9
			Render mode: F10
			Full screen: F11
			Mouse toggle: Escape / F12
			"""


func _unhandled_key_input(p_event: InputEvent) -> void:
	if p_event is InputEventKey and p_event.pressed:
		match p_event.keycode:
			KEY_F8:
				get_tree().quit()
			KEY_F9:
				visible_mode = (visible_mode + 1 ) % 3
				$Label/Panel.visible = (visible_mode == 1)
				visible = visible_mode > 0
			KEY_F10:
				var vp = get_viewport()
				vp.debug_draw = (vp.debug_draw + 1 ) % 6
				get_viewport().set_input_as_handled()
			KEY_F11:
				toggle_fullscreen()
				get_viewport().set_input_as_handled()
			KEY_ESCAPE, KEY_F12:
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
