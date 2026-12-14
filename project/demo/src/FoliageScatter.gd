# Copyright © 2023-2026 Cory Petkovsek, Roope Palmroos, and Contributors.
# GPU-instanced procedural world detail: grass, shrubs and rocks scattered by
# terrain height, slope and texture (splatmap) weights. Meshes are generated in
# code with 2-3 LOD levels and placed through the Terrain3DInstancer, so the
# culling, LOD switching and distance fade all run in the engine's MultiMesh path.

class_name FoliageScatter
extends Node3D

signal scatter_completed(counts: Dictionary)

const MESH_COUNT := 3
const TYPE_GRASS := 0
const TYPE_SHRUB := 1
const TYPE_ROCK := 2

# Quality presets. Index matches the graphics panel (Low, Medium, High, Ultra).
const QUALITY := [
	{ "radius": 90.0, "spacing": 4.0, "max_instances": 1200, "shrub_ratio": 0.08, "rock_ratio": 0.35 },
	{ "radius": 140.0, "spacing": 3.2, "max_instances": 3000, "shrub_ratio": 0.10, "rock_ratio": 0.30 },
	{ "radius": 220.0, "spacing": 2.5, "max_instances": 6000, "shrub_ratio": 0.12, "rock_ratio": 0.25 },
	{ "radius": 300.0, "spacing": 1.8, "max_instances": 12000, "shrub_ratio": 0.14, "rock_ratio": 0.22 },
]

@export var terrain_path: NodePath
@export var scatter_radius: float = 220.0
@export var cell_spacing: float = 2.5
@export var max_instances: int = 6000
@export var scatter_seed: int = 20260412
@export var grass_texture_ids: PackedInt32Array = PackedInt32Array([0, 1])
@export var rock_texture_ids: PackedInt32Array = PackedInt32Array()
@export var grass_max_slope: float = 0.6
@export var shrub_max_slope: float = 0.45
@export var rock_min_slope: float = 0.5
@export var water_level: float = 0.5
@export var quality: int = 2

var _terrain: Terrain3D
var _assets: Terrain3DAssets
var _data: Terrain3DData
var _instancer: Terrain3DInstancer
var _mesh_ids: Array[int] = [-1, -1, -1]
var _meshes_built := false
var _scattered := false
var _stats: Dictionary = {}
var _placed: Dictionary = { TYPE_GRASS: [], TYPE_SHRUB: [], TYPE_ROCK: [] }
var _slope_sum: Dictionary = { TYPE_GRASS: 0.0, TYPE_SHRUB: 0.0, TYPE_ROCK: 0.0 }
var _scatter_ms: int = 0


func _ready() -> void:
	if Engine.is_editor_hint():
		return
	if _terrain == null:
		_terrain = _find_terrain()
	if _terrain == null:
		push_error("FoliageScatter: no Terrain3D node found")
		return
	# Defer so the terrain, assets and clipmap target finish initializing.
	_scatter_deferred.call_deferred()


func _scatter_deferred() -> void:
	await get_tree().process_frame
	if _scattered:
		return
	scatter()


func set_terrain(p_terrain: Terrain3D) -> void:
	_terrain = p_terrain


func _find_terrain() -> Terrain3D:
	if terrain_path != NodePath():
		var node := get_node_or_null(terrain_path)
		if node is Terrain3D:
			return node
	if not is_inside_tree():
		return null
	# Prefer the current scene, then fall back to the whole tree (test harnesses
	# and instanced scenes do not always set current_scene).
	var scene: Node = get_tree().current_scene
	if scene != null:
		var found := scene.find_children("*", "Terrain3D", true, false)
		if found.size() > 0:
			return found[0] as Terrain3D
	var all := get_tree().root.find_children("*", "Terrain3D", true, false)
	return all[0] as Terrain3D if all.size() > 0 else null


func is_scattered() -> bool:
	return _scattered


func get_stats() -> Dictionary:
	return _stats.duplicate()


