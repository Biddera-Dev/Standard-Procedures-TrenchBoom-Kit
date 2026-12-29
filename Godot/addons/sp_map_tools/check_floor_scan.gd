@tool
extends RefCounted
## Finds where players can walk in a level scene, for map_checker.gd.
##
## It copies the scene's collision shapes into a physics space of its own, so brushes, props and anything
## added by hand all count, and nothing in the scene changes. A player-sized body is then tried on every
## 25 cm of floor. Everything is in level space (metres).

const UNIT := 1.0 / 64.0
const CELL := 0.25
## A player steps up 20 map units, is 115 high and 32 wide.
const STEP := 20 * UNIT
const TALL := 115 * UNIT
const RADIUS := 0.24
## Cells are looked at a hair off their middle. Brushes are drawn on the same grid, and a ray running exactly
## along the side of one hits that side instead of the floor.
const OFF_GRID := Vector2(0.0037, 0.0023)
const SIDES: Array[Vector2i] = [Vector2i(1, 0), Vector2i(-1, 0), Vector2i(0, 1), Vector2i(0, -1)]
## Stops a runaway search, for example on a huge ground plane. 250000 cells are 15600 m2.
const MAX_CELLS := 250000

## Layers in our own space.
const BODY := 1  ## stops players
const RAY := 2  ## stops the ray a security camera looks for players with
const PICTURE := 4  ## hides things from a camera's picture
const BARRIER := 8  ## stops players until the round starts

## The game's physics layers that stop a player: level, furniture, prop, level_barrier, human_barrier, human_item_barrier.
const GAME_BODY := 1 | 1 << 4 | 1 << 6 | 1 << 15 | 1 << 16 | 1 << 17
## security_camera.tscn's ray, without the players themselves: level and door.
const GAME_RAY := 1 | 1 << 7
const GAME_DOOR := 1 << 7

## Every cell a player can stand on that was looked at: the point on the floor.
var cells := PackedVector3Array()
## Things that couldn't be read, for the report.
var warnings: Array[String] = []

var _space: RID
var _state: PhysicsDirectSpaceState3D
var _bodies: Array[RID] = []
var _barriers := 0
var _names := {}
var _brushes := {}
var _keep: Array[Shape3D] = []
var _top := -INF
var _bottom := INF
var _columns := {}
var _walk := {}
var _drops := {}
var _ray := PhysicsRayQueryParameters3D.new()
var _fit := PhysicsShapeQueryParameters3D.new()
var _fit_shape := CylinderShape3D.new()
var _point := PhysicsPointQueryParameters3D.new()
var _unread := {}


func _init(level: Node3D) -> void:
	_space = PhysicsServer3D.space_create()
	_collect(level, Transform3D.IDENTITY, false, "", level)
	_state = PhysicsServer3D.space_get_direct_state(_space)
	_fit_shape.radius = RADIUS
	_fit_shape.height = TALL - STEP - 0.03
	_fit.shape = _fit_shape
	_fit.collision_mask = BODY
	_fit.margin = 0.0
	for type: String in _unread:
		warnings.append("Collision of %d %s node(s) isn't read, so the check goes straight through them." % [_unread[type], type])


## Call this when done: the physics space isn't freed by itself.
func free_space() -> void:
	_state = null
	for body in _bodies:
		PhysicsServer3D.free_rid(body)
	_bodies.clear()
	if _space.is_valid():
		PhysicsServer3D.free_rid(_space)
	_space = RID()


# ------------------------------------------------------------------ copying the collision

## moving: under a body that moves (movable objects, door leaves). entity: name of what func_godot built.
func _collect(node: Node, xform: Transform3D, moving: bool, entity: String, level: Node) -> void:
	for child in node.get_children():
		if child.owner == null:
			continue
		var child_xform := xform
		if child is Node3D:
			child_xform = child.transform if child.top_level else xform * child.transform
		var child_entity := entity
		if entity.is_empty() and child.owner == level and (child is CollisionObject3D or not child.scene_file_path.is_empty() or String(child.name).begins_with("entity_")):
			child_entity = String(child.name)
		var child_moving := moving or (child is PhysicsBody3D and (not child is StaticBody3D or child is AnimatableBody3D))
		if child is PhysicsBody3D:
			_add_body(child, child_xform, child_moving, child_entity)
		elif child is MeshInstance3D and child.mesh and child.is_visible_in_tree() and _hides_without_collision(child_entity):
			var shape: Shape3D = child.mesh.create_trimesh_shape()
			if shape:
				_keep.append(shape)
				_add_shapes([[shape, child_xform]], PICTURE, child_entity, false)
		elif child is CSGShape3D and child.use_collision and child.is_root_shape() or child is GridMap:
			_unread[child.get_class()] = _unread.get(child.get_class(), 0) + 1
		_collect(child, child_xform, child_moving, child_entity, level)


