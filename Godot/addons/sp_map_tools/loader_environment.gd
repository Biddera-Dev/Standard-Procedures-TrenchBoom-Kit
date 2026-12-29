@tool
extends RefCounted
## A copy of the Custom Map Loader's environment.gd, for the map.json preview. Change it there first.
##
## Makes the Environment of a .map map (a copy of a built-in map's) or of a pack with presets (a copy of
## its own), changed by map.json "lighting".
## The settings have the game's (Godot's) own names, so values can be copied from its .tres files.

const Common := preload("loader_common.gd")

## Sky and post-processing to start from; map.json "environment" picks one.
const ENVIRONMENTS := {
	"street": "res://levels/maps/street/env_street.tres",
	"district": "res://levels/maps/district/district_environment.tres",
	"firm": "res://levels/maps/firm/firm_environment.tres",
	"firm_day": "res://levels/maps/firm/firm_environment_day.tres",
	"firm_night": "res://levels/maps/firm/firm_environment_night.tres",
	"showers": "res://levels/maps/showers/showers_environment.tres",
	"sprawl": "res://levels/maps/sprawl/sprawl_environment.tres",
}
const DEFAULT_ENVIRONMENT := "street"

## Environment properties map.json "lighting" can set. Numbers have their limits; true/false and
## colours have an empty list. Resources and the canvas and camera feed backgrounds aren't offered.
const PROPERTIES := {
	"background_mode": [0, 2], "background_color": [], "background_energy_multiplier": [0, 16],
	"sky_custom_fov": [0, 179],
	"ambient_light_source": [0, 3], "ambient_light_color": [], "ambient_light_sky_contribution": [0, 1],
	"ambient_light_energy": [0, 32], "reflected_light_source": [0, 2],
	"tonemap_mode": [0, 4], "tonemap_exposure": [0, 16], "tonemap_white": [1, 32],
	"tonemap_agx_white": [2, 32], "tonemap_agx_contrast": [1, 4],
	"ssr_enabled": [], "ssr_max_steps": [32, 512], "ssr_fade_in": [0, 16], "ssr_fade_out": [0, 16],
	"ssr_depth_tolerance": [0.01, 128],
	"ssao_enabled": [], "ssao_radius": [0.01, 16], "ssao_intensity": [0, 16], "ssao_power": [0, 16],
	"ssao_detail": [0, 5], "ssao_horizon": [0, 1], "ssao_sharpness": [0, 1], "ssao_light_affect": [0, 1],
	"ssao_ao_channel_affect": [0, 1],
	"ssil_enabled": [], "ssil_radius": [0.01, 16], "ssil_intensity": [0, 16], "ssil_sharpness": [0, 1],
	"ssil_normal_rejection": [0, 1],
	"sdfgi_enabled": [], "sdfgi_use_occlusion": [], "sdfgi_read_sky_light": [], "sdfgi_bounce_feedback": [0, 1.99],
	"sdfgi_cascades": [1, 8], "sdfgi_min_cell_size": [0.01, 64], "sdfgi_y_scale": [0, 2], "sdfgi_energy": [0, 16],
	"sdfgi_normal_bias": [0, 16], "sdfgi_probe_bias": [0, 16],
	"glow_enabled": [], "glow_levels/1": [0, 64], "glow_levels/2": [0, 64], "glow_levels/3": [0, 64],
	"glow_levels/4": [0, 64], "glow_levels/5": [0, 64], "glow_levels/6": [0, 64], "glow_levels/7": [0, 64],
	"glow_normalized": [], "glow_intensity": [0, 8], "glow_strength": [0, 2], "glow_mix": [0, 1],
	"glow_bloom": [0, 1], "glow_blend_mode": [0, 4], "glow_hdr_threshold": [0, 4], "glow_hdr_scale": [0, 4],
	"glow_hdr_luminance_cap": [0, 256],
	"fog_enabled": [], "fog_mode": [0, 1], "fog_light_color": [], "fog_light_energy": [0, 16],
	"fog_sun_scatter": [0, 4], "fog_density": [0, 10], "fog_aerial_perspective": [0, 1], "fog_sky_affect": [0, 1],
	"fog_height": [-4096, 4096], "fog_height_density": [-16, 16], "fog_depth_curve": [0.01, 16],
	"fog_depth_begin": [0, 4096], "fog_depth_end": [0, 4096],
	"volumetric_fog_enabled": [], "volumetric_fog_density": [0, 1], "volumetric_fog_albedo": [],
	"volumetric_fog_emission": [], "volumetric_fog_emission_energy": [0, 1024], "volumetric_fog_gi_inject": [0, 16],
	"volumetric_fog_anisotropy": [-0.9, 0.9], "volumetric_fog_length": [0.01, 1024],
	"volumetric_fog_detail_spread": [0.5, 6], "volumetric_fog_ambient_inject": [0, 16],
	"volumetric_fog_sky_affect": [0, 1], "volumetric_fog_temporal_reprojection_enabled": [],
	"volumetric_fog_temporal_reprojection_amount": [0.5, 0.99],
	"adjustment_enabled": [], "adjustment_brightness": [0, 8], "adjustment_contrast": [0, 8],
	"adjustment_saturation": [0, 8],
}
## The loader's older, shorter names. The full name wins if a map.json has both.
const SHORT_NAMES := {
	"ambient_color": "ambient_light_color", "ambient_energy": "ambient_light_energy", "fog": "fog_enabled",
	"fog_color": "fog_light_color", "fog_end": "fog_depth_end", "fog_sky": "fog_sky_affect",
}

