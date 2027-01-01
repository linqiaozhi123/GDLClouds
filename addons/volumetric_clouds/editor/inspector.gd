@tool
extends EditorInspectorPlugin
## One undo step applies a complete weather profile. The normal inspector
## continues to edit the individual scene properties below the picker.

const CLOUD_NODE := "res://addons/volumetric_clouds/clouds.gd"
const MOON_RESOURCE := "res://addons/volumetric_clouds/moon.gd"
const THUMBNAILS := "res://addons/volumetric_clouds/editor/weather.webp"
const Picker := preload("res://addons/volumetric_clouds/preset_list.gd")
const BANK_SIZE := Picker.BANK_SIZE
const BANK_NAMES := Picker.BANK_NAMES
const LABELS := {
	"enabled": "启用云层", "camera": "指定相机", "quality": "运行画质",
	"preview_quality_limit": "预览画质上限", "cloud_sharpness": "云层锐度",
	"interleaved_sampling": "静止镜头交错采样",
	"cache_light_paths": "缓存云内光照路径",
	"time_mode": "时间模式", "location": "地点", "latitude": "纬度", "longitude": "经度",
	"utc_offset": "UTC 时差", "year": "年", "month": "月", "day": "日",
	"hour": "小时", "minute": "分钟", "time_scale": "时间倍率",
	"star_density": "星星密度", "star_brightness": "星星亮度", "milky_way": "银河亮度",
	"twinkle": "星光闪烁", "night_brightness": "夜空亮度", "moonlight_strength": "地面月光", "moons": "月亮列表",
	"active": "启用卫星", "texture": "自定义贴图", "surface": "内置贴图",
	"true_size": "真实视直径", "diameter": "视直径", "positioning": "定位方式", "azimuth": "方位角", "elevation": "高度角",
	"rotation_degrees": "贴图旋转", "tint": "色调", "energy": "亮度",
	"phase": "月相", "phase_angle": "月相角", "visible_by_day": "白天可见", "day_opacity": "白天不透明度",
	"altocumulus": "高积云量", "ac_pattern": "云块形态", "ac_base": "云底高度", "ac_thickness": "云层厚度",
	"ac_extinction": "密度", "ac_scale": "云块尺寸", "ac_wind": "风速倍率",
	"baked_cloud": "使用内置烘焙积云（实验）",
	"baked_cloud_version": "烘焙积云版本",
	"v4_optimizations": "v4 性能优化", "v4_cloud_group": "v4 三组积云",
	"baked_cloud_surroundings": "v2 局部云幕与低云带",
	"tower_detail": "堡状云近景细节",
	"altostratus": "高层云量", "as_base": "云底高度", "as_thickness": "云层厚度",
	"as_extinction": "密度", "as_scale": "云幕尺寸", "as_wind": "风速倍率",
	"coverage": "低云云量", "cloud_type": "云型", "extinction": "密度",
	"erosion": "边缘侵蚀", "cloud_base": "云底高度", "thickness": "云层厚度",
	"cloud_scale": "云团尺寸", "cirrus": "高空卷云", "map_offset": "云图偏移",
	"sunlight": "太阳灯光", "drive_sun": "接管灯光", "sun_elevation": "太阳高度角",
	"sun_diffraction": "日华强度", "moon_diffraction": "月华强度",
	"droplet_radius": "水滴半径", "cloud_forward": "云层前向散射",
	"cloud_diffusion": "云内多重散射",
	"cloud_highlights": "云层高光保护",
	"atmosphere_mode": "大气模型", "sky_energy": "天空亮度",
	"air_multiple_scattering": "大气多重散射",
	"rayleigh_density": "分子密度", "mie_anisotropy": "气溶胶前向性",
	"cache_tower_light": "堡状云三维光照缓存（实验）",
	"sun_azimuth": "太阳方位角", "haze": "雾霾浓度", "shadow_strength": "云影强度",
	"haze_height": "薄霾标高", "shaft_strength": "云隙光强度",
	"storm": "风暴强度", "brightness": "受光亮度", "wind_speed": "风速",
	"distant_clouds": "晴空远云", "lightning_strength": "闪电强度", "lightning_interval": "闪电间隔",
	"wind_angle": "风向", "paused": "暂停风场", "keep_background": "保留原天空",
	"aerial_perspective": "距离雾", "sea_reflection": "海平面反射",
	"auto_scene_fog": "优先使用场景雾",
}
var _icons: Array[Texture2D] = []
signal preview_requested(clouds: Node)
signal weather_requested(clouds: Node, save: bool)
var preview_node: Node
var _making_field := false


