extends "res://addons/volumetric_clouds/examples/hero_cloud.gd"
## Same orbit and reset as v1. Toggle context without moving the camera or sun.

const TIERS := ["性能", "均衡", "高", "超高"]
## Space pauses at the current instant. 0 releases the dynamic volumes.
@export var evolving := false
@export_range(.1, 8., .1) var evolution_speed := 1.
const TICKS_PER_SECOND := 16.
var _seconds := 0.
var _low: float
var _high: float
var _solo := false


func _ready() -> void:
	super()
	_low = clouds.coverage
	_high = clouds.altostratus
	_caption()


func _process(delta: float) -> void:
	if evolving:
		_seconds += delta * evolution_speed
		# Advance by elapsed time, not by frames. Slow evolution needs only
		# a fraction of the display refresh rate on a high-refresh monitor.
		clouds.hero_time = floorf(_seconds * TICKS_PER_SECOND) / TICKS_PER_SECOND


func _caption() -> void:
	var mode := "仅主云" if _solo else "三层"
	var motion := "演化 %.1f×" % evolution_speed if evolving else ("已暂停" if _seconds > 0. else "静态")
	$Help/Hint.text = "积云 v2  ·  %s / %s / %s  ·  空格 播放/暂停  ·  T 变速  ·  0 重置云  ·  B 云幕  ·  Q 画质  ·  右键环绕 / 滚轮缩放  ·  R 复位  ·  H 隐藏" % [
			mode, TIERS[clouds.quality], motion]


func _unhandled_input(event: InputEvent) -> void:
	super(event)
	if event is InputEventKey and event.pressed and not event.echo:
		if event.keycode == KEY_SPACE:
			evolving = not evolving
			_caption()
		elif event.keycode == KEY_0:
			evolving = false
			_seconds = 0.
			clouds.hero_time = 0.
			_caption()
		elif event.keycode == KEY_T:
			evolution_speed = 4. if evolution_speed <= 1. else 1.
			_caption()
		elif event.keycode == KEY_B:
			_solo = not _solo
			clouds.coverage = 0. if _solo else _low
			clouds.altostratus = 0. if _solo else _high
			_caption()
		elif event.keycode == KEY_Q:
			clouds.quality = (clouds.quality + 1) % TIERS.size()
			_caption()
