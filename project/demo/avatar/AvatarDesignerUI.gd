class_name AvatarDesignerUI
extends Control

signal closed

const AvatarConfigScript = preload("res://demo/avatar/AvatarConfig.gd")
const AvatarRigScript = preload("res://demo/avatar/AvatarRig.gd")
const AvatarAnimScript = preload("res://demo/avatar/AvatarAnimator.gd")

var player: Node = null
var config: AvatarConfig = AvatarConfigScript.new()

var _is_open: bool = false
var _suppress_ui_callbacks: bool = false

# UI Refs
var _top_name_label: Label
var _tab_container: TabContainer
var _viewport_container: SubViewportContainer
var _sub_viewport: SubViewport
var _turntable_yaw: Node3D
var _turntable_pitch: Node3D
var _turntable_cam: Camera3D
var _preview_rig: AvatarRig
var _preview_anim: AvatarAnimator
var _preview_pose: String = "stand"
var _turntable_dist: float = 3.1
var _turntable_height: float = 0.98
var _orbit_dragging: bool = false
var _pan_dragging: bool = false

# Control bindings for refresh
var _body_sliders: Dictionary = {}
var _face_sliders: Dictionary = {}
var _base_mode_opt: OptionButton
var _slot_options: Dictionary = {}
var _fx_style_opt: OptionButton
var _fx_trail_chk: CheckBox
var _fx_thruster_picker: ColorPickerButton
var _fx_boost_picker: ColorPickerButton
var _fx_intensity_slider: HSlider
var _fx_intensity_val: Label
var _hair_col_picker: ColorPickerButton
var _eye_col_picker: ColorPickerButton

var _mat_target_opt: OptionButton
var _mat_override_chk: CheckBox
var _mat_color_picker: ColorPickerButton
var _mat_metallic_slider: HSlider
var _mat_metallic_val: Label
var _mat_rough_slider: HSlider
var _mat_rough_val: Label
var _mat_em_picker: ColorPickerButton
var _mat_em_energy_slider: HSlider
var _mat_em_energy_val: Label
var _mat_pattern_opt: OptionButton

var _name_edit: LineEdit
var _preset_list: ItemList
var _status_label: Label
var _file_dialog: FileDialog
var _pending_file_action: String = ""
var _pending_slot_target: String = ""


func _init() -> void:
	name = "AvatarDesignerUI"
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_STOP
	visible = false


func _ready() -> void:
	AvatarConfigScript.ensure_default_presets()
	_build_ui()
	sync_from_player()


func bind_player(p_player: Node) -> void:
	player = p_player
	sync_from_player()


func sync_from_player() -> void:
	if player != null:
		var rig: AvatarRig = player.get_node_or_null("AvatarRig") as AvatarRig
		if rig != null and rig.config != null:
			config = rig.config.duplicate_config()
	elif FileAccess.file_exists(AvatarConfigScript.ACTIVE_AVATAR_FILE):
		config.load_from_file(AvatarConfigScript.ACTIVE_AVATAR_FILE)
	_refresh_controls_from_config()
	_apply_to_preview()


func is_designer_open() -> bool:
	return _is_open


func open_designer() -> void:
	_is_open = true
	visible = true
	sync_from_player()
	refresh_preset_list()
	if player != null and player.has_method("set_input_locked"):
		player.call("set_input_locked", true)
	if DisplayServer.get_name() != "headless":
		Input.set_mouse_mode(Input.MOUSE_MODE_VISIBLE)


func close_designer() -> void:
	_is_open = false
	visible = false
	if player != null and player.has_method("set_input_locked"):
		player.call("set_input_locked", false)
	if DisplayServer.get_name() != "headless":
		Input.set_mouse_mode(Input.MOUSE_MODE_CAPTURED)
	closed.emit()


func toggle_designer() -> bool:
	if _is_open:
		close_designer()
	else:
		open_designer()
	return _is_open


func select_tab(p_index: int) -> void:
	if _tab_container != null and p_index >= 0 and p_index < _tab_container.get_tab_count():
		_tab_container.current_tab = p_index


func get_tab_count() -> int:
	return _tab_container.get_tab_count() if _tab_container != null else 0


func select_pose(p_pose: String) -> void:
	_preview_pose = p_pose.to_lower()
	if _preview_anim != null:
		_preview_anim.set_preview_pose(_preview_pose if not _preview_pose.is_empty() else "stand")
	if _preview_rig != null:
		var flying := _preview_pose in ["hover", "fly_boost"]
		var boost := 1.0 if _preview_pose == "fly_boost" else 0.0
		var spd := 0.9 if _preview_pose == "fly_boost" else (0.2 if _preview_pose == "hover" else 0.0)
		_preview_rig.set_flight_vfx_from_config(flying, boost, spd)


func get_config() -> AvatarConfig:
	return config


func apply_and_sync(p_save_active: bool = true) -> void:
	config.clamp_values()
	if _top_name_label != null:
		_top_name_label.text = config.avatar_name
	_apply_to_preview()
	if player != null:
		var rig: AvatarRig = player.get_node_or_null("AvatarRig") as AvatarRig
		if rig != null:
			rig.apply_config(config.duplicate_config())
	if p_save_active:
		config.save_to_file(AvatarConfigScript.ACTIVE_AVATAR_FILE)


