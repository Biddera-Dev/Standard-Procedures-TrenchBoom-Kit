@tool
extends EditorPlugin
## A "SP Map" dock with a button for each of these, and their report in a bottom panel:
## - "New Godot map from .map..." makes a map folder from the template (map_folder.gd), builds the
##   brushes, syncs the entities (map_sync.gd), saves and opens the scene.
## - "Sync Godot map <- .map" syncs the open level scene with the .map it used last, or asks for one the first time.
##   The report has a button to use a different .map.
## - "Write Godot map -> .map" writes what was changed in the open level scene back to that .map
##   (map_writer.gd), after showing the changes, and then syncs.
## - "Check Godot map" walks through the open level scene and looks at it through its security cameras
##   (map_checker.gd), compares the teams (check_teams.gd), reports problems and colours the floor. "Clear check colours" removes the colours.
## - "Textured props Godot -> TrenchBroom..." gives TrenchBroom's prop models the game's textures and colours
##   (tb_previews.gd). Asks for TrenchBroom's "games/Standard Procedures" folder.
## - "Export Godot map as .pck..." saves the open level and packs it into a .pck (export_pack.gd).
## A sync also updates the map folder's copy of the .map and rebuilds the FuncGodotMap if the .map changed.
## Each of them bakes the occluder when it is done (occluder_baker.gd).

const MapSync := preload("map_sync.gd")
const MapWriter := preload("map_writer.gd")
const MapFolder := preload("map_folder.gd")
const OccluderBaker := preload("occluder_baker.gd")
const MapChecker := preload("map_checker.gd")
const TbPreviews := preload("tb_previews.gd")
const ExportPack := preload("export_pack.gd")
const ExportFilter := preload("export_filter.gd")
const MapJsonEditor := preload("map_json_editor.gd")
const Thumbnail := preload("thumbnail.gd")

const MENU_NEW := "New Godot map from .map..."
const MENU_SYNC := "Sync Godot map <- .map"
const MENU_WRITE := "Write Godot map -> .map..."
const MENU_CHECK := "Check Godot map"
const MENU_CLEAR := "Clear check colours"
const MENU_PREVIEWS := "Textured props Godot -> TrenchBroom..."
const MENU_JSON := "Edit map.json"
const MENU_THUMBNAIL := "Save thumbnail from 3D view..."
const MENU_EXPORT := "Export Godot map as .pck..."
## Editor setting (per project): the folder the last .pck was saved in.
const META_EXPORT := "sp_map_tools_export_folder"
const GAME_FOLDER := "C:/Program Files (x86)/Steam/steamapps/common/Standard Procedures"
## Editor setting (per project): the TrenchBroom folder picked last time.
const META_TB_CONFIG := "sp_map_tools_trenchbroom_config"
const BUTTON_PICK := "Use a different .map..."
const BUTTON_TEAMS := "Show team colours"
const BUTTON_CAMERAS := "Show camera colours"

## Project setting: the template folder. Empty: the first of TEMPLATE_FOLDERS that exists, or else the
## addon's own. New maps are always made in MAPS_FOLDER, apart from the game's own levels.
const TEMPLATE_SETTING := "sp_map_tools/template_folder"
const TEMPLATE_FOLDERS: Array[String] = ["res://modding/custom_levels/TemplateMap", "res://levels/maps/template"]
const MAPS_FOLDER := "res://CustomMaps"

## Editor metadata (kept on this PC, never exported), by scene path: the .map to sync from, and for maps
## made here the copy in the map folder and its MD5 when it was last written.
const META_SOURCE := "sp_map_tools_source"
const META_COPY := "sp_map_tools_copy"
const META_COPY_MD5 := "sp_map_tools_copy_md5"

## Metadata on the FuncGodotMap node, so it's only kept if the build is saved: MD5 of the .map it was built from.
const META_BUILT := "sp_map_tools_built_md5"

var _new_dialog: EditorFileDialog
var _sync_dialog: EditorFileDialog
var _write_pick_dialog: EditorFileDialog
var _previews_dialog: EditorFileDialog
var _write_dialog: ConfirmationDialog
var _write_text: TextEdit
## The write that waits for the user's OK.
var _writer: MapWriter
var _write_sync: Callable
var _dock: VBoxContainer
var _report_panel: VBoxContainer
var _report_view: RichTextLabel
## The text in the report panel.
var _report_string := ""
var _marker: MeshInstance3D
var _export_filter: ExportFilter
var _export_dialog: EditorFileDialog
var _pick_button: Button
var _colors_button: Button
var _busy := false
var _json: MapJsonEditor
var _thumbnail_dialog: EditorFileDialog
## The picture that waits to be saved.
var _picture: Image


