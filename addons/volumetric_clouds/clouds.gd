@tool
@icon("res://addons/volumetric_clouds/icon.svg")
class_name VolumetricClouds
extends Node
## GDLClouds 体积云。添加到 3D 场景即可运行。使用 Forward+ 和普通透视相机，1 单位代表 1 米。
## 在 3D 工具栏的「GDLClouds」菜单中可添加节点、预览或分享天气参数。

const Effect := preload("res://addons/volumetric_clouds/cloud_effect.gd")
const Weather := preload("res://addons/volumetric_clouds/weather.gd")
const Astro := preload("res://addons/volumetric_clouds/astronomy.gd")
const Moon := preload("res://addons/volumetric_clouds/moon.gd")
const MAX_MOONS := 4
# The v2 plume stores a more dilute liquid-water field, especially at its base.
const HERO_V2_EXTINCTION_SCALE := 2.5
enum Clock { MANUAL, LOCAL, SYSTEM, GAME }
enum Site { BEIJING, MOSCOW, CUSTOM }
enum Highlights { AUTO, OFF, ON }
const PRESET_NAMES := Weather.NAMES
const PRESET_TIPS := Weather.TIPS
enum Preset { DAY, GOLDEN_HOUR, SUNSET, STORM, CLOUD_SEA, ALTOCUMULUS, ALTOSTRATUS, MULTILAYER, CASTELLANUS,
	FAIR_WEATHER, SLANT_LIGHT, LAKE_AFTERGLOW, RAIN_FRONT, INVERSION, SEA_BREEZE, SUN_VEIL, TWILIGHT, DISTANT_TOWERS,
	BLUE_HAZE, PEACH_DUSK, SUNLIT_SUMMITS }

## 关闭后还原相机的合成器和由本节点接管的太阳灯光。
@export var enabled := true
## 留空时优先使用父相机，否则自动跟随所在视口的当前相机。
@export var camera: Camera3D:
	set(value):
		camera = value
		update_configuration_warnings()
## 每级提高云层渲染分辨率和采样次数。推荐先用均衡。
@export_enum("性能", "均衡", "高", "超高") var quality := 1
## 编辑器实时预览的画质上限。设为「跟随运行画质」可在视口中检查全分辨率云层。
@export_enum("性能", "均衡", "高", "跟随运行画质") var preview_quality_limit := 1
## 控制云层重建的局部锐度。0 保留抗锯齿，关闭额外锐化。不影响场景物体、星空与日月。
@export_range(0., 1., .01) var cloud_sharpness := .55
## 固定镜头下交替更新两组云层像素，降低体积采样耗时。快速移动、穿云或切换天气时自动恢复完整采样。运动物体边缘可能滞后一帧。
@export var interleaved_sampling := false
## 按云层缓存向光源的透光率与漫射，随风移动，只补算移入的网格。三层全开启最多约 12.75 MiB。近景和日轮附近保留实时采样。关闭可对比逐点光照。
@export var cache_light_paths := true

@export_group("时间")
## 手动模式保留天气预设和原灯光逻辑。其余模式均以指定地点的太阳为准。
@export_enum("手动太阳", "固定当地时间", "同步系统时钟", "游戏时钟") var time_mode := 0:
	set(value):
		time_mode = value
		reset_clock()
		notify_property_list_changed()
		update_configuration_warnings()
## 北京 UTC+8，莫斯科 UTC+3。自定义地点需填写当地时区。
@export_enum("北京时间", "莫斯科时间", "自定义经纬度") var location := 0:
	set(value):
		location = value
		notify_property_list_changed()
## 北纬正、南纬负。
@export_range(-90., 90., .0001, "degrees") var latitude := 39.9042
## 东经正、西经负。
@export_range(-180., 180., .0001, "degrees") var longitude := 116.4074
## 当地时间减去 UTC 的小时数，使用夏令时的地点请手动计入。
@export_range(-12., 14., .25, "suffix:h") var utc_offset := 8.0
@export_range(1900, 2100, 1) var year := 2026:
	set(value):
		year = value
		reset_clock()
@export_range(1, 12, 1) var month := 9:
	set(value):
		month = value
		reset_clock()
## 所选月份没有这一天时，计算将使用当月最后一天。
@export_range(1, 31, 1) var day := 21:
	set(value):
		day = value
		reset_clock()
@export_range(0, 23, 1) var hour := 12:
	set(value):
		hour = value
		reset_clock()
@export_range(0, 59, 1) var minute := 0:
	set(value):
		minute = value
		reset_clock()
## 每秒经过的游戏秒数。60 表示每秒 1 分钟，0 暂停时钟。跨午夜自动换日。
@export_range(0., 7200., 1., "suffix:×") var time_scale := 60.0

@export_group("星空与月亮")
## 星星密度与亮度可单独关闭。星空随当地恒星时旋转。
@export_range(0., 3., .01) var star_density := 1.0
@export_range(0., 5., .01) var star_brightness := 1.0
@export_range(0., 3., .01) var milky_way := 1.0
@export_range(0., 1., .01) var twinkle := .28
## 同步调节夜间天空、云层、月面贴图、月华和地面月光。对白天无影响。
@export_range(.05, 4., .01) var night_brightness := 1.0
## 运行时让最亮的卫星照亮地面。0 关闭，较大值适合异世界。不会修改环境光。
@export_range(0., 1., .01) var moonlight_strength := 0.
## 最多渲染前四项，后面的卫星叠在前面。清空数组可隐藏月亮。
@export var moons: Array[Moon] = default_moons():
	set(value):
		moons = value
		update_configuration_warnings()

