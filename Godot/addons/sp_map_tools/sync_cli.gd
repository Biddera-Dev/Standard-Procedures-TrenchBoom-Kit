extends SceneTree
## Headless map sync. Run from your Godot project (the decompiled game with your map in it):
##
##   godot --headless --path <project> -s res://addons/sp_map_tools/sync_cli.gd -- <file.map> <level.tscn> [--out <other.tscn>] [--write-back] [--dry-run]
##
## Writes the map's kit entities into the level scene and saves it (over itself, or to --out).
## --write-back first writes what was changed in the scene back to the .map (made if it does not exist).
## --dry-run only prints what would change. Paths can be res:// or absolute.

const MapSync := preload("map_sync.gd")
const MapWriter := preload("map_writer.gd")


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	var args := OS.get_cmdline_user_args()
	var positional: Array[String] = []
	var out_path := ""
	var dry_run := false
	var write_back := false
	var i := 0
	while i < args.size():
		match args[i]:
			"--dry-run":
				dry_run = true
			"--write-back":
				write_back = true
			"--out":
				i += 1
				out_path = args[i] if i < args.size() else ""
			_:
				positional.append(args[i])
		i += 1
	if positional.size() != 2:
		printerr("usage: -s res://addons/sp_map_tools/sync_cli.gd -- <file.map> <level.tscn> [--out <other.tscn>] [--write-back] [--dry-run]")
		quit(2)
		return
	var map_path := positional[0]
	var scene_path := _res_path(positional[1])
	if out_path.is_empty():
		out_path = scene_path
	out_path = _res_path(out_path)

	var packed := ResourceLoader.load(scene_path, "PackedScene", ResourceLoader.CACHE_MODE_IGNORE) as PackedScene
	if packed == null:
		printerr("Can't load %s" % scene_path)
		quit(1)
		return
	# GEN_EDIT_STATE_MAIN, as the editor opens it, so an inherited scene is saved as one again.
	var level := packed.instantiate(PackedScene.GEN_EDIT_STATE_MAIN) as Node3D

	if write_back:
		var writer := MapWriter.new()
		var written := writer.plan(map_path, level, true)
		if written and not dry_run and writer.changes.size():
			written = writer.write()
		for line in writer.changes:
			print("to .map: ", line)
		for line in writer.warnings:
			print("WARNING: ", line)
		for line in writer.conflicts:
			print("CONFLICT: ", line)
		if dry_run or not written or writer.conflicts.size():
			print("%s." % ("Dry run: nothing written" if dry_run else "The scene wasn't synced or saved"))
			level.free()
			quit(0 if dry_run and written else 1)
			return

	var sync := MapSync.new()
	var ok := sync.sync(map_path, level)
	for line in sync.report:
		print(line)
	for line in sync.warnings:
		print("WARNING: ", line)
	if not ok:
		level.free()
		quit(1)
		return

	if dry_run:
		print("Dry run: nothing saved.")
	else:
		var result := PackedScene.new()
		var error := result.pack(level)
		if error == OK:
			error = ResourceSaver.save(result, out_path)
		if error != OK:
			printerr("Couldn't save %s: %s" % [out_path, error_string(error)])
			level.free()
			quit(1)
			return
		print("Saved %s" % out_path)
	level.free()
	quit(0)


## Scenes need res:// paths so their instances and resources are saved as references.
static func _res_path(path: String) -> String:
	if path.begins_with("res://"):
		return path
	var project := ProjectSettings.globalize_path("res://").simplify_path()
	var absolute := path.replace("\\", "/").simplify_path()
	if absolute.to_lower().begins_with(project.to_lower() + "/"):
		return "res://" + absolute.substr(project.length() + 1)
	return absolute
