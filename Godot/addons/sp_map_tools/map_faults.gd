@tool
extends RefCounted
## Faults that don't show in a walk-through, for map_checker.gd: things that trip players, stick into each
## other or hang in the air, faces that flicker, and entities a game mode is missing.
##
## Brushes and entities come from the .map, prop shapes from the built scene, so it works with any prop.
## Everything here is in TrenchBroom's units and axes (z is up).

const MapFile := preload("map_file.gd")
const Scan := preload("check_floor_scan.gd")

const UNIT := Scan.UNIT
const CELL := 256.0
## How deep two things have to overlap, and how far off a floor or wall something has to be.
const CLIP := 4.0
const LOOSE := 4.0
const HANGING := 16.0
## Faces closer than this behind each other flicker from a distance.
const THIN := 1.9
const TRIP_LOW := 3.0
const TRIP_HIGH := 26.0
## Faults further than this from anywhere a player can walk are scenery, and not reported.
const REACH := 192.0
const SHOWN := 8

const NONSOLID_TEXTURE := "^(special/(clip|nodraw|level_barrier|setup_barrier|skip|trigger|hint)|common/|dev/dev_glow)"
## Props that are meant to overlap or lie around.
const SOFT := "debris|trash_1|curtain|window|blinds|grate|chimney_port|elebox_wire|foliage|shrub|doorframe|door_"
const ON_WALL := "elebox_\\d|firehose|corkboard|wall_clock|acunit_\\d|radiator|timecard|notice_board|information_board|factory_board|exit_sign|firm_sign|toilet_tank|sprawl_sink|lightswitch|outlet|coatrack|industrial_lamp_1(_off)?$|wall_cabinet|mailboxes|wall_vent"
const ON_CEILING := "^(firm_lamp|street_bulb|street_house_lamp|sprawl_interior_lamp|showers_lamp)"
const UNSUPPORTED_ANYWAY := "window|blinds|chimney_port|elebox_wire|curtain|debris|exterior_lamp|foliage"

var report: Array[String] = []
var warnings: Array[String] = []
## Where the faults are, in level space, for the colours in the 3D view.
var marks := PackedVector3Array()
## Faults found, by kind, for tests.
var counts := {}

var _level: Node3D
var _scan: Scan
var _brushes: Array[Dictionary] = []
var _props: Array[Dictionary] = []
var _grid := {}
var _found := {}
## The box around everywhere a player can walk, a bit larger.
var _play := AABB()
## Where players walk: heights by 16 unit column.
var _walkable := {}


## walkable: the floor players get to, as cells of scan. scan: the checker's, for rays. map_path: the .map the scene was built from, or "".
func check(level: Node3D, scan: Scan, walkable: PackedInt32Array, map_path: String) -> void:
	_level = level
	_scan = scan
	_play = AABB(_map(scan.cells[walkable[0]]), Vector3.ZERO)
	for cell in walkable:
		var at := _map(scan.cells[cell])
		_play = _play.expand(at)
		_walkable.get_or_add(Vector2i(floori(at.x / 16.0), floori(at.y / 16.0)), []).append(at.z)
	_play = _play.grow(REACH)
	var file := MapFile.new()
	if map_path.is_empty() or not file.open(map_path):
		warnings.append("There's no .map in the FuncGodotMap node, so brushes and missing entities weren't checked.")
	else:
		_read_brushes(file)
		_check_setup(file)
	_read_props()
	_index(_brushes + _props)
	_check_tripping()
	_check_clipping()
	_check_hanging()
	_check_faces()
	_write_report()


# ------------------------------------------------------------------ reading

