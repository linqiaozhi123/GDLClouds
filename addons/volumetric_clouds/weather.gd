@tool
extends RefCounted
## Only these numeric settings travel between scenes. No paths, scripts or node references.

const NAMES := ["晴昼", "金晖", "晚霞", "风暴", "云海", "高积云", "高层云", "多层云", "堡状云",
	"晴空浮云", "斜阳碎云", "湖畔火烧云", "雨前锋面", "逆温云海", "海风波云", "薄幕透日", "暮色云隙", "远山云塔",
	"薄霭远云", "湖畔粉霞", "金顶云塔"]
const TIPS := [
	"日间积云和高空卷云", "金色侧光照亮积云边缘", "低角度暖阳照亮积云", "透光云幕下的厚重风暴云，伴随强风和云内闪电", "连片低云，适合从云顶俯瞰",
	"单独观察中层高积云", "单独观察高层云的透光", "低云、高积云、高层云和卷云叠加", "局部共底的堡状高积云和上方云幕",
	"低云之间露出零散的高积云和薄卷云", "低处的破碎层积云和高处成片的高积云",
	"低层蓝灰云块、橙红高积云底与薄卷云。手动太阳下朝 −Z 观看",
	"深厚高层云下方的低碎云与中层云块", "铺展的低云海上漂浮零散高积云，适合从云顶观看",
	"局部波脊与漏隙云相接，上空卷云沿风向延伸", "日轮透过高层云，低处的层状云在雾中铺开",
	"日落后的低云剪影和高处透星的云隙", "蓝灰色云幕下分散的堡状高积云，点缀低云",
	"侧望日落，淡黄天光下有低矮的蓝灰远云，中层碎云渐散",
	"向北看落日，近地平线呈金黄，薄云迎光一侧偏杏粉",
	"蓝灰云幕的开口下，成簇云塔的向阳面呈淡金色",
]
const VERSION := 3
const V1_KEYS := [
	"coverage", "cloud_type", "extinction", "erosion", "cloud_base", "thickness",
	"cloud_scale", "cirrus", "map_offset", "sun_elevation", "sun_azimuth", "haze",
	"shadow_strength", "storm", "brightness", "wind_speed", "wind_angle",
]
const V2_KEYS := V1_KEYS + [
	"altocumulus", "ac_pattern", "ac_base", "ac_thickness", "ac_extinction", "ac_scale", "ac_wind",
	"altostratus", "as_base", "as_thickness", "as_extinction", "as_scale", "as_wind",
]
const DEFAULTS := {
	"coverage": .43, "cloud_type": .87, "extinction": 15., "erosion": 1.,
	"cloud_base": 1450., "thickness": 2650., "cloud_scale": .72, "cirrus": .55,
	"map_offset": Vector2(800,-1900), "sun_elevation": 24., "sun_azimuth": 34.,
	"haze": .76, "shadow_strength": .56, "storm": 0., "brightness": 1.05,
	"wind_speed": 18., "wind_angle": 17.,
	"altocumulus": 0., "ac_pattern": 0, "ac_base": 4400., "ac_thickness": 410.,
	"ac_extinction": 12., "ac_scale": .68, "ac_wind": 1.55,
	"altostratus": 0., "as_base": 5550., "as_thickness": 1200.,
	"as_extinction": 2.7, "as_scale": .8, "as_wind": 1.9,
	"distant_clouds": 0., "lightning_strength": 0., "lightning_interval": 8.,
}
const VARIANTS := [
	{},
	{"coverage": .45, "sun_azimuth": -25., "sun_elevation": 14., "cloud_scale": .9,
	 "map_offset": Vector2(-1480,3200), "wind_speed": 12.},
	{"coverage": .41, "sun_azimuth": -12., "sun_elevation": 3.5, "cloud_scale": .89,
	 "map_offset": Vector2(3650,-2500), "wind_speed": 11.},
	{"coverage": .64, "sun_azimuth": -32., "sun_elevation": 17., "cloud_scale": 1.16,
	 "map_offset": Vector2(-2350,1100), "storm": .94, "wind_speed": 42.,
	 "extinction": 26., "cloud_type": .68, "cloud_base": 1150., "thickness": 3150.,
	 "erosion": .88, "cirrus": .12, "brightness": 1.06, "haze": 1.04,
	 "altostratus": .81, "as_base": 4850., "as_thickness": 1300., "as_extinction": 3.3,
	 "lightning_strength": 1.},
	{"coverage": .60, "sun_azimuth": 44., "sun_elevation": 12., "cloud_scale": 1.03,
	 "map_offset": Vector2(1150,-2640), "wind_speed": 26., "cloud_type": .52,
	 "thickness": 2250., "extinction": 20., "brightness": .94, "erosion": .74},
	{"coverage": 0., "cirrus": 0., "altocumulus": .51, "sun_elevation": 20.},
	{"coverage": 0., "cirrus": 0., "altostratus": .81, "sun_azimuth": 29.},
	{"coverage": .245, "cirrus": .19, "altocumulus": .265, "altostratus": .35,
	 "as_extinction": 2.1, "as_scale": 1., "sun_elevation": 11., "sun_azimuth": 18.},
	{"coverage": 0., "cirrus": .02, "altocumulus": .54, "ac_pattern": 4,
	 "ac_base": 2000., "ac_thickness": 2600., "ac_scale": 1., "ac_extinction": 14.,
	 "altostratus": .37, "as_base": 5550., "as_thickness": 980., "as_extinction": 2.4,
	 "as_scale": 1.23, "map_offset": Vector2(5900,-1300), "wind_speed": 10.,
	 "haze": .83, "sun_elevation": 11., "sun_azimuth": -110., "brightness": .84},
	# Mixed skies. Each has a distinct layout, independent of solar time.
	{"coverage": .31, "cloud_type": .577, "extinction": 6.1, "erosion": .72,
	 "cloud_base": 1450., "thickness": 3410., "cloud_scale": 1.07, "cirrus": .25,
	 "map_offset": Vector2(800,-1900), "sun_elevation": 24., "sun_azimuth": 34.,
	 "altocumulus": .204, "ac_pattern": 4, "ac_base": 4400., "ac_thickness": 410.,
	 "ac_scale": 2.16, "ac_extinction": 14.9, "brightness": 1.05},
	{"coverage": .36, "cloud_type": .48, "thickness": 1710., "cloud_base": 1160.,
	 "cloud_scale": .66, "map_offset": Vector2(-1480,3200), "cirrus": .13,
	 "altocumulus": .41, "ac_pattern": 3, "ac_scale": .92, "ac_thickness": 530.,
	 "sun_elevation": 8., "sun_azimuth": -38., "wind_speed": 12., "wind_angle": -22.},
	{"coverage": .46, "cloud_type": .39, "thickness": 650., "cloud_base": 1830.,
	 "cloud_scale": 1.56, "erosion": 1.18, "map_offset": Vector2(-5840,3410),
	 "cirrus": .38, "altocumulus": .42, "ac_pattern": 3, "ac_base": 4890.,
	 "ac_scale": 1.48, "ac_thickness": 300., "ac_extinction": 16., "wind_speed": 7.,
	 "sun_elevation": -.8, "sun_azimuth": -3., "haze": .5, "brightness": .94},
	{"coverage": .41, "cloud_type": .47, "cloud_base": 940., "thickness": 1950.,
	 "map_offset": Vector2(-2350,1100), "storm": .68, "wind_speed": 33., "wind_angle": 49.,
	 "extinction": 21., "erosion": 1.13, "cirrus": .05, "cloud_scale": .81,
	 "altostratus": .83, "as_base": 4210., "as_thickness": 1960., "as_extinction": 6.3,
	 "altocumulus": .32, "ac_base": 3410., "sun_elevation": 13., "sun_azimuth": 32.},
	{"coverage": .65, "cloud_type": .42, "thickness": 1580., "cloud_base": 1010.,
	 "cloud_scale": 1.18, "map_offset": Vector2(1150,-2640), "wind_speed": 9.,
	 "erosion": .72, "cirrus": .21, "altocumulus": .35, "ac_pattern": 1, "ac_base": 3950.,
	 "ac_scale": 1.14, "sun_elevation": 14., "sun_azimuth": 37., "brightness": .91},
	{"coverage": .24, "cloud_type": .61, "thickness": 1690., "cloud_scale": .58,
	 "map_offset": Vector2(2280,-670), "cirrus": .19, "altocumulus": .502, "ac_pattern": 2,
	 "ac_scale": .69, "ac_base": 4040., "ac_thickness": 370., "ac_extinction": 6.8, "wind_angle": 63.,
	 "sun_elevation": 31., "sun_azimuth": 49., "haze": .61},
	{"coverage": .536, "cloud_type": .178, "extinction": 3.6, "erosion": .95,
	 "cloud_base": 540., "thickness": 1520., "cloud_scale": .65, "cirrus": 0.,
	 "map_offset": Vector2(-390,1940), "sun_elevation": 23., "sun_azimuth": 22.,
	 "haze": 2., "brightness": 1.05, "wind_speed": 11.,
	 "altostratus": .78, "as_base": 5620., "as_thickness": 1010., "as_extinction": 3.1,
	 "as_scale": .8, "altocumulus": 0., "ac_pattern": 4, "ac_base": 3820.},
	{"coverage": .29, "cloud_type": .73, "thickness": 2180., "cloud_scale": .94,
	 "map_offset": Vector2(-3860,-1420), "cirrus": .25, "altocumulus": .33, "ac_pattern": 0,
	 "ac_scale": 1.13, "ac_base": 4900., "altostratus": .18, "as_extinction": 1.6,
	 "sun_elevation": -10., "sun_azimuth": 15., "wind_speed": 6., "wind_angle": 127.},
	{"coverage": .23, "cloud_type": .37, "thickness": 820., "cloud_base": 1020.,
	 "cloud_scale": .77, "cirrus": .11, "altocumulus": .56, "ac_pattern": 4,
	 "ac_base": 2150., "ac_thickness": 2540., "ac_scale": .8, "ac_extinction": 15.,
	 "altostratus": .42, "as_base": 5110., "as_thickness": 1130., "as_extinction": 2.8,
	 "as_scale": 1.26, "map_offset": Vector2(-3300,2900), "wind_speed": 8.,
	 "haze": .69, "sun_elevation": 10., "sun_azimuth": -95., "brightness": .88},
	# Low-angle light studies. Same north-facing camera, different cloud fields.
	{"coverage": .246, "cloud_type": .69, "cloud_base": 930., "thickness": 1560.,
	 "cloud_scale": 1.19, "extinction": 11., "erosion": 1.3, "cirrus": .25,
	 "map_offset": Vector2(2900,6100), "altocumulus": .218, "ac_pattern": 3, "ac_base": 3250.,
	 "ac_thickness": 410., "ac_scale": 2.25, "ac_extinction": 2., "altostratus": .266,
	 "as_scale": 1.12, "as_extinction": 1.8, "haze": 1.21, "sun_elevation": -1.2,
	 "sun_azimuth": -83., "wind_speed": 6., "ac_wind": 1.9},
	{"coverage": .185, "cloud_type": .44, "cloud_base": 810., "thickness": 1910.,
	 "cloud_scale": 1.44, "extinction": 9., "erosion": 1.32, "cirrus": .24,
	 "map_offset": Vector2(3050,-15500), "altocumulus": .199, "ac_pattern": 3, "ac_base": 4460.,
	 "ac_thickness": 500., "ac_scale": 2.8, "ac_extinction": 3.4, "altostratus": .275,
	 "as_scale": 1.58, "as_extinction": 1.6, "as_thickness": 920., "haze": .853,
	 "sun_elevation": -0.6, "sun_azimuth": -16., "wind_speed": 9., "brightness": 1.38},
	{"coverage": .465, "cloud_type": .29, "cloud_base": 740., "thickness": 1650.,
	 "cloud_scale": 1.33, "erosion": 1.15, "extinction": 14., "cirrus": .18,
	 "map_offset": Vector2(-13700,-12400), "altocumulus": .69, "ac_pattern": 4, "ac_base": 1500.,
	 "ac_thickness": 2570., "ac_scale": 1.21, "ac_extinction": 17., "altostratus": .33,
	 "as_base": 4930., "as_thickness": 1270., "as_scale": 1.31, "as_extinction": 5., "haze": 1.06,
	 "sun_elevation": 9.4, "sun_azimuth": -91., "wind_speed": 7., "brightness": 1.82},
]


