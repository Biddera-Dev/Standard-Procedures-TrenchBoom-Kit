@tool
extends RefCounted
## Writes the TrenchBroom kit's gameplay entities (CustomMapLoader.fgd) from a .map into a level scene
## made from the game's res://levels/level.tscn, for .pck maps.
##
## It does what the Custom Map Loader's map_level_builder.gd does when a .map map is played, but in the
## editor and saved into the scene. It moves the template's existing nodes, such as
## bandit_spawnpoints/spawnpoint_0..7 and level_camera_base, and adds nodes for anything that isn't
## there yet.
##
## Rules:
## - Nodes are never removed. If the scene has more slots than the map has entities (for example
##   8 spawnpoints and 5 bandit_spawnpoint entities), the extra slots reuse the map's positions in turn.
## - A node keeps the entity it had in the last sync. The other slots are filled in map order.
## - Every node remembers its entity (ENTITY_META), so map_writer.gd can write changes made in Godot
##   back to the .map.
## - Running it again updates the same nodes instead of adding copies.
## - Brushes and props are left to FuncGodotMap.
## - New nodes are named like the ones in the built-in levels. Nodes from the first version of this tool
##   (spml_*) are still found and updated.
##
## Used by plugin.gd (editor, with undo) and sync_cli.gd (headless).

const MapFile := preload("map_file.gd")

const LOG := "[sp_map_tools]"

## Metadata on every node a sync fills: {"props": the entity's properties, or {} if the map has none for
## it, "xform": where the sync put it (as kit_transform), "name": its name (objects: their respawner's),
## "extra": true for a slot that repeats an entity another node already has}
const ENTITY_META := "sp_map_entity"
## Metadata on the level: entity_key -> how many of those entities have a node. On objective_randomizer:
## "hostage" / "duffel" -> the properties of its spots.
const SYNCED_META := "sp_map_entities"

## func_godot's StandardProcedures_settings.tres: 64 map units = 1 metre.
const INVERSE_SCALE := 64.0

const SPAWNPOINT := "res://levels/mechanics/spawnpoint.tscn"
const RANDOM_SPAWNPOINT := "res://levels/mechanics/random_spawnpoint.tscn"
const CAPTURE_POINT := "res://levels/mechanics/capture_point.tscn"
const SECURITY_CAMERA := "res://levels/mechanics/security_camera.tscn"
const HOSTAGE_DEPOT := "res://levels/mechanics/hostage_depot.tscn"
const DUFFEL_DEPOT := "res://levels/mechanics/duffel_depot.tscn"
const OBJECT_RESPAWNER := "res://levels/mechanics/object_respawner.tscn"
## Globals.object_list is read from the script's source: the autoload isn't running in the editor.
const GLOBALS_SCRIPT := "res://tools/autoload/globals.gd"
## Scripts the game's respawnable objects extend (they have an "id").
const RESPAWNABLE_SCRIPTS: Array[String] = ["res://objects/physics_object.gd", "res://objects/local_physics_prop.gd"]
const DOORS := {
	"firm_door_1": "res://objects/props/firm/interactable/firm_door_1.tscn",
	"street_door_1": "res://objects/props/street/interactable/street_door_1.tscn",
	"street_apartment_door_1": "res://objects/props/street/interactable/street_apartment_door_1.tscn",
	"sprawl_door_1": "res://objects/props/sprawl/interactable/sprawl_door_1.tscn",
}
const DOOR_FRAME_OFFSET := Transform3D(Basis(Vector3.UP, PI / 2), Vector3(0.5, 0, 0))
## Picks a new hostage / cash spot every round when there are several (like the loader).
const RANDOMIZER_SCRIPT_FILE := "objective_randomizer.gd"

## The kit's point entities, as in map_level_builder.gd.
const POINT_ENTITIES: Array[String] = [
	"bandit_spawnpoint", "police_spawnpoint", "random_spawnpoint",
	"hostage_spawnpoint", "duffel_spawnpoint", "wallet_spawnpoint",
	"hostage_depot", "duffel_depot", "capture_point",
	"level_camera", "security_camera",
	"light", "ambient_sound",
	"object_spawn", "door",
]
const SPAWN_HOLDERS := {
	"bandit_spawnpoints": "bandit_spawnpoint",
	"police_spawnpoints": "police_spawnpoint",
	"random_spawnpoints": "random_spawnpoint",
}
## What a level has before anything is put in it.
const TEMPLATE_CLASSES: Array[String] = [
	"bandit_spawnpoint", "police_spawnpoint", "random_spawnpoint", "level_camera", "security_camera",
	"hostage_spawnpoint", "duffel_spawnpoint", "wallet_spawnpoint", "hostage_depot", "duffel_depot",
]
const FACES_PLUS_Z: Array[String] = ["bandit_spawnpoint", "police_spawnpoint", "random_spawnpoint", "hostage_spawnpoint"]
const RAISED_ABOVE_FLOOR := {"hostage_spawnpoint": 0.25, "duffel_spawnpoint": 0.25, "wallet_spawnpoint": 0.25}

