class_name AvatarWardrobeBuilder
extends RefCounted

const MeshGen = preload("res://demo/avatar/AvatarMeshGenerator.gd")


static func build_slot(p_slot_name: String, p_mesh_id: String) -> Dictionary:
	if p_mesh_id == "none" or p_mesh_id.is_empty():
		return {}
	match p_slot_name:
		"hair":
			return _build_hair(p_mesh_id)
		"facial_hair":
			return _build_facial_hair(p_mesh_id)
		"headgear":
			return _build_headgear(p_mesh_id)
		"top":
			return _build_top(p_mesh_id)
		"bottom":
			return _build_bottom(p_mesh_id)
		"footwear":
			return _build_footwear(p_mesh_id)
		"back":
			return _build_back(p_mesh_id)
		"accessory":
			return _build_accessory(p_mesh_id)
	return {}


static func _finalize_mesh(p_surfaces: Array) -> Dictionary:
	var mesh := ArrayMesh.new()
	var zones := PackedStringArray()
	for entry in p_surfaces:
		var builder = entry["builder"]
		if builder.verts.is_empty():
			continue
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, builder.build_arrays())
		zones.append(str(entry["zone"]))
	if zones.is_empty():
		return {}
	return {"mesh": mesh, "zones": zones}


static func _build_hair(p_id: String) -> Dictionary:
	var S := MeshGen.SkinnedSurfaceBuilder
	var b := S.new()
	var hc := MeshGen.get_rest_world_positions()[5] + Vector3(0.0, 0.095, -0.008)

	match p_id:
		"buzz":
			b.add_ellipsoid(hc + Vector3(0.0, 0.024, 0.012), Vector3(0.091, 0.098, 0.100), 5, 1.0, 0, 0.0, 10, 14, Basis.IDENTITY,
				func(u: Vector3, lp: Vector3) -> Vector3:
					if u.y < -0.15 or u.z < -0.58:
						return lp * 0.72
					return lp
			)
		"short_swept":
			b.add_ellipsoid(hc + Vector3(0.0, 0.032, 0.010), Vector3(0.096, 0.104, 0.108), 5, 1.0, 0, 0.0, 10, 14, Basis.IDENTITY,
				func(u: Vector3, lp: Vector3) -> Vector3:
					if u.y < -0.20 or (u.z < -0.45 and u.y < 0.25):
						return Vector3(lp.x * 0.70, lp.y * 0.70, maxf(lp.z, -0.04))
					return lp
			)
			# Swept front crest
			b.add_ellipsoid(hc + Vector3(0.012, 0.095, -0.052), Vector3(0.056, 0.038, 0.068), 5, 1.0, 0, 0.0, 8, 10, Basis.from_euler(Vector3(0.32, 0.22, -0.15)))
		"ponytail":
			b.add_ellipsoid(hc + Vector3(0.0, 0.028, 0.012), Vector3(0.095, 0.102, 0.106), 5, 1.0, 0, 0.0, 10, 14, Basis.IDENTITY,
				func(u: Vector3, lp: Vector3) -> Vector3:
					if u.y < -0.15 or (u.z < -0.48 and u.y < 0.30):
						return Vector3(lp.x * 0.68, lp.y * 0.68, maxf(lp.z, -0.03))
					return lp
			)
			# Tied tail hanging back
			b.add_loft([
				{"center": hc + Vector3(0.0, 0.055, 0.102), "rx": 0.022, "rz": 0.022, "bones": [[5, 1.0]]},
				{"center": hc + Vector3(0.0, 0.020, 0.155), "rx": 0.040, "rz": 0.038, "bones": [[5, 0.7], [4, 0.3]]},
				{"center": hc + Vector3(0.0, -0.105, 0.175), "rx": 0.034, "rz": 0.032, "bones": [[4, 0.6], [3, 0.4]]},
				{"center": hc + Vector3(0.0, -0.240, 0.165), "rx": 0.014, "rz": 0.014, "bones": [[3, 0.7], [2, 0.3]]},
			], 10, true, true)
		"spiky":
			b.add_ellipsoid(hc + Vector3(0.0, 0.030, 0.014), Vector3(0.095, 0.100, 0.105), 5, 1.0, 0, 0.0, 8, 12, Basis.IDENTITY,
				func(u: Vector3, lp: Vector3) -> Vector3:
					if u.y < -0.18 or u.z < -0.52:
						return lp * 0.68
					return lp
			)
			for i in range(9):
				var ang := float(i) * 0.65 - 2.6
				var p_sp := hc + Vector3(sin(ang) * 0.055, 0.095 + cos(ang * 0.5) * 0.022, cos(ang) * 0.055 - 0.01)
				var sp_basis := Basis.from_euler(Vector3(-0.35 + cos(ang) * 0.3, ang, sin(ang) * 0.25))
				b.add_loft([
					{"center": p_sp, "rx": 0.026, "rz": 0.026, "bones": [[5, 1.0]]},
					{"center": p_sp + sp_basis * Vector3(0.0, 0.075, 0.0), "rx": 0.005, "rz": 0.005, "bones": [[5, 1.0]]},
				], 6, false, true)
		"bob":
			b.add_ellipsoid(hc + Vector3(0.0, 0.025, 0.016), Vector3(0.106, 0.115, 0.114), 5, 1.0, 0, 0.0, 10, 16, Basis.IDENTITY,
				func(u: Vector3, lp: Vector3) -> Vector3:
					if u.z < -0.40 and u.y < 0.32:
						return Vector3(lp.x * 0.85, lp.y * 0.72, maxf(lp.z, -0.02))
					if u.y < -0.15:
						return Vector3(lp.x * 1.08, lp.y * 1.45, lp.z * 1.05)
					return lp
			)
		"long_waves":
			b.add_ellipsoid(hc + Vector3(0.0, 0.032, 0.012), Vector3(0.102, 0.108, 0.110), 5, 1.0, 0, 0.0, 10, 14, Basis.IDENTITY,
				func(u: Vector3, lp: Vector3) -> Vector3:
					if u.z < -0.42 and u.y < 0.32:
						return Vector3(lp.x * 0.78, lp.y * 0.72, maxf(lp.z, -0.02))
					return lp
			)
			# Flowing back curtain skinned to Head -> Neck -> UpperChest
			b.add_loft([
				{"center": hc + Vector3(0.0, 0.04, 0.04), "rx": 0.095, "rz": 0.068, "bones": [[5, 1.0]]},
				{"center": hc + Vector3(0.0, -0.10, 0.06), "rx": 0.110, "rz": 0.062, "bones": [[5, 0.5], [4, 0.5]]},
				{"center": hc + Vector3(0.0, -0.26, 0.085), "rx": 0.122, "rz": 0.055, "bones": [[3, 0.65], [4, 0.35]]},
				{"center": hc + Vector3(0.0, -0.40, 0.100), "rx": 0.108, "rz": 0.038, "bones": [[3, 0.5], [2, 0.5]]},
			], 14, true, true)
		"mohawk":
			for k in range(7):
				var t := float(k) / 6.0
				var angle := lerpf(-0.95, 1.35, t)
				var crest := hc + Vector3(0.0, cos(angle) * 0.125 + 0.015, sin(angle) * 0.115)
				b.add_box(crest, Vector3(0.026, 0.068, 0.044), Basis.from_euler(Vector3(-angle * 0.65, 0.0, 0.0)), 5, 1.0)
		_:
			return {}

	return _finalize_mesh([{"builder": b, "zone": "hair"}])


