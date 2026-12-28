@tool
class_name CloudMoon
extends Resource
## 一颗天空卫星。每一颗都可单独保存成 .tres 文件，跨场景共享。

enum Position { MANUAL, LUNAR }
enum Phase { FULL, SUN, CUSTOM }
enum Surface { LUNA, BOREALIS }

@export var active := true
## 拖入正方形的正面贴图，圆盘直径等于图片宽度。支持透明度。留空时用内置贴图。
@export var texture: Texture2D:
	set(value):
		texture = value
		notify_property_list_changed()
@export_enum("月球", "蔚蓝行星") var surface := 0
## 地球月轨模式按月球半径与观测距离计算实际角直径，约 0.5°。关闭时可放大以便观赏。
@export var true_size := false:
	set(value):
		true_size = value
		notify_property_list_changed()
## 视直径。地球月轨按平均距离设置，随远近浮动。幻想行星可设为 20° 或更大。
@export_range(.1, 120., .01, "degrees") var diameter := 7.0
## 地球月轨按时间和地点计算方位、姿态、距离及真实月相。固定方位可以单独指定月相。
@export_enum("固定方位", "地球月轨") var positioning := 0:
	set(value):
		positioning = value
		notify_property_list_changed()
## 0° 朝北（-Z），90° 朝东（+X）。
@export_range(-180., 180., .1, "degrees") var azimuth := -28.0
@export_range(-90., 90., .1, "degrees") var elevation := 28.0
## 旋转卫星表面图案。
@export_range(-180., 180., .1, "degrees") var rotation_degrees := 0.0
@export_color_no_alpha var tint := Color(1., .976, .934)
@export_range(0., 8., .01) var energy := 1.7
@export_enum("满月", "太阳照射", "自定义月相") var phase := 0:
	set(value):
		phase = value
		notify_property_list_changed()
## 0° 满月，±90° 半月，±180° 新月。正负控制受光方向。
@export_range(-180., 180., .1, "degrees") var phase_angle := 58.
## 关闭时，卫星随日出淡出。开启后仍会被云和不透明物体遮挡。
@export var visible_by_day := false:
	set(value):
		visible_by_day = value
		notify_property_list_changed()
@export_range(0., 1., .01) var day_opacity := .76


func _validate_property(property: Dictionary) -> void:
	match property.name:
		"surface":
			if texture:
				property.usage &= ~PROPERTY_USAGE_EDITOR
		"azimuth", "elevation":
			if positioning == Position.LUNAR:
				property.usage &= ~PROPERTY_USAGE_EDITOR
		"true_size":
			if positioning != Position.LUNAR:
				property.usage &= ~PROPERTY_USAGE_EDITOR
		"diameter":
			if positioning == Position.LUNAR and true_size:
				property.usage &= ~PROPERTY_USAGE_EDITOR
		"phase":
			if positioning == Position.LUNAR:
				property.usage &= ~PROPERTY_USAGE_EDITOR
		"phase_angle":
			if positioning == Position.LUNAR or phase != Phase.CUSTOM:
				property.usage &= ~PROPERTY_USAGE_EDITOR
		"day_opacity":
			if not visible_by_day:
				property.usage &= ~PROPERTY_USAGE_EDITOR
