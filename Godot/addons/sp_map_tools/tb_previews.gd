@tool
extends RefCounted
## "Textured props Godot -> TrenchBroom": gives the prop models in TrenchBroom the textures and colours they have
## in the game.
##
## The game's editor .glb files are mostly bare meshes: the materials are set in each prop's scene. This
## writes textured copies to res://tb_preview/ and points the installed .fgd files at them (keeping .bak
## copies). The game's own files are not changed.

const OUT := "tb_preview"
const SOURCE := "map_prod/entities/props"
const FGDS: Array[String] = ["StandardProcedures.fgd", "CustomMapLoader.fgd"]
## Larger textures are shrunk: TrenchBroom only needs a preview.
const MAX_SIZE := 256

var report: Array[String] = []

var _scene_of := {}  # classname -> prop scene path, from the game's FGD resources
var _pngs := {}  # texture and colour -> PNG
var _cut_out := {}  # PNGs with see-through parts


static func is_config_folder(folder: String) -> bool:
	return FileAccess.file_exists(folder.path_join(FGDS[0]))


## config: TrenchBroom's "games/Standard Procedures" folder. Gives the editor a frame now and then.
func run(config: String, tree: SceneTree) -> bool:
	if not is_config_folder(config):
		report = ["%s has no %s. Pick the TrenchBroom folder the kit's profile is in: games/Standard Procedures." % [config, FGDS[0]]]
		return false
	if not DirAccess.dir_exists_absolute("res://" + SOURCE):
		report = ["This project has no res://%s, so it isn't the decompiled game." % SOURCE]
		return false
	_find_scenes("res://map_prod/entities")
	var out := "res://" + OUT
	DirAccess.make_dir_recursive_absolute(out)
	FileAccess.open(out.path_join(".gdignore"), FileAccess.WRITE).close()  # Godot must not import or export these

	var model := RegEx.create_from_string("model\\(\\{\"path\": \"(?:%s|%s)/([^\"]+\\.glb)\"" % [SOURCE, OUT])
	var classname := RegEx.create_from_string("= (\\w+)")
	var done := {}  # model file -> true if its preview was written
	var failed: Array[String] = []
	for fgd in FGDS:
		var path := config.path_join(fgd)
		if not FileAccess.file_exists(path):
			continue
		if not FileAccess.file_exists(path + ".bak"):
			DirAccess.copy_absolute(path, path + ".bak")
		var lines := FileAccess.get_file_as_string(path).split("\n")
		for i in lines.size():
			var found := model.search(lines[i])
			if found == null:
				continue
			var file := found.get_string(1)
			if not done.has(file):
				var named := classname.search(lines[i])
				var scene: String = _scene_of.get(named.get_string(1) if named else "", _scene_of.get(file.get_file().get_basename(), ""))
				done[file] = _preview(file, scene)
				if not done[file]:
					failed.append(file)
				if done.size() % 20 == 0:
					print("SP Map Tools: %d TrenchBroom previews..." % done.size())
					await tree.process_frame
			if done[file]:
				lines[i] = lines[i].replace("\"%s/" % SOURCE, "\"%s/" % OUT)
		var written := FileAccess.open(path, FileAccess.WRITE)
		if written == null:
			report = ["Couldn't write %s (%s)." % [path, error_string(FileAccess.get_open_error())]]
			return false
		written.store_string("\n".join(lines))

	report = ["Made %d textured prop models in %s" % [done.size() - failed.size(), ProjectSettings.globalize_path(out)],
		"and pointed the .fgd files in %s at them." % config, "",
		"Restart TrenchBroom to see them. Its Game Path must be this project:",
		"  " + ProjectSettings.globalize_path("res://")]
	if failed.size():
		report.append_array(["", "Left as they were: " + ", ".join(failed)])
	return true


func _find_scenes(folder: String) -> void:
	for sub in DirAccess.get_directories_at(folder):
		_find_scenes(folder.path_join(sub))
	for file in DirAccess.get_files_at(folder):
		if file.get_extension() != "tres":
			continue
		var resource := load(folder.path_join(file))
		if resource == null or not "classname" in resource or not "scene_file" in resource:
			continue
		var scene: PackedScene = resource.scene_file
		if scene:
			_scene_of[resource.classname] = scene.resource_path


## Mesh node name -> the materials of its surfaces, in scene order.
func _materials(scene_path: String) -> Dictionary:
	var found := {}
	var scene := load(scene_path) as PackedScene if not scene_path.is_empty() else null
	if scene == null:
		return found
	var root := scene.instantiate()
	var meshes := root.find_children("*", "MeshInstance3D", true, false)
	if root is MeshInstance3D:
		meshes.push_front(root)
	for node: MeshInstance3D in meshes:
		if node.mesh == null:
			continue
		var list: Array[Material] = []
		for surface in node.mesh.get_surface_count():
			list.append(node.get_active_material(surface))
		found[String(node.name)] = list
	root.free()
	return found