func get_mesh_ids() -> Array[int]:
	return _mesh_ids.duplicate()


func set_quality(preset: int) -> void:
	quality = clampi(preset, 0, QUALITY.size() - 1)
	var q: Dictionary = QUALITY[quality]
	scatter_radius = q["radius"]
	cell_spacing = q["spacing"]
	max_instances = q["max_instances"]
	if _meshes_built:
		_retune_lod_ranges()
	_clear_instances()
	if _terrain != null and is_inside_tree():
		scatter()


# ---------------------------------------------------------------- mesh building

func _build_meshes() -> bool:
	var assets := _terrain.get_assets()
	if assets == null:
		push_error("FoliageScatter: terrain has no assets resource")
		return false
	_assets = assets

	var grass_material := _make_grass_material()
	var shrub_material := _make_standard_material(Color(0.16, 0.24, 0.085), 0.92)
	var rock_material := _make_standard_material(Color(0.40, 0.40, 0.385), 0.82)

	# Add after the existing demo mesh assets so we never clobber user entries.
	var base_id: int = _assets.get_mesh_count()
	_mesh_ids = [base_id, base_id + 1, base_id + 2]

	if not _register_mesh(base_id, "FoliageGrass", _build_grass_lods(), grass_material, 0.0,
			RenderingServer.SHADOW_CASTING_SETTING_OFF, _lod_ranges(TYPE_GRASS, 1.0)):
		return false
	if not _register_mesh(base_id + 1, "FoliageShrub", _build_shrub_lods(), shrub_material, -0.05,
			RenderingServer.SHADOW_CASTING_SETTING_ON, _lod_ranges(TYPE_SHRUB, 1.0)):
		return false
	if not _register_mesh(base_id + 2, "FoliageRock", _build_rock_lods(), rock_material, -0.12,
			RenderingServer.SHADOW_CASTING_SETTING_ON, _lod_ranges(TYPE_ROCK, 1.0)):
		return false

	_assets.update_mesh_list()
	_meshes_built = true
	_retune_lod_ranges()
	return true


func _register_mesh(id: int, asset_name: String, lods: Array[Mesh], material: Material,
		height_offset: float, cast_shadows: int, ranges: PackedFloat32Array) -> bool:
	var scene := _pack_lod_scene(asset_name, lods, material)
	if scene == null:
		push_error("FoliageScatter: failed to pack scene for %s" % asset_name)
		return false
	var ma := Terrain3DMeshAsset.new()
	ma.set_asset_name(asset_name)
	ma.set_scene_file(scene)
	ma.set_height_offset(height_offset)
	ma.set_cast_shadows(cast_shadows)
	# Block signals while configuring so the asset dock does not try to render
	# thumbnails for a mesh that is not in the tree yet.
	ma.set_block_signals(true)
	for i in ranges.size():
		ma.set_lod_range(i, ranges[i])
	ma.set_fade_margin(10.0)
	ma.set_block_signals(false)
	ma.set_density(1.0)
	_assets.set_mesh_asset(id, ma)
	var registered := _assets.get_mesh_asset(id)
	if registered == null or registered.get_lod_count() < 1:
		push_error("FoliageScatter: mesh asset %s did not register LODs" % asset_name)
		return false
	return true


func _pack_lod_scene(asset_name: String, lods: Array[Mesh], material: Material) -> PackedScene:
	var root := Node3D.new()
	root.name = asset_name
	for i in lods.size():
		var mi := MeshInstance3D.new()
		mi.name = "%sLOD%d" % [asset_name, i]
		mi.mesh = lods[i]
		if material != null:
			mi.material_override = material
			# set_scene_file copies the active material onto the mesh surface.
			for s in mi.mesh.get_surface_count():
				mi.mesh.surface_set_material(s, material)
		root.add_child(mi)
		mi.owner = root
	var packed := PackedScene.new()
	var err := packed.pack(root)
	root.free()
	if err != OK:
		return null
	return packed