static func _build_facial_hair(p_id: String) -> Dictionary:
	var S := MeshGen.SkinnedSurfaceBuilder
	var b := S.new()
	var hc := MeshGen.get_rest_world_positions()[5] + Vector3(0.0, 0.095, -0.008)

	match p_id:
		"stubble_jaw":
			b.add_ellipsoid(hc + Vector3(0.0, -0.046, -0.034), Vector3(0.072, 0.046, 0.066), 5, 1.0, 0, 0.0, 8, 12, Basis.IDENTITY,
				func(u: Vector3, lp: Vector3) -> Vector3:
					if u.y > 0.25 or u.z > 0.35:
						return lp * 0.60
					return lp
			)
		"goatee":
			b.add_ellipsoid(hc + Vector3(0.0, -0.078, -0.082), Vector3(0.028, 0.034, 0.024), 5, 1.0)
			b.add_box(hc + Vector3(0.0, -0.042, -0.096), Vector3(0.052, 0.010, 0.014), Basis.IDENTITY, 5, 1.0)
		"full_beard":
			b.add_loft([
				{"center": hc + Vector3(0.0, -0.132, -0.058), "rx": 0.036, "rz": 0.034, "bones": [[5, 1.0]]},
				{"center": hc + Vector3(0.0, -0.085, -0.042), "rx": 0.062, "rz": 0.056, "bones": [[5, 1.0]]},
				{"center": hc + Vector3(0.0, -0.035, -0.032), "rx": 0.074, "rz": 0.066, "bones": [[5, 1.0]]},
			], 12, true, true)
			b.add_box(hc + Vector3(0.0, -0.038, -0.098), Vector3(0.062, 0.014, 0.016), Basis.IDENTITY, 5, 1.0)
		"mustache":
			b.add_ellipsoid(hc + Vector3(-0.020, -0.040, -0.096), Vector3(0.026, 0.009, 0.010), 5, 1.0, 0, 0.0, 6, 8, Basis.from_euler(Vector3(0.0, 0.18, 0.22)))
			b.add_ellipsoid(hc + Vector3(0.020, -0.040, -0.096), Vector3(0.026, 0.009, 0.010), 5, 1.0, 0, 0.0, 6, 8, Basis.from_euler(Vector3(0.0, -0.18, -0.22)))
		_:
			return {}

	return _finalize_mesh([{"builder": b, "zone": "hair"}])