func _add_body(body: PhysicsBody3D, xform: Transform3D, moving: bool, entity: String) -> void:
	var script: Script = body.get_script()
	var kind := (String(body.name) + " " + (script.resource_path.get_file() if script else "")).to_lower()
	var barrier := kind.contains("setup_barrier") or kind.contains("tdm_barrier")
	var glass := kind.contains("glass")
	var brush := entity.contains("worldspawn") or entity.contains("_func_")
	var layer := 0
	if barrier:
		layer = BARRIER  # gone once the round starts, so only for flood_setup()
		_barriers += 1
	elif body.collision_layer & GAME_BODY and not moving and not body.collision_layer & GAME_DOOR:
		layer |= BODY  # doors count as open
	if body.collision_layer & GAME_RAY and not barrier:
		layer |= RAY
		if not glass:
			layer |= PICTURE
	if layer == 0:
		return
	var thick := []
	var thin := []
	for id in body.get_shape_owners():
		if body.is_shape_owner_disabled(id) and not barrier:
			continue
		for i in body.shape_owner_get_shape_count(id):
			var shape := body.shape_owner_get_shape(id, i)
			var at := xform * body.shape_owner_get_transform(id)
			# Poles and bars under 5 units don't hide anyone.
			(thin if brush and shape is ConvexPolygonShape3D and _thickness(shape) < 5 * UNIT else thick).append([shape, at])
	_add_shapes(thick, layer, entity, brush)
	_add_shapes(thin, layer & ~PICTURE, entity, brush)


func _add_shapes(shapes: Array, layer: int, entity: String, brush: bool) -> void:
	if shapes.is_empty() or layer == 0:
		return
	var body := PhysicsServer3D.body_create()
	PhysicsServer3D.body_set_mode(body, PhysicsServer3D.BODY_MODE_STATIC)
	for entry: Array in shapes:
		var shape: Shape3D = entry[0]
		PhysicsServer3D.body_add_shape(body, shape.get_rid(), entry[1])
		if layer & BODY:
			# A box around the shape is enough to know where to start looking down from.
			var box: AABB = (entry[1] as Transform3D) * shape.get_debug_mesh().get_aabb()
			_top = maxf(_top, box.end.y)
			_bottom = minf(_bottom, box.position.y)
	PhysicsServer3D.body_set_collision_layer(body, layer)
	PhysicsServer3D.body_set_collision_mask(body, 0)
	PhysicsServer3D.body_set_space(body, _space)
	_bodies.append(body)
	_names[body] = entity
	_brushes[body] = brush


## Curtains and func_illusionary brushes: players go through them, but they block the view.
static func _hides_without_collision(entity: String) -> bool:
	for word: String in ["illusionary", "curtain", "blinds", "shrub"]:
		if entity.contains(word):
			return true
	return false


static func _thickness(shape: ConvexPolygonShape3D) -> float:
	var points := shape.points
	if points.is_empty():
		return 0.0
	var box := AABB(points[0], Vector3.ZERO)
	for point in points:
		box = box.expand(point)
	return box.get_shortest_axis_size()


# ------------------------------------------------------------------ rays

## The first thing on the way that is on one of our layers: {} if nothing.
func ray(from: Vector3, to: Vector3, layer: int) -> Dictionary:
	_ray.from = from
	_ray.to = to
	_ray.collision_mask = layer
	return _state.intersect_ray(_ray)


## What a ray hit, in words. entity_12_firm_shelf_1 becomes firm_shelf_1.
func hit_name(hit: Dictionary) -> String:
	var entity: String = _names.get(hit.rid, "")
	if _brushes.get(hit.rid, false):
		return "glass" if entity.contains("glass") else "a brush at " + map_text(hit.position)
	var parts := entity.split("_", true, 2)
	return parts[2] if parts.size() == 3 and parts[0] == "entity" and parts[1].is_valid_int() else entity


## Not for a point that only touches a brush, like a camera on a wall.
func inside_brush(point: Vector3) -> bool:
	for axis: Vector3 in [Vector3.RIGHT, Vector3.UP, Vector3.BACK]:
		if not _in_brush(point + axis * 0.01) or not _in_brush(point - axis * 0.01):
			return false
	return true


func _in_brush(point: Vector3) -> bool:
	_point.position = point
	_point.collision_mask = RAY
	for hit in _state.intersect_point(_point):
		if _brushes.get(hit.rid, false):
			return true
	return false


## A level-space position in TrenchBroom's coordinates.
static func map_position(point: Vector3) -> Vector3i:
	return Vector3i((Vector3(point.z, point.x, point.y) / UNIT).round())


static func map_text(point: Vector3) -> String:
	var at := map_position(point)
	return "%d %d %d" % [at.x, at.y, at.z]


# ------------------------------------------------------------------ the floor

func column_at(point: Vector3) -> Vector2i:
	return Vector2i(floori(point.x / CELL), floori(point.z / CELL))


