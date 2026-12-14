class_name AvatarRig
extends Node3D

const AvatarConfigScript = preload("res://demo/avatar/AvatarConfig.gd")
const AvatarMeshGenScript = preload("res://demo/avatar/AvatarMeshGenerator.gd")
const AvatarMaterialLibScript = preload("res://demo/avatar/AvatarMaterialLibrary.gd")

const BONE_ALIASES := {
	"Hips": ["hips", "mixamorig:hips", "pelvis", "root_hips", "bip01_pelvis"],
	"Spine": ["spine", "mixamorig:spine", "spine1", "spine_01"],
	"Chest": ["chest", "mixamorig:spine1", "spine2", "spine_02", "upperbody"],
	"UpperChest": ["upperchest", "mixamorig:spine2", "upper_chest", "spine3", "spine_03"],
	"Neck": ["neck", "mixamorig:neck", "neck_01"],
	"Head": ["head", "mixamorig:head"],
	"LeftShoulder": ["leftshoulder", "mixamorig:leftshoulder", "shoulder_l", "clavicle_l", "left_shoulder"],
	"LeftUpperArm": ["leftupperarm", "mixamorig:leftarm", "upperarm_l", "left_arm", "upper_arm_l"],
	"LeftLowerArm": ["leftlowerarm", "mixamorig:leftforearm", "lowerarm_l", "forearm_l", "left_forearm"],
	"LeftHand": ["lefthand", "mixamorig:lefthand", "hand_l", "left_hand"],
	"RightShoulder": ["rightshoulder", "mixamorig:rightshoulder", "shoulder_r", "clavicle_r", "right_shoulder"],
	"RightUpperArm": ["rightupperarm", "mixamorig:rightarm", "upperarm_r", "right_arm", "upper_arm_r"],
	"RightLowerArm": ["rightlowerarm", "mixamorig:rightforearm", "lowerarm_r", "forearm_r", "right_forearm"],
	"RightHand": ["righthand", "mixamorig:righthand", "hand_r", "right_hand"],
	"LeftUpperLeg": ["leftupperleg", "mixamorig:leftupleg", "thigh_l", "upperleg_l", "left_thigh"],
	"LeftLowerLeg": ["leftlowerleg", "mixamorig:leftleg", "calf_l", "shin_l", "lowerleg_l", "left_leg"],
	"LeftFoot": ["leftfoot", "mixamorig:leftfoot", "foot_l", "left_foot"],
	"LeftToes": ["lefttoes", "mixamorig:lefttoebase", "toe_l", "toes_l", "left_toes"],
	"RightUpperLeg": ["rightupperleg", "mixamorig:rightupleg", "thigh_r", "upperleg_r", "right_thigh"],
	"RightLowerLeg": ["rightlowerleg", "mixamorig:rightleg", "calf_r", "shin_r", "lowerleg_r", "right_leg"],
	"RightFoot": ["rightfoot", "mixamorig:rightfoot", "foot_r", "right_foot"],
	"RightToes": ["righttoes", "mixamorig:righttoebase", "toe_r", "toes_r", "right_toes"],
}

const SLOT_MOUNT_BONES := {
	"hair": "Head",
	"facial_hair": "Head",
	"headgear": "Head",
	"top": "UpperChest",
	"bottom": "Hips",
	"footwear": "LeftFoot",
	"back": "UpperChest",
	"accessory": "Hips",
}

var config: AvatarConfig = AvatarConfigScript.new()
var material_lib: AvatarMaterialLibrary = AvatarMaterialLibScript.new()
var skeleton: Skeleton3D = null
var skin_res: Skin = null
var base_mesh_instance: MeshInstance3D = null
var _external_root: Node3D = null
var _slot_nodes: Dictionary = {}
var _slot_zones: Dictionary = {}
var _slot_keys: Dictionary = {}
var _mapped_bones: Dictionary = {}
var _rest_positions: Dictionary = {}
var _first_person_hidden: bool = false
var _last_base_mode: String = ""
var _last_external_path: String = ""


func _ready() -> void:
	AvatarConfigScript.ensure_default_presets()
	if FileAccess.file_exists(AvatarConfigScript.ACTIVE_AVATAR_FILE):
		config.load_from_file(AvatarConfigScript.ACTIVE_AVATAR_FILE)
	apply_config(config)