func _enter_tree() -> void:
	if not ProjectSettings.has_setting(TEMPLATE_SETTING):
		ProjectSettings.set_setting(TEMPLATE_SETTING, "")
	ProjectSettings.set_initial_value(TEMPLATE_SETTING, "")
	ProjectSettings.set_as_basic(TEMPLATE_SETTING, true)
	ProjectSettings.add_property_info({"name": TEMPLATE_SETTING, "type": TYPE_STRING, "hint": PROPERTY_HINT_DIR})

	_previews_dialog = EditorFileDialog.new()
	_previews_dialog.file_mode = EditorFileDialog.FILE_MODE_OPEN_DIR
	_previews_dialog.access = EditorFileDialog.ACCESS_FILESYSTEM
	_previews_dialog.title = "Pick TrenchBroom's games/Standard Procedures folder"
	_previews_dialog.dir_selected.connect(make_previews)
	EditorInterface.get_base_control().add_child(_previews_dialog)
	_new_dialog = _map_dialog("Pick the TrenchBroom .map to make a new map from", create_map)
	_sync_dialog = _map_dialog("Pick the TrenchBroom .map to sync from", sync_map)

	# Also takes the name of a file that doesn't exist yet. Picking one only leads to the preview, so
	# there's no need to warn about replacing it.
	_write_pick_dialog = _map_dialog("Pick the TrenchBroom .map to write to, or type a new name", write_map)
	_write_pick_dialog.file_mode = EditorFileDialog.FILE_MODE_SAVE_FILE
	for property in ["disable_overwrite_warning", "overwrite_warning_enabled"]:
		if property in _write_pick_dialog:
			_write_pick_dialog.set(property, property.begins_with("disable"))
	_write_dialog = ConfirmationDialog.new()
	_write_dialog.title = "SP Map Tools: write to .map"
	_write_text = TextEdit.new()
	_write_text.editable = false
	_write_text.custom_minimum_size = Vector2(760, 440)
	_write_dialog.add_child(_write_text)
	_write_dialog.ok_button_text = "Write to .map"
	_write_dialog.confirmed.connect(_write_now)
	_write_dialog.add_button(BUTTON_PICK).pressed.connect(func() -> void:
		_write_dialog.hide()
		_pick_write())
	EditorInterface.get_base_control().add_child(_write_dialog)

	_export_filter = ExportFilter.new()
	add_export_plugin(_export_filter)
	_export_dialog = EditorFileDialog.new()
	_export_dialog.file_mode = EditorFileDialog.FILE_MODE_SAVE_FILE
	_export_dialog.access = EditorFileDialog.ACCESS_FILESYSTEM
	_export_dialog.title = "Save the map as a .pck"
	_export_dialog.add_filter("*.pck", "Godot pack")
	_export_dialog.file_selected.connect(export_map)
	EditorInterface.get_base_control().add_child(_export_dialog)
	_thumbnail_dialog = EditorFileDialog.new()
	_thumbnail_dialog.file_mode = EditorFileDialog.FILE_MODE_SAVE_FILE
	_thumbnail_dialog.access = EditorFileDialog.ACCESS_FILESYSTEM
	_thumbnail_dialog.title = "Save the 64 x 64 thumbnail (thumbnail.png next to a .map)"
	_thumbnail_dialog.add_filter("*.png", "PNG picture")
	_thumbnail_dialog.file_selected.connect(save_thumbnail)
	EditorInterface.get_base_control().add_child(_thumbnail_dialog)
	_make_report_panel()
	_make_dock()
	_json = MapJsonEditor.new()
	_json.start_folder = func() -> String:
		var source := _get_meta(META_SOURCE, _scene_key())
		return source.get_base_dir() if not source.is_empty() else ProjectSettings.globalize_path(_scene_key().get_base_dir())
	add_control_to_dock(DOCK_SLOT_RIGHT_UL, _json)
	scene_changed.connect(func(_root: Node) -> void: _json.reset_preview())


func _exit_tree() -> void:
	_json.reset_preview()
	remove_control_from_docks(_json)
	_json.queue_free()
	_clear_check()
	remove_control_from_docks(_dock)
	remove_control_from_bottom_panel(_report_panel)
	remove_export_plugin(_export_filter)
	for node: Node in [_dock, _report_panel, _previews_dialog, _new_dialog, _sync_dialog, _write_pick_dialog, _write_dialog, _export_dialog, _thumbnail_dialog]:
		node.queue_free()


# ------------------------------------------------------------------ dock and report panel