static func _build_headgear(p_id: String) -> Dictionary:
	var S := MeshGen.SkinnedSurfaceBuilder
	var shell := S.new()
	var lens := S.new()
	var hc := MeshGen.get_rest_world_positions()[5] + Vector3(0.0, 0.095, -0.008)

	match p_id:
		"visor_goggles":
			shell.add_loft([
				{"center": hc + Vector3(0.0, 0.000, 0.0), "rx": 0.093, "rz": 0.106, "bones": [[5, 1.0]]},
				{"center": hc + Vector3(0.0, 0.028, 0.0), "rx": 0.094, "rz": 0.107, "bones": [[5, 1.0]]},
			], 16, false, false)
			lens.add_box(hc + Vector3(0.0, 0.014, -0.095), Vector3(0.118, 0.036, 0.030), Basis.IDENTITY, 5, 1.0)
			return _finalize_mesh([{"builder": shell, "zone": "gear"}, {"builder": lens, "zone": "emissive_fx"}])
		"aviator_glasses":
			shell.add_box(hc + Vector3(0.0, 0.018, -0.100), Vector3(0.125, 0.006, 0.008), Basis.IDENTITY, 5, 1.0)
			shell.add_box(hc + Vector3(-0.068, 0.018, -0.045), Vector3(0.006, 0.006, 0.105), Basis.IDENTITY, 5, 1.0)
			shell.add_box(hc + Vector3(0.068, 0.018, -0.045), Vector3(0.006, 0.006, 0.105), Basis.IDENTITY, 5, 1.0)
			lens.add_ellipsoid(hc + Vector3(-0.032, 0.008, -0.098), Vector3(0.024, 0.018, 0.006), 5, 1.0)
			lens.add_ellipsoid(hc + Vector3(0.032, 0.008, -0.098), Vector3(0.024, 0.018, 0.006), 5, 1.0)
			return _finalize_mesh([{"builder": shell, "zone": "metal"}, {"builder": lens, "zone": "accent"}])
		"tactical_helmet":
			shell.add_ellipsoid(hc + Vector3(0.0, 0.020, 0.006), Vector3(0.108, 0.124, 0.122), 5, 1.0, 0, 0.0, 12, 16, Basis.IDENTITY,
				func(u: Vector3, lp: Vector3) -> Vector3:
					if u.z < -0.45 and u.y < 0.25 and u.y > -0.45:
						return lp * 0.85
					return lp
			)
			shell.add_box(hc + Vector3(-0.105, -0.005, 0.010), Vector3(0.024, 0.065, 0.055), Basis.IDENTITY, 5, 1.0)
			shell.add_box(hc + Vector3(0.105, -0.005, 0.010), Vector3(0.024, 0.065, 0.055), Basis.IDENTITY, 5, 1.0)
			lens.add_box(hc + Vector3(0.0, 0.015, -0.102), Vector3(0.112, 0.032, 0.028), Basis.IDENTITY, 5, 1.0)
			return _finalize_mesh([{"builder": shell, "zone": "gear"}, {"builder": lens, "zone": "emissive_fx"}])
		"flight_helm":
			shell.add_ellipsoid(hc + Vector3(0.0, 0.016, 0.008), Vector3(0.105, 0.118, 0.124), 5, 1.0, 0, 0.0, 12, 16)
			lens.add_ellipsoid(hc + Vector3(0.0, 0.004, -0.042), Vector3(0.088, 0.068, 0.082), 5, 1.0, 0, 0.0, 8, 12)
			return _finalize_mesh([{"builder": shell, "zone": "primary"}, {"builder": lens, "zone": "emissive_fx"}])
		"circlet":
			shell.add_loft([
				{"center": hc + Vector3(0.0, 0.036, 0.002), "rx": 0.092, "rz": 0.105, "bones": [[5, 1.0]]},
				{"center": hc + Vector3(0.0, 0.056, 0.002), "rx": 0.091, "rz": 0.104, "bones": [[5, 1.0]]},
			], 18, false, false)
			lens.add_ellipsoid(hc + Vector3(0.0, 0.052, -0.102), Vector3(0.018, 0.024, 0.012), 5, 1.0)
			return _finalize_mesh([{"builder": shell, "zone": "metal"}, {"builder": lens, "zone": "emissive_fx"}])
	return {}