## The scene's root (the Level).
var root: Node3D
## EditorUndoRedoManager, or null to just change the scene (headless).
var undo_redo: Object = null
## What happened, one line each.
var report: Array[String] = []
var warnings: Array[String] = []
var counts := {"moved": 0, "added": 0, "set": 0, "unchanged": 0}
## classname -> Array of {"xform": Transform3D (level space), "props": Dictionary}
var found := {}
var _scene_cache := {}
## Nodes this sync added.
var _added := {}
## Nodes this sync stamped with ENTITY_META, and the new SYNCED_META.
var _stamped := {}
var _synced := {}


# ------------------------------------------------------------------ entry point

## Syncs the .map at map_path into the level scene under level_root. Returns false on a fatal error
## (see warnings). With an undo_redo manager, every change becomes one undoable action.
func sync(map_path: String, level_root: Node3D, editor_undo_redo: Object = null) -> bool:
	root = level_root
	undo_redo = editor_undo_redo
	if not _is_level():
		return false

	var entities := read_map_entities(map_path)
	if entities.is_empty():
		warnings.append("No entities read from %s." % map_path)
		return false
	for classname in POINT_ENTITIES:
		found[classname] = []
	var barriers := 0
	for props in entities:
		var classname := str(props.get("classname", ""))
		if found.has(classname):
			found[classname].append({"xform": kit_transform(classname, props), "props": props})
		elif classname == "func_tdm_barrier":
			barriers += 1
	if barriers:
		warnings.append("%d func_tdm_barrier brush(es) skipped: they need the loader's entity definition. Use func_setup_barrier, or remove the barrier yourself in non-TDM modes." % barriers)

	if undo_redo:
		# Undo in reverse, so exports are cleared before the nodes they point to are removed.
		undo_redo.create_action("Sync kit entities from %s" % map_path.get_file(), UndoRedo.MERGE_DISABLE, root, true)
	_sync_spawns()
	_sync_objectives()
	_sync_phones()
	_sync_cameras()
	_sync_objects()
	_sync_doors()
	_sync_effects()
	for item in items():
		# Left as it was: the template's own node, or one whose entity is gone from the .map. Anything else
		# was put there in Godot and stays unstamped, so map_writer.gd sees that it's new.
		if item.node and not _stamped.has(item.node) and (item.class in TEMPLATE_CLASSES or not item.base.is_empty()):
			_stamp(item.node, {"props": {}, "xform": item.xform})
	_set_meta(root, SYNCED_META, _synced)
	if undo_redo:
		undo_redo.commit_action(false)  # everything above is already done

	var total := 0
	for classname in found:
		total += found[classname].size()
	report.push_front("%s: %d kit entities. %d moved, %d added, %d settings changed, %d already in place." % [
		map_path.get_file(), total, counts.moved, counts.added, counts.set, counts.unchanged])
	return true


func _is_level() -> bool:
	if root == null:
		warnings.append("No scene is open.")
		return false
	for required in ["bandit_spawnpoints", "police_spawnpoints", "random_spawnpoints", "security_cameras", "map", "level_camera_base"]:
		if root.get_node_or_null(required) == null:
			warnings.append("'%s' isn't a level scene: it has no '%s' node. Use a scene made from res://levels/level.tscn." % [root.name, required])
			return false
	return true


# ------------------------------------------------------------------ reading the .map

## The map's entities as {key: String} dictionaries, in file order, without TrenchBroom layers and
## groups marked "omit from export" (the same entities func_godot builds).
static func read_map_entities(map_path: String) -> Array[Dictionary]:
	var entities: Array[Dictionary] = []
	var file := MapFile.new()
	if not file.open(map_path):
		push_error("%s %s" % [LOG, file.error])
	for entity in file.entities:
		entities.append(entity.props)
	return entities


## Where func_godot puts a point entity (FuncGodotEntityAssembler.generate_point_entity_node), in
## level space, plus the loader's half turn for spawns and 0.25 m lift for objective spawns.
static func kit_transform(classname: String, props: Dictionary) -> Transform3D:
	var xform := entity_transform(classname, props)
	if classname in FACES_PLUS_Z:
		xform.basis = xform.basis.rotated(Vector3.UP, PI)
	xform.origin.y += RAISED_ABOVE_FLOOR.get(classname, 0.0)
	return xform


static func entity_transform(classname: String, props: Dictionary) -> Transform3D:
	var origin := Vector3.ZERO
	var origin_parts := str(props.get("origin", "")).split_floats(" ")
	if origin_parts.size() > 2:
		origin = Vector3(origin_parts[1], origin_parts[2], origin_parts[0]) / INVERSE_SCALE
	var angles := Vector3.ZERO
	if props.has("angles") or props.has("mangle"):
		var key := "angles" if props.has("angles") else "mangle"
		var raw := str(props[key]).split_floats(" ")
		if raw.size() >= 3:
			angles = Vector3(-raw[0], raw[1], -raw[2])
			if key == "mangle":
				if classname.begins_with("light"):
					angles = Vector3(raw[1], raw[0], -raw[2])
				elif classname == "info_intermission":
					angles = Vector3(raw[0], raw[1], -raw[2])
	elif props.has("angle"):
		var angle := str(props.angle).to_float()
		if is_equal_approx(angle, -1):
			angles.x = 90
		elif is_equal_approx(angle, -2):
			angles.x = -90
		else:
			angles.y += angle
	angles.y += 180
	var radians := Vector3(deg_to_rad(angles.x), deg_to_rad(angles.y), deg_to_rad(angles.z))
	return Transform3D(Basis.from_euler(radians, EULER_ORDER_YXZ), origin)


