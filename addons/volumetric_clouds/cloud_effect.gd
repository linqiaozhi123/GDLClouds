@tool
extends CompositorEffect
## Four per-frame passes plus on-demand tower volumes, before transparencies.
## Each perspective camera needs its own instance and its own temporal history.


const ROOT := "res://addons/volumetric_clouds/"
const HALF4 := RenderingDevice.DATA_FORMAT_R16G16B16A16_SFLOAT
const SCALES := [1. / 3., 0.5, 2. / 3., 1.0]
const STEPS := [38, 62, 90, 132]
const LIGHT_STEPS := [4, 6, 6, 7]
const SHADOW_ATLAS := Vector2i(768, 512) # Local/distant shadows, sky irradiance and vertical depths.
const TOWER_SIZE := Vector3i(768, 768, 16)
const LIGHT_SIZE := Vector3i(192, 192, 24)
const LIGHT_SPAN := 38.4 # km
const BEAM_SIZE := Vector2i(160, 64)
const SKY_SIZE := Vector2i(192, 128)
const STAGES := ["march", "temporal", "compose", "shadow", "towers", "light_volume",
	"transmittance", "sky_view"]
var _lock := Mutex.new()
var _images: Array[Texture2D] = []
var _image_rids: Array[RID] = []
var _state := PackedFloat32Array()
var _rd: RenderingDevice
var _shaders: Array[RID] = []
var _pipelines: Array[RID] = []
var _resources: Array[RID] = []
var _targets: Array[RID] = []
var _repeat: RID
var _linear: RID
var _point: RID
var _shape: RID
var _detail: RID
var _weather: RID
var _towers: RID
var _occupancy: RID
var _light_volume: RID
var _light_key := PackedFloat32Array()
var _use_volume := false
var _request_volume := false
var _light_direction := Vector3.ZERO
var _tower_key := Vector2(-1., -1.)
var _shadow: RID
var _shadow_key := PackedFloat32Array()
var _beam: RID
var _sky: RID
var _beam_key := Vector3.ZERO
var _sky_key := Vector3(-1., -2., -1.)
var _ubo: RID
var _frame := 0
var _history_age := 0
var _size := Vector2i.ZERO
var _previous := PackedFloat32Array()
var _wind := Vector2.ZERO
var _last_layers := PackedFloat32Array()
var _last_sun := Vector3.ZERO
var _last_lunar := Vector4.ZERO
var _failed := false


func _init() -> void:
	effect_callback_type = EFFECT_CALLBACK_TYPE_PRE_TRANSPARENT
	access_resolved_color = true
	access_resolved_depth = true


# Pass immutable snapshots to the render thread. Never access scene nodes there.
func configure(values: PackedFloat32Array, images: Array[Texture2D], cache_light := false) -> void:
	var rids: Array[RID] = []
	for image in images:
		rids.append(image.get_rid())
	_lock.lock()
	_state = values
	_request_volume = cache_light
	_images = images
	_image_rids = rids
	_lock.unlock()


func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE and _rd:
		for rid in _targets + _resources + _shaders:
			if rid.is_valid():
				_rd.free_rid(rid)


func _sampler(linear: bool, tile := false) -> RID:
	var state := RDSamplerState.new()
	if linear:
		state.mip_filter = RenderingDevice.SAMPLER_FILTER_LINEAR
		state.mag_filter = RenderingDevice.SAMPLER_FILTER_LINEAR
		state.min_filter = RenderingDevice.SAMPLER_FILTER_LINEAR
	if tile:
		state.repeat_u = RenderingDevice.SAMPLER_REPEAT_MODE_REPEAT
		state.repeat_v = RenderingDevice.SAMPLER_REPEAT_MODE_REPEAT
		state.repeat_w = RenderingDevice.SAMPLER_REPEAT_MODE_REPEAT
	var rid := _rd.sampler_create(state)
	_resources.append(rid)
	return rid


