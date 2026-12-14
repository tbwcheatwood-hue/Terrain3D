class_name AvatarMaterialLibrary
extends RefCounted

const TEX_SIZE := 128

static var _pattern_textures: Dictionary = {}

var _zone_materials: Dictionary = {}
var _slot_override_materials: Dictionary = {}


static func get_pattern_maps(p_pattern: String) -> Dictionary:
	var pat := p_pattern if p_pattern in ["matte", "leather", "carbon", "camo", "metallic", "glowing"] else "matte"
	if _pattern_textures.has(pat):
		return _pattern_textures[pat]

	var albedo_img := Image.create(TEX_SIZE, TEX_SIZE, false, Image.FORMAT_RGBA8)
	var rough_img := Image.create(TEX_SIZE, TEX_SIZE, false, Image.FORMAT_L8)
	var height_img := Image.create(TEX_SIZE, TEX_SIZE, false, Image.FORMAT_RF)

	for y in range(TEX_SIZE):
		for x in range(TEX_SIZE):
			var u := float(x) / float(TEX_SIZE)
			var v := float(y) / float(TEX_SIZE)
			var h_val := 0.5
			var r_val := 0.85
			var c := Color(1.0, 1.0, 1.0, 1.0)

			match pat:
				"matte":
					var weave := sin(u * TAU * 32.0) * sin(v * TAU * 32.0) * 0.04
					var grain := _hash2(x, y) * 0.03
					h_val = 0.5 + weave + grain
					var shade := 0.96 + weave + grain
					c = Color(shade, shade, shade, 1.0)
					r_val = clampf(0.92 + grain, 0.7, 1.0)
				"leather":
					var cell := _voronoi_cell(u * 14.0, v * 14.0, 14)
					h_val = 0.35 + cell * 0.45
					var shade := 0.84 + cell * 0.16
					c = Color(shade, shade * 0.98, shade * 0.95, 1.0)
					r_val = clampf(0.75 + (1.0 - cell) * 0.25, 0.55, 1.0)
				"carbon":
					var tx := int(floor(u * 32.0))
					var ty := int(floor(v * 32.0))
					var checker := ((tx + ty) & 1) == 0
					var diag := fmod(u * 32.0 + v * 32.0, 2.0)
					var sheen := 0.72 if checker else 0.98
					if diag < 0.25:
						sheen *= 0.88
					h_val = 0.40 if checker else 0.65
					c = Color(sheen, sheen, sheen, 1.0)
					r_val = 0.52 if checker else 0.82
				"camo":
					var n1 := _fbm(u * 5.0, v * 5.0)
					var n2 := _fbm(u * 10.0 + 3.7, v * 10.0 + 1.9)
					if n1 > 0.62:
						c = Color(0.58, 0.60, 0.52, 1.0)
						h_val = 0.56
						r_val = 0.94
					elif n2 > 0.55:
						c = Color(0.76, 0.78, 0.70, 1.0)
						h_val = 0.52
						r_val = 0.90
					else:
						c = Color(1.0, 1.0, 1.0, 1.0)
						h_val = 0.48
						r_val = 0.86
				"metallic":
					var streak := _fbm(u * 24.0, v * 4.0) * 0.14 + _hash2(x, y / 4) * 0.04
					h_val = 0.48 + streak
					var shade := clampf(0.90 + streak, 0.78, 1.0)
					c = Color(shade, shade, shade, 1.0)
					r_val = clampf(0.78 - streak * 0.5, 0.5, 1.0)
				"glowing":
					var gx := absf(fmod(u * 8.0, 1.0) - 0.5) * 2.0
					var gy := absf(fmod(v * 8.0, 1.0) - 0.5) * 2.0
					var circuit := 1.0 if (gx > 0.84 or gy > 0.84) else 0.0
					h_val = 0.72 if circuit > 0.5 else 0.45
					c = Color(1.0, 1.0, 1.0, 1.0) if circuit > 0.5 else Color(0.82, 0.88, 0.95, 1.0)
					r_val = 0.35 if circuit > 0.5 else 0.70

			albedo_img.set_pixel(x, y, c)
			rough_img.set_pixel(x, y, Color(r_val, r_val, r_val, 1.0))
			height_img.set_pixel(x, y, Color(h_val, 0.0, 0.0, 1.0))

	var normal_img := _height_to_normal(height_img, 1.8 if pat != "matte" else 0.7)
	var maps := {
		"albedo": ImageTexture.create_from_image(albedo_img),
		"normal": ImageTexture.create_from_image(normal_img),
		"roughness": ImageTexture.create_from_image(rough_img),
	}
	_pattern_textures[pat] = maps
	return maps


static func _hash2(p_x: int, p_y: int) -> float:
	var n := (p_x * 374761393 + p_y * 668265263) ^ 0x5bf03635
	n = (n ^ (n >> 13)) * 1274126177
	n = n ^ (n >> 16)
	return float(n & 0x7fff) / 32767.0


