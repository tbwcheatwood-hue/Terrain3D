extends CharacterBody3D

enum MovementMode {
	GROUNDED = 0,
	FLIGHT = 1,
}

const WALK_SPEED: float = 7.5
const SPRINT_SPEED: float = 14.5
const CROUCH_SPEED: float = 3.8
const JUMP_VELOCITY: float = 9.2
const GRAVITY_ACCEL: float = 24.0
const COYOTE_TIME_SEC: float = 0.12
const JUMP_BUFFER_SEC: float = 0.12
const DOUBLE_TAP_WINDOW_SEC: float = 0.28
const STEP_UP_HEIGHT: float = 0.45

@export var MOVE_SPEED: float = 20.0
@export var JUMP_SPEED: float = 9.2
@export var first_person: bool = false:
	set(p_value):
		first_person = p_value
		if not _syncing_fp and is_node_ready() and camera_manager != null:
			camera_manager.set_camera_mode(1 if first_person else 0)

@export var gravity_enabled: bool = true:
	set(p_value):
		gravity_enabled = p_value
		if gravity_enabled:
			movement_mode = MovementMode.GROUNDED
		else:
			movement_mode = MovementMode.FLIGHT
			_vertical_vel_smooth = 0.0

@export var collision_enabled: bool = true:
	set(p_value):
		collision_enabled = p_value
		if is_node_ready():
			$CollisionShapeBody.disabled = not collision_enabled
			$CollisionShapeRay.disabled = not collision_enabled

var movement_mode: MovementMode = MovementMode.GROUNDED
var input_locked: bool = false:
	set(p_val):
		input_locked = p_val
		if is_node_ready() and camera_manager != null:
			camera_manager.input_locked = p_val

var _coyote_timer: float = 0.0
var _jump_buffer_timer: float = 0.0
var _last_space_tap_time: float = -10.0
var _is_crouching: bool = false
var _is_sprinting: bool = false
var _is_boosting: bool = false
var _boost_ratio: float = 0.0
var _speed_ratio: float = 0.0
var _current_pitch: float = 0.0
var _current_bank: float = 0.0
var _prev_move_yaw: float = 0.0
var _crouch_blend: float = 0.0
var _vertical_vel_smooth: float = 0.0
var _last_ground_height: float = 0.0
var _grounded_state: bool = false
var _landing_impulse: float = 0.0
var _test_inputs: Dictionary = {}
var _syncing_fp: bool = false

@onready var avatar_rig: AvatarRig = $AvatarRig
@onready var camera_manager: Node3D = $CameraManager
@onready var collision_body: CollisionShape3D = $CollisionShapeBody
@onready var collision_ray: CollisionShape3D = $CollisionShapeRay


func _ready() -> void:
	floor_max_angle = deg_to_rad(48.0)
	floor_snap_length = 0.45
	max_slides = 6
	collision_body.disabled = not collision_enabled
	collision_ray.disabled = not collision_enabled
	if camera_manager != null:
		camera_manager.input_locked = input_locked
	sync_capsule_to_avatar()


func sync_capsule_to_avatar() -> void:
	if avatar_rig == null:
		return
	var dims := avatar_rig.get_capsule_dimensions()
	var scale_h := lerpf(1.0, 0.65, _crouch_blend)
	var h := maxf(dims.y * scale_h, dims.x * 2.1)
	var cap := collision_body.shape as CapsuleShape3D
	if cap != null:
		cap.radius = dims.x
		cap.height = h
	collision_body.position = Vector3(0.0, h * 0.5, 0.0)
	if camera_manager != null:
		camera_manager.set_eye_height(h)


func set_input_locked(p_locked: bool) -> void:
	input_locked = p_locked


func set_flight_mode(p_enabled: bool) -> void:
	var target := MovementMode.FLIGHT if p_enabled else MovementMode.GROUNDED
	if target == movement_mode:
		return
	movement_mode = target
	gravity_enabled = not p_enabled
	if p_enabled:
		if velocity.y < 1.5 and _grounded_state:
			velocity.y = 4.2
	else:
		_current_pitch = 0.0
		_current_bank = 0.0


func toggle_flight() -> bool:
	set_flight_mode(movement_mode != MovementMode.FLIGHT)
	return movement_mode == MovementMode.FLIGHT


func is_flying() -> bool:
	return movement_mode == MovementMode.FLIGHT


func is_grounded_state() -> bool:
	return _grounded_state and movement_mode == MovementMode.GROUNDED


func get_speed() -> float:
	return velocity.length()


