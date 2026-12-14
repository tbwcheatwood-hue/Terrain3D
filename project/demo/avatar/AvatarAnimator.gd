class_name AvatarAnimator
extends Node

const AvatarRigScript = preload("res://demo/avatar/AvatarRig.gd")

const BONE_NAMES: PackedStringArray = [
	"Hips",
	"Spine",
	"Chest",
	"UpperChest",
	"Neck",
	"Head",
	"LeftShoulder",
	"LeftUpperArm",
	"LeftLowerArm",
	"LeftHand",
	"RightShoulder",
	"RightUpperArm",
	"RightLowerArm",
	"RightHand",
	"LeftUpperLeg",
	"LeftLowerLeg",
	"LeftFoot",
	"LeftToes",
	"RightUpperLeg",
	"RightLowerLeg",
	"RightFoot",
	"RightToes",
]

@export var enabled: bool = true
@export var foot_ik_enabled: bool = true

var rig: AvatarRig = null
var current_state: String = "IDLE"
var preview_pose: String = ""

var _time: float = 0.0
var _walk_phase: float = 0.0
var _land_timer: float = 0.0
var _ik_weight: float = 0.0
var _ik_delta_l: float = 0.0
var _ik_delta_r: float = 0.0
var _ik_pitch_l: float = 0.0
var _ik_pitch_r: float = 0.0
var _hip_offset: Vector3 = Vector3.ZERO
var _blended_rot: Dictionary = {}


func _ready() -> void:
	for bname in BONE_NAMES:
		_blended_rot[bname] = Quaternion.IDENTITY
	call_deferred("_resolve_rig")


func _resolve_rig() -> void:
	if rig == null and get_parent() != null:
		rig = get_parent().get_node_or_null("AvatarRig") as AvatarRig


func set_rig(p_rig: AvatarRig) -> void:
	rig = p_rig


func set_preview_pose(p_pose: String) -> void:
	preview_pose = p_pose.to_lower()


func get_bone_pose_rotation_cached(p_canonical: String) -> Quaternion:
	return _blended_rot.get(p_canonical, Quaternion.IDENTITY)