func get_skeleton() -> Skeleton3D:
	return skeleton


func get_bone_index(p_canonical_name: String) -> int:
	if skeleton == null:
		return -1
	if _mapped_bones.has(p_canonical_name):
		return int(_mapped_bones[p_canonical_name])
	return skeleton.find_bone(p_canonical_name)


func get_rest_position(p_bone_idx: int) -> Vector3:
	return _rest_positions.get(p_bone_idx, Vector3.ZERO)


func get_capsule_dimensions() -> Vector2:
	var h := float(config.body.get("height", 1.85))
	var r := 0.35 * (h / 1.85)
	return Vector2(clampf(r, 0.25, 0.65), clampf(h, 1.45, 2.25))


func set_first_person_hidden(p_hidden: bool) -> void:
	_first_person_hidden = p_hidden
	visible = not p_hidden


func apply_config(p_cfg: AvatarConfig) -> void:
	if p_cfg == null:
		return
	config = p_cfg
	config.clamp_values()

	if skeleton == null or _last_base_mode != config.base_mesh_mode or (config.base_mesh_mode == "external_glb" and _last_external_path != config.external_glb_path):
		_rebuild_base_rig()

	_sync_all_slots()
	_apply_body_proportions_and_morphs()
	_apply_all_materials()
	set_first_person_hidden(_first_person_hidden)
	var parent_node := get_parent()
	if parent_node != null and parent_node.has_method("sync_capsule_to_avatar"):
		parent_node.call("sync_capsule_to_avatar")


func _clear_rig() -> void:
	for k in _slot_nodes.keys():
		var n: Node = _slot_nodes[k]
		if n != null and is_instance_valid(n):
			n.queue_free()
	_slot_nodes.clear()
	_slot_zones.clear()
	_slot_keys.clear()
	_mapped_bones.clear()
	_rest_positions.clear()
	if _external_root != null and is_instance_valid(_external_root):
		_external_root.queue_free()
		_external_root = null
	if skeleton != null and is_instance_valid(skeleton):
		skeleton.queue_free()
		skeleton = null
	base_mesh_instance = null
	skin_res = null


func _rebuild_base_rig() -> void:
	_clear_rig()
	_last_base_mode = config.base_mesh_mode
	_last_external_path = config.external_glb_path

	if config.base_mesh_mode == "external_glb" and not config.external_glb_path.is_empty():
		if _try_load_external_base(config.external_glb_path):
			_index_skeleton_bones()
			return

	_last_base_mode = "procedural"
	skeleton = AvatarMeshGenScript.build_skeleton()
	add_child(skeleton)
	skin_res = AvatarMeshGenScript.build_skin(skeleton)

	base_mesh_instance = MeshInstance3D.new()
	base_mesh_instance.name = "HumanoidBodyMesh"
	base_mesh_instance.mesh = AvatarMeshGenScript.build_base_body_mesh()
	base_mesh_instance.skin = skin_res
	base_mesh_instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
	base_mesh_instance.extra_cull_margin = 1.2
	skeleton.add_child(base_mesh_instance)
	base_mesh_instance.skeleton = NodePath("..")

	_index_skeleton_bones()


func _try_load_external_base(p_path: String) -> bool:
	var doc := GLTFDocument.new()
	var state := GLTFState.new()
	var abs_path := ProjectSettings.globalize_path(p_path)
	if doc.append_from_file(abs_path, state) != OK:
		push_warning("AvatarRig: Failed to load external GLB base rig: %s" % p_path)
		return false
	var scene := doc.generate_scene(state)
	if scene == null:
		push_warning("AvatarRig: GLTF generate_scene returned null for: %s" % p_path)
		return false
	_external_root = scene
	add_child(_external_root)

	skeleton = _find_first_skeleton(_external_root)
	if skeleton == null:
		skeleton = AvatarMeshGenScript.build_skeleton()
		_external_root.add_child(skeleton)
	if skin_res == null:
		skin_res = AvatarMeshGenScript.build_skin(skeleton)
	_enable_shadows_recursive(_external_root)
	return true