# ------------------------------------------------------------------ gameplay pieces

func _transforms(classname: String) -> Array:
	return found[classname].map(func(entry: Dictionary) -> Transform3D: return entry.xform)


func _sync_spawns() -> void:
	var bandit: Array = found.bandit_spawnpoint
	var police: Array = found.police_spawnpoint
	var random: Array = found.random_spawnpoint
	if bandit.is_empty() and police.is_empty():
		warnings.append("This map has no team spawns; the spawnpoints were left as they are.")
		return
	# The loader's fallbacks.
	if bandit.is_empty():
		bandit = police
		warnings.append("No bandit_spawnpoint: bandits use the police spawns.")
	if police.is_empty():
		police = bandit
		warnings.append("No police_spawnpoint: police use the bandit spawns.")
	if random.is_empty():
		random = bandit + police
	_fill_slots(root.get_node("bandit_spawnpoints"), _all_3d, bandit, func(_i: int) -> Node3D: return _new_instance(SPAWNPOINT), "spawnpoint_%d", 0)
	_fill_slots(root.get_node("police_spawnpoints"), _all_3d, police, func(_i: int) -> Node3D: return _new_instance(SPAWNPOINT), "spawnpoint_%d", 0)
	_fill_slots(root.get_node("random_spawnpoints"), _all_3d, random, func(_i: int) -> Node3D: return _new_instance(RANDOM_SPAWNPOINT), "random_spawnpoint%d", 1)


func _sync_objectives() -> void:
	var map_root: Node3D = root.get_node("map")
	for kind in ["hostage", "duffel", "wallet"]:
		var spots := _transforms(kind + "_spawnpoint")
		if spots.is_empty():
			continue
		var marker := _export_node(kind + "_spawnpoint", map_root, kind + "_spawnpoint", func() -> Node3D: return Marker3D.new())
		_place(marker, spots[0])
		_stamp(marker, found[kind + "_spawnpoint"][0])
	for kind in ["hostage", "duffel"]:
		var spots := _transforms(kind + "_depot")
		if spots.is_empty():
			continue
		var scene_path := HOSTAGE_DEPOT if kind == "hostage" else DUFFEL_DEPOT
		var depot := _export_node(kind + "_depot", map_root, kind + "_depot", func() -> Node3D: return _new_instance(scene_path))
		# Keep the scene's own offset (the cash drop-off sits 1.5 m above its origin).
		_place(depot, spots[0] * _scene_root_transform(depot.scene_file_path if not depot.scene_file_path.is_empty() else scene_path))
		_stamp(depot, found[kind + "_depot"][0])

	# With several hostage or cash spots, the loader picks a new one every round.
	var hostage_spots := _transforms("hostage_spawnpoint")
	var duffel_spots := _transforms("duffel_spawnpoint")
	var runtime := _randomizer()
	var needed := hostage_spots.size() > 1 or duffel_spots.size() > 1
	if not needed and runtime == null:
		return
	if runtime == null:
		runtime = Node.new()
		runtime.name = "objective_randomizer"
		runtime.set_script(_randomizer_script())
		_add(root, runtime)
	var hostage_value: Array[Transform3D] = []
	var duffel_value: Array[Transform3D] = []
	if hostage_spots.size() > 1:
		hostage_value.assign(hostage_spots)
	if duffel_spots.size() > 1:
		duffel_value.assign(duffel_spots)
	_assign(runtime, "hostage_spots", hostage_value)
	_assign(runtime, "duffel_spots", duffel_value)
	var spot_props := {}
	for kind in ["hostage", "duffel"]:
		var entries: Array = found[kind + "_spawnpoint"]
		spot_props[kind] = entries.map(func(entry: Dictionary) -> Dictionary: return entry.props) if entries.size() > 1 else []
		for i in range(1, entries.size()):
			_count_synced(entries[i].props)
	_set_meta(runtime, SYNCED_META, spot_props)


func _randomizer() -> Node:
	var runtime := root.get_node_or_null("objective_randomizer")
	return runtime if runtime else root.get_node_or_null("spml_level_runtime")


## The node a Level export points to, or one named node_name under parent, or a new one.
## The export is set to it either way.
func _export_node(property: String, parent: Node3D, node_name: String, make: Callable) -> Node3D:
	var node := _find_export_node(property, parent, node_name)
	if node == null:
		node = make.call()
		node.name = node_name
		_add(parent, node)
	_assign(root, property, node)
	return node


func _find_export_node(property: String, parent: Node3D, node_name: String) -> Node3D:
	var node = root.get(property)
	if is_instance_valid(node) and node is Node3D and root.is_ancestor_of(node):
		return node
	node = parent.get_node_or_null(node_name)
	return node if node else parent.get_node_or_null("spml_" + node_name)