func _make_dock() -> void:
	_dock = VBoxContainer.new()
	_dock.name = "SP Map"
	var buttons := [
		["Map", MENU_NEW, _pick_new, "Make a map folder from a TrenchBroom .map"],
		["", MENU_SYNC, _sync, "Bring the .map's changes into the open level"],
		["", MENU_WRITE, _write_back, "Write what you changed in Godot back to the .map"],
		["Test", MENU_CHECK, check_map, "Can players get everywhere, what do cameras see, and what is broken?"],
		["", MENU_CLEAR, _clear_check, "Remove the check's colours from the 3D view"],
		["Share", MENU_JSON, _show_json, "Name, description, time of day and lighting for the game"],
		["", MENU_THUMBNAIL, _pick_thumbnail, "The middle square of the 3D view, as the map's 64 x 64 picture"],
		["", MENU_EXPORT, _pick_export, "Pack the open map into a .pck file"],
		["TrenchBroom", MENU_PREVIEWS, _pick_previews, "Give TrenchBroom's prop models the game's textures"],
	]
	for entry: Array in buttons:
		if not entry[0].is_empty():
			var heading := Label.new()
			heading.text = entry[0]
			_dock.add_child(heading)
		var button := Button.new()
		button.text = entry[1]
		button.tooltip_text = entry[3]
		button.alignment = HORIZONTAL_ALIGNMENT_LEFT
		button.clip_text = true
		button.pressed.connect(entry[2])
		_dock.add_child(button)
	add_control_to_dock(DOCK_SLOT_RIGHT_UL, _dock)


func _make_report_panel() -> void:
	_report_panel = VBoxContainer.new()
	var bar := HBoxContainer.new()
	var hint := Label.new()
	hint.text = "Click a blue line to go there."
	hint.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	bar.add_child(hint)
	_pick_button = Button.new()
	_pick_button.text = BUTTON_PICK
	_pick_button.pressed.connect(_pick_map)
	bar.add_child(_pick_button)
	_colors_button = Button.new()
	_colors_button.text = BUTTON_TEAMS
	_colors_button.pressed.connect(_switch_colors)
	bar.add_child(_colors_button)
	_report_panel.add_child(bar)
	_report_view = RichTextLabel.new()
	_report_view.selection_enabled = true
	_report_view.context_menu_enabled = true
	_report_view.focus_mode = Control.FOCUS_CLICK
	_report_view.custom_minimum_size = Vector2(0, 240)
	_report_view.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_report_view.meta_underlined = false
	_report_view.meta_clicked.connect(go_to)
	_report_panel.add_child(_report_view)
	add_control_to_bottom_panel(_report_panel, "SP Map report")


## The position a report line names ("at x y z" or "around x y z", TrenchBroom's), in level space, or null.
static func line_position(line: String) -> Variant:
	var found := RegEx.create_from_string("\\b(?:at|around) (-?\\d+) (-?\\d+) (-?\\d+)").search(line)
	if found == null:
		return null
	return Vector3(found.get_string(2).to_float(), found.get_string(3).to_float(), found.get_string(1).to_float()) * MapChecker.UNIT


## Puts a marker there and turns the 3D view to it.
func go_to(point: Vector3) -> void:
	var level := EditorInterface.get_edited_scene_root() as Node3D
	if level == null:
		return
	EditorInterface.set_main_screen_editor("3D")
	_remove_marker()
	var mesh := SphereMesh.new()
	mesh.radius = 0.2
	mesh.height = 0.4
	var material := StandardMaterial3D.new()
	material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	material.albedo_color = Color(1.0, 0.0, 0.7)
	material.no_depth_test = true
	mesh.material = material
	_marker = MeshInstance3D.new()
	_marker.name = "sp_map_check_marker"
	_marker.mesh = mesh
	level.add_child(_marker, false, Node.INTERNAL_MODE_BACK)
	_marker.global_position = level.global_transform * point
	var selection := EditorInterface.get_selection()
	selection.clear()
	selection.add_node(_marker)
	await get_tree().process_frame
	_focus_selection()


## The editor has no call for this, so press "Focus Selection" in the first 3D view's menu.
func _focus_selection() -> void:
	var view := EditorInterface.get_editor_viewport_3d(0).get_parent()
	while view and view.get_class() != "Node3DEditorViewport":
		view = view.get_parent()
	if view == null:
		return
	for button in view.find_children("*", "MenuButton", true, false):
		var menu: PopupMenu = button.get_popup()
		for i in menu.item_count:
			if menu.get_item_text(i).contains("Focus Selection") or menu.get_item_shortcut(i) and menu.get_item_shortcut(i).resource_name.contains("Focus Selection"):
				menu.id_pressed.emit(menu.get_item_id(i))
				return


func _remove_marker() -> void:
	if is_instance_valid(_marker):
		EditorInterface.get_selection().remove_node(_marker)
		_marker.get_parent().remove_child(_marker)
		_marker.queue_free()
	_marker = null


# ------------------------------------------------------------------ map.json

func _show_json() -> void:
	# The dock wraps the form, so look for the tab container further up.
	var page: Node = _json
	while page.get_parent() and not page.get_parent() is TabContainer:
		page = page.get_parent()
	var tabs := page.get_parent() as TabContainer
	if tabs:
		tabs.current_tab = tabs.get_tab_idx_from_control(page)


# ------------------------------------------------------------------ thumbnail

