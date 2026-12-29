@tool
extends "map_sync.gd"
## The other direction of map_sync.gd: writes what was changed in the level scene back to the .map.
##
## plan() compares the scene with the .map and changes nothing. write() then edits the .map. Both only
## look at the nodes a sync fills (items()), so what goes into the .map is what a sync puts back.
##
## Every node a sync filled remembers its entity (ENTITY_META). So a change made in Godot can be told
## from one made in TrenchBroom since:
## - node changed, entity still in the .map: the entity is updated, only the properties that differ
## - node without an entity, or a moved copy of one: a new entity
## - entity that had a node, but no longer does: removed from the .map
## - entity the last sync didn't have: left alone, it was added in TrenchBroom
## - node changed and its entity changed or gone too: a conflict, reported and not written
## A scene that wasn't synced with this .map by this version is matched by place instead, and nothing
## is removed from the .map.

## Rotation means nothing for these.
const NO_FACING: Array[String] = ["light", "ambient_sound"]
## These have "angles" in CustomMapLoader.fgd, the others "angle".
const AIMED: Array[String] = ["level_camera", "security_camera"]
## The game uses one of these, so more in the .map don't mean something is missing in the scene.
const SINGLE: Array[String] = ["level_camera", "hostage_depot", "duffel_depot", "wallet_spawnpoint"]

## What write() will do, one line each.
var changes: Array[String] = []
## Changes that can't be written. A sync would undo them.
var conflicts: Array[String] = []
## The scene was synced with this .map before, so removed nodes can be told from new entities.
var known := false
## Entities that are in the .map but not in the scene.
var not_in_scene := 0

var _file: MapFile
## key -> indexes in _file.entities
var _pool := {}
## index in _file.entities -> the item that has it
var _claims := {}
var _new: Array[Dictionary] = []
var _updates := {}
var _removed := []
var _object_paths := {}


## or_new: map_path may be a file that doesn't exist yet. Returns false on a fatal error (see warnings).
func plan(map_path: String, level_root: Node3D, or_new := false) -> bool:
	root = level_root
	if not _is_level():
		return false
	_file = MapFile.new()
	if not _file.open(map_path, or_new):
		warnings.append(_file.error)
		return false
	_object_paths = _object_list()
	for i in _file.entities.size():
		var props: Dictionary = _file.entities[i].props
		if props.get("classname", "") in POINT_ENTITIES:
			var key := entity_key(props)
			if not _pool.has(key):
				_pool[key] = []
			_pool[key].append(i)
	var synced: Dictionary = root.get_meta(SYNCED_META, {})
	known = root.has_meta(SYNCED_META) and (synced.is_empty() or synced.keys().any(func(key: String) -> bool: return _pool.has(key)))

	var all := items()
	if known:
		_match_by_stamp(all)
		_find_removed(synced)
	else:
		_match_by_place(all)
	_find_changes()
	_note_the_rest()
	return true


# ------------------------------------------------------------------ which node is which entity

func _match_by_stamp(all: Array[Dictionary]) -> void:
	var waiting: Array[Dictionary] = []
	var replaced := {}  # classname -> its nodes that have no entity of their own
	var woken := {}
	for extra in [false, true]:
		for item in all:
			var base: Dictionary = item.base
			if base.get("extra", false) != extra:
				continue
			var props: Dictionary = base.get("props", {})
			if base.is_empty():
				_new.append(item)
				woken[item.class] = true
			elif props.get("classname", "") != item.class:
				# The map has none of these, so this is the template's node or on the other team's spawn.
				if _same_place(item, base.xform):
					if not replaced.has(item.class):
						replaced[item.class] = []
					replaced[item.class].append(item)
				else:
					waiting.append(item)
					woken[item.class] = true
			else:
				var with: Array = _pool.get(entity_key(props), [])
				var free := with.filter(func(index: int) -> bool: return not _claims.has(index))
				var touched := _is_changed(item, props)
				if free.size():
					_claims[free[0]] = item
				elif with.is_empty():
					if touched:
						conflicts.append("%s was changed here, but its %s was also changed or removed in the .map" % [_label(item), item.class])
				elif touched or not (extra or _same_place(item, _claims[with[0]].xform)):
					_new.append(item)
	# With its own spawns in the .map, a team no longer uses the other team's: write all of them.
	for item in all:
		if item in waiting or (item.class in SPAWN_HOLDERS.values() and woken.has(item.class) and item in replaced.get(item.class, [])):
			if not _new.any(func(other: Dictionary) -> bool: return other.class == item.class and _same_place(item, other.xform)):
				_new.append(item)