func _can_handle(object: Object) -> bool:
	if _making_field:
		return false
	var script := object.get_script() as Script
	if not script:
		return false
	if script.resource_path == MOON_RESOURCE:
		return true
	return script.resource_path == CLOUD_NODE and object.has_method("get_preset_index")


func _parse_property(object: Object, type: Variant.Type, name: String, hint: PropertyHint,
		info: String, usage: int, wide: bool) -> bool:
	if _making_field or not LABELS.has(name):
		return false
	_making_field = true
	var field := EditorInspector.instantiate_property_editor(object, type, name, hint, info, usage, wide)
	_making_field = false
	if not field:
		return false
	add_property_editor(name, field, false, LABELS[name])
	if name == "as_extinction":
		var row := HBoxContainer.new()
		_shortcut(row, object, "VeilThin", "透光", "将高层云量设为 81%、密度设为 2.7。可继续微调日月透光。")
		_shortcut(row, object, "VeilThick", "蔽光", "将高层云量设为 94%、密度设为 10。保留其他层设置。")
		add_custom_control(row)
	return true


func _parse_begin(object: Object) -> void:
	if object is Resource:
		return
	var script := object.get_script() as Script
	var names: Array = script.get_script_constant_map()["PRESET_NAMES"]
	var scale := EditorInterface.get_editor_scale()
	var theme := EditorInterface.get_editor_theme()
	var panel := VBoxContainer.new()
	panel.add_theme_constant_override("separation", roundi(6 * scale))
	var row := HBoxContainer.new()
	panel.add_child(row)
	var title := Label.new()
	title.text = "天气预设"
	title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	if theme.has_font("bold", "EditorFonts"):
		title.add_theme_font_override("font", theme.get_font("bold", "EditorFonts"))
	row.add_child(title)
	var current := Label.new()
	current.tooltip_text = "微调参数后显示为自定义。切换预设可通过 Ctrl + Z 撤销。"
	row.add_child(current)

	var banks: Array[Button] = []
	var lists := HBoxContainer.new()
	panel.add_child(lists)
	var group := HBoxContainer.new()
	panel.add_child(group)
	for i in BANK_NAMES.size():
		var tab := Button.new()
		tab.name = ["BasicBank", "MixedBank", "PhotoBank"][i]
		tab.text = BANK_NAMES[i]
		tab.toggle_mode = true
		tab.tooltip_text = "只切换列表。点击下方缩略图应用天气，保留时间模式。"
		tab.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		tab.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
		banks.append(tab)
		group.add_child(tab)
	group.move_child(banks[1], 0)
	for option in ["精选", "全部"]:
		var item := Button.new()
		item.name = "FeaturedPresets" if option == "精选" else "AllPresets"
		item.text = option
		item.toggle_mode = true
		item.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		item.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
		banks.append(item)
		lists.add_child(item)
	var grid := GridContainer.new()
	grid.columns = 3
	grid.add_theme_constant_override("h_separation", roundi(3 * scale))
	grid.add_theme_constant_override("v_separation", roundi(3 * scale))
	panel.add_child(grid)
	if _icons.is_empty():
		_load_icons(names.size())
	var buttons: Array[Button] = []
	for i in BANK_SIZE:
		var b := Button.new()
		b.toggle_mode = true
		b.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
		b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		b.custom_minimum_size = Vector2(60, 72) * scale
		b.add_theme_font_size_override("font_size", roundi(13 * scale))
		b.expand_icon = true
		b.icon_alignment = HORIZONTAL_ALIGNMENT_CENTER
		b.vertical_icon_alignment = VERTICAL_ALIGNMENT_TOP
		b.texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
		for state in ["normal", "hover", "pressed", "hover_pressed", "focus"]:
			b.add_theme_color_override("icon_" + state + "_color", Color.WHITE)
		b.pressed.connect(_apply.bind(object, b))
		buttons.append(b)
		grid.add_child(b)
	for i in banks.size():
		banks[i].pressed.connect(_show_bank.bind(object, i, banks, buttons))
	var selected: int = object.call("get_preset_index")
	_show_bank(object, Picker.page_for(selected, true), banks, buttons)

	var actions := HFlowContainer.new()
	panel.add_child(actions)
	_shortcut(actions, object, "ClearSky", "晴空", "仅在远处保留零星云朵。将晴空远云调至 0 可获得无云天空。Ctrl + Z 恢复。")
	_shortcut(actions, object, "FewClouds", "少云", "只留零星积云和薄卷云。Ctrl + Z 恢复。")
	var preview := Button.new()
	preview.name = "CloudPreview"
	preview.text = "实时预览"
	preview.icon = theme.get_icon("GuiVisibilityVisible", "EditorIcons")
	preview.toggle_mode = true
	preview.tooltip_text = "在第一个 3D 透视视口中预览。切换场景或退出 3D 编辑时自动关闭。"
	preview.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	preview.pressed.connect(func(): preview_requested.emit(object))
	actions.add_child(preview)
	var share := MenuButton.new()
	share.text = "天气文件"
	share.icon = theme.get_icon("GuiOptionArrow", "EditorIcons")
	share.flat = false
	share.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	share.get_popup().add_item("导出天气…", 0)
	share.get_popup().add_item("导入天气…", 1)
	share.get_popup().id_pressed.connect(func(id: int): weather_requested.emit(object, id == 0))
	actions.add_child(share)
	panel.add_child(HSeparator.new())

	var status := Label.new()
	status.name = "SkyStatus"
	status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	status.tooltip_text = "在下方「时间」中设置地点、日期和时钟。太阳方位以正北为 0°，正东为 90°。"
	panel.add_child(status)
	var times := HFlowContainer.new()
	panel.add_child(times)
	_shortcut(times, object, "ManualSun", "手动", "恢复手动太阳或跟随已有方向光。")
	_shortcut(times, object, "LocalNoon", "正午", "将所选地点的当地时间固定在 12:00，保留天气。")
	_shortcut(times, object, "LocalNight", "夜晚", "将所选地点的当地时间固定在 22:00，保留天气。")
	var satellites := HFlowContainer.new()
	panel.add_child(satellites)
	var add := _shortcut(satellites, object, "AddMoon", "添加月亮",
		"在「星空与月亮 → 月亮列表」末尾添加一颗卫星。点开资源可换图、调整大小、开启白天可见。")
	_shortcut(satellites, object, "FantasyMoons", "异世界双月", "替换为白天也可见的蔚蓝行星和月球。可用 Ctrl + Z 撤销。")
	_shortcut(satellites, object, "DefaultMoon", "地球月轨", "替换为根据当地时间、经纬度和太阳计算月相的月亮。可用 Ctrl + Z 撤销。")
	var edit_bar := HFlowContainer.new()
	edit_bar.name = "EditSatellites"
	panel.add_child(edit_bar)
	for i in 4:
		var edit := Button.new()
		edit.text = "编辑 %d" % (i+1)
		edit.name = "EditMoon%d" % i
		edit.tooltip_text = "打开第 %d 颗卫星。用检查器顶部的返回箭头回到体积云。" % (i+1)
		edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		edit.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
		edit.pressed.connect(_edit_moon.bind(object, i))
		edit_bar.add_child(edit)
	var hint := Label.new()
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	hint.self_modulate.a = .78
	panel.add_child(hint)
	panel.add_child(HSeparator.new())
	# Keep each picker local to its inspector, including pinned inspectors.
	# The timer goes away with the panel and catches undo and script changes.
	var timer := Timer.new()
	timer.wait_time = .2
	timer.autostart = true
	timer.timeout.connect(_sync.bind(object, banks, buttons, current, preview, status, add, edit_bar, hint))
	panel.add_child(timer)
	_sync(object, banks, buttons, current, preview, status, add, edit_bar, hint)
	add_custom_control(panel)