func _read_brushes(file: MapFile) -> void:
	var lines := file._lines
	var face := RegEx.create_from_string("^\\(\\s*(\\S+)\\s+(\\S+)\\s+(\\S+)\\s*\\)\\s*\\(\\s*(\\S+)\\s+(\\S+)\\s+(\\S+)\\s*\\)\\s*\\(\\s*(\\S+)\\s+(\\S+)\\s+(\\S+)\\s*\\)\\s*(\\S+)")
	var nonsolid := RegEx.create_from_string(NONSOLID_TEXTURE)
	for entity in file.entities + file.brush_groups:
		var cls: String = entity.props.get("classname", "")
		if cls.contains("barrier") or cls.begins_with("trigger"):
			continue
		var faces := []
		var depth := 0
		for i in range(entity.first, entity.last + 1):
			var line := lines[i].strip_edges()
			if line.begins_with("{"):
				depth += 1
				faces = []
			elif line.begins_with("}"):
				if depth == 2:
					_add_brush(faces, cls, nonsolid)
				depth -= 1
			elif depth == 2:
				var found := face.search(line)
				if found:
					var points: Array[Vector3] = []
					for k in 3:
						points.append(Vector3(found.get_string(k * 3 + 1).to_float(), found.get_string(k * 3 + 2).to_float(), found.get_string(k * 3 + 3).to_float()))
					faces.append([points, found.get_string(10)])


func _add_brush(faces: Array, cls: String, nonsolid: RegEx) -> void:
	var normals: Array[Vector3] = []
	var distances: Array[float] = []
	var textures: Array[String] = []
	var unseen := 0
	for entry: Array in faces:
		var p: Array[Vector3] = entry[0]
		var normal := (p[2] - p[0]).cross(p[1] - p[0]).normalized()
		if normal == Vector3.ZERO:
			return
		normals.append(normal)
		distances.append(normal.dot(p[0]))
		textures.append(entry[1])
		unseen += int(nonsolid.search(entry[1]) != null)
	if unseen == faces.size():
		return
	var verts := PackedVector3Array()
	for i in normals.size():
		for j in range(i + 1, normals.size()):
			var edge := normals[i].cross(normals[j])
			if edge.length_squared() < 1e-8:
				continue
			for k in range(j + 1, normals.size()):
				var det := edge.dot(normals[k])
				if absf(det) < 1e-5:
					continue
				var point := (normals[j].cross(normals[k]) * distances[i] + normals[k].cross(normals[i]) * distances[j] + edge * distances[k]) / det
				var inside := true
				for o in normals.size():
					if normals[o].dot(point) - distances[o] > 0.1:
						inside = false
						break
				if inside:
					verts.append(point)
	if verts.size() < 4:
		return
	var box := _box_of(verts)
	var polys: Array[PackedVector3Array] = []
	for i in normals.size():
		var poly := PackedVector3Array()
		for v in verts:
			if absf(normals[i].dot(v) - distances[i]) < 0.1:
				poly.append(v)
		polys.append(poly)
	_brushes.append({"brush": true, "cls": cls, "name": textures[0].get_file() + " brush", "verts": verts, "axes": normals, "box": box,
		"distances": distances, "textures": textures, "polys": polys, "solid": not cls.contains("illusionary")})


## The props func_godot built, and the movable objects, as the boxes of their collision and of their meshes.
func _read_props() -> void:
	var holders: Array[Node] = []
	for child in _level.find_children("*", "FuncGodotMap", true, false):
		holders.append(child)
	var objects := _level.get_node_or_null("map/objects")
	if objects:
		holders.append(objects)
	for holder in holders:
		_read_under(holder)