func _find_first_skeleton(p_node: Node) -> Skeleton3D:
	if p_node is Skeleton3D:
		return p_node as Skeleton3D
	for child in p_node.get_children():
		var found := _find_first_skeleton(child)
		if found != null:
			return found
	return null


func _enable_shadows_recursive(p_node: Node) -> void:
	if p_node is GeometryInstance3D:
		(p_node as GeometryInstance3D).cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
		(p_node as GeometryInstance3D).extra_cull_margin = 1.2
	for child in p_node.get_children():
		_enable_shadows_recursive(child)


func _index_skeleton_bones() -> void:
	_mapped_bones.clear()
	_rest_positions.clear()
	if skeleton == null:
		return
	var lower_lookup := {}
	for i in range(skeleton.get_bone_count()):
		var bname := skeleton.get_bone_name(i)
		lower_lookup[bname.to_lower()] = i
		_rest_positions[i] = skeleton.get_bone_rest(i).origin

	for canonical in BONE_ALIASES.keys():
		var aliases: Array = BONE_ALIASES[canonical]
		for alias in aliases:
			if lower_lookup.has(alias):
				_mapped_bones[canonical] = lower_lookup[alias]
				break


func _sync_all_slots() -> void:
	if skeleton == null:
		return
	for slot_name in AvatarConfigScript.SLOT_NAMES:
		var slot_cfg: Dictionary = config.slots.get(slot_name, {"mesh_id": "none", "glb_path": ""})
		var mesh_id := str(slot_cfg.get("mesh_id", "none"))
		var glb_path := str(slot_cfg.get("glb_path", ""))
		var key := "%s|%s" % [mesh_id, glb_path]
		if _slot_keys.get(slot_name, "") == key:
			continue
		_slot_keys[slot_name] = key

		if _slot_nodes.has(slot_name):
			var old_node: Node = _slot_nodes[slot_name]
			if old_node != null and is_instance_valid(old_node):
				old_node.queue_free()
			_slot_nodes.erase(slot_name)
			_slot_zones.erase(slot_name)

		if not glb_path.is_empty():
			var attach := _load_custom_glb_slot(slot_name, glb_path)
			if attach != null:
				_slot_nodes[slot_name] = attach
				_slot_zones[slot_name] = PackedStringArray(["primary"])
				continue

		if mesh_id == "none" or mesh_id.is_empty():
			continue

		var built: Dictionary = AvatarMeshGenScript.build_slot_mesh(slot_name, mesh_id)
		if built.is_empty() or not built.has("mesh"):
			continue

		var mi := MeshInstance3D.new()
		mi.name = "Slot_%s" % slot_name
		mi.mesh = built["mesh"]
		if _last_base_mode == "procedural" and skin_res != null:
			mi.skin = skin_res
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
		mi.extra_cull_margin = 1.2
		skeleton.add_child(mi)
		mi.skeleton = NodePath("..")
		_slot_nodes[slot_name] = mi
		_slot_zones[slot_name] = built["zones"]


func _load_custom_glb_slot(p_slot_name: String, p_glb_path: String) -> Node3D:
	var doc := GLTFDocument.new()
	var state := GLTFState.new()
	var abs_path := ProjectSettings.globalize_path(p_glb_path)
	if doc.append_from_file(abs_path, state) != OK:
		push_warning("AvatarRig: Failed to load custom GLB for slot '%s': %s" % [p_slot_name, p_glb_path])
		return null
	var scene := doc.generate_scene(state)
	if scene == null:
		return null

	var canonical_bone := str(SLOT_MOUNT_BONES.get(p_slot_name, "UpperChest"))
	var bidx := get_bone_index(canonical_bone)
	var attach := BoneAttachment3D.new()
	attach.name = "Attach_%s" % p_slot_name
	if bidx >= 0:
		attach.bone_name = skeleton.get_bone_name(bidx)
	skeleton.add_child(attach)
	attach.add_child(scene)
	_enable_shadows_recursive(scene)
	return attach


func get_slot_zones(p_slot_name: String) -> PackedStringArray:
	return _slot_zones.get(p_slot_name, PackedStringArray())