func _make_grass_material() -> Material:
	var shader := load("res://demo/shaders/grass_wind.gdshader") as Shader
	if shader == null:
		push_error("FoliageScatter: missing res://demo/shaders/grass_wind.gdshader")
		return _make_standard_material(Color(0.20, 0.30, 0.09), 0.9)
	var mat := ShaderMaterial.new()
	mat.shader = shader
	return mat


func _make_standard_material(color: Color, roughness: float) -> StandardMaterial3D:
	var mat := StandardMaterial3D.new()
	mat.albedo_color = color
	mat.roughness = roughness
	mat.metallic = 0.0
	mat.vertex_color_use_as_albedo = true
	mat.cull_mode = BaseMaterial3D.CULL_BACK
	return mat


func _lod_ranges(type_id: int, near_scale: float) -> PackedFloat32Array:
	# Grass disappears early on low presets; rocks stay visible further out.
	match type_id:
		TYPE_GRASS:
			return PackedFloat32Array([34.0 * near_scale, 78.0 * near_scale, 140.0 * near_scale])
		TYPE_SHRUB:
			return PackedFloat32Array([45.0 * near_scale, 110.0 * near_scale])
		_:
			return PackedFloat32Array([55.0 * near_scale, 130.0 * near_scale, 260.0 * near_scale])


func _retune_lod_ranges() -> void:
	var near_scale: float = [0.55, 0.8, 1.0, 1.25][quality]
	for type_id in [TYPE_GRASS, TYPE_SHRUB, TYPE_ROCK]:
		var asset := _assets.get_mesh_asset(_mesh_ids[type_id])
		if asset == null:
			continue
		var ranges := _lod_ranges(type_id, near_scale)
		asset.set_block_signals(true)
		for i in ranges.size():
			asset.set_lod_range(i, ranges[i])
		asset.set_block_signals(false)


func _build_grass_lods() -> Array[Mesh]:
	# LOD0 three crossed blade fans, LOD1 two, LOD2 one. Blades are built one
	# unit tall so the wind shader can use VERTEX.y directly as the tip weight;
	# the instance scale sets the real height (about 0.35 - 0.6 m).
	return [
		_build_grass_clump(3, 4, 0.045, 1.0, 14),
		_build_grass_clump(2, 3, 0.055, 0.95, 8),
		_build_grass_clump(1, 2, 0.07, 0.9, 5),
	]


func _build_grass_clump(planes: int, segments: int, width: float, height: float, blades: int) -> ArrayMesh:
	var verts := PackedVector3Array()
	var normals := PackedVector3Array()
	var tangents := PackedFloat32Array()
	var uvs := PackedVector2Array()
	var colors := PackedColorArray()
	var indices := PackedInt32Array()
	var rng := RandomNumberGenerator.new()
	rng.seed = 991 + planes * 131 + segments * 17 + blades

	for p in planes:
		var angle := float(p) * PI / float(maxi(planes, 1))
		var basis := Basis(Vector3.UP, angle)
		var blade_normal := (basis * Vector3(0.0, 0.55, 1.0)).normalized()
		var tangent := (basis * Vector3(1.0, 0.0, 0.0)).normalized()
		for b in blades:
			var offset := basis * Vector3(rng.randf_range(-0.18, 0.18), 0.0, rng.randf_range(-0.18, 0.18))
			var bend := basis * Vector3(rng.randf_range(-0.10, 0.10), 0.0, rng.randf_range(-0.08, 0.08))
			var blade_h := height * rng.randf_range(0.7, 1.15)
			var blade_w := width * rng.randf_range(0.8, 1.2)
			var start := verts.size()
			for s in segments + 1:
				var t := float(s) / float(segments)
				var half_w := blade_w * (1.0 - t * 0.92) * 0.5
				var curl := bend * (t * t) + basis * Vector3(0.0, 0.0, 0.06 * t * t)
				var base_pos := offset + curl + Vector3(0.0, blade_h * t, 0.0)
				var left := base_pos + basis * Vector3(-half_w, 0.0, 0.0)
				var right := base_pos + basis * Vector3(half_w, 0.0, 0.0)
				for v: Vector3 in [left, right]:
					verts.push_back(v)
					normals.push_back(blade_normal)
					tangents.append(tangent.x)
					tangents.append(tangent.y)
					tangents.append(tangent.z)
					tangents.append(1.0)
					uvs.push_back(Vector2(1.0 if v == right else 0.0, t))
					colors.push_back(Color(1.0, 1.0, 1.0, 1.0))
				if s > 0:
					var row := start + (s - 1) * 2
					indices.append(row)
					indices.append(row + 1)
					indices.append(row + 2)
					indices.append(row + 1)
					indices.append(row + 3)
					indices.append(row + 2)
	return _make_mesh(verts, normals, tangents, uvs, colors, indices)