func _read_under(holder: Node) -> void:
	for node in holder.get_children():
		if not node is Node3D:
			continue
		var title := String(node.name)
		if title.begins_with("group_") or title.begins_with("layer_"):
			_read_under(node)
			continue
		if title.contains("worldspawn") or title.contains("_func_"):
			continue
		var parts := title.split("_", true, 2)
		if parts.size() == 3 and parts[0] == "entity" and parts[1].is_valid_int():
			title = parts[2]
		var solid: Array[Dictionary] = []
		var seen: Array[Vector3] = []
		_shapes(node, _transform(node), solid, seen)
		var visible := _box_of(PackedVector3Array(seen)) if seen.size() else AABB()
		# The mesh holds things up too, also where there's no collision, but nothing clips into it or trips on it.
		if seen.size():
			var corners := PackedVector3Array()
			for i in 8:
				corners.append(visible.get_endpoint(i))
			solid.append({"brush": false, "verts": corners, "axes": [Vector3.RIGHT, Vector3.UP, Vector3.BACK] as Array[Vector3], "box": visible, "solid": false})
		for shape in solid:
			shape.name = title
			shape.owner = node
			shape.visual = visible if visible.size != Vector3.ZERO else shape.box
			shape.xform = _transform(node)
			_props.append(shape)


func _shapes(node: Node, xform: Transform3D, solid: Array[Dictionary], seen: Array[Vector3]) -> void:
	if node is MeshInstance3D and node.mesh:
		for corner in _corners(node.mesh.get_aabb(), xform):
			seen.append(_map(corner))
	elif node is CollisionShape3D and node.shape and not node.disabled and node.get_parent() is PhysicsBody3D:
		var verts := PackedVector3Array()
		for corner in _corners(node.shape.get_debug_mesh().get_aabb(), xform):
			verts.append(_map(corner))
		var axes: Array[Vector3] = []
		for axis: Vector3 in [xform.basis.x, xform.basis.y, xform.basis.z]:
			axes.append(Vector3(axis.z, axis.x, axis.y).normalized())
		solid.append({"brush": false, "verts": verts, "axes": axes, "box": _box_of(verts), "solid": true})
	for child in node.get_children():
		if child is Node3D:
			_shapes(child, xform * child.transform, solid, seen)


## In level space, also when the level isn't in the tree.
func _transform(node: Node3D) -> Transform3D:
	var xform := node.transform
	var parent := node.get_parent()
	while parent and parent != _level:
		if parent is Node3D:
			xform = parent.transform * xform
		parent = parent.get_parent()
	return xform


static func _corners(box: AABB, xform: Transform3D) -> Array[Vector3]:
	var corners: Array[Vector3] = []
	for i in 8:
		corners.append(xform * box.get_endpoint(i))
	return corners


static func _map(point: Vector3) -> Vector3:
	return Vector3(point.z, point.x, point.y) / UNIT


static func _metres(point: Vector3) -> Vector3:
	return Vector3(point.y, point.z, point.x) * UNIT


static func _box_of(points: PackedVector3Array) -> AABB:
	var box := AABB(points[0], Vector3.ZERO)
	for point in points:
		box = box.expand(point)
	return box


# ------------------------------------------------------------------ neighbours and overlap

func _index(things: Array) -> void:
	for thing: Dictionary in things:
		for key in _keys(thing.box):
			if not _grid.has(key):
				_grid[key] = []
			_grid[key].append(thing)


static func _keys(box: AABB) -> Array[Vector2i]:
	var keys: Array[Vector2i] = []
	for x in range(floori(box.position.x / CELL), floori(box.end.x / CELL) + 1):
		for y in range(floori(box.position.y / CELL), floori(box.end.y / CELL) + 1):
			keys.append(Vector2i(x, y))
	return keys


func _near(box: AABB) -> Array:
	var found := []
	var had := {}
	for key in _keys(box):
		for thing: Dictionary in _grid.get(key, []):
			if not had.has(thing.verts) and box.intersects(thing.box):
				had[thing.verts] = true
				found.append(thing)
	return found


## Along the face directions of both: how deep they overlap (positive), or how far apart they are (negative).
static func _overlap(a: Dictionary, b: Dictionary) -> float:
	var least := INF
	for axes: Array in [[Vector3.RIGHT, Vector3.UP, Vector3.BACK], a.axes, b.axes]:
		for axis: Vector3 in axes:
			var a0 := INF
			var a1 := -INF
			var b0 := INF
			var b1 := -INF
			for p: Vector3 in a.verts:
				var t := p.dot(axis)
				a0 = minf(a0, t)
				a1 = maxf(a1, t)
			for p: Vector3 in b.verts:
				var t := p.dot(axis)
				b0 = minf(b0, t)
				b1 = maxf(b1, t)
			least = minf(least, minf(a1 - b0, b1 - a0))
	return least