@export_group("云层形态")
## 云量。向左减少云层覆盖，向右增加覆盖。
@export_range(0.0, 1.0, .001) var coverage := .43
## 云型。由低到高依次为层云、层积云、积云。
@export_range(0.0, 1.0, .001) var cloud_type := .87
## 消光系数。值越高，云团越厚实、透光越少。
@export_range(1., 45., .1) var extinction := 15.0
## 边缘侵蚀强度。增大可让轮廓更破碎。
@export_range(0., 1.6, .01) var erosion := 1.0
## 云底离海平面 Y=0 的高度。
@export_range(100., 8000., 10., "suffix:m") var cloud_base := 1450.0
## 体积云所在的垂直范围，实际高度随云型变化。
@export_range(300., 6200., 10., "suffix:m") var thickness := 2650.0
## 调整低云团的大小。各层共用的大片干湿区保持原来的尺度。
@export_range(.3, 3., .01) var cloud_scale := .72
## 高空薄卷云的可见度。设为 0 可隐藏。
@export_range(0., 1., .01) var cirrus := .55
## 晴空地平线附近的稀疏碎云，随风漂移。0 保留完全无云的天空，不启用体积步进。
@export_range(0., 1., .01) var distant_clouds := 0.
## 天气图原点偏移，单位为米。移动数公里可换到云区边缘，移动数十公里可切换干湿区。
@export var map_offset := Vector2(800., -1900.)

@export_group("中云 · 高积云")
## 成群或成带的中层云块。0 关闭，和低云、高层云独立。
@export_range(0., 1., .001) var altocumulus := 0.
## 絮状和波状云集中在云片边缘，与成层漏隙相邻。波脊横跨风向，上方卷云沿风向拉成长带。堡状云建议厚度 1800–2600 米。
@export_enum("自然混合", "絮状", "波状", "成层漏隙", "堡状") var ac_pattern := 0
## 实验原型：用内置烘焙积云密度替代中云的程序化形态。云块形态不再参与生成，云底高度、厚度、密度仍有效；烘焙云固定在世界原点附近。
@export var baked_cloud := false
## 启用烘焙积云后选择内置体积。各版共用中云层的高度、厚度与消光。
@export_enum("原型", "积云 v2", "积云 v3", "积云 v4") var baked_cloud_version := 0
## 仅对积云 v4 生效。全部关闭可恢复原版采样。近场缓存仅在高及超高档启用，额外使用 2.5 MiB。
## 分级光照降低间接光分辨率。精细距离场额外使用约 2.39 MiB，可减少空区的无效步进。
@export_flags("远处低云分级", "近场遮光缓存", "分级光照更新", "精细距离场") var v4_optimizations := 0
## 仅对积云 v4 生效。在同一个局部体积内加载三组造型不同的积云，保持相同的消光和演化控制。
@export var v4_cloud_group := false
## 仅用于 v2 示例。以两块有限的三维云体替代通用低云和高层云，仍可用各层云量独立关闭。
@export var baked_cloud_surroundings := false
## 海平面以上的高积云底部高度。云层可重叠。
@export_range(1500., 8000., 10., "suffix:m") var ac_base := 4400.
@export_range(150., 2600., 10., "suffix:m") var ac_thickness := 410.
## 高积云消光系数，增大后云块更厚实。积云 v2 及后续版本的实际消光系数为此值的 2.5 倍。
@export_range(.1, 30., .1) var ac_extinction := 12.
## 调整波带和云块的水平尺度。
@export_range(.3, 3., .01) var ac_scale := .68
## 堡状云近处的小尺度翻卷。随距离和采样间距自动衰减。0 保留基础云形。
@export_range(0., 1., .01) var tower_detail := .85
## 相对风场的速度。0 表示不随风移动。
@export_range(0., 4., .01, "suffix:×") var ac_wind := 1.55

@export_group("中云 · 高层云")
## 连续的灰白云幕。0 关闭。减小密度可让日月轮廓透出来。
@export_range(0., 1., .001) var altostratus := 0.
## 海平面以上的高层云底部高度。可单独从云顶、云内和云下观察。
@export_range(1500., 8500., 10., "suffix:m") var as_base := 5550.
@export_range(200., 3500., 10., "suffix:m") var as_thickness := 1200.
## 透光与蔽光取决于经过云层的距离和密度。可从 2.7 和 10 两档开始调节。
@export_range(.1, 24., .1) var as_extinction := 2.7
## 调整云幕纹理和开口的水平尺度。
@export_range(.3, 3., .01) var as_scale := .8
## 相对风场的速度。0 表示不随风移动。
@export_range(0., 4., .01, "suffix:×") var as_wind := 1.9

@export_group("太阳与大气")
## 可选。手动模式且未接管时，云层跟随这个方向光的朝向和颜色。
@export var sunlight: DirectionalLight3D:
	set(value):
		sunlight = value
		update_configuration_warnings()
## 运行时用下方太阳参数控制指定灯光的方向、颜色和能量。编辑器预览不会改写灯光。
@export var drive_sun := false:
	set(value):
		drive_sun = value
		update_configuration_warnings()
