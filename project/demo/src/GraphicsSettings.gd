class_name GraphicsSettings
extends Node
## Runtime graphics quality presets for the terrain demo.
##
## Applies cascaded shadow maps, SSAO, height/distance fog, ACES tone mapping and
## anti-aliasing to the demo nodes, and keeps the terrain material in sync
## (triplanar projection, aerial perspective).
##
## The demo calls `configure()` with its own nodes. Without it the settings node
## searches the active scene for a DirectionalLight3D, WorldEnvironment and
## Terrain3D, so the panel also works in a scene that only adds this node.

signal changed(state: Dictionary)

enum Preset {
	LOW = 0,
	MEDIUM = 1,
	HIGH = 2,
	ULTRA = 3,
}

const PRESET_NAMES: PackedStringArray = ["Low", "Medium", "High", "Ultra"]
const DEFAULT_PRESET: int = Preset.HIGH

## Preset table. `shadow_splits` is 1, 2 or 4 cascades; AA values are the real
## Viewport enum values so presets stay lossless.
const PRESETS: Dictionary = {
	Preset.LOW: {
		"ssao_enabled": false,
		"ssao_radius": 1.0,
		"ssao_intensity": 1.0,
		"ssao_power": 1.5,
		"ssao_detail": 0.0,
		"shadow_splits": 1,
		"shadow_max_distance": 128.0,
		"shadow_blur": 1.0,
		"shadow_angular_distance": 0.25,
		"shadow_blend_splits": false,
		"msaa": Viewport.MSAA_DISABLED,
		"fxaa": false,
		"taa": false,
		"fog_density": 0.00080,
		"fog_height_density": 0.0,
		"fog_aerial_perspective": 0.35,
		"fog_sky_affect": 0.25,
		"mesh_size": 64,
		"cull_margin": 260.0,
		"dual_scaling": false,
		"macro_variation": true,
		"shadow_atlas_quality": 0,
	},
	Preset.MEDIUM: {
		"ssao_enabled": true,
		"ssao_radius": 1.2,
		"ssao_intensity": 1.6,
		"ssao_power": 1.5,
		"ssao_detail": 0.25,
		"shadow_splits": 2,
		"shadow_max_distance": 256.0,
		"shadow_blur": 1.5,
		"shadow_angular_distance": 0.75,
		"shadow_blend_splits": true,
		"msaa": Viewport.MSAA_2X,
		"fxaa": true,
		"taa": false,
		"fog_density": 0.00045,
		"fog_height_density": 0.002,
		"fog_aerial_perspective": 0.6,
		"fog_sky_affect": 0.4,
		"mesh_size": 96,
		"cull_margin": 320.0,
		"dual_scaling": true,
		"macro_variation": true,
		"shadow_atlas_quality": 1,
	},
	Preset.HIGH: {
		"ssao_enabled": true,
		"ssao_radius": 1.5,
		"ssao_intensity": 2.0,
		"ssao_power": 1.5,
		"ssao_detail": 0.5,
		"shadow_splits": 4,
		"shadow_max_distance": 512.0,
		"shadow_blur": 2.0,
		"shadow_angular_distance": 1.0,
		"shadow_blend_splits": true,
		"msaa": Viewport.MSAA_2X,
		"fxaa": true,
		"taa": false,
		"fog_density": 0.00032,
		"fog_height_density": 0.004,
		"fog_aerial_perspective": 0.8,
		"fog_sky_affect": 0.5,
		"mesh_size": 128,
		"cull_margin": 450.0,
		"dual_scaling": true,
		"macro_variation": true,
		"shadow_atlas_quality": 2,
	},
	Preset.ULTRA: {
		"ssao_enabled": true,
		"ssao_radius": 2.0,
		"ssao_intensity": 2.6,
		"ssao_power": 1.6,
		"ssao_detail": 0.75,
		"shadow_splits": 4,
		"shadow_max_distance": 1024.0,
		"shadow_blur": 2.5,
		"shadow_angular_distance": 1.5,
		"shadow_blend_splits": true,
		"msaa": Viewport.MSAA_2X,
		"fxaa": true,
		"taa": true,
		"fog_density": 0.00025,
		"fog_height_density": 0.006,
		"fog_aerial_perspective": 1.0,
		"fog_sky_affect": 0.6,
		"mesh_size": 128,
		"cull_margin": 550.0,
		"dual_scaling": true,
		"macro_variation": true,
		"shadow_atlas_quality": 3,
	},
}

var _preset: int = DEFAULT_PRESET
var _toggles: Dictionary = {
	"shadows": true,
	"ssao": true,
	"fog": true,
	"triplanar": true,
	"aa": true,
}

var _light: DirectionalLight3D = null
var _world_env: WorldEnvironment = null
var _terrain: Terrain3D = null
var _viewport: Viewport = null
var _applied: bool = false


func _ready() -> void:
	if Engine.is_editor_hint():
		return
	if _light == null or _world_env == null or _terrain == null:
		_find_targets()
	_apply_all()


