@tool
extends RefCounted
## A map.json being edited: reading, writing, the lobby presets and the ready-made looks.
## Keys the editor doesn't know are kept as they are.

const Common := preload("loader_common.gd")
const MapEnvironment := preload("loader_environment.gd")

const MAX_BYTES := 64 * 1024
const MAX_NAME := 48
const MAX_DESCRIPTION := 512
const MAX_PRESETS := 16
const MAX_PRESET_NAME := 32
## What a lobby preset can change.
const PRESET_KEYS: Array[String] = ["lighting", "date", "date_verbose", "starting_time", "occlusion"]

## Ready-made looks to start from, mostly the values of the loader's presets for the game's own maps.
const LOOKS := {
	"Day": {"starting_time": 50400, "lighting": {"environment": "district", "sun_color": "#fff4e0", "sun_energy": 1.5, "sun_height": 55, "ambient_light_energy": 3}},
	"Sunset": {"starting_time": 68400, "lighting": {"environment": "district", "sun_color": "#ff9a52", "sun_height": 12, "sun_energy": 1.8,
		"fog_light_color": "#c79a7a", "ambient_light_energy": 2.4}},
	"Overcast": {"starting_time": 50400, "lighting": {"environment": "sprawl", "sun_color": "#dde3ea", "sun_energy": 0.9, "sun_height": 35,
		"ambient_light_color": "#aeb6be", "ambient_light_energy": 1.7, "ambient_light_sky_contribution": 0.3,
		"fog_enabled": true, "fog_light_color": "#8f979d", "fog_density": 0.35, "fog_depth_begin": 20, "fog_depth_end": 200, "fog_sky_affect": 0.2,
		"sky": {"sky_day": "#7d868f", "horizon_day": "#a9b0b5", "cloud_color": "#c3c8cc", "cloud_density": 2.2, "sun_strength": 0}}},
	"Fog": {"starting_time": 32400, "lighting": {"environment": "district", "fog_enabled": true, "fog_light_color": "#a09d96",
		"fog_density": 1, "fog_depth_begin": 3, "fog_depth_end": 34, "fog_sky_affect": 1, "ambient_light_energy": 3}},
	"Night": {"starting_time": 82800, "lighting": {"environment": "firm_night", "sun_color": "#8fa3cf", "sun_energy": 1.0, "sun_height": 42,
		"ambient_light_source": 2, "ambient_light_color": "#5a6688", "ambient_light_energy": 2.5,
		"fog_light_color": "#1c2233", "fog_density": 0.6, "fog_depth_begin": 20, "fog_depth_end": 240}},
	"Red sky": {"starting_time": 66600, "lighting": {"environment": "sprawl", "sun_color": "#ff7a5c", "sun_energy": 2.1, "sun_height": 20,
		"ambient_light_color": "#a87470", "ambient_light_energy": 2.2, "fog_enabled": true, "fog_light_color": "#6a1f1c",
		"fog_density": 0.3, "fog_depth_begin": 25, "fog_depth_end": 230, "fog_sky_affect": 0.2,
		"sky": {"sky_day": "#4a0c10", "horizon_day": "#a3201a", "cloud_color": "#5e1216", "cloud_density": 1.6}}},
}

var data := {}
var path := ""
var error := ""


## Leaves the data alone if the file can't be read, so it can't be overwritten by accident.
func open(file_path: String) -> bool:
	var text := FileAccess.get_file_as_string(file_path)
	var parser := JSON.new()
	if parser.parse(text) != OK:
		error = "%s isn't valid JSON, line %d: %s" % [file_path, parser.get_error_line() + 1, parser.get_error_message()]
		return false
	if not parser.data is Dictionary:
		error = "%s doesn't hold a JSON object." % file_path
		return false
	data = parser.data
	path = file_path
	_full_names(data)
	for preset in presets():
		_full_names(preset)
	return true