func _build_shrub_lods() -> Array[Mesh]:
	return [_build_shrub(5, 1), _build_shrub(3, 1), _build_shrub(1, 0)]


func _build_shrub(lumps: int, subdiv: int) -> ArrayMesh:
	var verts := PackedVector3Array()
	var normals := PackedVector3Array()
	var tangents := PackedFloat32Array()
	var uvs := PackedVector2Array()
	var colors := PackedColorArray()
	var indices := PackedInt32Array()
	var rng := RandomNumberGenerator.new()
	rng.seed = 7717 + lumps * 97 + subdiv

	for i in lumps:
		var radius := rng.randf_range(0.34, 0.52)
		var center := Vector3(rng.randf_range(-0.42, 0.42), radius * 0.85, rng.randf_range(-0.42, 0.42))
		_append_icosphere(verts, normals, tangents, uvs, colors, indices, center,
				radius, subdiv, false, 0.22, 3.1 + i * 1.7)
	return _make_mesh(verts, normals, tangents, uvs, colors, indices)


func _build_rock_lods() -> Array[Mesh]:
	return [_build_rock(2, 0.55), _build_rock(1, 0.5), _build_rock(0, 0.45)]


func _build_rock(subdiv: int, size: float) -> ArrayMesh:
	var verts := PackedVector3Array()
	var normals := PackedVector3Array()
	var tangents := PackedFloat32Array()
	var uvs := PackedVector2Array()
	var colors := PackedColorArray()
	var indices := PackedInt32Array()
	_append_icosphere(verts, normals, tangents, uvs, colors, indices, Vector3(0.0, size * 0.55, 0.0),
			size, subdiv, true, 0.38, 12.9)
	return _make_mesh(verts, normals, tangents, uvs, colors, indices)


const _ICO_VERTICES := [
	Vector3(-0.525731, 0.850651, 0.0), Vector3(0.525731, 0.850651, 0.0),
	Vector3(-0.525731, -0.850651, 0.0), Vector3(0.525731, -0.850651, 0.0),
	Vector3(0.0, -0.525731, 0.850651), Vector3(0.0, 0.525731, 0.850651),
	Vector3(0.0, -0.525731, -0.850651), Vector3(0.0, 0.525731, -0.850651),
	Vector3(0.850651, 0.0, -0.525731), Vector3(0.850651, 0.0, 0.525731),
	Vector3(-0.850651, 0.0, -0.525731), Vector3(-0.850651, 0.0, 0.525731),
]

const _ICO_FACES := [
	0, 11, 5, 0, 5, 1, 0, 1, 7, 0, 7, 10, 0, 10, 11,
	1, 5, 9, 5, 11, 4, 11, 10, 2, 10, 7, 6, 7, 1, 8,
	3, 9, 4, 3, 4, 2, 3, 2, 6, 3, 6, 8, 3, 8, 9,
	4, 9, 5, 2, 4, 11, 6, 2, 10, 8, 6, 7, 9, 8, 1,
]