## Takes the picture first, so it is what the view showed when the button was pressed.
func _pick_thumbnail() -> void:
	var level := EditorInterface.get_edited_scene_root()
	if level == null or level.scene_file_path.is_empty():
		_show("Open your level scene first, and save it if it's new.")
		return
	if _busy:
		return
	_busy = true
	_clear_check()
	_picture = await Thumbnail.take(get_tree())
	_busy = false
	if _picture == null:
		_show("Couldn't take a picture of the 3D view.")
		return
	# Where a map made by this plugin keeps its thumbnail.
	var path := ProjectSettings.globalize_path(level.scene_file_path.get_basename() + ".png")
	_thumbnail_dialog.current_dir = path.get_base_dir()
	_thumbnail_dialog.current_file = path.get_file()
	_thumbnail_dialog.popup_file_dialog()


func save_thumbnail(path: String) -> void:
	if _picture == null:
		return
	if path.get_extension().to_lower() != "png":
		path += ".png"
	var saved := _picture.save_png(path)
	if saved != OK:
		_show("Couldn't save %s (%s)." % [path, error_string(saved)])
		return
	EditorInterface.get_resource_filesystem().scan()
	_show("Saved the %d x %d thumbnail %s:\n" % [Thumbnail.SIZE, Thumbnail.SIZE, path])
	# Larger than it is, so it can be looked at.
	var large := _picture.duplicate() as Image
	large.resize(192, 192, Image.INTERPOLATE_NEAREST)
	_report_view.add_image(ImageTexture.create_from_image(large))


# ------------------------------------------------------------------ export

func _pick_export() -> void:
	var level := EditorInterface.get_edited_scene_root()
	if level == null or level.scene_file_path.is_empty():
		_show("Open your level scene first, and save it if it's new.")
		return
	var file := level.scene_file_path.get_file().get_basename() + ".pck"
	var folder := str(EditorInterface.get_editor_settings().get_project_metadata(META_EXPORT, "folder", ""))
	if DirAccess.dir_exists_absolute(folder):
		_export_dialog.current_dir = folder
	_export_dialog.current_file = file
	_export_dialog.popup_file_dialog()


## Saves the scene and packs it into target.
func export_map(target: String) -> void:
	var level := EditorInterface.get_edited_scene_root()
	if _busy or level == null:
		return
	_busy = true
	_clear_check()
	if target.get_extension().to_lower() != "pck":
		target += ".pck"
	var saved := EditorInterface.save_scene()
	if saved != OK:
		_show("Couldn't save the scene (%s), so nothing was exported." % error_string(saved))
	else:
		EditorInterface.get_editor_settings().set_project_metadata(META_EXPORT, "folder", target.get_base_dir())
		_show("Exporting %s. This takes a while..." % target)
		var export := ExportPack.new()
		if await export.run(level, target, GAME_FOLDER, get_tree()):
			_show("\n".join(export.report))
		else:
			_show(export.error)
	_busy = false


func _map_dialog(title: String, picked: Callable) -> EditorFileDialog:
	var dialog := EditorFileDialog.new()
	dialog.file_mode = EditorFileDialog.FILE_MODE_OPEN_FILE
	dialog.access = EditorFileDialog.ACCESS_FILESYSTEM
	dialog.title = title
	dialog.add_filter("*.map", "TrenchBroom map")
	dialog.file_selected.connect(picked)
	EditorInterface.get_base_control().add_child(dialog)
	return dialog


# ------------------------------------------------------------------ TrenchBroom textured props

func _pick_previews() -> void:
	var folder := str(EditorInterface.get_editor_settings().get_project_metadata(META_TB_CONFIG, "folder", ""))
	if not TbPreviews.is_config_folder(folder):
		folder = OS.get_environment("APPDATA").replace("\\", "/").path_join("TrenchBroom/games/Standard Procedures")
	if TbPreviews.is_config_folder(folder):
		_previews_dialog.current_dir = folder
	_previews_dialog.popup_file_dialog()


func make_previews(config: String) -> void:
	if _busy:
		return
	_busy = true
	var previews := TbPreviews.new()
	if await previews.run(config, get_tree()):
		EditorInterface.get_editor_settings().set_project_metadata(META_TB_CONFIG, "folder", config)
	_busy = false
	_show("\n".join(previews.report))


# ------------------------------------------------------------------ new map

func _pick_new() -> void:
	_new_dialog.popup_file_dialog()


func template_folder() -> String:
	var chosen := str(ProjectSettings.get_setting(TEMPLATE_SETTING, "")).trim_suffix("/")
	if not chosen.is_empty():
		return chosen
	for candidate in TEMPLATE_FOLDERS:
		if DirAccess.dir_exists_absolute(candidate):
			return candidate
	return _own_template()


func _own_template() -> String:
	return get_script().resource_path.get_base_dir().path_join("template")


func create_map(map_path: String) -> void:
	if _busy:
		return
	_busy = true
	await _create_map(map_path)
	_busy = false


