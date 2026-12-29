@tool
extends RefCounted
## Checks how a level plays: can players get everywhere they should, can spectators see them, and which
## team gets where first (check_teams.gd)?
## Nothing in the scene is changed. See README.md for what the report and the colours mean.
##
## The game follows a player with the security camera that is nearest to them of all cameras with a clear
## ray to their head (security_camera_navigator.gd), and turns it to them by itself. So a camera's position
## matters, not its angle.

const Scan := preload("check_floor_scan.gd")
const Teams := preload("check_teams.gd")
const Faults := preload("map_faults.gd")
const UNIT := Scan.UNIT

const OVERLAY_NAME := "sp_map_check"

## A standing player's head, chest, hips and knees.
const BODY: Array[float] = [103 * UNIT, 80 * UNIT, 55 * UNIT, 28 * UNIT]
## How far the game's cameras look, and up to where a player is still easy to see.
const CAMERA_RANGE := 40.0
const CAMERA_NEAR := 20.0
const CAMERA_STEEP := 65.0
const GOOD := 0.7
## Shares of the floor to stay under. Advice: some of the game's own maps are over them.
const BLIND_ADVICE := 5.0
const POOR_ADVICE := 20.0

const COLOR_GOOD := Color(0.2, 0.8, 0.3, 0.3)
const COLOR_POOR := Color(1.0, 0.8, 0.1, 0.5)
const COLOR_BLIND := Color(1.0, 0.15, 0.1, 0.55)
const COLOR_TRAP := Color(0.7, 0.2, 1.0, 0.7)
const COLOR_MISSED := Color(1.0, 0.0, 0.7, 0.8)
const COLOR_GOAL := Color(0.2, 0.9, 0.3, 0.9)
const COLOR_IDEA := Color(0.1, 0.7, 1.0, 0.9)
const COLOR_FAULT := Color(1.0, 0.5, 0.0, 0.9)

var report: Array[String] = []
var warnings: Array[String] = []
## The coloured floor. Add it to the level without an owner, so it is never saved.
var overlay: MeshInstance3D
## The floor by which team is there first, hidden. null if the teams can't be compared.
var team_overlay: MeshInstance3D
var teams: Teams
var faults: Faults

## What the checks found, for tests.
var walk_area := 0.0
var good := 0.0
var poor := 0.0
var blind := 0.0
var targets_missed := 0

var _scan: Scan
var _level: Node3D
var _targets: Array[Dictionary] = []
var _floor := PackedInt32Array()
## The floor players can get to from the main area.
var _reached := PackedInt32Array()
var _vertices := PackedVector3Array()
var _colors := PackedColorArray()


## Returns false if the level can't be checked (see warnings).
## map_path: the .map for the fault checks, if it isn't the one the FuncGodotMap builds.
func check(level: Node3D, map_path := "") -> bool:
	_level = level
	_find_targets()
	if _targets.is_empty():
		warnings.append("The scene has no spawnpoints, so there is nowhere to start walking from. Sync the map first.")
		return false
	_scan = Scan.new(level)
	warnings.append_array(_scan.warnings)
	var ok := _check_reach()
	if ok:
		_check_cameras()
		_check_faults(map_path)
		overlay = _make_overlay(OVERLAY_NAME)
		_check_teams()
	if _scan.too_big():
		warnings.append("The floor is too big to check completely, so the results are only part of the map. Is there a way out of it?")
	_scan.free_space()
	return ok


# ------------------------------------------------------------------ reach

func _find_targets() -> void:
	for kind: String in ["police", "bandit", "random"]:
		var parent := _level.get_node_or_null(kind + "_spawnpoints")
		if parent:
			for child in parent.get_children():
				_add_target(child, kind)
	var objectives := {"hostage_spawnpoint": "hostage", "duffel_spawnpoint": "cash", "wallet_spawnpoint": "wallet",
		"hostage_depot": "hostage depot", "duffel_depot": "cash depot"}
	for property: String in objectives:
		_add_target(_level.get(property), objectives[property])
	var phones = _level.get("vip_capture_points")
	if phones is Array:
		for phone in phones:
			_add_target(phone, "phone")
	# With several hostage or cash spots, a script in the level picks one every round.
	var randomizer := _level.get_node_or_null("objective_randomizer")
	if randomizer:
		for property: String in ["hostage_spots", "duffel_spots"]:
			var spots = randomizer.get(property)
			if spots is Array:
				for i in spots.size():
					_add_target_at("%s %d" % [property.trim_suffix("s").replace("_", " "), i + 1], spots[i].origin, "hostage" if property == "hostage_spots" else "cash")


