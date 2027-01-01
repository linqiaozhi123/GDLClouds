extends "res://addons/volumetric_clouds/examples/hero_cloud_v3_living.gd"
## The same volume and simulation clock under three lighting conditions.

const VIEW_NAMES := ["暮光单云", "日照云海", "逆光云海"]
const ORBITS := [Vector3(HOME_YAW, HOME_ELEVATION, HOME_DISTANCE),
	Vector3(37., 4., 3340.), Vector3(21., 3., 2690.)]
var _view := 1
var _home_light: Dictionary
@onready var _environment: Environment = $WorldEnvironment.environment


func _ready() -> void:
	super()
	# Preserve changes to the original single-cloud setup made in the inspector.
	_home_light = {"az": clouds.sun_azimuth, "sun": clouds.sun_elevation, "color": sun.light_color,
		"haze": clouds.haze, "brightness": clouds.brightness, "exposure": _environment.tonemap_exposure,
		"coverage": clouds.coverage, "cirrus": clouds.cirrus, "distant": clouds.distant_clouds,
		"cache": clouds.cache_light_paths}


func select_view(number: int) -> void:
	_view = clampi(number, 1, VIEW_NAMES.size())
	var light := _home_light
	if _view == 2:
		light = {"az": 24., "sun": 16., "color": Color("ffe6d2"), "haze": .88,
			"brightness": 1.35, "exposure": .86, "coverage": .64, "cirrus": .22, "distant": .34}
	elif _view == 3:
		light = {"az": -4., "sun": 3.7, "color": Color("ff9752"), "haze": .55,
			"brightness": 2.28, "exposure": 1., "coverage": .71, "cirrus": .22, "distant": .34}
	clouds.sun_azimuth = light.az
	clouds.sun_elevation = light.sun
	sun.light_color = light.color
	sun.global_basis = Basis.looking_at(-clouds._direction(light.az, light.sun), Vector3.UP)
	clouds.haze = light.haze
	clouds.brightness = light.brightness
	_environment.tonemap_exposure = light.exposure
	clouds.coverage = light.coverage
	clouds.cirrus = light.cirrus
	clouds.distant_clouds = light.distant
	# Only the procedural deck participates in the sliding light-path cache.
	clouds.cache_light_paths = _home_light.cache if _view == 1 else true
	_reset_camera()
	_caption()


func _reset_camera() -> void:
	var orbit: Vector3 = ORBITS[_view - 1]
	set_orbit(orbit.x, orbit.y, orbit.z)


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo:
		if event.keycode >= KEY_1 and event.keycode <= KEY_3:
			select_view(event.keycode - KEY_1 + 1)
			return
		if event.keycode == KEY_R:
			_reset_camera()
			return
	super(event)


func _caption() -> void:
	var motion := "演化 %.1f×" % evolution_speed if evolving else ("已暂停" if _seconds > 0. else "静态")
	help.get_node("Hint").text = "%s  ·  %s / %s  ·  1–3 切景  ·  空格 播放/暂停  ·  T 变速  ·  0 重置  ·  Q 画质  ·  右键环绕 / 滚轮缩放  ·  R 复位  ·  H 隐藏" % [
		VIEW_NAMES[_view - 1], TIERS[clouds.quality], motion]
