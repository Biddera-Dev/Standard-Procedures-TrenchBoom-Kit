@tool
extends RefCounted
## "Export Godot map as .pck": packs the open level's map folder, and what it uses from elsewhere in the
## project, into a .pck saved where the user chooses. Files the game already has are left out, if the game is
## found: they're the game's, and the loader never uses a pack's copy.
##
## The export is done by a second, headless Godot with a preset that is added to export_presets.cfg for the
## moment it takes; the file is put back as it was afterwards.

const Filter := preload("export_filter.gd")
const PRESET := "SP Map export"
const PRESETS_PATH := "res://export_presets.cfg"
## Not needed to play the map.
const SKIPPED: Array[String] = ["import", "uid", "bak", "map", "tmp", "log"]

var error := ""
var report: Array[String] = []

var _folder := ""
var _scene := ""
var _files: Array[String] = []
var _game_files := {}


static func is_game_folder(path: String) -> bool:
	return not path.is_empty() and FileAccess.file_exists(path.path_join("Standard_Procedures.pck"))


func _collect(path: String) -> void:
	for file in DirAccess.get_files_at(path):
		if not file.get_extension().to_lower() in SKIPPED:
			_files.append(path.path_join(file))
	for dir in DirAccess.get_directories_at(path):
		_collect(path.path_join(dir))


## The paths in a .pck, without res://. {} if it can't be read.
static func pack_files(path: String) -> Dictionary:
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null or file.get_32() != 0x43504447:  # "GDPC"
		return {}
	var version := file.get_32()
	if version >= 3:
		file.seek(32)
		file.seek(file.get_64())
	else:
		file.seek(96)
	var found := {}
	for i in file.get_32():
		var length := file.get_32()
		if length > 4096 or file.eof_reached():
			return {}
		found[file.get_buffer(length).get_string_from_utf8().trim_prefix("res://")] = true
		file.seek(file.get_position() + 36)  # offset, size, MD5, flags
	return found


## game: the game's folder, to leave its files out. tree: to wait on, so the editor stays usable.
func run(level: Node, target: String, game: String, tree: SceneTree) -> bool:
	_scene = level.scene_file_path
	_folder = _scene.get_base_dir()
	if _folder == "res://":
		return _fail("The level needs a folder of its own, not the project's root.")
	_collect(_folder)
	if is_game_folder(game):
		_game_files = pack_files(game.path_join("Standard_Procedures.pck"))
	var work := ProjectSettings.globalize_path("user://sp_map_export")
	DirAccess.make_dir_recursive_absolute(work)
	var list := work.path_join("game_files.txt")
	var built := work.path_join("export.pck")
	var log_path := work.path_join("export.log")
	DirAccess.remove_absolute(built)
	var listing := FileAccess.open(list, FileAccess.WRITE)
	if listing == null:
		return _fail("Can't write to %s." % work)
	var lines := PackedStringArray()
	for path: String in _game_files:
		lines.append("res://" + path)
	listing.store_string("\n".join(lines))
	listing.close()

	var had := FileAccess.file_exists(PRESETS_PATH)
	var before := FileAccess.get_file_as_bytes(PRESETS_PATH) if had else PackedByteArray()
	if not _add_preset(before.get_string_from_utf8()):
		return _fail("Can't write export_presets.cfg.")
	OS.set_environment(Filter.ENV, list)
	var process := OS.create_process(OS.get_executable_path(), ["--headless", "--path", ProjectSettings.globalize_path("res://"),
		"--log-file", log_path, "--export-pack", PRESET, built])
	var deadline := Time.get_ticks_msec() + 300000
	while process > 0 and OS.is_process_running(process) and Time.get_ticks_msec() < deadline:
		await tree.create_timer(0.25).timeout
	if process > 0 and OS.is_process_running(process):
		OS.kill(process)
	OS.unset_environment(Filter.ENV)
	if had:
		var restored := FileAccess.open(PRESETS_PATH, FileAccess.WRITE)
		restored.store_buffer(before)
		restored.close()
	else:
		DirAccess.remove_absolute(PRESETS_PATH)

	var packed := pack_files(built) if FileAccess.file_exists(built) else {}
	var scene := _scene.trim_prefix("res://")
	if not (packed.has(scene) or packed.has(scene + ".remap")):
		return _fail("Godot didn't export the level. See %s" % log_path)
	if DirAccess.copy_absolute(built, target) != OK:
		return _fail("Couldn't write %s. Close the game if it's using that file and try again." % target)
	var size := FileAccess.open(target, FileAccess.READ).get_length()
	report.append("exported %s" % target)
	report.append("         %d files, %.1f MB" % [packed.size(), size / 1048576.0])
	if _game_files.is_empty():
		report.append("The game wasn't found, so the pack includes the game files the map uses. Don't share it like that.")
	return true


## A preset for just these files. It goes after the ones that are there.
func _add_preset(existing: String) -> bool:
	var count := 0
	var regex := RegEx.create_from_string("(?m)^\\[preset\\.(\\d+)\\]")
	for found in regex.search_all(existing):
		count = maxi(count, found.get_string(1).to_int() + 1)
	var quoted := PackedStringArray()
	for path in _files:
		quoted.append("\"%s\"" % path.c_escape())
	var text := existing + """
[preset.%d]

name="%s"
platform="Windows Desktop"
runnable=false
export_filter="resources"
export_files=PackedStringArray(%s)
include_filter=""
exclude_filter="addons/*"
export_path=""
script_export_mode=0

[preset.%d.options]

texture_format/s3tc_bptc=true
texture_format/etc2_astc=false
binary_format/architecture="x86_64"
""" % [count, PRESET, ", ".join(quoted), count]
	var file := FileAccess.open(PRESETS_PATH, FileAccess.WRITE)
	if file == null:
		return false
	file.store_string(text)
	return true


func _fail(text: String) -> bool:
	error = text
	return false
