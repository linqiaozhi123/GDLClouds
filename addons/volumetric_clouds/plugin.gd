@tool
extends EditorPlugin

const Clouds := preload("res://addons/volumetric_clouds/clouds.gd")
const Inspector := preload("res://addons/volumetric_clouds/editor/inspector.gd")
const Exporter := preload("res://addons/volumetric_clouds/editor/export.gd")
const EXAMPLE := "res://addons/volumetric_clouds/examples/quick_start.tscn"
enum Action { ADD, PREVIEW, SAVE, LOAD, EXAMPLE_SCENE, DAYLIGHT_SCENE, CUMULUS_SCENE, FAST_SCENE, GROUP_SCENE }

var _inspector: Inspector
var _exporter: EditorExportPlugin
var _menu: MenuButton
var _dialog: EditorFileDialog
var _file_node: Clouds
var _preview_node: Clouds
var _editor_camera: Camera3D
var _old_compositor: Compositor
var _editor_compositor: Compositor
var _effect: Clouds.Effect
var _offset := Vector2.ZERO


func _enter_tree() -> void:
	set_process(false)
	_inspector = Inspector.new()
	_inspector.preview_requested.connect(_toggle_preview)
	_inspector.weather_requested.connect(_show_file_dialog)
	add_inspector_plugin(_inspector)
	_exporter = Exporter.new()
	add_export_plugin(_exporter)
	_menu = MenuButton.new()
	_menu.text = "GDLClouds"
	_menu.tooltip_text = "GDLClouds · 添加云层、预览和分享天气"
	_menu.icon = EditorInterface.get_editor_theme().get_icon("Environment", "EditorIcons")
	add_control_to_container(CONTAINER_SPATIAL_EDITOR_MENU, _menu)
	var popup := _menu.get_popup()
	popup.add_item("添加体积云", Action.ADD)
	popup.add_check_item("实时预览", Action.PREVIEW)
	popup.add_separator()
	popup.add_item("导出天气…", Action.SAVE)
	popup.add_item("导入天气…", Action.LOAD)
	popup.add_separator()
	popup.add_item("打开示例场景", Action.EXAMPLE_SCENE)
	popup.add_item("打开晴天云塔示例", Action.DAYLIGHT_SCENE)
	popup.add_item("打开积云 v4 示例", Action.CUMULUS_SCENE)
	popup.add_item("打开积云 v4 优化版", Action.FAST_SCENE)
	popup.add_item("打开积云 v4 云群", Action.GROUP_SCENE)
	popup.about_to_popup.connect(_refresh_menu)
	popup.id_pressed.connect(_choose)
	scene_changed.connect(_scene_changed)
	main_screen_changed.connect(_screen_changed)
	_dialog = EditorFileDialog.new()
	_dialog.access = FileDialog.ACCESS_FILESYSTEM
	_dialog.filters = PackedStringArray(["*.json ; GDLClouds 天气"])
	_dialog.file_selected.connect(_weather_file)
	EditorInterface.get_base_control().add_child(_dialog)


func _exit_tree() -> void:
	_stop_preview()
	if is_instance_valid(_dialog):
		_dialog.queue_free()
	if is_instance_valid(_menu):
		remove_control_from_container(CONTAINER_SPATIAL_EDITOR_MENU, _menu)
		_menu.queue_free()
	if _inspector:
		remove_inspector_plugin(_inspector)
	if _exporter:
		remove_export_plugin(_exporter)


func _scene_changed(_root: Node) -> void:
	_stop_preview()


func _screen_changed(screen: String) -> void:
	if screen != "3D":
		_stop_preview()


func _notice(text: String, warning := false) -> void:
	EditorInterface.get_editor_toaster().push_toast(text,
		EditorToaster.SEVERITY_WARNING if warning else EditorToaster.SEVERITY_INFO)


