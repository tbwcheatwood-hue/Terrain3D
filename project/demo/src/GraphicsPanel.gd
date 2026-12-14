class_name GraphicsPanel
extends CanvasLayer
## Compact, dark-mode graphics quality panel for the terrain demo.
##
## Builds its own UI in code: a collapsible panel in the top-right with the
## Low/Medium/High/Ultra presets, independent toggles for Shadows, SSAO, Fog,
## Triplanar and AA, and a live FPS readout. Toggle with F6 (F9 stays with the
## demo UI overlay).

const SETTINGS_SCRIPT = preload("res://demo/src/GraphicsSettings.gd")

const PANEL_BG := Color(0.08, 0.09, 0.10, 0.94)
const PANEL_BORDER := Color(0.28, 0.30, 0.33, 1.0)
const TEXT_COLOR := Color(0.86, 0.87, 0.88, 1.0)
const ACCENT_COLOR := Color(0.36, 0.66, 0.93, 1.0)

var settings: Node = null

var panel: PanelContainer = null
var body: VBoxContainer = null
var preset_option: OptionButton = null
var shadows_check: CheckBox = null
var ssao_check: CheckBox = null
var fog_check: CheckBox = null
var triplanar_check: CheckBox = null
var aa_check: CheckBox = null
var fps_label: Label = null
var collapse_button: Button = null

var _syncing: bool = false


func _ready() -> void:
	layer = 10
	_build_ui()
	_resolve_settings()
	_sync_controls()
	if settings != null:
		if not settings.is_connected("changed", _on_settings_changed):
			settings.connect("changed", _on_settings_changed)


func configure(p_settings: Node) -> void:
	settings = p_settings
	if is_inside_tree():
		_resolve_settings()
		_sync_controls()


func is_panel_visible() -> bool:
	return panel != null and panel.visible


func toggle_panel() -> void:
	if panel == null:
		return
	panel.visible = not panel.visible


func _resolve_settings() -> void:
	if settings == null:
		var parent := get_parent()
		if parent != null:
			settings = parent.get_node_or_null("GraphicsSettings")
			if settings == null:
				for child in parent.find_children("*", "Node", true, false):
					if child.get_script() == SETTINGS_SCRIPT:
						settings = child
						break
	if settings == null:
		settings = SETTINGS_SCRIPT.new()
		settings.name = "GraphicsSettings"
		add_child(settings)


func _build_ui() -> void:
	var root := Control.new()
	root.name = "Root"
	root.set_anchors_preset(Control.PRESET_FULL_RECT)
	root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(root)

	panel = PanelContainer.new()
	panel.name = "GraphicsPanel"
	panel.set_anchors_preset(Control.PRESET_TOP_RIGHT)
	panel.offset_left = -272.0
	panel.offset_top = 60.0
	panel.offset_right = -12.0
	panel.offset_bottom = 60.0
	panel.mouse_filter = Control.MOUSE_FILTER_STOP

	var panel_style := StyleBoxFlat.new()
	panel_style.bg_color = PANEL_BG
	panel_style.border_color = PANEL_BORDER
	panel_style.set_border_width_all(1)
	panel_style.set_corner_radius_all(8)
	panel_style.set_content_margin_all(10)
	panel.add_theme_stylebox_override("panel", panel_style)
	root.add_child(panel)

	var column := VBoxContainer.new()
	column.name = "Column"
	column.add_theme_constant_override("separation", 6)
	panel.add_child(column)

	var header := HBoxContainer.new()
	header.name = "Header"
	header.add_theme_constant_override("separation", 6)
	column.add_child(header)

	var title := Label.new()
	title.name = "Title"
	title.text = "Graphics Quality"
	title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	title.add_theme_color_override("font_color", TEXT_COLOR)
	title.add_theme_font_size_override("font_size", 14)
	header.add_child(title)

	collapse_button = Button.new()
	collapse_button.name = "CollapseButton"
	collapse_button.text = "-"
	collapse_button.flat = false
	collapse_button.custom_minimum_size = Vector2(28.0, 24.0)
	collapse_button.add_theme_color_override("font_color", TEXT_COLOR)
	_style_button(collapse_button)
	collapse_button.pressed.connect(_on_collapse_pressed)
	header.add_child(collapse_button)

	body = VBoxContainer.new()
	body.name = "Body"
	body.add_theme_constant_override("separation", 4)
	column.add_child(body)

	var preset_row := HBoxContainer.new()
	preset_row.name = "PresetRow"
	preset_row.add_theme_constant_override("separation", 8)
	body.add_child(preset_row)

	var preset_label := Label.new()
	preset_label.name = "PresetLabel"
	preset_label.text = "Preset"
	preset_label.add_theme_color_override("font_color", TEXT_COLOR)
	preset_label.custom_minimum_size = Vector2(70.0, 0.0)
	preset_row.add_child(preset_label)

	preset_option = OptionButton.new()
	preset_option.name = "PresetOption"
	preset_option.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	preset_option.add_theme_color_override("font_color", TEXT_COLOR)
	preset_option.add_theme_color_override("font_hover_color", ACCENT_COLOR)
	_style_button(preset_option)
	for preset_name in SETTINGS_SCRIPT.PRESET_NAMES:
		preset_option.add_item(preset_name)
	preset_option.item_selected.connect(_on_preset_selected)
	var popup := preset_option.get_popup()
	var popup_style := StyleBoxFlat.new()
	popup_style.bg_color = PANEL_BG
	popup_style.border_color = PANEL_BORDER
	popup_style.set_border_width_all(1)
	popup_style.set_corner_radius_all(4)
	popup_style.set_content_margin_all(4)
	popup.add_theme_stylebox_override("panel", popup_style)
	popup.add_theme_color_override("font_color", TEXT_COLOR)
	popup.add_theme_color_override("font_hover_color", ACCENT_COLOR)
	preset_row.add_child(preset_option)

	shadows_check = _add_check("ShadowsCheck", "Shadows")
	ssao_check = _add_check("SSAOCheck", "SSAO")
	fog_check = _add_check("FogCheck", "Fog / Aerial Perspective")
	triplanar_check = _add_check("TriplanarCheck", "Triplanar Cliffs")
	aa_check = _add_check("AACheck", "Anti-Aliasing")

	fps_label = Label.new()
	fps_label.name = "FPSLabel"
	fps_label.text = "FPS: --"
	fps_label.add_theme_color_override("font_color", TEXT_COLOR)
	fps_label.add_theme_font_size_override("font_size", 12)
	body.add_child(fps_label)