func _match_by_place(all: Array[Dictionary]) -> void:
	var by_class := {}
	for classname in POINT_ENTITIES:
		by_class[classname] = {"items": [], "entities": []}
	for item in all:
		by_class[item.class].items.append(item)
	for i in _file.entities.size():
		var classname := str(_file.entities[i].props.get("classname", ""))
		if by_class.has(classname):
			by_class[classname].entities.append(i)
	var written := []
	for classname in POINT_ENTITIES:
		var left: Array = by_class[classname].items
		var free: Array = by_class[classname].entities
		if classname in SPAWN_HOLDERS.values():
			var others := written.duplicate()
			for other in SPAWN_HOLDERS.values():
				if other != classname and by_class[other].entities.size():
					others.append_array(by_class[other].items)
			if free.is_empty() and left.all(func(item: Dictionary) -> bool: return others.any(func(other: Dictionary) -> bool: return _same_place(item, other.xform))):
				continue  # the fallback spawns of a sync
			written.append_array(left)
		for test in [_is_grouped, _at_entity, _is_named, _is_kind]:
			var unmatched := []
			for item in left:
				var hit := -1
				for index in free:
					if test.call(item, _file.entities[index].props):
						hit = index
						break
				if hit >= 0:
					_claims[hit] = item
					free.erase(hit)
				elif test != _at_entity or not (_repeats(item) or _is_default(item)):
					unmatched.append(item)
			left = unmatched
		for item in left:
			if not _new.any(func(other: Dictionary) -> bool: return _is_twin(item, other)):
				_new.append(item)


func _at_entity(item: Dictionary, props: Dictionary) -> bool:
	return _is_kind(item, props) and _same_place(item, kit_transform(item.class, props))


## An object in the respawner its entity names. Two respawners can have the same object in one place.
func _is_grouped(item: Dictionary, props: Dictionary) -> bool:
	if item.class != "object_spawn" or not _at_entity(item, props):
		return false
	var group := str(props.get("respawner", "")).strip_edges().validate_node_name()
	return item.name.begins_with("object_respawner") if group.is_empty() else group == item.name


## The overview camera of an empty level.
static func _is_default(item: Dictionary) -> bool:
	return item.class == "level_camera" and item.xform.is_equal_approx(Transform3D.IDENTITY)


func _is_named(item: Dictionary, props: Dictionary) -> bool:
	return item.class == "security_camera" and str(props.get("camera_name", "")).validate_node_name() == item.name


func _is_kind(item: Dictionary, props: Dictionary) -> bool:
	match item.class:
		"door":
			return _door_type(props) == item.kind
		"object_spawn":
			return _object_paths.get(str(props.get("object_id", "")).strip_edges(), "") == _object_paths.get(item.kind)
	return true


## An extra slot, in the same place as a node that already has the entity.
func _repeats(item: Dictionary) -> bool:
	for index in _claims:
		if _is_twin(item, _claims[index]):
			return true
	return false


## The same thing in the same place. Objects in different respawners are two objects.
func _is_twin(a: Dictionary, b: Dictionary) -> bool:
	return a.class == b.class and a.kind == b.kind and (a.class != "object_spawn" or a.name == b.name) and _same_place(a, b.xform)