func _add_target(node: Variant, kind: String) -> void:
	if is_instance_valid(node) and node is Node3D and _level.is_ancestor_of(node):
		_add_target_at(String(_level.get_path_to(node)), _position(node), kind, node.get("use_as_spawn") != false)


## start: teams can start at this phone in VIP.
func _add_target_at(title: String, point: Vector3, kind: String, start := true) -> void:
	var spawn := kind in ["police", "bandit", "random"]
	for other in _targets:
		if (other.kind == kind or kind == "random" and other.spawn) and other.point.distance_to(point) < 0.05:
			return  # extra slots repeat positions
	_targets.append({"title": title, "point": point, "kind": kind, "spawn": spawn, "start": start, "cell": -1})


## Position in level space, also when the level isn't in the tree.
func _position(node: Node3D) -> Vector3:
	var xform := node.transform
	var parent := node.get_parent()
	while parent and parent != _level and not node.top_level:
		if parent is Node3D:
			xform = parent.transform * xform
		parent = parent.get_parent()
	return xform.origin


func _check_reach() -> bool:
	# Areas you can walk around in, from every target. The main one has the most targets.
	var areas: Array[Dictionary] = []
	for target in _targets:
		target.cell = _scan.cell_near(target.point)
		if target.cell < 0:
			continue
		var known := false
		for area in areas:
			if area.cells.has(target.cell):
				area.count += 1
				known = true
				break
		if not known:
			areas.append({"cells": _scan.flood([target.cell]), "count": 1})
	if areas.is_empty():
		warnings.append("There is no standing room at any spawnpoint. Is the FuncGodotMap built?")
		return false
	var main := areas[0]
	for area in areas:
		if area.count > main.count or area.count == main.count and area.cells.size() > main.cells.size():
			main = area
	var start: int = main.cells.keys()[0]
	var fallen := _scan.flood([start], true)

	# Backwards along every way down, to see where you can get back from.
	var ways_in := {}
	for cell: int in fallen:
		for other in _scan.drops(cell):
			if not ways_in.has(other):
				ways_in[other] = PackedInt32Array()
			ways_in[other].append(cell)
	var returns: Dictionary = main.cells.duplicate()
	var queue := PackedInt32Array(returns.keys())
	while queue.size():
		var cell := queue[queue.size() - 1]
		queue.resize(queue.size() - 1)
		for other: int in _scan.walk(cell) + ways_in.get(cell, PackedInt32Array()):
			if not returns.has(other):
				returns[other] = true
				queue.append(other)

	var problems: Array[String] = []
	for target in _targets:
		var where := "%s at %s" % [target.title, Scan.map_text(target.point)]
		var problem := ""
		if target.cell < 0:
			problem = "NO ROOM   %s: a player can't stand there" % where
		elif main.cells.has(target.cell):
			continue
		elif target.spawn and _reaches(target.cell, main.cells):
			problems.append("one way   %s: you can drop down from there, but not walk back" % where)
			continue
		elif fallen.has(target.cell):
			problems.append("one way   %s: only by dropping down%s" % [where, "" if returns.has(target.cell) else ", and there's no way back"])
			continue
		else:
			problem = "NO WAY    %s: can't be reached on foot" % where
		problems.append(problem)
		targets_missed += 1
		_box(target.point + Vector3.UP, Vector3(0.3, 2.0, 0.3), COLOR_MISSED)

	var all := {}
	for area in areas:
		all.merge(area.cells)
	_floor = PackedInt32Array(all.keys())
	_reached = PackedInt32Array(fallen.keys())
	walk_area = _area(all.size())

	report.append("WALKING   %d spawns, phones and objectives; %d m2 of floor" % [_targets.size(), roundi(walk_area)])
	report.append_array(_indented(problems, 20) if problems.size() else ["  Everything can be reached on foot."] as Array[String])

	# Places you can fall into but not get out of.
	var traps: Array[Dictionary] = []
	var done := {}
	for cell: int in fallen:
		if returns.has(cell) or done.has(cell):
			continue
		var patch := PackedInt32Array([cell])
		done[cell] = true
		var i := 0
		while i < patch.size():
			for other in _scan.walk(patch[i]):
				if not returns.has(other) and not done.has(other):
					done[other] = true
					patch.append(other)
			i += 1
		if patch.size() > 8:
			traps.append({"cells": patch})
			for trapped in patch:
				_tile(_scan.cells[trapped], Scan.CELL, COLOR_TRAP)
	if traps.size():
		traps.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return a.cells.size() > b.cells.size())
		report.append("  %d %s you can fall into but not walk out of (purple):" % [traps.size(), "place" if traps.size() == 1 else "places"])
		var lines: Array[String] = []
		for trap in traps:
			lines.append("  %s around %s" % [_area_text(trap.cells.size()), Scan.map_text(_middle(trap.cells))])
		report.append_array(_indented(lines, 8))
	report.append("")
	return true


