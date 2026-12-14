class_name AvatarConfig
extends RefCounted

const SLOT_NAMES: PackedStringArray = [
	"hair",
	"facial_hair",
	"headgear",
	"top",
	"bottom",
	"footwear",
	"back",
	"accessory",
]

const MATERIAL_ZONES: PackedStringArray = [
	"skin",
	"hair",
	"eyes",
	"primary",
	"secondary",
	"accent",
	"metal",
	"gear",
	"emissive_fx",
]

const PATTERNS: PackedStringArray = [
	"matte",
	"leather",
	"carbon",
	"camo",
	"metallic",
	"glowing",
]

const THRUSTER_STYLES: PackedStringArray = [
	"jetpack",
	"wings",
	"aura",
	"none",
]

const SLOT_OPTIONS := {
	"hair": ["none", "short_swept", "buzz", "ponytail", "spiky", "bob", "long_waves", "mohawk"],
	"facial_hair": ["none", "stubble_jaw", "goatee", "full_beard", "mustache"],
	"headgear": ["none", "visor_goggles", "aviator_glasses", "tactical_helmet", "flight_helm", "circlet"],
	"top": ["flight_suit", "tunic", "tactical_jacket", "chest_armor", "hoodie_vest"],
	"bottom": ["flight_pants", "cargo_pants", "armored_greaves", "shorts"],
	"footwear": ["thruster_boots", "combat_boots", "sneakers", "armored_sabaton"],
	"back": ["none", "jetpack", "aero_wings", "angel_wings", "cape", "backpack"],
	"accessory": ["none", "utility_belt", "holster_belt", "wrist_gauntlets", "shoulder_pauldron", "energy_blade"],
}

const DEFAULT_PRESET_DIR := "res://avatars"
const ACTIVE_AVATAR_FILE := "res://avatars/_active_avatar.json"

var avatar_name: String = "Vanguard"
var base_mesh_mode: String = "procedural"
var external_glb_path: String = ""

var body: Dictionary = {}
var face: Dictionary = {}
var slots: Dictionary = {}
var materials: Dictionary = {}
var slot_overrides: Dictionary = {}
var flight_fx: Dictionary = {}


func _init() -> void:
	reset_defaults()


func reset_defaults() -> void:
	avatar_name = "Vanguard"
	base_mesh_mode = "procedural"
	external_glb_path = ""
	body = {
		"height": 1.85,
		"build": 0.50,
		"muscle_mass": 0.45,
		"shoulder_width": 0.50,
		"waist_hip_ratio": 0.50,
		"limb_length": 0.50,
		"head_scale": 0.50,
		"posture": 0.50,
	}
	face = {
		"jaw_width": 0.50,
		"jaw_height": 0.50,
		"cheek_prominence": 0.50,
		"nose_length": 0.50,
		"nose_width": 0.50,
		"brow_ridge": 0.50,
		"brow_tilt": 0.50,
	}
	slots = {
		"hair": {"mesh_id": "short_swept", "glb_path": ""},
		"facial_hair": {"mesh_id": "none", "glb_path": ""},
		"headgear": {"mesh_id": "visor_goggles", "glb_path": ""},
		"top": {"mesh_id": "flight_suit", "glb_path": ""},
		"bottom": {"mesh_id": "flight_pants", "glb_path": ""},
		"footwear": {"mesh_id": "thruster_boots", "glb_path": ""},
		"back": {"mesh_id": "jetpack", "glb_path": ""},
		"accessory": {"mesh_id": "utility_belt", "glb_path": ""},
	}
	materials = {
		"skin": _mat_spec("#d8a484", 0.0, 0.58, "#000000", 0.0, "matte"),
		"hair": _mat_spec("#2b211a", 0.05, 0.52, "#000000", 0.0, "matte"),
		"eyes": _mat_spec("#3794ff", 0.05, 0.14, "#0b2e59", 0.35, "glowing"),
		"primary": _mat_spec("#23344d", 0.12, 0.46, "#000000", 0.0, "carbon"),
		"secondary": _mat_spec("#39424e", 0.08, 0.55, "#000000", 0.0, "leather"),
		"accent": _mat_spec("#f26b21", 0.25, 0.35, "#401400", 0.2, "matte"),
		"metal": _mat_spec("#b8c2cc", 0.88, 0.26, "#000000", 0.0, "metallic"),
		"gear": _mat_spec("#2d3238", 0.35, 0.44, "#000000", 0.0, "carbon"),
		"emissive_fx": _mat_spec("#33b8ff", 0.10, 0.20, "#33b8ff", 1.8, "glowing"),
	}
	slot_overrides = {}
	for slot_name in SLOT_NAMES:
		slot_overrides[slot_name] = {
			"enabled": false,
			"color": "#ffffff",
			"metallic": 0.15,
			"roughness": 0.45,
			"emissive_color": "#000000",
			"emissive_energy": 0.0,
			"pattern": "matte",
		}
	flight_fx = {
		"thruster_style": "jetpack",
		"trail_enabled": true,
		"thruster_color": "#33b8ff",
		"boost_color": "#ff7a29",
		"intensity": 1.2,
	}


