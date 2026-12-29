@tool
extends Node3D
## Only this example handles keys. A VolumetricClouds node works on its own.

enum View { NORTH, MOON, CENTER }
const BANK_SIZE := 9
const BANK_NAMES := ["基础云型", "组合天空", "实景天空"]

@onready var clouds := $VolumetricClouds
@onready var camera: Camera3D = $Camera3D
@onready var _environment: Environment = $WorldEnvironment.environment
var _above := false
var _bank := 1
var _last_preset := -1
var _sky_view := -1
var _saved_weather := {}
var _twins := false
var _original_moons: Array
var _view := View.NORTH
var _islands: MeshInstance3D


func _ready() -> void:
	var islands := MeshInstance3D.new()
	islands.name = "Islands"
	islands.mesh = _make_islands()
	islands.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var material := StandardMaterial3D.new()
	material.albedo_color = Color(.096, .167, .187)
	material.roughness = 1.
	islands.material_override = material
	add_child(islands)
	_islands = islands
	if Engine.is_editor_hint():
		set_process(false)
		set_process_unhandled_key_input(false)
		return
	_original_moons = clouds.moons
	get_viewport().size_changed.connect(_refresh)
	_refresh()


func _process(_delta: float) -> void:
	if Engine.is_editor_hint():
		return
	var dawn := smoothstep(-.245, .05, clouds.get_sun_direction().y)
	_environment.ambient_light_energy = lerpf(.085 * clouds.night_brightness, .65, dawn)
	_environment.ambient_light_color = Color(.41,.58,.91).lerp(Color(.65,.8,.95), dawn)


func _unhandled_key_input(event: InputEvent) -> void:
	if Engine.is_editor_hint() or not event is InputEventKey or not event.pressed or event.echo:
		return
	match event.keycode:
		KEY_0:
			if _sky_view == -1:
				for key in clouds.Weather.DEFAULTS:
					_saved_weather[key] = clouds.get(key)
			_sky_view = -1 if _sky_view == 1 else _sky_view+1
			if _sky_view == -1:
				clouds.apply_weather(_saved_weather)
				_saved_weather.clear()
			else:
				clouds.apply_weather(clouds.get_open_sky(_sky_view == 1))
		KEY_1, KEY_2, KEY_3, KEY_4, KEY_5, KEY_6, KEY_7, KEY_8, KEY_9:
			var index: int = _bank * BANK_SIZE + event.keycode - KEY_1
			if index >= clouds.PRESET_NAMES.size():
				return
			_sky_view = -1
			_saved_weather.clear()
			clouds.apply_preset(index)
		KEY_B:
			_bank = (_bank + 1) % BANK_NAMES.size()
		KEY_C:
			_above = not _above
			if _view == View.CENTER:
				_view = View.NORTH if _twins else View.MOON
		KEY_N:
			var beijing: bool = clouds.time_mode == 1 and clouds.location == 0
			if beijing and clouds.hour == 12 and clouds.minute == 0:
				clouds.time_mode = 0
			else:
				clouds.hour = 12 if beijing and clouds.hour == 22 and clouds.minute == 0 else 22
				clouds.minute = 0
				clouds.location = 0
				clouds.time_mode = 1
			_view = View.MOON if not _twins and clouds.time_mode == 1 and clouds.hour == 22 else View.NORTH
		KEY_M:
			_twins = not _twins
			clouds.moons = clouds.fantasy_moons() if _twins else _original_moons
			_view = View.NORTH if _twins or clouds.time_mode == 0 else View.MOON
		KEY_L:
			_view = View.CENTER
		KEY_R:
			_above = false
			_view = View.NORTH
		KEY_H:
			$Help.visible = not $Help.visible
		KEY_SPACE:
			clouds.paused = not clouds.paused
		KEY_G:
			clouds.trigger_lightning()
		_:
			return
	_refresh()
	get_viewport().set_input_as_handled()


