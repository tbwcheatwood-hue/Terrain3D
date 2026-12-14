# Copyright © 2023-2026 Cory Petkovsek, Roope Palmroos, and Contributors.
#
# Procedural PBR fallback textures for Terrain3D.
#
# Generates five offline, tileable ground materials (Grass, Dirt, Rock, Sand,
# Snow) with multi-octave fBm and Worley noise. No external files, no network,
# no addon dependency: only FastNoiseLite-free lattice noise and the Image API.
#
# Channel packing matches the default Terrain3D shader exactly:
#   albedo : RGB = albedo colour, A = height (0..1, mean near 0.5)
#   normal : RGB = tangent-space normal, A = roughness
#            The normal vector length is scaled by an ambient occlusion term,
#            which is how the shader recovers AO (length(nrm.xyz) * 2 - 1).
#
# Every noise field is periodic: lattice rows/columns wrap, the Worley feature
# points wrap in cell space, and the sand ripples use a whole number of waves
# per tile. A tiled quad therefore shows no seam.
#
# Generation runs at the requested size (clamped to a power of two between 64
# and 2048). The noise octaves are built with Image.resize (C++) and are cheap;
# only the colour/normal composition touches every texel.

class_name ProceduralPBR
extends RefCounted

const MIN_SIZE := 64
const MAX_SIZE := 2048
## Internal Worley resolution cap. Feature cells are low frequency, so a 512
## field upscaled to 1024 or 2048 loses nothing visible and stays fast.
const WORLEY_CAP := 512
## Colour/normal composition cap. The result is upscaled to the requested size,
## which keeps a 1024 or 2048 atlas cheap to build at startup.
const COMPOSE_CAP := 512
const TAU := 6.283185307179586
## Terrain3DAssets::MAX_TEXTURES. Not exposed to GDScript by the binding.
const MAX_TEXTURES := 32

