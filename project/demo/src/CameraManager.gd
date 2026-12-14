extends Node3D

enum CameraMode {
	THIRD_PERSON = 0,
	FIRST_PERSON = 1,
	FREE_ORBIT = 2,
}

const CAMERA_MAX_PITCH: float = deg_to_rad(75.0)
const CAMERA_MIN_PITCH: float = deg_to_rad(-82.0)
const CAMERA_RATIO: float = 0.72
const MIN_ZOOM: float = 2.2
const MAX_ZOOM: float = 14.0

@export var mouse_sensitivity: float = 0.0022
@export var mouse_y_inversion: float = -1.0
@export var base_fov: float = 75.0
@export var boost_fov: float = 92.0

var camera_mode: CameraMode = CameraMode.THIRD_PERSON
var input_locked: bool = false:
	set(p_val):
		input_locked = p_val
var target_spring_length: float = 6.0
var _target_fov: float = 75.0
var _eye_height: float = 1.66
var _free_orbit_move_yaw: float = 0.0

@onready var _camera_yaw: Node3D = self
@onready var _camera_pitch: SpringArm3D = %Arm
@onready var _camera: Camera3D = %Camera3D


func _ready() -> void:
	if DisplayServer.get_name() != "headless":
		Input.set_mouse_mode(Input.MOUSE_MODE_CAPTURED)
	if _camera_pitch:
		_camera_pitch.collision_mask = 1
		_camera_pitch.spring_length = target_spring_length
	if _camera:
		_camera.fov = base_fov


func set_eye_height(p_avatar_height: float) -> void:
	_eye_height = clampf(p_avatar_height * 0.90, 1.2, 2.2)


func set_fov_kick(p_boost_ratio: float) -> void:
	_target_fov = lerpf(base_fov, boost_fov, clampf(p_boost_ratio, 0.0, 1.0))


func set_camera_mode(p_mode: int) -> void:
	var clamped := clampi(p_mode, CameraMode.THIRD_PERSON, CameraMode.FREE_ORBIT)
	if clamped == camera_mode:
		return
	var prev_mode := camera_mode
	camera_mode = clamped as CameraMode
	if camera_mode == CameraMode.FREE_ORBIT and prev_mode != CameraMode.FREE_ORBIT:
		_free_orbit_move_yaw = _camera_yaw.global_rotation.y

	var rig := get_parent().get_node_or_null("AvatarRig")
	if rig and rig.has_method("set_first_person_hidden"):
		rig.call("set_first_person_hidden", camera_mode == CameraMode.FIRST_PERSON)


func cycle_camera_mode() -> int:
	set_camera_mode((camera_mode + 1) % 3)
	return camera_mode


func get_camera_mode_name() -> String:
	match camera_mode:
		CameraMode.FIRST_PERSON:
			return "FIRST_PERSON"
		CameraMode.FREE_ORBIT:
			return "FREE_ORBIT"
		_:
			return "THIRD_PERSON"


func get_movement_basis() -> Basis:
	if camera_mode == CameraMode.FREE_ORBIT:
		return Basis(Vector3.UP, _free_orbit_move_yaw)
	return _camera.global_transform.basis if _camera != null else global_transform.basis


func _process(p_delta: float) -> void:
	var dt := clampf(p_delta, 0.0, 0.1)
	if _camera_pitch != null:
		var desired_len := 0.0 if camera_mode == CameraMode.FIRST_PERSON else target_spring_length
		_camera_pitch.spring_length = lerpf(_camera_pitch.spring_length, desired_len, clampf(dt * 12.0, 0.0, 1.0))
		var desired_y := _eye_height if camera_mode == CameraMode.FIRST_PERSON else (_eye_height * 0.88)
		_camera_pitch.position.y = lerpf(_camera_pitch.position.y, desired_y, clampf(dt * 12.0, 0.0, 1.0))

	if _camera != null:
		_camera.fov = lerpf(_camera.fov, _target_fov, clampf(dt * 8.0, 0.0, 1.0))

		# Anti-clip terrain guard in addition to SpringArm3D collision_mask = 1
		if camera_mode != CameraMode.FIRST_PERSON:
			var lift := 0.0
			var player := get_parent()
			if player != null and player.has_method("_get_terrain"):
				var terrain = player.call("_get_terrain")
				if terrain != null and terrain.data != null:
					var cam_pos := _camera.global_position
					var base_y := cam_pos.y - _camera.v_offset
					var th: float = terrain.data.get_height(cam_pos)
					if is_finite(th) and base_y < th + 0.65:
						lift = (th + 0.65) - base_y
			_camera.v_offset = lerpf(_camera.v_offset, lift, clampf(dt * 15.0, 0.0, 1.0))
		else:
			_camera.v_offset = 0.0


func _input(p_event: InputEvent) -> void:
	if input_locked:
		return
	if p_event is InputEventMouseMotion:
		if DisplayServer.get_name() == "headless" or Input.get_mouse_mode() == Input.MOUSE_MODE_CAPTURED:
			rotate_camera(p_event.relative)
			get_viewport().set_input_as_handled()
			return
	elif p_event is InputEventMouseButton and p_event.pressed:
		if p_event.button_index == MOUSE_BUTTON_WHEEL_UP and camera_mode != CameraMode.FIRST_PERSON:
			target_spring_length = clampf(target_spring_length - 0.5, MIN_ZOOM, MAX_ZOOM)
		elif p_event.button_index == MOUSE_BUTTON_WHEEL_DOWN and camera_mode != CameraMode.FIRST_PERSON:
			target_spring_length = clampf(target_spring_length + 0.5, MIN_ZOOM, MAX_ZOOM)


func rotate_camera(p_relative: Vector2) -> void:
	_camera_yaw.rotation.y -= p_relative.x * mouse_sensitivity
	_camera_yaw.orthonormalize()
	if _camera_pitch != null:
		_camera_pitch.rotation.x += p_relative.y * mouse_sensitivity * CAMERA_RATIO * mouse_y_inversion
		_camera_pitch.rotation.x = clampf(_camera_pitch.rotation.x, CAMERA_MIN_PITCH, CAMERA_MAX_PITCH)