func _same_place(item: Dictionary, xform: Transform3D) -> bool:
	if item.xform.origin.distance_to(xform.origin) > 0.0005:
		return false
	return item.class in NO_FACING or _same_facing(item.xform, xform)


static func _same_facing(a: Transform3D, b: Transform3D) -> bool:
	var one := a.basis.orthonormalized()
	var two := b.basis.orthonormalized()
	return one.x.distance_to(two.x) < 0.0005 and one.y.distance_to(two.y) < 0.0005 and one.z.distance_to(two.z) < 0.0005


# ------------------------------------------------------------------ what is different

func _is_changed(item: Dictionary, props: Dictionary) -> bool:
	return not _difference(item, props).is_empty() or item.name != item.base.get("name", item.name)


func _find_removed(synced: Dictionary) -> void:
	for key in synced:
		var with: Array = _pool.get(key, [])
		var free := with.filter(func(index: int) -> bool: return not _claims.has(index))
		for i in clampi(int(synced[key]) - (with.size() - free.size()), 0, free.size()):
			_removed.append(free[i])


func _find_changes() -> void:
	for item in _claims.values() + _new:
		if item.class == "ambient_sound" and _sound_path(item.node).is_empty():
			conflicts.append("%s has no sound file of the game's, so a .map can't have it. Move it out of %s" % [_label(item), _path(item.node.get_parent())])
			_new.erase(item)

	# The new entities' properties: those of the node it was copied from, then what differs.
	for item in _new:
		var from: Dictionary = item.base.get("props", {})
		item.props = from.duplicate() if from.get("classname", "") == item.class else {}
		item.props.erase("_tb_group")
		_apply(item.props, _difference(item, item.props))
		item.props.classname = item.class
	for index in _claims:
		var item: Dictionary = _claims[index]
		item.props = _file.entities[index].props.duplicate()
		_apply(item.props, _difference(item, item.props))
	_group_objects()

	for index in _claims:
		var item: Dictionary = _claims[index]
		var before: Dictionary = _file.entities[index].props
		var update := {}
		for key in item.props:
			if not before.has(key) or before[key] != item.props[key]:
				update[key] = item.props[key]
		for key in before:
			if not item.props.has(key):
				update[key] = null
		if update.is_empty():
			continue
		_updates[index] = update
		var what := PackedStringArray()
		for key in update:
			if update[key] != null:
				what.append("%s %s" % [key, update[key]])
		changes.append("changed %s: %s" % [_label(item), ", ".join(what)])
		if _file.entities[index].linked:
			warnings.append("%s is in a linked group in TrenchBroom. Only this copy is changed, and TrenchBroom can undo that when you edit the group." % _label(item))
	for item in _new:
		changes.append("added   %s: %s at %s" % [_label(item), item.class, item.props.origin])
	for index in _removed:
		var props: Dictionary = _file.entities[index].props
		changes.append("removed %s at %s" % [props.classname, props.get("origin", "0 0 0")])
	for item in _new + _updates.keys().map(func(index: int) -> Dictionary: return _claims[index]):
		if not item.class in NO_FACING and not item.xform.basis.get_scale().abs().is_equal_approx(Vector3.ONE):
			warnings.append("%s is scaled. A .map can't store that." % _label(item))


static func _apply(props: Dictionary, difference: Dictionary) -> void:
	for key in difference:
		if difference[key] == null:
			props.erase(key)
		else:
			props[key] = difference[key]