## The loader's short names ("fog_color") become the full ones, which win if both are there.
static func _full_names(holder: Variant) -> void:
	if not holder is Dictionary or not holder.get("lighting") is Dictionary:
		return
	var lighting: Dictionary = holder.lighting
	for short: String in MapEnvironment.SHORT_NAMES:
		if lighting.has(short):
			var full: String = MapEnvironment.SHORT_NAMES[short]
			if not lighting.has(full):
				lighting[full] = lighting[short]
			lighting.erase(short)


func save(file_path: String) -> bool:
	var text := JSON.stringify(_tidy(data), "\t", false) + "\n"
	if text.to_utf8_buffer().size() > MAX_BYTES:
		error = "The file would be over 64 KB, which the loader ignores."
		return false
	if FileAccess.file_exists(file_path):
		DirAccess.copy_absolute(file_path, file_path + ".bak")
	var file := FileAccess.open(file_path, FileAccess.WRITE)
	if file == null:
		error = "Can't write %s (%s)." % [file_path, error_string(FileAccess.get_open_error())]
		return false
	file.store_string(text)
	path = file_path
	return true


## Whole numbers without ".0", and empty entries left out.
static func _tidy(value: Variant) -> Variant:
	if value is float and is_equal_approx(value, roundf(value)):
		return int(roundf(value))
	if value is float:
		return snappedf(value, 0.001)
	if value is Array:
		return value.map(_tidy)
	if value is Dictionary:
		var out := {}
		for key in value:
			if not (value[key] is String and value[key].is_empty()) and not (value[key] is Dictionary and value[key].is_empty()):
				out[key] = _tidy(value[key])
		return out
	return value


# ------------------------------------------------------------------ presets

func presets() -> Array:
	var list: Variant = data.get("presets")
	return list if list is Array else []


## Where `key` of preset `index` is changed. The first preset is the map as it is, unless it has its own.
func holder(index: int, key: String) -> Dictionary:
	var list := presets()
	if index < 0 or index >= list.size() or index == 0 and not list[0].has(key):
		return data
	return list[index]


## What preset `index` looks like: what it doesn't set comes from the rest of map.json.
func effective(index: int) -> Dictionary:
	var info := data.duplicate(true)
	var list := presets()
	if index >= 0 and index < list.size():
		for key in PRESET_KEYS:
			if list[index].has(key):
				info[key] = list[index][key]
	return info


## The lighting to change for preset `index`. A preset's lighting replaces the whole block, so a new one
## starts as a copy of what it shows now.
func lighting_to_change(index: int) -> Dictionary:
	var target := holder(index, "lighting")
	if target != data and not target.has("lighting"):
		target.lighting = data.get("lighting", {}).duplicate(true)
	if not target.get("lighting") is Dictionary:
		target.lighting = {}
	return target.lighting


func add_preset(name: String) -> int:
	if not data.get("presets") is Array:
		data.presets = [{"name": "Day"}]
	if data.presets.size() >= MAX_PRESETS:
		return data.presets.size() - 1
	data.presets.append({"name": name.left(MAX_PRESET_NAME)})
	return data.presets.size() - 1


func remove_preset(index: int) -> void:
	if index <= 0 or index >= presets().size():
		return  # the first is the map as it is
	data.presets.remove_at(index)
	if data.presets.size() == 1 and data.presets[0].keys() == ["name"]:
		data.erase("presets")


func apply_look(index: int, look: String) -> void:
	var values: Dictionary = LOOKS[look].duplicate(true)
	var lighting := lighting_to_change(index)
	# Where the sun comes from and how far shadows go belong to the map, not the time of day.
	for key in ["sun_direction", "shadow_distance"]:
		if lighting.has(key):
			values.lighting[key] = lighting[key]
	var target := holder(index, "lighting")
	target.lighting = values.lighting
	holder(index, "starting_time").starting_time = values.starting_time
	if target != data:
		target.starting_time = values.starting_time