static func _matches(pattern: String, text: String) -> bool:
	return RegEx.create_from_string(pattern).search(text) != null


# ------------------------------------------------------------------ faults

func _add(kind: String, weight: float, point: Vector3, text: String) -> void:
	if not _play.has_point(point):
		return
	if _found.get(kind, []).any(func(entry: Array) -> bool: return entry[2].is_equal_approx(point)):
		return  # one line for a place
	if not _found.has(kind):
		_found[kind] = []
	_found[kind].append([weight, "%s at %d %d %d%s" % [text.get_slice("|", 0), roundi(point.x), roundi(point.y), roundi(point.z), text.get_slice("|", 1) if text.contains("|") else ""], point])


## The height of the floor players walk on at a point, near z, or NAN.
func _floor_at(x: float, y: float, z: float) -> float:
	for height: float in _walkable.get(Vector2i(floori(x / 16.0), floori(y / 16.0)), []):
		if absf(height - z) < 8.0:
			return height
	return NAN


## Low solid things standing in the open. Players balance on physics feet, so these trip them. Pieces that
## touch count as one thing.
func _check_tripping() -> void:
	var small: Array[Dictionary] = []
	var tall: Array[Dictionary] = []
	for thing: Dictionary in _brushes + _props:
		var size: Vector3 = thing.box.size
		if not thing.solid or thing.brush and minf(size.x, size.y) >= 64 and size.z <= 90:
			continue  # not in the way, or a floor, platform or step
		if size.z > 90:
			tall.append(thing)
		else:
			small.append(thing)
	var group: Array[int] = []
	var index := {}
	for i in small.size():
		group.append(i)
		index[small[i].verts] = i
	var root := func(i: int) -> int:
		while group[i] != i:
			i = group[i]
		return i
	for i in small.size():
		if _is_long(small[i]):
			continue  # a pipe or beam trips on its own, and would join everything along it
		for other: Dictionary in _near(small[i].box.grow(2.0)):
			var j: int = index.get(other.verts, -1)
			if j >= 0 and not _is_long(small[j]) and root.call(i) != root.call(j):
				group[root.call(i)] = root.call(j)
	var pieces := {}
	for i in small.size():
		pieces.get_or_add(root.call(i), []).append(small[i])
	for piece: Array in pieces.values():
		var box: AABB = piece[0].box
		for part: Dictionary in piece:
			box = box.merge(part.box)
		var wide := minf(box.size.x, box.size.y)
		if wide < (4.0 if _is_long(piece[0]) else 9.0) or box.size.z > 90:
			continue  # too thin or too tall
		var middle := box.get_center()
		var sides: Array[Vector2] = [Vector2(box.position.x - 20, middle.y), Vector2(box.end.x + 20, middle.y), Vector2(middle.x, box.position.y - 20), Vector2(middle.x, box.end.y + 20)]
		var floors: Array[float] = []
		for side in sides:
			var floor_z := _floor_at(side.x, side.y, box.position.z)
			if not is_nan(floor_z):
				floors.append(floor_z)
		# Players only walk over a long piece across its width, so its ends don't count.
		if _is_long(piece[0]):
			floors = _floor_across(box)
		if floors.size() < (2 if _is_long(piece[0]) else 3):
			continue  # at an edge or not on the floor
		var base: float = floors.min()
		var high := box.end.z - base
		if high < TRIP_LOW or high > TRIP_HIGH:
			continue
		# Against something tall, players don't run into it.
		var beside := box.grow(32.0)
		if tall.any(func(other: Dictionary) -> bool: return other.box.intersects(beside) and other.box.position.z < base + 40 and other.box.end.z > base + 72):
			continue
		_add("TRIP", -high, Vector3(middle.x, middle.y, base), "%s|, %d units high" % [piece[0].name, roundi(high)])