func _apply_to_preview() -> void:
	if _preview_rig != null:
		_preview_rig.apply_config(config)
		var flying := _preview_pose in ["hover", "fly_boost"]
		var boost := 1.0 if _preview_pose == "fly_boost" else 0.0
		var spd := 0.9 if _preview_pose == "fly_boost" else (0.2 if _preview_pose == "hover" else 0.0)
		_preview_rig.set_flight_vfx_from_config(flying, boost, spd)


func _process(p_delta: float) -> void:
	if not _is_open:
		return
	if _preview_anim != null and _preview_rig != null:
		_preview_anim.step_animation(p_delta, "IDLE", Vector3.ZERO, true, 0.0, Vector3.FORWARD, null)


func _make_panel_style(p_bg: Color, p_border: Color = Color(0.22, 0.27, 0.34), p_radius: int = 8) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = p_bg
	sb.border_color = p_border
	sb.set_border_width_all(1)
	sb.set_corner_radius_all(p_radius)
	sb.set_content_margin_all(10)
	return sb


func _build_ui() -> void:
	var bg := PanelContainer.new()
	bg.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	bg.add_theme_stylebox_override("panel", _make_panel_style(Color(0.06, 0.075, 0.10, 0.96), Color(0.18, 0.24, 0.32), 0))
	add_child(bg)

	var root_vbox := VBoxContainer.new()
	root_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	root_vbox.size_flags_vertical = Control.SIZE_EXPAND_FILL
	root_vbox.add_theme_constant_override("separation", 10)
	bg.add_child(root_vbox)

	# Top Bar
	var top_bar := PanelContainer.new()
	top_bar.add_theme_stylebox_override("panel", _make_panel_style(Color(0.09, 0.11, 0.15, 1.0)))
	root_vbox.add_child(top_bar)

	var top_hbox := HBoxContainer.new()
	top_hbox.add_theme_constant_override("separation", 12)
	top_bar.add_child(top_hbox)

	var title_lbl := Label.new()
	title_lbl.text = "AVATAR DESIGNER"
	title_lbl.add_theme_font_size_override("font_size", 20)
	title_lbl.add_theme_color_override("font_color", Color(0.32, 0.80, 1.0))
	top_hbox.add_child(title_lbl)

	_top_name_label = Label.new()
	_top_name_label.text = config.avatar_name
	_top_name_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_top_name_label.add_theme_font_size_override("font_size", 16)
	_top_name_label.add_theme_color_override("font_color", Color(0.88, 0.91, 0.96))
	top_hbox.add_child(_top_name_label)

	var rand_btn := _make_button("Randomize", Color(0.20, 0.32, 0.48))
	rand_btn.pressed.connect(_on_randomize_pressed)
	top_hbox.add_child(rand_btn)

	var save_btn := _make_button("Save Preset", Color(0.16, 0.42, 0.32))
	save_btn.pressed.connect(_on_save_preset_pressed)
	top_hbox.add_child(save_btn)

	var close_btn := _make_button("Done / Resume [Tab]", Color(0.24, 0.50, 0.78))
	close_btn.pressed.connect(close_designer)
	top_hbox.add_child(close_btn)

	# Content Split
	var split := HBoxContainer.new()
	split.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	split.size_flags_vertical = Control.SIZE_EXPAND_FILL
	split.add_theme_constant_override("separation", 12)
	root_vbox.add_child(split)

	# Left Turntable Pane
	var left_panel := PanelContainer.new()
	left_panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	left_panel.size_flags_stretch_ratio = 0.9
	left_panel.add_theme_stylebox_override("panel", _make_panel_style(Color(0.08, 0.095, 0.125, 1.0)))
	split.add_child(left_panel)

	var left_vbox := VBoxContainer.new()
	left_vbox.size_flags_vertical = Control.SIZE_EXPAND_FILL
	left_vbox.add_theme_constant_override("separation", 8)
	left_panel.add_child(left_vbox)

	_viewport_container = SubViewportContainer.new()
	_viewport_container.stretch = true
	_viewport_container.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_viewport_container.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_viewport_container.custom_minimum_size = Vector2(360, 420)
	_viewport_container.gui_input.connect(_on_viewport_gui_input)
	left_vbox.add_child(_viewport_container)

	_sub_viewport = SubViewport.new()
	_sub_viewport.own_world_3d = true
	_sub_viewport.render_target_update_mode = SubViewport.UPDATE_WHEN_VISIBLE
	if DisplayServer.get_name() != "headless":
		_sub_viewport.msaa_3d = Viewport.MSAA_2X
	_viewport_container.add_child(_sub_viewport)
	_build_turntable_scene()

	var hint_lbl := Label.new()
	hint_lbl.text = "Turntable: Left-Drag Orbit | Scroll Zoom | Right-Drag Height"
	hint_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	hint_lbl.add_theme_font_size_override("font_size", 12)
	hint_lbl.add_theme_color_override("font_color", Color(0.62, 0.68, 0.78))
	left_vbox.add_child(hint_lbl)

	var pose_bar := HBoxContainer.new()
	pose_bar.add_theme_constant_override("separation", 6)
	left_vbox.add_child(pose_bar)
	for pose_pair in [["Stand", "stand"], ["Walk", "walk"], ["Hover", "hover"], ["Fly Boost", "fly_boost"]]:
		var pb := _make_button(str(pose_pair[0]), Color(0.15, 0.19, 0.26))
		pb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		var pkey: String = str(pose_pair[1])
		pb.pressed.connect(func() -> void: select_pose(pkey))
		pose_bar.add_child(pb)

	var face_btn := _make_button("Face Zoom", Color(0.18, 0.24, 0.34))
	face_btn.pressed.connect(_focus_face_camera)
	pose_bar.add_child(face_btn)

	var full_btn := _make_button("Full Body", Color(0.18, 0.24, 0.34))
	full_btn.pressed.connect(_focus_full_camera)
	pose_bar.add_child(full_btn)

	# Right Tabs Pane
	var right_panel := PanelContainer.new()
	right_panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	right_panel.size_flags_stretch_ratio = 1.1
	right_panel.add_theme_stylebox_override("panel", _make_panel_style(Color(0.08, 0.095, 0.125, 1.0)))
	split.add_child(right_panel)

	_tab_container = TabContainer.new()
	_tab_container.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_tab_container.size_flags_vertical = Control.SIZE_EXPAND_FILL
	right_panel.add_child(_tab_container)

	_build_tab_body()
	_build_tab_face()
	_build_tab_hair()
	_build_tab_outfit()
	_build_tab_flight_fx()
	_build_tab_materials()
	_build_tab_presets()

	_file_dialog = FileDialog.new()
	_file_dialog.access = FileDialog.ACCESS_FILESYSTEM
	_file_dialog.file_selected.connect(_on_file_selected)
	add_child(_file_dialog)


