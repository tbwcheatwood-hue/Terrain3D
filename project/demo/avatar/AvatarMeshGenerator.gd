class_name AvatarMeshGenerator
extends RefCounted

const BONE_DEFS := [
	{"name": "Hips", "parent": -1, "pos": Vector3(0.0, 0.97, 0.0)},
	{"name": "Spine", "parent": 0, "pos": Vector3(0.0, 0.13, 0.0)},
	{"name": "Chest", "parent": 1, "pos": Vector3(0.0, 0.16, 0.0)},
	{"name": "UpperChest", "parent": 2, "pos": Vector3(0.0, 0.17, 0.0)},
	{"name": "Neck", "parent": 3, "pos": Vector3(0.0, 0.11, 0.0)},
	{"name": "Head", "parent": 4, "pos": Vector3(0.0, 0.10, -0.005)},
	{"name": "LeftShoulder", "parent": 3, "pos": Vector3(-0.06, 0.05, 0.0)},
	{"name": "LeftUpperArm", "parent": 6, "pos": Vector3(-0.13, -0.02, 0.01)},
	{"name": "LeftLowerArm", "parent": 7, "pos": Vector3(-0.03, -0.28, 0.01)},
	{"name": "LeftHand", "parent": 8, "pos": Vector3(-0.03, -0.26, -0.02)},
	{"name": "RightShoulder", "parent": 3, "pos": Vector3(0.06, 0.05, 0.0)},
	{"name": "RightUpperArm", "parent": 10, "pos": Vector3(0.13, -0.02, 0.01)},
	{"name": "RightLowerArm", "parent": 11, "pos": Vector3(0.03, -0.28, 0.01)},
	{"name": "RightHand", "parent": 12, "pos": Vector3(0.03, -0.26, -0.02)},
	{"name": "LeftUpperLeg", "parent": 0, "pos": Vector3(-0.10, -0.03, 0.0)},
	{"name": "LeftLowerLeg", "parent": 14, "pos": Vector3(0.0, -0.43, -0.01)},
	{"name": "LeftFoot", "parent": 15, "pos": Vector3(0.0, -0.43, 0.01)},
	{"name": "LeftToes", "parent": 16, "pos": Vector3(0.0, -0.06, -0.10)},
	{"name": "RightUpperLeg", "parent": 0, "pos": Vector3(0.10, -0.03, 0.0)},
	{"name": "RightLowerLeg", "parent": 18, "pos": Vector3(0.0, -0.43, -0.01)},
	{"name": "RightFoot", "parent": 19, "pos": Vector3(0.0, -0.43, 0.01)},
	{"name": "RightToes", "parent": 20, "pos": Vector3(0.0, -0.06, -0.10)},
]

const BLEND_SHAPE_NAMES: PackedStringArray = [
	"muscle_mass",
	"build_slender",
	"waist_hip_wide",
	"waist_hip_narrow",
	"jaw_wide",
	"jaw_narrow",
	"jaw_long",
	"jaw_short",
	"cheek_high",
	"cheek_flat",
	"nose_long",
	"nose_short",
	"nose_wide",
	"nose_narrow",
	"brow_heavy",
	"brow_soft",
	"brow_angry",
	"brow_raised",
]

static var _cached_base_mesh: ArrayMesh = null
static var _cached_slot_meshes: Dictionary = {}


static func build_skeleton() -> Skeleton3D:
	var skel := Skeleton3D.new()
	skel.name = "GeneralSkeleton"
	for i in range(BONE_DEFS.size()):
		var def: Dictionary = BONE_DEFS[i]
		skel.add_bone(def["name"])
		if int(def["parent"]) >= 0:
			skel.set_bone_parent(i, int(def["parent"]))
		var rest := Transform3D(Basis.IDENTITY, def["pos"])
		skel.set_bone_rest(i, rest)
		skel.set_bone_pose_position(i, def["pos"])
		skel.set_bone_pose_rotation(i, Quaternion.IDENTITY)
		skel.set_bone_pose_scale(i, Vector3.ONE)
	return skel


static func build_skin(p_skel: Skeleton3D) -> Skin:
	var skin := Skin.new()
	for i in range(p_skel.get_bone_count()):
		var g_rest := p_skel.get_bone_global_rest(i)
		skin.add_bind(i, g_rest.affine_inverse())
	return skin


