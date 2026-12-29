extends Node
## Added to a level by SP Map Tools when the map has several hostage_spawnpoint or duffel_spawnpoint
## entities. At the start of every round it moves Level.hostage_spawnpoint / Level.duffel_spawnpoint
## to one of them at random, like the Custom Map Loader does for .map maps.
## Must be a direct child of the Level. The spots are in level space.
## Scenes get their own built-in copy of this script, so nothing from the addon has to be exported.
@export var hostage_spots: Array[Transform3D] = []
@export var duffel_spots: Array[Transform3D] = []


func _ready() -> void:
	# The game sets level.gamemode right after adding the level.
	_connect_gamemode.call_deferred()


func _connect_gamemode() -> void:
	var level := get_parent()
	if level == null or not "gamemode" in level or level.gamemode == null:
		return
	if hostage_spots.size() < 2 and duffel_spots.size() < 2:
		return
	var gamemode = level.gamemode
	gamemode.phase_started.connect(func(_previous: int) -> void:
		if gamemode.current_phase != GamemodeManager.PHASE.PREGAME:
			return
		if hostage_spots.size() > 1 and level.hostage_spawnpoint:
			level.hostage_spawnpoint.global_transform = level.global_transform * hostage_spots.pick_random()
		if duffel_spots.size() > 1 and level.duffel_spawnpoint:
			level.duffel_spawnpoint.global_transform = level.global_transform * duffel_spots.pick_random())
