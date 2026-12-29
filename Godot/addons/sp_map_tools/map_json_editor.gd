@tool
extends ScrollContainer
## The "Map settings" dock: a form for the loader's map.json, with the lighting shown in the 3D view.
##
## The preview changes nothing in the scene: the editor's own cameras get the environment, a temporary sun
## that is never saved is added, and the level's suns are only hidden from the renderer.

const MapJson := preload("map_json.gd")
const MapEnvironment := preload("loader_environment.gd")
const Sun := preload("loader_sun.gd")
const Common := preload("loader_common.gd")

## [key, label, "color" or "number", min, max, step]
const SUN_ROWS := [
	["sun_color", "Colour", "color"], ["sun_energy", "Strength", "number", 0, 8, 0.05], ["sun_height", "Height °", "number", -10, 90, 1],
	["sun_direction", "Direction °", "number", -180, 360, 5], ["shadow_distance", "Shadows to (m)", "number", 0, 200, 5],
]
const AMBIENT_ROWS := [
	["ambient_light_color", "Colour", "color"], ["ambient_light_energy", "Strength", "number", 0, 8, 0.05],
	["ambient_light_sky_contribution", "From the sky", "number", 0, 1, 0.05],
]
const FOG_ROWS := [
	["fog_enabled", "Fog", "switch"], ["fog_light_color", "Colour", "color"], ["fog_density", "Density", "number", 0, 1, 0.01],
	["fog_depth_begin", "Starts (m)", "number", 0, 200, 1], ["fog_depth_end", "Full at (m)", "number", 1, 500, 1],
	["fog_sky_affect", "On the sky", "number", 0, 1, 0.05],
]
const SKY_ROWS := [
	["sky_day", "Sky", "color"], ["horizon_day", "Horizon", "color"], ["cloud_color", "Clouds", "color"],
	["cloud_density", "Cloud density", "number", 0.01, 5, 0.05],
]
const PICTURE_ROWS := [
	["adjustment_brightness", "Brightness", "number", 0.3, 2, 0.01], ["adjustment_contrast", "Contrast", "number", 0.3, 2, 0.01],
	["adjustment_saturation", "Saturation", "number", 0, 2, 0.01],
]
const FLAGS := {"is_vip": "VIP", "is_atkdef": "Attack / defend", "is_arena": "Arena"}
const PREVIEW_SUN := "sp_map_look_sun"

var json := MapJson.new()
## The preset being edited.
var preset := 0
var dirty := false
## Returns the folder to start the file dialogs in.
var start_folder := Callable()

var _box: VBoxContainer
var _status: Label
var _name: LineEdit
var _description: TextEdit
var _url: LineEdit
var _date: LineEdit
var _date_text: LineEdit
var _time: HSlider
var _time_label: Label
var _flags := {}
var _presets: OptionButton
var _preset_name: LineEdit
var _environment: OptionButton
var _kind: OptionButton
var _preview: CheckButton
## key -> {"on": CheckBox, "input": Control, "sky": bool, "type": String}
var _rows := {}
var _open_dialog: EditorFileDialog
var _save_dialog: EditorFileDialog
var _filling := false
var _sun: DirectionalLight3D
var _hidden: Array[Node] = []
var _level: Node


func _init() -> void:
	name = "Map settings"
	horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_box = VBoxContainer.new()
	_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	add_child(_box)