func step_animation(
		p_delta: float,
		p_state: String,
		p_velocity: Vector3,
		p_grounded: bool,
		p_bank_angle: float,
		p_look_dir: Vector3,
		p_terrain: Terrain3D = null) -> void:
	if not enabled:
		return
	if rig == null:
		_resolve_rig()
	if rig == null or rig.get_skeleton() == null:
		return

	var dt := clampf(p_delta, 0.0001, 0.05)
	_time += dt

	var active_state := p_state
	var vel := p_velocity
	var grounded := p_grounded
	var bank := p_bank_angle

	if not preview_pose.is_empty():
		match preview_pose:
			"stand":
				active_state = "IDLE"
				vel = Vector3.ZERO
				grounded = true
				bank = 0.0
			"walk":
				active_state = "WALK"
				vel = Vector3(0.0, 0.0, -7.5)
				grounded = true
				bank = 0.0
			"hover":
				active_state = "FLY_HOVER"
				vel = Vector3.ZERO
				grounded = false
				bank = 0.0
			"fly_boost":
				active_state = "FLY_BOOST"
				vel = Vector3(0.0, 0.0, -45.0)
				grounded = false
				bank = 0.14

	if active_state == "LAND" and current_state != "LAND":
		_land_timer = 0.24
	current_state = active_state
	_land_timer = maxf(0.0, _land_timer - dt)

	var h_speed := Vector2(vel.x, vel.z).length()
	if active_state in ["WALK", "SPRINT", "CROUCH"]:
		var stride_freq := clampf(h_speed * 1.15, 3.5, 16.0)
		_walk_phase = fmod(_walk_phase + dt * stride_freq, TAU)

	var targets := {}
	for bname in BONE_NAMES:
		targets[bname] = Quaternion.IDENTITY

	var target_hip_offset := Vector3.ZERO

	# Base posture offset from AvatarConfig
	var posture_pitch := (float(rig.config.body.get("posture", 0.5)) - 0.5) * 0.14
	targets["Spine"] = Quaternion.from_euler(Vector3(posture_pitch, 0.0, 0.0))

	match active_state:
		"IDLE":
			var breath := sin(_time * 2.1)
			var sway := sin(_time * 1.15) * 0.025
			target_hip_offset = Vector3(0.0, breath * 0.008, 0.0)
			targets["Chest"] = Quaternion.from_euler(Vector3(-0.025 + breath * 0.02, sway * 0.4, sway * 0.5))
			targets["UpperChest"] = Quaternion.from_euler(Vector3(breath * 0.015, 0.0, 0.0))
			targets["Head"] = Quaternion.from_euler(Vector3(-breath * 0.015, -sway * 0.5, 0.0))
			targets["LeftUpperArm"] = Quaternion.from_euler(Vector3(0.04, 0.0, -0.10 - breath * 0.015))
			targets["RightUpperArm"] = Quaternion.from_euler(Vector3(0.04, 0.0, 0.10 + breath * 0.015))
			targets["LeftLowerArm"] = Quaternion.from_euler(Vector3(0.18, 0.0, 0.0))
			targets["RightLowerArm"] = Quaternion.from_euler(Vector3(0.18, 0.0, 0.0))
			targets["LeftUpperLeg"] = Quaternion.from_euler(Vector3(0.02, 0.0, -0.02))
			targets["RightUpperLeg"] = Quaternion.from_euler(Vector3(-0.02, 0.0, 0.02))

		"WALK", "SPRINT":
			var is_sprint := (active_state == "SPRINT")
			var amp := 0.88 if is_sprint else 0.54
			var s := sin(_walk_phase)
			var c := cos(_walk_phase)
			var lean := -0.22 if is_sprint else -0.08
			var bounce := absf(c) * (0.045 if is_sprint else 0.026)

			target_hip_offset = Vector3(0.0, bounce - (0.04 if is_sprint else 0.015), 0.0)
			targets["Hips"] = Quaternion.from_euler(Vector3(lean * 0.3, s * 0.09, c * 0.04))
			targets["Spine"] = Quaternion.from_euler(Vector3(lean * 0.45 + posture_pitch, -s * 0.07, 0.0))
			targets["Chest"] = Quaternion.from_euler(Vector3(lean * 0.25, -s * 0.10, -c * 0.03))
			targets["Head"] = Quaternion.from_euler(Vector3(-lean * 0.75, s * 0.06, 0.0))

			# Legs (positive X rotation swings leg forward)
			targets["LeftUpperLeg"] = Quaternion.from_euler(Vector3(s * amp, 0.0, -0.02))
			targets["RightUpperLeg"] = Quaternion.from_euler(Vector3(-s * amp, 0.0, 0.02))
			targets["LeftLowerLeg"] = Quaternion.from_euler(Vector3(-maxf(0.05, c * amp * 1.15 + 0.25 * amp), 0.0, 0.0))
			targets["RightLowerLeg"] = Quaternion.from_euler(Vector3(-maxf(0.05, -c * amp * 1.15 + 0.25 * amp), 0.0, 0.0))
			targets["LeftFoot"] = Quaternion.from_euler(Vector3(-s * 0.22, 0.0, 0.0))
			targets["RightFoot"] = Quaternion.from_euler(Vector3(s * 0.22, 0.0, 0.0))

			# Counter-swinging arms
			var arm_amp := 0.92 if is_sprint else 0.52
			var elbow_base := 1.15 if is_sprint else 0.42
			targets["LeftUpperArm"] = Quaternion.from_euler(Vector3(-s * arm_amp, 0.0, -0.14))
			targets["RightUpperArm"] = Quaternion.from_euler(Vector3(s * arm_amp, 0.0, 0.14))
			targets["LeftLowerArm"] = Quaternion.from_euler(Vector3(elbow_base + maxf(0.0, -s) * 0.35, 0.0, 0.0))
			targets["RightLowerArm"] = Quaternion.from_euler(Vector3(elbow_base + maxf(0.0, s) * 0.35, 0.0, 0.0))

		"CROUCH":
			var s_c := sin(_walk_phase) if h_speed > 0.3 else 0.0
			var c_c := cos(_walk_phase) if h_speed > 0.3 else 0.0
			target_hip_offset = Vector3(0.0, -0.26, 0.02)
			targets["Hips"] = Quaternion.from_euler(Vector3(-0.18, s_c * 0.06, 0.0))
			targets["Spine"] = Quaternion.from_euler(Vector3(-0.22 + posture_pitch, -s_c * 0.05, 0.0))
			targets["Chest"] = Quaternion.from_euler(Vector3(-0.12, 0.0, 0.0))
			targets["Head"] = Quaternion.from_euler(Vector3(0.45, 0.0, 0.0))
			targets["LeftUpperLeg"] = Quaternion.from_euler(Vector3(0.85 + s_c * 0.32, 0.0, -0.06))
			targets["RightUpperLeg"] = Quaternion.from_euler(Vector3(0.85 - s_c * 0.32, 0.0, 0.06))
			targets["LeftLowerLeg"] = Quaternion.from_euler(Vector3(-1.55 - maxf(0.0, c_c) * 0.25, 0.0, 0.0))
			targets["RightLowerLeg"] = Quaternion.from_euler(Vector3(-1.55 - maxf(0.0, -c_c) * 0.25, 0.0, 0.0))
			targets["LeftFoot"] = Quaternion.from_euler(Vector3(0.65, 0.0, 0.0))
			targets["RightFoot"] = Quaternion.from_euler(Vector3(0.65, 0.0, 0.0))
			targets["LeftUpperArm"] = Quaternion.from_euler(Vector3(0.32 - s_c * 0.2, 0.0, -0.22))
			targets["RightUpperArm"] = Quaternion.from_euler(Vector3(0.32 + s_c * 0.2, 0.0, 0.22))
			targets["LeftLowerArm"] = Quaternion.from_euler(Vector3(0.95, 0.0, 0.0))
			targets["RightLowerArm"] = Quaternion.from_euler(Vector3(0.95, 0.0, 0.0))

		"JUMP_START":
			target_hip_offset = Vector3(0.0, 0.04, 0.0)
			targets["Spine"] = Quaternion.from_euler(Vector3(-0.10 + posture_pitch, 0.0, 0.0))
			targets["Chest"] = Quaternion.from_euler(Vector3(0.08, 0.0, 0.0))
			targets["LeftUpperArm"] = Quaternion.from_euler(Vector3(0.85, 0.0, -0.35))
			targets["RightUpperArm"] = Quaternion.from_euler(Vector3(0.65, 0.0, 0.35))
			targets["LeftLowerArm"] = Quaternion.from_euler(Vector3(0.55, 0.0, 0.0))
			targets["RightLowerArm"] = Quaternion.from_euler(Vector3(0.65, 0.0, 0.0))
			targets["LeftUpperLeg"] = Quaternion.from_euler(Vector3(0.55, 0.0, -0.05))
			targets["LeftLowerLeg"] = Quaternion.from_euler(Vector3(-0.85, 0.0, 0.0))
			targets["RightUpperLeg"] = Quaternion.from_euler(Vector3(-0.22, 0.0, 0.05))
			targets["RightLowerLeg"] = Quaternion.from_euler(Vector3(-0.25, 0.0, 0.0))

		"FALL":
			var flutter := sin(_time * 6.0) * 0.06
			target_hip_offset = Vector3(0.0, 0.02, 0.0)
			targets["Spine"] = Quaternion.from_euler(Vector3(-0.12 + posture_pitch, 0.0, 0.0))
			targets["LeftUpperArm"] = Quaternion.from_euler(Vector3(0.35 + flutter, 0.0, -0.82))
			targets["RightUpperArm"] = Quaternion.from_euler(Vector3(0.35 - flutter, 0.0, 0.82))
			targets["LeftLowerArm"] = Quaternion.from_euler(Vector3(0.45, 0.0, 0.0))
			targets["RightLowerArm"] = Quaternion.from_euler(Vector3(0.45, 0.0, 0.0))
			targets["LeftUpperLeg"] = Quaternion.from_euler(Vector3(0.32, 0.0, -0.08))
			targets["LeftLowerLeg"] = Quaternion.from_euler(Vector3(-0.52, 0.0, 0.0))
			targets["RightUpperLeg"] = Quaternion.from_euler(Vector3(0.14, 0.0, 0.08))
			targets["RightLowerLeg"] = Quaternion.from_euler(Vector3(-0.35, 0.0, 0.0))

		"LAND":
			var k := clampf(_land_timer / 0.24, 0.35, 1.0)
			target_hip_offset = Vector3(0.0, -0.18 * k, 0.0)
			targets["Hips"] = Quaternion.from_euler(Vector3(-0.14 * k, 0.0, 0.0))
			targets["Spine"] = Quaternion.from_euler(Vector3(-0.18 * k + posture_pitch, 0.0, 0.0))
			targets["Head"] = Quaternion.from_euler(Vector3(0.24 * k, 0.0, 0.0))
			targets["LeftUpperLeg"] = Quaternion.from_euler(Vector3(0.65 * k, 0.0, -0.04))
			targets["RightUpperLeg"] = Quaternion.from_euler(Vector3(0.65 * k, 0.0, 0.04))
			targets["LeftLowerLeg"] = Quaternion.from_euler(Vector3(-1.20 * k, 0.0, 0.0))
			targets["RightLowerLeg"] = Quaternion.from_euler(Vector3(-1.20 * k, 0.0, 0.0))
			targets["LeftFoot"] = Quaternion.from_euler(Vector3(0.50 * k, 0.0, 0.0))
			targets["RightFoot"] = Quaternion.from_euler(Vector3(0.50 * k, 0.0, 0.0))
			targets["LeftUpperArm"] = Quaternion.from_euler(Vector3(-0.20, 0.0, -0.35))
			targets["RightUpperArm"] = Quaternion.from_euler(Vector3(-0.20, 0.0, 0.35))

		"FLY_HOVER":
			var bob := sin(_time * 2.4)
			target_hip_offset = Vector3(0.0, 0.10 + bob * 0.05, 0.0)
			targets["Hips"] = Quaternion.from_euler(Vector3(-0.08, bob * 0.03, bank * 0.35))
			targets["Spine"] = Quaternion.from_euler(Vector3(0.04 + posture_pitch, 0.0, 0.0))
			targets["Chest"] = Quaternion.from_euler(Vector3(0.06 + bob * 0.025, 0.0, 0.0))
			targets["Head"] = Quaternion.from_euler(Vector3(-0.06, 0.0, 0.0))
			targets["LeftUpperArm"] = Quaternion.from_euler(Vector3(0.12 + bob * 0.04, 0.0, -0.32))
			targets["RightUpperArm"] = Quaternion.from_euler(Vector3(0.12 - bob * 0.04, 0.0, 0.32))
			targets["LeftLowerArm"] = Quaternion.from_euler(Vector3(0.32, 0.0, 0.0))
			targets["RightLowerArm"] = Quaternion.from_euler(Vector3(0.32, 0.0, 0.0))
			targets["LeftUpperLeg"] = Quaternion.from_euler(Vector3(0.22, 0.0, -0.04))
			targets["LeftLowerLeg"] = Quaternion.from_euler(Vector3(-0.48, 0.0, 0.0))
			targets["LeftFoot"] = Quaternion.from_euler(Vector3(-0.32, 0.0, 0.0))
			targets["RightUpperLeg"] = Quaternion.from_euler(Vector3(-0.08, 0.0, 0.04))
			targets["RightLowerLeg"] = Quaternion.from_euler(Vector3(-0.18, 0.0, 0.0))
			targets["RightFoot"] = Quaternion.from_euler(Vector3(-0.35, 0.0, 0.0))

		"FLY_FORWARD", "FLY_BOOST":
			var is_boost := (active_state == "FLY_BOOST")
			var pitch_angle := -1.16 if is_boost else clampf(-0.55 - (h_speed / 30.0) * 0.45, -1.08, -0.45)
			var flutter := sin(_time * 8.5) * 0.025
			target_hip_offset = Vector3(0.0, 0.06 + flutter, 0.0)
			targets["Hips"] = Quaternion.from_euler(Vector3(pitch_angle, 0.0, bank * 0.45))
			targets["Spine"] = Quaternion.from_euler(Vector3(0.08, 0.0, bank * 0.25))
			targets["Chest"] = Quaternion.from_euler(Vector3(0.14, 0.0, 0.0))
			targets["UpperChest"] = Quaternion.from_euler(Vector3(0.12, 0.0, 0.0))

			# Head tracks camera look direction cleanly relative to horizontal body
			var rig_fwd := (-rig.global_transform.basis.z).normalized()
			var look_flat := Vector3(p_look_dir.x, 0.0, p_look_dir.z)
			var look_yaw := 0.0
			if look_flat.length_squared() > 0.01 and Vector2(rig_fwd.x, rig_fwd.z).length_squared() > 0.01:
				var a_look := atan2(-look_flat.x, -look_flat.z)
				var a_rig := atan2(-rig_fwd.x, -rig_fwd.z)
				look_yaw = clampf(wrapf(a_look - a_rig, -PI, PI), -0.65, 0.65)
			var counter_pitch := clampf(-pitch_angle * 0.62, 0.25, 0.85)
			targets["Neck"] = Quaternion.from_euler(Vector3(counter_pitch * 0.45, look_yaw * 0.4, 0.0))
			targets["Head"] = Quaternion.from_euler(Vector3(counter_pitch * 0.55, look_yaw * 0.6, 0.0))

			if is_boost:
				# Superhero forward thrust arm (right fist ahead, left swept back OR dual swept delta)
				targets["RightUpperArm"] = Quaternion.from_euler(Vector3(2.82, 0.0, 0.14))
				targets["RightLowerArm"] = Quaternion.from_euler(Vector3(0.18, 0.0, 0.0))
				targets["LeftUpperArm"] = Quaternion.from_euler(Vector3(-0.35 + flutter, 0.0, -0.26))
				targets["LeftLowerArm"] = Quaternion.from_euler(Vector3(0.22, 0.0, 0.0))
			else:
				targets["LeftUpperArm"] = Quaternion.from_euler(Vector3(-0.28 + flutter, 0.0, -0.34))
				targets["RightUpperArm"] = Quaternion.from_euler(Vector3(-0.28 - flutter, 0.0, 0.34))
				targets["LeftLowerArm"] = Quaternion.from_euler(Vector3(0.28, 0.0, 0.0))
				targets["RightLowerArm"] = Quaternion.from_euler(Vector3(0.28, 0.0, 0.0))

			# Extended trailing flight legs
			targets["LeftUpperLeg"] = Quaternion.from_euler(Vector3(-0.10, 0.0, -0.04))
			targets["RightUpperLeg"] = Quaternion.from_euler(Vector3(0.06, 0.0, 0.04))
			targets["LeftLowerLeg"] = Quaternion.from_euler(Vector3(-0.12, 0.0, 0.0))
			targets["RightLowerLeg"] = Quaternion.from_euler(Vector3(-0.26, 0.0, 0.0))
			targets["LeftFoot"] = Quaternion.from_euler(Vector3(-0.48, 0.0, 0.0))
			targets["RightFoot"] = Quaternion.from_euler(Vector3(-0.48, 0.0, 0.0))

	# Two-Bone Analytic Foot IK when grounded
	var target_ik := 1.0 if (foot_ik_enabled and grounded and active_state in ["IDLE", "WALK", "SPRINT", "LAND"]) else 0.0
	_ik_weight = lerpf(_ik_weight, target_ik, clampf(dt * 12.0, 0.0, 1.0))
	if _ik_weight > 0.01:
		var ik_res := _compute_two_bone_foot_ik(dt, p_terrain)
		target_hip_offset.y += float(ik_res["pelvis_drop"]) * _ik_weight
		for side in ["Left", "Right"]:
			var hip_q: Quaternion = targets["%sUpperLeg" % side]
			var knee_q: Quaternion = targets["%sLowerLeg" % side]
			var foot_q: Quaternion = targets["%sFoot" % side]
			var add_hip: Quaternion = ik_res["%s_hip" % side]
			var add_knee: Quaternion = ik_res["%s_knee" % side]
			var add_foot: Quaternion = ik_res["%s_foot" % side]
			targets["%sUpperLeg" % side] = hip_q.slerp(hip_q * add_hip, _ik_weight)
			targets["%sLowerLeg" % side] = knee_q.slerp(knee_q * add_knee, _ik_weight)
			targets["%sFoot" % side] = foot_q.slerp(foot_q * add_foot, _ik_weight)

	# Smoothly blend all bone poses (zero T-pose, zero bone snapping)
	var skel := rig.get_skeleton()
	var blend_alpha := clampf(dt * 12.0, 0.0, 1.0)
	_hip_offset = _hip_offset.lerp(target_hip_offset, blend_alpha)

	for bname in BONE_NAMES:
		var prev_q: Quaternion = _blended_rot.get(bname, Quaternion.IDENTITY)
		var targ_q: Quaternion = targets.get(bname, Quaternion.IDENTITY)
		var next_q := prev_q.slerp(targ_q, blend_alpha)
		_blended_rot[bname] = next_q
		var bidx := rig.get_bone_index(bname)
		if bidx >= 0:
			# Preserve base posture bone pitch already set when Spine is untouched, or apply blended animation rotation directly
			skel.set_bone_pose_rotation(bidx, next_q)

	var hips_idx := rig.get_bone_index("Hips")
	if hips_idx >= 0:
		var rest_hip := rig.get_rest_position(hips_idx)
		var limb_delta := (float(rig.config.body.get("limb_length", 0.5)) - 0.5) * 0.24
		var prop_offset := Vector3(0.0, rest_hip.y * limb_delta * 0.90, 0.0)
		skel.set_bone_pose_position(hips_idx, rest_hip + prop_offset + _hip_offset)