func _texture(file: String, side: int, depth: int) -> RID:
	var bytes := FileAccess.get_file_as_bytes(ROOT + "noise/" + file + ".bin")
	if bytes.size() != side * side * depth * 4:
		push_error("Missing cloud noise data: " + file + ".bin")
		_failed = true
		return RID()
	var fmt := RDTextureFormat.new()
	fmt.texture_type = RenderingDevice.TEXTURE_TYPE_3D if depth > 1 else RenderingDevice.TEXTURE_TYPE_2D
	fmt.format = RenderingDevice.DATA_FORMAT_R8G8B8A8_UNORM
	fmt.width = side
	fmt.height = side
	fmt.depth = depth
	fmt.usage_bits = RenderingDevice.TEXTURE_USAGE_SAMPLING_BIT
	var rid := _rd.texture_create(fmt, RDTextureView.new(), [bytes])
	_resources.append(rid)
	return rid


func _load_spirv(file: String) -> RDShaderSPIRV:
	var binary := ROOT + file + ".spv"
	if FileAccess.file_exists(binary):
		var compiled := RDShaderSPIRV.new()
		compiled.bytecode_compute = FileAccess.get_file_as_bytes(binary)
		return compiled
	var path := ROOT + file + ".glsl"
	# Command-line runs from a fresh checkout can precede the editor's first import.
	if OS.has_feature("editor") and FileAccess.file_exists(path):
		var src := RDShaderSource.new()
		var code := FileAccess.get_file_as_string(path).replace("#[compute]", "")
		var common := ROOT + "common.glslinc"
		src.source_compute = code.replace('#include "' + common + '"', FileAccess.get_file_as_string(common))
		return _rd.shader_compile_spirv_from_source(src)
	var imported := load(path) as RDShaderFile
	return imported.get_spirv() if imported else null


func _setup() -> void:
	_rd = RenderingServer.get_rendering_device()
	for file in STAGES:
		var spirv := _load_spirv(file)
		if not spirv or not spirv.compile_error_compute.is_empty():
			push_error(file + ": " + (spirv.compile_error_compute if spirv else "shader missing"))
			_failed = true
			return
		var shader := _rd.shader_create_from_spirv(spirv, "Clouds/" + file)
		_shaders.append(shader)
		_pipelines.append(_rd.compute_pipeline_create(shader))
	_ubo = _rd.uniform_buffer_create(45 * 16)
	_resources.append(_ubo)
	_repeat = _sampler(true, true)
	_linear = _sampler(true)
	_point = _sampler(false)
	_shape = _texture("shape", 128, 128)
	_detail = _texture("detail", 64, 64)
	_weather = _texture("weather", 512, 1)
	var fmt := RDTextureFormat.new()
	fmt.width = SHADOW_ATLAS.x
	fmt.height = SHADOW_ATLAS.y
	fmt.format = HALF4
	fmt.usage_bits = RenderingDevice.TEXTURE_USAGE_SAMPLING_BIT | RenderingDevice.TEXTURE_USAGE_STORAGE_BIT
	_shadow = _rd.texture_create(fmt, RDTextureView.new())
	_resources.append(_shadow)
	fmt.width = BEAM_SIZE.x
	fmt.height = BEAM_SIZE.y
	_beam = _rd.texture_create(fmt, RDTextureView.new())
	_resources.append(_beam)
	fmt.width = SKY_SIZE.x
	fmt.height = SKY_SIZE.y
	_sky = _rd.texture_create(fmt, RDTextureView.new())
	_resources.append(_sky)


func _resize(size: Vector2i) -> void:
	if _size == size:
		return
	for rid in _targets:
		_rd.free_rid(rid)
	_targets.clear()
	_size = size
	_frame = 0
	var fmt := RDTextureFormat.new()
	fmt.width = size.x
	fmt.height = size.y
	fmt.usage_bits = RenderingDevice.TEXTURE_USAGE_SAMPLING_BIT | RenderingDevice.TEXTURE_USAGE_STORAGE_BIT
	fmt.format = HALF4
	for i in 4:
		_targets.append(_rd.texture_create(fmt, RDTextureView.new()))