func _build_turntable_scene() -> void:
	var env := Environment.new()
	env.background_mode = Environment.BG_COLOR
	env.background_color = Color(0.07, 0.09, 0.13)
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color(0.32, 0.38, 0.48)
	env.ambient_light_energy = 0.85
	var we := WorldEnvironment.new()
	we.environment = env
	_sub_viewport.add_child(we)

	var key_light := DirectionalLight3D.new()
	key_light.rotation_degrees = Vector3(-40.0, 35.0, 0.0)
	key_light.light_energy = 1.4
	key_light.shadow_enabled = true
	_sub_viewport.add_child(key_light)

	var rim_light := DirectionalLight3D.new()
	rim_light.rotation_degrees = Vector3(-20.0, -145.0, 0.0)
	rim_light.light_color = Color(0.45, 0.78, 1.0)
	rim_light.light_energy = 0.85
	_sub_viewport.add_child(rim_light)

	var pedestal := MeshInstance3D.new()
	var cyl := CylinderMesh.new()
	cyl.top_radius = 0.85
	cyl.bottom_radius = 0.95
	cyl.height = 0.08
	pedestal.mesh = cyl
	pedestal.position = Vector3(0.0, -0.04, 0.0)
	var pmat := StandardMaterial3D.new()
	pmat.albedo_color = Color(0.14, 0.17, 0.22)
	pmat.metallic = 0.55
	pmat.roughness = 0.35
	pedestal.material_override = pmat
	_sub_viewport.add_child(pedestal)

	_preview_rig = AvatarRigScript.new()
	_sub_viewport.add_child(_preview_rig)

	_preview_anim = AvatarAnimScript.new()
	_preview_anim.foot_ik_enabled = false
	_preview_anim.set_rig(_preview_rig)
	_preview_anim.set_preview_pose("stand")
	_sub_viewport.add_child(_preview_anim)

	_turntable_yaw = Node3D.new()
	_turntable_yaw.position = Vector3(0.0, _turntable_height, 0.0)
	_turntable_yaw.rotation_degrees = Vector3(0.0, 180.0, 0.0) # Look at front (-Z) of avatar
	_sub_viewport.add_child(_turntable_yaw)

	_turntable_pitch = Node3D.new()
	_turntable_pitch.rotation_degrees = Vector3(-12.0, 0.0, 0.0)
	_turntable_yaw.add_child(_turntable_pitch)

	_turntable_cam = Camera3D.new()
	_turntable_cam.position = Vector3(0.0, 0.0, _turntable_dist)
	_turntable_cam.fov = 48.0
	_turntable_pitch.add_child(_turntable_cam)


func _on_viewport_gui_input(p_event: InputEvent) -> void:
	if p_event is InputEventMouseButton:
		var mb := p_event as InputEventMouseButton
		if mb.button_index == MOUSE_BUTTON_LEFT:
			_orbit_dragging = mb.pressed
		elif mb.button_index == MOUSE_BUTTON_RIGHT:
			_pan_dragging = mb.pressed
		elif mb.pressed and mb.button_index == MOUSE_BUTTON_WHEEL_UP:
			_turntable_dist = clampf(_turntable_dist - 0.22, 0.9, 5.2)
			_turntable_cam.position.z = _turntable_dist
		elif mb.pressed and mb.button_index == MOUSE_BUTTON_WHEEL_DOWN:
			_turntable_dist = clampf(_turntable_dist + 0.22, 0.9, 5.2)
			_turntable_cam.position.z = _turntable_dist
	elif p_event is InputEventMouseMotion:
		var mm := p_event as InputEventMouseMotion
		if _orbit_dragging:
			_turntable_yaw.rotation.y -= mm.relative.x * 0.01
			_turntable_pitch.rotation.x = clampf(_turntable_pitch.rotation.x - mm.relative.y * 0.008, deg_to_rad(-65.0), deg_to_rad(55.0))
		elif _pan_dragging:
			_turntable_height = clampf(_turntable_height + mm.relative.y * 0.004, 0.25, 2.15)
			_turntable_yaw.position.y = _turntable_height


func _focus_face_camera() -> void:
	var h := float(config.body.get("height", 1.85))
	_turntable_height = h * 0.88
	_turntable_dist = 1.05
	_turntable_yaw.position.y = _turntable_height
	_turntable_yaw.rotation_degrees = Vector3(0.0, 180.0, 0.0)
	_turntable_pitch.rotation_degrees = Vector3(-4.0, 0.0, 0.0)
	_turntable_cam.position.z = _turntable_dist


