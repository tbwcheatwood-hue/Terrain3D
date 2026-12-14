extends SceneTree

const AvatarRigScript = preload("res://demo/avatar/AvatarRig.gd")
const AvatarAnimScript = preload("res://demo/avatar/AvatarAnimator.gd")
const AvatarCfgScript = preload("res://demo/avatar/AvatarConfig.gd")


func _init() -> void:
	call_deferred("_run")


func _check(p_cond: bool, p_msg: String) -> void:
	if not p_cond:
		printerr("FAIL: ", p_msg)
		quit(1)


func _run() -> void:
	var rig := AvatarRigScript.new()
	var cfg := AvatarCfgScript.new()
	cfg.slots["top"]["mesh_id"] = "chest_armor"
	cfg.slots["bottom"]["mesh_id"] = "armored_greaves"
	cfg.slots["back"]["mesh_id"] = "cape"
	rig.config = cfg
	root.add_child(rig)

	var anim := AvatarAnimScript.new()
	anim.set_rig(rig)
	rig.add_child(anim)
	await process_frame

	var skel := rig.get_skeleton()
	_check(skel != null and skel.get_bone_count() == 22, "Missing skeleton")

	# Verify wardrobe slots share rig skeleton & skin for unified deformation
	for slot_name in ["top", "bottom", "back"]:
		var mi := rig.get_slot_node(slot_name) as MeshInstance3D
		_check(mi != null and mi.skin == rig.skin_res, "Slot %s not bound to shared Skin" % slot_name)

	# 1. Step through all 10 animation states and check bounded angular transitions (zero snapping/T-pose)
	var states := ["IDLE", "WALK", "SPRINT", "CROUCH", "JUMP_START", "FALL", "LAND", "FLY_HOVER", "FLY_FORWARD", "FLY_BOOST"]
	var track_bones := ["Hips", "Chest", "LeftUpperArm", "RightUpperArm", "LeftUpperLeg", "RightUpperLeg", "LeftLowerLeg"]
	var prev_rots := {}
	for bname in track_bones:
		prev_rots[bname] = anim.get_bone_pose_rotation_cached(bname)

	var max_step_rad := 0.0
	var any_arm_pose := false
	var any_fly_pitch := false

	for st in states:
		var vel: Vector3 = Vector3(0.0, 0.0, -8.0) if st in ["WALK", "CROUCH"] else (Vector3(0.0, 0.0, -20.0) if st in ["SPRINT", "FLY_FORWARD", "FLY_BOOST"] else Vector3.ZERO)
		var grounded: bool = st in ["IDLE", "WALK", "SPRINT", "CROUCH", "LAND"]
		for _step_i in range(18):
			anim.step_animation(0.016, st, vel, grounded, 0.15 if st.begins_with("FLY") else 0.0, Vector3(0.2, 0.0, -1.0), null)
			for bname in track_bones:
				var bidx := rig.get_bone_index(bname)
				var cur_q := skel.get_bone_pose_rotation(bidx)
				_check(cur_q.is_finite(), "Non-finite quaternion on %s in state %s" % [bname, st])
				var step_ang := (prev_rots[bname] as Quaternion).angle_to(cur_q)
				max_step_rad = maxf(max_step_rad, step_ang)
				_check(step_ang < 0.85, "Bone snap detected on %s in %s: %.3f rad" % [bname, st, step_ang])
				prev_rots[bname] = cur_q
				var rest_p := skel.get_bone_global_pose(bidx)
				_check(rest_p.origin.is_finite(), "Non-finite global bone pose on %s" % bname)

		if st == "IDLE":
			var ua_q := skel.get_bone_pose_rotation(rig.get_bone_index("LeftUpperArm"))
			any_arm_pose = any_arm_pose or ua_q.angle_to(Quaternion.IDENTITY) > 0.04
		elif st == "FLY_BOOST":
			var hip_q := skel.get_bone_pose_rotation(rig.get_bone_index("Hips"))
			any_fly_pitch = any_fly_pitch or hip_q.angle_to(Quaternion.IDENTITY) > 0.45

	_check(any_arm_pose, "IDLE pose did not move arms out of rest pose")
	_check(any_fly_pitch, "FLY_BOOST did not pitch avatar horizontally")

	# 2. Preview poses for Designer Turntable
	for pose in ["stand", "walk", "hover", "fly_boost", ""]:
		anim.set_preview_pose(pose)
		for _j in range(12):
			anim.step_animation(0.016, "IDLE", Vector3.ZERO, true, 0.0, Vector3.FORWARD, null)
		if pose == "fly_boost":
			var hq := skel.get_bone_pose_rotation(rig.get_bone_index("Hips"))
			_check(hq.angle_to(Quaternion.IDENTITY) > 0.4, "Preview fly_boost pose inactive")

	# 3. Two-bone Foot IK differential test on sloped physics ramp
	var ramp_body := StaticBody3D.new()
	ramp_body.collision_layer = 1
	var ramp_col := CollisionShape3D.new()
	var ramp_box := BoxShape3D.new()
	ramp_box.size = Vector3(4.0, 0.2, 4.0)
	ramp_col.shape = ramp_box
	ramp_body.add_child(ramp_col)
	ramp_body.position = Vector3(0.0, -0.1, 0.0)
	ramp_body.rotation_degrees = Vector3(0.0, 0.0, -30.0) # Tilted in X so LeftFoot vs RightFoot differ in Y
	root.add_child(ramp_body)
	rig.position = Vector3(0.0, 0.0, 0.0)
	anim.set_preview_pose("")
	await physics_frame
	await process_frame

	for _k in range(25):
		anim.step_animation(0.016, "IDLE", Vector3.ZERO, true, 0.0, Vector3.FORWARD, null)

	var l_knee := skel.get_bone_pose_rotation(rig.get_bone_index("LeftLowerLeg"))
	var r_knee := skel.get_bone_pose_rotation(rig.get_bone_index("RightLowerLeg"))
	_check(l_knee.angle_to(r_knee) > 0.04, "Foot IK failed to differentiate knees on 30-deg slope (L=%.3f R=%.3f)" % [l_knee.get_euler().x, r_knee.get_euler().x])

	rig.queue_free()
	ramp_body.queue_free()
	await process_frame

	print("AVATAR_ANIMATION_PASS states=%d max_step_rad=%.3f ik_knee_diff=%.3f" % [states.size(), max_step_rad, l_knee.angle_to(r_knee)])
	quit(0)