func _sync_phones() -> void:
	if found.capture_point.is_empty():
		return
	var holder := _holder(root.get_node("map"), "capture_points", root.get_node_or_null("map/spml_capture_points"))
	var entries: Array = found.capture_point
	var phones := _fill_slots(holder, _with_scene.bind(CAPTURE_POINT), entries,
		func(_i: int) -> Node3D: return _new_instance(CAPTURE_POINT), "capture_point_%d", 1,
		func(phone: Node3D, i: int) -> void:
			_assign(phone, "use_as_spawn", str(entries[i].props.get("use_as_spawn", "1")).strip_edges() != "0"))
	# Level.vip_capture_points: the phones placed elsewhere by hand, then these.
	var list: Array = (root.get("vip_capture_points") as Array).duplicate()
	list.clear()
	var old = root.get("vip_capture_points")
	for phone in old:
		if is_instance_valid(phone) and not holder.is_ancestor_of(phone):
			list.append(phone)
	list.append_array(phones)
	_assign(root, "vip_capture_points", list)
	if phones.size() > entries.size():
		warnings.append("map/capture_points has %d phones for %d capture_point entities; the extra phones repeat positions, which counts them twice for VIP." % [phones.size(), entries.size()])


func _sync_cameras() -> void:
	if not found.level_camera.is_empty():
		_place(root.get_node("level_camera_base"), found.level_camera[0].xform)
		_stamp(root.get_node("level_camera_base"), found.level_camera[0])

	if found.security_camera.is_empty():
		return
	var holder: Node3D = root.get_node("security_cameras")
	# The loader names them camera_name, or camera_1, camera_2... by map order. The camera that had this
	# entity in the last sync, or else one with the same name, is moved; then any other cameras are used
	# as extra slots.
	var used := {}
	var number := 1
	var stamped := _take_stamped(holder.get_children().filter(func(node: Node) -> bool: return node is Node3D), found.security_camera)
	for camera in stamped:
		if camera:
			used[camera] = true
	for index in found.security_camera.size():
		var entry: Dictionary = found.security_camera[index]
		var camera_name := str(entry.props.get("camera_name", "camera_%d" % number)).validate_node_name()
		if camera_name.is_empty():
			camera_name = "camera_%d" % number
		number += 1
		if stamped[index]:
			_place(stamped[index], entry.xform)
			_stamp(stamped[index], entry)
			continue
		# Several cameras with one name become yard, yard_2, yard_3..., the same ones on every sync.
		var node_name := camera_name
		var copy := 2
		while used.has(holder.get_node_or_null(NodePath(node_name))):
			node_name = "%s_%d" % [camera_name, copy]
			copy += 1
		var camera := holder.get_node_or_null(NodePath(node_name)) as Node3D
		if camera == null:
			camera = _new_instance(SECURITY_CAMERA)
			camera.name = node_name
			_add(holder, camera)
		used[camera] = true
		_place(camera, entry.xform)
		_stamp(camera, entry)
	var spots: Array = found.security_camera
	var extra := 0
	for child in holder.get_children():
		if child is Node3D and not used.has(child):
			_place(child, spots[extra % spots.size()].xform)
			_stamp(child, spots[extra % spots.size()], true)
			extra += 1
	if extra:
		warnings.append("security_cameras has %d camera(s) not in the map; they reuse the map's camera positions and show up twice in the camera list." % extra)


## object_spawn entities become the game's object_respawner.tscn under map/respawners, one per
## "respawner" group (or one each), with the object scenes as children, like the loader.
func _sync_objects() -> void:
	if found.object_spawn.is_empty():
		return
	var object_list := _object_list()
	if object_list.is_empty():
		warnings.append("Couldn't read Globals.object_list from %s; object_spawn entities skipped." % GLOBALS_SCRIPT)
		return

	# Spawns without a group keep the respawner they had in the last sync, and the others get a number
	# that is still free.
	var solo_indexes := range(found.object_spawn.size()).filter(func(i: int) -> bool: return str(found.object_spawn[i].props.get("respawner", "")).strip_edges().is_empty())
	var solo_entries := solo_indexes.map(func(i: int) -> Dictionary: return found.object_spawn[i])
	var solo_stamped := _take_stamped(_objects().map(func(object: Array) -> Node: return object[0]), solo_entries)
	var solo_name := {}  # index in found.object_spawn -> respawner name
	var taken := {}
	for entry in found.object_spawn:
		taken[str(entry.props.get("respawner", "")).strip_edges().validate_node_name()] = true
	for i in solo_entries.size():
		if solo_stamped[i]:
			var name_was := String(solo_stamped[i].get_parent().name)
			if not taken.has(name_was):
				taken[name_was] = true
				solo_name[solo_indexes[i]] = name_was

	# group name -> {"all": bool, "ids": {object_id: [entry, ...]}}
	var groups := {}
	var solo := 0
	for index in found.object_spawn.size():
		var entry: Dictionary = found.object_spawn[index]
		var object_id := str(entry.props.get("object_id", "")).strip_edges()
		if not object_list.has(object_id):
			warnings.append("object_spawn: unknown object_id '%s', skipped." % object_id)
			continue
		if not _respawnable(object_list[object_id]):
			warnings.append("object_spawn: '%s' can't be respawned, skipped." % object_id)
			continue
		var group := str(entry.props.get("respawner", "")).strip_edges()
		if group.is_empty():
			solo += 1
			group = solo_name.get(index, "")
			if group.is_empty():
				while taken.has("object_respawner_%d" % solo):
					solo += 1
				group = "object_respawner_%d" % solo
				taken[group] = true
		group = group.validate_node_name()
		if not groups.has(group):
			groups[group] = {"all": true, "ids": {}}
		if str(entry.props.get("respawn_all", "1")).strip_edges() == "0":
			groups[group].all = false
		if not groups[group].ids.has(object_id):
			groups[group].ids[object_id] = []
		groups[group].ids[object_id].append(entry)
	if groups.is_empty():
		return

	var holder := _holder(root.get_node("map"), "respawners")
	for group in groups:
		var respawner := holder.get_node_or_null(NodePath(group)) as Node3D
		if respawner == null:
			respawner = _new_instance(OBJECT_RESPAWNER)
			respawner.name = group
			_add(holder, respawner)
		_assign(respawner, "respawn_all_children", groups[group].all)
		for object_id in groups[group].ids:
			var scene_path: String = object_list[object_id]
			_fill_slots(respawner, _with_scene.bind(scene_path), groups[group].ids[object_id],
				func(_i: int) -> Node3D: return _new_instance(scene_path), object_id + "_%d", 1)
	for respawner in holder.get_children():
		if respawner.get_child_count() == 0:
			warnings.append("respawners/%s is empty; delete it." % respawner.name)
		elif not groups.has(String(respawner.name)):
			warnings.append("respawners/%s isn't in the map any more; left as it is (it still spawns its objects)." % respawner.name)


