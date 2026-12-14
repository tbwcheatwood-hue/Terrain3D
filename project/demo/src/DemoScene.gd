@tool
extends Node

## Demo root. Besides the sky hookup it wires the graphics upgrade at runtime:
## quality presets + panel, the procedural PBR fallback material set and the
## instanced foliage/rock scatter.

const GraphicsSettingsScript = preload("res://demo/src/GraphicsSettings.gd")
const GraphicsPanelScript = preload("res://demo/src/GraphicsPanel.gd")
const FoliageScatterScript = preload("res://demo/src/FoliageScatter.gd")

@onready var terrain: Terrain3D = find_child("Terrain3D")

var _graphics_settings: Node = null
var _graphics_panel: Node = null
var _foliage: Node = null
var _foliage_quality: int = -1


func _ready():
	if not Engine.is_editor_hint() and has_node("UI"):
		$UI.player = $Player

	# Load Sky3D into the demo environment if enabled
	if Engine.is_editor_hint() and has_node("Environment") and \
		Engine.get_singleton(&"EditorInterface").is_plugin_enabled("sky_3d"):
			$Environment.queue_free()
			var sky3d = load("res://addons/sky_3d/src/Sky3D.gd").new()
			sky3d.name = "Sky3D"
			add_child(sky3d, true)
			move_child(sky3d, 1)
			sky3d.owner = self
			sky3d.current_time = 10
			sky3d.enable_editor_time = false

	if not Engine.is_editor_hint():
		_setup_graphics()


func _setup_graphics() -> void:
	var light := find_child("DirectionalLight3D", true, false) as DirectionalLight3D
	var world_env := find_child("WorldEnvironment", true, false) as WorldEnvironment
	if terrain == null:
		terrain = find_child("Terrain3D", true, false) as Terrain3D

	_graphics_settings = GraphicsSettingsScript.new()
	_graphics_settings.name = "GraphicsSettings"
	add_child(_graphics_settings)
	_graphics_settings.configure(light, world_env, terrain, get_viewport())

	_graphics_panel = GraphicsPanelScript.new()
	_graphics_panel.name = "GraphicsPanel"
	add_child(_graphics_panel)
	_graphics_panel.configure(_graphics_settings)

	_foliage = FoliageScatterScript.new()
	_foliage.name = "FoliageScatter"
	if terrain != null:
		_foliage.set_terrain(terrain)
	add_child(_foliage)

	_graphics_settings.changed.connect(_on_graphics_changed)
	_on_graphics_changed(_graphics_settings.get_state())

	# This scene ships authored ground textures. Terrain3D projects without a
	# texture set get the offline procedural PBR library instead; see
	# demo/src/CodeGenerated.gd and addons/terrain_3d/utils/procedural_pbr.gd.


func get_graphics_settings() -> Node:
	return _graphics_settings


func get_foliage_scatter() -> Node:
	return _foliage


func _on_graphics_changed(state: Dictionary) -> void:
	if _foliage == null:
		return
	var preset: int = int(state.get("preset", GraphicsSettingsScript.DEFAULT_PRESET))
	if preset == _foliage_quality:
		return
	_foliage_quality = preset
	_foliage.set_quality(preset)