static func _build_top(p_id: String) -> Dictionary:
	var S := MeshGen.SkinnedSurfaceBuilder
	var main_b := S.new()
	var sec_b := S.new()
	var acc_b := S.new()
	var wpos := MeshGen.get_rest_world_positions()

	var is_armor := (p_id == "chest_armor")
	var is_jacket := (p_id == "tactical_jacket" or p_id == "hoodie_vest")
	var is_tunic := (p_id == "tunic")
	var pad := 0.024 if is_armor else (0.018 if is_jacket else 0.012)

	var rings := [
		{"center": Vector3(0.0, 0.90, 0.0), "rx": 0.168 + pad, "rz": 0.120 + pad, "bones": [[0, 0.9], [1, 0.1]]},
		{"center": Vector3(0.0, 1.09, 0.0), "rx": 0.145 + pad, "rz": 0.106 + pad, "bones": [[1, 0.85], [0, 0.15]]},
		{"center": Vector3(0.0, 1.25, -0.005), "rx": 0.172 + pad, "rz": 0.125 + pad, "bones": [[2, 0.8], [1, 0.2]]},
		{"center": Vector3(0.0, 1.42, -0.005), "rx": 0.194 + pad, "rz": 0.135 + pad, "bones": [[3, 0.85], [2, 0.15]]},
		{"center": Vector3(0.0, 1.50, 0.0), "rx": 0.155 + pad * 0.7, "rz": 0.108 + pad * 0.7, "bones": [[3, 0.9], [4, 0.1]]},
	]
	if is_tunic:
		rings.insert(0, {"center": Vector3(0.0, 0.72, 0.0), "rx": 0.220, "rz": 0.165, "bones": [[0, 1.0]]})
	main_b.add_loft(rings, 18, true, true)

	# Collar / Hood
	if p_id in ["flight_suit", "tactical_jacket", "chest_armor"]:
		sec_b.add_loft([
			{"center": Vector3(0.0, 1.49, 0.0), "rx": 0.078, "rz": 0.078, "bones": [[3, 0.6], [4, 0.4]]},
			{"center": Vector3(0.0, 1.57, 0.004), "rx": 0.082, "rz": 0.082, "bones": [[4, 0.8], [3, 0.2]]},
		], 14, false, false)
	elif p_id == "hoodie_vest":
		sec_b.add_ellipsoid(Vector3(0.0, 1.54, 0.058), Vector3(0.110, 0.068, 0.082), 4, 0.6, 3, 0.4, 8, 12)

	# Sleeves
	for side_idx in range(2):
		var sh_b := 10 if side_idx == 1 else 6
		var ua_b := 11 if side_idx == 1 else 7
		var la_b := 12 if side_idx == 1 else 8
		var hd_b := 13 if side_idx == 1 else 9
		var ua_p := wpos[ua_b]
		var la_p := wpos[la_b]
		var hd_p := wpos[hd_b]

		if is_armor:
			# Armored pauldron shoulder plates
			sec_b.add_ellipsoid(ua_p + Vector3(0.0, 0.028, 0.0), Vector3(0.088, 0.078, 0.084), ua_b, 0.7, sh_b, 0.3, 8, 12)
		if p_id != "hoodie_vest":
			var sleeve_end := ua_p.lerp(la_p, 0.65) if is_tunic else la_p.lerp(hd_p, 0.85)
			var end_b := ua_b if is_tunic else la_b
			var s_pad := 0.014 if is_jacket else 0.009
			main_b.add_loft([
				{"center": ua_p, "rx": 0.064 + s_pad, "rz": 0.062 + s_pad, "bones": [[ua_b, 0.85], [sh_b, 0.15]]},
				{"center": la_p, "rx": 0.049 + s_pad, "rz": 0.049 + s_pad, "bones": [[la_b, 0.55], [ua_b, 0.45]]},
				{"center": sleeve_end, "rx": 0.040 + s_pad, "rz": 0.038 + s_pad, "bones": [[end_b, 0.85], [hd_b, 0.15]]},
			], 12, true, true)

	# Chest emblem / armor core / racing stripe accent
	if is_armor:
		acc_b.add_ellipsoid(Vector3(0.0, 1.35, -0.145), Vector3(0.042, 0.042, 0.024), 3, 1.0, 0, 0.0, 8, 10)
		sec_b.add_box(Vector3(0.0, 1.33, -0.125), Vector3(0.24, 0.18, 0.04), Basis.IDENTITY, 3, 0.8, 2, 0.2)
	else:
		acc_b.add_box(Vector3(0.0, 1.33, -0.128), Vector3(0.048, 0.26, 0.025), Basis.IDENTITY, 3, 0.6, 2, 0.4)
		acc_b.add_box(Vector3(0.0, 1.33, 0.118), Vector3(0.065, 0.24, 0.025), Basis.IDENTITY, 3, 0.6, 2, 0.4)

	var acc_zone := "emissive_fx" if is_armor else "accent"
	return _finalize_mesh([
		{"builder": main_b, "zone": "primary"},
		{"builder": sec_b, "zone": "metal" if is_armor else "secondary"},
		{"builder": acc_b, "zone": acc_zone},
	])