func _reaches(from: int, goal: Dictionary) -> bool:
	for cell: int in _scan.flood([from], true):
		if goal.has(cell):
			return true
	return false


# ------------------------------------------------------------------ cameras

func _check_cameras() -> void:
	var cameras: Array[Dictionary] = []
	var holder := _level.get_node_or_null("security_cameras")
	if holder:
		for child in holder.get_children():
			if child is Node3D:
				cameras.append({"title": String(child.name), "point": _position(child), "chosen": 0})

	# Every 50 cm of floor: the camera the game would use there, and how well it shows a player.
	var spots: Array[Dictionary] = []
	for cell in _floor:
		var at := _scan.column_at(_scan.cells[cell])
		if at.x & 1 or at.y & 1:
			continue
		var spot := {"cell": cell, "at": at, "point": _scan.cells[cell], "camera": {}, "view": {}, "quality": 0.0, "distance": INF, "seen": 0}
		var head: Vector3 = spot.point + Vector3.UP * BODY[0]
		for camera in cameras:
			var distance: float = camera.point.distance_to(head)
			if distance <= CAMERA_RANGE and _scan.ray(camera.point, head, Scan.RAY).is_empty():
				spot.seen += 1
				if distance < spot.distance:
					spot.distance = distance
					spot.camera = camera
		if spot.seen:
			spot.camera.chosen += 1
			spot.view = _view(spot.camera.point, spot.point)
			spot.quality = spot.view.quality
		spots.append(spot)
	if spots.is_empty():
		return
	var total := float(spots.size())
	var share := func(test: Callable) -> float: return 100.0 * spots.filter(test).size() / total
	good = share.call(func(s: Dictionary) -> bool: return s.quality >= GOOD)
	blind = share.call(func(s: Dictionary) -> bool: return s.seen == 0)
	poor = 100.0 - good - blind
	for spot in spots:
		_tile(spot.point, Scan.CELL * 2, COLOR_BLIND if spot.seen == 0 else COLOR_GOOD if spot.quality >= GOOD else COLOR_POOR)

	report.append("CAMERAS   %d cameras: players are in good view on %d%% of the floor, poor on %d%%, out of view on %d%%" % [cameras.size(), roundi(good), roundi(poor), roundi(blind)])
	if blind > BLIND_ADVICE or poor > POOR_ADVICE:
		report.append("  Aim for less than %d%% poor and %d%% out of view." % [POOR_ADVICE, BLIND_ADVICE])
	if poor >= 1.0:
		report.append("  Poor because: body hidden %d%%, over %d m away %d%%, from straight above %d%%" % [
			roundi(share.call(func(s: Dictionary) -> bool: return s.seen and s.quality < GOOD and s.view.body < GOOD)), CAMERA_NEAR,
			roundi(share.call(func(s: Dictionary) -> bool: return s.seen and s.quality < GOOD and s.view.far)),
			roundi(share.call(func(s: Dictionary) -> bool: return s.seen and s.quality < GOOD and s.view.steep))])
	for camera in cameras:
		if _scan.inside_brush(camera.point):
			warnings.append("Camera %s at %s is inside a brush." % [camera.title, Scan.map_text(camera.point)])
	var idle := PackedStringArray()
	for camera in cameras:
		if camera.chosen / total < 0.01:
			idle.append(camera.title)
	if idle.size():
		report.append("  Hardly ever used (under 1%% of the floor): %s" % ", ".join(idle))
	_report_patches(spots, cameras, "Out of view (red):", func(s: Dictionary) -> bool: return s.seen == 0)
	_report_patches(spots, cameras, "Poor view (yellow):", func(s: Dictionary) -> bool: return s.seen > 0 and s.quality < GOOD)
	_suggest(spots)