## Cells (indices in cells) a player can stand on in this column.
func column(at: Vector2i) -> PackedInt32Array:
	if _columns.has(at):
		return _columns[at]
	var found := PackedInt32Array()
	var x := (at.x + 0.5) * CELL + OFF_GRID.x
	var z := (at.y + 0.5) * CELL + OFF_GRID.y
	var y := _top + 1.0
	var above := INF
	for i in 256:
		var hit := ray(Vector3(x, y, z), Vector3(x, _bottom - 1.0, z), BODY)
		if hit.is_empty():
			break
		var floor_y: float = hit.position.y
		# Something less than a step above this surface lies on it, so its top is the floor.
		if hit.normal.y > 0.1 and above - floor_y > STEP and _fits(x, floor_y, z):
			found.append(cells.size())
			cells.append(Vector3(x, floor_y, z))
		above = floor_y
		y = floor_y - 0.005
	_columns[at] = found
	return found


## Room for shoulders and head above a floor at this height. Things up to a step high can be stepped on.
func _fits(x: float, floor_y: float, z: float) -> bool:
	_fit.transform = Transform3D(Basis.IDENTITY, Vector3(x, floor_y + STEP + 0.02 + _fit_shape.height / 2, z))
	return _state.intersect_shape(_fit, 1).is_empty()


func too_big() -> bool:
	return cells.size() > MAX_CELLS


## The cell closest to a marker, or -1 if there's no standing room near it. Floor below
## it is preferred: a phone is solid, and its top isn't meant, and the cash drop-off's marker is 1.5 m up.
func cell_near(point: Vector3) -> int:
	var middle := column_at(point)
	var best := -1
	var closest := 1.5
	for i in range(-5, 6):
		for j in range(-5, 6):
			for cell in column(middle + Vector2i(i, j)):
				var away := cells[cell] - point
				var distance := Vector2(away.x, away.z).length() + (away.y * 2.0 if away.y > 0.0 else away.y * -0.3)
				if away.y > -2.0 and distance < closest:
					closest = distance
					best = cell
	return best


## The cells one step away. It always works both ways.
func walk(cell: int) -> PackedInt32Array:
	if _walk.has(cell):
		return _walk[cell]
	var found := PackedInt32Array()
	var at := column_at(cells[cell])
	for side in SIDES:
		for other in column(at + side):
			if absf(cells[other].y - cells[cell].y) <= STEP:
				found.append(other)
	_walk[cell] = found
	return found


## The cells a player lands on by stepping off an edge here.
func drops(cell: int) -> PackedInt32Array:
	if _drops.has(cell):
		return _drops[cell]
	var found := PackedInt32Array()
	var from := cells[cell]
	var at := column_at(from)
	for side in SIDES:
		var walks := false
		for other in column(at + side):
			if absf(cells[other].y - from.y) <= STEP:
				walks = true
		if walks:
			continue
		# Right below an edge there's no room for a body, so look up to 3 cells out.
		for k in range(1, 4):
			var x := from.x + side.x * CELL * k
			var z := from.z + side.y * CELL * k
			if not _fits(x, from.y, z):
				break
			var hit := ray(Vector3(x, from.y + STEP + 0.02, z), Vector3(x, _bottom - 1.0, z), BODY)
			if hit.is_empty():
				break
			var landing := -1
			for other in column(at + side * k):
				if absf(cells[other].y - hit.position.y) < 0.02:
					landing = other
			if landing >= 0 and cells[landing].y < from.y - STEP:
				found.append(landing)
				break
	_drops[cell] = found
	return found


## Every cell reachable from these, as {cell: true}. falling: also by stepping off edges.
func flood(from: PackedInt32Array, falling := false) -> Dictionary:
	var seen := {}
	var queue := PackedInt32Array()
	for cell in from:
		if cell >= 0 and not seen.has(cell):
			seen[cell] = true
			queue.append(cell)
	while queue.size() and not too_big():
		var cell := queue[queue.size() - 1]
		queue.resize(queue.size() - 1)
		var next := walk(cell)
		if falling:
			next = next + drops(cell)
		for other in next:
			if not seen.has(other):
				seen[other] = true
				queue.append(other)
	return seen


func has_barriers() -> bool:
	return _barriers > 0


## Every cell that can be walked to from these while the setup barriers are still there, as {cell: true}.
func flood_setup(from: PackedInt32Array) -> Dictionary:
	var seen := {}
	var queue := PackedInt32Array()
	for cell in from:
		if not seen.has(cell):
			seen[cell] = true
			queue.append(cell)
	while queue.size() and not too_big():
		var cell := queue[queue.size() - 1]
		queue.resize(queue.size() - 1)
		for other in walk(cell):
			if not seen.has(other) and not _in_barrier(cells[other]):
				seen[other] = true
				queue.append(other)
	return seen


func _in_barrier(point: Vector3) -> bool:
	_fit.transform = Transform3D(Basis.IDENTITY, point + Vector3.UP * (STEP + 0.02 + _fit_shape.height / 2))
	_fit.collision_mask = BARRIER
	var hit := not _state.intersect_shape(_fit, 1).is_empty()
	_fit.collision_mask = BODY
	return hit