## Binds the nodes the settings drive. Called by the demo scene.
func configure(p_light: DirectionalLight3D, p_world_env: WorldEnvironment, p_terrain: Terrain3D, p_viewport: Viewport = null) -> void:
	_light = p_light
	_world_env = p_world_env
	_terrain = p_terrain
	if p_viewport != null:
		_viewport = p_viewport
	if is_inside_tree():
		_apply_all()


func get_preset() -> int:
	return _preset


func get_preset_name() -> String:
	return PRESET_NAMES[clampi(_preset, 0, PRESET_NAMES.size() - 1)]


func apply_preset(p_preset: int) -> void:
	_preset = clampi(p_preset, 0, PRESETS.size() - 1)
	_apply_all()


func set_shadows(p_enabled: bool) -> void:
	_toggles["shadows"] = p_enabled
	_apply_all()


func set_ssao(p_enabled: bool) -> void:
	_toggles["ssao"] = p_enabled
	_apply_all()


func set_fog(p_enabled: bool) -> void:
	_toggles["fog"] = p_enabled
	_apply_all()


func set_triplanar(p_enabled: bool) -> void:
	_toggles["triplanar"] = p_enabled
	_apply_all()


func set_aa(p_enabled: bool) -> void:
	_toggles["aa"] = p_enabled
	_apply_all()


func get_toggle(p_name: String) -> bool:
	return bool(_toggles.get(p_name, false))


func get_state() -> Dictionary:
	var preset: Dictionary = PRESETS[_preset]
	var env: Environment = _get_environment()
	return {
		"preset": _preset,
		"preset_name": get_preset_name(),
		"shadows": bool(_toggles["shadows"]),
		"ssao": bool(_toggles["ssao"]),
		"fog": bool(_toggles["fog"]),
		"triplanar": bool(_toggles["triplanar"]),
		"aa": bool(_toggles["aa"]),
		"ssao_enabled": bool(env.ssao_enabled) if env != null else false,
		"ssao_radius": float(preset["ssao_radius"]),
		"ssao_intensity": float(preset["ssao_intensity"]),
		"shadow_splits": int(preset["shadow_splits"]),
		"shadow_mode": int(_light.directional_shadow_mode) if _light != null else -1,
		"shadow_max_distance": float(preset["shadow_max_distance"]),
		"shadow_blur": float(preset["shadow_blur"]),
		"shadow_angular_distance": float(preset["shadow_angular_distance"]),
		"fog_enabled": bool(env.fog_enabled) if env != null else false,
		"fog_density": float(preset["fog_density"]),
		"fog_height_density": float(preset["fog_height_density"]),
		"msaa": int(preset["msaa"]),
		"fxaa": bool(_aa_fxaa_applied()),
		"taa": bool(preset["taa"]) and _toggles["aa"],
		"mesh_size": int(preset["mesh_size"]),
		"cull_margin": float(preset["cull_margin"]),
		"triplanar_enabled": bool(_terrain.material.projection_enabled) if _has_material() else false,
		"tonemap_mode": int(env.tonemap_mode) if env != null else -1,
		"applied": _applied,
	}


func _get_environment() -> Environment:
	if _world_env != null:
		return _world_env.environment
	return null


func _has_material() -> bool:
	return _terrain != null and _terrain.material != null


func _aa_fxaa_applied() -> bool:
	var vp := _resolve_viewport()
	if vp == null:
		return false
	return vp.screen_space_aa == Viewport.SCREEN_SPACE_AA_FXAA


func _resolve_viewport() -> Viewport:
	if _viewport != null:
		return _viewport
	if is_inside_tree():
		_viewport = get_viewport()
	return _viewport


func _apply_all() -> void:
	if Engine.is_editor_hint():
		return
	if _light == null or _world_env == null or _terrain == null:
		_find_targets()
	var preset: Dictionary = PRESETS[_preset]
	_apply_tonemap()
	_apply_light(preset)
	_apply_environment(preset)
	_apply_viewport(preset)
	_apply_terrain(preset)
	_applied = true
	changed.emit(get_state())


func _apply_tonemap() -> void:
	var env: Environment = _get_environment()
	if env == null:
		return
	env.tonemap_mode = Environment.TONE_MAPPER_ACES
	env.tonemap_exposure = 1.0
	env.tonemap_white = 6.0
	env.glow_enabled = false


func _apply_light(preset: Dictionary) -> void:
	if _light == null:
		return
	var shadows_on: bool = _toggles["shadows"]
	_light.shadow_enabled = shadows_on
	if not shadows_on:
		return
	var splits: int = int(preset["shadow_splits"])
	match splits:
		1:
			_light.directional_shadow_mode = DirectionalLight3D.SHADOW_ORTHOGONAL
		2:
			_light.directional_shadow_mode = DirectionalLight3D.SHADOW_PARALLEL_2_SPLITS
		_:
			_light.directional_shadow_mode = DirectionalLight3D.SHADOW_PARALLEL_4_SPLITS
	_light.directional_shadow_split_1 = 0.10
	_light.directional_shadow_split_2 = 0.25
	_light.directional_shadow_split_3 = 0.55
	_light.directional_shadow_blend_splits = bool(preset["shadow_blend_splits"])
	_light.directional_shadow_max_distance = float(preset["shadow_max_distance"])
	# Angular distance gives the soft, PCSS-like penumbra as the sun nears the horizon.
	_light.light_angular_distance = float(preset["shadow_angular_distance"])
	_light.shadow_blur = float(preset["shadow_blur"])
	_light.directional_shadow_fade_start = 0.8