## How well a camera shows a player standing at point. Only for cameras that can see the head.
func _view(camera: Vector3, point: Vector3) -> Dictionary:
	var visible := 0
	for height in BODY:
		if _scan.ray(camera, point + Vector3.UP * height, Scan.PICTURE).is_empty():
			visible += 1
	var away := point + Vector3.UP * BODY[0] - camera
	var far := away.length() > CAMERA_NEAR
	var steep := rad_to_deg(atan2(-away.y, Vector2(away.x, away.z).length())) > CAMERA_STEEP
	var body := visible / float(BODY.size())
	return {"body": body, "far": far, "steep": steep, "quality": maxf(0.1, body) * (0.5 if steep else 1.0) * (0.6 if far else 1.0)}


func _report_patches(spots: Array[Dictionary], cameras: Array[Dictionary], title: String, test: Callable) -> void:
	var by_column := {}
	for spot in spots:
		if test.call(spot):
			by_column.get_or_add(spot.at, []).append(spot)
	var done := {}
	var patches: Array[Array] = []
	for at: Vector2i in by_column:
		for spot: Dictionary in by_column[at]:
			if done.has(spot.cell):
				continue
			done[spot.cell] = true
			var patch := [spot]
			var i := 0
			while i < patch.size():
				for side in Scan.SIDES:
					for other: Dictionary in by_column.get(patch[i].at + side * 2, []):
						if not done.has(other.cell) and absf(other.point.y - patch[i].point.y) < 0.7:
							done[other.cell] = true
							patch.append(other)
				i += 1
			if patch.size() >= 12:  # 3 m2
				patches.append(patch)
	if patches.is_empty():
		return
	patches.sort_custom(func(a: Array, b: Array) -> bool: return a.size() > b.size())
	report.append("  " + title)
	var lines: Array[String] = []
	for patch in patches:
		var cells := PackedInt32Array(patch.map(func(s: Dictionary) -> int: return s.cell))
		var middle := _middle(cells)
		var line := "  %s around %s" % [_area_text(patch.size() * 4), Scan.map_text(middle)]
		if lines.size() < 8 and cameras.size():
			line += _blame(patch, cameras)
		lines.append(line)
	report.append_array(_indented(lines, 8))


## Which camera should see this patch, and what is mostly in its way.
func _blame(patch: Array, cameras: Array[Dictionary]) -> String:
	var names := {}
	var things := {}
	for spot: Dictionary in patch:
		var camera: Dictionary = spot.camera
		if camera.is_empty():
			camera = cameras[0]
			for other in cameras:
				if other.point.distance_squared_to(spot.point) < camera.point.distance_squared_to(spot.point):
					camera = other
		names[camera.title] = names.get(camera.title, 0) + 1
		for height: float in BODY if spot.seen else BODY.slice(0, 1):
			var hit := _scan.ray(camera.point, spot.point + Vector3.UP * height, Scan.PICTURE if spot.seen else Scan.RAY)
			if hit:
				var thing := _scan.hit_name(hit)
				var kind := "a brush" if thing.begins_with("a brush") else thing
				var entry: Dictionary = things.get_or_add(kind, {"count": 0, "text": thing})
				entry.count += 1
	var text := ", nearest camera " + _most(names)
	if things.size():
		var top: Dictionary = things.values()[0]
		for thing: Dictionary in things.values():
			if thing.count > top.count:
				top = thing
		text += ", behind " + top.text
	return text