## Material definitions. Weights combine three periodic noise fields:
##   macro = very low frequency fBm, detail = high frequency fBm, cell = Worley.
const LAYERS: Array[Dictionary] = [
	{
		"name": "Grass",
		"brand": "Grass",
		"pal_lo": Color(0.094, 0.157, 0.055),
		"pal_hi": Color(0.361, 0.463, 0.169),
		"patch_color": Color(0.451, 0.404, 0.184),
		"patch_mix": 0.30,
		"w_macro": 0.55,
		"w_detail": 0.55,
		"w_cell": 0.18,
		"bias": 0.02,
		"t_macro": 0.45,
		"t_detail": 0.45,
		"t_cell": 0.15,
		"detail_ridged": true,
		"detail_cells": 24,
		"cells": 7,
		"ripple": 0,
		"ripple_weight": 0.0,
		"crevice_weight": 0.10,
		"crevice_darken": 0.25,
		"rough_base": 0.78,
		"rough_var": 0.18,
		"normal_strength": 7.0,
		"ao_gain": 5.0,
		"normal_depth": 1.35,
		"ao_strength": 0.85,
		"ao_light_affect": 0.4,
		"roughness": 0.02,
		"uv_scale": 0.18,
		"detiling_rotation": 0.121,
		"detiling_shift": 0.18,
		"displacement_scale": 0.12,
	},
	{
		"name": "Dirt",
		"brand": "Dirt",
		"pal_lo": Color(0.192, 0.129, 0.086),
		"pal_hi": Color(0.412, 0.302, 0.208),
		"patch_color": Color(0.259, 0.188, 0.129),
		"patch_mix": 0.35,
		"w_macro": 0.62,
		"w_detail": 0.30,
		"w_cell": 0.42,
		"bias": 0.0,
		"t_macro": 0.55,
		"t_detail": 0.25,
		"t_cell": 0.20,
		"detail_ridged": false,
		"detail_cells": 18,
		"cells": 5,
		"ripple": 0,
		"ripple_weight": 0.0,
		"crevice_weight": 0.22,
		"crevice_darken": 0.35,
		"rough_base": 0.86,
		"rough_var": 0.12,
		"normal_strength": 5.0,
		"ao_gain": 4.0,
		"normal_depth": 1.15,
		"ao_strength": 0.9,
		"ao_light_affect": 0.5,
		"roughness": 0.04,
		"uv_scale": 0.2,
		"detiling_rotation": 0.083,
		"detiling_shift": 0.27,
		"displacement_scale": 0.16,
	},
	{
		"name": "Rock",
		"brand": "Rock",
		"pal_lo": Color(0.157, 0.161, 0.169),
		"pal_hi": Color(0.494, 0.482, 0.443),
		"patch_color": Color(0.365, 0.318, 0.263),
		"patch_mix": 0.4,
		"w_macro": 0.48,
		"w_detail": 0.62,
		"w_cell": 0.30,
		"bias": 0.0,
		"t_macro": 0.35,
		"t_detail": 0.55,
		"t_cell": 0.20,
		"detail_ridged": true,
		"detail_cells": 32,
		"cells": 9,
		"ripple": 0,
		"ripple_weight": 0.0,
		"crevice_weight": 0.36,
		"crevice_darken": 0.62,
		"rough_base": 0.72,
		"rough_var": 0.22,
		"normal_strength": 11.0,
		"ao_gain": 7.5,
		"normal_depth": 1.75,
		"ao_strength": 1.0,
		"ao_light_affect": 0.8,
		"roughness": -0.05,
		"uv_scale": 0.24,
		"detiling_rotation": 0.204,
		"detiling_shift": 0.42,
		"displacement_scale": 0.55,
	},
	{
		"name": "Sand",
		"brand": "Sand",
		"pal_lo": Color(0.588, 0.522, 0.376),
		"pal_hi": Color(0.867, 0.796, 0.608),
		"patch_color": Color(0.706, 0.639, 0.478),
		"patch_mix": 0.3,
		"w_macro": 0.4,
		"w_detail": 0.35,
		"w_cell": 0.1,
		"bias": 0.02,
		"t_macro": 0.5,
		"t_detail": 0.35,
		"t_cell": 0.05,
		"detail_ridged": false,
		"detail_cells": 40,
		"cells": 6,
		"ripple": 14,
		"ripple_weight": 0.16,
		"crevice_weight": 0.0,
		"crevice_darken": 0.0,
		"rough_base": 0.90,
		"rough_var": 0.08,
		"normal_strength": 8.0,
		"ao_gain": 3.0,
		"normal_depth": 1.1,
		"ao_strength": 0.7,
		"ao_light_affect": 0.3,
		"roughness": 0.05,
		"uv_scale": 0.16,
		"detiling_rotation": 0.157,
		"detiling_shift": 0.33,
		"displacement_scale": 0.08,
	},
	{
		"name": "Snow",
		"brand": "Snow",
		"pal_lo": Color(0.714, 0.769, 0.871),
		"pal_hi": Color(0.965, 0.976, 1.0),
		"patch_color": Color(0.812, 0.847, 0.914),
		"patch_mix": 0.25,
		"w_macro": 0.50,
		"w_detail": 0.22,
		"w_cell": 0.10,
		"bias": 0.10,
		"t_macro": 0.4,
		"t_detail": 0.15,
		"t_cell": 0.05,
		"detail_ridged": false,
		"detail_cells": 36,
		"cells": 4,
		"ripple": 0,
		"ripple_weight": 0.0,
		"crevice_weight": 0.04,
		"crevice_darken": 0.12,
		"rough_base": 0.42,
		"rough_var": 0.10,
		"normal_strength": 4.0,
		"ao_gain": 2.0,
		"normal_depth": 0.8,
		"ao_strength": 0.5,
		"ao_light_affect": 0.2,
		"roughness": -0.02,
		"uv_scale": 0.3,
		"detiling_rotation": 0.061,
		"detiling_shift": 0.11,
		"displacement_scale": 0.1,
	},
]


## Build every layer at p_size. Returns:
##   albedo : Array[Image] RGBA8 (RGB albedo, A height), mipmapped
##   normal : Array[Image] RGBA8 (RGB normal scaled by AO, A roughness), mipmapped
##   names  : PackedStringArray
##   params : Array[Dictionary] per-layer texture asset settings
static func build_atlas(p_size: int = 1024, p_seed: int = 0) -> Dictionary:
	var size := _snap_size(p_size)
	var albedo: Array[Image] = []
	var normal: Array[Image] = []
	var names := PackedStringArray()
	var params: Array[Dictionary] = []
	for i in range(LAYERS.size()):
		var def: Dictionary = LAYERS[i]
		var layer := _build_layer(size, def, p_seed * 7919 + i * 104729)
		albedo.push_back(layer["albedo"])
		normal.push_back(layer["normal"])
		names.push_back(String(def["name"]))
		var p: Dictionary = layer["params"]
		p["albedo_image"] = layer["albedo"]
		p["normal_image"] = layer["normal"]
		params.push_back(p)
	return {
		"albedo": albedo,
		"normal": normal,
		"names": names,
		"params": params,
		"size": size,
	}