func get_slot_node(p_slot_name: String) -> Node:
	return _slot_nodes.get(p_slot_name, null)


func _apply_body_proportions_and_morphs() -> void:
	if skeleton == null:
		return

	var h := float(config.body.get("height", 1.85))
	var h_scale := h / 1.85
	var limb_delta := (float(config.body.get("limb_length", 0.5)) - 0.5) * 0.24
	var shoulder_delta := (float(config.body.get("shoulder_width", 0.5)) - 0.5) * 0.36
	var head_sc := lerpf(0.84, 1.20, float(config.body.get("head_scale", 0.5)))
	var posture_pitch := (float(config.body.get("posture", 0.5)) - 0.5) * 0.14

	scale = Vector3(h_scale, h_scale, h_scale)

	for i in range(skeleton.get_bone_count()):
		skeleton.set_bone_pose_scale(i, Vector3.ONE)
		if _rest_positions.has(i):
			skeleton.set_bone_pose_position(i, _rest_positions[i])

	var hips_idx := get_bone_index("Hips")
	if hips_idx >= 0 and _rest_positions.has(hips_idx):
		var leg_scale := 1.0 + limb_delta
		for leg_bone in ["LeftUpperLeg", "RightUpperLeg"]:
			var idx := get_bone_index(leg_bone)
			if idx >= 0:
				skeleton.set_bone_pose_scale(idx, Vector3(1.0, leg_scale, 1.0))
		var base_hip: Vector3 = _rest_positions[hips_idx]
		skeleton.set_bone_pose_position(hips_idx, base_hip + Vector3(0.0, base_hip.y * limb_delta * 0.90, 0.0))

	var arm_scale := 1.0 + limb_delta
	for arm_bone in ["LeftUpperArm", "RightUpperArm"]:
		var idx := get_bone_index(arm_bone)
		if idx >= 0:
			skeleton.set_bone_pose_scale(idx, Vector3(1.0, arm_scale, 1.0))

	for sh_bone in ["LeftShoulder", "RightShoulder"]:
		var idx := get_bone_index(sh_bone)
		if idx >= 0 and _rest_positions.has(idx):
			var sign_x := 1.0 if sh_bone.begins_with("Right") else -1.0
			var base_sh: Vector3 = _rest_positions[idx]
			skeleton.set_bone_pose_position(idx, base_sh + Vector3(sign_x * shoulder_delta * 0.14, 0.0, 0.0))

	var spine_idx := get_bone_index("Spine")
	if spine_idx >= 0:
		skeleton.set_bone_pose_rotation(spine_idx, Quaternion.from_euler(Vector3(posture_pitch, 0.0, 0.0)))

	var head_idx := get_bone_index("Head")
	if head_idx >= 0:
		skeleton.set_bone_pose_scale(head_idx, Vector3(head_sc, head_sc, head_sc))

	if base_mesh_instance != null and base_mesh_instance.mesh != null:
		_apply_blend_shapes_to_mesh(base_mesh_instance)