static func _most(counts: Dictionary) -> String:
	var best: String = counts.keys()[0]
	for key: String in counts:
		if counts[key] > counts[best]:
			best = key
	return best


# ------------------------------------------------------------------ camera ideas

const IDEAS := 3
const IDEA_PLACES := 700
const IDEA_SPOTS := 700

## Places on walls and under ceilings where one more camera helps most.
func _suggest(spots: Array[Dictionary]) -> void:
	var bad := spots.filter(func(s: Dictionary) -> bool: return s.quality < GOOD)
	if bad.size() < spots.size() * 0.03:
		return
	var places := _mounting_places(spots)
	places = _thinned(places, IDEA_PLACES)
	var tried := _thinned(spots, IDEA_SPOTS)
	var quality := PackedFloat32Array(tried.map(func(s: Dictionary) -> float: return s.quality))
	var distance := PackedFloat32Array(tried.map(func(s: Dictionary) -> float: return s.distance))
	# What each place would show: [index in tried, quality, distance].
	var shows: Array[Array] = []
	for place: Vector3 in places:
		var seen := []
		for i in tried.size():
			var point: Vector3 = tried[i].point
			var head := point + Vector3.UP * BODY[0]
			var away := place.distance_to(head)
			# A camera further away than the present one wouldn't be used.
			if away < CAMERA_NEAR and away < distance[i] and _scan.ray(place, head, Scan.RAY).is_empty():
				seen.append([i, _view(place, point).quality, away])
		shows.append(seen)
	var lines: Array[String] = []
	for n in IDEAS:
		var best := -1
		var most := 0.0
		for k in places.size():
			var gain := 0.0
			for entry: Array in shows[k]:
				if entry[2] < distance[entry[0]]:
					gain += entry[1] - quality[entry[0]]
			if gain > most:
				most = gain
				best = k
		if best < 0 or most / tried.size() < 0.01:
			break
		var facing := Vector3.ZERO
		for entry: Array in shows[best]:
			if entry[2] < distance[entry[0]]:
				quality[entry[0]] = entry[1]
				distance[entry[0]] = entry[2]
				facing += (tried[entry[0]].point - places[best]).normalized()
		var fine := 0
		var unseen := 0
		for value in quality:
			fine += int(value >= GOOD)
			unseen += int(value == 0.0)
		_box(places[best], Vector3.ONE * 0.4, COLOR_IDEA)
		lines.append("  security_camera at %s, angles \"20 %d 0\": then about %d%% good, %d%% out of view" % [Scan.map_text(places[best]),
			posmod(roundi(rad_to_deg(atan2(facing.x, facing.z)) / 5) * 5, 360), roundi(100.0 * fine / tried.size()), roundi(100.0 * unseen / tried.size())])
	if lines.size():
		report.append("  Places for more cameras (blue), each on top of the ones before it:")
		report.append_array(_indented(lines, IDEAS))


func _mounting_places(spots: Array[Dictionary]) -> Array:
	var places := []
	var had := {}
	for spot in spots:
		var point: Vector3 = spot.point
		var up := _scan.ray(point + Vector3.UP * 1.0, point + Vector3.UP * 7.0, Scan.BODY)
		var heights: Array[float] = [3.0, 4.0, 5.3]
		if up:
			var roof: float = up.position.y - point.y
			heights = [minf(3.4, roof - 0.28)]
			if roof > 5.5:
				heights.append(5.0)
		for height in heights:
			var place := point + Vector3.UP * height
			var key := Vector3i((place / 1.0).floor())
			if height < 2.1 or had.has(key) or _scan.inside_brush(place):
				continue
			for side in Scan.SIDES:
				var wall := Vector3(side.x, 0, side.y) * 0.65
				var low := _scan.ray(place + Vector3.DOWN * 0.1, place + Vector3.DOWN * 0.1 + wall, Scan.BODY)
				if low and _scan.ray(place + Vector3.UP * 0.1, place + Vector3.UP * 0.1 + wall, Scan.BODY):
					had[key] = true
					places.append(place)
					break
	return places


static func _thinned(list: Array, most: int) -> Array:
	if list.size() <= most:
		return list
	var kept := []
	for i in most:
		kept.append(list[i * list.size() / most])
	return kept