func _ready() -> void:
	if _status:
		return
	var files := HBoxContainer.new()
	_box.add_child(files)
	_button(files, "New", new_file)
	_button(files, "Open...", func() -> void: _popup(_open_dialog))
	_button(files, "Save", save)
	_button(files, "Save as...", func() -> void: _popup(_save_dialog))
	_status = _label(_box, "")
	_status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART

	_heading("Map")
	_name = _line("Name", MapJson.MAX_NAME, func(text: String) -> void: _set_root("name", text))
	_label(_box, "Description")
	_description = TextEdit.new()
	_description.custom_minimum_size.y = 60
	_description.wrap_mode = TextEdit.LINE_WRAPPING_BOUNDARY
	_description.text_changed.connect(func() -> void:
		if _description.text.length() > MapJson.MAX_DESCRIPTION:
			_description.text = _description.text.left(MapJson.MAX_DESCRIPTION)
		_set_root("description", _description.text))
	_box.add_child(_description)
	for flag: String in FLAGS:
		var choice := OptionButton.new()
		for item: String in ["Worked out by the loader", "On", "Off"]:
			choice.add_item(item)
		choice.item_selected.connect(func(index: int) -> void: _set_root(flag, null if index == 0 else index == 1))
		_row(FLAGS[flag], choice)
		_flags[flag] = choice
	_url = _line("Download link (.pck)", 300, func(text: String) -> void: _set_root("download_url", text))

	_heading("Lighting presets")
	_presets = OptionButton.new()
	_presets.item_selected.connect(func(index: int) -> void:
		preset = index
		_fill())
	_box.add_child(_presets)
	var buttons := HBoxContainer.new()
	_box.add_child(buttons)
	_button(buttons, "Add preset", func() -> void:
		preset = json.add_preset("Preset %d" % (maxi(json.presets().size(), 1) + 1))
		_changed(true))
	_button(buttons, "Remove", func() -> void:
		json.remove_preset(preset)
		preset = clampi(preset - 1, 0, maxi(json.presets().size() - 1, 0))
		_changed(true))
	_preset_name = _line("Preset name", MapJson.MAX_PRESET_NAME, func(text: String) -> void:
		if preset < json.presets().size():
			json.presets()[preset].name = text
			_presets.set_item_text(preset, text)
			_changed())

	_heading("Time")
	_time = HSlider.new()
	_time.max_value = 86340
	_time.step = 300
	_time.value_changed.connect(func(value: float) -> void:
		_time_label.text = _clock(value)
		if not _filling:
			json.holder(preset, "starting_time").starting_time = int(value)
			_changed())
	_time_label = _label(_box, "")
	_box.add_child(_time)
	_date = _line("Date (04/10/1996)", 64, func(text: String) -> void: _set_preset("date", text))
	_date_text = _line("Date in words", 64, func(text: String) -> void: _set_preset("date_verbose", text))

	_heading("Look")
	var looks := OptionButton.new()
	looks.add_item("Start from a ready-made look...")
	for look: String in MapJson.LOOKS:
		looks.add_item(look)
	looks.item_selected.connect(func(index: int) -> void:
		if index:
			json.apply_look(preset, looks.get_item_text(index))
			looks.select(0)
			_changed(true))
	_box.add_child(looks)
	_environment = OptionButton.new()
	for environment: String in MapEnvironment.ENVIRONMENTS:
		_environment.add_item(environment)
	_environment.item_selected.connect(func(index: int) -> void:
		json.lighting_to_change(preset).environment = _environment.get_item_text(index)
		_changed(true))
	_row("Sky and base", _environment)
	_label(_box, "Ticked settings replace the base's.")
	for section: Array in [["Sun", SUN_ROWS, false], ["Ambient light", AMBIENT_ROWS, false], ["Fog", FOG_ROWS, false], ["Sky", SKY_ROWS, true], ["Picture", PICTURE_ROWS, false]]:
		_heading(section[0])
		for row: Array in section[1]:
			_setting(row, section[2])

	_heading("Preview")
	_kind = OptionButton.new()
	_kind.add_item("As a .map map")
	_kind.add_item("As a .pck map")
	_kind.item_selected.connect(func(_i: int) -> void: refresh_preview())
	_box.add_child(_kind)
	_preview = CheckButton.new()
	_preview.text = "Show in the 3D view"
	_preview.toggled.connect(func(_on: bool) -> void: refresh_preview())
	_box.add_child(_preview)

	_open_dialog = _dialog(EditorFileDialog.FILE_MODE_OPEN_FILE, "Open a map.json", open_file)
	_save_dialog = _dialog(EditorFileDialog.FILE_MODE_SAVE_FILE, "Save map.json in the map's folder", save_as)
	_fill()


# ------------------------------------------------------------------ building the form

func _label(parent: Node, text: String) -> Label:
	var label := Label.new()
	label.text = text
	label.clip_text = true
	parent.add_child(label)
	return label


func _heading(text: String) -> void:
	_box.add_child(HSeparator.new())
	_label(_box, text.to_upper())


func _button(parent: Node, text: String, pressed: Callable) -> void:
	var button := Button.new()
	button.text = text
	button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	button.pressed.connect(pressed)
	parent.add_child(button)


func _row(text: String, input: Control, lead: Control = null) -> void:
	var line := HBoxContainer.new()
	if lead:
		line.add_child(lead)
	var label := _label(line, text)
	label.custom_minimum_size.x = 130 * EditorInterface.get_editor_scale()
	input.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	line.add_child(input)
	_box.add_child(line)


func _line(text: String, most: int, changed: Callable) -> LineEdit:
	var input := LineEdit.new()
	input.max_length = most
	input.text_changed.connect(func(value: String) -> void:
		if not _filling:
			changed.call(value))
	_row(text, input)
	return input