func get_altitude() -> float:
	var terrain := _get_terrain()
	if terrain != null and terrain.data != null:
		var th: float = terrain.data.get_height(global_position)
		if is_finite(th):
			return maxf(0.0, global_position.y - th)
	return maxf(0.0, global_position.y)


func get_movement_state_name() -> String:
	if movement_mode == MovementMode.FLIGHT:
		if _boost_ratio > 0.25 and Vector2(velocity.x, velocity.z).length() > 1.5:
			return "FLY_BOOST"
		elif velocity.length() > 2.5:
			return "FLY_FORWARD"
		return "FLY_HOVER"
	if not _grounded_state:
		if velocity.y > 0.8:
			return "JUMP_START"
		if _coyote_timer <= 0.0:
			return "FALL"
	if _landing_impulse > 0.25:
		return "LAND"
	if _is_crouching:
		return "CROUCH"
	var hspeed := Vector2(velocity.x, velocity.z).length()
	if hspeed > 9.5 and _is_sprinting:
		return "SPRINT"
	elif hspeed > 0.45:
		return "WALK"
	return "IDLE"


func set_test_inputs(p_inputs: Dictionary) -> void:
	_test_inputs = p_inputs.duplicate()


func _is_key_active(p_name: String, p_keycode: Key) -> bool:
	if _test_inputs.has(p_name):
		return bool(_test_inputs[p_name])
	return (not input_locked) and Input.is_key_pressed(p_keycode)


func _physics_process(p_delta: float) -> void:
	var dt := clampf(p_delta, 0.0, 0.05)

	if _is_key_active("speed_up", KEY_KP_ADD) or _is_key_active("speed_up_eq", KEY_EQUAL):
		MOVE_SPEED = clampf(MOVE_SPEED + 0.8, 5.0, 200.0)
	if _is_key_active("speed_down", KEY_KP_SUBTRACT) or _is_key_active("speed_down_min", KEY_MINUS):
		MOVE_SPEED = clampf(MOVE_SPEED - 0.8, 5.0, 200.0)

	var was_grounded := _grounded_state
	if movement_mode == MovementMode.FLIGHT:
		_process_flight(dt)
	else:
		_process_grounded(dt)

	_landing_impulse = maxf(0.0, _landing_impulse - dt * 3.5)
	if not was_grounded and _grounded_state and movement_mode == MovementMode.GROUNDED:
		_landing_impulse = 1.0

	if camera_manager != null:
		camera_manager.set_fov_kick(_boost_ratio)

	if avatar_rig != null:
		avatar_rig.set_flight_vfx_from_config(movement_mode == MovementMode.FLIGHT, _boost_ratio, _speed_ratio)

	var anim := get_node_or_null("AvatarAnimator")
	if anim != null and anim.has_method("step_animation"):
		var cam_node := %Camera3D as Camera3D
		var cam_dir: Vector3 = -cam_node.global_transform.basis.z if cam_node != null else Vector3.FORWARD
		anim.call("step_animation", dt, get_movement_state_name(), velocity, _grounded_state, _current_bank, cam_dir, _get_terrain())