## The floor heights beside a long piece, where there is floor on both sides of it for more than a little of
## its length. Empty along an edge, like the foot of a roof railing.
func _floor_across(box: AABB) -> Array[float]:
	var along := 0 if box.size.x > box.size.y else 1
	var across := 1 - along
	var floors: Array[float] = []
	var samples := 0
	var both := 0
	var at := box.position[along] + 8.0
	while at < box.end[along]:
		var found: Array[float] = []
		for edge: Array in [[box.position[across], -1.0], [box.end[across], 1.0]]:
			for out: float in [20.0, 36.0, 52.0]:
				var spot := Vector2.ZERO
				spot[along] = at
				spot[across] = edge[0] + edge[1] * out
				var floor_z := _floor_at(spot.x, spot.y, box.position.z)
				if not is_nan(floor_z):
					found.append(floor_z)
					break
		samples += 1
		if found.size() == 2:
			both += 1
			floors.append_array(found)
		at += 16.0
	if both <= samples * 0.3:
		floors.clear()
	return floors


static func _is_long(thing: Dictionary) -> bool:
	var size: Vector3 = thing.box.size
	return maxf(size.x, size.y) > 200 and minf(size.x, size.y) < 32


func _check_clipping() -> void:
	var done := {}
	for prop in _props:
		if not prop.solid or _matches(SOFT, prop.name):
			continue
		for other: Dictionary in _near(prop.box):
			if not other.solid or not other.brush and (other.owner == prop.owner or _matches(SOFT, other.name)):
				continue
			var key: Array = [prop.owner, other.owner if not other.brush else other.verts]
			if done.has(key) or not other.brush and done.has([other.owner, prop.owner]):
				continue
			var depth := _overlap(prop, other)
			if depth > CLIP:
				done[key] = true
				_add("CLIP", depth, prop.box.get_center(), "%s|, %d units into %s" % [prop.name, roundi(depth), other.name])


## Brushes joined to nothing that leads to the ground, and props with a gap between them and what holds them.
func _check_hanging() -> void:
	var things := _brushes + _props
	var parent: Array[int] = []  # not packed: the lambda has to see the changes
	var index := {}
	for i in things.size():
		parent.append(i)
		index[things[i].verts] = i
	var root := func(i: int) -> int:
		while parent[i] != i:
			i = parent[i]
		return i
	for i in things.size():
		for other: Dictionary in _near(things[i].box.grow(LOOSE)):
			var j: int = index[other.verts]
			if j <= i:
				continue
			var a: int = root.call(i)
			var b: int = root.call(j)
			if a != b and _overlap(things[i], other) > -LOOSE:
				parent[a] = b
	# Parts of one prop always belong together.
	var first := {}
	for i in range(_brushes.size(), things.size()):
		var owner: Node = things[i].owner
		if first.has(owner):
			parent[root.call(i)] = root.call(first[owner])
		else:
			first[owner] = i
	var ground := -1
	for i in _brushes.size():
		if ground < 0 or _brushes[i].box.size.x * _brushes[i].box.size.y > _brushes[ground].box.size.x * _brushes[ground].box.size.y:
			ground = i
	if ground >= 0:
		var pieces := {}
		for i in _brushes.size():
			var r: int = root.call(i)
			if r != root.call(ground):
				if not pieces.has(r):
					pieces[r] = []
				pieces[r].append(things[i])
		for piece: Array in pieces.values():
			var box: AABB = piece[0].box
			for part: Dictionary in piece:
				box = box.merge(part.box)
			var gap := INF
			for other: Dictionary in _near(box.grow(64)):
				if piece.has(other) or root.call(index[other.verts]) == root.call(index[piece[0].verts]):
					continue
				for part: Dictionary in piece:
					gap = minf(gap, maxf(0.0, -_overlap(part, other)))
			_add("HANGING" if gap >= HANGING else "LOOSE", minf(gap, 1000), box.get_center(),
				"%s|, %s from anything that holds it" % [piece[0].name, "over 64 units" if gap > 64 else "%d units" % roundi(gap)])
	_check_prop_support()