## 太阳相对地平线的仰角。绑定灯光并关闭「接管灯光」时，使用灯光朝向。
@export_range(-90., 90., .1, "degrees") var sun_elevation := 24.0
## 太阳方位角。0° 朝 -Z，90° 朝 +X。
@export_range(-180., 180., .1, "degrees") var sun_azimuth := 34.0
## 太阳近旁的日华强度。薄云和水滴会增强彩色衍射环。
@export_range(0., 4., .01) var sun_diffraction := 1.
## 随月相、月面反照率和夜空亮度变化的月华强度。
@export_range(0., 4., .01) var moon_diffraction := 1.
## 水滴越小，日华和月华的环越宽。单位为微米。
@export_range(2., 16., .1, "suffix:μm") var droplet_radius := 5.5
## 逆光薄云中向观察者散射的日月光。厚云仍会消光。
@export_range(0., 3., .01) var cloud_forward := 1.
## 厚云内部反复散射的日光或月光。1 为默认值，0 关闭这部分补光。保留天空光和直射光，不改变云层消光或日月透光率。
@export_range(0., 2., .01) var cloud_diffusion := 1.
## 实验选项。对厚度至少 1000 米的堡状高积云，缓存近场遮光与漫射。适合云塔占屏较大的场景，额外占用约 6.75 MiB 显存。薄边可能略有变化。
@export var cache_tower_light := false
## 球形大气按海拔和太阳角度计算瑞利散射、气溶胶散射与臭氧吸收。经典模式沿用原有天空渐变。
@export_enum("球形大气", "经典渐变") var atmosphere_mode := 0:
	set(value):
		atmosphere_mode = value
		notify_property_list_changed()
## 调整日间天空和云层接收到的漫射天光。不改变日轮、太阳灯或场景环境曝光。
@export_range(.25, 2., .01) var sky_energy := 1.
## 大气中反复散射的间接天光。1 使用估算值，0 只保留单次散射。独立于云内漫射和空气消光。
@export_range(0., 2., .01) var air_multiple_scattering := 1.
## 空气分子相对密度。增大会强化瑞利散射，尤其影响远离太阳的蓝天。
@export_range(.5, 1.5, .01) var rayleigh_density := 1.
## 气溶胶前向散射的集中程度。数值越大，太阳附近的亮区越集中。
@export_range(.45, .9, .01) var mie_anisotropy := .76
## 调整空气中散射的浓度。较清澈时落日能照亮更远的云底，薄霾中霞光偏柔和。
@export_range(.2, 2., .01) var haze := .76
## 气溶胶浓度降至地面约 37% 的高度。降低此值能让云顶更清晰，升高则让薄霾延伸到中云。独立于天气文件。
@export_range(250., 4000., 10., "suffix:m") var haze_height := 1150.
## 地面云影和云隙光的总强度。设为 0 时同时关闭这两项。
@export_range(0., 1., .01) var shadow_strength := .56
## 单独调整云缝投下的光束，0 仅关闭光束。随节点保存，切换天气时保留。
@export_range(0., 2., .01) var shaft_strength := 1.
## 加深云层并降低天空饱和度。
@export_range(0., 1., .01) var storm := 0.0
## 云内闪光与分支电弧的亮度。设为 0 禁用闪电。仅在有低云时生效。
@export_range(0., 2., .01) var lightning_strength := 0.
## 自动闪电的平均间隔，按实际秒计。每次间隔略有不同。
@export_range(3., 30., .1, "suffix:s") var lightning_interval := 8.
## 云层直接受光面的亮度。
@export_range(0., 4., .01) var brightness := 1.05
## 自动模式在没有环境或使用线性色调映射时保护云层和球形大气的亮部细节。使用自定义 HDR 后处理时可选「关闭」。
@export_enum("自动", "关闭", "始终开启") var cloud_highlights: int = Highlights.AUTO

@export_group("风场")
## 风速，单位为米每秒。
@export_range(0., 160., .1, "suffix:m/s") var wind_speed := 18.0
## 水平风向。0° 沿 +X，90° 沿 +Z。
@export_range(-180., 180., .1, "degrees") var wind_angle := 17.0
## 暂停云层移动，仍可调整天气。
@export var paused := false

@export_group("场景融合")
## 保留现有天空或背景色。太阳盘、星空、卫星和高空卷云将交由原场景负责。
@export var keep_background := false
## 在不透明地形和物体上应用距离雾，不影响体积云内部的大气散射。
@export var aerial_perspective := true
## 相机或世界环境已启用全局普通雾或体积雾时，自动停用插件对地面的距离雾。不会改写环境资源。
@export var auto_scene_fog := true
## 仅用于世界高度 Y=0 的不透明水平水面。普通地面请保持关闭。
@export var sea_reflection := false

# Optional terrain for sea-level glints. Heights in metres, grid.z is their upper
# bound (0 if unknown). UV = 0.5 + asinh(world_xz * grid.x) * grid.y.
var water_heights: Texture2D
var water_grid := Vector3.ZERO