func _setting(row: Array, sky: bool) -> void:
	var key: String = row[0]
	var type: String = row[2]
	var on := CheckBox.new()
	var input: Control
	if type == "color":
		input = ColorPickerButton.new()
		input.edit_alpha = false
		input.color_changed.connect(func(_c: Color) -> void: _picked(key))
	elif type == "switch":
		input = CheckButton.new()
		input.toggled.connect(func(_on: bool) -> void: _picked(key))
	else:
		input = SpinBox.new()
		input.min_value = row[3]
		input.max_value = row[4]
		input.step = row[5]
		input.allow_greater = true
		input.allow_lesser = true
		input.value_changed.connect(func(_v: float) -> void: _picked(key))
	on.toggled.connect(func(ticked: bool) -> void:
		if _filling:
			return
		if ticked:
			_picked(key)
		else:
			var lighting := json.lighting_to_change(preset)
			if sky:
				lighting.get("sky", {}).erase(key)
			else:
				lighting.erase(key)
			_changed(true))
	_rows[key] = {"on": on, "input": input, "sky": sky, "type": type}
	_row(row[1], input, on)


func _dialog(mode: int, title: String, picked: Callable) -> EditorFileDialog:
	var dialog := EditorFileDialog.new()
	dialog.file_mode = mode
	dialog.access = EditorFileDialog.ACCESS_FILESYSTEM
	dialog.title = title
	dialog.add_filter("*.json", "map.json")
	dialog.file_selected.connect(picked)
	add_child(dialog)
	return dialog


func _popup(dialog: EditorFileDialog) -> void:
	var folder := json.path.get_base_dir()
	if folder.is_empty() and start_folder.is_valid():
		folder = start_folder.call()
	if DirAccess.dir_exists_absolute(folder):
		dialog.current_dir = folder
	dialog.current_file = "map.json"
	dialog.popup_file_dialog()


# ------------------------------------------------------------------ the file

func new_file() -> void:
	json = MapJson.new()
	preset = 0
	dirty = false
	_fill()
	_status.text = "New file. Save it as map.json in the map's folder."


func open_file(path: String) -> void:
	var opened := MapJson.new()
	if not opened.open(path):
		_status.text = opened.error
		return
	json = opened
	preset = 0
	dirty = false
	_fill()
	_status.text = "Opened %s" % path


func save() -> void:
	if json.path.is_empty():
		_popup(_save_dialog)
	else:
		save_as(json.path)


func save_as(path: String) -> void:
	if not json.save(path):
		_status.text = json.error
		return
	dirty = false
	_status.text = "Saved %s" % path
	if path.get_file() != "map.json":
		_status.text += ". The loader only reads a file named map.json."


# ------------------------------------------------------------------ form <-> data

func _set_root(key: String, value: Variant) -> void:
	if _filling:
		return
	if value == null or value is String and value.is_empty():
		json.data.erase(key)
	else:
		json.data[key] = value
	_changed()


func _set_preset(key: String, value: String) -> void:
	var target := json.holder(preset, key)
	if value.is_empty():
		target.erase(key)
	else:
		target[key] = value
	_changed()


## A setting's input was changed, or it was ticked.
func _picked(key: String) -> void:
	if _filling:
		return
	var row: Dictionary = _rows[key]
	var lighting := json.lighting_to_change(preset)
	if row.sky:
		lighting = lighting.get_or_add("sky", {})
	var input: Control = row.input
	if row.type == "color":
		lighting[key] = "#" + input.color.to_html(false)
	elif row.type == "switch":
		lighting[key] = input.button_pressed
	else:
		lighting[key] = input.value
	row.on.set_pressed_no_signal(true)
	_changed()


func _changed(refill := false) -> void:
	dirty = true
	if refill:
		_fill()
	else:
		refresh_preview()
	_status.text = "Not saved yet."