func _apply_environment(preset: Dictionary) -> void:
	var env: Environment = _get_environment()
	if env == null:
		return
	var ssao_on: bool = _toggles["ssao"] and bool(preset["ssao_enabled"])
	env.ssao_enabled = ssao_on
	if ssao_on:
		env.ssao_radius = float(preset["ssao_radius"])
		env.ssao_intensity = float(preset["ssao_intensity"])
		env.ssao_power = float(preset["ssao_power"])
		env.ssao_detail = float(preset["ssao_detail"])
		env.ssao_horizon = 0.06
		env.ssao_sharpness = 0.98
		env.ssao_light_affect = 0.1

	var fog_on: bool = _toggles["fog"]
	env.fog_enabled = fog_on
	if fog_on:
		env.fog_mode = Environment.FOG_MODE_DEPTH
		env.fog_light_color = Color(0.62, 0.70, 0.82)
		env.fog_light_energy = 1.0
		env.fog_density = float(preset["fog_density"])
		env.fog_height = 0.0
		env.fog_height_density = float(preset["fog_height_density"])
		env.fog_aerial_perspective = float(preset["fog_aerial_perspective"])
		env.fog_sky_affect = float(preset["fog_sky_affect"])


func _apply_viewport(preset: Dictionary) -> void:
	var vp := _resolve_viewport()
	if vp == null:
		return
	var aa_on: bool = _toggles["aa"]
	vp.msaa_3d = int(preset["msaa"]) if aa_on else Viewport.MSAA_DISABLED
	vp.screen_space_aa = Viewport.SCREEN_SPACE_AA_FXAA if (aa_on and bool(preset["fxaa"])) else Viewport.SCREEN_SPACE_AA_DISABLED
	# TAA is Forward+ only; keep the request in state but never error the compatibility renderer.
	if aa_on and bool(preset["taa"]) and _taa_supported():
		vp.use_taa = true
	else:
		vp.use_taa = false


func _taa_supported() -> bool:
	if RenderingServer.has_method("get_current_rendering_method"):
		return String(RenderingServer.get_current_rendering_method()) != "gl_compatibility"
	return false


func _apply_terrain(preset: Dictionary) -> void:
	if _terrain == null:
		return
	if _has_material():
		_terrain.material.projection_enabled = bool(_toggles["triplanar"])
		_set_material_param(&"aerial_perspective_enabled", bool(_toggles["fog"]))
		_set_material_param(&"aerial_haze_color", Color(0.62, 0.70, 0.82))
		# The engine depth fog already carries most of the scattering; the terrain
		# shader adds a light height-weighted term on top so ridges gain contrast
		# near the horizon instead of flattening into one fog value.
		_set_material_param(&"aerial_haze_density", float(preset["fog_density"]) * 0.2)
		_set_material_param(&"aerial_haze_height_falloff", float(preset["fog_height_density"]) * 0.25)
		_terrain.material.dual_scaling_enabled = bool(preset["dual_scaling"])
		_terrain.material.macro_variation_enabled = bool(preset["macro_variation"])
	if not _terrain.is_inside_tree():
		return
	# Only rebuild the clipmap when a terrain is actually loaded; presets still
	# report their requested detail in get_state().
	if _terrain.get_data() == null or _terrain.get_data().get_region_count() == 0:
		return
	var mesh_size: int = int(preset["mesh_size"])
	if _terrain.mesh_size != mesh_size:
		_terrain.mesh_size = mesh_size
	if not is_equal_approx(_terrain.cull_margin, float(preset["cull_margin"])):
		_terrain.cull_margin = float(preset["cull_margin"])


## Sets a public terrain shader uniform only when the current shader has it.
func _set_material_param(p_name: StringName, p_value: Variant) -> bool:
	if not _has_material():
		return false
	var mat := _terrain.material
	var current: Variant = mat.get_shader_param(p_name)
	if current == null:
		return false
	mat.set_shader_param(p_name, p_value)
	return true


func _find_targets() -> void:
	if not is_inside_tree():
		return
	var tree := get_tree()
	if tree == null:
		return
	var search_root: Node = tree.current_scene
	if search_root == null or search_root == self:
		search_root = tree.root
	if _light == null:
		_light = _first_node_of_type(search_root, "DirectionalLight3D") as DirectionalLight3D
	if _world_env == null:
		_world_env = _first_node_of_type(search_root, "WorldEnvironment") as WorldEnvironment
	if _terrain == null:
		_terrain = _first_node_of_type(search_root, "Terrain3D") as Terrain3D
	if _viewport == null:
		_viewport = get_viewport()


func _first_node_of_type(p_root: Node, p_type: String) -> Node:
	var nodes := p_root.find_children("*", p_type, true, false)
	if nodes.is_empty() and p_root.is_class(p_type):
		return p_root
	return nodes[0] if not nodes.is_empty() else null