static func _build_bottom(p_id: String) -> Dictionary:
	var S := MeshGen.SkinnedSurfaceBuilder
	var main_b := S.new()
	var sec_b := S.new()
	var wpos := MeshGen.get_rest_world_positions()

	var is_shorts := (p_id == "shorts")
	var is_cargo := (p_id == "cargo_pants")
	var is_greaves := (p_id == "armored_greaves")
	var pad := 0.018 if is_cargo else (0.015 if is_greaves else 0.010)

	# Pelvis brief
	main_b.add_loft([
		{"center": Vector3(0.0, 0.84, 0.0), "rx": 0.155 + pad, "rz": 0.110 + pad, "bones": [[0, 1.0]]},
		{"center": Vector3(0.0, 0.97, 0.0), "rx": 0.170 + pad, "rz": 0.122 + pad, "bones": [[0, 0.9], [1, 0.1]]},
	], 16, true, true)

	for side_idx in range(2):
		var ul_b := 18 if side_idx == 1 else 14
		var ll_b := 19 if side_idx == 1 else 15
		var ft_b := 20 if side_idx == 1 else 16
		var ul_p := wpos[ul_b]
		var ll_p := wpos[ll_b]
		var ft_p := wpos[ft_b]

		if is_shorts:
			main_b.add_loft([
				{"center": ul_p + Vector3(0.0, 0.03, 0.0), "rx": 0.095 + pad, "rz": 0.095 + pad, "bones": [[ul_b, 0.75], [0, 0.25]]},
				{"center": ul_p.lerp(ll_p, 0.58), "rx": 0.088 + pad, "rz": 0.088 + pad, "bones": [[ul_b, 1.0]]},
			], 12, true, true)
		else:
			main_b.add_loft([
				{"center": ul_p + Vector3(0.0, 0.03, 0.0), "rx": 0.094 + pad, "rz": 0.094 + pad, "bones": [[ul_b, 0.75], [0, 0.25]]},
				{"center": ul_p.lerp(ll_p, 0.48), "rx": 0.084 + pad, "rz": 0.086 + pad, "bones": [[ul_b, 1.0]]},
				{"center": ll_p, "rx": 0.065 + pad, "rz": 0.068 + pad, "bones": [[ll_b, 0.55], [ul_b, 0.45]]},
				{"center": ll_p.lerp(ft_p, 0.65), "rx": 0.062 + pad, "rz": 0.064 + pad, "bones": [[ll_b, 0.95], [ft_b, 0.05]]},
				{"center": ft_p + Vector3(0.0, 0.04, 0.0), "rx": 0.052 + pad, "rz": 0.054 + pad, "bones": [[ft_b, 0.7], [ll_b, 0.3]]},
			], 12, true, true)

			if is_cargo:
				var sx := 1.0 if side_idx == 1 else -1.0
				sec_b.add_box(ul_p.lerp(ll_p, 0.52) + Vector3(sx * 0.085, 0.0, 0.0), Vector3(0.035, 0.12, 0.095), Basis.IDENTITY, ul_b, 1.0)
			elif is_greaves:
				sec_b.add_ellipsoid(ll_p + Vector3(0.0, 0.01, -0.065), Vector3(0.052, 0.058, 0.035), ll_b, 0.7, ul_b, 0.3, 6, 8)
				sec_b.add_box(ll_p.lerp(ft_p, 0.45) + Vector3(0.0, 0.0, -0.058), Vector3(0.072, 0.24, 0.032), Basis.IDENTITY, ll_b, 1.0)

	var sec_zone := "metal" if is_greaves else "secondary"
	return _finalize_mesh([{"builder": main_b, "zone": "secondary" if not is_greaves else "primary"}, {"builder": sec_b, "zone": sec_zone}])