## Settings of the built-in maps' sky shader (addons/skies/shader/main.gdshader) that map.json
## "lighting.sky" can set.
## The shader divides by cloud_density, so that one can't be 0.
const SKY_COLORS: Array[String] = [
	"sky_day", "horizon_day", "sky_sunset", "horizon_sunset", "sky_night", "horizon_night", "cloud_color", "sun_color",
]
const SKY_NUMBERS := {
	"day_night_mix": [-1, 1], "horizon_exponent": [0.01, 64], "sunset_amount_exponent": [0.01, 64],
	"night_amount_exponent": [0.01, 64], "cloud_density": [0.01, 5], "cloud_depth": [0, 64],
	"cloud_shape_exponent": [0.01, 64], "cloud_occlude_exponent": [0.01, 64], "sun_scale": [0, 1],
	"sun_strength": [0, 1000],
}
const SKY_PAIRS := {"cloud_tiling": [-64, 64], "wind_speed": [-64, 64]}
const SKY_SWITCHES: Array[String] = ["use_directional_light"]

const COLOR_CORRECTION := "adjustment_color_correction"
const MAX_GRADIENT_POINTS := 16
## "lighting" keys used by map_level_builder.gd or below, not Environment properties.
const OTHER_KEYS: Array[String] = [
	"environment", "sky", COLOR_CORRECTION,
	"sun_color", "sun_energy", "sun_height", "sun_direction", "shadow_distance",
]


## map.json's "lighting", with the environment's name if it's in the older top-level key.
static func own_lighting(info: Dictionary) -> Dictionary:
	var lighting: Dictionary = info.lighting.duplicate() if info.get("lighting") is Dictionary else {}
	if not lighting.has("environment") and info.has("environment"):
		lighting.environment = info.environment
	return lighting


## The same for a .map, which always starts from a built-in environment.
static func lighting_of(info: Dictionary) -> Dictionary:
	var lighting := own_lighting(info)
	if not lighting.has("environment"):
		lighting.environment = DEFAULT_ENVIRONMENT
	return lighting


## `info` is the map's map.json. The game's own resources are never changed, only copies of them.
static func make(info: Dictionary) -> Environment:
	return make_from(load(ENVIRONMENTS[DEFAULT_ENVIRONMENT]), lighting_of(info))


## A copy of the built-in environment `lighting` names, or of `own`, with its settings applied.
static func make_from(own: Environment, lighting: Dictionary) -> Environment:
	var ignored := PackedStringArray()
	if lighting.has("environment"):
		var base_name := str(lighting.environment)
		if ENVIRONMENTS.has(base_name):
			own = load(ENVIRONMENTS[base_name])
		else:
			ignored.append("environment \"%s\"" % base_name)
	var environment: Environment = own.duplicate()
	ignored.append_array(apply(environment, lighting))
	if not ignored.is_empty():
		push_warning("%s map.json lighting: ignored %s" % [Common.LOG, Common.clean_text(", ".join(ignored), 300, true)])
	return environment


