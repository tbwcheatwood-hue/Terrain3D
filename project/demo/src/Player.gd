extends CharacterBody3D

@export var MOVE_SPEED: float = 50.0
@export var JUMP_SPEED: float = 2.0
@export var first_person: bool = false:
	set(p_value):
		first_person = p_value
		if not is_inside_tree():
			return
		var arm: SpringArm3D = get_node_or_null("CameraManager/Arm")
		var rig: AvatarRig = get_node_or_null("AvatarRig")
		if first_person:
			if arm:
				var tween: Tween = create_tween()
				tween.tween_property(arm, "spring_length", 0.0, 0.33)
				if rig:
					tween.tween_callback(rig.set_first_person_hidden.bind(true))
		else:
			if rig:
				rig.set_first_person_hidden(false)
			if arm:
				create_tween().tween_property(arm, "spring_length", 6.0, 0.33)

@export var gravity_enabled: bool = true:
	set(p_value):
		gravity_enabled = p_value
		if not gravity_enabled:
			velocity.y = 0.0

@export var collision_enabled: bool = true:
	set(p_value):
		collision_enabled = p_value
		if is_node_ready():
			$CollisionShapeBody.disabled = not collision_enabled
			$CollisionShapeRay.disabled = not collision_enabled

@onready var avatar_rig: AvatarRig = $AvatarRig


func _ready() -> void:
	$CollisionShapeBody.disabled = not collision_enabled
	$CollisionShapeRay.disabled = not collision_enabled
	sync_capsule_to_avatar()


func sync_capsule_to_avatar() -> void:
	if avatar_rig == null:
		return
	var dims := avatar_rig.get_capsule_dimensions()
	var cap := $CollisionShapeBody.shape as CapsuleShape3D
	if cap != null:
		cap.radius = dims.x
		cap.height = dims.y
	$CollisionShapeBody.position = Vector3(0.0, dims.y * 0.5, 0.0)


func _physics_process(p_delta: float) -> void:
	var direction: Vector3 = get_camera_relative_input()
	var horiz := Vector3(direction.x, 0.0, direction.z)
	if horiz.length_squared() > 0.001:
		horiz = horiz.normalized() * MOVE_SPEED
	else:
		horiz = Vector3.ZERO
	velocity.x = horiz.x
	velocity.z = horiz.z

	if gravity_enabled:
		velocity.y -= 40.0 * p_delta

	move_and_slide()

	# Smooth yaw alignment to movement direction (Avatar faces -Z)
	if avatar_rig != null and Vector2(velocity.x, velocity.z).length_squared() > 0.04:
		var target_yaw := atan2(-velocity.x, -velocity.z)
		avatar_rig.rotation.y = lerp_angle(avatar_rig.rotation.y, target_yaw, clampf(p_delta * 10.0, 0.0, 1.0))

	# Terrain fallback grounding when collision tiles are still streaming
	var terrain = _get_terrain()
	if terrain and collision_enabled and terrain.data:
		var th: float = terrain.data.get_height(global_position)
		if is_finite(th) and global_position.y < th:
			global_position.y = th
			if velocity.y < 0.0:
				velocity.y = 0.0
	if terrain and terrain.ocean_enabled:
		position.y = maxf(3.0, position.y)


func _get_terrain() -> Terrain3D:
	var parent := get_parent()
	if parent == null:
		return null
	if parent.get("terrain") is Terrain3D:
		return parent.get("terrain") as Terrain3D
	return parent.find_child("Terrain3D") as Terrain3D


# Returns the input vector relative to the camera. Forward is always the direction the camera is facing
func get_camera_relative_input() -> Vector3:
	var input_dir: Vector3 = Vector3.ZERO
	if Input.is_key_pressed(KEY_A):
		input_dir -= %Camera3D.global_transform.basis.x
	if Input.is_key_pressed(KEY_D):
		input_dir += %Camera3D.global_transform.basis.x
	if Input.is_key_pressed(KEY_W):
		input_dir -= %Camera3D.global_transform.basis.z
	if Input.is_key_pressed(KEY_S):
		input_dir += %Camera3D.global_transform.basis.z
	if Input.is_key_pressed(KEY_E) or Input.is_key_pressed(KEY_SPACE):
		velocity.y += JUMP_SPEED + MOVE_SPEED * 0.016
	if Input.is_key_pressed(KEY_Q):
		velocity.y -= JUMP_SPEED + MOVE_SPEED * 0.016
	if Input.is_key_pressed(KEY_KP_ADD) or Input.is_key_pressed(KEY_EQUAL):
		MOVE_SPEED = clampf(MOVE_SPEED + 0.5, 5.0, 9999.0)
	if Input.is_key_pressed(KEY_KP_SUBTRACT) or Input.is_key_pressed(KEY_MINUS):
		MOVE_SPEED = clampf(MOVE_SPEED - 0.5, 5.0, 9999.0)
	return input_dir


func _input(p_event: InputEvent) -> void:
	if p_event is InputEventMouseButton and p_event.pressed:
		if p_event.button_index == MOUSE_BUTTON_WHEEL_UP:
			MOVE_SPEED = clampf(MOVE_SPEED + 5.0, 5.0, 9999.0)
		elif p_event.button_index == MOUSE_BUTTON_WHEEL_DOWN:
			MOVE_SPEED = clampf(MOVE_SPEED - 5.0, 5.0, 9999.0)
	elif p_event is InputEventKey:
		if p_event.pressed:
			if p_event.keycode == KEY_V:
				first_person = not first_person
			elif p_event.keycode == KEY_G:
				gravity_enabled = not gravity_enabled
			elif p_event.keycode == KEY_C:
				collision_enabled = not collision_enabled
		elif p_event.keycode in [KEY_Q, KEY_E, KEY_SPACE]:
			velocity.y = 0.0
