@tool
extends RefCounted
## Makes a new map folder from a template folder and a .map. File work only: plugin.gd opens the new
## scene, builds the brushes and syncs the entities.
##
## The template is a folder with a level scene, its LevelReference (*_REF.tres), environment, thumbnail
## and anything else. In the copy:
## - files named after the template scene are renamed after the map (template_REF.tres -> yard_REF.tres)
## - references between the template's files point at the copies, which get their own UIDs
## - the .map is the picked one, and the template's baked occlusion (.occ) is left out, since it would
##   hide the wrong parts of the new map

const MapSync := preload("map_sync.gd")

## Files whose text can hold paths and UIDs of other files in the template.
const TEXT_EXTENSIONS: Array[String] = ["tscn", "tres", "import", "uid", "gd", "gdshader", "gdshaderinc", "json", "cfg", "txt", "md"]
## Resources saved in Godot's binary format: only their own UID is changed.
const BINARY_EXTENSIONS: Array[String] = ["res", "scn", "material", "mesh", "lmbake"]

## What went wrong, for the user. Empty if create() worked.
var error := ""
var warnings: Array[String] = []
var folder := ""
var scene_path := ""
var map_copy := ""
var reference_path := ""
## Every new file, res:// paths.
var files: Array[String] = []


## "C:/maps/My Yard.map" -> "My_Yard"
static func map_name_for(map_path: String) -> String:
	var regex := RegEx.create_from_string("[^A-Za-z0-9_\\-]+")
	return regex.sub(map_path.get_file().get_basename().strip_edges(), "_", true).trim_prefix("_").trim_suffix("_")


## The template's level scene: the only .tscn, or the one its LevelReference names. "" if unclear.
static func template_scene(template_dir: String) -> String:
	var scenes: Array[String] = []
	var reference_text := ""
	for path in _list(template_dir):
		if path.get_extension() == "tscn" and path.get_base_dir() == template_dir:
			scenes.append(path)
		elif _is_reference(path):
			reference_text += FileAccess.get_file_as_string(path)
	if scenes.size() == 1:
		return scenes[0]
	for path in scenes:
		if reference_text.contains("level_path = \"%s\"" % path):
			return path
	return ""


## Creates parent_dir/<map name>/. Never touches an existing folder.
func create(map_path: String, template_dir: String, parent_dir: String) -> bool:
	template_dir = template_dir.trim_suffix("/")
	var map_name := map_name_for(map_path)
	if map_name.is_empty():
		return _fail("Can't make a folder name from '%s'. Rename the .map." % map_path.get_file())
	var entities := MapSync.read_map_entities(map_path)
	if entities.is_empty():
		return _fail("No entities read from %s." % map_path)
	var template_level := template_scene(template_dir)
	if template_level.is_empty():
		return _fail("The template %s needs one level scene (.tscn), or a LevelReference that names it." % template_dir)
	folder = parent_dir.path_join(map_name)
	if DirAccess.dir_exists_absolute(folder) or FileAccess.file_exists(folder):
		return _fail("%s already exists, so nothing was created. Open its scene and use Sync Godot map <- .map, or rename the .map." % folder)

	# Old path -> new path
	var stem := template_level.get_file().get_basename()
	var renamed := {}
	var sources := _list(template_dir)
	for path in sources:
		var file := path.get_file()
		if file.begins_with(stem):
			file = map_name + file.substr(stem.length())
		renamed[path] = (folder + path.get_base_dir().trim_prefix(template_dir)).path_join(file)
	scene_path = renamed[template_level]
	map_copy = folder.path_join(map_name + ".map")

	# Everything to replace in the text files, longest first so no path is cut by a shorter one.
	var replacements := {}
	for path in sources:
		replacements[path] = renamed[path]
		# The imported copy in .godot/imported is named after the file and its path.
		replacements["%s-%s" % [path.get_file(), path.md5_text()]] = "%s-%s" % [renamed[path].get_file(), renamed[path].md5_text()]
		var uid := _own_uid(path)
		if not uid.is_empty() and not replacements.has(uid):
			replacements[uid] = ResourceUID.id_to_text(ResourceUID.create_id())
	var keys := replacements.keys()
	keys.sort_custom(func(a: String, b: String) -> bool: return a.length() > b.length())

	for path in sources:
		var target: String = renamed[path]
		if DirAccess.make_dir_recursive_absolute(target.get_base_dir()) != OK:
			return _fail("Can't create %s." % target.get_base_dir())
		var extension: String = path.get_extension().to_lower()
		if extension in TEXT_EXTENSIONS:
			var text := FileAccess.get_file_as_string(path)
			for key: String in keys:
				text = text.replace(key, replacements[key])
			if _is_reference(path):
				text = _fill_reference(text, map_name, entities)
				reference_path = target
			var out := FileAccess.open(target, FileAccess.WRITE)
			if out == null:
				return _fail("Can't write %s." % target)
			out.store_string(text)
			out.close()
		else:
			if DirAccess.copy_absolute(path, target) != OK:
				return _fail("Can't copy %s to %s." % [path, target])
			if extension in BINARY_EXTENSIONS:
				ResourceSaver.set_uid(target, ResourceUID.create_id())
		files.append(target)
	if DirAccess.copy_absolute(map_path, map_copy) != OK:
		return _fail("Can't copy %s to %s." % [map_path, map_copy])
	files.append(map_copy)
	if reference_path.is_empty():
		warnings.append("The template has no LevelReference (*_REF.tres), so the game won't list this map until you add one.")
	return true


