@tool
extends RefCounted
## Bakes a level's map/OccluderInstance3D, like the editor's "Bake Occluders" button (which scripts can't
## call), with its bake_mask and simplification distance.
##
## Unlike the button it leaves out things that would keep hiding what's behind them when they shouldn't:
## objects that move (chairs, door leaves, items: anything under a physics body that isn't static) and
## surfaces whose shader is see-through.

## False: bake exactly what the button bakes. Used to test this against it.
var skip_changing := true
var error := ""
var triangles := 0
var path := ""

var _vertices := PackedVector3Array()
var _indices := PackedInt32Array()
## "mesh id:surface:scale" -> [vertices, indices], simplified. Props repeat a lot.
var _simplified := {}
var _see_through := {}
var _distance := 0.0
var _mask := 0


## Bakes the occluder of the level under root and saves it as save_path. If the level already uses an
## occluder saved in the same folder, that file is updated instead. Returns false if nothing was baked.
func bake(root: Node3D, save_path: String) -> bool:
	var instance := root.get_node_or_null("map/OccluderInstance3D") as OccluderInstance3D
	if instance == null:
		error = "The scene has no map/OccluderInstance3D, so no occluder was baked."
		return false
	_distance = instance.bake_simplification_distance
	_mask = instance.bake_mask
	_collect(instance.get_parent(), instance.transform.affine_inverse())
	if _indices.is_empty():
		error = "There is nothing to bake an occluder from."
		return false
	path = save_path
	var occluder := instance.occluder as ArrayOccluder3D
	if occluder and occluder.resource_path.get_base_dir() == save_path.get_base_dir():
		path = occluder.resource_path
	else:
		occluder = ArrayOccluder3D.new()
	occluder.set_arrays(_vertices, _indices)
	var saved := ResourceSaver.save(occluder, path)
	if saved != OK:
		error = "Couldn't save the occluder as %s (%s)." % [path, error_string(saved)]
		return false
	occluder.take_over_path(path)  # so the scene refers to the file instead of holding a copy
	instance.occluder = occluder
	triangles = _indices.size() / 3
	return true


## xform: from node's parent (for the first call, node itself) to the occluder.
func _collect(node: Node, xform: Transform3D) -> void:
	for child in node.get_children():
		if child.owner == null:
			continue  # not part of the scene, like the button
		var child_xform := xform
		if child is Node3D:
			if not child.visible:
				continue
			if skip_changing and child is PhysicsBody3D and (not child is StaticBody3D or child is AnimatableBody3D):
				continue
			child_xform = child.transform if child.top_level else xform * child.transform
		if child is MeshInstance3D and child.mesh and child.layers & _mask:
			for surface in child.mesh.get_surface_count():
				_add_surface(child, surface, child_xform)
		_collect(child, child_xform)


func _add_surface(node: MeshInstance3D, surface: int, xform: Transform3D) -> void:
	var material := node.get_surface_override_material(surface)
	if material == null:
		material = node.mesh.surface_get_material(surface)
	if material is StandardMaterial3D and material.transparency != BaseMaterial3D.TRANSPARENCY_DISABLED:
		return
	if skip_changing and material is ShaderMaterial and _is_see_through(material.shader):
		return
	var scale := xform.basis.get_scale()
	var key := "%d:%d:%s" % [node.mesh.get_instance_id(), surface, scale.snappedf(0.001)]
	if not _simplified.has(key):
		_simplified[key] = _simplify(node.mesh, surface, Transform3D(Basis.from_scale(scale), Vector3.ZERO))
	var arrays: Array = _simplified[key]
	if arrays.is_empty():
		return
	var offset := _vertices.size()
	_vertices.append_array(Transform3D(xform.basis * Basis.from_scale(scale.inverse()), xform.origin) * (arrays[0] as PackedVector3Array))
	for index: int in arrays[1]:
		_indices.append(offset + index)


func _is_see_through(shader: Shader) -> bool:
	if shader == null:
		return false
	if not _see_through.has(shader):
		_see_through[shader] = RegEx.create_from_string("\\bALPHA\\s*=").search(shader.code) != null
	return _see_through[shader]


## [vertices, indices] of a surface, scaled, with details smaller than the simplification distance gone.
func _simplify(mesh: Mesh, surface: int, xform: Transform3D) -> Array:
	var arrays := mesh.surface_get_arrays(surface)
	if arrays.size() != Mesh.ARRAY_MAX or arrays[Mesh.ARRAY_VERTEX] == null or arrays[Mesh.ARRAY_INDEX] == null:
		return []
	if mesh is ArrayMesh and mesh.surface_get_primitive_type(surface) != Mesh.PRIMITIVE_TRIANGLES:
		return []
	var vertices: PackedVector3Array = xform * (arrays[Mesh.ARRAY_VERTEX] as PackedVector3Array)
	var indices: PackedInt32Array = arrays[Mesh.ARRAY_INDEX]
	if vertices.is_empty() or indices.is_empty():
		return []
	if not is_zero_approx(_distance):
		var plain := []
		plain.resize(Mesh.ARRAY_MAX)
		plain[Mesh.ARRAY_VERTEX] = vertices
		plain[Mesh.ARRAY_INDEX] = indices
		var bounds := AABB(vertices[0], Vector3.ZERO)
		for vertex in vertices:
			bounds = bounds.expand(vertex)
		var extent := bounds.get_longest_axis_size()
		if extent <= 0.0:
			return []
		var tool := SurfaceTool.new()
		tool.create_from_arrays(plain)
		# The error is relative to the mesh's size; 36 is the button's smallest index count (a box).
		indices = tool.generate_lod(_distance / extent, mini(indices.size(), 36))
	# Only the vertices still in use, one per position (meshes have several for normals and UVs), without
	# the triangles that collapse. After simplifying, like the button: before it, less gets simplified.
	var used := {}
	var kept := PackedVector3Array()
	var whole := PackedInt32Array()
	for i in range(0, indices.size() - 2, 3):
		var a := vertices[indices[i]]
		var b := vertices[indices[i + 1]]
		var c := vertices[indices[i + 2]]
		if a == b or b == c or c == a:
			continue
		for vertex: Vector3 in [a, b, c]:
			if not used.has(vertex):
				used[vertex] = kept.size()
				kept.append(vertex)
			whole.append(used[vertex])
	return [kept, whole] if not whole.is_empty() else []