static func get_rest_world_positions() -> Array[Vector3]:
	var world_pos: Array[Vector3] = []
	world_pos.resize(BONE_DEFS.size())
	for i in range(BONE_DEFS.size()):
		var parent_idx: int = int(BONE_DEFS[i]["parent"])
		var local_pos: Vector3 = BONE_DEFS[i]["pos"]
		if parent_idx < 0:
			world_pos[i] = local_pos
		else:
			world_pos[i] = world_pos[parent_idx] + local_pos
	return world_pos


class SkinnedSurfaceBuilder:
	var verts := PackedVector3Array()
	var uvs := PackedVector2Array()
	var bones := PackedInt32Array()
	var weights := PackedFloat32Array()
	var indices := PackedInt32Array()

	func _init() -> void:
		pass

	func add_vertex(
			p_pos: Vector3,
			p_uv: Vector2,
			p_b0: int, p_w0: float,
			p_b1: int = 0, p_w1: float = 0.0,
			p_b2: int = 0, p_w2: float = 0.0,
			p_b3: int = 0, p_w3: float = 0.0) -> int:
		var idx := verts.size()
		verts.append(p_pos)
		uvs.append(p_uv)
		var total := p_w0 + p_w1 + p_w2 + p_w3
		if total <= 0.00001:
			p_w0 = 1.0
			p_w1 = 0.0
			p_w2 = 0.0
			p_w3 = 0.0
			total = 1.0
		var inv := 1.0 / total
		bones.append(p_b0)
		bones.append(p_b1)
		bones.append(p_b2)
		bones.append(p_b3)
		weights.append(p_w0 * inv)
		weights.append(p_w1 * inv)
		weights.append(p_w2 * inv)
		weights.append(p_w3 * inv)
		return idx

	func add_tri(p_a: int, p_b: int, p_c: int) -> void:
		indices.append(p_a)
		indices.append(p_b)
		indices.append(p_c)

	func add_quad(p_a: int, p_b: int, p_c: int, p_d: int) -> void:
		# CW outward winding (Godot front faces)
		indices.append(p_a)
		indices.append(p_b)
		indices.append(p_c)
		indices.append(p_a)
		indices.append(p_c)
		indices.append(p_d)

	func add_loft(p_rings: Array, p_segs: int = 16, p_cap_bottom: bool = true, p_cap_top: bool = true) -> void:
		# Each ring: {"center": Vector3, "rx": float, "rz": float, "rot_x": float, "rot_y": float, "rot_z": float, "bones": [[b,w], ...], "shape_fn": Callable (optional)}
		if p_rings.size() < 2:
			return
		var ordered_rings: Array = p_rings.duplicate()
		var r_start: Dictionary = ordered_rings[0]
		var r_end: Dictionary = ordered_rings[ordered_rings.size() - 1]
		var start_basis := Basis.from_euler(Vector3(
			float(r_start.get("rot_x", 0.0)),
			float(r_start.get("rot_y", 0.0)),
			float(r_start.get("rot_z", 0.0))
		))
		if ((r_end["center"] as Vector3) - (r_start["center"] as Vector3)).dot(start_basis.y) < 0.0:
			ordered_rings.reverse()
		var ring_verts: Array = []
		for r_i in range(ordered_rings.size()):
			var r: Dictionary = ordered_rings[r_i]
			var center: Vector3 = r["center"]
			var rx: float = float(r.get("rx", 0.1))
			var rz: float = float(r.get("rz", rx))
			var basis := Basis.from_euler(Vector3(
				float(r.get("rot_x", 0.0)),
				float(r.get("rot_y", 0.0)),
				float(r.get("rot_z", 0.0))
			))
			var bw: Array = r["bones"]
			var b0 := int(bw[0][0]) if bw.size() > 0 else 0
			var w0 := float(bw[0][1]) if bw.size() > 0 else 1.0
			var b1 := int(bw[1][0]) if bw.size() > 1 else 0
			var w1 := float(bw[1][1]) if bw.size() > 1 else 0.0
			var b2 := int(bw[2][0]) if bw.size() > 2 else 0
			var w2 := float(bw[2][1]) if bw.size() > 2 else 0.0
			var b3 := int(bw[3][0]) if bw.size() > 3 else 0
			var w3 := float(bw[3][1]) if bw.size() > 3 else 0.0

			var v_coord := float(r_i) / float(ordered_rings.size() - 1)
			var row: Array[int] = []
			for s in range(p_segs):
				var theta := (float(s) / float(p_segs)) * TAU
				var lx := cos(theta) * rx
				var lz := sin(theta) * rz
				var local_pt := Vector3(lx, 0.0, lz)
				if r.has("shape_fn"):
					var fn: Callable = r["shape_fn"]
					local_pt = fn.call(theta, local_pt)
				var pos := center + basis * local_pt
				var u_coord := float(s) / float(p_segs)
				row.append(add_vertex(pos, Vector2(u_coord, v_coord), b0, w0, b1, w1, b2, w2, b3, w3))
			ring_verts.append(row)

		for r_i in range(ordered_rings.size() - 1):
			var row_a: Array[int] = ring_verts[r_i]
			var row_b: Array[int] = ring_verts[r_i + 1]
			for s in range(p_segs):
				var sn := (s + 1) % p_segs
				add_quad(row_a[s], row_a[sn], row_b[sn], row_b[s])

		if p_cap_bottom:
			var r0: Dictionary = ordered_rings[0]
			var bw0: Array = r0["bones"]
			var cap_b := add_vertex(
				r0["center"], Vector2(0.5, 0.0),
				int(bw0[0][0]), float(bw0[0][1]),
				int(bw0[1][0]) if bw0.size() > 1 else 0, float(bw0[1][1]) if bw0.size() > 1 else 0.0
			)
			var row0: Array[int] = ring_verts[0]
			for s in range(p_segs):
				var sn := (s + 1) % p_segs
				add_tri(cap_b, row0[sn], row0[s])

		if p_cap_top:
			var rl: Dictionary = ordered_rings[ordered_rings.size() - 1]
			var bwl: Array = rl["bones"]
			var cap_t := add_vertex(
				rl["center"], Vector2(0.5, 1.0),
				int(bwl[0][0]), float(bwl[0][1]),
				int(bwl[1][0]) if bwl.size() > 1 else 0, float(bwl[1][1]) if bwl.size() > 1 else 0.0
			)
			var rowl: Array[int] = ring_verts[ring_verts.size() - 1]
			for s in range(p_segs):
				var sn := (s + 1) % p_segs
				add_tri(cap_t, rowl[s], rowl[sn])

	func add_ellipsoid(
			p_center: Vector3,
			p_radii: Vector3,
			p_b0: int, p_w0: float,
			p_b1: int = 0, p_w1: float = 0.0,
			p_lat_segs: int = 10,
			p_lon_segs: int = 14,
			p_basis: Basis = Basis.IDENTITY,
			p_sculpt_fn: Callable = Callable()) -> void:
		var grid: Array = []
		for lat in range(p_lat_segs + 1):
			var v := float(lat) / float(p_lat_segs)
			var phi := v * PI - PI * 0.5
			var cp := cos(phi)
			var sp := sin(phi)
			var row: Array[int] = []
			for lon in range(p_lon_segs):
				var u := float(lon) / float(p_lon_segs)
				var theta := u * TAU
				var unit := Vector3(cos(theta) * cp, sp, sin(theta) * cp)
				var local_pos := Vector3(unit.x * p_radii.x, unit.y * p_radii.y, unit.z * p_radii.z)
				if p_sculpt_fn.is_valid():
					local_pos = p_sculpt_fn.call(unit, local_pos)
				var pos := p_center + p_basis * local_pos
				row.append(add_vertex(pos, Vector2(u, v), p_b0, p_w0, p_b1, p_w1))
			grid.append(row)

		for lat in range(p_lat_segs):
			var r0: Array[int] = grid[lat]
			var r1: Array[int] = grid[lat + 1]
			for lon in range(p_lon_segs):
				var ln := (lon + 1) % p_lon_segs
				if lat > 0:
					add_tri(r0[lon], r0[ln], r1[ln])
				if lat < p_lat_segs - 1:
					add_tri(r0[lon], r1[ln], r1[lon])

	func add_box(
			p_center: Vector3,
			p_size: Vector3,
			p_basis: Basis,
			p_b0: int, p_w0: float,
			p_b1: int = 0, p_w1: float = 0.0) -> void:
		var hx := p_size.x * 0.5
		var hy := p_size.y * 0.5
		var hz := p_size.z * 0.5
		var corners: PackedVector3Array = PackedVector3Array([
			Vector3(-hx, -hy, hz), Vector3(hx, -hy, hz), Vector3(hx, hy, hz), Vector3(-hx, hy, hz),
			Vector3(hx, -hy, -hz), Vector3(-hx, -hy, -hz), Vector3(-hx, hy, -hz), Vector3(hx, hy, -hz),
			Vector3(-hx, hy, hz), Vector3(hx, hy, hz), Vector3(hx, hy, -hz), Vector3(-hx, hy, -hz),
			Vector3(-hx, -hy, -hz), Vector3(hx, -hy, -hz), Vector3(hx, -hy, hz), Vector3(-hx, -hy, hz),
			Vector3(hx, -hy, hz), Vector3(hx, -hy, -hz), Vector3(hx, hy, -hz), Vector3(hx, hy, hz),
			Vector3(-hx, -hy, -hz), Vector3(-hx, -hy, hz), Vector3(-hx, hy, hz), Vector3(-hx, hy, -hz),
		])
		var face_uvs: PackedVector2Array = PackedVector2Array([Vector2(0, 0), Vector2(1, 0), Vector2(1, 1), Vector2(0, 1)])
		for f in range(6):
			var base := f * 4
			var q: Array[int] = []
			for c in range(4):
				var pos: Vector3 = p_center + p_basis * corners[base + c]
				q.append(add_vertex(pos, face_uvs[c], p_b0, p_w0, p_b1, p_w1))
			add_tri(q[0], q[2], q[1])
			add_tri(q[0], q[3], q[2])

	static func compute_normals(p_verts: PackedVector3Array, p_indices: PackedInt32Array) -> PackedVector3Array:
		var norms := PackedVector3Array()
		norms.resize(p_verts.size())
		for i in range(norms.size()):
			norms[i] = Vector3.ZERO
		for t in range(0, p_indices.size(), 3):
			var i0 := p_indices[t]
			var i1 := p_indices[t + 1]
			var i2 := p_indices[t + 2]
			var e1 := p_verts[i1] - p_verts[i0]
			var e2 := p_verts[i2] - p_verts[i0]
			var fn := e2.cross(e1)
			norms[i0] += fn
			norms[i1] += fn
			norms[i2] += fn
		for i in range(norms.size()):
			var n := norms[i]
			norms[i] = n.normalized() if n.length_squared() > 1e-12 else Vector3.UP
		return norms

	func build_arrays(p_deformed_verts: PackedVector3Array = PackedVector3Array()) -> Array:
		var use_verts := verts if p_deformed_verts.is_empty() else p_deformed_verts
		var arr := []
		arr.resize(Mesh.ARRAY_MAX)
		arr[Mesh.ARRAY_VERTEX] = use_verts
		arr[Mesh.ARRAY_NORMAL] = compute_normals(use_verts, indices)
		arr[Mesh.ARRAY_TEX_UV] = uvs
		arr[Mesh.ARRAY_BONES] = bones
		arr[Mesh.ARRAY_WEIGHTS] = weights
		arr[Mesh.ARRAY_INDEX] = indices
		return arr

	func build_relative_blend_shape(p_base_verts: PackedVector3Array, p_base_normals: PackedVector3Array, p_target_verts: PackedVector3Array) -> Array:
		var target_normals := compute_normals(p_target_verts, indices)
		var dv := PackedVector3Array()
		var dn := PackedVector3Array()
		dv.resize(p_base_verts.size())
		dn.resize(p_base_normals.size())
		for i in range(p_base_verts.size()):
			dv[i] = p_target_verts[i] - p_base_verts[i]
			dn[i] = target_normals[i] - p_base_normals[i]
		var bs := []
		bs.resize(Mesh.ARRAY_MAX)
		bs[Mesh.ARRAY_VERTEX] = dv
		bs[Mesh.ARRAY_NORMAL] = dn
		return bs