func _process_grounded(p_dt: float) -> void:
	var move_basis: Basis = camera_manager.get_movement_basis() if camera_manager else %Camera3D.global_transform.basis
	var f_dir := Vector3(move_basis.z.x, 0.0, move_basis.z.z).normalized()
	var r_dir := Vector3(move_basis.x.x, 0.0, move_basis.x.z).normalized()
	if f_dir.length_squared() < 0.01:
		f_dir = Vector3.BACK
	if r_dir.length_squared() < 0.01:
		r_dir = Vector3.RIGHT

	var wish := Vector3.ZERO
	if _is_key_active("forward", KEY_W):
		wish -= f_dir
	if _is_key_active("backward", KEY_S):
		wish += f_dir
	if _is_key_active("left", KEY_A):
		wish -= r_dir
	if _is_key_active("right", KEY_D):
		wish += r_dir
	if wish.length_squared() > 0.001:
		wish = wish.normalized()

	_is_crouching = _is_key_active("crouch", KEY_CTRL) or _is_key_active("crouch_c", KEY_C)
	_is_sprinting = (not _is_crouching) and (_is_key_active("sprint", KEY_SHIFT))
	_boost_ratio = lerpf(_boost_ratio, 0.0, clampf(p_dt * 10.0, 0.0, 1.0))

	var target_crouch := 1.0 if _is_crouching else 0.0
	if absf(target_crouch - _crouch_blend) > 0.001:
		_crouch_blend = lerpf(_crouch_blend, target_crouch, clampf(p_dt * 12.0, 0.0, 1.0))
		sync_capsule_to_avatar()

	var target_speed := CROUCH_SPEED if _is_crouching else (SPRINT_SPEED if _is_sprinting else WALK_SPEED)
	var accel := 18.0 if _grounded_state else 6.0
	velocity.x = lerpf(velocity.x, wish.x * target_speed, clampf(p_dt * accel, 0.0, 1.0))
	velocity.z = lerpf(velocity.z, wish.z * target_speed, clampf(p_dt * accel, 0.0, 1.0))

	if _is_key_active("jump", KEY_SPACE):
		_jump_buffer_timer = JUMP_BUFFER_SEC
	else:
		_jump_buffer_timer = maxf(0.0, _jump_buffer_timer - p_dt)

	if _grounded_state:
		_coyote_timer = COYOTE_TIME_SEC
	else:
		_coyote_timer = maxf(0.0, _coyote_timer - p_dt)

	if _jump_buffer_timer > 0.0 and _coyote_timer > 0.0:
		velocity.y = maxf(JUMP_VELOCITY, JUMP_SPEED)
		_coyote_timer = 0.0
		_jump_buffer_timer = 0.0
		_grounded_state = false

	if gravity_enabled:
		velocity.y -= GRAVITY_ACCEL * p_dt

	# Smooth step-up over small terrain/rock lips while walking
	var pre_pos := global_position
	var was_on_ground := _grounded_state
	move_and_slide()
	if was_on_ground and velocity.y <= 0.1:
		apply_floor_snap()
	if was_on_ground and collision_enabled and wish.length_squared() > 0.01:
		var moved_xz := Vector2(global_position.x - pre_pos.x, global_position.z - pre_pos.z).length()
		if moved_xz < target_speed * p_dt * 0.25 and is_on_wall():
			var step_test_pos := pre_pos + Vector3(0.0, STEP_UP_HEIGHT, 0.0)
			if not test_move(Transform3D(Basis.IDENTITY, pre_pos), Vector3(0.0, STEP_UP_HEIGHT, 0.0)):
				var fwd_motion := wish * (target_speed * p_dt)
				if not test_move(Transform3D(Basis.IDENTITY, step_test_pos), fwd_motion):
					global_position = step_test_pos + fwd_motion
					apply_floor_snap()

	var floor_hit := is_on_floor()
	var terrain := _get_terrain()
	if collision_enabled and terrain != null and terrain.data != null:
		var th: float = terrain.data.get_height(global_position)
		if is_finite(th):
			_last_ground_height = th
			var snap_band := 0.45 if (was_on_ground and velocity.y <= 0.1) else 0.08
			if global_position.y <= th + snap_band and velocity.y <= 0.2:
				global_position.y = th
				velocity.y = 0.0
				floor_hit = true
	if terrain != null and terrain.ocean_enabled and global_position.y <= 3.0 and velocity.y <= 0.2:
		global_position.y = 3.0
		velocity.y = 0.0
		floor_hit = true

	_grounded_state = floor_hit

	if avatar_rig != null:
		_current_pitch = lerpf(_current_pitch, 0.0, clampf(p_dt * 12.0, 0.0, 1.0))
		_current_bank = lerpf(_current_bank, 0.0, clampf(p_dt * 12.0, 0.0, 1.0))
		var h_vel := Vector2(velocity.x, velocity.z)
		if h_vel.length_squared() > 0.04:
			var target_yaw := atan2(-velocity.x, -velocity.z)
			avatar_rig.rotation.y = lerp_angle(avatar_rig.rotation.y, target_yaw, clampf(p_dt * 12.0, 0.0, 1.0))
		avatar_rig.rotation.x = _current_pitch
		avatar_rig.rotation.z = _current_bank

	_speed_ratio = clampf(Vector2(velocity.x, velocity.z).length() / SPRINT_SPEED, 0.0, 1.0)