## The properties that must change for props to describe the item: {key: value, or null to remove it}.
## Respawner groups are left to _group_objects(). props is {} for a new entity.
func _difference(item: Dictionary, props: Dictionary) -> Dictionary:
	var result := {}
	var is_new := props.is_empty()
	var was := Transform3D.IDENTITY if is_new else kit_transform(item.class, props)
	if is_new or item.xform.origin.distance_to(was.origin) > 0.0005:
		var origin: Vector3 = item.xform.origin
		origin.y -= RAISED_ABOVE_FLOOR.get(item.class, 0.0)
		origin *= INVERSE_SCALE
		result.origin = "%s %s %s" % [_text(origin.z), _text(origin.x), _text(origin.y)]
	if not item.class in NO_FACING and (is_new or not _same_facing(item.xform, was)):
		var basis: Basis = item.xform.basis.orthonormalized()
		if item.class in FACES_PLUS_Z:
			basis = basis.rotated(Vector3.UP, -PI)
		var euler := basis.get_euler(EULER_ORDER_YXZ)
		var pitch := rad_to_deg(-euler.x)
		var yaw := _text(fposmod(snappedf(rad_to_deg(euler.y) - 180.0, 0.0001), 360.0))
		var roll := rad_to_deg(-euler.z)
		if item.class in AIMED or props.has("angles") or absf(pitch) > 0.01 or absf(roll) > 0.01:
			result.angles = "%s %s %s" % [_text(pitch), yaw, _text(roll)]
			if props.has("angle"):
				result.angle = null
		else:
			result.angle = yaw
		if props.has("mangle"):
			result.mangle = null

	var node: Node3D = item.node
	match item.class:
		"capture_point":
			var spawn: bool = node.get("use_as_spawn") != false
			if is_new or spawn != (str(props.get("use_as_spawn", "1")).strip_edges() != "0"):
				result.use_as_spawn = "1" if spawn else "0"
		"security_camera":
			var had: String = item.base.get("name", str(props.get("camera_name", "")).validate_node_name())
			var numbered: bool = item.base.is_empty() and item.name.begins_with(had + "_" if had else "camera_")
			if is_new or (item.name != had and not numbered):
				result.camera_name = item.name
		"light":
			var color: Color = node.light_color
			var old := _color(props.get("color", "#fff2d0"), Color(1, 0.95, 0.82))
			if is_new or maxf(absf(color.r - old.r), maxf(absf(color.g - old.g), absf(color.b - old.b))) > 0.003:
				result.color = "%d %d %d" % [color.r8, color.g8, color.b8]
			_number_difference(result, props, "energy", node.light_energy, 1.5)
			_number_difference(result, props, "distance", node.omni_range, 6.0)
			if is_new or node.shadow_enabled != (str(props.get("shadows", "0")) == "1"):
				result.shadows = "1" if node.shadow_enabled else "0"
		"ambient_sound":
			var sound := _sound_path(node)
			if is_new or (not sound.is_empty() and sound != str(props.get("sound", ""))):
				result.sound = sound
			_number_difference(result, props, "volume", node.volume_db, -12.0)
			_number_difference(result, props, "distance", node.max_distance, 30.0)
		"door":
			if is_new or _door_type(props) != item.kind:
				result.door_type = item.kind
		"object_spawn":
			if is_new or not _is_kind(item, props):
				result.object_id = item.kind
	return result


func _number_difference(result: Dictionary, props: Dictionary, key: String, value: float, fallback: float) -> void:
	if props.is_empty() or absf(value - _number(props.get(key, fallback), fallback)) > 0.0005:
		result[key] = _text(value)


## "128", "-0.5": at most 4 decimals, like the numbers TrenchBroom writes.
static func _text(value: float) -> String:
	var rounded := snappedf(value, 0.0001)
	if absf(rounded - roundf(rounded)) < 0.002:
		return str(int(roundf(rounded)))
	return String.num(rounded, 4)


static func _door_type(props: Dictionary) -> String:
	var door_type := str(props.get("door_type", "firm_door_1")).strip_edges()
	return door_type if DOORS.has(door_type) else "firm_door_1"


## The player's sound file, or "" if it has none a .map can name.
static func _sound_path(player: AudioStreamPlayer3D) -> String:
	var path := player.stream.resource_path if player.stream else ""
	return path if path.begins_with("res://") and not path.contains("::") else ""