var wind_offset := Vector2.ZERO
var _last_offset := Vector2.ZERO
var _ac_offset := Vector2.ZERO
var _as_offset := Vector2.ZERO
var _effect: Effect
var _bound: Camera3D
var _original: Compositor
var _compositor: Compositor
var _owned_sun: DirectionalLight3D
var _sun_transform: Transform3D
var _sun_color: Color
var _sun_energy: float
var _clock_seconds := 0.0
# Absolute simulation time in seconds. Zero selects the original unmodified
# volume. Independent of the astronomical clock and horizontal weather drift.
var hero_time := 0.0
var _sky_seconds := 0.0
var _strike_time := -1.
var _next_strike := 0.
var _strike_origin := Vector3.ZERO
var _strike_axis := Vector2.ZERO
var _strike_seed := 0.
var _strike_number := 0
var _pending_strike := false
var _builtin_textures := {}
var _automatic_sun: DirectionalLight3D
var _moon_light: DirectionalLight3D
var _checked_sun := false


func default_moons() -> Array[Moon]:
	var earth_moon := Moon.new()
	earth_moon.positioning = Moon.Position.LUNAR
	earth_moon.phase = Moon.Phase.SUN
	return [earth_moon]


func fantasy_moons() -> Array[Moon]:
	var planet := Moon.new()
	planet.surface = Moon.Surface.BOREALIS
	planet.diameter = 22.
	planet.elevation = 29.
	planet.azimuth = -28.
	planet.energy = 1.23
	planet.visible_by_day = true
	planet.day_opacity = .82
	planet.phase = Moon.Phase.SUN
	planet.tint = Color.WHITE
	var satellite := Moon.new()
	satellite.azimuth = -6.
	satellite.elevation = 38.
	satellite.diameter = 5.5
	satellite.phase = Moon.Phase.SUN
	satellite.visible_by_day = true
	satellite.day_opacity = .78
	return [planet, satellite]


func append_moon() -> Array[Moon]:
	var items := moons.duplicate()
	if items.size() < MAX_MOONS:
		var satellite := Moon.new()
		satellite.phase = Moon.Phase.SUN
		satellite.azimuth = -28. + 18. * items.size()
		satellite.elevation += 5. if items.size() % 2 == 1 else -4.
		items.append(satellite)
	return items


func _validate_property(property: Dictionary) -> void:
	var hide := false
	match property.name:
		"sky_energy", "air_multiple_scattering", "rayleigh_density", "mie_anisotropy":
			hide = atmosphere_mode != 0
		"location":
			hide = time_mode == Clock.MANUAL
		"latitude", "longitude", "utc_offset":
			hide = time_mode == Clock.MANUAL or location != Site.CUSTOM
		"year", "month", "day", "hour", "minute":
			hide = time_mode == Clock.MANUAL or time_mode == Clock.SYSTEM
		"time_scale":
			hide = time_mode != Clock.GAME
		"sun_elevation", "sun_azimuth":
			hide = time_mode != Clock.MANUAL
	if hide:
		property.usage &= ~PROPERTY_USAGE_EDITOR


## 纬度、经度和当前 UTC 偏移（小时）。
func get_location() -> Vector3:
	match location:
		Site.BEIJING:
			return Vector3(39.9042, 116.4074, 8.)
		Site.MOSCOW:
			return Vector3(55.7558, 37.6173, 3.)
	return Vector3(latitude, longitude, utc_offset)


func get_utc_time() -> float:
	if time_mode == Clock.SYSTEM:
		return Time.get_unix_time_from_system()
	var start := Astro.local_to_utc(year, month, day, hour, minute, get_location().z)
	return start + _clock_seconds if time_mode == Clock.GAME else start


func get_local_datetime() -> Dictionary:
	return Time.get_datetime_dict_from_unix_time(floori(get_utc_time() + 3600. * get_location().z))


## 将游戏时钟退回到检查器中填写的日期与时间。不会改写场景中的起始值。
func reset_clock() -> void:
	_clock_seconds = 0.


func advance_clock(delta: float) -> void:
	if time_mode == Clock.GAME:
		_clock_seconds += delta * time_scale
	_sky_seconds += delta
	if lightning_strength <= 0. or coverage <= .001:
		_reset_storm()
	elif _strike_time >= 0.:
		_strike_time += delta
		if _strike_time > .76:
			_strike_time = -1.


func _reset_storm() -> void:
	_next_strike = 0.
	_strike_time = -1.
	_pending_strike = false


## 在下一帧触发一场局部闪电。返回 false 表示低云或闪电已关闭。
func trigger_lightning() -> bool:
	if not enabled or lightning_strength <= 0. or coverage <= .001:
		return false
	_pending_strike = true
	return true