func _create_map(map_path: String) -> void:
	var template := template_folder()
	var maker := MapFolder.new()
	if not maker.create(map_path, template, MAPS_FOLDER):
		_show(maker.error)
		return

	# Let the editor import the thumbnail and learn the new files' UIDs before opening the scene.
	var filesystem := EditorInterface.get_resource_filesystem()
	var idle := func() -> bool: return not filesystem.is_scanning() and not filesystem.is_importing()
	await _wait_until(idle)
	var known := func() -> bool:
		if not idle.call():
			return false
		if filesystem.get_file_type(maker.scene_path) == "PackedScene":
			return true
		filesystem.scan()  # ignored while an earlier scan is finishing, so keep asking
		return false
	await _wait_until(known)
	EditorInterface.open_scene_from_path(maker.scene_path)
	var opened := func() -> bool:
		var scene := EditorInterface.get_edited_scene_root()
		return scene != null and scene.scene_file_path == maker.scene_path
	if not await _wait_until(opened):
		_show("Made %s, but couldn't open %s. Open it yourself, then use '%s'." % [maker.folder, maker.scene_path, MENU_SYNC])
		return

	var level := EditorInterface.get_edited_scene_root() as Node3D
	level.name = maker.scene_path.get_file().get_basename()
	var warnings := maker.warnings
	var occluder := level.get_node_or_null("map/OccluderInstance3D") as OccluderInstance3D
	if occluder:
		occluder.occluder = null
	var builder := _find_builder(level)
	if builder:
		builder.global_map_file = ""
		builder.local_map_file = maker.map_copy
		builder.build()
		if builder.get_child_count() == 0:
			warnings.append("%s built nothing. See the Output panel." % level.get_path_to(builder))
		else:
			builder.set_meta(META_BUILT, FileAccess.get_md5(maker.map_copy))
	else:
		warnings.append("The template scene has no FuncGodotMap node, so the brushes and props weren't built.")

	var sync := MapSync.new()
	var synced := sync.sync(maker.map_copy, level)
	warnings.append_array(sync.warnings)
	var baked := _bake(level, warnings)
	var saved := EditorInterface.save_scene()
	if saved != OK:
		warnings.append("Couldn't save the scene (%s). Save it yourself." % error_string(saved))
	_set_meta(META_SOURCE, maker.scene_path, map_path)
	_set_meta(META_COPY, maker.scene_path, maker.map_copy)
	_set_meta(META_COPY_MD5, maker.scene_path, FileAccess.get_md5(maker.map_copy))

	var lines: Array[String] = ["Made %s from %s:" % [maker.folder, template]]
	for file in maker.files:
		if file.get_extension() != "import" and file.get_extension() != "uid":
			lines.append("  " + file.get_file())
	lines.append("")
	lines.append("Next:")
	lines.append("- Move or delete what the template put under 'map' (lights, sounds, objects...) if it doesn't fit.")
	lines.append("- Fill in the name and description in %s." % maker.reference_path.get_file())
	lines.append("- Keep editing %s. '%s' brings in the changes." % [map_path, MENU_SYNC])
	lines.append("")
	_show("\n".join(lines) + _report_lines(sync.report + baked, warnings, synced, false))


static func _find_builder(node: Node) -> Node:
	for child in node.get_children():
		if child is FuncGodotMap:
			return child
		var found := _find_builder(child)
		if found:
			return found
	return null


## Waits for condition, up to a minute.
func _wait_until(condition: Callable) -> bool:
	var deadline := Time.get_ticks_msec() + 60000
	while not condition.call():
		if Time.get_ticks_msec() > deadline:
			return false
		await get_tree().process_frame
	return true


# ------------------------------------------------------------------ sync

func _scene_key() -> String:
	var scene := EditorInterface.get_edited_scene_root()
	return scene.scene_file_path if scene else ""


static func _get_meta(section: String, scene_path: String) -> String:
	if scene_path.is_empty():
		return ""
	return str(EditorInterface.get_editor_settings().get_project_metadata(section, scene_path, ""))


static func _set_meta(section: String, scene_path: String, value: String) -> void:
	if not scene_path.is_empty():
		EditorInterface.get_editor_settings().set_project_metadata(section, scene_path, value)


func _pick_map() -> void:
	if EditorInterface.get_edited_scene_root() == null:
		_show("Open your level scene first.")
		return
	var last := _get_meta(META_SOURCE, _scene_key())
	if FileAccess.file_exists(last):
		_sync_dialog.current_path = last
	_sync_dialog.popup_file_dialog()


func _sync() -> void:
	var source := _get_meta(META_SOURCE, _scene_key())
	var copy := _get_meta(META_COPY, _scene_key())
	if not source.is_empty() and FileAccess.file_exists(source):
		sync_map(source, false)
	elif not copy.is_empty() and FileAccess.file_exists(copy):
		sync_map(copy, false, source)
	else:
		_pick_map()