func _focus_full_camera() -> void:
	var h := float(config.body.get("height", 1.85))
	_turntable_height = h * 0.52
	_turntable_dist = 3.1
	_turntable_yaw.position.y = _turntable_height
	_turntable_yaw.rotation_degrees = Vector3(0.0, 180.0, 0.0)
	_turntable_pitch.rotation_degrees = Vector3(-12.0, 0.0, 0.0)
	_turntable_cam.position.z = _turntable_dist


func _make_tab_scroll(p_title: String) -> VBoxContainer:
	var scroll := ScrollContainer.new()
	scroll.name = p_title
	scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_tab_container.add_child(scroll)

	var vbox := VBoxContainer.new()
	vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	vbox.add_theme_constant_override("separation", 8)
	scroll.add_child(vbox)
	return vbox


func _make_button(p_text: String, p_bg: Color) -> Button:
	var btn := Button.new()
	btn.text = p_text
	btn.add_theme_stylebox_override("normal", _make_panel_style(p_bg, Color(0.28, 0.34, 0.44), 6))
	btn.add_theme_stylebox_override("hover", _make_panel_style(p_bg.lightened(0.12), Color(0.40, 0.62, 0.85), 6))
	btn.add_theme_stylebox_override("pressed", _make_panel_style(p_bg.darkened(0.15), Color(0.45, 0.72, 0.98), 6))
	return btn


func _add_slider_row(p_parent: VBoxContainer, p_label: String, p_min: float, p_max: float, p_step: float, p_on_change: Callable) -> Dictionary:
	var hbox := HBoxContainer.new()
	hbox.add_theme_constant_override("separation", 8)
	p_parent.add_child(hbox)

	var lbl := Label.new()
	lbl.text = p_label
	lbl.custom_minimum_size = Vector2(145, 0)
	hbox.add_child(lbl)

	var slider := HSlider.new()
	slider.min_value = p_min
	slider.max_value = p_max
	slider.step = p_step
	slider.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	hbox.add_child(slider)

	var val_lbl := Label.new()
	val_lbl.custom_minimum_size = Vector2(54, 0)
	val_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	hbox.add_child(val_lbl)

	slider.value_changed.connect(func(v: float) -> void:
		val_lbl.text = "%.2f" % v
		if not _suppress_ui_callbacks:
			p_on_change.call(v)
	)
	return {"slider": slider, "value_label": val_lbl}


func _build_tab_body() -> void:
	var vbox := _make_tab_scroll("Body")
	var specs := [
		["Height (m)", "height", 1.45, 2.25, 0.01],
		["Build Bulk", "build", 0.0, 1.0, 0.01],
		["Muscle Mass", "muscle_mass", 0.0, 1.0, 0.01],
		["Shoulder Width", "shoulder_width", 0.0, 1.0, 0.01],
		["Waist / Hip Ratio", "waist_hip_ratio", 0.0, 1.0, 0.01],
		["Limb Length", "limb_length", 0.0, 1.0, 0.01],
		["Head Scale", "head_scale", 0.0, 1.0, 0.01],
		["Posture", "posture", 0.0, 1.0, 0.01],
	]
	for spec in specs:
		var key: String = str(spec[1])
		_body_sliders[key] = _add_slider_row(vbox, str(spec[0]), float(spec[2]), float(spec[3]), float(spec[4]), func(v: float) -> void:
			config.body[key] = v
			apply_and_sync()
		)

	var mode_row := HBoxContainer.new()
	vbox.add_child(mode_row)
	var m_lbl := Label.new()
	m_lbl.text = "Base Rig Mode"
	m_lbl.custom_minimum_size = Vector2(145, 0)
	mode_row.add_child(m_lbl)

	_base_mode_opt = OptionButton.new()
	_base_mode_opt.add_item("Procedural Humanoid")
	_base_mode_opt.add_item("External .GLB")
	_base_mode_opt.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_base_mode_opt.item_selected.connect(func(idx: int) -> void:
		if _suppress_ui_callbacks:
			return
		config.base_mesh_mode = "external_glb" if idx == 1 else "procedural"
		apply_and_sync()
	)
	mode_row.add_child(_base_mode_opt)

	var glb_btn := _make_button("Browse Base .GLB...", Color(0.18, 0.25, 0.35))
	glb_btn.pressed.connect(func() -> void: _open_file_dialog("import_base_glb", ""))
	mode_row.add_child(glb_btn)


func _build_tab_face() -> void:
	var vbox := _make_tab_scroll("Face")
	var specs := [
		["Jaw Width", "jaw_width"],
		["Jaw Height", "jaw_height"],
		["Cheek Prominence", "cheek_prominence"],
		["Nose Length", "nose_length"],
		["Nose Width", "nose_width"],
		["Brow Ridge", "brow_ridge"],
		["Brow Tilt", "brow_tilt"],
	]
	for spec in specs:
		var key: String = str(spec[1])
		_face_sliders[key] = _add_slider_row(vbox, str(spec[0]), 0.0, 1.0, 0.01, func(v: float) -> void:
			config.face[key] = v
			apply_and_sync()
		)

	var focus_btn := _make_button("Focus Camera on Face", Color(0.20, 0.34, 0.48))
	focus_btn.pressed.connect(_focus_face_camera)
	vbox.add_child(focus_btn)