func _compute_two_bone_foot_ik(p_dt: float, p_terrain: Terrain3D) -> Dictionary:
	var skel := rig.get_skeleton()
	var root_y := rig.global_position.y
	var world_state: PhysicsDirectSpaceState3D = rig.get_world_3d().direct_space_state if rig.is_inside_tree() and rig.get_world_3d() != null else null

	var sample_fn := func(p_canonical_foot: String) -> Vector2:
		var bidx := rig.get_bone_index(p_canonical_foot)
		if bidx < 0:
			return Vector2.ZERO
		var foot_w := rig.global_transform * skel.get_bone_global_rest(bidx).origin
		var hit_y := root_y
		var slope_pitch := 0.0
		var got_hit := false

		if world_state != null:
			var q := PhysicsRayQueryParameters3D.create(
				Vector3(foot_w.x, root_y + 0.8, foot_w.z),
				Vector3(foot_w.x, root_y - 0.8, foot_w.z),
				1
			)
			var res := world_state.intersect_ray(q)
			if not res.is_empty():
				hit_y = float((res["position"] as Vector3).y)
				var norm: Vector3 = res["normal"]
				var local_n := (rig.global_transform.basis.inverse() * norm).normalized()
				slope_pitch = clampf(atan2(local_n.z, maxf(local_n.y, 0.1)), -0.55, 0.55)
				got_hit = true

		if not got_hit and p_terrain != null and p_terrain.data != null:
			var th: float = p_terrain.data.get_height(foot_w)
			if is_finite(th):
				hit_y = th
				var nrm := p_terrain.data.get_normal(foot_w)
				if nrm.is_finite() and nrm.length_squared() > 0.1:
					var local_n := (rig.global_transform.basis.inverse() * nrm.normalized()).normalized()
					slope_pitch = clampf(atan2(local_n.z, maxf(local_n.y, 0.1)), -0.55, 0.55)

		return Vector2(clampf(hit_y - root_y, -0.36, 0.28), slope_pitch)

	var samp_l: Vector2 = sample_fn.call("LeftFoot")
	var samp_r: Vector2 = sample_fn.call("RightFoot")
	var alpha := clampf(p_dt * 14.0, 0.0, 1.0)
	_ik_delta_l = lerpf(_ik_delta_l, samp_l.x, alpha)
	_ik_delta_r = lerpf(_ik_delta_r, samp_r.x, alpha)
	_ik_pitch_l = lerpf(_ik_pitch_l, samp_l.y, alpha)
	_ik_pitch_r = lerpf(_ik_pitch_r, samp_r.y, alpha)

	var pelvis_drop := clampf(minf(_ik_delta_l, _ik_delta_r), -0.32, 0.0)
	var upper_len := 0.43
	var lower_len := 0.43
	var total_len := upper_len + lower_len

	var solve_leg := func(p_target_lift: float, p_slope: float) -> Array:
		var lift := clampf(p_target_lift - pelvis_drop, 0.0, 0.38)
		var target_dist := clampf(total_len - lift, 0.25, total_len - 0.002)
		var cos_hip := clampf((upper_len * upper_len + target_dist * target_dist - lower_len * lower_len) / (2.0 * upper_len * target_dist), -1.0, 1.0)
		var cos_knee := clampf((upper_len * upper_len + lower_len * lower_len - target_dist * target_dist) / (2.0 * upper_len * lower_len), -1.0, 1.0)
		var hip_bend := acos(cos_hip)
		var knee_bend := PI - acos(cos_knee)
		return [
			Quaternion.from_euler(Vector3(hip_bend, 0.0, 0.0)),
			Quaternion.from_euler(Vector3(-knee_bend, 0.0, 0.0)),
			Quaternion.from_euler(Vector3(p_slope + (knee_bend - hip_bend) * 0.5, 0.0, 0.0)),
		]

	var leg_l: Array = solve_leg.call(_ik_delta_l, _ik_pitch_l)
	var leg_r: Array = solve_leg.call(_ik_delta_r, _ik_pitch_r)
	return {
		"pelvis_drop": pelvis_drop,
		"Left_hip": leg_l[0],
		"Left_knee": leg_l[1],
		"Left_foot": leg_l[2],
		"Right_hip": leg_r[0],
		"Right_knee": leg_r[1],
		"Right_foot": leg_r[2],
	}