func _shortcut(row: Container, object: Object, action: String, title: String, tip: String) -> Button:
	var button := Button.new()
	button.name = action
	button.text = title
	button.tooltip_text = tip
	button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	button.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	button.pressed.connect(_choose_sky.bind(object, action, title))
	row.add_child(button)
	return button


func _edit_moon(object: Object, index: int) -> void:
	if not is_instance_valid(object):
		return
	var moons: Array = object.get("moons")
	if index < moons.size() and moons[index]:
		EditorInterface.edit_resource(moons[index])


func _choose_sky(object: Object, action: String, title: String) -> void:
	if not is_instance_valid(object):
		return
	var values := {}
	match action:
		"ClearSky", "FewClouds":
			values = object.call("get_open_sky", action == "FewClouds")
		"VeilThin":
			values = {"altostratus": .81, "as_extinction": 2.7}
		"VeilThick":
			values = {"altostratus": .94, "as_extinction": 10.}
		"ManualSun":
			values = {"time_mode": 0}
		"LocalNoon", "LocalNight":
			var date: Dictionary = object.call("get_local_datetime")
			values = {"time_mode": 1, "year": date.year, "month": date.month, "day": date.day,
				"hour": 12 if action == "LocalNoon" else 22, "minute": 0}
		"AddMoon":
			values = {"moons": object.call("append_moon")}
		"FantasyMoons":
			values = {"moons": object.call("fantasy_moons")}
		"DefaultMoon":
			values = {"moons": object.call("default_moons")}
	_commit(object, title, values)


