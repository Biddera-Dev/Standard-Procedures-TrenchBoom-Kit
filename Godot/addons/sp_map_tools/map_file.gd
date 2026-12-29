@tool
extends RefCounted
## A TrenchBroom .map as lines of text. Reads the entities and changes single ones; every other line,
## brushes included, is written back exactly as it was.

const NEW_MAP := """// Game: Standard Procedures
// Format: Valve
// entity 0
{
"mapversion" "220"
"wad" ""
"classname" "worldspawn"
"_tb_mod" "map_prod"
"_tb_def" "builtin:CustomMapLoader.fgd"
}
"""

## Names of SP Map Loader 1.0.0, which the loader still accepts (its converters/sp_map_loader_1.gd).
## The entities are read under the kit's names; the file keeps its own.
const OLD_NAMES := {
	"sp_bandit_spawn": "bandit_spawnpoint", "sp_police_spawn": "police_spawnpoint",
	"sp_random_spawn": "random_spawnpoint", "sp_hostage_spawn": "hostage_spawnpoint",
	"sp_duffel_spawn": "duffel_spawnpoint", "sp_wallet_spawn": "wallet_spawnpoint",
	"sp_hostage_depot": "hostage_depot", "sp_duffel_depot": "duffel_depot",
	"sp_capture_point": "capture_point", "sp_overview_camera": "level_camera",
	"sp_security_camera": "security_camera", "sp_light": "light", "sp_sound": "ambient_sound",
	"sp_tdm_barrier": "func_tdm_barrier",
}

var path := ""
var error := ""
## The file as it was read, to notice when something else changed it. Empty for a new file.
var original := PackedByteArray()
var is_new := false
## In file order, without layers and groups marked "omit from export" (the same entities func_godot
## builds): {"props": {key: String}, "first": line, "last": line, "keys": {key: line}, "linked": bool}
var entities: Array[Dictionary] = []
## The groups and layers that aren't omitted from export, like entities. Brushes in them belong to the world.
var brush_groups: Array[Dictionary] = []
var _lines := PackedStringArray()


## Reads map_path. With or_new, a missing file becomes an empty map that write() creates.
func open(map_path: String, or_new := false) -> bool:
	path = map_path
	var text := ""
	if or_new and not FileAccess.file_exists(map_path):
		is_new = true
		text = NEW_MAP
	else:
		original = FileAccess.get_file_as_bytes(map_path)
		if original.is_empty():
			error = "Can't read %s." % map_path
			return false
		text = original.get_string_from_utf8()
	_lines = text.split("\n")
	_read()
	return true


func _read() -> void:
	var all: Array[Dictionary] = []
	var groups := {}
	var group_entities: Array[Dictionary] = []
	var entity := {}
	var depth := 0
	for i in _lines.size():
		var line := _lines[i].strip_edges()
		if line.begins_with("//") or line.is_empty():
			continue
		if line.begins_with("{"):
			depth += 1
			if depth == 1:
				entity = {"props": {}, "first": i, "last": i, "keys": {}, "linked": false}
		elif line.begins_with("}"):
			depth -= 1
			if depth == 0:
				entity.last = i
				if entity.props.get("classname", "") == "func_group" and entity.props.has("_tb_type"):
					groups[str(entity.props.get("_tb_id", ""))] = entity.props
					group_entities.append(entity)
				else:
					all.append(entity)
		elif depth == 1 and line.begins_with("\""):
			# Same split as func_godot's parser.
			var tokens := line.split("\" \"")
			if tokens.size() < 2:
				tokens = line.split("\"\"")
			if tokens.size() >= 2:
				var key := tokens[0].trim_prefix("\"")
				entity.props[key] = tokens[1].trim_suffix("\"")
				entity.keys[key] = i
	for found in group_entities:
		var parent := str(found.props.get("_tb_layer", found.props.get("_tb_group", "")))
		if not found.props.has("_tb_layer_omit_from_export") and not groups.get(parent, {}).has("_tb_layer_omit_from_export"):
			brush_groups.append(found)
	for found in all:
		var classname: String = found.props.get("classname", "")
		if OLD_NAMES.has(classname):
			found.props.classname = OLD_NAMES[classname]
		# func_godot checks the entity's own layer (or else group) only.
		var group := str(found.props.get("_tb_layer", found.props.get("_tb_group", "")))
		if groups.get(group, {}).has("_tb_layer_omit_from_export"):
			continue
		var seen := {}
		while groups.has(group) and not seen.has(group):
			seen[group] = true
			if groups[group].has("_tb_linked_group_id"):
				found.linked = true
			group = str(groups[group].get("_tb_group", ""))
		entities.append(found)


## updates: index in entities -> {key: new value, or null to remove the key}. removed: indexes.
## added: the properties of new entities. Keeps the old file as <path>.bak.
func write(updates: Dictionary, removed: Array, added: Array) -> bool:
	if not is_new:
		if FileAccess.get_file_as_bytes(path) != original:
			error = "%s was changed by another program in the meantime. Nothing was written; try again." % path
			return false
		# Otherwise characters in some other encoding would be lost.
		if "\n".join(_lines).to_utf8_buffer() != original:
			error = "%s isn't plain UTF-8 text, so it can't be changed safely. Save it in TrenchBroom first." % path
			return false
	var end := "\r" if _lines[0].ends_with("\r") else ""
	var replaced := {}  # line -> new line
	var inserted := {}  # line -> lines to put after it
	var dropped := {}
	for index in updates:
		var entity := entities[index]
		for key in updates[index]:
			var value = updates[index][key]
			if value == null:
				if entity.keys.has(key):
					dropped[entity.keys[key]] = true
			elif entity.keys.has(key):
				replaced[entity.keys[key]] = _property(key, value) + end
			else:
				var after: int = entity.keys.get("classname", entity.first)
				if not inserted.has(after):
					inserted[after] = []
				inserted[after].append(_property(key, value) + end)
	for index in removed:
		var first: int = entities[index].first
		if first > 0 and _lines[first - 1].begins_with("// entity"):
			first -= 1
		for i in range(first, entities[index].last + 1):
			dropped[i] = true

	var out := PackedStringArray()
	for i in _lines.size():
		if not dropped.has(i):
			out.append(replaced.get(i, _lines[i]))
		out.append_array(PackedStringArray(inserted.get(i, [])))
	var ends_with_newline := out[-1].is_empty()
	if ends_with_newline:
		out.remove_at(out.size() - 1)
	elif added.size():
		out[-1] = out[-1].trim_suffix("\r") + end
	for props in added:
		out.append("{" + end)
		out.append(_property("classname", props.classname) + end)
		for key in props:
			if key != "classname":
				out.append(_property(key, props[key]) + end)
		out.append("}" + end)
	if ends_with_newline or added.size():
		out.append("")

	if not is_new and DirAccess.copy_absolute(path, path + ".bak") != OK:
		error = "Couldn't make the backup %s.bak, so nothing was written." % path
		return false
	var bytes := "\n".join(out).to_utf8_buffer()
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		error = "Can't write %s (%s)." % [path, error_string(FileAccess.get_open_error())]
		return false
	file.store_buffer(bytes)
	file.close()
	if FileAccess.get_file_as_bytes(path) != bytes:
		error = "%s wasn't written completely. The version from before is %s.bak." % [path, path]
		return false
	return true


static func _property(key: String, value: Variant) -> String:
	return "\"%s\" \"%s\"" % [key, str(value).replace("\"", "'")]