func _storm_frame(view: Camera3D) -> PackedFloat32Array:
	var glow := 0.
	var channel := 0.
	if lightning_strength > 0. and coverage > .001 and is_instance_valid(view) and view.is_inside_tree():
		if _next_strike <= 0.:
			_next_strike = _sky_seconds + minf(2.6, lightning_interval*.45)
		if _pending_strike or _sky_seconds >= _next_strike:
			_pending_strike = false
			_strike_number += 1
			var rng := RandomNumberGenerator.new()
			rng.seed = 13781 + _strike_number * 1543
			var aim := -view.global_basis.z
			var axis := Vector2(aim.x, aim.z).normalized()
			if axis.is_zero_approx():
				axis = Vector2(0., -1.)
			_strike_axis = axis.rotated(rng.randf_range(-.53,.53))
			var distance := rng.randf_range(4.5, 8.5)
			var pos := view.global_position*.001
			_strike_origin = Vector3(pos.x + _strike_axis.x*distance,
				(cloud_base + .27*thickness)*.001, pos.z + _strike_axis.y*distance)
			_strike_seed = rng.randf_range(1., 900.)
			_strike_time = 0.
			_next_strike = _sky_seconds + lightning_interval * rng.randf_range(.70,1.30)
		if _strike_time >= 0.:
			# A short return stroke followed by a softer, longer cloud response.
			var t := _strike_time
			var echo := maxf(0., t - .185)
			var second := smoothstep(.165, .185, t) * (.34 + .45 * fmod(_strike_seed, 1.))
			channel = lightning_strength * (exp(-t*18.) + second*exp(-echo*24.))
			glow = lightning_strength * (exp(-t*6.8) + second*exp(-echo*8.5))
			glow *= 1. - smoothstep(.49,.76,t)
	else:
		_reset_storm()
	return PackedFloat32Array([distant_clouds, glow, channel, _strike_seed,
		_strike_origin.x, _strike_origin.y, _strike_origin.z, minf(2.5,thickness*.00062),
		_strike_axis.x, _strike_axis.y, shaft_strength, air_multiple_scattering])


func _direction(azimuth: float, elevation: float) -> Vector3:
	var az := deg_to_rad(azimuth)
	var el := deg_to_rad(elevation)
	return Vector3(sin(az)*cos(el), sin(el), -cos(az)*cos(el))


## 返回从观察者指向太阳的世界空间方向，北 -Z、东 +X。
func get_sun_direction() -> Vector3:
	if time_mode != Clock.MANUAL:
		var site := get_location()
		return Astro.sun_direction(get_utc_time(), site.x, site.y)
	if not drive_sun and is_instance_valid(sunlight) and sunlight.is_inside_tree():
		return sunlight.global_basis.z.normalized()
	return _direction(sun_azimuth, sun_elevation)


## 云层、日轮和插件驱动的方向光共用此线性日光色。
func get_sun_color() -> Color:
	return _solar_tint(get_sun_direction().y)


func _solar_tint(elevation_sine: float) -> Color:
	if time_mode == Clock.MANUAL and not drive_sun and is_instance_valid(sunlight) and sunlight.is_inside_tree():
		return sunlight.light_color.srgb_to_linear()
	var amber := Color(1., .119, .05).lerp(Color(1., .56, .185), smoothstep(.035, .19, elevation_sine))
	return amber.lerp(Color(1., .916, .747), smoothstep(.16, .44, elevation_sine))


## 月球或卫星的地平方向、受光比例、视半径的正弦值及月面光照。停用或下标无效时返回空字典。
func get_moon_state(index: int = 0) -> Dictionary:
	var site := get_location()
	return _body_state(index, get_utc_time(), site, get_sun_direction())


func _body_state(index: int, utc: float, site: Vector3, sun: Vector3) -> Dictionary:
	if index < 0 or index >= mini(moons.size(), MAX_MOONS):
		return {}
	var body := moons[index]
	if not body or not body.active:
		return {}
	var lunar := body.positioning == Moon.Position.LUNAR
	var direction := _direction(body.azimuth, body.elevation)
	var light := -direction
	var radius := sin(.5 * deg_to_rad(clampf(body.diameter, .1, 120.)))
	var rotation := deg_to_rad(body.rotation_degrees)
	var flux := 1.
	var distance_km := 384400.
	if lunar:
		var orbit := Astro.lunar_state(utc, site.x, site.y)
		direction = orbit.direction
		light = orbit.sun_direction if time_mode != Clock.MANUAL else sun
		distance_km = orbit.distance_km
		flux = orbit.solar_flux
		rotation += orbit.texture_angle
		if body.true_size:
			radius = 1737.4 / distance_km
		else:
			radius = minf(.8660254, radius * 384400. / distance_km)
	else:
		match body.phase:
			Moon.Phase.SUN:
				light = sun
			Moon.Phase.CUSTOM:
				var axis := Vector3.UP if absf(direction.y) < .9999 else Vector3.FORWARD
				var a := deg_to_rad(body.phase_angle)
				light = -direction*cos(a) + direction.cross(axis).normalized()*sin(a)
	# A projected, sunlit fraction is not an irradiance. Use the disk integral
	# of the Lommel-Seeliger and Lambert terms used by the surface shader.
	var cosine := clampf(-direction.dot(light), -1., 1.)
	var fraction := .5 + .5*cosine
	var alpha := acos(cosine)
	var lambert := maxf(0., (sin(alpha) + (PI-alpha)*cosine) / PI)
	var ls := 1.
	if alpha > .0001:
		ls = 0. if alpha >= PI-.0001 else clampf(1. - sin(.5*alpha)*tan(.5*alpha)*log(1./tan(.25*alpha)), 0., 1.)
	var response := exp(-.73*alpha) * (.84 + .16*exp(-10.*alpha)) if lunar else 1.
	var integral := lerpf(ls, lambert, .22 if lunar else .8)
	var reflected := flux * body.energy * response
	var power := integral * reflected * pow(384400. / distance_km, 2.)
	# Air mass increases toward the horizon. Blue is extinguished first.
	var y := maxf(.0, direction.y)
	var airmass := 1. / sqrt(y*y + .0015) - 1.
	var tau := maxf(0., airmass) * haze
	var extinction_rgb := Color(exp(-.052*tau), exp(-.104*tau), exp(-.195*tau))
	var tint := body.tint.srgb_to_linear() * extinction_rgb
	var exposure := lerpf(night_brightness, 1., smoothstep(-.135, .09, sun.y))
	var earthshine := .012 * pow(1.-fraction, 1.5) if lunar else .025
	return {
		"direction": direction, "fraction": fraction, "light": light,
		"radius": radius, "rotation": rotation, "distance_km": distance_km,
		"radiance": tint * (reflected * exposure), "tint": tint,
		"irradiance": power * smoothstep(0., .22, y) * tint.get_luminance(),
		"integral": integral, "earthshine": earthshine / maxf(response, .01),
		"lunar": lunar,
	}