func _load_icons(count: int) -> void:
	# Editor plugins may be enabled before the first asset import finishes.
	var atlas := Image.new()
	if atlas.load_webp_from_buffer(FileAccess.get_file_as_bytes(THUMBNAILS)) != OK:
		return
	for i in mini(count, floori(atlas.get_width()/192.)):
		var image := atlas.get_region(Rect2i(i * 192, 0, 192, 144))
		image.generate_mipmaps()
		_icons.append(ImageTexture.create_from_image(image))


func _show_bank(object: Object, bank: int, tabs: Array[Button], buttons: Array[Button]) -> void:
	if not is_instance_valid(object):
		return
	var constants := (object.get_script() as Script).get_script_constant_map()
	var selected: int = object.call("get_preset_index")
	if bank == Picker.SELECTED + 1:
		bank = Picker.page_for(selected, false)
		for i in BANK_NAMES.size():
			if tabs[i].button_pressed:
				bank = i
				break
	var featured := bank == Picker.SELECTED
	tabs[Picker.SELECTED].set_pressed_no_signal(featured)
	tabs[Picker.SELECTED + 1].set_pressed_no_signal(not featured)
	tabs[0].get_parent().visible = not featured
	for i in BANK_NAMES.size():
		tabs[i].set_pressed_no_signal(i == bank)
	# Some featured cards reappear in different slots on the full pages.
	for i in buttons.size():
		buttons[i].name = "PresetSlot%d" % i
	for i in buttons.size():
		var index := Picker.preset_at(bank, i)
		var b := buttons[i]
		b.name = "Weather%d" % index
		b.set_meta("preset", index)
		b.visible = index < constants["PRESET_NAMES"].size()
		if not b.visible:
			continue
		b.text = constants["PRESET_NAMES"][index]
		b.tooltip_text = constants["PRESET_TIPS"][index] + "。点击应用，可撤销。"
		b.icon = _icons[index] if index < _icons.size() else null
		b.set_pressed_no_signal(index == selected)