static func _value_noise(p_x: float, p_y: float) -> float:
	var xi := int(floor(p_x))
	var yi := int(floor(p_y))
	var xf := p_x - float(xi)
	var yf := p_y - float(yi)
	var u := xf * xf * (3.0 - 2.0 * xf)
	var v := yf * yf * (3.0 - 2.0 * yf)
	var a := _hash2(xi & 63, yi & 63)
	var b := _hash2((xi + 1) & 63, yi & 63)
	var c := _hash2(xi & 63, (yi + 1) & 63)
	var d := _hash2((xi + 1) & 63, (yi + 1) & 63)
	return lerpf(lerpf(a, b, u), lerpf(c, d, u), v)


static func _fbm(p_x: float, p_y: float) -> float:
	var total := 0.0
	var amp := 0.5
	var freq := 1.0
	for _i in range(3):
		total += _value_noise(p_x * freq, p_y * freq) * amp
		freq *= 2.0
		amp *= 0.5
	return total


static func _voronoi_cell(p_x: float, p_y: float, p_period: int) -> float:
	var ix := int(floor(p_x))
	var iy := int(floor(p_y))
	var best_d := 99.0
	for dy in range(-1, 2):
		for dx in range(-1, 2):
			var cx := (ix + dx + p_period) % p_period
			var cy := (iy + dy + p_period) % p_period
			var ox := float(ix + dx) + _hash2(cx, cy) * 0.8 + 0.1
			var oy := float(iy + dy) + _hash2(cx + 19, cy + 37) * 0.8 + 0.1
			var d := Vector2(p_x - ox, p_y - oy).length()
			best_d = minf(best_d, d)
	return clampf(1.0 - best_d, 0.0, 1.0)


static func _height_to_normal(p_height: Image, p_strength: float) -> Image:
	var w := p_height.get_width()
	var h := p_height.get_height()
	var norm_img := Image.create(w, h, false, Image.FORMAT_RGBA8)
	for y in range(h):
		for x in range(w):
			var hl := p_height.get_pixel((x - 1 + w) % w, y).r
			var hr := p_height.get_pixel((x + 1) % w, y).r
			var hu := p_height.get_pixel(x, (y - 1 + h) % h).r
			var hd := p_height.get_pixel(x, (y + 1) % h).r
			var dx := (hl - hr) * p_strength
			var dy := (hu - hd) * p_strength
			var n := Vector3(dx, dy, 1.0).normalized()
			norm_img.set_pixel(x, y, Color(n.x * 0.5 + 0.5, n.y * 0.5 + 0.5, n.z * 0.5 + 0.5, 1.0))
	return norm_img


func get_or_update_zone_material(p_zone: String, p_spec: Dictionary) -> StandardMaterial3D:
	var mat: StandardMaterial3D = _zone_materials.get(p_zone, null)
	if mat == null:
		mat = StandardMaterial3D.new()
		_zone_materials[p_zone] = mat
	update_material(mat, p_spec)
	return mat


func get_or_update_slot_material(p_slot: String, p_spec: Dictionary) -> StandardMaterial3D:
	var mat: StandardMaterial3D = _slot_override_materials.get(p_slot, null)
	if mat == null:
		mat = StandardMaterial3D.new()
		_slot_override_materials[p_slot] = mat
	update_material(mat, p_spec)
	return mat


static func update_material(p_mat: StandardMaterial3D, p_spec: Dictionary) -> void:
	if p_mat == null:
		return
	var pat := str(p_spec.get("pattern", "matte"))
	var maps := get_pattern_maps(pat)

	var col := Color.html(str(p_spec.get("color", "#808080")))
	p_mat.albedo_color = col
	p_mat.albedo_texture = maps["albedo"]
	p_mat.metallic = clampf(float(p_spec.get("metallic", 0.0)), 0.0, 1.0)
	p_mat.roughness = clampf(float(p_spec.get("roughness", 0.5)), 0.02, 1.0)
	p_mat.roughness_texture = maps["roughness"]
	p_mat.normal_enabled = true
	p_mat.normal_texture = maps["normal"]
	p_mat.normal_scale = 0.45 if pat in ["carbon", "leather", "camo"] else 0.20
	p_mat.uv1_scale = Vector3(3.0, 3.0, 3.0)

	var em_energy := clampf(float(p_spec.get("emissive_energy", 0.0)), 0.0, 8.0)
	if pat == "glowing" and em_energy < 0.25:
		em_energy = 0.6
	p_mat.emission_enabled = em_energy > 0.001
	if p_mat.emission_enabled:
		var em_col := Color.html(str(p_spec.get("emissive_color", "#000000")))
		if em_col.r + em_col.g + em_col.b < 0.01:
			em_col = col
		p_mat.emission = em_col
		p_mat.emission_energy_multiplier = em_energy