func _apply_blend_shapes_to_mesh(p_mi: MeshInstance3D) -> void:
	if p_mi == null or p_mi.mesh == null:
		return
	var muscle := float(config.body.get("muscle_mass", 0.45))
	var build := float(config.body.get("build", 0.50))
	var whr := float(config.body.get("waist_hip_ratio", 0.50))

	var jaw_w := float(config.face.get("jaw_width", 0.50))
	var jaw_h := float(config.face.get("jaw_height", 0.50))
	var cheek := float(config.face.get("cheek_prominence", 0.50))
	var nose_l := float(config.face.get("nose_length", 0.50))
	var nose_w := float(config.face.get("nose_width", 0.50))
	var brow_r := float(config.face.get("brow_ridge", 0.50))
	var brow_t := float(config.face.get("brow_tilt", 0.50))

	var bulk_pos := clampf((muscle - 0.35) * 1.15 + (build - 0.50) * 0.9, 0.0, 1.4)
	var slender_pos := clampf((0.50 - build) * 1.4 + (0.35 - muscle) * 0.5, 0.0, 1.3)

	var weights := {
		"muscle_mass": bulk_pos,
		"build_slender": slender_pos,
		"waist_hip_wide": clampf((whr - 0.5) * 2.0, 0.0, 1.2),
		"waist_hip_narrow": clampf((0.5 - whr) * 2.0, 0.0, 1.2),
		"jaw_wide": clampf((jaw_w - 0.5) * 2.0, 0.0, 1.2),
		"jaw_narrow": clampf((0.5 - jaw_w) * 2.0, 0.0, 1.2),
		"jaw_long": clampf((jaw_h - 0.5) * 2.0, 0.0, 1.2),
		"jaw_short": clampf((0.5 - jaw_h) * 2.0, 0.0, 1.2),
		"cheek_high": clampf((cheek - 0.5) * 2.0, 0.0, 1.2),
		"cheek_flat": clampf((0.5 - cheek) * 2.0, 0.0, 1.2),
		"nose_long": clampf((nose_l - 0.5) * 2.0, 0.0, 1.2),
		"nose_short": clampf((0.5 - nose_l) * 2.0, 0.0, 1.2),
		"nose_wide": clampf((nose_w - 0.5) * 2.0, 0.0, 1.2),
		"nose_narrow": clampf((0.5 - nose_w) * 2.0, 0.0, 1.2),
		"brow_heavy": clampf((brow_r - 0.5) * 2.0, 0.0, 1.2),
		"brow_soft": clampf((0.5 - brow_r) * 2.0, 0.0, 1.2),
		"brow_angry": clampf((0.5 - brow_t) * 2.0, 0.0, 1.2),
		"brow_raised": clampf((brow_t - 0.5) * 2.0, 0.0, 1.2),
	}

	for bs_name in weights.keys():
		var bs_idx: int = p_mi.find_blend_shape_by_name(bs_name)
		if bs_idx >= 0:
			p_mi.set_blend_shape_value(bs_idx, float(weights[bs_name]))


func _apply_all_materials() -> void:
	# Ensure every zone material is up to date
	for zone in AvatarConfigScript.MATERIAL_ZONES:
		var spec: Dictionary = config.materials.get(zone, {})
		material_lib.get_or_update_zone_material(zone, spec)

	# Base humanoid body surfaces (0: skin, 1: eyes)
	if base_mesh_instance != null and base_mesh_instance.mesh != null:
		var skin_mat := material_lib.get_or_update_zone_material("skin", config.materials.get("skin", {}))
		var eye_mat := material_lib.get_or_update_zone_material("eyes", config.materials.get("eyes", {}))
		if base_mesh_instance.get_surface_override_material_count() > 0:
			base_mesh_instance.set_surface_override_material(0, skin_mat)
		if base_mesh_instance.get_surface_override_material_count() > 1:
			base_mesh_instance.set_surface_override_material(1, eye_mat)

	# Modular wardrobe/gear slots
	for slot_name in _slot_nodes.keys():
		var node: Node = _slot_nodes[slot_name]
		if not (node is MeshInstance3D):
			continue
		var mi := node as MeshInstance3D
		var zones: PackedStringArray = _slot_zones.get(slot_name, PackedStringArray())
		var ov: Dictionary = config.slot_overrides.get(slot_name, {})
		var use_ov := bool(ov.get("enabled", false))
		var ov_mat: StandardMaterial3D = null
		if use_ov:
			ov_mat = material_lib.get_or_update_slot_material(slot_name, ov)

		for s_idx in range(mi.get_surface_override_material_count()):
			var zone := zones[s_idx] if s_idx < zones.size() else "primary"
			if use_ov and zone != "emissive_fx":
				mi.set_surface_override_material(s_idx, ov_mat)
			else:
				var z_mat := material_lib.get_or_update_zone_material(zone, config.materials.get(zone, {}))
				mi.set_surface_override_material(s_idx, z_mat)


func export_to_glb(p_path: String) -> Error:
	var doc := GLTFDocument.new()
	var state := GLTFState.new()
	var abs_path := ProjectSettings.globalize_path(p_path)
	var dir_path := abs_path.get_base_dir()
	if not dir_path.is_empty():
		DirAccess.make_dir_recursive_absolute(dir_path)
	var err := doc.append_from_scene(self, state)
	if err != OK:
		return err
	return doc.write_to_filesystem(state, abs_path)