func _binding(index: int, rid: RID, sampler := RID()) -> RDUniform:
	var u := RDUniform.new()
	u.binding = index
	if sampler.is_valid():
		u.uniform_type = RenderingDevice.UNIFORM_TYPE_SAMPLER_WITH_TEXTURE
		u.add_id(sampler)
	else:
		u.uniform_type = RenderingDevice.UNIFORM_TYPE_UNIFORM_BUFFER if index == 0 else RenderingDevice.UNIFORM_TYPE_IMAGE
	u.add_id(rid)
	return u


func _dispatch(list: int, index: int, size: Vector2i, extra: Array[RDUniform], z := 1) -> void:
	var bindings: Array[RDUniform] = [_binding(0, _ubo)]
	bindings.append_array([_binding(1, _shape, _repeat), _binding(2, _detail, _repeat),
		_binding(3, _weather, _repeat)])
	bindings.append_array(extra)
	if index == 0 or index == 3 or index == 5:
		# An existing noise volume satisfies the unused sampler in other modes.
		bindings.append(_binding(8, _towers if _towers.is_valid() else _shape, _repeat))
	if index == 0:
		bindings.append(_binding(9, _light_volume if _use_volume else _shape, _linear))
		bindings.append(_binding(10, _occupancy if _occupancy.is_valid() else _shape, _repeat))
	if index == 0 or index == 2 or index == 3:
		bindings.append(_binding(13, _sky, _linear))
	var uniforms := UniformSetCacheRD.get_cache(_shaders[index], 0, bindings)
	_rd.compute_list_bind_compute_pipeline(list, _pipelines[index])
	_rd.compute_list_bind_uniform_set(list, uniforms, 0)
	_rd.compute_list_dispatch(list, ceili(size.x / 8.0), ceili(size.y / 8.0), z)


func _prepare_towers(state: PackedFloat32Array) -> bool:
	# The field lives in advected weather coordinates. Camera, time, wind,
	# opacity, layer base and horizontal scale do not invalidate its shape.
	if state[121] != 4. or state[111] <= .001:
		return false
	# Heights above 1.8 km give the same fully developed profile.
	var key := Vector2(state[111], clampf(state[110], .55, 1.8))
	if key == _tower_key:
		return false
	if not _towers.is_valid():
		var fmt := RDTextureFormat.new()
		fmt.texture_type = RenderingDevice.TEXTURE_TYPE_3D
		fmt.format = RenderingDevice.DATA_FORMAT_R8_UNORM
		fmt.width = TOWER_SIZE.x
		fmt.height = TOWER_SIZE.y
		fmt.depth = TOWER_SIZE.z
		fmt.usage_bits = RenderingDevice.TEXTURE_USAGE_SAMPLING_BIT | RenderingDevice.TEXTURE_USAGE_STORAGE_BIT
		_towers = _rd.texture_create(fmt, RDTextureView.new())
		if not _towers.is_valid():
			push_error("Cannot allocate the cloud tower density texture.")
			_failed = true
			return false
		_resources.append(_towers)
		# Match the 8x8x4 bake group. Every dimension divides exactly.
		fmt.width = TOWER_SIZE.x >> 3
		fmt.height = TOWER_SIZE.y >> 3
		fmt.depth = TOWER_SIZE.z >> 2
		_occupancy = _rd.texture_create(fmt, RDTextureView.new())
		if not _occupancy.is_valid():
			push_error("Cannot allocate the cloud tower occupancy texture.")
			_failed = true
			return false
		_resources.append(_occupancy)
	_tower_key = key
	return true