## picked: the user just chose map_path, so it's used even if the folder's copy has other changes.
## missing: the .map that should have been used but is gone. It stays the scene's .map in case it comes back.
## intro: put before the report.
func sync_map(map_path: String, picked := true, missing := "", intro := "") -> void:
	if _busy:
		return
	var scene_path := _scene_key()
	var notes: Array[String] = []
	var source := _update_copy(scene_path, map_path, picked, notes)
	if missing.is_empty():
		_set_meta(META_SOURCE, scene_path, map_path)
	else:
		notes.append("%s is gone, so the map folder's copy was used. If you moved it, press '%s' and pick it." % [missing, BUTTON_PICK])
	var level := EditorInterface.get_edited_scene_root() as Node3D
	var unwritten := _unwritten(source, level)
	var sync := MapSync.new()
	var ok := sync.sync(source, level, get_undo_redo())
	var warnings := notes + sync.warnings
	if ok:
		warnings = _undone(unwritten, _unwritten(source, level)) + warnings
	var baked: Array[String] = []
	if ok:
		_clear_check()  # it shows the map as it was
		baked = _rebuild(level, source, warnings)
		baked += _bake(level, warnings)
	var used := "Scene: %s\n.map:  %s\n\n" % [scene_path, map_path if source != map_path and FileAccess.get_md5(source) == FileAccess.get_md5(map_path) else source]
	_show(intro + used + _report_lines(sync.report + baked, warnings, ok, true), true)


## The scene's changes that aren't in the .map.
func _unwritten(source: String, level: Node3D) -> Array[String]:
	var writer := MapWriter.new()
	if level == null or not writer.plan(source, level) or not writer.known:
		return []
	return writer.changes + writer.conflicts


## A warning about the changes a sync undid: those that are gone after it.
static func _undone(before: Array[String], after: Array[String]) -> Array[String]:
	var lost := before.filter(func(line: String) -> bool: return not line in after)
	if lost.is_empty():
		return []
	var lines: Array[String] = ["This sync undid %d change(s) made in Godot. To keep them, press Ctrl+Z in the scene and use '%s':" % [lost.size(), MENU_WRITE.trim_suffix("...")]]
	for line in lost.slice(0, 12):
		lines.append("  " + line)
	if lost.size() > 12:
		lines.append("  and %d more" % (lost.size() - 12))
	return lines


## Maps made by "New Godot map" have a copy of the .map in their folder, which their FuncGodotMap builds.
## Brings it up to date with map_path, unless the copy itself was edited. Returns the .map to sync from.
func _update_copy(scene_path: String, map_path: String, picked: bool, notes: Array[String]) -> String:
	var copy := _get_meta(META_COPY, scene_path)
	if copy.is_empty() or not FileAccess.file_exists(copy) or not FileAccess.file_exists(map_path):
		return map_path
	var source_md5 := FileAccess.get_md5(map_path)
	var copy_md5 := FileAccess.get_md5(copy)
	var written_md5 := _get_meta(META_COPY_MD5, scene_path)
	if source_md5 == copy_md5:
		_set_meta(META_COPY_MD5, scene_path, copy_md5)
		return copy
	if copy_md5 == written_md5:
		if DirAccess.copy_absolute(map_path, copy) != OK:
			notes.append("Couldn't update %s; it's still the older version." % copy)
			return map_path
		_set_meta(META_COPY_MD5, scene_path, source_md5)
		EditorInterface.get_resource_filesystem().scan()
		return copy
	if picked:
		notes.append("%s has changes of its own, so it wasn't replaced." % copy)
		return map_path
	if source_md5 == written_md5:
		notes.append("Synced from %s, which is newer than %s." % [copy, map_path])
	else:
		notes.append("Both %s and %s have changed. Synced from the first and replaced neither. To use the other, press '%s' and pick it." % [copy, map_path, BUTTON_PICK])
	return copy


# ------------------------------------------------------------------ write back

func _pick_write() -> void:
	var level := EditorInterface.get_edited_scene_root()
	if level == null or level.scene_file_path.is_empty():
		_show("Open your level scene first, and save it if it's new.")
		return
	var last := _get_meta(META_SOURCE, _scene_key())
	_write_pick_dialog.current_path = last if not last.is_empty() else ProjectSettings.globalize_path(_scene_key().get_basename() + ".map")
	_write_pick_dialog.popup_file_dialog()


func _write_back() -> void:
	var source := _get_meta(META_SOURCE, _scene_key())
	var copy := _get_meta(META_COPY, _scene_key())
	var has_copy := not copy.is_empty() and FileAccess.file_exists(copy)
	if not source.is_empty() and FileAccess.file_exists(source):
		# The one a sync would use: the folder's copy if that was edited.
		var edited := has_copy and not FileAccess.get_md5(copy) in [FileAccess.get_md5(source), _get_meta(META_COPY_MD5, _scene_key())]
		_preview_write(copy if edited else source, func(intro: String) -> void: sync_map(source, false, "", intro))
	elif has_copy:
		_preview_write(copy, func(intro: String) -> void: sync_map(copy, false, source, intro))
	else:
		_pick_write()