func _check_prop_support() -> void:
	var done := {}
	for prop in _props:
		if done.has(prop.owner) or _matches(UNSUPPORTED_ANYWAY, prop.name):
			continue
		done[prop.owner] = true
		var box: AABB = prop.visual
		var middle := box.get_center()
		var gap := 0.0
		var what := ""
		if _matches(ON_CEILING, prop.name):
			gap = _gap(prop.owner, [Vector3(middle.x, middle.y, box.end.z)], Vector3(0, 0, 1))
			what = "below the ceiling"
		elif _matches(ON_WALL, prop.name):
			gap = INF
			for side: Vector3 in [Vector3(1, 0, 0), Vector3(-1, 0, 0), Vector3(0, 1, 0), Vector3(0, -1, 0)]:
				gap = minf(gap, _gap(prop.owner, [middle + side * (box.size / 2)], side))
			what = "off the wall"
		else:
			var under: Array[Vector3] = []
			for u: float in [0.15, 0.5, 0.85]:
				for v: float in [0.15, 0.5, 0.85]:
					under.append(box.position + box.size * Vector3(u, v, 0))
			gap = _gap(prop.owner, under, Vector3(0, 0, -1))
			what = "above the floor"
		if gap > (1.5 if what == "off the wall" else 3.0):
			_add("FLOATING", gap, middle, "%s|, %s %s" % [prop.name, "more than 40 units" if gap > 40 else "%d units" % roundi(gap), what])


## How far it is from these points to the nearest other thing, up to 41. 2 units of sinking in count as touching.
func _gap(owner: Node, points: Array, way: Vector3) -> float:
	var best := 41.0
	for point: Vector3 in points:
		var from := point - way * 2.0
		var reach := AABB(from, Vector3.ZERO).expand(point + way * 40.0).grow(1.0)
		for other: Dictionary in _near(reach):
			if not other.brush and other.owner == owner:
				continue
			var g := -2.0
			while g < best:
				if _inside(other, point + way * g):
					best = maxf(0.0, g)
					break
				g += 0.5
	return best


static func _inside(thing: Dictionary, point: Vector3) -> bool:
	if not thing.box.grow(0.2).has_point(point):
		return false
	for axis: Vector3 in thing.axes:
		var low := INF
		var high := -INF
		for v: Vector3 in thing.verts:
			var t := v.dot(axis)
			low = minf(low, t)
			high = maxf(high, t)
		var at := point.dot(axis)
		if at < low - 0.1 or at > high + 0.1:
			return false
	return true


