@tool
extends RefCounted
## The map's 64 x 64 thumbnail from what the editor's 3D view shows.
##
## The view is rendered again in a viewport of its own, without the editor's grid, icons and gizmos,
## which are on layers above the game's 20.

const SIZE := 64
## Rendered larger and scaled down, so edges stay smooth.
const RENDER := 512
const GAME_LAYERS := 0xFFFFF


## The middle square of the 3D view. null if nothing was drawn, as in a headless editor.
static func take(tree: SceneTree) -> Image:
	var view := EditorInterface.get_editor_viewport_3d(0)
	var from := view.get_camera_3d()
	var viewport := SubViewport.new()
	viewport.size = Vector2i(RENDER, RENDER)
	viewport.world_3d = view.find_world_3d()
	viewport.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	var camera := Camera3D.new()
	camera.cull_mask = GAME_LAYERS
	camera.environment = from.environment  # the Map settings preview, if it's on
	camera.attributes = from.attributes
	camera.projection = from.projection
	camera.fov = from.fov
	camera.size = from.size
	camera.near = from.near
	camera.far = from.far
	viewport.add_child(camera)
	EditorInterface.get_base_control().add_child(viewport)
	camera.global_transform = from.global_transform
	camera.make_current()
	for i in 8:  # shadows and exposure need a few frames
		await tree.process_frame
	var image := viewport.get_texture().get_image()
	viewport.queue_free()
	if image == null or image.is_empty():
		return null
	image.convert(Image.FORMAT_RGB8)
	image.resize(SIZE, SIZE, Image.INTERPOLATE_LANCZOS)
	return image