## The user picked map_path, which doesn't have to exist.
func write_map(map_path: String) -> void:
	if map_path.get_extension().to_lower() != "map":
		map_path += ".map"
	_preview_write(map_path, func(intro: String) -> void: sync_map(map_path, true, "", intro))


func _preview_write(map_path: String, sync_after: Callable) -> void:
	if _busy:
		return
	var level := EditorInterface.get_edited_scene_root() as Node3D
	_writer = MapWriter.new()
	_write_sync = sync_after
	if not _writer.plan(map_path, level, true):
		_show("\n".join(_writer.warnings))
		return
	var lines: Array[String] = ["Scene: %s" % level.scene_file_path, ".map:  %s%s" % [map_path, "" if FileAccess.file_exists(map_path) else " (new file)"], ""]
	if _writer.conflicts.size():
		lines.append("Can't be written:")
		for line in _writer.conflicts:
			lines.append("  " + line)
		lines.append("")
	if _writer.warnings.size():
		lines.append("Warnings:")
		for line in _writer.warnings:
			lines.append("  " + line)
		lines.append("")
	if _writer.changes.is_empty():
		lines.append("Nothing to write: the .map already has every spawn, objective, camera, phone, object, door, light and sound as it is here.")
	else:
		if not _writer.known:
			lines.append("This scene and this .map weren't synced by this version before, so they were compared by position. Check the list.")
		lines.append("%d change(s) to the .map (positions are TrenchBroom's):" % _writer.changes.size())
		lines.append_array(_writer.changes)
		lines.append("")
		lines.append("If the .map is open in TrenchBroom, save it there first and cancel this. Afterwards open it again there,")
		lines.append("or TrenchBroom will save its old version over these changes.")
	_write_text.text = "\n".join(lines)
	_write_dialog.get_ok_button().disabled = _writer.changes.is_empty()
	_write_dialog.popup_centered()


func _write_now() -> void:
	var writer := _writer
	_writer = null
	if writer == null:
		return
	var path := writer.map_path()
	var before := FileAccess.get_md5(path) if FileAccess.file_exists(path) else ""
	if not writer.write():
		_show(writer.warnings[-1])
		return
	EditorInterface.mark_scene_as_unsaved()
	# Only entities changed, so brushes built from the version before are still right.
	var builder := _find_builder(writer.root)
	if builder and not before.is_empty() and builder.get_meta(META_BUILT, "") == before:
		builder.set_meta(META_BUILT, FileAccess.get_md5(path))
	var lines: Array[String] = ["Wrote %d change(s) to %s." % [writer.changes.size(), path]]
	if not before.is_empty():
		lines.append("The version from before is %s.bak." % path.get_file())
	lines.append("Open the .map again in TrenchBroom if it was open. Save the scene, so it remembers what was written.")
	lines.append("")
	if writer.conflicts.size():
		lines.append("Not written, and not synced either because that would undo these changes:")
		for line in writer.conflicts:
			lines.append("  " + line)
		_show("\n".join(lines))
		return
	_write_sync.call("\n".join(lines) + "\n")


## Builds the FuncGodotMap again if source isn't the .map it was last built from. Returns lines for the report.
func _rebuild(level: Node3D, source: String, warnings: Array[String]) -> Array[String]:
	var builder := _find_builder(level) as FuncGodotMap
	if builder == null:
		return []
	var md5 := FileAccess.get_md5(source)
	if builder.get_child_count() > 0 and builder.get_meta(META_BUILT, "") == md5:
		return []
	var where := level.get_path_to(builder)
	var file := builder.global_map_file if not builder.global_map_file.is_empty() else builder.local_map_file
	if file.begins_with("uid://"):
		var id := ResourceUID.text_to_id(file)
		file = ResourceUID.get_id_path(id) if ResourceUID.has_id(id) else ""
	if file.is_empty() or not FileAccess.file_exists(file):
		warnings.append("The brushes and props weren't rebuilt: %s has no .map file that exists." % where)
		return []
	if FileAccess.get_md5(file) != md5:
		warnings.append("The brushes and props weren't rebuilt: %s builds %s, which isn't the same as %s. Change its Local or Global Map File, or replace that file." % [where, file, source])
		return []
	var own := _hand_added(builder, level)
	if own.size():
		warnings.append("The brushes and props weren't rebuilt, because that would delete nodes you added under %s: %s. Move them to map/objects and sync again." % [where, ", ".join(own)])
		return []
	builder.build()
	EditorInterface.mark_scene_as_unsaved()
	if builder.get_child_count() == 0:
		warnings.append("%s built nothing. See the Output panel." % where)
		return []
	builder.set_meta(META_BUILT, md5)
	return ["rebuilt %s from %s" % [where, file]]


## Nodes of the level under the FuncGodotMap whose names aren't the kind it gives to what it builds.
static func _hand_added(node: Node, level: Node) -> PackedStringArray:
	var found := PackedStringArray()
	for child in node.get_children():
		if child.owner != level:
			continue
		var title := String(child.name)
		if title.begins_with("entity_") or title.begins_with("group_") or title.begins_with("layer_"):
			found.append_array(_hand_added(child, level))
		else:
			found.append(title)
	return found