## door entities become the game's physics doors under map/doors (door_1, door_2...). The entity
## marks the frame, so the door goes at entity * inverse(frame offset). Doors already there are
## reused by type.
func _sync_doors() -> void:
	if found.door.is_empty():
		return
	var holder := _holder(root.get_node("map"), "doors")
	var by_type := {}
	for entry in found.door:
		var door_type := str(entry.props.get("door_type", "firm_door_1")).strip_edges()
		if not DOORS.has(door_type):
			warnings.append("door: unknown door_type '%s', using firm_door_1." % door_type)
			door_type = "firm_door_1"
		if not by_type.has(door_type):
			by_type[door_type] = []
		by_type[door_type].append(entry)
	for door_type in by_type:
		var scene_path: String = DOORS[door_type]
		var frame_inverse := _door_frame_offset(scene_path).affine_inverse()
		var spots: Array = by_type[door_type].map(func(entry: Dictionary) -> Dictionary: return {"props": entry.props, "xform": entry.xform, "place": entry.xform * frame_inverse})
		_fill_slots(holder, _with_scene.bind(scene_path), spots,
			func(_i: int) -> Node3D: return _new_instance(scene_path), "door_%d", 1)


func _sync_effects() -> void:
	var map_root: Node3D = root.get_node("map")
	if not found.light.is_empty():
		var lights: Array = found.light
		var holder := _holder(_holder(map_root, "lights"), "marker_lights", map_root.get_node_or_null("spml_lights"))
		_fill_slots(holder, func(node: Node) -> bool: return node is OmniLight3D, lights,
			func(_i: int) -> Node3D: return OmniLight3D.new(), "light_%d", 1,
			func(lamp: Node3D, i: int) -> void:
				var p: Dictionary = lights[i].props
				_assign(lamp, "light_color", _color(p.get("color", "#fff2d0"), Color(1, 0.95, 0.82)))
				_assign(lamp, "light_energy", _number(p.get("energy", 1.5), 1.5))
				_assign(lamp, "omni_range", _number(p.get("distance", 6), 6.0))
				_assign(lamp, "shadow_enabled", str(p.get("shadows", "0")) == "1"))

	var sounds: Array = []
	for entry in found.ambient_sound:
		var sound_path := str(entry.props.get("sound", ""))
		if not sound_path.begins_with("res://") or not ResourceLoader.exists(sound_path):
			warnings.append("ambient_sound: can't find '%s', skipped." % sound_path)
			continue
		sounds.append(entry)
	if sounds.is_empty():
		return
	var holder := _holder(map_root, "ambience", map_root.get_node_or_null("spml_ambient_sounds"))
	_fill_slots(holder, func(node: Node) -> bool: return node is AudioStreamPlayer3D, sounds,
		func(_i: int) -> Node3D: return AudioStreamPlayer3D.new(), "ambient_sound_%d", 1,
		func(player: Node3D, i: int) -> void:
			var p: Dictionary = sounds[i].props
			_assign(player, "stream", load(str(p.sound)))
			_assign(player, "volume_db", _number(p.get("volume", -12), -12.0))
			_assign(player, "max_distance", _number(p.get("distance", 30), 30.0))
			_assign(player, "autoplay", true)
			# The loader turns looping on in a copy of the stream. Copying it would put the whole sound
			# in the scene, so instead the player starts again when it finishes (a looping stream never
			# finishes, so that's harmless).
			_connect_once(player, "finished", "play"))