func _fail(message: String) -> bool:
	error = message
	if not files.is_empty():
		error += " %s is incomplete; delete it before trying again." % folder
	return false


## The template's files. Leaves out .map files, baked occlusion and TrenchBroom's autosaves.
static func _list(dir: String) -> Array[String]:
	var found: Array[String] = []
	for file in DirAccess.get_files_at(dir):
		if not file.begins_with(".") and not file.ends_with(".map") and not file.ends_with(".map.import") and not file.ends_with(".map.bak") and not file.contains(".occ"):
			found.append(dir.path_join(file))
	for sub in DirAccess.get_directories_at(dir):
		if sub != "autosave" and not sub.begins_with("."):
			found.append_array(_list(dir.path_join(sub)))
	return found


static func _is_reference(path: String) -> bool:
	return path.get_extension() == "tres" and FileAccess.get_file_as_string(path).get_slice("\n", 0).contains("script_class=\"LevelReference\"")


## The UID a text file declares for itself (or, for .import and .uid files, for the file they describe).
static func _own_uid(path: String) -> String:
	var pattern := ""
	match path.get_extension().to_lower():
		"tscn", "tres":
			pattern = "^\\[gd_[^\\n]*\\buid=\"(uid://[^\"]+)\""
		"import":
			pattern = "(?m)^uid=\"(uid://[^\"]+)\""
		"uid":
			pattern = "^(uid://\\S+)"
		_:
			return ""
	var result := RegEx.create_from_string(pattern).search(FileAccess.get_file_as_string(path))
	return result.get_string(1) if result else ""


func _fill_reference(text: String, map_name: String, entities: Array[Dictionary]) -> String:
	text = _set_value(text, "name", "\"%s\"" % map_name.capitalize())
	text = _set_value(text, "level_path", "\"%s\"" % scene_path)
	# VIP needs 6 phones, 2 of them usable as spawns (see capture_point in CustomMapLoader.fgd).
	var phones := 0
	var spawns := 0
	for props in entities:
		if props.get("classname", "") == "capture_point":
			phones += 1
			if str(props.get("use_as_spawn", "1")).strip_edges() != "0":
				spawns += 1
	return _set_value(text, "is_vip", "true" if phones >= 6 and spawns >= 2 else "false")


## Sets key in the [resource] part of a .tres.
static func _set_value(text: String, key: String, value: String) -> String:
	var start := text.find("[resource]")
	if start < 0:
		return text
	var regex := RegEx.create_from_string("(?m)^%s = (\"(?:[^\"\\\\]|\\\\.)*\"|[^\\n]*)" % key)
	var result := regex.search(text, start)
	if result:
		return text.substr(0, result.get_start()) + "%s = %s" % [key, value] + text.substr(result.get_end())
	return text.strip_edges(false, true) + "\n%s = %s\n" % [key, value]
