extends SceneTree

func _init() -> void:
	call_deferred("_run")


func _check(p_cond: bool, p_msg: String) -> void:
	if not p_cond:
		printerr("FAIL: ", p_msg)
		quit(1)


func _step(p_frames: int = 10) -> void:
	for _i in range(p_frames):
		await physics_frame
		await process_frame


func _send_key(p_node: Node, p_keycode: Key) -> void:
	var ev := InputEventKey.new()
	ev.keycode = p_keycode
	ev.pressed = true
	ev.echo = false
	p_node.call("_input", ev)


func _run() -> void:
	var demo_packed := load("res://demo/Demo.tscn") as PackedScene
	_check(demo_packed != null, "Failed to load Demo.tscn")
	var demo := demo_packed.instantiate()
	root.add_child(demo)

	var player := demo.get_node_or_null("Player")
	_check(player != null, "Player missing in Demo.tscn")
	var terrain := demo.get_node_or_null("Terrain3D") as Terrain3D
	_check(terrain != null, "Terrain3D missing in Demo.tscn")
	var cam_mgr := player.get_node_or_null("CameraManager")
	var cam := player.get_node_or_null("CameraManager/Arm/Camera3D") as Camera3D
	_check(cam_mgr != null and cam != null, "CameraManager/Camera3D missing")

	await _step(12)

	# Place player safely above terrain surface and settle onto ground
	var ppos: Vector3 = player.global_position
	var th := terrain.data.get_height(ppos)
	if is_finite(th):
		player.global_position = Vector3(ppos.x, th + 0.05, ppos.z)
	player.velocity = Vector3.ZERO
	await _step(8)
	_check(bool(player.call("is_grounded_state")), "Player failed to settle grounded on terrain")

	# 1. Walk, Sprint, Crouch
	player.call("set_test_inputs", {"forward": true})
	await _step(12)
	_check(str(player.call("get_movement_state_name")) == "WALK", "Expected WALK state, got %s" % str(player.call("get_movement_state_name")))

	player.call("set_test_inputs", {"forward": true, "sprint": true})
	await _step(15)
	_check(str(player.call("get_movement_state_name")) == "SPRINT", "Expected SPRINT state")
	_check(float(player.call("get_speed")) > 10.0, "Expected sprint speed > 10 m/s")

	var cap_stand := (player.get_node("CollisionShapeBody") as CollisionShape3D).shape as CapsuleShape3D
	var stand_h := cap_stand.height
	player.call("set_test_inputs", {"forward": true, "crouch": true})
	await _step(15)
	_check(str(player.call("get_movement_state_name")) == "CROUCH", "Expected CROUCH state")
	_check(cap_stand.height < stand_h * 0.80, "Capsule did not crouch-shrink (%.2f vs %.2f)" % [cap_stand.height, stand_h])

	# 2. Jump
	player.call("set_test_inputs", {"jump": true})
	await _step(4)
	_check(not bool(player.call("is_grounded_state")) and player.velocity.y > 2.0, "Expected airborne upward jump velocity")
	player.call("set_test_inputs", {})
	await _step(65)
	_check(bool(player.call("is_grounded_state")), "Expected landing back on terrain after jump")

	# 3. Flight Toggle via F key & Hover stabilization
	var cam_pos_before := cam.global_position
	_send_key(player, KEY_F)
	_check(bool(player.call("is_flying")), "Expected flight mode active after F key")
	_check(cam.global_position.distance_to(cam_pos_before) < 0.25, "Camera snapped on flight toggle")

	# Ascend cleanly
	player.call("set_test_inputs", {"ascend": true})
	await _step(20)
	_check(float(player.call("get_altitude")) > 2.0, "Expected altitude > 2m after ascending")

	# Neutral hover damping
	player.call("set_test_inputs", {})
	await _step(40)
	_check(float(player.call("get_speed")) < 1.5, "Hover damping failed to stabilize speed (%.2f)" % float(player.call("get_speed")))
	_check(str(player.call("get_movement_state_name")) == "FLY_HOVER", "Expected FLY_HOVER state")

	# 4. High-speed 3D flight + Boost + FOV kick + Flight VFX
	var base_fov := cam.fov
	player.call("set_test_inputs", {"forward": true, "sprint": true, "ascend": true})
	await _step(25)
	_check(str(player.call("get_movement_state_name")) == "FLY_BOOST", "Expected FLY_BOOST state")
	_check(float(player.call("get_speed")) > 25.0, "Expected boost speed > 25 m/s")
	_check(cam.fov > base_fov + 2.0, "Expected dynamic FOV kick during boost (%.2f vs %.2f)" % [cam.fov, base_fov])

	# 5. Dive toward terrain & verify zero tunneling below ground
	player.call("set_test_inputs", {"descend": true, "sprint": true})
	await _step(60)
	var cur_pos: Vector3 = player.global_position
	var cur_th := terrain.data.get_height(cur_pos)
	if is_finite(cur_th):
		_check(cur_pos.y >= cur_th - 0.05, "Avatar tunneled below terrain during flight dive (y=%.2f vs th=%.2f)" % [cur_pos.y, cur_th])

	# 6. Double-tap Space lands cleanly back into Grounded mode
	player.call("set_test_inputs", {})
	_send_key(player, KEY_SPACE)
	_send_key(player, KEY_SPACE)
	_check(not bool(player.call("is_flying")), "Double-tap Space failed to exit flight mode")
	await _step(60)
	_check(bool(player.call("is_grounded_state")), "Expected grounded landing after toggling flight off")

	# 7. Camera Mode cycling: THIRD_PERSON -> FIRST_PERSON -> FREE_ORBIT -> THIRD_PERSON
	_check(str(cam_mgr.call("get_camera_mode_name")) == "THIRD_PERSON", "Expected initial THIRD_PERSON camera")
	_send_key(player, KEY_V)
	_check(str(cam_mgr.call("get_camera_mode_name")) == "FIRST_PERSON", "Expected FIRST_PERSON after V")
	await _step(5)
	_send_key(player, KEY_V)
	_check(str(cam_mgr.call("get_camera_mode_name")) == "FREE_ORBIT", "Expected FREE_ORBIT after second V")
	_send_key(player, KEY_V)
	_check(str(cam_mgr.call("get_camera_mode_name")) == "THIRD_PERSON", "Expected THIRD_PERSON wrap after third V")

	var recorded_boost_fov := cam.fov
	demo.queue_free()
	await process_frame
	print("AVATAR_FLIGHT_PASS boost_fov=%.1f" % recorded_boost_fov)
	quit(0)