## A copy of objective_randomizer.gd without a path, so it is saved inside the scene. A reference to the
## addon would break in .pck maps, which leave res://addons out.
func _randomizer_script() -> GDScript:
	var script := GDScript.new()
	script.source_code = FileAccess.get_file_as_string(get_script().resource_path.get_base_dir().path_join(RANDOMIZER_SCRIPT_FILE))
	script.reload()
	return script


# ------------------------------------------------------------------ slots

## Fills the children of parent that pass is_slot with entries ({"props", "xform", and "place" if the node
## goes somewhere else}). A slot keeps the entity it had in the last sync; the rest are filled in order.
## With more entries than slots it adds nodes from make (named name_format with the next free number);
## with more slots than entries the extra slots reuse them in turn. configure(node, entry_index) sets
## anything else. Returns every slot, old and new.
func _fill_slots(parent: Node3D, is_slot: Callable, entries: Array, make: Callable, name_format: String,
		first_number: int, configure: Callable = Callable()) -> Array:
	var slots: Array = parent.get_children().filter(func(node: Node) -> bool: return node is Node3D and is_slot.call(node))
	var free := slots.duplicate()
	var order := _take_stamped(free, entries)
	for i in order.size():
		if order[i] == null and free.size():
			order[i] = free.pop_front()
	order.append_array(free)
	for i in order.size():
		var node: Node3D = order[i]
		if node == null:
			node = make.call(i)
			node.name = _free_name(parent, name_format, first_number)
			_add(parent, node)
			slots.append(node)
		var entry: Dictionary = entries[i % entries.size()]
		_place(node, entry.get("place", entry.xform))
		if configure.is_valid():
			configure.call(node, i % entries.size())
		_stamp(node, entry, i >= entries.size())
	if slots.size() > entries.size():
		report.append("%s: %d slots for %d positions, the extra slots reuse positions" % [_path(parent), slots.size(), entries.size()])
	return slots


## For every entry the node that had its entity in the last sync, or null. Takes them out of nodes.
func _take_stamped(nodes: Array, entries: Array) -> Array:
	var by_key := {}
	for extra in [false, true]:
		for node in nodes:
			var stamp: Dictionary = node.get_meta(ENTITY_META, {})
			if not stamp.get("props", {}).is_empty() and stamp.get("extra", false) == extra:
				var key := entity_key(stamp.props)
				if not by_key.has(key):
					by_key[key] = []
				by_key[key].append(node)
	var taken := []
	for entry in entries:
		var candidates: Array = by_key.get(entity_key(entry.props), [])
		var node = candidates.pop_front()
		taken.append(node)
		if node:
			nodes.erase(node)
	return taken


## The same for two entities with equal properties, whatever layer or group they are in.
static func entity_key(props: Dictionary) -> String:
	var parts := PackedStringArray()
	for key in props:
		if not str(key).begins_with("_tb_"):
			parts.append("%s\n%s" % [key, props[key]])
	parts.sort()
	return "\n\n".join(parts).md5_text()


func _count_synced(props: Dictionary) -> void:
	var key := entity_key(props)
	_synced[key] = _synced.get(key, 0) + 1


func _stamp(node: Node, entry: Dictionary, extra := false) -> void:
	_stamped[node] = true
	_set_meta(node, ENTITY_META, make_stamp(node, entry.props, entry.xform, extra))
	# The fallbacks put one team's entity on the other team's node too; the first one counts.
	if not extra and not entry.props.is_empty() and _own_class(node) in ["", entry.props.classname]:
		_count_synced(entry.props)


func make_stamp(node: Node, props: Dictionary, xform: Transform3D, extra: bool) -> Dictionary:
	var in_respawner := node.get_parent() != root and node.get_parent().get_parent() == root.get_node_or_null("map/respawners")
	return {"props": props, "xform": xform, "name": String(node.get_parent().name if in_respawner else node.name), "extra": extra}


func _own_class(node: Node) -> String:
	return SPAWN_HOLDERS.get(String(node.get_parent().name), "") if node.get_parent().get_parent() == root else ""


func _all_3d(_node: Node) -> bool:
	return true


func _with_scene(node: Node, scene_path: String) -> bool:
	return node.scene_file_path == scene_path


## A child of parent named node_name, made if needed. older: the same node under its old name, if any.
func _holder(parent: Node3D, node_name: String, older: Node = null) -> Node3D:
	if older is Node3D:
		return older
	var holder := parent.get_node_or_null(NodePath(node_name)) as Node3D
	if holder == null:
		holder = Node3D.new()
		holder.name = node_name
		_add(parent, holder)
	return holder


func _free_name(parent: Node, name_format: String, first_number: int) -> String:
	var number := first_number
	while parent.has_node(NodePath(name_format % number)):
		number += 1
	return name_format % number


# ------------------------------------------------------------------ what is in the scene