## True when the asset list already points at real texture files, so a caller
## can skip procedural generation.
static func has_external_textures(p_assets: Terrain3DAssets) -> bool:
	if p_assets == null:
		return false
	var list: Array[Terrain3DTextureAsset] = p_assets.get_texture_list()
	for asset in list:
		if asset != null and asset.get_albedo_texture() != null:
			return true
	return false


## Size of the first valid albedo texture in the asset list, or p_fallback.
## Generated layers must match it or the texture array rejects them.
static func suggest_size(p_assets: Terrain3DAssets, p_fallback: int = 1024) -> int:
	if p_assets != null:
		var list: Array[Terrain3DTextureAsset] = p_assets.get_texture_list()
		for asset in list:
			if asset != null and asset.get_albedo_texture() != null:
				var tex: Texture2D = asset.get_albedo_texture()
				return _snap_size(tex.get_width())
	return _snap_size(p_fallback)


## Generate the five fallback materials and append them to p_assets starting at
## its current texture count. Returns the number of texture assets installed.
static func install_into_assets(p_assets: Terrain3DAssets, p_size: int = 1024, p_seed: int = 0) -> int:
	if p_assets == null:
		return 0
	var size := suggest_size(p_assets, p_size)
	var atlas := build_atlas(size, p_seed)
	# Texture arrays require every layer to share the size, format and mipmap
	# settings of the first texture, so match what the asset list already uses.
	var target_format := _existing_format(p_assets)
	if target_format >= 0:
		for img in atlas["albedo"]:
			_match_format(img, target_format)
		for img in atlas["normal"]:
			_match_format(img, target_format)
	var start: int = p_assets.get_texture_count()
	var names: PackedStringArray = atlas["names"]
	var albedo_imgs: Array[Image] = atlas["albedo"]
	var normal_imgs: Array[Image] = atlas["normal"]
	var params: Array[Dictionary] = atlas["params"]
	var installed := 0
	for i in range(names.size()):
		var id := start + i
		if id >= MAX_TEXTURES:
			break
		var p: Dictionary = params[i]
		var asset := Terrain3DTextureAsset.new()
		asset.set_asset_name(String(p["name"]))
		asset.set_albedo_color(Color(1.0, 1.0, 1.0, 1.0))
		asset.set_albedo_texture(ImageTexture.create_from_image(albedo_imgs[i]))
		asset.set_normal_texture(ImageTexture.create_from_image(normal_imgs[i]))
		asset.set_normal_depth(float(p["normal_depth"]))
		asset.set_ao_strength(float(p["ao_strength"]))
		asset.set_ao_light_affect(float(p["ao_light_affect"]))
		asset.set_roughness(float(p["roughness"]))
		asset.set_uv_scale(float(p["uv_scale"]))
		asset.set_detiling_rotation(float(p["detiling_rotation"]))
		asset.set_detiling_shift(float(p["detiling_shift"]))
		asset.set_displacement_scale(float(p["displacement_scale"]))
		p_assets.set_texture_asset(id, asset)
		installed += 1
	p_assets.update_texture_list()
	return installed


# ----
# Layer composition
# ----