static func _mat_spec(
		p_col: String,
		p_met: float,
		p_rgh: float,
		p_em_col: String,
		p_em_energy: float,
		p_pattern: String) -> Dictionary:
	return {
		"color": p_col,
		"metallic": p_met,
		"roughness": p_rgh,
		"emissive_color": p_em_col,
		"emissive_energy": p_em_energy,
		"pattern": p_pattern,
	}


func clamp_values() -> void:
	if avatar_name.strip_edges().is_empty():
		avatar_name = "Avatar"
	if base_mesh_mode not in ["procedural", "external_glb"]:
		base_mesh_mode = "procedural"

	body["height"] = clampf(float(body.get("height", 1.85)), 1.45, 2.25)
	for k in ["build", "muscle_mass", "shoulder_width", "waist_hip_ratio", "limb_length", "head_scale", "posture"]:
		body[k] = clampf(float(body.get(k, 0.5)), 0.0, 1.0)

	for k in ["jaw_width", "jaw_height", "cheek_prominence", "nose_length", "nose_width", "brow_ridge", "brow_tilt"]:
		face[k] = clampf(float(face.get(k, 0.5)), 0.0, 1.0)

	for slot_name in SLOT_NAMES:
		var entry: Dictionary = slots.get(slot_name, {})
		var valid_ids: Array = SLOT_OPTIONS[slot_name]
		var mesh_id := str(entry.get("mesh_id", valid_ids[0]))
		if not valid_ids.has(mesh_id) and str(entry.get("glb_path", "")).is_empty():
			mesh_id = valid_ids[0]
		slots[slot_name] = {
			"mesh_id": mesh_id,
			"glb_path": str(entry.get("glb_path", "")),
		}

	for zone in MATERIAL_ZONES:
		var spec: Dictionary = materials.get(zone, _mat_spec("#808080", 0.0, 0.5, "#000000", 0.0, "matte"))
		materials[zone] = _clamp_mat_spec(spec)

	for slot_name in SLOT_NAMES:
		var ov: Dictionary = slot_overrides.get(slot_name, {})
		var clamped := _clamp_mat_spec(ov)
		clamped["enabled"] = bool(ov.get("enabled", false))
		slot_overrides[slot_name] = clamped

	var style := str(flight_fx.get("thruster_style", "jetpack"))
	if not THRUSTER_STYLES.has(style):
		style = "jetpack"
	flight_fx["thruster_style"] = style
	flight_fx["trail_enabled"] = bool(flight_fx.get("trail_enabled", true))
	flight_fx["thruster_color"] = _normalize_hex(str(flight_fx.get("thruster_color", "#33b8ff")), "#33b8ff")
	flight_fx["boost_color"] = _normalize_hex(str(flight_fx.get("boost_color", "#ff7a29")), "#ff7a29")
	flight_fx["intensity"] = clampf(float(flight_fx.get("intensity", 1.2)), 0.0, 3.0)