static func preset(index: int) -> Dictionary:
	if index < 0 or index >= VARIANTS.size():
		return {}
	return DEFAULTS.merged(VARIANTS[index], true)


static func matches(node: Node) -> int:
	for i in VARIANTS.size():
		var equal := true
		for key in DEFAULTS:
			var expected: Variant = VARIANTS[i].get(key, DEFAULTS[key])
			if key == "map_offset":
				equal = node.get(key).is_equal_approx(expected)
			else:
				equal = is_equal_approx(node.get(key), expected)
			if not equal:
				break
		if equal:
			return i
	return -1


static func save(node: Node, path: String) -> Error:
	var values := {}
	for key in DEFAULTS:
		values[key] = node.get(key)
	var offset: Vector2 = values.map_offset
	values.map_offset = [offset.x, offset.y]
	var file := FileAccess.open(path, FileAccess.WRITE)
	if not file:
		return FileAccess.get_open_error()
	var text := JSON.stringify({"volumetric_clouds": VERSION, "weather": values}, "\t")
	return OK if file.store_string(text + "\n") else ERR_FILE_CANT_WRITE


static func read(node: Node, path: String) -> Dictionary:
	var file := FileAccess.open(path, FileAccess.READ)
	if not file or file.get_length() > 65536:
		return {}
	var json := JSON.new()
	if json.parse(file.get_as_text()) != OK or not json.data is Dictionary:
		return {}
	var data: Dictionary = json.data
	var version: Variant = data.get("volumetric_clouds")
	if not _number(version) or (version != 1 and version != 2 and version != VERSION):
		return {}
	if data.size() != 2 or not data.get("weather") is Dictionary:
		return {}
	var values: Dictionary = data.weather
	var keys := DEFAULTS.keys()
	if version == 1:
		keys = V1_KEYS
	elif version == 2:
		keys = V2_KEYS
	if values.size() != keys.size() or not values.has_all(keys):
		return {}
	var offset: Variant = values.map_offset
	if not offset is Array or offset.size() != 2:
		return {}
	for x in offset:
		if not _number(x) or absf(x) > 1.e8:
			return {}
	values.map_offset = Vector2(offset[0], offset[1])
	var validated := 1
	for prop in node.get_property_list():
		var key: String = prop.name
		if key == "map_offset" or not values.has(key):
			continue
		if not _number(values[key]):
			return {}
		var limits := String(prop.hint_string).split(",")
		if key == "ac_pattern" and prop.hint == PROPERTY_HINT_ENUM:
			# Godot parses JSON numbers as floats. Validate before converting to int.
			var index: float = values[key]
			if index < 0. or index >= limits.size() or index != floorf(index):
				return {}
			values[key] = int(index)
		elif prop.hint == PROPERTY_HINT_RANGE:
			if values[key] < limits[0].to_float() or values[key] > limits[1].to_float():
				return {}
		else:
			return {}
		validated += 1
	if validated != values.size():
		return {}
	# Older skies must not inherit layers or lightning from the previous weather.
	return DEFAULTS.merged(values, true) if version < VERSION else values


static func _number(value: Variant) -> bool:
	return (value is float or value is int) and is_finite(value)