func _prepare_light(state: PackedFloat32Array, camera: Vector3, requested: bool) -> bool:
	_use_volume = requested and state[121] == 4. and state[111] > .001 and state[110] >= 1.
	if not _use_volume:
		_light_key.clear()
		return false
	# Quantize in the moving cloud frame. Wind is applied at lookup time.
	# Keep the directional error below 0.06 degrees during clock playback.
	var pitch := LIGHT_SPAN / float(LIGHT_SIZE.x)
	var src := 33 if state[1] < -.093 else 0
	var direction := Vector3(state[src], state[src+1], state[src+2])
	var key := state.slice(109, 113)
	key.append_array(PackedFloat32Array([state[117], state[6], state[7], state[20], float(state[132] > 0.),
		floorf((camera.x*.001-state[125])/pitch+.5), floorf((camera.z*.001-state[126])/pitch+.5), src]))
	if key == _light_key and direction.distance_squared_to(_light_direction) < .000001:
		return false
	if not _light_volume.is_valid():
		var fmt := RDTextureFormat.new()
		fmt.texture_type = RenderingDevice.TEXTURE_TYPE_3D
		fmt.format = HALF4
		fmt.width = LIGHT_SIZE.x
		fmt.height = LIGHT_SIZE.y
		fmt.depth = LIGHT_SIZE.z
		fmt.usage_bits = RenderingDevice.TEXTURE_USAGE_SAMPLING_BIT | RenderingDevice.TEXTURE_USAGE_STORAGE_BIT
		_light_volume = _rd.texture_create(fmt, RDTextureView.new())
		if not _light_volume.is_valid():
			_use_volume = false
			return false
		_resources.append(_light_volume)
	_light_direction = direction
	_light_key = key
	return true


func _update_atmosphere(list: int, state: PackedFloat32Array, origin: Vector3) -> void:
	if state.size() < 141 or state[137] == 0. or state[1] <= -.025:
		return
	var profile := Vector3(state[16], state[124], state[139])
	var rebuild := _beam_key != profile
	if rebuild:
		_dispatch(list, 6, BEAM_SIZE, [_binding(4, _beam)])
		_rd.compute_list_add_barrier(list)
		_beam_key = profile
	var p := origin * .001
	var height := clampf(p.y + (p.x*p.x+p.z*p.z)/(2.*6371.), 0., 79.9)
	var up := (p + Vector3.UP*6371.).normalized()
	var sun_y := up.dot(Vector3(state[0],state[1],state[2]))
	# Reuse the view table for pans, wind, exposure edits and sub-metre motion.
	if (rebuild or absf(_sky_key.x-height) > .0005 or absf(_sky_key.y-sun_y) > .00005
			or _sky_key.z != state[140]):
		_dispatch(list, 7, SKY_SIZE, [_binding(4, _sky), _binding(5, _beam, _linear)])
		_rd.compute_list_add_barrier(list)
		_sky_key = Vector3(height, sun_y, state[140])