static func _clamp_mat_spec(p_spec: Dictionary) -> Dictionary:
	var pat := str(p_spec.get("pattern", "matte"))
	if not PATTERNS.has(pat):
		pat = "matte"
	return {
		"color": _normalize_hex(str(p_spec.get("color", "#808080")), "#808080"),
		"metallic": clampf(float(p_spec.get("metallic", 0.0)), 0.0, 1.0),
		"roughness": clampf(float(p_spec.get("roughness", 0.5)), 0.02, 1.0),
		"emissive_color": _normalize_hex(str(p_spec.get("emissive_color", "#000000")), "#000000"),
		"emissive_energy": clampf(float(p_spec.get("emissive_energy", 0.0)), 0.0, 8.0),
		"pattern": pat,
	}


static func _normalize_hex(p_str: String, p_fallback: String) -> String:
	if Color.html_is_valid(p_str):
		return "#" + Color.html(p_str).to_html(false)
	return p_fallback


func to_dict() -> Dictionary:
	clamp_values()
	return {
		"version": 1,
		"avatar_name": avatar_name,
		"base_mesh_mode": base_mesh_mode,
		"external_glb_path": external_glb_path,
		"body": body.duplicate(true),
		"face": face.duplicate(true),
		"slots": slots.duplicate(true),
		"materials": materials.duplicate(true),
		"slot_overrides": slot_overrides.duplicate(true),
		"flight_fx": flight_fx.duplicate(true),
	}


func from_dict(p_dict: Dictionary) -> void:
	reset_defaults()
	if p_dict.has("avatar_name"):
		avatar_name = str(p_dict["avatar_name"])
	if p_dict.has("base_mesh_mode"):
		base_mesh_mode = str(p_dict["base_mesh_mode"])
	if p_dict.has("external_glb_path"):
		external_glb_path = str(p_dict["external_glb_path"])
	if p_dict.get("body") is Dictionary:
		for k in p_dict["body"]:
			if body.has(k):
				body[k] = p_dict["body"][k]
	if p_dict.get("face") is Dictionary:
		for k in p_dict["face"]:
			if face.has(k):
				face[k] = p_dict["face"][k]
	if p_dict.get("slots") is Dictionary:
		for s in p_dict["slots"]:
			if slots.has(s) and p_dict["slots"][s] is Dictionary:
				slots[s] = p_dict["slots"][s].duplicate(true)
	if p_dict.get("materials") is Dictionary:
		for z in p_dict["materials"]:
			if materials.has(z) and p_dict["materials"][z] is Dictionary:
				materials[z] = p_dict["materials"][z].duplicate(true)
	if p_dict.get("slot_overrides") is Dictionary:
		for s in p_dict["slot_overrides"]:
			if slot_overrides.has(s) and p_dict["slot_overrides"][s] is Dictionary:
				slot_overrides[s] = p_dict["slot_overrides"][s].duplicate(true)
	if p_dict.get("flight_fx") is Dictionary:
		for k in p_dict["flight_fx"]:
			if flight_fx.has(k):
				flight_fx[k] = p_dict["flight_fx"][k]
	clamp_values()


func to_json() -> String:
	return JSON.stringify(to_dict(), "\t")


func from_json(p_json: String) -> Error:
	var parsed = JSON.parse_string(p_json)
	if not (parsed is Dictionary):
		return ERR_PARSE_ERROR
	from_dict(parsed)
	return OK


func duplicate_config() -> AvatarConfig:
	var copy := AvatarConfig.new()
	copy.from_dict(to_dict())
	return copy


func save_to_file(p_path: String) -> Error:
	var dir_path := p_path.get_base_dir()
	if not dir_path.is_empty():
		var abs_dir := ProjectSettings.globalize_path(dir_path)
		DirAccess.make_dir_recursive_absolute(abs_dir)
	var file := FileAccess.open(p_path, FileAccess.WRITE)
	if file == null:
		return FileAccess.get_open_error()
	file.store_string(to_json())
	file.close()
	return OK


func load_from_file(p_path: String) -> Error:
	if not FileAccess.file_exists(p_path):
		return ERR_FILE_NOT_FOUND
	var content := FileAccess.get_file_as_string(p_path)
	return from_json(content)