func _refresh() -> void:
	var index: int = clouds.get_preset_index()
	if index != _last_preset and index >= 0:
		_bank = floori(float(index) / BANK_SIZE)
	_last_preset = index
	var lake: bool = index == clouds.Preset.LAKE_AFTERGLOW and not _above
	var photo := index >= 2 * BANK_SIZE and not _above
	_islands.scale.y = .16 if photo else (.21 if lake else 1.)
	var top := 0.
	if clouds.coverage > .001:
		top = clouds.cloud_base + clouds.thickness
	if clouds.altocumulus > .001:
		top = maxf(top, clouds.ac_base + clouds.ac_thickness)
	if clouds.altostratus > .001:
		top = maxf(top, clouds.as_base + clouds.as_thickness)
	camera.position.y = top + 210.0 if _above and top > 0. else (18. if lake else 260.)
	camera.fov = 48. if lake else 58.
	camera.rotation_degrees = Vector3(-14, -12, 0) if _above else Vector3(9.6 if lake else 19., 0, 0)
	if index == clouds.Preset.CASTELLANUS and not _above:
		# Look under the shared base, keeping the towers clear of the hills.
		camera.rotation_degrees = Vector3(10., -17., 0.)
		camera.fov = 26.
	if photo:
		camera.position.y = 20.
		camera.fov = 45.
		camera.rotation_degrees = Vector3(17., 0., 0.)
		if index == clouds.Preset.SUNLIT_SUMMITS:
			camera.fov = 29.
			camera.rotation_degrees.x = 11.
	var moon: Dictionary = clouds.get_moon_state()
	var moon_label := "L 对准月亮"
	if moon.is_empty():
		moon_label = "未启用月亮"
	elif moon.direction.y <= 0.:
		moon_label = "月亮在地平线下"
	elif not clouds.moons[0].visible_by_day and clouds.get_sun_direction().y >= .09:
		moon_label = "白天隐藏月亮"
	elif _view != View.NORTH and (not _above or _view == View.CENTER):
		var d: Vector3 = moon.direction
		var altitude := asin(clampf(d.y, 0., 1.))
		if _view == View.MOON:
			altitude = maxf(deg_to_rad(8.), altitude - deg_to_rad(camera.fov * .16))
		camera.rotation = Vector3(minf(altitude, 1.56), atan2(-d.x, -d.z), 0.)
		moon_label = "受光 %.0f%%    L 对准月亮" % (moon.fraction * 100.)
	# This demonstration mesh only covers the northern half of the horizon.
	_islands.rotation.y = 0. if _above and _view != View.CENTER else camera.rotation.y
	var weather: String = clouds.PRESET_NAMES[index] if index >= 0 else "自定义"
	if _sky_view >= 0:
		weather = ["晴空", "少云"][_sky_view]
	var title := weather
	if clouds.time_mode == 1:
		var site: String = ["北京", "莫斯科", "当地"][clouds.location]
		title = "%s  %s %02d:%02d" % [weather, site, clouds.hour, clouds.minute]
	var width := get_viewport().get_visible_rect().size.x
	var split := "\n" if width < 1280. else "     "
	var compact := "\n" if width < 610. else "     "
	var count := mini(BANK_SIZE, clouds.PRESET_NAMES.size() - _bank * BANK_SIZE)
	$Help/Hint.text = "%s    ·    N 日夜     M %s%s%s     R 复位%s1–%d %s     0 晴空 / 少云     B 分组%sC %s     空格 %s     H 隐藏" % [
		title, "恢复月亮" if _twins else "双月", compact, moon_label, split,
		count, BANK_NAMES[_bank], compact, "回到湖面" if _above else "升至云顶",
		"继续" if clouds.paused else "暂停"]
	$Help/Hint.reset_size()


# Original island silhouettes. The same low-cost mesh is used at both altitudes.
func _make_islands() -> ArrayMesh:
	var noise := FastNoiseLite.new()
	noise.seed = 331
	noise.frequency = 0.0011
	noise.fractal_type = FastNoiseLite.FRACTAL_RIDGED
	noise.fractal_octaves = 5
	var mesh := SurfaceTool.new()
	mesh.begin(Mesh.PRIMITIVE_TRIANGLES)
	const STRIDE := 257
	for j in 97:
		var z := (1.0 + float(j) / 96.0 * 18.0) * -1000.0
		for i in STRIDE:
			var x := -z * (float(i) / 128.0 - 1.0) * 1.75
			var bank := smoothstep(0.12, 0.88, absf(x / z + 0.08))
			var near := bank * exp(-pow((z + 2940.0) / 1090.0, 2.0))
			var middle := exp(-pow((z + 7000.0 - x * 0.23) / 1710.0, 2.0))
			var far := exp(-pow((z + 13500.0) / 3200.0, 2.0))
			var relief := 0.65 + noise.get_noise_2d(x, z) * 0.59
			var height := (near * 570.0 + middle * 690.0 + far * 1310.0) * relief - 125.0
			mesh.add_vertex(Vector3(x, height, z))
			if i > 0 and j > 0:
				var end := j * STRIDE + i
				for index in [end-STRIDE-1, end-1, end, end-STRIDE-1, end, end-STRIDE]:
					mesh.add_index(index)
	mesh.generate_normals()
	return mesh.commit()