## A material as {color, texture, scale, offset}.
static func _look(material: Material) -> Dictionary:
	var look := {"color": Color.WHITE, "texture": null, "scale": Vector2.ONE, "offset": Vector2.ZERO}
	if material is BaseMaterial3D:
		look.color = material.albedo_color
		look.texture = material.albedo_texture
		look.scale = Vector2(material.uv1_scale.x, material.uv1_scale.y)
		look.offset = Vector2(material.uv1_offset.x, material.uv1_offset.y)
	elif material is ShaderMaterial and material.shader:
		for uniform in material.shader.get_shader_uniform_list():
			var label := String(uniform.name).to_lower()
			var value: Variant = material.get_shader_parameter(uniform.name)
			if value is Texture2D and look.texture == null and not ["normal", "rough", "metal", "noise", "mask"].any(func(word: String) -> bool: return word in label):
				look.texture = value
			elif value is Color and ("color" in label or "tint" in label or "albedo" in label):
				look.color = value
	return look


## The preview image of a material: its texture (or plain white) multiplied by its colour.
func _png(look: Dictionary) -> PackedByteArray:
	var texture: Texture2D = look.texture
	var color: Color = look.color.clamp()
	var key := "%s|%s" % [texture.get_rid() if texture else RID(), color.to_html(false)]
	if _pngs.has(key):
		return _pngs[key]
	var image: Image = texture.get_image() if texture else null
	if image and image.is_compressed() and image.decompress() != OK:
		image = null
	if image == null or image.is_empty():
		image = Image.create_empty(4, 4, false, Image.FORMAT_RGBA8)
		image.fill(Color.WHITE)
	else:
		image = image.duplicate()
		image.clear_mipmaps()
		image.convert(Image.FORMAT_RGBA8)
		var step := ceili(maxi(image.get_width(), image.get_height()) / float(MAX_SIZE))
		if step > 1:
			image.resize(maxi(1, image.get_width() / step), maxi(1, image.get_height() / step), Image.INTERPOLATE_NEAREST)
	var data := image.get_data()
	for i in range(0, data.size(), 4):
		data[i] = roundi(data[i] * color.r)
		data[i + 1] = roundi(data[i + 1] * color.g)
		data[i + 2] = roundi(data[i + 2] * color.b)
	# See-through parts, such as around leaves, get the average colour: they would be black if drawn solid.
	var sum := Vector3.ZERO
	var solid := 0
	for i in range(0, data.size(), 4):
		if data[i + 3] >= 128:
			sum += Vector3(data[i], data[i + 1], data[i + 2])
			solid += 1
	var cut_out := solid < data.size() / 4
	if cut_out and solid:
		sum /= solid
		for i in range(0, data.size(), 4):
			if data[i + 3] < 128:
				data[i] = int(sum.x)
				data[i + 1] = int(sum.y)
				data[i + 2] = int(sum.z)
	var png := Image.create_from_data(image.get_width(), image.get_height(), false, Image.FORMAT_RGBA8, data).save_png_to_buffer()
	_pngs[key] = png
	if cut_out:
		_cut_out[png] = true
	return png