func _build_slot_row(p_parent: VBoxContainer, p_label: String, p_slot: String) -> void:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 6)
	p_parent.add_child(row)

	var lbl := Label.new()
	lbl.text = p_label
	lbl.custom_minimum_size = Vector2(120, 0)
	row.add_child(lbl)

	var opt := OptionButton.new()
	opt.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var choices: Array = AvatarConfigScript.SLOT_OPTIONS[p_slot]
	for ch in choices:
		opt.add_item(str(ch).capitalize())
	opt.item_selected.connect(func(idx: int) -> void:
		if _suppress_ui_callbacks:
			return
		config.slots[p_slot] = {"mesh_id": str(choices[idx]), "glb_path": ""}
		apply_and_sync()
	)
	row.add_child(opt)
	_slot_options[p_slot] = opt

	var imp := _make_button(".GLB", Color(0.18, 0.24, 0.32))
	imp.pressed.connect(func() -> void: _open_file_dialog("import_slot_glb", p_slot))
	row.add_child(imp)

	var clr := _make_button("Clear", Color(0.26, 0.18, 0.20))
	clr.pressed.connect(func() -> void:
		config.slots[p_slot]["glb_path"] = ""
		apply_and_sync()
	)
	row.add_child(clr)


func _build_tab_hair() -> void:
	var vbox := _make_tab_scroll("Hair")
	_build_slot_row(vbox, "Hairstyle", "hair")
	_build_slot_row(vbox, "Facial Hair", "facial_hair")

	var hc_row := HBoxContainer.new()
	vbox.add_child(hc_row)
	var hlbl := Label.new()
	hlbl.text = "Hair Color"
	hlbl.custom_minimum_size = Vector2(120, 0)
	hc_row.add_child(hlbl)
	_hair_col_picker = ColorPickerButton.new()
	_hair_col_picker.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_hair_col_picker.color_changed.connect(func(c: Color) -> void:
		if _suppress_ui_callbacks:
			return
		config.materials["hair"]["color"] = "#" + c.to_html(false)
		apply_and_sync()
	)
	hc_row.add_child(_hair_col_picker)

	var ec_row := HBoxContainer.new()
	vbox.add_child(ec_row)
	var elbl := Label.new()
	elbl.text = "Eye Color"
	elbl.custom_minimum_size = Vector2(120, 0)
	ec_row.add_child(elbl)
	_eye_col_picker = ColorPickerButton.new()
	_eye_col_picker.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_eye_col_picker.color_changed.connect(func(c: Color) -> void:
		if _suppress_ui_callbacks:
			return
		var hex := "#" + c.to_html(false)
		config.materials["eyes"]["color"] = hex
		config.materials["eyes"]["emissive_color"] = hex
		apply_and_sync()
	)
	ec_row.add_child(_eye_col_picker)


func _build_tab_outfit() -> void:
	var vbox := _make_tab_scroll("Outfit & Gear")
	_build_slot_row(vbox, "Headgear", "headgear")
	_build_slot_row(vbox, "Top / Armor", "top")
	_build_slot_row(vbox, "Bottoms", "bottom")
	_build_slot_row(vbox, "Footwear", "footwear")
	_build_slot_row(vbox, "Back / Wings", "back")
	_build_slot_row(vbox, "Accessory", "accessory")


func _build_tab_flight_fx() -> void:
	var vbox := _make_tab_scroll("Flight FX")

	var st_row := HBoxContainer.new()
	vbox.add_child(st_row)
	var slbl := Label.new()
	slbl.text = "Thruster Style"
	slbl.custom_minimum_size = Vector2(145, 0)
	st_row.add_child(slbl)
	_fx_style_opt = OptionButton.new()
	_fx_style_opt.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	for s in AvatarConfigScript.THRUSTER_STYLES:
		_fx_style_opt.add_item(s.capitalize())
	_fx_style_opt.item_selected.connect(func(idx: int) -> void:
		if _suppress_ui_callbacks:
			return
		config.flight_fx["thruster_style"] = AvatarConfigScript.THRUSTER_STYLES[idx]
		apply_and_sync()
	)
	st_row.add_child(_fx_style_opt)

	_fx_trail_chk = CheckBox.new()
	_fx_trail_chk.text = "Enable Particle Flight Trails"
	_fx_trail_chk.toggled.connect(func(on: bool) -> void:
		if _suppress_ui_callbacks:
			return
		config.flight_fx["trail_enabled"] = on
		apply_and_sync()
	)
	vbox.add_child(_fx_trail_chk)

	var tc_row := HBoxContainer.new()
	vbox.add_child(tc_row)
	var tlbl := Label.new()
	tlbl.text = "Thruster Color"
	tlbl.custom_minimum_size = Vector2(145, 0)
	tc_row.add_child(tlbl)
	_fx_thruster_picker = ColorPickerButton.new()
	_fx_thruster_picker.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_fx_thruster_picker.color_changed.connect(func(c: Color) -> void:
		if _suppress_ui_callbacks:
			return
		config.flight_fx["thruster_color"] = "#" + c.to_html(false)
		apply_and_sync()
	)
	tc_row.add_child(_fx_thruster_picker)

	var bc_row := HBoxContainer.new()
	vbox.add_child(bc_row)
	var blbl := Label.new()
	blbl.text = "Boost Color"
	blbl.custom_minimum_size = Vector2(145, 0)
	bc_row.add_child(blbl)
	_fx_boost_picker = ColorPickerButton.new()
	_fx_boost_picker.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_fx_boost_picker.color_changed.connect(func(c: Color) -> void:
		if _suppress_ui_callbacks:
			return
		config.flight_fx["boost_color"] = "#" + c.to_html(false)
		apply_and_sync()
	)
	bc_row.add_child(_fx_boost_picker)

	var int_row := _add_slider_row(vbox, "FX Intensity", 0.0, 3.0, 0.05, func(v: float) -> void:
		config.flight_fx["intensity"] = v
		apply_and_sync()
	)
	_fx_intensity_slider = int_row["slider"]
	_fx_intensity_val = int_row["value_label"]