func randomize(p_seed: int = -1) -> void:
	var rng := RandomNumberGenerator.new()
	if p_seed >= 0:
		rng.seed = p_seed
	else:
		rng.randomize()

	var prefixes := ["Aero", "Nova", "Valkyrie", "Orion", "Stratos", "Zenith", "Kestrel", "Hyperion"]
	var suffixes := ["One", "Prime", "X", "MkII", "Drift", "Falcon", "Ranger", "Wing"]
	avatar_name = "%s %s" % [prefixes[rng.randi() % prefixes.size()], suffixes[rng.randi() % suffixes.size()]]
	base_mesh_mode = "procedural"
	external_glb_path = ""

	body["height"] = snappedf(rng.randf_range(1.62, 2.08), 0.01)
	body["build"] = snappedf(rng.randf_range(0.18, 0.85), 0.02)
	body["muscle_mass"] = snappedf(rng.randf_range(0.15, 0.90), 0.02)
	body["shoulder_width"] = snappedf(rng.randf_range(0.20, 0.85), 0.02)
	body["waist_hip_ratio"] = snappedf(rng.randf_range(0.20, 0.82), 0.02)
	body["limb_length"] = snappedf(rng.randf_range(0.25, 0.80), 0.02)
	body["head_scale"] = snappedf(rng.randf_range(0.35, 0.68), 0.02)
	body["posture"] = snappedf(rng.randf_range(0.30, 0.78), 0.02)

	for k in face.keys():
		face[k] = snappedf(rng.randf_range(0.20, 0.80), 0.02)

	for slot_name in SLOT_NAMES:
		var opts: Array = SLOT_OPTIONS[slot_name]
		var idx := rng.randi() % opts.size()
		# Keep non-empty primary clothing mostly visible during randomization
		if slot_name in ["top", "bottom", "footwear"] and opts[idx] == "none":
			idx = 0
		slots[slot_name] = {"mesh_id": str(opts[idx]), "glb_path": ""}

	var skin_tones := ["#f0c3a5", "#deb08d", "#c68b65", "#9d6847", "#69422b", "#d8a484"]
	var hair_tones := ["#1e1815", "#4a2e1d", "#8c5628", "#d2a858", "#b93e25", "#cbd3dc"]
	var eye_tones := ["#3794ff", "#2bd98f", "#d68427", "#a55eff", "#54d6ff"]
	var primary_hue := rng.randf()
	var primary_col := Color.from_hsv(primary_hue, rng.randf_range(0.35, 0.75), rng.randf_range(0.22, 0.55))
	var secondary_col := Color.from_hsv(fmod(primary_hue + 0.08, 1.0), rng.randf_range(0.15, 0.45), rng.randf_range(0.18, 0.36))
	var accent_col := Color.from_hsv(fmod(primary_hue + 0.48, 1.0), rng.randf_range(0.65, 0.95), rng.randf_range(0.70, 0.98))
	var fx_col := Color.from_hsv(fmod(primary_hue + 0.55, 1.0), 0.85, 1.0)

	materials["skin"] = _mat_spec(skin_tones[rng.randi() % skin_tones.size()], 0.0, 0.58, "#000000", 0.0, "matte")
	materials["hair"] = _mat_spec(hair_tones[rng.randi() % hair_tones.size()], 0.05, 0.52, "#000000", 0.0, "matte")
	var e_col: String = eye_tones[rng.randi() % eye_tones.size()]
	materials["eyes"] = _mat_spec(e_col, 0.05, 0.14, e_col, 0.45, "glowing")
	var suits_pat: String = PATTERNS[rng.randi() % (PATTERNS.size() - 1)]
	materials["primary"] = _mat_spec("#" + primary_col.to_html(false), rng.randf_range(0.05, 0.45), rng.randf_range(0.28, 0.65), "#000000", 0.0, suits_pat)
	materials["secondary"] = _mat_spec("#" + secondary_col.to_html(false), 0.08, 0.55, "#000000", 0.0, "leather")
	materials["accent"] = _mat_spec("#" + accent_col.to_html(false), 0.30, 0.32, "#" + accent_col.to_html(false), 0.25, "matte")
	materials["metal"] = _mat_spec("#c4cdd6", 0.90, 0.24, "#000000", 0.0, "metallic")
	materials["gear"] = _mat_spec("#252a30", 0.38, 0.42, "#000000", 0.0, "carbon")
	materials["emissive_fx"] = _mat_spec("#" + fx_col.to_html(false), 0.10, 0.20, "#" + fx_col.to_html(false), 1.9, "glowing")

	var back_id := str(slots["back"]["mesh_id"])
	var t_style := "jetpack"
	if back_id in ["aero_wings", "angel_wings"]:
		t_style = "wings"
	elif back_id in ["cape", "none"]:
		t_style = "aura"
	flight_fx = {
		"thruster_style": t_style,
		"trail_enabled": true,
		"thruster_color": "#" + fx_col.to_html(false),
		"boost_color": "#" + accent_col.to_html(false),
		"intensity": snappedf(rng.randf_range(0.9, 1.8), 0.05),
	}
	clamp_values()