static func _build_footwear(p_id: String) -> Dictionary:
	var S := MeshGen.SkinnedSurfaceBuilder
	var main_b := S.new()
	var sole_b := S.new()
	var fx_b := S.new()
	var wpos := MeshGen.get_rest_world_positions()

	var is_thruster := (p_id == "thruster_boots")
	var is_sneaker := (p_id == "sneakers")
	var shaft_h := 0.06 if is_sneaker else 0.20

	for side_idx in range(2):
		var ll_b := 19 if side_idx == 1 else 15
		var ft_b := 20 if side_idx == 1 else 16
		var to_b := 21 if side_idx == 1 else 17
		var ft_p := wpos[ft_b]
		var to_p := wpos[to_b]

		# Boot upper + shaft
		main_b.add_loft([
			{"center": ft_p + Vector3(0.0, -0.03, -0.01), "rx": 0.056, "rz": 0.064, "bones": [[ft_b, 0.85], [ll_b, 0.15]]},
			{"center": ft_p + Vector3(0.0, shaft_h * 0.5, 0.0), "rx": 0.058, "rz": 0.062, "bones": [[ll_b, 0.75], [ft_b, 0.25]]},
			{"center": ft_p + Vector3(0.0, shaft_h, 0.0), "rx": 0.064, "rz": 0.066, "bones": [[ll_b, 0.95], [ft_b, 0.05]]},
		], 12, true, true)
		# Toe box
		main_b.add_ellipsoid(ft_p + Vector3(0.0, -0.036, -0.042), Vector3(0.050, 0.036, 0.086), ft_b, 0.75, to_b, 0.25, 8, 10)
		# Rugged sole
		sole_b.add_box(ft_p.lerp(to_p, 0.40) + Vector3(0.0, -0.046, -0.015), Vector3(0.098, 0.024, 0.235), Basis.IDENTITY, ft_b, 0.75, to_b, 0.25)

		if is_thruster:
			var sx := 1.0 if side_idx == 1 else -1.0
			sole_b.add_box(ft_p + Vector3(sx * 0.056, 0.045, 0.042), Vector3(0.030, 0.095, 0.048), Basis.from_euler(Vector3(0.25, 0.0, 0.0)), ft_b, 0.5, ll_b, 0.5)
			fx_b.add_ellipsoid(ft_p + Vector3(sx * 0.056, -0.005, 0.055), Vector3(0.016, 0.016, 0.016), ft_b, 0.5, ll_b, 0.5, 6, 8)
		elif p_id == "armored_sabaton":
			sole_b.add_box(ft_p + Vector3(0.0, 0.08, -0.048), Vector3(0.084, 0.16, 0.028), Basis.IDENTITY, ll_b, 0.7, ft_b, 0.3)

	var mats := [
		{"builder": main_b, "zone": "secondary" if not is_sneaker else "primary"},
		{"builder": sole_b, "zone": "metal" if p_id == "armored_sabaton" else "gear"},
	]
	if is_thruster:
		mats.append({"builder": fx_b, "zone": "emissive_fx"})
	return _finalize_mesh(mats)