static func build_base_body_mesh() -> ArrayMesh:
	if _cached_base_mesh != null:
		return _cached_base_mesh

	var mesh := ArrayMesh.new()
	mesh.blend_shape_mode = Mesh.BLEND_SHAPE_MODE_RELATIVE
	for bs_name in BLEND_SHAPE_NAMES:
		mesh.add_blend_shape(bs_name)

	var body := SkinnedSurfaceBuilder.new()
	var wpos := get_rest_world_positions()

	# Torso loft (pelvis -> waist -> chest -> shoulders -> neck base)
	var torso_shape := func(theta: float, pt: Vector3) -> Vector3:
		# Slightly flatter back & contoured chest
		if sin(theta) > 0.0:
			pt.z *= 0.88
		return pt

	body.add_loft([
		{"center": Vector3(0.0, 0.87, 0.01), "rx": 0.145, "rz": 0.105, "bones": [[0, 1.0]], "shape_fn": torso_shape},
		{"center": Vector3(0.0, 0.96, 0.0), "rx": 0.165, "rz": 0.118, "bones": [[0, 0.9], [1, 0.1]], "shape_fn": torso_shape},
		{"center": Vector3(0.0, 1.09, 0.0), "rx": 0.138, "rz": 0.102, "bones": [[1, 0.85], [0, 0.15]], "shape_fn": torso_shape},
		{"center": Vector3(0.0, 1.24, -0.005), "rx": 0.162, "rz": 0.118, "bones": [[2, 0.8], [1, 0.2]], "shape_fn": torso_shape},
		{"center": Vector3(0.0, 1.40, -0.005), "rx": 0.185, "rz": 0.128, "bones": [[3, 0.8], [2, 0.2]], "shape_fn": torso_shape},
		{"center": Vector3(0.0, 1.49, 0.0), "rx": 0.155, "rz": 0.102, "bones": [[3, 0.9], [4, 0.1]], "shape_fn": torso_shape},
		{"center": Vector3(0.0, 1.54, 0.0), "rx": 0.062, "rz": 0.062, "bones": [[4, 0.8], [3, 0.2]]},
		{"center": Vector3(0.0, 1.65, -0.004), "rx": 0.056, "rz": 0.056, "bones": [[5, 0.7], [4, 0.3]]},
	], 18, true, true)

	# Sculpted Head (cranium + brow + nose bridge + cheekbones + jawline)
	var head_center := wpos[5] + Vector3(0.0, 0.095, -0.008)
	var face_sculpt := func(unit: Vector3, local_pos: Vector3) -> Vector3:
		var p := local_pos
		# Taper lower jaw relative to cranium (-Z is front)
		if unit.y < -0.15:
			var t := clampf((-unit.y - 0.15) / 0.85, 0.0, 1.0)
			p.x *= lerpf(1.0, 0.62, t)
			if unit.z > 0.0:
				p.z *= lerpf(1.0, 0.55, t)
			else:
				# Chin contour
				p.z -= 0.012 * (1.0 - absf(unit.x)) * sin(t * PI)
		# Flatten sides of cranium gently near temples
		if unit.y > 0.0 and absf(unit.x) > 0.75:
			p.x *= 0.94
		# Facial front relief (-Z)
		if unit.z < -0.35:
			var front_w := clampf((-unit.z - 0.35) / 0.65, 0.0, 1.0)
			# Eye sockets subtle recess
			if absf(unit.x) > 0.15 and absf(unit.x) < 0.52 and unit.y > -0.02 and unit.y < 0.24:
				p.z += 0.012 * front_w
			# Brow ridge
			if unit.y > 0.20 and unit.y < 0.40 and absf(unit.x) < 0.60:
				p.z -= 0.010 * front_w
			# Nose bridge & tip
			if absf(unit.x) < 0.16 and unit.y > -0.26 and unit.y < 0.18:
				var nose_prof := sin(clampf((unit.y + 0.26) / 0.44, 0.0, 1.0) * PI)
				p.z -= 0.022 * (1.0 - absf(unit.x) / 0.16) * nose_prof
			# Cheekbones
			if absf(unit.x) > 0.28 and absf(unit.x) < 0.72 and unit.y > -0.24 and unit.y < 0.02:
				p.z -= 0.008 * front_w
		return p

	body.add_ellipsoid(head_center, Vector3(0.088, 0.115, 0.104), 5, 1.0, 4, 0.0, 16, 20, Basis.IDENTITY, face_sculpt)

	# Ears (subtle sculpted lobes on sides of head)
	body.add_ellipsoid(wpos[5] + Vector3(-0.086, 0.082, 0.006), Vector3(0.012, 0.026, 0.016), 5, 1.0, 0, 0.0, 6, 8)
	body.add_ellipsoid(wpos[5] + Vector3(0.086, 0.082, 0.006), Vector3(0.012, 0.026, 0.016), 5, 1.0, 0, 0.0, 6, 8)

	# Arms & Legs (symmetric helper)
	for side_idx in range(2):
		var is_right := side_idx == 1
		var sh_b := 10 if is_right else 6
		var ua_b := 11 if is_right else 7
		var la_b := 12 if is_right else 8
		var hd_b := 13 if is_right else 9

		var sh_p := wpos[sh_b]
		var ua_p := wpos[ua_b]
		var la_p := wpos[la_b]
		var hd_p := wpos[hd_b]

		# Deltoid shoulder cap
		body.add_ellipsoid(ua_p + Vector3(0.0, 0.005, 0.0), Vector3(0.064, 0.068, 0.060), ua_b, 0.72, sh_b, 0.28, 8, 12)

		# Upper arm + Elbow + Forearm loft
		body.add_loft([
			{"center": ua_p, "rx": 0.056, "rz": 0.054, "bones": [[ua_b, 0.85], [sh_b, 0.15]]},
			{"center": ua_p.lerp(la_p, 0.45), "rx": 0.049, "rz": 0.050, "bones": [[ua_b, 1.0]]},
			{"center": la_p, "rx": 0.041, "rz": 0.041, "bones": [[la_b, 0.55], [ua_b, 0.45]]},
			{"center": la_p.lerp(hd_p, 0.35), "rx": 0.044, "rz": 0.042, "bones": [[la_b, 1.0]]},
			{"center": la_p.lerp(hd_p, 0.78), "rx": 0.032, "rz": 0.030, "bones": [[la_b, 0.85], [hd_b, 0.15]]},
			{"center": hd_p, "rx": 0.029, "rz": 0.025, "bones": [[hd_b, 0.75], [la_b, 0.25]]},
		], 12, true, true)

		# Hand & thumb silhouette
		var sx := 1.0 if is_right else -1.0
		body.add_ellipsoid(hd_p + Vector3(sx * 0.008, -0.055, -0.006), Vector3(0.024, 0.068, 0.038), hd_b, 1.0, 0, 0.0, 8, 10)
		body.add_ellipsoid(hd_p + Vector3(-sx * 0.006, -0.032, -0.032), Vector3(0.013, 0.028, 0.015), hd_b, 1.0, 0, 0.0, 6, 8)

		# Legs: Thigh -> Knee -> Calf -> Ankle -> Foot -> Toes
		var ul_b := 18 if is_right else 14
		var ll_b := 19 if is_right else 15
		var ft_b := 20 if is_right else 16
		var to_b := 21 if is_right else 17

		var ul_p := wpos[ul_b]
		var ll_p := wpos[ll_b]
		var ft_p := wpos[ft_b]
		var to_p := wpos[to_b]

		body.add_loft([
			{"center": ul_p + Vector3(0.0, 0.03, 0.0), "rx": 0.088, "rz": 0.088, "bones": [[ul_b, 0.75], [0, 0.25]]},
			{"center": ul_p.lerp(ll_p, 0.45), "rx": 0.076, "rz": 0.078, "bones": [[ul_b, 1.0]]},
			{"center": ll_p, "rx": 0.056, "rz": 0.058, "bones": [[ll_b, 0.55], [ul_b, 0.45]]},
			{"center": ll_p.lerp(ft_p, 0.35), "rx": 0.060, "rz": 0.062, "bones": [[ll_b, 1.0]]},
			{"center": ll_p.lerp(ft_p, 0.78), "rx": 0.042, "rz": 0.044, "bones": [[ll_b, 0.85], [ft_b, 0.15]]},
			{"center": ft_p, "rx": 0.040, "rz": 0.042, "bones": [[ft_b, 0.8], [ll_b, 0.2]]},
		], 14, true, true)

		# Anatomical Foot seated cleanly at y = 0.0
		body.add_ellipsoid(ft_p + Vector3(0.0, -0.044, -0.025), Vector3(0.045, 0.036, 0.078), ft_b, 0.85, to_b, 0.15, 8, 12)
		body.add_ellipsoid(to_p + Vector3(0.0, -0.002, -0.020), Vector3(0.042, 0.018, 0.042), to_b, 0.85, ft_b, 0.15, 6, 10)

	var base_arrays := body.build_arrays()
	var base_verts: PackedVector3Array = base_arrays[Mesh.ARRAY_VERTEX]
	var base_norms: PackedVector3Array = base_arrays[Mesh.ARRAY_NORMAL]

	# Compute all 18 body & face morph target deformations on base_verts
	var body_blend_shapes := _build_body_blend_shapes(body, base_verts, base_norms, head_center)
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, base_arrays, body_blend_shapes)

	# Surface 1: Eyes seated in head eye sockets
	var eyes := SkinnedSurfaceBuilder.new()
	var left_eye_pos := head_center + Vector3(-0.031, 0.010, -0.088)
	var right_eye_pos := head_center + Vector3(0.031, 0.010, -0.088)
	eyes.add_ellipsoid(left_eye_pos, Vector3(0.013, 0.011, 0.010), 5, 1.0, 0, 0.0, 8, 12)
	eyes.add_ellipsoid(right_eye_pos, Vector3(0.013, 0.011, 0.010), 5, 1.0, 0, 0.0, 8, 12)

	var eye_base := eyes.build_arrays()
	var eye_zero_dv := PackedVector3Array()
	eye_zero_dv.resize(eyes.verts.size())
	var eye_zero_dn := PackedVector3Array()
	eye_zero_dn.resize(eyes.verts.size())
	for i in range(eyes.verts.size()):
		eye_zero_dv[i] = Vector3.ZERO
		eye_zero_dn[i] = Vector3.ZERO
	var eye_empty_bs := []
	eye_empty_bs.resize(Mesh.ARRAY_MAX)
	eye_empty_bs[Mesh.ARRAY_VERTEX] = eye_zero_dv
	eye_empty_bs[Mesh.ARRAY_NORMAL] = eye_zero_dn

	var eye_blends := []
	for _k in range(BLEND_SHAPE_NAMES.size()):
		eye_blends.append(eye_empty_bs)

	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, eye_base, eye_blends)

	_cached_base_mesh = mesh
	return _cached_base_mesh