static func _build_layer(p_size: int, p_def: Dictionary, p_seed: int) -> Dictionary:
	var size: int = mini(p_size, COMPOSE_CAP)
	var macro := _fbm(size, 4, 5, 0.55, p_seed + 11, false)
	var detail := _fbm(size, int(p_def["detail_cells"]), 4, 0.5, p_seed + 37, bool(p_def["detail_ridged"]))
	var cell := _worley_image(size, int(p_def["cells"]), p_seed + 71, 0.85)
	var macro_data := macro.get_data()
	var detail_data := detail.get_data()
	var cell_data := cell.get_data()

	var pal_lo: Color = p_def["pal_lo"]
	var pal_hi: Color = p_def["pal_hi"]
	var patch_color: Color = p_def["patch_color"]
	var patch_mix := float(p_def["patch_mix"])
	var w_macro := float(p_def["w_macro"])
	var w_detail := float(p_def["w_detail"])
	var w_cell := float(p_def["w_cell"])
	var bias := float(p_def["bias"])
	var t_macro := float(p_def["t_macro"])
	var t_detail := float(p_def["t_detail"])
	var t_cell := float(p_def["t_cell"])
	var ripple_count := int(p_def["ripple"])
	var ripple_weight := float(p_def["ripple_weight"])
	var crevice_weight := float(p_def["crevice_weight"])
	var crevice_darken := float(p_def["crevice_darken"])
	var rough_base := float(p_def["rough_base"])
	var rough_var := float(p_def["rough_var"])
	var inv_255 := 0.00392156862745098

	var count := size * size
	var albedo := PackedByteArray()
	albedo.resize(count * 4)
	var height := PackedFloat32Array()
	height.resize(count)
	var roughness := PackedFloat32Array()
	roughness.resize(count)
	var inv_size := 1.0 / float(size)

	for y in range(size):
		var row := y * size
		var ripple_phase := TAU * float(ripple_count) * (float(y) + 0.5) * inv_size
		for x in range(size):
			var i := row + x
			var m := float(macro_data[i]) * inv_255
			var d := float(detail_data[i]) * inv_255
			var c := float(cell_data[i]) * inv_255
			var h := bias + w_macro * m + w_detail * d + w_cell * c
			if ripple_count > 0:
				# Warp the wave with the macro field so ripples bend like sand.
				h += ripple_weight * (0.5 + 0.5 * sin(ripple_phase + m * 9.0))
			if crevice_weight > 0.0:
				h -= crevice_weight * smoothstep(0.18, 0.52, c)
			h = clamp(h, 0.0, 1.0)

			var t := clamp(t_macro * m + t_detail * d + t_cell * c + (h - 0.5) * 0.35, 0.0, 1.0)
			var col := pal_lo.lerp(pal_hi, t)
			var patch := clamp((m - 0.52) * 3.2, 0.0, 1.0)
			if patch_mix > 0.0:
				col = col.lerp(patch_color, patch * patch_mix)
			if crevice_darken > 0.0:
				var crevice := smoothstep(0.12, 0.42, c)
				col = col.darkened(crevice * crevice_darken * 0.6)

			var o := i * 4
			albedo[o] = int(clamp(col.r * 255.0, 0.0, 255.0))
			albedo[o + 1] = int(clamp(col.g * 255.0, 0.0, 255.0))
			albedo[o + 2] = int(clamp(col.b * 255.0, 0.0, 255.0))
			albedo[o + 3] = int(clamp(h * 255.0, 0.0, 255.0))
			height[i] = h
			roughness[i] = clamp(rough_base + (d - 0.5) * rough_var, 0.02, 1.0)

	var albedo_img := Image.create_from_data(size, size, false, Image.FORMAT_RGBA8, albedo)
	var normal_img := _normal_from_height(size, height, roughness, float(p_def["normal_strength"]), float(p_def["ao_gain"]))
	if size != p_size:
		albedo_img.resize(p_size, p_size, Image.INTERPOLATE_CUBIC)
		normal_img.resize(p_size, p_size, Image.INTERPOLATE_CUBIC)

	albedo_img.generate_mipmaps()
	normal_img.generate_mipmaps()

	var params := {
		"name": String(p_def["brand"]),
		"normal_depth": float(p_def["normal_depth"]),
		"ao_strength": float(p_def["ao_strength"]),
		"ao_light_affect": float(p_def["ao_light_affect"]),
		"roughness": float(p_def["roughness"]),
		"uv_scale": float(p_def["uv_scale"]),
		"detiling_rotation": float(p_def["detiling_rotation"]),
		"detiling_shift": float(p_def["detiling_shift"]),
		"displacement_scale": float(p_def["displacement_scale"]),
	}
	return { "albedo": albedo_img, "normal": normal_img, "params": params }