## Sets "respawner" and "respawn_all" of the object_spawn items from the respawner they are under.
func _group_objects() -> void:
	var respawners := {}
	for item in _claims.values() + _new:
		if item.class == "object_spawn":
			var respawner: Node = item.node.get_parent()
			if not respawners.has(respawner):
				respawners[respawner] = []
			respawners[respawner].append(item)
	for respawner in respawners:
		var members: Array = respawners[respawner]
		for item in members:
			var group := str(item.props.get("respawner", "")).strip_edges()
			var stays: bool = item.name == item.base.get("name", "") if known else group.validate_node_name() == item.name
			if members.size() > 1:
				if not stays or group.is_empty():
					item.props.respawner = item.name
			elif not stays and (known or not group.is_empty() or _new.has(item)):
				if item.name.begins_with("object_respawner"):
					item.props.erase("respawner")
				else:
					item.props.respawner = item.name
		var one_random := func(item: Dictionary) -> bool: return str(item.props.get("respawn_all", "1")).strip_edges() == "0"
		if respawner.get("respawn_all_children") == true:
			for item in members.filter(one_random):
				item.props.respawn_all = "1"
		elif not members.any(one_random):
			for item in members:
				item.props.respawn_all = "0"


## Warnings about what write() doesn't do.
func _note_the_rest() -> void:
	var missing := {}
	for key in _pool:
		for index in _pool[key]:
			var classname: String = _file.entities[index].props.classname
			if not _claims.has(index) and not index in _removed and not classname in SINGLE:
				missing[classname] = missing.get(classname, 0) + 1
				not_in_scene += 1
	if not_in_scene:
		var parts := PackedStringArray()
		for classname in missing:
			parts.append("%d %s" % [missing[classname], classname])
		warnings.append("In the .map but not in the scene: %s. They stay in the .map, and the sync afterwards adds them to the scene." % ", ".join(parts))

	var elsewhere := PackedStringArray()
	var builder := _find_geometry(root)
	for node in root.find_children("*", "", true, false):
		if builder and builder.is_ancestor_of(node):
			continue
		var home := ""
		if node.scene_file_path in DOORS.values():
			home = "map/doors"
		elif node.scene_file_path == CAPTURE_POINT:
			home = "map/capture_points"
		elif node.scene_file_path == OBJECT_RESPAWNER:
			home = "map/respawners"
		if home and _path(node.get_parent()) != home and not String(node.get_parent().name).begins_with("spml_"):
			elsewhere.append("%s (%s)" % [_path(node), home])
	if elsewhere.size():
		warnings.append("Not written, because a sync only looks in the folder in brackets: %s." % ", ".join(elsewhere))


static func _find_geometry(level: Node) -> Node:
	for node in level.find_children("*", "Node3D", true, false):
		if node is FuncGodotMap:
			return node
	return null


func _label(item: Dictionary) -> String:
	return _path(item.node) if item.node else "%s spot %d (objective_randomizer)" % [item.class.get_slice("_", 0), item.spot + 1]


# ------------------------------------------------------------------ writing

func map_path() -> String:
	return _file.path


## Writes the plan to the .map and remembers the entities in the scene. Sync afterwards, unless there are
## conflicts: a sync would undo those changes.
func write() -> bool:
	if not _file.write(_updates, _removed, _new.map(func(item: Dictionary) -> Dictionary: return item.props)):
		warnings.append(_file.error)
		return false
	var runtime := _randomizer()
	for item in _claims.values() + _new:
		_count_synced(item.props)
		if item.node:
			item.node.set_meta(ENTITY_META, make_stamp(item.node, item.props, item.xform, false))
		elif runtime.has_meta(SYNCED_META):
			var spots: Dictionary = runtime.get_meta(SYNCED_META).duplicate(true)
			var kind: String = item.class.get_slice("_", 0)
			if item.spot < spots.get(kind, []).size():
				spots[kind][item.spot] = item.props
				runtime.set_meta(SYNCED_META, spots)
	root.set_meta(SYNCED_META, _synced)
	return true