## Changes `environment` and returns the settings it couldn't use.
static func apply(environment: Environment, lighting: Dictionary) -> PackedStringArray:
	var ignored := PackedStringArray()
	var values := {}
	for key: String in lighting:
		var property: String = SHORT_NAMES.get(key, key)
		if PROPERTIES.has(property):
			if property == key or not lighting.has(property):
				values[property] = lighting[key]
		elif key not in OTHER_KEYS:
			ignored.append(key)
	# In the order of PROPERTIES, whatever the order in map.json: a new fog_mode resets fog_density.
	for property: String in PROPERTIES:
		if values.has(property):
			var current: Variant = environment.get(property)
			var value: Variant = _value(values[property], current, PROPERTIES[property])
			if value != current:
				environment.set(property, value)
	# The game switches SSAO on and off itself, by the player's graphics setting (level.gd).
	if not Common.to_bool(lighting.get("ssao_enabled"), true):
		environment.ssao_intensity = 0.0
	if lighting.has("sky"):
		ignored.append_array(_apply_sky(environment, lighting.sky))
	if lighting.has(COLOR_CORRECTION) and not _apply_color_correction(environment, lighting[COLOR_CORRECTION]):
		ignored.append(COLOR_CORRECTION)
	return ignored


static func _apply_sky(environment: Environment, settings: Variant) -> PackedStringArray:
	if not settings is Dictionary or environment.sky == null or not environment.sky.sky_material is ShaderMaterial:
		return PackedStringArray(["sky"])
	var ignored := PackedStringArray()
	var material: ShaderMaterial = environment.sky.sky_material.duplicate()
	for key: String in settings:
		var value: Variant = settings[key]
		var current: Variant = material.get_shader_parameter(key)
		if key in SKY_COLORS:
			material.set_shader_parameter(key, _value(value, current if current is Color else Color.WHITE, []))
		elif key in SKY_SWITCHES:
			material.set_shader_parameter(key, _value(value, current if current is bool else true, []))
		elif SKY_NUMBERS.has(key):
			material.set_shader_parameter(key, _value(value, float(current) if current != null else 1.0, SKY_NUMBERS[key]))
		elif SKY_PAIRS.has(key):
			var pair: Vector2 = current if current is Vector2 else Vector2.ONE
			var parts := Common.number_list(value)
			if parts.size() == 2:
				pair = Vector2(_value(parts[0], pair.x, SKY_PAIRS[key]), _value(parts[1], pair.y, SKY_PAIRS[key]))
			material.set_shader_parameter(key, pair)
		else:
			ignored.append("sky." + key)
	environment.sky = environment.sky.duplicate()
	environment.sky.sky_material = material
	return ignored


## The built-in maps tint their picture with a gradient from black to white with a colour between.
## map.json gives it as in their .tres files: {"offsets": [0, 0.45, 1], "colors": [...]}, or false for none.
static func _apply_color_correction(environment: Environment, value: Variant) -> bool:
	if value is bool and not value:
		environment.adjustment_color_correction = null
		return true
	var texture := environment.adjustment_color_correction as GradientTexture2D
	if not value is Dictionary or texture == null or texture.gradient == null:
		return false
	var colors: Variant = value.get("colors", Array(texture.gradient.colors))
	var offsets: Variant = value.get("offsets", Array(texture.gradient.offsets))
	if not colors is Array or not offsets is Array or colors.size() != offsets.size() \
			or colors.size() < 2 or colors.size() > MAX_GRADIENT_POINTS:
		return false
	var gradient: Gradient = texture.gradient.duplicate()
	var new_colors := PackedColorArray()
	var new_offsets := PackedFloat32Array()
	for i in colors.size():
		new_colors.append(colors[i] if colors[i] is Color else Common.color(colors[i], Color.WHITE))
		new_offsets.append(Common.clamped_number(offsets[i], float(i) / (colors.size() - 1), [0.0, 1.0]))
	gradient.offsets = new_offsets
	gradient.colors = new_colors
	texture = texture.duplicate()
	texture.gradient = gradient
	environment.adjustment_color_correction = texture
	return true


## `value` from map.json as the same type as `current`, which is kept if it can't be read.
static func _value(value: Variant, current: Variant, limits: Array) -> Variant:
	if current is bool:
		return Common.to_bool(value, current)
	if current is Color:
		return Common.color(value, current)
	var number := Common.clamped_number(value, current, limits)
	return roundi(number) if current is int else number