func _sync(object: Object, banks: Array[Button], buttons: Array[Button], current: Label, preview: Button,
		status: Label, add: Button, edit_bar: HFlowContainer, hint: Label) -> void:
	if not is_instance_valid(object) or not object.has_method("get_preset_index"):
		return
	var selected: int = object.call("get_preset_index")
	var active := preview_node == object
	preview.set_pressed_no_signal(active)
	preview.text = "关闭预览" if active else "实时预览"
	# Follow undo and imported presets, but allow browsing any bank without
	# changing the selected sky or snapping back on the next timer tick.
	if current.get_meta("previous_preset", selected) != selected and selected >= 0:
		_show_bank(object, Picker.page_for(selected, banks[Picker.SELECTED].button_pressed), banks, buttons)
	current.set_meta("previous_preset", selected)
	current.text = object.get_script().get_script_constant_map()["PRESET_NAMES"][selected] if selected >= 0 else "自定义"
	if selected < 0 and maxf(object.get("coverage"), object.get("altocumulus")) <= .001 \
			and object.get("altostratus") <= .001 and object.get("cirrus") <= 0.:
		current.text = "晴空"
	for b in buttons:
		b.set_pressed_no_signal(b.get_meta("preset") == selected)
	var mode: int = object.get("time_mode")
	var heading := "手动太阳"
	if mode != 0:
		var place: String = ["北京", "莫斯科", "自定义"][clampi(object.get("location"), 0, 2)]
		var date: Dictionary = object.call("get_local_datetime")
		heading = "%s  %04d-%02d-%02d  %02d:%02d" % [place, date.year, date.month, date.day, date.hour, date.minute]
	elif is_instance_valid(object.get("sunlight")) and not object.get("drive_sun"):
		heading = "跟随方向光"
	var sun: Vector3 = object.call("get_sun_direction")
	var elevation := rad_to_deg(asin(clampf(sun.y, -1., 1.)))
	var azimuth := fposmod(rad_to_deg(atan2(sun.x, -sun.z)), 360.)
	status.text = "%s\n太阳高度 %.1f°   方位 %.1f°" % [heading, elevation, azimuth]
	var moons: Array = object.get("moons")
	if not moons.is_empty() and moons[0] and moons[0].active:
		var moon: Dictionary = object.call("get_moon_state")
		var d: Vector3 = moon.direction
		var alt := rad_to_deg(asin(clampf(d.y, -1., 1.)))
		var az := fposmod(rad_to_deg(atan2(d.x,-d.z)), 360.)
		status.text += "\n月亮高度 %.1f°   方位 %.1f°" % [alt, az]
		if moon.lunar:
			status.text += "\n受光 %.1f%%    距离 %d km" % [100.*moon.fraction, roundi(moon.distance_km)]
	add.disabled = moons.size() >= 4
	for i in 4:
		edit_bar.get_child(i).visible = i < moons.size() and moons[i] != null
	if object.get("keep_background"):
		hint.text = "正在使用场景背景。关闭「保留原天空」可显示插件的天空、日月和星星。"
	elif not moons.is_empty() and moons[0] and moons[0].positioning == 1 and moons[0].active and mode != 0 and sun.y < .09:
		var lunar: Dictionary = object.call("get_moon_state")
		var d: Vector3 = lunar.direction
		if d.y < 0.:
			hint.text = "月亮在地平线下。可更改日期或当地时间。"
		else:
			var compass := ["北", "东北", "东", "东南", "南", "西南", "西", "西北"]
			var index := posmod(roundi(atan2(d.x,-d.z) * 4. / PI), 8)
			hint.text = "向%s方抬头约 %d° 看月亮，厚云可能遮挡月面。" % [compass[index], roundi(rad_to_deg(asin(clampf(d.y,-1.,1.))))]
	elif mode != 0 and not object.get("drive_sun"):
		hint.text = "已有方向光时，请指定「太阳灯光」并开启「接管灯光」以同步光照。"
	elif moons.size() >= 4:
		hint.text = "最多显示前四颗卫星，可在月亮列表中调整顺序。"
	else:
		hint.text = "按住右键向上看。展开月亮列表可换贴图、调大小。" if active else "开启预览后，按住右键向上看。"


func _apply(object: Object, button: Button) -> void:
	if not is_instance_valid(object):
		return
	var index: int = button.get_meta("preset")
	if object.call("get_preset_index") == index:
		button.set_pressed_no_signal(true)
		return
	var values: Dictionary = object.call("get_preset_values", index)
	_commit(object, button.text, values)


func _commit(object: Object, title: String, values: Dictionary) -> void:
	for key in values.keys():
		if object.get(key) == values[key]:
			values.erase(key)
	if values.is_empty():
		return
	var manager := EditorInterface.get_editor_undo_redo()
	manager.create_action("GDLClouds · " + title, UndoRedo.MERGE_DISABLE, object)
	for property in values:
		manager.add_do_property(object, property, values[property])
		manager.add_undo_property(object, property, object.get(property))
	manager.commit_action()