func _append_icosphere(verts: PackedVector3Array, normals: PackedVector3Array,
		tangents: PackedFloat32Array, uvs: PackedVector2Array, colors: PackedColorArray,
		indices: PackedInt32Array, center: Vector3, radius: float, subdiv: int,
		flat: bool, displace: float, noise_seed: float) -> void:
	var positions: Array[Vector3] = []
	for v in _ICO_VERTICES:
		positions.append((v as Vector3).normalized())
	var faces: Array[int] = []
	faces.assign(_ICO_FACES)
	for s in subdiv:
		var cache: Dictionary = {}
		var next_faces: Array[int] = []
		for f in range(0, faces.size(), 3):
			var a := faces[f]
			var b := faces[f + 1]
			var c := faces[f + 2]
			var ab := _ico_midpoint(positions, cache, a, b)
			var bc := _ico_midpoint(positions, cache, b, c)
			var ca := _ico_midpoint(positions, cache, c, a)
			next_faces.append_array([a, ab, ca, b, bc, ab, c, ca, bc, ab, bc, ca])
		faces = next_faces

	# Displace along the radial direction with a deterministic hash. Shared
	# positions are displaced before duplication so flat faces never crack.
	var displaced: Array[Vector3] = []
	for p in positions:
		var n := _value_noise(p, noise_seed)
		displaced.append(p * (1.0 + (n - 0.5) * 2.0 * displace))

	for f in range(0, faces.size(), 3):
		var p0: Vector3 = center + displaced[faces[f]] * radius
		var p1: Vector3 = center + displaced[faces[f + 1]] * radius
		var p2: Vector3 = center + displaced[faces[f + 2]] * radius
		# Keep a consistent outward winding: if the triangle faces inward, swap
		# two corners. A flipped winding would be culled and look like a hole.
		if (p1 - p0).cross(p2 - p0).dot(p0 - center) < 0.0:
			var tmp := p1
			p1 = p2
			p2 = tmp
		var tri_normal := (p1 - p0).cross(p2 - p0).normalized()
		var tangent := (p1 - p0).normalized()
		for p: Vector3 in [p0, p1, p2]:
			verts.push_back(p)
			if flat:
				normals.push_back(tri_normal)
			else:
				normals.push_back((p - center).normalized())
			tangents.append(tangent.x)
			tangents.append(tangent.y)
			tangents.append(tangent.z)
			tangents.append(1.0)
			uvs.push_back(Vector2(p.x * 0.5 + 0.5, p.z * 0.5 + 0.5))
			colors.push_back(Color(1.0, 1.0, 1.0, 1.0))
		# Godot treats clockwise triangles as front faces, so reverse the
		# counter-clockwise (outward) order built above.
		var base := verts.size() - 3
		indices.append(base)
		indices.append(base + 2)
		indices.append(base + 1)


func _ico_midpoint(positions: Array[Vector3], cache: Dictionary, a: int, b: int) -> int:
	var key := "%d_%d" % [mini(a, b), maxi(a, b)]
	if cache.has(key):
		return cache[key]
	var mid := ((positions[a] + positions[b]) * 0.5).normalized()
	positions.append(mid)
	cache[key] = positions.size() - 1
	return cache[key]


func _value_noise(p: Vector3, s: float) -> float:
	# Cheap 3D value noise: three decorrelated sines, enough for angular rock shapes.
	var n := sin(p.x * 7.31 + s) * 0.5 + 0.5
	n += sin(p.y * 11.17 + s * 1.7) * 0.5 + 0.5
	n += sin(p.z * 9.03 + s * 2.3) * 0.5 + 0.5
	return n / 3.0


func _make_mesh(verts: PackedVector3Array, normals: PackedVector3Array, tangents: PackedFloat32Array,
		uvs: PackedVector2Array, colors: PackedColorArray, indices: PackedInt32Array) -> ArrayMesh:
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_NORMAL] = normals
	arrays[Mesh.ARRAY_TANGENT] = tangents
	arrays[Mesh.ARRAY_TEX_UV] = uvs
	arrays[Mesh.ARRAY_COLOR] = colors
	arrays[Mesh.ARRAY_INDEX] = indices
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	return mesh