## Puts the data into the form. Unticked settings show the base environment's value.
func _fill() -> void:
	_filling = true
	var info := json.effective(preset)
	_name.text = str(json.data.get("name", ""))
	_description.text = str(json.data.get("description", ""))
	_url.text = str(json.data.get("download_url", ""))
	for flag: String in FLAGS:
		_flags[flag].select(0 if not json.data.has(flag) else 1 if Common.to_bool(json.data[flag], true) else 2)
	var list := json.presets()
	_presets.clear()
	for i in list.size():
		_presets.add_item(str(list[i].get("name", "Preset %d" % (i + 1))))
	if list.is_empty():
		_presets.add_item("No presets yet")
	_presets.select(preset)
	_preset_name.text = str(list[preset].get("name", "")) if preset < list.size() else ""
	_preset_name.editable = not list.is_empty()
	_time.value = float(info.get("starting_time", info.get("time", 50400)))
	_time_label.text = _clock(_time.value) + ("" if info.has("starting_time") or info.has("time") else "  (not set)")
	_date.text = str(info.get("date", ""))
	_date_text.text = str(info.get("date_verbose", ""))

	var lighting := MapEnvironment.lighting_of(info)
	for i in _environment.item_count:
		if _environment.get_item_text(i) == str(lighting.environment):
			_environment.select(i)
	var environment := MapEnvironment.make(info)
	var sun := Sun.make_sun(lighting)
	for key: String in _rows:
		var row: Dictionary = _rows[key]
		var value: Variant
		var ticked: bool
		if row.sky:
			ticked = lighting.get("sky") is Dictionary and lighting.sky.has(key)
			var material := environment.sky.sky_material as ShaderMaterial if environment.sky else null
			value = material.get_shader_parameter(key) if material else null
		elif key.begins_with("sun_") or key == "shadow_distance":
			ticked = lighting.has(key)
			value = {"sun_color": sun.light_color, "sun_energy": sun.light_energy, "sun_height": -sun.rotation_degrees.x,
				"sun_direction": sun.rotation_degrees.y, "shadow_distance": sun.directional_shadow_max_distance}[key]
		else:
			ticked = lighting.has(key)
			value = environment.get(key)
		row.on.set_pressed_no_signal(ticked)
		if row.type == "color":
			row.input.color = value if value is Color else Color.WHITE
		elif row.type == "switch":
			row.input.set_pressed_no_signal(bool(value))
		else:
			row.input.set_value_no_signal(float(value) if value != null else 0.0)
	sun.free()
	_filling = false
	refresh_preview()


static func _clock(seconds: float) -> String:
	return "%02d:%02d" % [int(seconds) / 3600, int(seconds) % 3600 / 60]


# ------------------------------------------------------------------ preview

func refresh_preview() -> void:
	if not _preview or not _preview.button_pressed:
		stop_preview()
		return
	var level := EditorInterface.get_edited_scene_root() as Node3D
	if level == null:
		stop_preview()
		_status.text = "Open a level scene to preview on."
		return
	if _level != level:
		stop_preview()
		_level = level
	var info := json.effective(preset)
	var environment: Environment
	var suns := level.find_children("*", "DirectionalLight3D", true, false).filter(func(node: Node) -> bool: return not String(node.name).begins_with(PREVIEW_SUN))
	if _kind.selected == 0:
		# A .map map: a built-in environment and the loader's own sun.
		environment = MapEnvironment.make(info)
		_use_sun(level, Sun.make_sun(MapEnvironment.lighting_of(info)), suns)
	else:
		# A pack keeps its own look; only lobby versions change it, on top of what the scene has.
		var lighting := MapEnvironment.own_lighting(info) if not json.presets().is_empty() else {}
		var holders := level.find_children("*", "WorldEnvironment", true, false)
		var own: Environment = holders[0].environment if holders.size() else null
		environment = MapEnvironment.make_from(own, lighting) if own and not lighting.is_empty() else own
		if lighting.keys().any(func(key: String) -> bool: return key.begins_with("sun_") or key == "shadow_distance"):
			var sun: DirectionalLight3D = suns[0].duplicate() if suns.size() else Sun.make_sun(lighting)
			Sun.set_sun(sun, lighting)
			_use_sun(level, sun, suns)
		else:
			_use_sun(level, null, [])
	for camera in _cameras():
		camera.environment = environment


## Shows `sun` instead of the level's suns. Neither is a change to the scene.
func _use_sun(level: Node, sun: DirectionalLight3D, suns: Array) -> void:
	_drop_sun()
	if sun == null:
		return
	for node: Node in suns:
		RenderingServer.instance_set_visible(node.get_instance(), false)
		_hidden.append(node)
	_sun = sun
	_sun.name = PREVIEW_SUN
	level.add_child(_sun, false, Node.INTERNAL_MODE_BACK)


func _drop_sun() -> void:
	if is_instance_valid(_sun):
		_sun.get_parent().remove_child(_sun)
		_sun.free()
	_sun = null
	for node in _hidden:
		if is_instance_valid(node) and node.is_inside_tree():
			RenderingServer.instance_set_visible(node.get_instance(), node.is_visible_in_tree())
	_hidden.clear()


func stop_preview() -> void:
	_drop_sun()
	_level = null
	if is_inside_tree():
		for camera in _cameras():
			camera.environment = null


## Turns the preview off, for when another scene is opened.
func reset_preview() -> void:
	if _preview:
		_preview.set_pressed_no_signal(false)
	stop_preview()


static func _cameras() -> Array[Camera3D]:
	var cameras: Array[Camera3D] = []
	for i in 4:
		cameras.append(EditorInterface.get_editor_viewport_3d(i).get_camera_3d())
	return cameras