func _surface_texture(body: Moon) -> Texture2D:
	if body.texture:
		return body.texture
	if not _builtin_textures.has(body.surface):
		var name_part := "borealis" if body.surface == Moon.Surface.BOREALIS else "luna"
		var path := "res://addons/volumetric_clouds/celestial/" + name_part
		path += ".cloudpng" if FileAccess.file_exists(path + ".cloudpng") else ".png"
		var image := Image.new()
		if image.load_png_from_buffer(FileAccess.get_file_as_bytes(path)) != OK:
			push_error("无法读取卫星贴图 " + path)
			return null
		image.generate_mipmaps()
		_builtin_textures[body.surface] = ImageTexture.create_from_image(image)
	return _builtin_textures[body.surface]


## 应用天气并复位云图时间。不改变画质、相机、场景融合或灯光绑定。
func apply_preset(index: int) -> void:
	var values := get_preset_values(index)
	if values.is_empty():
		push_warning("体积云预设编号应为 0 到 %d。" % (PRESET_NAMES.size() - 1))
		return
	apply_weather(values)


func get_preset_values(index: int) -> Dictionary:
	return Weather.preset(index)


## 晴空与少云快捷设置。保留太阳方位、时钟与风向，可和普通天气一样保存为 JSON。
func get_open_sky(few_clouds := false) -> Dictionary:
	var values := {"coverage": 0., "altocumulus": 0., "altostratus": 0., "cirrus": 0.,
		"storm": 0., "haze": .64, "distant_clouds": .48 if not few_clouds else 0.,
		"lightning_strength": 0.}
	if few_clouds:
		values.merge({"coverage": .232, "cloud_type": .81, "extinction": 13., "erosion": .9,
			"cloud_base": 1570., "thickness": 2050., "cloud_scale": .91,
			"cirrus": .14, "brightness": 1.05, "map_offset": Vector2(800., -1900.)}, true)
	return values


## 返回内置天气编号，自定义天气返回 -1。
func get_preset_index() -> int:
	return Weather.matches(self)


## 保存可分享的天气文件。运行时建议使用 user:// 目录。
func save_weather(path: String) -> Error:
	return Weather.save(self, path)


## 载入插件生成的 .json 文件。格式不正确时保留当前设置。
func load_weather(path: String) -> Error:
	var values := Weather.read(self, path)
	if values.is_empty():
		return ERR_INVALID_DATA
	apply_weather(values)
	return OK


func apply_weather(values: Dictionary) -> void:
	_reset_storm()
	for key in Weather.DEFAULTS:
		if values.has(key):
			set(key, values[key])
	wind_offset = Vector2.ZERO
	_track_wind(wind_offset)


func _get_configuration_warnings() -> PackedStringArray:
	var warnings := PackedStringArray()
	if RenderingServer.get_current_rendering_method() != "forward_plus":
		warnings.append("体积云需要 Forward+。在编辑器右上角切换渲染器并重启工程。")
	var fixed := camera if is_instance_valid(camera) else get_parent() as Camera3D
	if fixed and fixed.projection != Camera3D.PROJECTION_PERSPECTIVE:
		warnings.append("请将 Camera3D 的 Projection 改成 Perspective。")
	if moons.size() > MAX_MOONS:
		warnings.append("仅渲染月亮列表中的前四项。")
	if time_mode != Clock.MANUAL and is_instance_valid(sunlight) and not drive_sun:
		warnings.append("天空将使用当地太阳。要同步场景灯光，请开启「接管灯光」。")
	if time_mode == Clock.MANUAL and drive_sun and not is_instance_valid(sunlight):
		warnings.append("请将 DirectionalLight3D 拖到「太阳灯光」，或关闭「接管灯光」使用独立天空。")
	return warnings


func _enter_tree() -> void:
	# The editor plugin owns the temporary viewport effect. Never write to an edited camera.
	set_process(not Engine.is_editor_hint() and RenderingServer.get_current_rendering_method() == "forward_plus")
	if not Engine.is_editor_hint() and not is_processing():
		push_warning("GDLClouds 需要 Godot Forward+，当前渲染器下已停用。")


func _exit_tree() -> void:
	_detach()


func _camera_for_frame() -> Camera3D:
	var target := camera if is_instance_valid(camera) else get_parent() as Camera3D
	if not target:
		target = get_viewport().get_camera_3d()
	if target and target.is_inside_tree() and target.projection == Camera3D.PROJECTION_PERSPECTIVE:
		return target
	return null


func _detach() -> void:
	_release_sun()
	if is_instance_valid(_moon_light):
		_moon_light.queue_free()
		_moon_light = null
	if is_instance_valid(_bound) and _bound.compositor == _compositor:
		_bound.compositor = _original
	_bound = null
	_original = null
	_compositor = null
	_effect = null