## Every place a sync fills, as {"class": classname, "node": Node3D (null for the spots that only
## objective_randomizer has), "xform": where its entity would be (as kit_transform), "kind": door type or
## object id, "name": the node's name (objects: their respawner's), "base": its ENTITY_META or {}}
func items() -> Array[Dictionary]:
	var list: Array[Dictionary] = []
	for holder in SPAWN_HOLDERS:
		_add_items(list, SPAWN_HOLDERS[holder], root.get_node_or_null(holder), _all_3d)
	var map_root: Node3D = root.get_node("map")
	for kind in ["hostage", "duffel", "wallet"]:
		var classname: String = kind + "_spawnpoint"
		var marker := _find_export_node(classname, map_root, classname)
		if marker:
			list.append(_item(classname, marker, _level_transform(marker)))
		if kind != "wallet":
			_add_spots(list, kind)
	for kind in ["hostage", "duffel"]:
		var depot := _find_export_node(kind + "_depot", map_root, kind + "_depot")
		if depot:
			var own := Transform3D.IDENTITY if depot.scene_file_path.is_empty() else _scene_root_transform(depot.scene_file_path)
			list.append(_item(kind + "_depot", depot, _level_transform(depot) * own.affine_inverse()))
	list.append(_item("level_camera", root.get_node("level_camera_base"), _level_transform(root.get_node("level_camera_base"))))
	_add_items(list, "security_camera", root.get_node("security_cameras"), _all_3d)
	for path in ["map/spml_capture_points", "map/capture_points"]:
		_add_items(list, "capture_point", root.get_node_or_null(path), _with_scene.bind(CAPTURE_POINT))
	for path in ["map/spml_lights", "map/lights/marker_lights"]:
		_add_items(list, "light", root.get_node_or_null(path), func(node: Node) -> bool: return node is OmniLight3D)
	for path in ["map/spml_ambient_sounds", "map/ambience"]:
		_add_items(list, "ambient_sound", root.get_node_or_null(path), func(node: Node) -> bool: return node is AudioStreamPlayer3D)
	for object in _objects():
		var item := _item("object_spawn", object[0], _level_transform(object[0]), object[1])
		item.name = String(object[0].get_parent().name)
		list.append(item)
	var doors := root.get_node_or_null("map/doors")
	for door_type in DOORS:
		var from := list.size()
		_add_items(list, "door", doors, _with_scene.bind(DOORS[door_type]), door_type)
		if list.size() > from:
			var frame := _door_frame_offset(DOORS[door_type])
			for i in range(from, list.size()):
				list[i].xform = list[i].xform * frame
	return list


func _add_items(list: Array[Dictionary], classname: String, holder: Node, is_slot: Callable, kind := "") -> void:
	if holder:
		for node in holder.get_children():
			if node is Node3D and is_slot.call(node):
				list.append(_item(classname, node, _level_transform(node), kind))


func _item(classname: String, node: Node3D, xform: Transform3D, kind := "") -> Dictionary:
	return {"class": classname, "node": node, "xform": xform, "kind": kind, "name": String(node.name), "base": node.get_meta(ENTITY_META, {})}


## The second and later hostage or cash spots. The first one is the marker.
func _add_spots(list: Array[Dictionary], kind: String) -> void:
	var runtime := _randomizer()
	var spots = runtime.get(kind + "_spots") if runtime else null
	if not spots is Array or spots.size() < 2:
		return
	var known: Array = runtime.get_meta(SYNCED_META, {}).get(kind, [])
	for i in range(1, spots.size()):
		var classname: String = kind + "_spawnpoint"
		var base := {}
		for j in ([i] if known.size() == spots.size() else range(1, known.size())):
			var was := kit_transform(classname, known[j])
			if known.size() == spots.size() or was.origin.distance_to(spots[i].origin) < 0.001:
				base = {"props": known[j], "xform": was, "name": "", "extra": false}
				break
		list.append({"class": classname, "node": null, "xform": spots[i], "kind": "", "name": "", "base": base, "spot": i})


## The objects under map/respawners the kit knows, as [node, object id].
func _objects() -> Array:
	var respawners := root.get_node_or_null("map/respawners")
	if respawners == null:
		return []
	var ids := {}
	var object_list := _object_list()
	for id in object_list:
		if not ids.has(object_list[id]):
			ids[object_list[id]] = id
	var list := []
	for respawner in respawners.get_children():
		for node in respawner.get_children():
			if node is Node3D and ids.has(node.scene_file_path):
				# Two ids can share a scene; keep the one it had.
				var had := str(node.get_meta(ENTITY_META, {}).get("props", {}).get("object_id", ""))
				list.append([node, had if object_list.get(had, "") == node.scene_file_path else ids[node.scene_file_path]])
	return list


func _level_transform(node: Node3D) -> Transform3D:
	return _parent_transform(node) * node.transform


func _parent_transform(node: Node3D) -> Transform3D:
	var xform := Transform3D.IDENTITY
	var parent := node.get_parent()
	while parent != null and parent != root:
		if parent is Node3D:
			xform = parent.transform * xform
		parent = parent.get_parent()
	return xform


# ------------------------------------------------------------------ changing the scene (with undo)

func _set_meta(node: Node, key: String, value: Variant) -> void:
	var old = node.get_meta(key) if node.has_meta(key) else null
	if old == value:
		return
	node.set_meta(key, value)
	if undo_redo:
		undo_redo.add_do_method(node, "set_meta", key, value)
		undo_redo.add_undo_method(node, "set_meta", key, old)  # null removes it