func _build_tab_materials() -> void:
	var vbox := _make_tab_scroll("Materials & Colors")

	var targ_row := HBoxContainer.new()
	vbox.add_child(targ_row)
	var tlbl := Label.new()
	tlbl.text = "Material Target"
	tlbl.custom_minimum_size = Vector2(145, 0)
	targ_row.add_child(tlbl)
	_mat_target_opt = OptionButton.new()
	_mat_target_opt.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	for z in AvatarConfigScript.MATERIAL_ZONES:
		_mat_target_opt.add_item("Zone: %s" % z.capitalize())
	for s in AvatarConfigScript.SLOT_NAMES:
		_mat_target_opt.add_item("Slot: %s" % s.capitalize())
	_mat_target_opt.item_selected.connect(func(_idx: int) -> void: _load_selected_material_target())
	targ_row.add_child(_mat_target_opt)

	_mat_override_chk = CheckBox.new()
	_mat_override_chk.text = "Enable Per-Slot Override"
	_mat_override_chk.toggled.connect(func(on: bool) -> void:
		if _suppress_ui_callbacks:
			return
		var key := _get_selected_slot_override_key()
		if not key.is_empty():
			config.slot_overrides[key]["enabled"] = on
			apply_and_sync()
	)
	vbox.add_child(_mat_override_chk)

	var col_row := HBoxContainer.new()
	vbox.add_child(col_row)
	var clbl := Label.new()
	clbl.text = "Base Color (HSV/Hex)"
	clbl.custom_minimum_size = Vector2(145, 0)
	col_row.add_child(clbl)
	_mat_color_picker = ColorPickerButton.new()
	_mat_color_picker.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_mat_color_picker.color_changed.connect(func(c: Color) -> void: _write_material_target_field("color", "#" + c.to_html(false)))
	col_row.add_child(_mat_color_picker)

	var m_row := _add_slider_row(vbox, "Metallic", 0.0, 1.0, 0.01, func(v: float) -> void: _write_material_target_field("metallic", v))
	_mat_metallic_slider = m_row["slider"]
	_mat_metallic_val = m_row["value_label"]

	var r_row := _add_slider_row(vbox, "Roughness", 0.02, 1.0, 0.01, func(v: float) -> void: _write_material_target_field("roughness", v))
	_mat_rough_slider = r_row["slider"]
	_mat_rough_val = r_row["value_label"]

	var em_row := HBoxContainer.new()
	vbox.add_child(em_row)
	var emlbl := Label.new()
	emlbl.text = "Emissive Color"
	emlbl.custom_minimum_size = Vector2(145, 0)
	em_row.add_child(emlbl)
	_mat_em_picker = ColorPickerButton.new()
	_mat_em_picker.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_mat_em_picker.color_changed.connect(func(c: Color) -> void: _write_material_target_field("emissive_color", "#" + c.to_html(false)))
	em_row.add_child(_mat_em_picker)

	var ee_row := _add_slider_row(vbox, "Emissive Intensity", 0.0, 8.0, 0.05, func(v: float) -> void: _write_material_target_field("emissive_energy", v))
	_mat_em_energy_slider = ee_row["slider"]
	_mat_em_energy_val = ee_row["value_label"]

	var pat_row := HBoxContainer.new()
	vbox.add_child(pat_row)
	var plbl := Label.new()
	plbl.text = "Surface Pattern"
	plbl.custom_minimum_size = Vector2(145, 0)
	pat_row.add_child(plbl)
	_mat_pattern_opt = OptionButton.new()
	_mat_pattern_opt.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	for p in AvatarConfigScript.PATTERNS:
		_mat_pattern_opt.add_item(p.capitalize())
	_mat_pattern_opt.item_selected.connect(func(idx: int) -> void:
		_write_material_target_field("pattern", AvatarConfigScript.PATTERNS[idx])
	)
	pat_row.add_child(_mat_pattern_opt)