func _find_clouds() -> Clouds:
	var root := EditorInterface.get_edited_scene_root()
	if not root:
		return null
	for item in EditorInterface.get_selection().get_selected_nodes():
		if item is Clouds and (item == root or root.is_ancestor_of(item)):
			return item
	if root is Clouds:
		return root
	for item in root.find_children("*", "", true, false):
		if item is Clouds:
			return item
	return null


func _refresh_menu() -> void:
	var popup := _menu.get_popup()
	var target := _find_clouds()
	popup.set_item_text(popup.get_item_index(Action.ADD), "选中体积云" if target else "添加体积云")
	popup.set_item_checked(popup.get_item_index(Action.PREVIEW), is_instance_valid(_preview_node))
	for id in [Action.SAVE, Action.LOAD]:
		popup.set_item_disabled(popup.get_item_index(id), not target)


func _choose(id: int) -> void:
	if id == Action.FAST_SCENE:
		EditorInterface.open_scene_from_path("res://addons/volumetric_clouds/examples/hero_cloud_v4_fast.tscn")
		return
	if id == Action.GROUP_SCENE:
		EditorInterface.open_scene_from_path("res://addons/volumetric_clouds/examples/hero_cloud_v4_group.tscn")
		return
	if id == Action.CUMULUS_SCENE:
		EditorInterface.open_scene_from_path("res://addons/volumetric_clouds/examples/hero_cloud_v4.tscn")
		return
	if id == Action.DAYLIGHT_SCENE:
		EditorInterface.open_scene_from_path("res://addons/volumetric_clouds/examples/daylight.tscn")
		return
	if id == Action.EXAMPLE_SCENE:
		EditorInterface.open_scene_from_path(EXAMPLE)
		return
	if id == Action.PREVIEW and is_instance_valid(_preview_node):
		_stop_preview()
		return
	var target := _find_clouds()
	var added := not is_instance_valid(target)
	if added and id in [Action.ADD, Action.PREVIEW]:
		target = _add_clouds()
	if not target:
		return
	if id in [Action.ADD, Action.PREVIEW]:
		_select(target)
		if added or id == Action.PREVIEW:
			_start_preview(target)
		return
	_show_file_dialog(target, id == Action.SAVE)


func _toggle_preview(target: Node) -> void:
	if target == _preview_node:
		_stop_preview()
	elif target is Clouds:
		EditorInterface.set_main_screen_editor("3D")
		_start_preview(target)


func _show_file_dialog(target: Node, saving: bool) -> void:
	_file_node = target as Clouds
	_dialog.file_mode = FileDialog.FILE_MODE_SAVE_FILE if saving else FileDialog.FILE_MODE_OPEN_FILE
	_dialog.title = "导出天气参数" if saving else "导入天气参数"
	_dialog.current_file = "weather.json" if saving else ""
	_dialog.popup_centered_ratio(.6)


func _select(target: Node) -> void:
	var selected := EditorInterface.get_selection()
	selected.clear()
	selected.add_node(target)
	EditorInterface.edit_node(target)


func _add_clouds() -> Clouds:
	var root := EditorInterface.get_edited_scene_root()
	if not root or root is CanvasItem:
		_notice("请先创建或打开一个 3D 场景。", true)
		return null
	var node := Clouds.new()
	node.apply_preset(Clouds.Preset.FAIR_WEATHER)
	node.name = "VolumetricClouds"
	var undo := get_undo_redo()
	undo.create_action("添加体积云", UndoRedo.MERGE_DISABLE, root)
	# A new 3D scene can run immediately. Never replace an existing camera.
	var has_camera := root is Camera3D
	for child in root.find_children("*", "Camera3D", true, false):
		if child.get_viewport() == root.get_viewport():
			has_camera = true
			break
	if not has_camera:
		var camera := Camera3D.new()
		camera.name = "Camera3D"
		camera.position = Vector3(0., 2., 0.)
		camera.rotation_degrees.x = 17.
		camera.far = 75000.
		_queue_child(undo, root, camera)
	_queue_child(undo, root, node)
	undo.commit_action()
	return node


