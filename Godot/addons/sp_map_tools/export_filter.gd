@tool
extends EditorExportPlugin
## While export_pack.gd runs an export, leaves out every file the game already has. The loader never uses a
## pack's copy of those, and they're the game's assets. Does nothing during any other export.

const ENV := "SP_MAP_EXPORT_GAME_FILES"

var _game := {}
var _read := false


func _get_name() -> String:
	return "SPMapToolsLeaveOutGameFiles"


func _export_file(path: String, _type: String, _features: PackedStringArray) -> void:
	if not _read:
		_read = true
		var list := OS.get_environment(ENV)
		if not list.is_empty():
			for line in FileAccess.get_file_as_string(list).split("\n", false):
				_game[line] = true
	if _game.has(path) or _game.has(path + ".remap") or _game.has(path + ".import"):
		skip()
