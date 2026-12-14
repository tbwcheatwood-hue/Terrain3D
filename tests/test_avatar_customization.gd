extends SceneTree

const AvatarConfigScript = preload("res://demo/avatar/AvatarConfig.gd")
const AvatarRigScript = preload("res://demo/avatar/AvatarRig.gd")


func _init() -> void:
	call_deferred("_run")


func _run() -> void:
	AvatarConfigScript.ensure_default_presets()
	var rig: AvatarRig = AvatarRigScript.new()
	root.add_child(rig)
	await process_frame

	assert(rig.get_skeleton() != null and rig.get_skeleton().get_bone_count() == 22, "Missing 22-bone skeleton")

	# 1. Exhaustively test every wardrobe slot and mesh option
	var total_slot_variants := 0
	var cfg := rig.config.duplicate_config()
	for slot_name in AvatarConfigScript.SLOT_NAMES:
		var opts: Array = AvatarConfigScript.SLOT_OPTIONS[slot_name]
		for mesh_id in opts:
			cfg.slots[slot_name] = {"mesh_id": str(mesh_id), "glb_path": ""}
			rig.apply_config(cfg)
			var slot_node := rig.get_slot_node(slot_name)
			if mesh_id == "none":
				assert(slot_node == null, "Expected null node for slot %s=none" % slot_name)
			else:
				assert(slot_node is MeshInstance3D, "Expected MeshInstance3D for %s=%s" % [slot_name, mesh_id])
				var mi := slot_node as MeshInstance3D
				assert(mi.mesh != null and mi.mesh.get_surface_count() >= 1, "Invalid mesh for %s=%s" % [slot_name, mesh_id])
				assert(mi.skin == rig.skin_res, "Slot %s=%s not skinned to rig skin" % [slot_name, mesh_id])
				total_slot_variants += 1

	# 2. Test body & face morphing + finite bone transforms
	for k in cfg.body.keys():
		if k == "height":
			cfg.body[k] = 2.12
		else:
			cfg.body[k] = 0.88
	for k in cfg.face.keys():
		cfg.face[k] = 0.85
	rig.apply_config(cfg)
	var dims := rig.get_capsule_dimensions()
	assert(absf(dims.y - 2.12) < 0.01 and dims.x > 0.38, "Capsule dims failed to scale with height")
	var bs_jaw: int = rig.base_mesh_instance.find_blend_shape_by_name("jaw_wide")
	assert(bs_jaw >= 0 and rig.base_mesh_instance.get_blend_shape_value(bs_jaw) > 0.6, "Face jaw_wide blendshape inactive")
	for b in range(rig.get_skeleton().get_bone_count()):
		var t: Transform3D = rig.get_skeleton().get_bone_pose(b)
		assert(t.origin.is_finite() and t.basis.is_finite(), "Non-finite bone pose on bone %d" % b)

	# 3. Test all 6 PBR surface patterns + zone colors + per-slot override
	for pat in AvatarConfigScript.PATTERNS:
		cfg.materials["primary"]["pattern"] = pat
		cfg.materials["primary"]["color"] = "#d44028"
		cfg.materials["primary"]["metallic"] = 0.72
		cfg.materials["primary"]["roughness"] = 0.28
		cfg.materials["primary"]["emissive_color"] = "#ff8833"
		cfg.materials["primary"]["emissive_energy"] = 1.4
		rig.apply_config(cfg)
		var mat := rig.material_lib.get_or_update_zone_material("primary", cfg.materials["primary"])
		assert(mat != null and mat.albedo_texture != null and mat.normal_texture != null, "Missing PBR textures for pattern %s" % pat)

	cfg.slots["top"] = {"mesh_id": "chest_armor", "glb_path": ""}
	cfg.slot_overrides["top"]["enabled"] = true
	cfg.slot_overrides["top"]["color"] = "#00ffcc"
	cfg.slot_overrides["top"]["pattern"] = "glowing"
	rig.apply_config(cfg)
	var top_mi := rig.get_slot_node("top") as MeshInstance3D
	assert(top_mi != null, "Expected top MeshInstance3D")
	var top_mat := top_mi.get_surface_override_material(0) as StandardMaterial3D
	assert(top_mat != null and top_mat.albedo_color.is_equal_approx(Color.html("#00ffcc")), "Per-slot material override failed")

	# 4. Preset JSON serialization, load presets, randomize, and GLB custom slot + base export/import
	for preset_file in ["vanguard.json", "valkyrie.json", "sentinel.json", "nomad.json"]:
		var p_cfg := AvatarConfigScript.new()
		assert(p_cfg.load_from_file("res://avatars/%s" % preset_file) == OK, "Failed loading preset %s" % preset_file)
		rig.apply_config(p_cfg)

	cfg.randomize(1337)
	var tmp_json := "/tmp/test_avatar_roundtrip.json"
	assert(cfg.save_to_file(tmp_json) == OK, "Failed saving temp JSON")
	var reloaded := AvatarConfigScript.new()
	assert(reloaded.load_from_file(tmp_json) == OK, "Failed reloading temp JSON")
	assert(reloaded.avatar_name == cfg.avatar_name, "JSON roundtrip avatar_name mismatch")
	assert(absf(float(reloaded.body["height"]) - float(cfg.body["height"])) < 0.001, "JSON roundtrip height mismatch")
	assert(reloaded.slots["back"]["mesh_id"] == cfg.slots["back"]["mesh_id"], "JSON roundtrip slot mismatch")
	DirAccess.remove_absolute(tmp_json)

	var tmp_glb := "/tmp/test_avatar_export_p2.glb"
	rig.apply_config(reloaded)
	assert(rig.export_to_glb(tmp_glb) == OK, "GLB export failed")
	reloaded.slots["back"]["glb_path"] = tmp_glb
	rig.apply_config(reloaded)
	assert(rig.get_slot_node("back") is BoneAttachment3D, "Custom GLB slot failed to mount as BoneAttachment3D")
	DirAccess.remove_absolute(tmp_glb)

	rig.queue_free()
	await process_frame

	print("AVATAR_CUSTOMIZATION_PASS slots=%d patterns=%d" % [total_slot_variants, AvatarConfigScript.PATTERNS.size()])
	quit(0)