func _build_tab_presets() -> void:
	var vbox := _make_tab_scroll("Presets / Import-Export")

	var nrow := HBoxContainer.new()
	vbox.add_child(nrow)
	var nlbl := Label.new()
	nlbl.text = "Avatar Name"
	nlbl.custom_minimum_size = Vector2(120, 0)
	nrow.add_child(nlbl)
	_name_edit = LineEdit.new()
	_name_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_name_edit.text_changed.connect(func(txt: String) -> void:
		if _suppress_ui_callbacks:
			return
		config.avatar_name = txt
		if _top_name_label != null:
			_top_name_label.text = txt
		apply_and_sync()
	)
	nrow.add_child(_name_edit)

	_preset_list = ItemList.new()
	_preset_list.custom_minimum_size = Vector2(0, 180)
	_preset_list.size_flags_vertical = Control.SIZE_EXPAND_FILL
	vbox.add_child(_preset_list)

	var btn_row1 := HBoxContainer.new()
	btn_row1.add_theme_constant_override("separation", 6)
	vbox.add_child(btn_row1)
	var load_btn := _make_button("Load Selected", Color(0.20, 0.36, 0.52))
	load_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	load_btn.pressed.connect(_on_load_selected_preset)
	btn_row1.add_child(load_btn)

	var save_btn := _make_button("Save Preset JSON", Color(0.16, 0.42, 0.30))
	save_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	save_btn.pressed.connect(_on_save_preset_pressed)
	btn_row1.add_child(save_btn)

	var del_btn := _make_button("Delete Preset", Color(0.45, 0.18, 0.18))
	del_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	del_btn.pressed.connect(_on_delete_selected_preset)
	btn_row1.add_child(del_btn)

	var btn_row2 := HBoxContainer.new()
	btn_row2.add_theme_constant_override("separation", 6)
	vbox.add_child(btn_row2)
	var rand_btn := _make_button("Randomize", Color(0.32, 0.24, 0.48))
	rand_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	rand_btn.pressed.connect(_on_randomize_pressed)
	btn_row2.add_child(rand_btn)

	var exp_btn := _make_button("Export .GLB...", Color(0.22, 0.34, 0.42))
	exp_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	exp_btn.pressed.connect(func() -> void: _open_file_dialog("export_glb", ""))
	btn_row2.add_child(exp_btn)

	var imp_btn := _make_button("Import Base .GLB...", Color(0.22, 0.30, 0.42))
	imp_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	imp_btn.pressed.connect(func() -> void: _open_file_dialog("import_base_glb", ""))
	btn_row2.add_child(imp_btn)

	_status_label = Label.new()
	_status_label.text = "Ready"
	_status_label.add_theme_color_override("font_color", Color(0.65, 0.85, 0.72))
	vbox.add_child(_status_label)


func _get_selected_slot_override_key() -> String:
	var idx := _mat_target_opt.selected
	var zone_count := AvatarConfigScript.MATERIAL_ZONES.size()
	if idx >= zone_count and idx - zone_count < AvatarConfigScript.SLOT_NAMES.size():
		return AvatarConfigScript.SLOT_NAMES[idx - zone_count]
	return ""


func _load_selected_material_target() -> void:
	var prev_sup := _suppress_ui_callbacks
	_suppress_ui_callbacks = true
	var slot_key := _get_selected_slot_override_key()
	var spec: Dictionary
	if not slot_key.is_empty():
		_mat_override_chk.disabled = false
		spec = config.slot_overrides[slot_key]
		_mat_override_chk.button_pressed = bool(spec.get("enabled", false))
	else:
		_mat_override_chk.disabled = true
		_mat_override_chk.button_pressed = false
		var zidx := clampi(_mat_target_opt.selected, 0, AvatarConfigScript.MATERIAL_ZONES.size() - 1)
		spec = config.materials[AvatarConfigScript.MATERIAL_ZONES[zidx]]

	_mat_color_picker.color = Color.html(str(spec.get("color", "#808080")))
	_mat_metallic_slider.value = float(spec.get("metallic", 0.0))
	_mat_metallic_val.text = "%.2f" % _mat_metallic_slider.value
	_mat_rough_slider.value = float(spec.get("roughness", 0.5))
	_mat_rough_val.text = "%.2f" % _mat_rough_slider.value
	_mat_em_picker.color = Color.html(str(spec.get("emissive_color", "#000000")))
	_mat_em_energy_slider.value = float(spec.get("emissive_energy", 0.0))
	_mat_em_energy_val.text = "%.2f" % _mat_em_energy_slider.value
	var pat_idx := Array(AvatarConfigScript.PATTERNS).find(str(spec.get("pattern", "matte")))
	_mat_pattern_opt.select(maxi(0, pat_idx))
	_suppress_ui_callbacks = prev_sup


func _write_material_target_field(p_field: String, p_value) -> void:
	if _suppress_ui_callbacks:
		return
	var slot_key := _get_selected_slot_override_key()
	if not slot_key.is_empty():
		config.slot_overrides[slot_key][p_field] = p_value
		config.slot_overrides[slot_key]["enabled"] = true
		_mat_override_chk.button_pressed = true
	else:
		var zidx := clampi(_mat_target_opt.selected, 0, AvatarConfigScript.MATERIAL_ZONES.size() - 1)
		config.materials[AvatarConfigScript.MATERIAL_ZONES[zidx]][p_field] = p_value
		if p_field == "color" and AvatarConfigScript.MATERIAL_ZONES[zidx] == "hair" and _hair_col_picker != null:
			_hair_col_picker.color = Color.html(str(p_value))
	apply_and_sync()