static func _build_body_blend_shapes(
		p_builder: SkinnedSurfaceBuilder,
		p_base_verts: PackedVector3Array,
		p_base_norms: PackedVector3Array,
		p_head_center: Vector3) -> Array:
	var n := p_base_verts.size()
	var targets: Array[PackedVector3Array] = []
	for _s in range(BLEND_SHAPE_NAMES.size()):
		targets.append(p_base_verts.duplicate())

	# Morph target indices matching BLEND_SHAPE_NAMES
	# 0:muscle_mass, 1:build_slender, 2:waist_hip_wide, 3:waist_hip_narrow,
	# 4:jaw_wide, 5:jaw_narrow, 6:jaw_long, 7:jaw_short,
	# 8:cheek_high, 9:cheek_flat, 10:nose_long, 11:nose_short,
	# 12:nose_wide, 13:nose_narrow, 14:brow_heavy, 15:brow_soft,
	# 16:brow_angry, 17:brow_raised
	for i in range(n):
		var v := p_base_verts[i]

		# Body morphs (below neck top y < 1.63)
		if v.y < 1.63:
			# Waist / Hip band (y 0.85 .. 1.22)
			if v.y >= 0.84 and v.y <= 1.22:
				var w_waist := sin(clampf((v.y - 0.84) / 0.38, 0.0, 1.0) * PI)
				targets[2][i] += Vector3(v.x * 0.24 * w_waist, 0.0, v.z * 0.14 * w_waist)
				targets[3][i] -= Vector3(v.x * 0.18 * w_waist, 0.0, v.z * 0.10 * w_waist)

			# Muscular bulk vs slender across torso & limbs (keep feet floor >= 0)
			if v.y > 0.08:
				var rad_xz := Vector3(v.x, 0.0, v.z)
				var center_xz := Vector3.ZERO
				if absf(v.x) > 0.18 and v.y < 1.50:
					# Arm local center approximation
					center_xz = Vector3(signf(v.x) * 0.21, 0.0, 0.0)
				elif absf(v.x) > 0.04 and v.y < 0.88:
					# Leg local center approximation
					center_xz = Vector3(signf(v.x) * 0.105, 0.0, 0.0)
				var offset_xz := rad_xz - center_xz
				var torso_boost := 1.0 + (0.35 if (v.y > 1.18 and v.y < 1.52) else 0.0)
				targets[0][i] += offset_xz * (0.22 * torso_boost)
				targets[1][i] -= offset_xz * 0.16

		# Facial morphs (vertices belonging to Head above y >= 1.60)
		if v.y >= 1.60:
			var rel := v - p_head_center
			# Jaw region (below eye line)
			if rel.y < -0.015:
				var j_w := clampf((-rel.y - 0.015) / 0.095, 0.0, 1.0)
				targets[4][i].x += signf(rel.x) * 0.016 * j_w
				targets[5][i].x -= signf(rel.x) * 0.012 * j_w
				targets[6][i].y -= 0.016 * j_w
				targets[7][i].y += 0.014 * j_w
				if rel.z < -0.02:
					targets[6][i].z -= 0.010 * j_w
					targets[7][i].z += 0.008 * j_w

			# Cheekbones (lateral mid-face)
			if rel.y > -0.04 and rel.y < 0.025 and rel.z < -0.015 and absf(rel.x) > 0.022:
				var c_w := 1.0 - clampf(absf(rel.y + 0.005) / 0.035, 0.0, 1.0)
				var ch_dir := Vector3(signf(rel.x) * 0.008, 0.004, -0.013) * c_w
				targets[8][i] += ch_dir
				targets[9][i] -= ch_dir * 0.8

			# Nose (central lower-mid front)
			if absf(rel.x) < 0.026 and rel.y > -0.045 and rel.y < 0.028 and rel.z < -0.065:
				var n_w := (1.0 - absf(rel.x) / 0.026) * clampf((-rel.z - 0.065) / 0.045, 0.0, 1.0)
				targets[10][i] += Vector3(0.0, -0.006, -0.016) * n_w
				targets[11][i] += Vector3(0.0, 0.004, 0.012) * n_w
				targets[12][i].x += signf(rel.x) * 0.009 * n_w
				targets[13][i].x -= signf(rel.x) * 0.006 * n_w

			# Brow ridge (upper front)
			if rel.y >= 0.018 and rel.y <= 0.062 and rel.z < -0.04 and absf(rel.x) < 0.075:
				var b_w := (1.0 - absf(rel.y - 0.038) / 0.025) * clampf((-rel.z - 0.04) / 0.055, 0.0, 1.0)
				targets[14][i].z -= 0.013 * b_w
				targets[15][i].z += 0.009 * b_w
				var tilt_norm := clampf(absf(rel.x) / 0.065, 0.0, 1.0)
				var angry_dy := (-0.008 + 0.014 * tilt_norm) * b_w
				targets[16][i].y += angry_dy
				targets[17][i].y += (0.010 - 0.004 * tilt_norm) * b_w

	var result := []
	for s in range(BLEND_SHAPE_NAMES.size()):
		result.append(p_builder.build_relative_blend_shape(p_base_verts, p_base_norms, targets[s]))
	return result


static var _wardrobe_builder_script: Script = null

static func build_slot_mesh(p_slot_name: String, p_mesh_id: String) -> Dictionary:
	if p_mesh_id == "none" or p_mesh_id.is_empty():
		return {}
	var key := "%s:%s" % [p_slot_name, p_mesh_id]
	if _cached_slot_meshes.has(key):
		return _cached_slot_meshes[key]
	if _wardrobe_builder_script == null:
		_wardrobe_builder_script = load("res://demo/avatar/AvatarWardrobeBuilder.gd") as Script
	if _wardrobe_builder_script == null:
		return {}
	var built: Dictionary = _wardrobe_builder_script.build_slot(p_slot_name, p_mesh_id)
	if not built.is_empty():
		_cached_slot_meshes[key] = built
	return built