func _queue_child(undo: EditorUndoRedoManager, root: Node, child: Node) -> void:
	undo.add_do_method(root, "add_child", child, true)
	undo.add_do_method(child, "set_owner", root)
	undo.add_do_reference(child)
	undo.add_undo_method(root, "remove_child", child)


func _weather_file(path: String) -> void:
	if not is_instance_valid(_file_node) or not _file_node.is_inside_tree():
		return
	if _dialog.file_mode == FileDialog.FILE_MODE_SAVE_FILE:
		if path.get_extension().to_lower() != "json":
			path += ".json"
		var result := _file_node.save_weather(path)
		if result == OK:
			_notice("已保存天气文件 " + path.get_file())
		else:
			_notice("保存失败，" + error_string(result), true)
		return
	var values := Clouds.Weather.read(_file_node, path)
	if values.is_empty():
		_notice("天气文件无法读取或格式不正确，原参数已保留。", true)
		return
	var undo := get_undo_redo()
	undo.create_action("导入天气", UndoRedo.MERGE_DISABLE, _file_node)
	for key in values:
		undo.add_do_property(_file_node, key, values[key])
		undo.add_undo_property(_file_node, key, _file_node.get(key))
	undo.commit_action()
	_select(_file_node)
	_notice("已导入 " + path.get_file())


func _start_preview(target: Clouds) -> void:
	_stop_preview()
	if RenderingServer.get_current_rendering_method() != "forward_plus":
		_notice("实时预览需要 Forward+ 渲染器。", true)
		return
	if not RenderingServer.get_rendering_device():
		return
	var viewport := EditorInterface.get_editor_viewport_3d(0)
	var cam := viewport.get_camera_3d() if viewport else null
	if not cam or cam.projection != Camera3D.PROJECTION_PERSPECTIVE or cam == target.camera:
		_notice("请将首个 3D 视口切回透视编辑视图。", true)
		return
	var root := EditorInterface.get_edited_scene_root()
	if root and (cam == root or root.is_ancestor_of(cam)):
		_notice("请先退出场景相机预览。", true)
		return
	_preview_node = target
	_inspector.preview_node = target
	_editor_camera = cam
	_old_compositor = cam.compositor
	_effect = Clouds.Effect.new()
	var base := _old_compositor
	if not base and root:
		for item in root.find_children("*", "WorldEnvironment", true, false):
			if item.compositor and item.get_viewport() == root.get_viewport():
				base = item.compositor
				break
	_editor_compositor = Clouds.compositor_with_clouds(base, _effect)
	_offset = Vector2.ZERO
	_update_preview(0.)
	cam.compositor = _editor_compositor
	_menu.text = "GDLClouds · 预览中"
	set_process(true)


func _stop_preview() -> void:
	set_process(false)
	if is_instance_valid(_editor_camera) and _editor_camera.compositor == _editor_compositor:
		_editor_camera.compositor = _old_compositor
	if is_instance_valid(_preview_node):
		_preview_node.reset_clock()
	_preview_node = null
	if _inspector:
		_inspector.preview_node = null
	_editor_camera = null
	_old_compositor = null
	_editor_compositor = null
	_effect = null
	if is_instance_valid(_menu):
		_menu.text = "GDLClouds"


func _update_preview(delta: float) -> void:
	_effect.enabled = _preview_node.enabled
	if not _preview_node.paused:
		_offset += _preview_node.wind_velocity() * delta
	_preview_node.advance_clock(delta)
	_preview_node.send_frame(_effect, _offset, true, _editor_camera)


func _process(delta: float) -> void:
	if not is_instance_valid(_preview_node) or not _preview_node.is_inside_tree() or not is_instance_valid(_editor_camera):
		_stop_preview()
		return
	if _editor_camera.compositor != _editor_compositor or _editor_camera.projection != Camera3D.PROJECTION_PERSPECTIVE:
		_stop_preview()
		return
	_update_preview(delta)