## Faces that look the same way, in one plane or just behind each other, with different textures.
func _check_faces() -> void:
	var done := {}
	var index := {}
	for i in _brushes.size():
		index[_brushes[i].verts] = i
	for i in _brushes.size():
		var a := _brushes[i]
		for b: Dictionary in _near(a.box.grow(THIN)):
			if not b.brush or index[b.verts] <= i or a.cls == "func_glass" or b.cls == "func_glass":
				continue
			for f in a.axes.size():
				for g in b.axes.size():
					var normal: Vector3 = a.axes[f]
					var gap: float = absf(a.distances[f] - b.distances[g])
					if normal.dot(b.axes[g]) < 0.9999 or gap > THIN or a.textures[f] == b.textures[g] or a.textures[f].contains("nodraw") or b.textures[g].contains("nodraw"):
						continue
					var one := _box_of(a.polys[f]) if a.polys[f].size() > 2 else AABB()
					var two := _box_of(b.polys[g]) if b.polys[g].size() > 2 else AABB()
					var flat := normal.abs().max_axis_index()
					if normal.abs()[flat] < 0.9:
						continue
					var u := (flat + 1) % 3
					var v := (flat + 2) % 3
					var width := minf(one.end[u], two.end[u]) - maxf(one.position[u], two.position[u])
					var height := minf(one.end[v], two.end[v]) - maxf(one.position[v], two.position[v])
					var thin := gap > 0.05
					if width < (6.0 if thin else 2.0) or height < (6.0 if thin else 2.0) or thin and width * height < 300:
						continue
					var front: Dictionary = a if a.distances[f] >= b.distances[g] else b
					var at := Vector3.ZERO
					at[u] = (maxf(one.position[u], two.position[u]) + minf(one.end[u], two.end[u])) / 2
					at[v] = (maxf(one.position[v], two.position[v]) + minf(one.end[v], two.end[v])) / 2
					at[flat] = (a.polys[f] if front == a else b.polys[g])[0][flat]
					if _covered(at + normal * 1.5):
						continue
					var key := [front.verts, b.textures[g] if front == a else a.textures[f]]
					if done.has(key):
						continue
					done[key] = true
					_add("FLICKER", width * height, at, "%s and %s|, %s" % [a.textures[f].get_file(), b.textures[g].get_file(),
						"%.1f units apart: flickers from a distance" % gap if thin else "in the same plane"])


func _covered(point: Vector3) -> bool:
	for other: Dictionary in _near(AABB(point, Vector3.ZERO).grow(1.0)):
		if other.brush and other.cls != "func_glass" and _inside(other, point):
			return true
	return false


## Entities a game mode can't do without.
func _check_setup(file: MapFile) -> void:
	var have := {}
	for entity in file.entities:
		var cls: String = entity.props.get("classname", "")
		have[cls] = have.get(cls, 0) + 1
	var lines: Array[String] = []
	for team: String in ["police_spawnpoint", "bandit_spawnpoint"]:
		if have.get(team, 0) < 4:
			lines.append("%d %s: place 4-8" % [have.get(team, 0), team])
	for pair: Array in [["hostage_spawnpoint", "hostage_depot"], ["duffel_spawnpoint", "duffel_depot"]]:
		if have.has(pair[0]) != have.has(pair[1]):
			lines.append("there is a %s but no %s" % (pair if have.has(pair[0]) else [pair[1], pair[0]]))
	if not have.has("security_camera"):
		lines.append("no security_camera, so spectators have nothing to look through")
	if not have.has("level_camera"):
		lines.append("no level_camera for the overview while waiting")
	if have.get("capture_point", 0) > 0 and have.capture_point < 6:
		lines.append("%d capture_point: VIP needs 6 or more" % have.capture_point)
	counts.SETUP = lines.size()
	if lines.size():
		report.append("  SETUP (%d)" % lines.size())
		for line in lines:
			report.append("    " + line)


func _write_report() -> void:
	var titles := {
		"TRIP": "low things in the open that trip players",
		"CLIP": "props stuck into something",
		"HANGING": "brushes hanging in the air",
		"LOOSE": "brushes just off what should hold them",
		"FLOATING": "props with a gap to the floor, wall or ceiling",
		"FLICKER": "faces that flicker",
	}
	for kind: String in titles:
		var list: Array = _found.get(kind, [])
		counts[kind] = list.size()
		if list.is_empty():
			continue
		list.sort_custom(func(a: Array, b: Array) -> bool: return a[0] > b[0])
		report.append("  %s (%d): %s" % [kind, list.size(), titles[kind]])
		for entry: Array in list.slice(0, SHOWN):
			report.append("    " + entry[1])
			marks.append(_metres(entry[2]))
		if list.size() > SHOWN:
			report.append("    ... and %d more" % (list.size() - SHOWN))
	report.insert(0, "FAULTS" if report.size() or _found.size() else "FAULTS    none found")
