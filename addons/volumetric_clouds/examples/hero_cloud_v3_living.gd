extends "res://addons/volumetric_clouds/examples/hero_cloud.gd"
## Single-cloud v3 demo with optional low-resolution model evolution.

const TIERS := ["性能", "均衡", "高", "超高"]
const TICKS_PER_SECOND := 16.
@export var evolving := true
@export_range(.1, 8., .1) var evolution_speed := 1.
var _seconds := 0.


func _ready() -> void:
	super()
	_caption()


func _process(delta: float) -> void:
	if evolving:
		_seconds += delta * evolution_speed
		clouds.hero_time = floorf(_seconds * TICKS_PER_SECOND) / TICKS_PER_SECOND


func _caption() -> void:
	var motion := "演化 %.1f×" % evolution_speed if evolving else ("已暂停" if _seconds > 0. else "静态")
	help.get_node("Hint").text = "积云 v3  ·  %s / %s  ·  空格 播放/暂停  ·  T 变速  ·  0 重置  ·  Q 画质  ·  右键环绕 / 滚轮缩放  ·  R 复位  ·  H 隐藏" % [
		TIERS[clouds.quality], motion]


func _unhandled_input(event: InputEvent) -> void:
	super(event)
	if event is InputEventKey and event.pressed and not event.echo:
		if event.keycode == KEY_SPACE:
			evolving = not evolving
			_caption()
		elif event.keycode == KEY_T:
			evolution_speed = 4. if evolution_speed <= 1. else 1.
			_caption()
		elif event.keycode == KEY_0:
			evolving = false
			_seconds = 0.
			clouds.hero_time = 0.
			_caption()
		elif event.keycode == KEY_Q:
			clouds.quality = (clouds.quality + 1) % TIERS.size()
			_caption()