func _shadow_changed(state: PackedFloat32Array, camera: Vector3, clear_sky: bool) -> bool:
	# Projected cascades and vertical columns are snapped world-space fields.
	# Translating the camera inside a texel does not change their contents.
	var key := state.slice(0, 3)
	var p := camera * .001
	var altitude := p.y + (p.x*p.x + p.z*p.z) / (2. * 6371.)
	var up := Vector3(p.x, 6371. + p.y, p.z).normalized()
	var local_sun_y := up.dot(Vector3(state[0], state[1], state[2]))
	# The sky probes use a local spherical horizon. Retain their precision
	# independently of the much coarser ground-shadow texel centres.
	key.append_array(PackedFloat32Array([
		floorf(altitude * 1000.), floorf(local_sun_y * 10000.)]))
	if clear_sky:
		key.append_array(state.slice(16, 19))
		key.append_array(state.slice(23, 24))
		key.append_array(state.slice(111, 116))
		key.append_array(state.slice(124, 125))
		key.append_array(state.slice(129, 132))
		key.append_array(state.slice(137))
		return _store_shadow_key(key)
	else:
		key.append_array(state.slice(4, 17))
		key.append_array(state.slice(33, 37))
		key.append_array(state.slice(109, 132))
	# The near light map, far cascade and vertical columns each have their own
	# snapped centre. Update only after the camera or its projected sunlight
	# actually crosses one of these grid boundaries.
	var source := Vector3(state[0], state[1], state[2])
	if state[1] < -.093:
		source = Vector3(state[33], state[34], state[35])
	var offset := .5 * state[12] / maxf(.075, source.y)
	var center := Vector2(p.x + source.x*offset, p.z + source.z*offset)
	center = Vector2(floorf(center.x*16.)/16., floorf(center.y*16.)/16.)
	var outer_pitch := 192. / 256.
	var outer := Vector2(floorf(center.x/outer_pitch)*outer_pitch,
			floorf(center.y/outer_pitch)*outer_pitch)
	var column_pitch := 48. / 254.
	var column := Vector2(floorf(p.x/column_pitch)*column_pitch,
			floorf(p.z/column_pitch)*column_pitch)
	key.append_array(PackedFloat32Array([center.x, center.y, outer.x, outer.y, column.x, column.y]))
	key.append_array(state.slice(137))
	return _store_shadow_key(key)


func _store_shadow_key(key: PackedFloat32Array) -> bool:
	if key == _shadow_key:
		return false
	_shadow_key = key
	return true


func _upload(scene: RenderSceneData, state: PackedFloat32Array, quality: int) -> void:
	var cam := scene.get_cam_transform()
	var proj := scene.get_cam_projection()
	# RenderSceneData supplies the corrected Vulkan projection (flipped Y, reversed Z).
	var near_z := proj.w.z / (1. + proj.z.z)
	var far_z := proj.w.z / maxf(proj.z.z, 1e-9)
	var o := cam.origin * .001
	var r := cam.basis.x
	var u := cam.basis.y
	var d := -cam.basis.z
	var current := PackedFloat32Array([
		o.x, o.y, o.z, near_z * .001,
		r.x, r.y, r.z, 1.0 / proj.x.x,
		u.x, u.y, u.z, 1.0 / absf(proj.y.y),
		d.x, d.y, d.z, far_z * .001])
	var sun := Vector3(state[0], state[1], state[2])
	var wind := Vector2(state[4], state[5])
	var delta := wind - _wind
	var old := current.duplicate() if _frame == 0 else _previous.duplicate()
	old[0] += delta.x
	old[2] += delta.y
	var movement := o.distance_to(Vector3(old[0], old[1], old[2]))
	var lunar := Vector4(state[33], state[34], state[35], state[36]*state[23])
	var continuous := sun.y > .0 or lunar.distance_squared_to(_last_lunar) < .01
	var layers := state.slice(6, 15) # map origin and low-cloud geometry
	layers.append_array(state.slice(109, 125))
	layers.append_array(state.slice(16, 20))
	layers.append(state[132])
	if state.size() >= 137:
		layers.append(state[135])
		layers.append_array(state.slice(137))
	layers.append(float(_use_volume))
	if (_frame == 0 or layers != _last_layers or _last_sun.dot(sun) <= .999
			or not continuous or movement >= .27 or d.dot(Vector3(old[12], old[13], old[14])) < .8):
		_history_age = 0
	old[3] = minf(.89, float(_history_age)/(_history_age+1.)) * (1.0 - smoothstep(.015, .27, movement))
	_history_age = mini(_history_age + 1, 10)
	_last_layers = layers
	_last_lunar = lunar
	var packed := current.duplicate()
	packed.append_array(old)
	packed.append_array(state.slice(0,20))
	# Extend grazing rays beyond the first bank of clouds. The step budget is fixed.
	packed.append_array(PackedFloat32Array([STEPS[quality],LIGHT_STEPS[quality],90.,
			fmod(float(_frame % 1024) * .618033989, 1.)]))
	packed.append_array(state.slice(21, 133))
	packed.append_array(PackedFloat32Array([delta.x,delta.y,float(_use_volume),LIGHT_SPAN]))
	packed.append_array(state.slice(133, 137) if state.size() >= 137 else PackedFloat32Array([0., .55, 0., 0.]))
	packed.append_array(state.slice(137, 141) if state.size() >= 141 else PackedFloat32Array([0., 1., 1., .76]))
	var data := packed.to_byte_array()
	_rd.buffer_update(_ubo, 0, data.size(), data)
	_previous = current
	_wind = wind
	_last_sun = sun