## Bakes the level's occluder as <scene>.occ next to the scene. Returns a line for the report.
func _bake(level: Node3D, warnings: Array[String]) -> Array[String]:
	if level.scene_file_path.is_empty():
		warnings.append("The scene isn't saved yet, so no occluder was baked. Save it and sync again.")
		return []
	var instance := level.get_node_or_null("map/OccluderInstance3D") as OccluderInstance3D
	var before := instance.occluder if instance else null
	var baker := OccluderBaker.new()
	if not baker.bake(level, level.scene_file_path.get_basename() + ".occ"):
		warnings.append(baker.error)
		return []
	if instance.occluder != before:
		EditorInterface.mark_scene_as_unsaved()
	return ["baked   %s (%d triangles)" % [baker.path, baker.triangles]]


# ------------------------------------------------------------------ check

func check_map() -> void:
	if _busy:
		return
	var level := EditorInterface.get_edited_scene_root() as Node3D
	if level == null or level.get_node_or_null("police_spawnpoints") == null:
		_show("Open your level scene first.")
		return
	_busy = true
	_clear_check()
	_show("Checking %s. This takes a few seconds..." % level.scene_file_path)
	for i in 3:  # so the message is drawn before the editor is busy
		await get_tree().process_frame
	var checker := MapChecker.new()
	var ok := checker.check(level)
	var warnings := checker.warnings
	var builder := _find_builder(level) as FuncGodotMap
	if builder and not builder.local_map_file.is_empty() and FileAccess.file_exists(builder.local_map_file) \
			and builder.get_meta(META_BUILT, "") != FileAccess.get_md5(builder.local_map_file):
		warnings.insert(0, "The brushes may be older than %s. '%s' first to check the newest version." % [builder.local_map_file.get_file(), MENU_SYNC])
	if ok:
		# Without an owner it isn't saved with the scene or shown in the Scene dock.
		level.add_child(checker.overlay, false, Node.INTERNAL_MODE_BACK)
		if checker.team_overlay:
			level.add_child(checker.team_overlay, false, Node.INTERNAL_MODE_BACK)
	var lines: Array[String] = ["Scene: %s" % level.scene_file_path, "Positions are TrenchBroom's (x y z).", ""]
	lines.append(_report_lines(checker.report, warnings, ok, false))
	if ok:
		lines.append("")
		lines.append("In the 3D view: green, yellow and red floor is a good, poor and no camera view. Purple: can't walk out.")
		lines.append("Pink pillar: can't be reached. Blue cube: place for a camera. '%s' removes them." % MENU_CLEAR)
		if checker.team_overlay:
			lines.append("'%s' below: blue and red floor is where police or bandits are first, yellow a tie. Green pillar: objective." % BUTTON_TEAMS)
	_show("\n".join(lines))
	_colors_button.text = BUTTON_TEAMS
	_colors_button.visible = checker.team_overlay != null
	_busy = false


func _clear_check() -> void:
	var level := EditorInterface.get_edited_scene_root()
	if level == null:
		return
	_remove_marker()
	for child in _overlays(level):
		level.remove_child(child)
		child.queue_free()


func _overlays(level: Node) -> Array[Node]:
	return level.get_children(true).filter(func(child: Node) -> bool:
		return child.owner == null and child != _marker and String(child.name).begins_with(MapChecker.OVERLAY_NAME))


func _switch_colors() -> void:
	_colors_button.text = BUTTON_CAMERAS if _colors_button.text == BUTTON_TEAMS else BUTTON_TEAMS
	var level := EditorInterface.get_edited_scene_root()
	if level:
		for child in _overlays(level):
			child.visible = not child.visible


# ------------------------------------------------------------------ report

func _report_lines(report: Array[String], warnings: Array[String], ok: bool, undoable: bool) -> String:
	var lines: Array[String] = []
	if warnings.size():
		lines.append("Warnings:")
		for warning in warnings:
			lines.append("  " + warning)
		lines.append("")
	lines.append_array(report)
	if ok and undoable:
		lines.append("")
		lines.append("Edit > Undo reverts the entity sync, but not rebuilt brushes and props or the occluder. Save the scene to keep it.")
	return "\n".join(lines)


func _show(text: String, can_pick := false) -> void:
	_pick_button.visible = can_pick
	_colors_button.visible = false
	_report_string = text
	_report_view.clear()
	for line in text.split("\n"):
		var point = line_position(line)
		if point == null:
			_report_view.add_text(line)
		else:
			_report_view.push_meta(point)
			_report_view.push_color(Color(0.45, 0.7, 1.0))
			_report_view.add_text(line)
			_report_view.pop()
			_report_view.pop()
		_report_view.newline()
	make_bottom_panel_item_visible(_report_panel)