func _attach(target: Camera3D) -> void:
	var base := target.compositor
	# Camera effects take precedence over WorldEnvironment effects in Godot.
	if not base:
		var world := target.get_world_3d()
		for item in target.get_viewport().find_children("*", "WorldEnvironment", true, false):
			if item.compositor and item.get_viewport().find_world_3d() == world:
				base = item.compositor
				break
	if base:
		for existing in base.compositor_effects:
			if existing is Effect:
				return
	_bound = target
	_original = target.compositor
	_effect = Effect.new()
	_compositor = compositor_with_clouds(base, _effect)
	target.compositor = _compositor


static func compositor_with_clouds(base: Compositor, effect: CompositorEffect) -> Compositor:
	var merged := Compositor.new()
	var effects: Array[CompositorEffect] = []
	if base:
		effects.assign(base.compositor_effects)
	effects.append(effect)
	merged.compositor_effects = effects
	return merged


func _release_sun() -> void:
	_checked_sun = false
	if is_instance_valid(_owned_sun):
		_owned_sun.transform = _sun_transform
		_owned_sun.light_color = _sun_color
		_owned_sun.light_energy = _sun_energy
	_owned_sun = null
	if is_instance_valid(_automatic_sun):
		_automatic_sun.queue_free()
		_automatic_sun = null


func _supply_sun() -> DirectionalLight3D:
	if _checked_sun:
		return _automatic_sun
	_checked_sun = true
	# Do not introduce a second sun in a world which already has a light.
	for item in _bound.get_viewport().find_children("*", "DirectionalLight3D", true, false):
		if item.get_world_3d() == _bound.get_world_3d() and not item.is_queued_for_deletion() and item != _moon_light:
			return null
	_automatic_sun = DirectionalLight3D.new()
	_automatic_sun.name = "CloudSun"
	_automatic_sun.top_level = true
	_bound.add_child(_automatic_sun, false, Node.INTERNAL_MODE_BACK)
	return _automatic_sun


func _light_basis(direction: Vector3) -> Basis:
	return Basis.looking_at(-direction, Vector3.UP if absf(direction.y) < .9999 else Vector3.FORWARD)


func _update_sun() -> void:
	var light := sunlight if drive_sun and is_instance_valid(sunlight) and sunlight.is_inside_tree() else null
	if light != _owned_sun:
		_release_sun()
		if light:
			_owned_sun = light
			_sun_transform = light.transform
			_sun_color = light.light_color
			_sun_energy = light.light_energy
	if time_mode != Clock.MANUAL and not is_instance_valid(sunlight):
		light = _supply_sun()
	elif _checked_sun:
		_release_sun()
	if is_instance_valid(light):
		var sun := get_sun_direction()
		light.global_basis = _light_basis(sun)
		light.light_color = _solar_tint(sun.y).linear_to_srgb()
		light.light_energy = 2.25 * smoothstep(-.055,.30,sun.y) * (1.-.72*storm)


func _update_moonlight(values: PackedFloat32Array) -> void:
	var night := 1. - smoothstep(-.24, -.065, values[1])
	var intensity := moonlight_strength * night * minf(values[36], 3.) * night_brightness * (1. - .8*storm)
	if intensity <= .0001:
		if is_instance_valid(_moon_light):
			_moon_light.visible = false
		return
	if not is_instance_valid(_moon_light):
		_moon_light = DirectionalLight3D.new()
		_moon_light.name = "CloudMoonlight"
		_moon_light.top_level = true
		_bound.add_child(_moon_light, false, Node.INTERNAL_MODE_BACK)
	var tint := Color(values[105], values[106], values[107]).linear_to_srgb()
	_moon_light.light_color = Color(.67, .79, 1.) * tint
	_moon_light.visible = true
	_moon_light.global_basis = _light_basis(Vector3(values[33], values[34], values[35]))
	_moon_light.light_energy = intensity


func _process(delta: float) -> void:
	if Engine.is_editor_hint():
		return
	if enabled:
		advance_clock(delta)
	var target := _camera_for_frame() if enabled else null
	if not is_instance_valid(_bound) or target != _bound or _bound.compositor != _compositor:
		_detach()
		if target:
			_attach(target)
	if not _effect:
		return
	_update_sun()
	if not paused:
		wind_offset += wind_velocity() * delta
	send_frame(_effect, wind_offset)


func wind_velocity() -> Vector2:
	return Vector2.from_angle(deg_to_rad(wind_angle)) * wind_speed


# Apply a change in speed only to future movement, including in editor preview.
func _track_wind(offset: Vector2) -> void:
	if offset == Vector2.ZERO:
		_ac_offset = Vector2.ZERO
		_as_offset = Vector2.ZERO
	else:
		_ac_offset += (offset - _last_offset) * ac_wind
		_as_offset += (offset - _last_offset) * as_wind
	_last_offset = offset


func _view_environment(view: Camera3D) -> Environment:
	if not is_instance_valid(view) or not view.is_inside_tree():
		return null
	if view.environment:
		return view.environment
	var world := view.get_world_3d()
	return world.environment if world.environment else world.fallback_environment


func _scene_fog_active(env: Environment) -> bool:
	if not env:
		return false
	# Local FogVolumes can use zero global density. Leave distant terrain
	# alone in this case, otherwise adding one local volume clears all hills.
	return (env.fog_enabled and env.fog_density > 0.) or (
		env.volumetric_fog_enabled and env.volumetric_fog_density > 0.)