# ---------------------------------------------------------------- scatter

func _clear_instances() -> void:
	if _instancer == null:
		return
	for id in _mesh_ids:
		if id >= 0:
			_instancer.clear_by_mesh(id)


func _scatter_center() -> Vector3:
	var center: Vector3 = _terrain.get_clipmap_target_position()
	if center.length_squared() < 1.0:
		var cam := get_viewport().get_camera_3d() if is_inside_tree() else null
		if cam != null:
			center = cam.global_position
	if center.length_squared() < 1.0:
		var locs: Array[Vector2i] = _data.get_region_locations()
		if locs.size() > 0:
			var region_extent: float = float(_terrain.get_region_size()) * _terrain.get_vertex_spacing()
			center = Vector3((float(locs[0].x) + 0.5) * region_extent, 0.0,
					(float(locs[0].y) + 0.5) * region_extent)
	return center


func scatter() -> void:
	if _terrain == null:
		_terrain = _find_terrain()
	if _terrain == null:
		push_error("FoliageScatter: cannot scatter without a Terrain3D node")
		return
	_data = _terrain.get_data()
	_instancer = _terrain.get_instancer()
	if _data == null or _instancer == null:
		push_error("FoliageScatter: terrain data or instancer is not available")
		return

	var started := Time.get_ticks_msec()
	if not _meshes_built and not _build_meshes():
		return
	_clear_instances()

	var rng := RandomNumberGenerator.new()
	rng.seed = scatter_seed
	var center := _scatter_center()
	var q: Dictionary = QUALITY[quality]
	var grass_cap: int = int(float(max_instances) * (1.0 - float(q["rock_ratio"]) - float(q["shrub_ratio"])))
	var shrub_cap: int = int(float(max_instances) * float(q["shrub_ratio"]))
	var rock_cap: int = max_instances - grass_cap - shrub_cap

	var grass_xf: Array[Transform3D] = []
	var grass_colors := PackedColorArray()
	var shrub_xf: Array[Transform3D] = []
	var shrub_colors := PackedColorArray()
	var rock_xf: Array[Transform3D] = []
	var rock_colors := PackedColorArray()
	var grass_slope_sum := 0.0
	var shrub_slope_sum := 0.0
	var rock_slope_sum := 0.0

	var half: float = scatter_radius
	var step: float = maxf(cell_spacing, 0.5)
	var x := center.x - half
	while x <= center.x + half:
		var z := center.z - half
		while z <= center.z + half:
			var pos := Vector3(x + rng.randf_range(-0.5, 0.5) * step, 0.0,
					z + rng.randf_range(-0.5, 0.5) * step)
			z += step
			var height := _data.get_height(pos)
			if is_nan(height) or height < water_level:
				continue
			pos.y = height
			var normal := _data.get_normal(pos)
			if normal.is_normalized() == false or is_nan(normal.y):
				continue
			var slope := 1.0 - clampf(normal.y, 0.0, 1.0)
			var ids := _data.get_texture_id(pos)
			if is_nan(ids.x):
				continue
			# Splat weights: the base and overlay IDs are blended by the control blend,
			# so a paint transition contributes partially to both materials.
			var base_id := int(ids.x)
			var overlay_id := int(ids.y)
			var blend := clampf(ids.z, 0.0, 1.0)
			var grass_weight := 0.0
			if grass_texture_ids.has(base_id):
				grass_weight += 1.0 - blend
			if grass_texture_ids.has(overlay_id):
				grass_weight += blend
			var rock_weight := 0.0
			if rock_texture_ids.has(base_id):
				rock_weight += 1.0 - blend
			if rock_texture_ids.has(overlay_id):
				rock_weight += blend

			if slope <= grass_max_slope and grass_weight > 0.0 and grass_xf.size() < grass_cap:
				if rng.randf() < grass_weight:
					var roll := rng.randf()
					if roll < 0.14 and shrub_xf.size() < shrub_cap and slope <= shrub_max_slope:
						var s_scale := rng.randf_range(0.5, 1.0)
						shrub_xf.append(_make_transform(pos, s_scale, rng))
						shrub_colors.append(_tint(rng, Color(0.85, 1.0, 0.75)))
						shrub_slope_sum += slope
					else:
						# The clump is modelled one metre tall, so the instance scale is
						# the real height: knee-high grass with some taller tufts.
						var g_scale := rng.randf_range(0.32, 0.55)
						grass_xf.append(_make_transform(pos, g_scale, rng))
						grass_colors.append(_tint(rng, Color(0.85, 1.0, 0.7)))
						grass_slope_sum += slope
			elif (slope >= rock_min_slope or (rock_weight > 0.0 and slope >= 0.3)) and rock_xf.size() < rock_cap:
				var rock_prob := clampf(0.08 + rock_weight * 0.25, 0.0, 0.35)
				if rng.randf() > rock_prob:
					continue
				# Mostly pebbles, occasional boulders.
				var r_scale := 0.4 + pow(rng.randf(), 2.0) * 1.6
				rock_xf.append(_make_transform(pos, r_scale, rng))
				rock_colors.append(_tint(rng, Color(1.0, 1.0, 1.0)))
				rock_slope_sum += slope
			if grass_xf.size() >= grass_cap and shrub_xf.size() >= shrub_cap and rock_xf.size() >= rock_cap:
				break
		x += step
		if grass_xf.size() >= grass_cap and shrub_xf.size() >= shrub_cap and rock_xf.size() >= rock_cap:
			break

	var placed := {
		TYPE_GRASS: grass_xf,
		TYPE_SHRUB: shrub_xf,
		TYPE_ROCK: rock_xf,
	}
	_placed = placed
	_slope_sum = { TYPE_GRASS: grass_slope_sum, TYPE_SHRUB: shrub_slope_sum, TYPE_ROCK: rock_slope_sum }

	# Store all transforms first, then queue one MultiMesh update for all meshes.
	_instancer.add_transforms(_mesh_ids[TYPE_GRASS], grass_xf, grass_colors, false)
	_instancer.add_transforms(_mesh_ids[TYPE_SHRUB], shrub_xf, shrub_colors, false)
	_instancer.add_transforms(_mesh_ids[TYPE_ROCK], rock_xf, rock_colors, false)
	_instancer.update_mmis()

	var grass_count := grass_xf.size()
	var shrub_count := shrub_xf.size()
	var rock_count := rock_xf.size()
	var grass_asset := _assets.get_mesh_asset(_mesh_ids[TYPE_GRASS])
	_scatter_ms = Time.get_ticks_msec() - started
	_stats = {
		"grass": grass_count,
		"shrub": shrub_count,
		"rock": rock_count,
		"total": grass_count + shrub_count + rock_count,
		"grass_avg_slope": grass_slope_sum / float(maxi(grass_count, 1)),
		"shrub_avg_slope": shrub_slope_sum / float(maxi(shrub_count, 1)),
		"rock_avg_slope": rock_slope_sum / float(maxi(rock_count, 1)),
		"grass_lod_count": grass_asset.get_lod_count() if grass_asset != null else 0,
		"quality": quality,
		"scatter_ms": _scatter_ms,
	}
	_scattered = true
	scatter_completed.emit(_stats)


func _make_transform(pos: Vector3, scale: float, rng: RandomNumberGenerator) -> Transform3D:
	var basis := Basis(Vector3.UP, rng.randf_range(0.0, TAU))
	basis = basis.scaled(Vector3(scale, scale * rng.randf_range(0.85, 1.2), scale))
	return Transform3D(basis, pos)


func _tint(rng: RandomNumberGenerator, base: Color) -> Color:
	var v := rng.randf_range(0.85, 1.12)
	return Color(base.r * v, base.g * v, base.b * v, 1.0)