func _add_check(p_name: String, p_text: String) -> CheckBox:
	var check := CheckBox.new()
	check.name = p_name
	check.text = p_text
	check.add_theme_color_override("font_color", TEXT_COLOR)
	check.add_theme_color_override("font_hover_color", ACCENT_COLOR)
	check.add_theme_color_override("font_pressed_color", ACCENT_COLOR)
	check.button_pressed = true
	check.toggled.connect(_on_check_toggled.bind(p_name))
	body.add_child(check)
	return check


func _style_button(p_button: Button) -> void:
	var normal := StyleBoxFlat.new()
	normal.bg_color = Color(0.14, 0.15, 0.17, 1.0)
	normal.border_color = PANEL_BORDER
	normal.set_border_width_all(1)
	normal.set_corner_radius_all(4)
	normal.set_content_margin_all(4)
	var hover := normal.duplicate() as StyleBoxFlat
	hover.bg_color = Color(0.19, 0.21, 0.24, 1.0)
	hover.border_color = ACCENT_COLOR
	p_button.add_theme_stylebox_override("normal", normal)
	p_button.add_theme_stylebox_override("hover", hover)
	p_button.add_theme_stylebox_override("pressed", hover)
	p_button.add_theme_stylebox_override("focus", hover)


func _sync_controls() -> void:
	if settings == null:
		return
	_syncing = true
	preset_option.selected = int(settings.call("get_preset"))
	shadows_check.button_pressed = bool(settings.call("get_toggle", "shadows"))
	ssao_check.button_pressed = bool(settings.call("get_toggle", "ssao"))
	fog_check.button_pressed = bool(settings.call("get_toggle", "fog"))
	triplanar_check.button_pressed = bool(settings.call("get_toggle", "triplanar"))
	aa_check.button_pressed = bool(settings.call("get_toggle", "aa"))
	_syncing = false


func _on_settings_changed(p_state: Dictionary) -> void:
	if _syncing:
		return
	_syncing = true
	preset_option.selected = int(p_state.get("preset", settings.call("get_preset")))
	_syncing = false


func _on_preset_selected(p_index: int) -> void:
	if _syncing or settings == null:
		return
	settings.call("apply_preset", p_index)
	_sync_controls()


func _on_check_toggled(p_pressed: bool, p_name: String) -> void:
	if _syncing or settings == null:
		return
	match p_name:
		"ShadowsCheck":
			settings.call("set_shadows", p_pressed)
		"SSAOCheck":
			settings.call("set_ssao", p_pressed)
		"FogCheck":
			settings.call("set_fog", p_pressed)
		"TriplanarCheck":
			settings.call("set_triplanar", p_pressed)
		"AACheck":
			settings.call("set_aa", p_pressed)


func _on_collapse_pressed() -> void:
	if body == null:
		return
	body.visible = not body.visible
	if collapse_button != null:
		collapse_button.text = "-" if body.visible else "+"


func _process(_p_delta: float) -> void:
	if fps_label != null:
		fps_label.text = "FPS: %d" % Engine.get_frames_per_second()


func _input(p_event: InputEvent) -> void:
	if p_event is InputEventKey and p_event.pressed and not p_event.echo and p_event.keycode == KEY_F6:
		toggle_panel()
		get_viewport().set_input_as_handled()