func send_frame(effect: Effect, offset: Vector2, preview := false, preview_camera: Camera3D = null) -> void:
	_track_wind(offset)
	var textures: Array[Texture2D] = []
	var values := frame_settings(offset, textures)
	var env := _view_environment(preview_camera if preview else _bound)
	if aerial_perspective and auto_scene_fog and _scene_fog_active(env):
		values[22] = 0.
	if preview:
		values[20] = minf(preview_quality_limit, values[20])
	else:
		_update_moonlight(values)
	# Resolve settings belong to this view, not to the portable weather profile.
	var protect := cloud_highlights == Highlights.ON or (cloud_highlights == Highlights.AUTO
			and (not env or env.tonemap_mode == Environment.TONE_MAPPER_LINEAR))
	var exposure := maxf(.001, env.tonemap_exposure) if env else 1.
	# The turret detail channel is unused by baked shapes.
	var detail := -1. if values[121] == 6. and baked_cloud_surroundings else tower_detail
	values.append_array(PackedFloat32Array([exposure if protect else 0., cloud_sharpness, detail, float(interleaved_sampling)]))
	values.append_array(PackedFloat32Array([float(atmosphere_mode == 0), sky_energy, rayleigh_density, mie_anisotropy]))
	assert(values.size() == Effect.FRAME_SETTINGS)
	values.append_array(_storm_frame(preview_camera if preview else _bound))
	effect.configure(values, textures, cache_tower_light,
			water_heights if sea_reflection else null, water_grid, cache_light_paths,
			hero_time if values[121] >= 6. and values[111] > .001 else 0., v4_optimizations, v4_cloud_group)


func frame_settings(offset: Vector2, textures: Array[Texture2D] = []) -> PackedFloat32Array:
	var sun := get_sun_direction()
	var site := get_location()
	var utc := get_utc_time()
	var lat := deg_to_rad(site.x)
	var angle := Astro.sidereal_angle(utc, site.y)
	textures.clear()
	var values := PackedFloat32Array([
		sun.x, sun.y, sun.z, float(sea_reflection),
		offset.x*.001, offset.y*.001, map_offset.x*.001, map_offset.y*.001,
		coverage, cloud_type, extinction, erosion,
		cloud_base*.001, thickness*.001, cloud_scale, cirrus,
		haze, shadow_strength, storm, brightness, quality,
		float(keep_background), float(aerial_perspective), night_brightness, 0.,
		star_density, star_brightness, milky_way, twinkle,
		sin(lat), cos(lat), angle, fmod(_sky_seconds, 4096.),
		0., 1., 0., 0.])
	# Keep each disc's incoming light, phase integral and brightness together.
	var reflectors := PackedFloat32Array()
	var main_tint := Color.WHITE
	for i in mini(moons.size(), MAX_MOONS):
		var state := _body_state(i, utc, site, sun)
		if state.is_empty():
			continue
		var body := moons[i]
		var center: Vector3 = state.direction
		if center.y + state.radius < -.15:
			continue
		if state.irradiance > values[36]:
			values[33] = center.x
			values[34] = center.y
			values[35] = center.z
			values[36] = state.irradiance
			main_tint = state.tint
		if keep_background or (sun.y >= .09 and not body.visible_by_day):
			continue
		var tex := _surface_texture(body)
		if not tex:
			continue
		textures.append(tex)
		var color: Color = state.radiance
		var light: Vector3 = state.light
		values.append_array(PackedFloat32Array([
			center.x, center.y, center.z, state.radius,
			color.r, color.g, color.b, body.day_opacity if body.visible_by_day else 0.,
			light.x, light.y, light.z, state.rotation]))
		reflectors.append_array(PackedFloat32Array([
			state.integral, state.earthshine, float(state.lunar), state.fraction]))
	values[24] = textures.size()
	values.resize(37 + MAX_MOONS * 12)
	reflectors.resize(MAX_MOONS * 4)
	values.append_array(reflectors)
	main_tint = main_tint / maxf(.001, main_tint.get_luminance())
	var sunlight_rgb := _solar_tint(sun.y)
	var hero_v2 := baked_cloud and baked_cloud_version >= 1
	var ac_shift := Vector2.ZERO if hero_v2 else _ac_offset
	values.append_array(PackedFloat32Array([
		sun_diffraction, moon_diffraction, droplet_radius, cloud_forward,
		main_tint.r, main_tint.g, main_tint.b, moonlight_strength,
		ac_base*.001, ac_thickness*.001, altocumulus, ac_extinction * (HERO_V2_EXTINCTION_SCALE if hero_v2 else 1.),
		as_base*.001, as_thickness*.001, altostratus, as_extinction,
		ac_scale, as_scale, 0. if hero_v2 else ac_wind, as_wind,
		5 + clampi(baked_cloud_version, 0, 3) if baked_cloud else ac_pattern,
		cos(deg_to_rad(wind_angle)), sin(deg_to_rad(wind_angle)), 1000. / maxf(1., haze_height),
		ac_shift.x*.001, ac_shift.y*.001, _as_offset.x*.001, _as_offset.y*.001,
		sunlight_rgb.r, sunlight_rgb.g, sunlight_rgb.b, cloud_diffusion]))
	return values