static func _build_back(p_id: String) -> Dictionary:
	var S := MeshGen.SkinnedSurfaceBuilder
	var main_b := S.new()
	var sec_b := S.new()
	var fx_b := S.new()
	var uc := MeshGen.get_rest_world_positions()[3]

	match p_id:
		"jetpack":
			# Central chassis + shoulder harness
			main_b.add_box(uc + Vector3(0.0, -0.06, 0.165), Vector3(0.22, 0.30, 0.11), Basis.IDENTITY, 3, 0.75, 2, 0.25)
			sec_b.add_box(uc + Vector3(0.0, -0.05, 0.02), Vector3(0.24, 0.16, 0.24), Basis.IDENTITY, 3, 0.75, 2, 0.25)
			for sx: float in [-1.0, 1.0]:
				sec_b.add_loft([
					{"center": uc + Vector3(sx * 0.105, -0.24, 0.195), "rx": 0.052, "rz": 0.052, "bones": [[3, 0.8], [2, 0.2]]},
					{"center": uc + Vector3(sx * 0.105, -0.18, 0.185), "rx": 0.042, "rz": 0.042, "bones": [[3, 0.8], [2, 0.2]]},
					{"center": uc + Vector3(sx * 0.105, 0.06, 0.185), "rx": 0.056, "rz": 0.056, "bones": [[3, 0.9], [2, 0.1]]},
					{"center": uc + Vector3(sx * 0.105, 0.12, 0.185), "rx": 0.040, "rz": 0.040, "bones": [[3, 1.0]]},
				], 12, true, true)
				fx_b.add_ellipsoid(uc + Vector3(sx * 0.105, -0.248, 0.195), Vector3(0.036, 0.018, 0.036), 3, 0.8, 2, 0.2, 6, 8)
			return _finalize_mesh([
				{"builder": main_b, "zone": "gear"},
				{"builder": sec_b, "zone": "metal"},
				{"builder": fx_b, "zone": "emissive_fx"},
			])
		"aero_wings":
			sec_b.add_box(uc + Vector3(0.0, -0.04, 0.15), Vector3(0.14, 0.24, 0.08), Basis.IDENTITY, 3, 0.8, 2, 0.2)
			for sx: float in [-1.0, 1.0]:
				var w_basis := Basis.from_euler(Vector3(0.15, -sx * 0.28, sx * 0.22))
				main_b.add_box(uc + Vector3(sx * 0.48, 0.04, 0.26), Vector3(0.84, 0.026, 0.24), w_basis, 3, 0.9, 2, 0.1)
				main_b.add_box(uc + Vector3(sx * 0.36, -0.10, 0.24), Vector3(0.56, 0.020, 0.14), w_basis, 3, 0.85, 2, 0.15)
				fx_b.add_box(uc + Vector3(sx * 0.54, 0.04, 0.36), Vector3(0.70, 0.016, 0.032), w_basis, 3, 0.9, 2, 0.1)
			return _finalize_mesh([
				{"builder": main_b, "zone": "primary"},
				{"builder": sec_b, "zone": "metal"},
				{"builder": fx_b, "zone": "emissive_fx"},
			])
		"angel_wings":
			sec_b.add_box(uc + Vector3(0.0, -0.03, 0.14), Vector3(0.12, 0.16, 0.06), Basis.IDENTITY, 3, 0.85, 2, 0.15)
			for sx: float in [-1.0, 1.0]:
				for f in range(8):
					var t := float(f) / 7.0
					var f_len: float = lerpf(0.75, 0.36, t)
					var rot_z: float = sx * lerpf(0.45, -0.75, t)
					var f_basis := Basis.from_euler(Vector3(0.22, -sx * 0.18, rot_z))
					var origin := uc + Vector3(sx * lerpf(0.12, 0.42, t), lerpf(0.12, -0.12, t), 0.19 + t * 0.04)
					main_b.add_ellipsoid(origin + f_basis * Vector3(sx * f_len * 0.45, 0.0, 0.0), Vector3(f_len * 0.52, 0.055, 0.016), 3, 0.9, 2, 0.1, 6, 8, f_basis)
				fx_b.add_ellipsoid(uc + Vector3(sx * 0.25, 0.12, 0.20), Vector3(0.18, 0.025, 0.015), 3, 1.0, 0, 0.0, 6, 8, Basis.from_euler(Vector3(0.2, 0.0, sx * 0.3)))
			return _finalize_mesh([
				{"builder": main_b, "zone": "accent"},
				{"builder": sec_b, "zone": "metal"},
				{"builder": fx_b, "zone": "emissive_fx"},
			])
		"cape":
			# Multi-ring flexible cape skinned down UpperChest -> Chest -> Spine -> Hips
			main_b.add_loft([
				{"center": Vector3(0.0, 0.18, 0.28), "rx": 0.44, "rz": 0.022, "bones": [[0, 0.7], [1, 0.3]]},
				{"center": Vector3(0.0, 0.58, 0.22), "rx": 0.38, "rz": 0.022, "bones": [[0, 0.85], [1, 0.15]]},
				{"center": Vector3(0.0, 0.96, 0.18), "rx": 0.32, "rz": 0.022, "bones": [[1, 0.6], [2, 0.4]]},
				{"center": Vector3(0.0, 1.28, 0.15), "rx": 0.26, "rz": 0.020, "bones": [[2, 0.6], [3, 0.4]]},
				{"center": Vector3(0.0, 1.48, 0.12), "rx": 0.20, "rz": 0.020, "bones": [[3, 1.0]]},
			], 12, false, false)
			sec_b.add_ellipsoid(uc + Vector3(-0.14, 0.07, -0.02), Vector3(0.028, 0.028, 0.028), 3, 1.0, 0, 0.0, 6, 8)
			sec_b.add_ellipsoid(uc + Vector3(0.14, 0.07, -0.02), Vector3(0.028, 0.028, 0.028), 3, 1.0, 0, 0.0, 6, 8)
			return _finalize_mesh([{"builder": main_b, "zone": "accent"}, {"builder": sec_b, "zone": "metal"}])
		"backpack":
			main_b.add_box(uc + Vector3(0.0, -0.08, 0.21), Vector3(0.28, 0.36, 0.16), Basis.IDENTITY, 3, 0.65, 2, 0.35)
			sec_b.add_loft([
				{"center": uc + Vector3(-0.16, 0.14, 0.21), "rx": 0.055, "rz": 0.055, "rot_z": PI * 0.5, "bones": [[3, 0.8], [2, 0.2]]},
				{"center": uc + Vector3(0.16, 0.14, 0.21), "rx": 0.055, "rz": 0.055, "rot_z": PI * 0.5, "bones": [[3, 0.8], [2, 0.2]]},
			], 10, true, true)
			fx_b.add_ellipsoid(uc + Vector3(0.0, 0.08, 0.295), Vector3(0.022, 0.022, 0.012), 3, 1.0, 0, 0.0, 6, 8)
			return _finalize_mesh([
				{"builder": main_b, "zone": "gear"},
				{"builder": sec_b, "zone": "secondary"},
				{"builder": fx_b, "zone": "emissive_fx"},
			])
	return {}