func _process_flight(p_dt: float) -> void:
	_grounded_state = false
	_is_crouching = false
	if _crouch_blend > 0.001:
		_crouch_blend = lerpf(_crouch_blend, 0.0, clampf(p_dt * 12.0, 0.0, 1.0))
		sync_capsule_to_avatar()

	var cam_basis: Basis = %Camera3D.global_transform.basis if %Camera3D != null else global_transform.basis
	if camera_manager != null and camera_manager.camera_mode == 2:
		cam_basis = camera_manager.get_movement_basis()

	var wish := Vector3.ZERO
	if _is_key_active("forward", KEY_W):
		wish -= cam_basis.z
	if _is_key_active("backward", KEY_S):
		wish += cam_basis.z
	if _is_key_active("left", KEY_A):
		wish -= cam_basis.x
	if _is_key_active("right", KEY_D):
		wish += cam_basis.x
	if _is_key_active("ascend", KEY_SPACE) or _is_key_active("ascend_e", KEY_E):
		wish.y += 1.0
	if _is_key_active("descend", KEY_CTRL) or _is_key_active("descend_c", KEY_C) or _is_key_active("descend_q", KEY_Q):
		wish.y -= 1.0

	if wish.length_squared() > 0.001:
		wish = wish.normalized()

	_is_boosting = _is_key_active("sprint", KEY_SHIFT) and wish.length_squared() > 0.001
	var target_boost := 1.0 if _is_boosting else 0.0
	_boost_ratio = lerpf(_boost_ratio, target_boost, clampf(p_dt * 6.0, 0.0, 1.0))

	var fly_speed := MOVE_SPEED * (2.8 if _is_boosting else 1.0)
	var target_vel := wish * fly_speed
	var response := 7.5 if wish.length_squared() > 0.001 else 5.0
	velocity = velocity.lerp(target_vel, clampf(p_dt * response, 0.0, 1.0))

	move_and_slide()

	# Anti-tunneling surface slide along terrain heightfield
	var terrain := _get_terrain()
	if collision_enabled and terrain != null and terrain.data != null:
		var th: float = terrain.data.get_height(global_position)
		if is_finite(th) and global_position.y < th + 0.05:
			global_position.y = th + 0.05
			if velocity.y < 0.0:
				velocity.y = 0.0
	if terrain != null and terrain.ocean_enabled and global_position.y < 3.05:
		global_position.y = 3.05
		if velocity.y < 0.0:
			velocity.y = 0.0

	var speed := velocity.length()
	_speed_ratio = clampf(speed / maxf(MOVE_SPEED * 2.8, 1.0), 0.0, 1.0)

	if avatar_rig != null:
		var h_speed := Vector2(velocity.x, velocity.z).length()
		var desired_yaw := avatar_rig.rotation.y
		if h_speed > 0.8:
			desired_yaw = atan2(-velocity.x, -velocity.z)
		var yaw_diff := wrapf(desired_yaw - _prev_move_yaw, -PI, PI)
		_prev_move_yaw = avatar_rig.rotation.y
		avatar_rig.rotation.y = lerp_angle(avatar_rig.rotation.y, desired_yaw, clampf(p_dt * 8.0, 0.0, 1.0))

		var pitch_factor := clampf(h_speed / maxf(MOVE_SPEED, 1.0), 0.0, 1.0)
		var climb_angle := atan2(velocity.y, maxf(h_speed, 0.5))
		var target_pitch := lerpf(0.0, climb_angle * 0.55 - 0.12 * _boost_ratio, pitch_factor)
		var yaw_rate := clampf(yaw_diff / maxf(p_dt, 0.001), -4.0, 4.0)
		var target_bank := clampf(-yaw_rate * 0.16 * pitch_factor, deg_to_rad(-32.0), deg_to_rad(32.0))
		_current_pitch = lerpf(_current_pitch, target_pitch, clampf(p_dt * 7.0, 0.0, 1.0))
		_current_bank = lerpf(_current_bank, target_bank, clampf(p_dt * 7.0, 0.0, 1.0))
		avatar_rig.rotation.x = _current_pitch
		avatar_rig.rotation.z = _current_bank


func _get_terrain() -> Terrain3D:
	var parent := get_parent()
	if parent == null:
		return null
	if parent.get("terrain") is Terrain3D:
		return parent.get("terrain") as Terrain3D
	return parent.find_child("Terrain3D") as Terrain3D


func _input(p_event: InputEvent) -> void:
	if input_locked:
		return
	if p_event is InputEventKey and p_event.pressed and not p_event.echo:
		if p_event.keycode == KEY_V:
			if camera_manager != null:
				camera_manager.cycle_camera_mode()
				_syncing_fp = true
				first_person = (camera_manager.camera_mode == 1)
				_syncing_fp = false
			get_viewport().set_input_as_handled()
		elif p_event.keycode == KEY_F:
			toggle_flight()
			get_viewport().set_input_as_handled()
		elif p_event.keycode == KEY_G:
			gravity_enabled = not gravity_enabled
			get_viewport().set_input_as_handled()
		elif p_event.keycode == KEY_SPACE:
			var now := float(Time.get_ticks_msec()) * 0.001
			if now - _last_space_tap_time <= DOUBLE_TAP_WINDOW_SEC:
				toggle_flight()
				_last_space_tap_time = -10.0
				get_viewport().set_input_as_handled()
			else:
				_last_space_tap_time = now