# ------------------------------------------------------------------ faults

func _check_faults(map_path: String) -> void:
	if map_path.is_empty():
		var builders := _level.find_children("*", "FuncGodotMap", true, false)
		if builders.size():
			var file: String = builders[0].local_map_file if builders[0].global_map_file.is_empty() else builders[0].global_map_file
			if file.begins_with("uid://") and ResourceUID.has_id(ResourceUID.text_to_id(file)):
				file = ResourceUID.get_id_path(ResourceUID.text_to_id(file))
			map_path = file if FileAccess.file_exists(file) else ""
	faults = Faults.new()
	faults.check(_level, _scan, _reached, map_path)
	warnings.append_array(faults.warnings)
	report.append("")
	report.append_array(faults.report)
	for point in faults.marks:
		_box(point + Vector3.UP * 0.75, Vector3(0.15, 1.5, 0.15), COLOR_FAULT)


# ------------------------------------------------------------------ teams

func _check_teams() -> void:
	if _scan.too_big():
		return
	teams = Teams.new()
	teams.compare(_scan, _floor, _targets)
	if teams.report.size():
		report.append("")
		report.append_array(teams.report)
	warnings.append_array(teams.warnings)
	if teams.colors.is_empty():
		return
	_vertices.clear()
	_colors.clear()
	for cell: int in teams.colors:
		_tile(_scan.cells[cell], Scan.CELL, teams.colors[cell])
	for target in _targets:
		if target.kind in ["hostage", "cash", "hostage depot", "cash depot"]:
			_box(target.point + Vector3.UP, Vector3(0.3, 2.0, 0.3), COLOR_GOAL)
	team_overlay = _make_overlay(OVERLAY_NAME + "_teams")
	team_overlay.visible = false


# ------------------------------------------------------------------ colours in the 3D view

func _tile(point: Vector3, size: float, color: Color) -> void:
	var a := point + Vector3(-size / 2, 0.04, -size / 2) * Vector3(0.94, 1, 0.94)
	var b := a + Vector3(size * 0.94, 0, 0)
	var c := a + Vector3(size * 0.94, 0, size * 0.94)
	var d := a + Vector3(0, 0, size * 0.94)
	_vertices.append_array([a, b, c, a, c, d])
	for i in 6:
		_colors.append(color)


func _box(middle: Vector3, size: Vector3, color: Color) -> void:
	var box := BoxMesh.new()
	box.size = size
	for vertex in box.get_faces():
		_vertices.append(middle + vertex)
		_colors.append(color)


func _make_overlay(title: String) -> MeshInstance3D:
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = _vertices
	arrays[Mesh.ARRAY_COLOR] = _colors
	var material := StandardMaterial3D.new()
	material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	material.cull_mode = BaseMaterial3D.CULL_DISABLED
	material.vertex_color_use_as_albedo = true
	material.vertex_color_is_srgb = true
	material.disable_fog = true
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	mesh.surface_set_material(0, material)
	var node := MeshInstance3D.new()
	node.name = title
	node.mesh = mesh
	node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	node.gi_mode = GeometryInstance3D.GI_MODE_DISABLED
	return node


# ------------------------------------------------------------------ text

static func _area(count: int) -> float:
	return count * Scan.CELL * Scan.CELL


static func _area_text(count: int) -> String:
	return "%3d m2" % maxi(1, roundi(_area(count)))


## The cell nearest to the middle, so it's always on the floor.
func _middle(patch: PackedInt32Array) -> Vector3:
	var sum := Vector3.ZERO
	for cell in patch:
		sum += _scan.cells[cell]
	sum /= patch.size()
	var best := _scan.cells[patch[0]]
	for cell in patch:
		if _scan.cells[cell].distance_squared_to(sum) < best.distance_squared_to(sum):
			best = _scan.cells[cell]
	return best


static func _indented(lines: Array[String], most: int) -> Array[String]:
	var shown: Array[String] = []
	for line in lines.slice(0, most):
		shown.append("  " + line)
	if lines.size() > most:
		shown.append("    ... and %d more" % (lines.size() - most))
	return shown