## Writes the textured copy of one .glb: the same file with its materials replaced.
func _preview(file: String, scene_path: String) -> bool:
	var bytes := FileAccess.get_file_as_bytes("res://%s/%s" % [SOURCE, file])
	if bytes.size() < 28:
		return false
	var json_length := bytes.decode_u32(12)
	var gltf: Variant = JSON.parse_string(bytes.slice(20, 20 + json_length).get_string_from_utf8())
	if not gltf is Dictionary or not gltf.has("meshes") or gltf.buffers.size() != 1:
		return false
	var bin := bytes.slice(28 + json_length, 28 + json_length + int(gltf.buffers[0].byteLength))
	var old_materials: Array = gltf.get("materials", [])
	var old_images: Array = gltf.get("images", [])
	var old_textures: Array = gltf.get("textures", [])
	gltf.materials = []
	gltf.images = []
	gltf.textures = []
	gltf.samplers = [{}]

	var mesh_nodes: Array = gltf.nodes.filter(func(node: Dictionary) -> bool: return node.has("mesh"))
	var scene := _materials(scene_path)
	var textures := {}  # PNG -> texture index
	var materials := {}
	var scaled := {}
	for index in mesh_nodes.size():
		var node: Dictionary = mesh_nodes[index]
		# Godot renames some nodes when it exports a .glb, so fall back to the mesh's place in the scene.
		var surfaces: Array = scene.get(node.get("name", ""), scene.values()[index] if scene.size() == mesh_nodes.size() else [])
		var primitives: Array = gltf.meshes[int(node.mesh)].primitives
		for surface in primitives.size():
			var primitive: Dictionary = primitives[surface]
			var old: Dictionary = old_materials[int(primitive.material)] if primitive.has("material") else {}
			var look: Dictionary
			var png: PackedByteArray
			if surface < surfaces.size() and surfaces[surface] != null:
				look = _look(surfaces[surface])
				png = _png(look)
			else:  # what the .glb itself says
				var pbr: Dictionary = old.get("pbrMetallicRoughness", {})
				var factor: Array = pbr.get("baseColorFactor", [1, 1, 1, 1])
				look = {"color": Color(factor[0], factor[1], factor[2]).linear_to_srgb(), "texture": null, "scale": Vector2.ONE, "offset": Vector2.ZERO}
				if pbr.has("baseColorTexture"):
					var image: Dictionary = old_images[int(old_textures[int(pbr.baseColorTexture.index)].source)]
					var view: Dictionary = gltf.bufferViews[int(image.bufferView)]
					png = bin.slice(int(view.get("byteOffset", 0)), int(view.get("byteOffset", 0)) + int(view.byteLength))
				else:
					png = _png(look)
			if not textures.has(png):
				gltf.images.append({"bufferView": _append(gltf, bin, png), "mimeType": "image/png", "name": "preview_%d" % gltf.images.size()})
				gltf.textures.append({"source": gltf.images.size() - 1, "sampler": 0})
				textures[png] = gltf.textures.size() - 1
			var both_sides: bool = old.get("doubleSided", false)
			var key := [textures[png], both_sides]
			if not materials.has(key):
				gltf.materials.append({"name": "preview_%d" % gltf.materials.size(), "doubleSided": both_sides,
					"pbrMetallicRoughness": {"baseColorTexture": {"index": textures[png]}, "metallicFactor": 0}})
				if _cut_out.has(png):
					gltf.materials[-1].alphaMode = "MASK"
				materials[key] = gltf.materials.size() - 1
			primitive.material = materials[key]

			# Godot's UV scale is written into the coordinates.
			var scale: Vector2 = look.scale
			var offset: Vector2 = look.offset
			if not primitive.attributes.has("TEXCOORD_0") or (scale == Vector2.ONE and offset == Vector2.ZERO):
				continue
			var uv := int(primitive.attributes.TEXCOORD_0)
			var uv_key := [uv, scale, offset]
			if not scaled.has(uv_key):
				var accessor: Dictionary = gltf.accessors[uv]
				if int(accessor.componentType) != 5126:
					continue
				var view: Dictionary = gltf.bufferViews[int(accessor.bufferView)]
				var stride := int(view.get("byteStride", 8))
				var start := int(view.get("byteOffset", 0)) + int(accessor.get("byteOffset", 0))
				var coordinates := PackedByteArray()
				coordinates.resize(int(accessor.count) * 8)
				for i in int(accessor.count):
					coordinates.encode_float(i * 8, bin.decode_float(start + i * stride) * scale.x + offset.x)
					coordinates.encode_float(i * 8 + 4, bin.decode_float(start + i * stride + 4) * scale.y + offset.y)
				gltf.accessors.append({"bufferView": _append(gltf, bin, coordinates), "componentType": 5126, "count": accessor.count, "type": "VEC2"})
				scaled[uv_key] = gltf.accessors.size() - 1
			primitive.attributes.TEXCOORD_0 = scaled[uv_key]

	gltf.buffers[0].byteLength = bin.size()
	var json := JSON.stringify(_whole(gltf), "", true, true).to_utf8_buffer()
	while json.size() % 4:
		json.append(32)
	while bin.size() % 4:
		bin.append(0)
	var out := FileAccess.open("res://%s/%s" % [OUT, file], FileAccess.WRITE)
	if out == null:
		return false
	for number in [0x46546c67, 2, 28 + json.size() + bin.size(), json.size(), 0x4e4f534a]:
		out.store_32(number)
	out.store_buffer(json)
	out.store_32(bin.size())
	out.store_32(0x004e4942)
	out.store_buffer(bin)
	return true


## Adds data to the binary chunk (bin is changed in place) and returns its new bufferView's index.
static func _append(gltf: Dictionary, bin: PackedByteArray, data: PackedByteArray) -> int:
	while bin.size() % 4:
		bin.append(0)
	gltf.bufferViews.append({"buffer": 0, "byteOffset": bin.size(), "byteLength": data.size()})
	bin.append_array(data)
	return gltf.bufferViews.size() - 1


## JSON reads every number as a float, but glTF's indices have to be written as whole numbers.
static func _whole(value: Variant) -> Variant:
	if value is float and value == floorf(value):
		return int(value)
	if value is Array:
		return value.map(_whole)
	if value is Dictionary:
		var result := {}
		for key in value:
			result[key] = _whole(value[key])
		return result
	return value