## Derive a seamless tangent-space normal map from the height channel using
## wrapped central differences. AO is derived from the local height deficit and
## baked into the encoded normal length, which is how the shader reads it.
static func _normal_from_height(p_size: int, p_height: PackedFloat32Array,
		p_rough: PackedFloat32Array, p_normal_strength: float, p_ao_gain: float) -> Image:
	var size := p_size
	var count := size * size
	var data := PackedByteArray()
	data.resize(count * 4)
	var inv_255 := 0.00392156862745098
	for y in range(size):
		var y_up := (y - 1 + size) % size
		var y_down := (y + 1) % size
		var row := y * size
		var row_up := y_up * size
		var row_down := y_down * size
		for x in range(size):
			var i := row + x
			var x_left := (x - 1 + size) % size
			var x_right := (x + 1) % size
			var h := p_height[i]
			var hl := p_height[row + x_left]
			var hr := p_height[row + x_right]
			var hu := p_height[row_up + x]
			var hd := p_height[row_down + x]
			var nx := (hl - hr) * p_normal_strength
			var ny := (hu - hd) * p_normal_strength
			var inv_len := 1.0 / sqrt(nx * nx + ny * ny + 1.0)
			nx *= inv_len
			ny *= inv_len
			var nz := inv_len
			# Ambient occlusion: lower than the surrounding mean = crevice.
			var mean := (hl + hr + hu + hd) * 0.25
			var ao := clamp(1.0 - max(0.0, mean - h) * p_ao_gain, 0.0, 1.0)
			# Shorten the encoded vector in occluded areas; the shader decodes
			# length(nrm) * 2 - 1 as AO and then normalizes the direction.
			var scale: float = 0.18 + 0.82 * ao
			var o := i * 4
			data[o] = int(clamp((nx * scale * 0.5 + 0.5) * 255.0, 0.0, 255.0))
			data[o + 1] = int(clamp((ny * scale * 0.5 + 0.5) * 255.0, 0.0, 255.0))
			data[o + 2] = int(clamp((nz * scale * 0.5 + 0.5) * 255.0, 0.0, 255.0))
			data[o + 3] = int(clamp(p_rough[i] * 255.0, 0.0, 255.0))
	var img := Image.create_from_data(size, size, false, Image.FORMAT_RGBA8, data)
	return img


# ----
# Seamless noise
# ----

## Periodic multi-octave value noise. Each octave is a small wrapped lattice
## resized with cubic interpolation, so the field is smooth and tiles exactly
## at the value level: lattice[cells] == lattice[0].
static func _fbm(p_size: int, p_base_cells: int, p_octaves: int, p_persistence: float,
		p_seed: int, p_ridged: bool) -> Image:
	var size := p_size
	var count := size * size
	var accum := PackedFloat32Array()
	accum.resize(count)
	var amplitude := 1.0
	var total := 0.0
	var cells: int = maxi(2, p_base_cells)
	var max_cells: int = maxi(2, size / 2)
	for o in range(p_octaves):
		var lat := _lattice(min(cells, max_cells), p_seed + o * 1013, p_ridged)
		lat.resize(size, size, Image.INTERPOLATE_CUBIC)
		var bytes := lat.get_data()
		var amp := amplitude
		for i in range(count):
			accum[i] += float(bytes[i]) * amp
		total += amplitude
		amplitude *= p_persistence
		cells *= 2
	var out := PackedByteArray()
	out.resize(count)
	var normalizer: float = 1.0 / maxf(total, 0.0001)
	for i in range(count):
		out[i] = int(clamp(accum[i] * normalizer, 0.0, 255.0))
	return Image.create_from_data(size, size, false, Image.FORMAT_L8, out)


## Wrapped random lattice with a duplicate final row/column so the resized
## field meets itself at the tile border.
static func _lattice(p_cells: int, p_seed: int, p_ridged: bool) -> Image:
	var cells: int = maxi(2, p_cells)
	var n: int = cells + 1
	var img := Image.create_empty(n, n, false, Image.FORMAT_L8)
	for y in range(n):
		var wy: int = y % cells
		for x in range(n):
			var v := _hash01(x % cells, wy, p_seed)
			if p_ridged:
				v = 1.0 - abs(2.0 * v - 1.0)
			var b := int(clamp(v * 255.0, 0.0, 255.0))
			img.set_pixel(x, y, Color8(b, b, b, 255))
	return img