static func _build_accessory(p_id: String) -> Dictionary:
	var S := MeshGen.SkinnedSurfaceBuilder
	var main_b := S.new()
	var fx_b := S.new()
	var wpos := MeshGen.get_rest_world_positions()

	match p_id:
		"utility_belt":
			main_b.add_loft([
				{"center": Vector3(0.0, 0.94, 0.0), "rx": 0.182, "rz": 0.132, "bones": [[0, 1.0]]},
				{"center": Vector3(0.0, 1.00, 0.0), "rx": 0.180, "rz": 0.130, "bones": [[0, 1.0]]},
			], 18, false, false)
			for p_pos in [Vector3(-0.18, 0.97, 0.0), Vector3(0.18, 0.97, 0.0), Vector3(-0.10, 0.97, 0.13), Vector3(0.10, 0.97, 0.13)]:
				main_b.add_box(p_pos, Vector3(0.055, 0.075, 0.045), Basis.IDENTITY, 0, 1.0)
			fx_b.add_box(Vector3(0.0, 0.97, -0.136), Vector3(0.068, 0.052, 0.022), Basis.IDENTITY, 0, 1.0)
			return _finalize_mesh([{"builder": main_b, "zone": "gear"}, {"builder": fx_b, "zone": "metal"}])
		"holster_belt":
			main_b.add_loft([
				{"center": Vector3(0.0, 0.92, 0.0), "rx": 0.182, "rz": 0.132, "bones": [[0, 1.0]]},
				{"center": Vector3(0.0, 0.97, 0.0), "rx": 0.180, "rz": 0.130, "bones": [[0, 1.0]]},
			], 18, false, false)
			for side_idx in range(2):
				var sx := 1.0 if side_idx == 1 else -1.0
				var ul_b := 18 if side_idx == 1 else 14
				var ul_p := wpos[ul_b]
				main_b.add_box(ul_p + Vector3(sx * 0.095, -0.14, -0.01), Vector3(0.048, 0.15, 0.075), Basis.IDENTITY, ul_b, 1.0)
				fx_b.add_box(ul_p + Vector3(sx * 0.112, -0.11, -0.02), Vector3(0.020, 0.045, 0.025), Basis.IDENTITY, ul_b, 1.0)
			return _finalize_mesh([{"builder": main_b, "zone": "secondary"}, {"builder": fx_b, "zone": "metal"}])
		"wrist_gauntlets":
			for side_idx in range(2):
				var la_b := 12 if side_idx == 1 else 8
				var hd_b := 13 if side_idx == 1 else 9
				var la_p := wpos[la_b]
				var hd_p := wpos[hd_b]
				main_b.add_loft([
					{"center": la_p.lerp(hd_p, 0.18), "rx": 0.056, "rz": 0.056, "bones": [[la_b, 0.95], [hd_b, 0.05]]},
					{"center": la_p.lerp(hd_p, 0.88), "rx": 0.046, "rz": 0.044, "bones": [[la_b, 0.75], [hd_b, 0.25]]},
				], 12, true, true)
				var sx := 1.0 if side_idx == 1 else -1.0
				fx_b.add_box(la_p.lerp(hd_p, 0.55) + Vector3(sx * 0.048, 0.0, 0.0), Vector3(0.016, 0.10, 0.032), Basis.IDENTITY, la_b, 1.0)
			return _finalize_mesh([{"builder": main_b, "zone": "metal"}, {"builder": fx_b, "zone": "emissive_fx"}])
		"shoulder_pauldron":
			var sh_p := wpos[7]
			main_b.add_ellipsoid(sh_p + Vector3(-0.025, 0.035, 0.0), Vector3(0.110, 0.092, 0.105), 7, 0.7, 6, 0.3, 8, 12, Basis.from_euler(Vector3(0.0, 0.0, 0.22)))
			main_b.add_box(Vector3(0.0, 1.24, 0.0), Vector3(0.32, 0.055, 0.265), Basis.from_euler(Vector3(0.0, 0.0, 0.62)), 2, 0.6, 3, 0.4)
			fx_b.add_ellipsoid(sh_p + Vector3(-0.115, 0.042, 0.0), Vector3(0.018, 0.032, 0.032), 7, 0.8, 6, 0.2, 6, 8)
			return _finalize_mesh([{"builder": main_b, "zone": "metal"}, {"builder": fx_b, "zone": "emissive_fx"}])
		"energy_blade":
			for side_idx in range(2):
				var la_b := 12 if side_idx == 1 else 8
				var hd_b := 13 if side_idx == 1 else 9
				var la_p := wpos[la_b]
				var hd_p := wpos[hd_b]
				var sx := 1.0 if side_idx == 1 else -1.0
				main_b.add_box(la_p.lerp(hd_p, 0.55) + Vector3(sx * 0.045, 0.0, 0.0), Vector3(0.032, 0.16, 0.042), Basis.IDENTITY, la_b, 1.0)
				fx_b.add_loft([
					{"center": hd_p + Vector3(sx * 0.052, 0.04, 0.0), "rx": 0.010, "rz": 0.026, "bones": [[la_b, 0.7], [hd_b, 0.3]]},
					{"center": hd_p + Vector3(sx * 0.068, -0.34, -0.02), "rx": 0.003, "rz": 0.008, "bones": [[hd_b, 0.85], [la_b, 0.15]]},
				], 6, true, true)
			return _finalize_mesh([{"builder": main_b, "zone": "metal"}, {"builder": fx_b, "zone": "emissive_fx"}])
	return {}
