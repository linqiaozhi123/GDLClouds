extends Node3D
## Minimal orbit camera for the baked hero-cloud prototype.

const TARGET := Vector3(0., 1850., 0.)
const HOME_YAW := 0.
const HOME_ELEVATION := -11.8
const HOME_DISTANCE := 6000.

@export_range(10., 1800., 10., "suffix:m") var minimum_distance := 1800.

@onready var camera: Camera3D = $Camera3D
@onready var clouds := $VolumetricClouds
@onready var sun: DirectionalLight3D = $Sun
@onready var help: CanvasLayer = $Help
var _yaw := HOME_YAW
var _elevation := HOME_ELEVATION
var _distance := HOME_DISTANCE


func _ready() -> void:
	# A warmer photographic sun than the automatic palette. With drive_sun
	# disabled the plugin still reads direction and colour from this light.
	var direction: Vector3 = clouds._direction(clouds.sun_azimuth, clouds.sun_elevation)
	sun.global_basis = Basis.looking_at(-direction, Vector3.UP)
	set_orbit(HOME_YAW, HOME_ELEVATION, HOME_DISTANCE)


func set_orbit(yaw_degrees: float, elevation_degrees: float, distance: float) -> void:
	_yaw = deg_to_rad(yaw_degrees)
	_elevation = deg_to_rad(clampf(elevation_degrees, -38., 32.))
	_distance = clampf(distance, minimum_distance, 14000.)
	var dir := Vector3(sin(_yaw) * cos(_elevation), sin(_elevation), cos(_yaw) * cos(_elevation))
	camera.position = TARGET + dir * _distance
	camera.look_at(TARGET, Vector3.UP)


func get_orbit() -> Vector3:
	return Vector3(rad_to_deg(_yaw), rad_to_deg(_elevation), _distance)


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventMouseMotion and event.button_mask & MOUSE_BUTTON_MASK_RIGHT:
		set_orbit(rad_to_deg(_yaw) - event.relative.x * .18,
			rad_to_deg(_elevation) + event.relative.y * .14, _distance)
	elif event is InputEventMouseButton and event.pressed:
		if event.button_index == MOUSE_BUTTON_WHEEL_UP:
			set_orbit(rad_to_deg(_yaw), rad_to_deg(_elevation), _distance * .92)
		elif event.button_index == MOUSE_BUTTON_WHEEL_DOWN:
			set_orbit(rad_to_deg(_yaw), rad_to_deg(_elevation), _distance / .92)
	elif event is InputEventKey and event.pressed and not event.echo:
		if event.keycode == KEY_R:
			set_orbit(HOME_YAW, HOME_ELEVATION, HOME_DISTANCE)
		elif event.keycode == KEY_H:
			help.visible = not help.visible