func _new_instance(scene_path: String) -> Node3D:
	# GEN_EDIT_STATE_INSTANCE so the scene is saved as an instance of scene_path.
	return _scene(scene_path).instantiate(PackedScene.GEN_EDIT_STATE_INSTANCE)


func _add(parent: Node, node: Node) -> void:
	parent.add_child(node)
	node.owner = root
	counts.added += 1
	_added[node] = true
	report.append("added   %s" % _path(node))
	if undo_redo:
		undo_redo.add_do_method(parent, "add_child", node)
		undo_redo.add_do_property(node, "owner", root)
		undo_redo.add_do_reference(node)
		undo_redo.add_undo_method(parent, "remove_child", node)


## Puts node at a level-space transform.
func _place(node: Node3D, xform: Transform3D) -> void:
	var local := _parent_transform(node).affine_inverse() * xform
	if node.transform.is_equal_approx(local):
		counts.unchanged += 1
		return
	_change(node, "transform", local)
	if not _is_new(node):
		counts.moved += 1
		report.append("moved   %s" % _path(node))


func _assign(node: Object, property: String, value: Variant) -> void:
	if _same_value(node.get(property), value):
		return
	_change(node, property, value)
	if node is Node and not _is_new(node):
		counts.set += 1
		report.append("set     %s:%s" % [_path(node), property])


## Equal, allowing for floats saved in single precision.
static func _same_value(a: Variant, b: Variant) -> bool:
	if a == null and b is Array and b.is_empty():
		return true  # a script that does not run in the editor has no value until one is set
	if typeof(a) != typeof(b):
		return false
	match typeof(a):
		TYPE_FLOAT:
			return is_equal_approx(a, b)
		TYPE_COLOR:
			return (a as Color).is_equal_approx(b)
	return a == b


func _change(node: Object, property: String, value: Variant) -> void:
	var old = node.get(property)
	node.set(property, value)
	if undo_redo:
		undo_redo.add_do_property(node, property, value)
		undo_redo.add_undo_property(node, property, old)


func _connect_once(node: Node, signal_name: String, method: String) -> void:
	var callable := Callable(node, method)
	if node.is_connected(signal_name, callable):
		return
	node.connect(signal_name, callable, CONNECT_PERSIST)
	if undo_redo:
		undo_redo.add_do_method(node, "connect", signal_name, callable, CONNECT_PERSIST)
		undo_redo.add_undo_method(node, "disconnect", signal_name, callable)


func _is_new(node: Node) -> bool:
	return _added.has(node)


func _path(node: Node) -> String:
	return str(root.get_path_to(node)) if root.is_ancestor_of(node) else str(node.name)


# ------------------------------------------------------------------ game data

func _scene(scene_path: String) -> PackedScene:
	if not _scene_cache.has(scene_path):
		_scene_cache[scene_path] = load(scene_path)
	return _scene_cache[scene_path]


## The transform a scene's root has in its own file.
func _scene_root_transform(scene_path: String) -> Transform3D:
	var node := _scene(scene_path).instantiate() as Node3D
	var xform := node.transform
	node.free()
	return xform


func _door_frame_offset(scene_path: String) -> Transform3D:
	var door := _scene(scene_path).instantiate()
	var frame := door.get_node_or_null("DevDoorframe2") as Node3D
	var offset: Transform3D = frame.transform if frame else DOOR_FRAME_OFFSET
	door.free()
	return offset


## object id -> scene path, from the object_list dictionary in globals.gd.
func _object_list() -> Dictionary:
	var source := FileAccess.get_file_as_string(GLOBALS_SCRIPT)
	var start := source.find("var object_list")
	if start < 0:
		return {}
	var end := source.find("\n}", start)
	var block := source.substr(start, end - start if end > 0 else -1)
	var regex := RegEx.create_from_string("\"([^\"]+)\"\\s*:\\s*preload\\(\"([^\"]+)\"\\)")
	var list := {}
	for match in regex.search_all(block):
		list[match.get_string(1)] = match.get_string(2)
	return list


## Only physics objects and props (RigidBody3D with an "id") can be respawned. Checked through the
## script chain, since scripts don't run in the editor.
func _respawnable(scene_path: String) -> bool:
	if not ResourceLoader.exists(scene_path):
		return false
	var object := _scene(scene_path).instantiate()
	var ok := object is RigidBody3D
	if ok:
		ok = false
		var script: Script = object.get_script()
		while script != null:
			if script.resource_path in RESPAWNABLE_SCRIPTS:
				ok = true
				break
			script = script.get_base_script()
	object.free()
	return ok


static func _color(value: Variant, fallback: Color) -> Color:
	var text := str(value).strip_edges()
	if text.is_valid_html_color():
		return Color.html(text)
	var parts := text.split_floats(" ")
	if parts.size() >= 3:
		var scale := 255.0 if (parts[0] > 1.0 or parts[1] > 1.0 or parts[2] > 1.0) else 1.0
		return Color(parts[0] / scale, parts[1] / scale, parts[2] / scale)
	return fallback


static func _number(value: Variant, fallback: float) -> float:
	var text := str(value).strip_edges()
	return text.to_float() if text.is_valid_float() or text.is_valid_int() else fallback