func _refresh_controls_from_config() -> void:
	if _tab_container == null:
		return
	_suppress_ui_callbacks = true
	_top_name_label.text = config.avatar_name
	if _name_edit != null:
		_name_edit.text = config.avatar_name

	for k in _body_sliders.keys():
		var pair: Dictionary = _body_sliders[k]
		var val := float(config.body.get(k, 0.5))
		(pair["slider"] as HSlider).value = val
		(pair["value_label"] as Label).text = "%.2f" % val

	if _base_mode_opt != null:
		_base_mode_opt.select(1 if config.base_mesh_mode == "external_glb" else 0)

	for k in _face_sliders.keys():
		var pair: Dictionary = _face_sliders[k]
		var val := float(config.face.get(k, 0.5))
		(pair["slider"] as HSlider).value = val
		(pair["value_label"] as Label).text = "%.2f" % val

	for slot_name in _slot_options.keys():
		var opt := _slot_options[slot_name] as OptionButton
		var choices: Array = AvatarConfigScript.SLOT_OPTIONS[slot_name]
		var cur_id := str(config.slots.get(slot_name, {}).get("mesh_id", choices[0]))
		var idx := choices.find(cur_id)
		opt.select(maxi(0, idx))

	if _hair_col_picker != null:
		_hair_col_picker.color = Color.html(str(config.materials.get("hair", {}).get("color", "#2b211a")))
	if _eye_col_picker != null:
		_eye_col_picker.color = Color.html(str(config.materials.get("eyes", {}).get("color", "#3794ff")))

	if _fx_style_opt != null:
		var st_idx := Array(AvatarConfigScript.THRUSTER_STYLES).find(str(config.flight_fx.get("thruster_style", "jetpack")))
		_fx_style_opt.select(maxi(0, st_idx))
	if _fx_trail_chk != null:
		_fx_trail_chk.button_pressed = bool(config.flight_fx.get("trail_enabled", true))
	if _fx_thruster_picker != null:
		_fx_thruster_picker.color = Color.html(str(config.flight_fx.get("thruster_color", "#33b8ff")))
	if _fx_boost_picker != null:
		_fx_boost_picker.color = Color.html(str(config.flight_fx.get("boost_color", "#ff7a29")))
	if _fx_intensity_slider != null:
		_fx_intensity_slider.value = float(config.flight_fx.get("intensity", 1.2))
		_fx_intensity_val.text = "%.2f" % _fx_intensity_slider.value

	_suppress_ui_callbacks = false
	_load_selected_material_target()


func refresh_preset_list() -> void:
	if _preset_list == null:
		return
	_preset_list.clear()
	for fname in AvatarConfigScript.list_presets():
		_preset_list.add_item(fname)


func _on_randomize_pressed() -> void:
	config.randomize()
	_refresh_controls_from_config()
	apply_and_sync()
	if _status_label != null:
		_status_label.text = "Randomized avatar: %s" % config.avatar_name


func _sanitize_filename(p_name: String) -> String:
	var s := p_name.strip_edges().to_lower().replace(" ", "_")
	var clean := ""
	for i in range(s.length()):
		var ch := s[i]
		if (ch >= "a" and ch <= "z") or (ch >= "0" and ch <= "9") or ch == "_" or ch == "-":
			clean += ch
	return clean if not clean.is_empty() else "custom_avatar"


func _on_save_preset_pressed() -> void:
	var fname := "%s.json" % _sanitize_filename(config.avatar_name)
	var path := AvatarConfigScript.DEFAULT_PRESET_DIR.path_join(fname)
	var err := config.save_to_file(path)
	config.save_to_file(AvatarConfigScript.ACTIVE_AVATAR_FILE)
	refresh_preset_list()
	if _status_label != null:
		_status_label.text = ("Saved %s" % fname) if err == OK else ("Save error: %d" % err)


func _on_load_selected_preset() -> void:
	var sel := _preset_list.get_selected_items()
	if sel.is_empty():
		return
	var fname := _preset_list.get_item_text(sel[0])
	var path := AvatarConfigScript.DEFAULT_PRESET_DIR.path_join(fname)
	if config.load_from_file(path) == OK:
		_refresh_controls_from_config()
		apply_and_sync()
		if _status_label != null:
			_status_label.text = "Loaded %s" % fname


func _on_delete_selected_preset() -> void:
	var sel := _preset_list.get_selected_items()
	if sel.is_empty():
		return
	var fname := _preset_list.get_item_text(sel[0])
	var abs_p := ProjectSettings.globalize_path(AvatarConfigScript.DEFAULT_PRESET_DIR.path_join(fname))
	DirAccess.remove_absolute(abs_p)
	refresh_preset_list()
	if _status_label != null:
		_status_label.text = "Deleted %s" % fname


func _open_file_dialog(p_action: String, p_slot: String) -> void:
	_pending_file_action = p_action
	_pending_slot_target = p_slot
	_file_dialog.clear_filters()
	if p_action == "export_glb":
		_file_dialog.file_mode = FileDialog.FILE_MODE_SAVE_FILE
		_file_dialog.add_filter("*.glb ; glTF Binary")
		_file_dialog.current_file = "%s.glb" % _sanitize_filename(config.avatar_name)
	else:
		_file_dialog.file_mode = FileDialog.FILE_MODE_OPEN_FILE
		_file_dialog.add_filter("*.glb, *.gltf ; glTF Scene")
	_file_dialog.popup_centered_ratio(0.65)


func _on_file_selected(p_path: String) -> void:
	match _pending_file_action:
		"import_base_glb":
			config.base_mesh_mode = "external_glb"
			config.external_glb_path = p_path
			_refresh_controls_from_config()
			apply_and_sync()
			if _status_label != null:
				_status_label.text = "Loaded base GLB: %s" % p_path.get_file()
		"import_slot_glb":
			if not _pending_slot_target.is_empty() and config.slots.has(_pending_slot_target):
				config.slots[_pending_slot_target]["glb_path"] = p_path
				apply_and_sync()
				if _status_label != null:
					_status_label.text = "Imported %s GLB: %s" % [_pending_slot_target, p_path.get_file()]
		"export_glb":
			if _preview_rig != null:
				var err := _preview_rig.export_to_glb(p_path)
				if _status_label != null:
					_status_label.text = ("Exported %s" % p_path.get_file()) if err == OK else ("Export failed: %d" % err)