## Seamless Worley (cellular) field. Feature points wrap in cell space, so the
## pattern repeats at the tile border. Computed at a capped resolution and
## upscaled; crevices are low frequency so no visible detail is lost.
static func _worley_image(p_size: int, p_cells: int, p_seed: int, p_jitter: float) -> Image:
	var size := p_size
	var cells: int = maxi(2, p_cells)
	var work: int = mini(size, WORLEY_CAP)
	var points := PackedVector2Array()
	points.resize(cells * cells)
	for cy in range(cells):
		for cx in range(cells):
			var jx := (_hash01(cx, cy, p_seed + 1) - 0.5) * p_jitter
			var jy := (_hash01(cx, cy, p_seed + 2) - 0.5) * p_jitter
			points[cy * cells + cx] = Vector2(float(cx) + 0.5 + jx, float(cy) + 0.5 + jy)

	var data := PackedByteArray()
	data.resize(work * work)
	var inv_work := 1.0 / float(work)
	var scale := float(cells)
	for py in range(work):
		var fy := (float(py) + 0.5) * inv_work * scale
		var cy := int(floor(fy))
		for px in range(work):
			var fx := (float(px) + 0.5) * inv_work * scale
			var cx := int(floor(fx))
			var best := 9.0
			for oy in range(-1, 2):
				var gy: int = (cy + oy)
				var wy: int = posmod(gy, cells)
				var base_y: float = floorf(float(gy) / float(cells)) * float(cells)
				for ox in range(-1, 2):
					var gx: int = (cx + ox)
					var wx: int = posmod(gx, cells)
					var base_x: float = floorf(float(gx) / float(cells)) * float(cells)
					var p: Vector2 = points[wy * cells + wx]
					var dx: float = p.x + base_x - fx
					var dy: float = p.y + base_y - fy
					var d: float = dx * dx + dy * dy
					if d < best:
						best = d
			# Cell-space nearest distance is 0..~1; spread it over 0..1.
			data[py * work + px] = int(clamp(sqrt(best) * 0.85 * 255.0, 0.0, 255.0))
	var img := Image.create_from_data(work, work, false, Image.FORMAT_L8, data)
	if work != size:
		img.resize(size, size, Image.INTERPOLATE_CUBIC)
	return img


## Image format of the first valid albedo texture in the list, or -1.
static func _existing_format(p_assets: Terrain3DAssets) -> int:
	var list: Array[Terrain3DTextureAsset] = p_assets.get_texture_list()
	for asset in list:
		if asset != null and asset.get_albedo_texture() != null:
			return asset.get_albedo_texture().get_image().get_format()
	return -1


## Convert a generated RGBA8 image to the format used by the existing set.
## Compressed formats are what the editor's VRAM compression import produces,
## so a fallback layer must match or the texture array rejects the whole list.
static func _match_format(p_img: Image, p_format: int) -> void:
	if p_img.get_format() == p_format or p_format == Image.FORMAT_RGBA8:
		return
	var mode := -1
	match p_format:
		Image.FORMAT_DXT1, Image.FORMAT_DXT3, Image.FORMAT_DXT5:
			mode = Image.COMPRESS_S3TC
		Image.FORMAT_BPTC_RGBA:
			mode = Image.COMPRESS_BPTC
		Image.FORMAT_ETC2_RGB8, Image.FORMAT_ETC2_RGBA8, Image.FORMAT_ETC2_RGB8A1:
			mode = Image.COMPRESS_ETC2
		Image.FORMAT_ASTC_4x4:
			mode = Image.COMPRESS_ASTC
		_:
			mode = -1
	if mode < 0:
		return
	p_img.compress(mode)
	if not p_img.has_mipmaps():
		p_img.generate_mipmaps()


static func _snap_size(p_size: int) -> int:
	var size := clamp(p_size, MIN_SIZE, MAX_SIZE)
	# Round down to a power of two so every layer matches for the texture array.
	var snapped := 1
	while snapped * 2 <= size:
		snapped *= 2
	return snapped


## Deterministic 32-bit hash -> float in 0..1, wrapped lattice friendly.
static func _hash01(p_x: int, p_y: int, p_seed: int) -> float:
	var h: int = (p_x * 374761393 + p_y * 668265263 + p_seed * 2246822519) & 0xFFFFFFFF
	h = ((h ^ (h >> 13)) * 1274126177) & 0xFFFFFFFF
	h = (h ^ (h >> 16)) & 0xFFFFFFFF
	return float(h) / 4294967295.0