func _render_callback(_type: int, data: RenderData) -> void:
	if _failed:
		return
	var buffers := data.get_render_scene_buffers() as RenderSceneBuffersRD
	if not buffers:
		return
	_lock.lock()
	var snapshot := _state
	var cache_light := _request_volume
	var images := _images # Hold the Texture2Ds alive until all commands have been recorded.
	var image_rids := _image_rids
	_lock.unlock()
	if snapshot.is_empty():
		return
	if not _rd:
		_setup()
		if _failed:
			return
	var full := buffers.get_internal_size()
	var quality := clampi(int(snapshot[20]), 0, 3)
	# With all volume layers off, a single transparent sample represents every
	# ray. Cirrus, celestial bodies and scene fog still run at full resolution.
	var clear_sky := snapshot[8] <= .001 and snapshot[111] <= .001 and snapshot[115] <= .001
	_resize(Vector2i.ONE if clear_sky else Vector2i((Vector2(full) * SCALES[quality]).ceil()))
	var scene := data.get_render_scene_data()
	var origin := scene.get_cam_transform().origin
	var update_light := _prepare_light(snapshot, origin, cache_light)
	_upload(scene, snapshot, quality)
	var depth := buffers.get_depth_layer(0)
	var prev := _targets[2 + (_frame + 1) % 2]
	var out := _targets[2 + _frame % 2]
	var composite: Array[RDUniform] = [_binding(4, out, _linear), _binding(5, _targets[1], _linear),
		_binding(6, depth, _point), _binding(7, buffers.get_color_layer(0)), _binding(8, _shadow, _linear)]
	for i in 4:
		var map := RID()
		if i < images.size() and image_rids[i].is_valid():
			map = RenderingServer.texture_get_rd_texture(image_rids[i], false)
		composite.append(_binding(9 + i, map if map.is_valid() else _weather, _linear))
	var bake := _prepare_towers(snapshot)
	if _failed:
		return
	var list := _rd.compute_list_begin()
	_update_atmosphere(list, snapshot, origin)
	if bake:
		_dispatch(list, 4, Vector2i(TOWER_SIZE.x, TOWER_SIZE.y),
			[_binding(4, _towers), _binding(5, _occupancy)], TOWER_SIZE.z >> 2)
		_rd.compute_list_add_barrier(list)
	if _shadow_changed(snapshot, origin, clear_sky):
		_dispatch(list, 3, Vector2i.ONE if clear_sky else SHADOW_ATLAS, [_binding(4, _shadow)])
		_rd.compute_list_add_barrier(list)
	if update_light:
		_dispatch(list, 5, Vector2i(LIGHT_SIZE.x, LIGHT_SIZE.y), [_binding(4, _light_volume),
			_binding(7, _shadow, _linear)], LIGHT_SIZE.z)
		_rd.compute_list_add_barrier(list)
	_dispatch(list, 0, _size, [_binding(4, _targets[0]), _binding(5, _targets[1]),
		_binding(6, depth, _point), _binding(7, _shadow, _linear)])
	_rd.compute_list_add_barrier(list)
	_dispatch(list, 1, _size, [_binding(4, _targets[0], _linear), _binding(5, _targets[1], _linear),
		_binding(6, prev, _linear), _binding(7, out)])
	_rd.compute_list_add_barrier(list)
	_dispatch(list, 2, full, composite)
	_rd.compute_list_end()
	_frame += 1
