@tool
extends RefCounted
## The sun from map.json, copied from the Custom Map Loader's level_lighting.gd. Change it there first.

const Common := preload("loader_common.gd")

const SUN_KEYS: Array[String] = ["sun_color", "sun_energy", "sun_height", "sun_direction", "shadow_distance"]
const SUN_ENERGY_RANGE := [0.0, 32.0]
const SUN_HEIGHT_RANGE := [-90.0, 90.0]
const SUN_DIRECTION_RANGE := [-360.0, 360.0]
const SHADOW_DISTANCE_RANGE := [0.0, 1000.0]


## The sun of a map that brings none.
static func make_sun(lighting: Dictionary) -> DirectionalLight3D:
	var sun := DirectionalLight3D.new()
	sun.name = "spml_sun"
	sun.light_color = Color("#fff4e0")
	sun.light_energy = 1.2
	sun.rotation_degrees = Vector3(-40, 0, 0)
	sun.shadow_enabled = true
	sun.directional_shadow_max_distance = 40.0
	set_sun(sun, lighting)
	return sun


## Changes only what `lighting` sets. A value that can't be read keeps the sun's own.
static func set_sun(sun: DirectionalLight3D, lighting: Dictionary) -> void:
	if lighting.has("sun_color"):
		sun.light_color = Common.color(lighting.sun_color, sun.light_color)
	if lighting.has("sun_energy"):
		sun.light_energy = Common.clamped_number(lighting.sun_energy, sun.light_energy, SUN_ENERGY_RANGE)
	if lighting.has("sun_height") or lighting.has("sun_direction"):
		var angles := sun.rotation_degrees
		sun.rotation_degrees = Vector3(
			-Common.clamped_number(lighting.get("sun_height"), -angles.x, SUN_HEIGHT_RANGE),
			Common.clamped_number(lighting.get("sun_direction"), angles.y, SUN_DIRECTION_RANGE),
			0.0)
	if lighting.has("shadow_distance"):
		sun.directional_shadow_max_distance = Common.clamped_number(lighting.shadow_distance, sun.directional_shadow_max_distance, SHADOW_DISTANCE_RANGE)