static func list_presets(p_dir_path: String = DEFAULT_PRESET_DIR) -> Array[String]:
	var result: Array[String] = []
	var dir := DirAccess.open(p_dir_path)
	if dir == null:
		return result
	dir.list_dir_begin()
	var fname := dir.get_next()
	while not fname.is_empty():
		if not dir.current_is_dir() and fname.ends_with(".json") and not fname.begins_with("_"):
			result.append(fname)
		fname = dir.get_next()
	dir.list_dir_end()
	result.sort()
	return result


static func ensure_default_presets(p_dir_path: String = DEFAULT_PRESET_DIR) -> void:
	var abs_dir := ProjectSettings.globalize_path(p_dir_path)
	DirAccess.make_dir_recursive_absolute(abs_dir)

	var vanguard_path := p_dir_path.path_join("vanguard.json")
	if not FileAccess.file_exists(vanguard_path):
		var c1 := AvatarConfig.new()
		c1.save_to_file(vanguard_path)

	var valkyrie_path := p_dir_path.path_join("valkyrie.json")
	if not FileAccess.file_exists(valkyrie_path):
		var c2 := AvatarConfig.new()
		c2.avatar_name = "Valkyrie"
		c2.body = {
			"height": 1.80, "build": 0.35, "muscle_mass": 0.38,
			"shoulder_width": 0.42, "waist_hip_ratio": 0.68,
			"limb_length": 0.62, "head_scale": 0.48, "posture": 0.65,
		}
		c2.face = {
			"jaw_width": 0.38, "jaw_height": 0.44, "cheek_prominence": 0.68,
			"nose_length": 0.46, "nose_width": 0.40, "brow_ridge": 0.32, "brow_tilt": 0.62,
		}
		c2.slots["hair"]["mesh_id"] = "ponytail"
		c2.slots["headgear"]["mesh_id"] = "circlet"
		c2.slots["top"]["mesh_id"] = "chest_armor"
		c2.slots["bottom"]["mesh_id"] = "armored_greaves"
		c2.slots["footwear"]["mesh_id"] = "armored_sabaton"
		c2.slots["back"]["mesh_id"] = "angel_wings"
		c2.slots["accessory"]["mesh_id"] = "wrist_gauntlets"
		c2.materials["skin"] = _mat_spec("#e5baa0", 0.0, 0.54, "#000000", 0.0, "matte")
		c2.materials["hair"] = _mat_spec("#d6b56d", 0.06, 0.46, "#000000", 0.0, "matte")
		c2.materials["eyes"] = _mat_spec("#5ee6ff", 0.05, 0.12, "#2cc7ff", 0.65, "glowing")
		c2.materials["primary"] = _mat_spec("#e4e8ee", 0.55, 0.25, "#000000", 0.0, "metallic")
		c2.materials["secondary"] = _mat_spec("#253659", 0.20, 0.42, "#000000", 0.0, "leather")
		c2.materials["accent"] = _mat_spec("#e8b84b", 0.88, 0.22, "#403000", 0.15, "metallic")
		c2.materials["emissive_fx"] = _mat_spec("#64dcff", 0.10, 0.18, "#64dcff", 2.0, "glowing")
		c2.flight_fx = {
			"thruster_style": "wings", "trail_enabled": true,
			"thruster_color": "#64dcff", "boost_color": "#ffd25a", "intensity": 1.35,
		}
		c2.save_to_file(valkyrie_path)

	var sentinel_path := p_dir_path.path_join("sentinel.json")
	if not FileAccess.file_exists(sentinel_path):
		var c3 := AvatarConfig.new()
		c3.avatar_name = "Sentinel"
		c3.body = {
			"height": 2.02, "build": 0.78, "muscle_mass": 0.86,
			"shoulder_width": 0.82, "waist_hip_ratio": 0.30,
			"limb_length": 0.54, "head_scale": 0.46, "posture": 0.55,
		}
		c3.face = {
			"jaw_width": 0.78, "jaw_height": 0.65, "cheek_prominence": 0.55,
			"nose_length": 0.54, "nose_width": 0.58, "brow_ridge": 0.76, "brow_tilt": 0.28,
		}
		c3.slots["hair"]["mesh_id"] = "buzz"
		c3.slots["facial_hair"]["mesh_id"] = "full_beard"
		c3.slots["headgear"]["mesh_id"] = "tactical_helmet"
		c3.slots["top"]["mesh_id"] = "chest_armor"
		c3.slots["bottom"]["mesh_id"] = "armored_greaves"
		c3.slots["footwear"]["mesh_id"] = "combat_boots"
		c3.slots["back"]["mesh_id"] = "aero_wings"
		c3.slots["accessory"]["mesh_id"] = "shoulder_pauldron"
		c3.materials["primary"] = _mat_spec("#3d4a3a", 0.25, 0.52, "#000000", 0.0, "camo")
		c3.materials["secondary"] = _mat_spec("#23272c", 0.20, 0.50, "#000000", 0.0, "carbon")
		c3.materials["accent"] = _mat_spec("#43f098", 0.25, 0.25, "#26d479", 1.1, "glowing")
		c3.materials["emissive_fx"] = _mat_spec("#3ef59b", 0.10, 0.20, "#3ef59b", 1.7, "glowing")
		c3.flight_fx = {
			"thruster_style": "jetpack", "trail_enabled": true,
			"thruster_color": "#3ef59b", "boost_color": "#ff9e2c", "intensity": 1.4,
		}
		c3.save_to_file(sentinel_path)

	var nomad_path := p_dir_path.path_join("nomad.json")
	if not FileAccess.file_exists(nomad_path):
		var c4 := AvatarConfig.new()
		c4.avatar_name = "Stratos Nomad"
		c4.body = {
			"height": 1.78, "build": 0.44, "muscle_mass": 0.40,
			"shoulder_width": 0.48, "waist_hip_ratio": 0.48,
			"limb_length": 0.58, "head_scale": 0.50, "posture": 0.45,
		}
		c4.slots["hair"]["mesh_id"] = "long_waves"
		c4.slots["facial_hair"]["mesh_id"] = "goatee"
		c4.slots["headgear"]["mesh_id"] = "aviator_glasses"
		c4.slots["top"]["mesh_id"] = "tactical_jacket"
		c4.slots["bottom"]["mesh_id"] = "cargo_pants"
		c4.slots["footwear"]["mesh_id"] = "sneakers"
		c4.slots["back"]["mesh_id"] = "cape"
		c4.slots["accessory"]["mesh_id"] = "holster_belt"
		c4.materials["skin"] = _mat_spec("#b87c58", 0.0, 0.56, "#000000", 0.0, "matte")
		c4.materials["hair"] = _mat_spec("#231916", 0.04, 0.55, "#000000", 0.0, "matte")
		c4.materials["primary"] = _mat_spec("#7b3123", 0.06, 0.52, "#000000", 0.0, "leather")
		c4.materials["secondary"] = _mat_spec("#2c2a29", 0.04, 0.66, "#000000", 0.0, "matte")
		c4.materials["accent"] = _mat_spec("#ffaa33", 0.45, 0.30, "#884400", 0.35, "matte")
		c4.materials["emissive_fx"] = _mat_spec("#ffaa33", 0.10, 0.20, "#ffaa33", 1.5, "glowing")
		c4.flight_fx = {
			"thruster_style": "aura", "trail_enabled": true,
			"thruster_color": "#ffaa33", "boost_color": "#ff4229", "intensity": 1.25,
		}
		c4.save_to_file(nomad_path)
