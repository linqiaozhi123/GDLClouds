@tool
extends CompositorEffect
## Cached lighting, cloud integration and sky composition before transparencies.
## Each perspective camera needs its own instance and its own temporal history.


const ROOT := "res://addons/volumetric_clouds/"
const HALF4 := RenderingDevice.DATA_FORMAT_R16G16B16A16_SFLOAT
const SCALES := [1. / 3., 0.5, 2. / 3., 1.0]
const STEPS := [38, 62, 90, 132]
const LIGHT_STEPS := [4, 6, 6, 7]
const HERO_LIGHT_STEPS := [8, 10, 12, 14] # Baked hero shape: refine self-shadowing.
const SHADOW_ATLAS := Vector2i(768, 512) # Local/distant shadows, sky irradiance and vertical depths.
const TOWER_SIZE := Vector3i(768, 768, 16)
const LIGHT_SIZE := Vector3i(192, 192, 24)
const LIGHT_SPAN := 38.4 # km
const BEAM_SIZE := Vector2i(160, 64)
const MULTIPLE_SIZE := Vector2i(32, 32)
const SKY_SIZE := Vector2i(192, 128)
const FRAME_VECTORS := 50 # std140 Frame in common.glslinc
const RESOLVE := 133
const AIR_MODEL := RESOLVE + 4
const FRAME_SETTINGS := AIR_MODEL + 4
const WEATHER_END := FRAME_SETTINGS + 12
const SHAFT_GAIN := WEATHER_END - 2 # strikeAxis.z in the packed frame
const AIR_SCATTER := WEATHER_END - 1 # strikeAxis.w in the packed frame
const STAGES := ["march", "temporal", "compose", "shadow", "towers", "light_volume",
	"transmittance", "sky_view", "multi_scatter", "cloud_average", "cloud_shafts", "path_cache",
	"hero_light", "hero_scatter", "hero_flow", "hero_evolve", "hero_blocks", "hero_distance",
	"hero_model_blocks", "hero_near"]
const PATH_STAGE := 11
const HERO_LIGHT := 12
const HERO_SCATTER := 13
const HERO_FLOW := 14
const HERO_EVOLVE := 15
const HERO_BLOCKS := 16
const HERO_DISTANCE := 17
const HERO_MODEL_BLOCKS := 18
const HERO_NEAR := 19
const V4_DECK := 1
const V4_NEAR := 2
const V4_LIGHT := 4
const V4_FINE := 8
const V4_OPTIONS := V4_DECK | V4_NEAR | V4_LIGHT | V4_FINE
const SCATTER_GRID := Vector3i(96, 32, 48)
const NEAR_GRID := Vector3i(256, 80, 128)
const FLOW_GRID := Vector3i(160, 56, 80)
const HERO_GRID := Vector3i(256, 80, 128)
const HERO_LIGHT_GRID_V3 := Vector3i(128, 40, 64)
const PATH_SIZES := [Vector3i(256,256,32), Vector3i(256,256,16), Vector3i(128,128,12)]
const PATH_PITCH := [.10, .125, .30] # km
const PATH_PHASES := 4 # divides every volume depth
const MEAN_SIZE := Vector2i(128, 128)
var _lock := Mutex.new()
var _images: Array[Texture2D] = []
var _image_rids: Array[RID] = []
var _water_heights: Texture2D
var _water_rid: RID
var _water_grid := Vector3.ZERO
var _water_params := PackedByteArray() # Render thread only.
var _state := PackedFloat32Array()
var _rd: RenderingDevice
var _shaders: Array[RID] = []
var _pipelines: Array[RID] = []
var _march_variants: Array[RID] = []
var _march_variant := 0
var _resources: Array[RID] = []
var _targets: Array[RID] = []
var _repeat: RID
var _linear: RID
var _point: RID
var _shape: RID
var _detail: RID
var _weather: RID
var _regions: RID
var _hero: RID
var _hero_model_static: RID
var _hero_mode := 0
var _hero_extent := Vector3i.ZERO
var _request_time := 0.
var _request_v4 := 0
var _v4 := 0
var _request_group := false
var _v4_group := false
var _hero_time := 0.
var _last_hero_time := 0.
var _hero_model_fields_ready := false
var _hero_model_fields_time := -1.
# Diagnostic control set before the first frame. Keep depth-dependent
# lighting active while comparing against the full integration lattice.
var hero_skip_enabled := true
var _flow: RID
var _model: RID
var _filaments: RID
var _distance: RID
var _scratch: RID
var _distance_axis := Vector3i.ZERO
var _evolved: RID
var _hero_transport: RID
var _hero_near: RID
var _hero_scatter: RID
var _hero_key := PackedFloat32Array()
var _towers: RID
var _occupancy: RID
var _light_volume: RID
var _light_key := PackedFloat32Array()
var _use_volume := false
var _request_volume := false
var _request_paths := true
var _path_sampler: RID
var _path_textures: Array[RID] = [RID(), RID(), RID()]
var _path_keys: Array[PackedFloat32Array] = [PackedFloat32Array(), PackedFloat32Array(), PackedFloat32Array()]
var _path_origins: Array[Vector2i] = [Vector2i.ZERO, Vector2i.ZERO, Vector2i.ZERO]
var _path_lights := PackedVector3Array()
var _path_offsets := PackedVector2Array()
var _path_phases := PackedInt32Array([0,0,0])
var _paths_enabled := false
var _path_scale := Vector4.ZERO
var _path_rect := PackedByteArray()
var _light_direction := Vector3.ZERO
var _tower_key := Vector2(-1., -1.)
var _shadow: RID
var _local_mean: RID
var _mean_valid := false
var _shaft_key := PackedFloat32Array()
var _shadow_key := PackedFloat32Array()
var _probe_key := PackedFloat32Array()
var _baked_wind := Vector2.ZERO
var _baked_ac := Vector2.ZERO
var _baked_as := Vector2.ZERO
var _cascade_center := Vector4.ZERO
var _column_center := Vector2.ZERO
var _beam: RID
var _multiple: RID
var _sky: RID
var _flash: RID
var _flash_size := Vector2i.ZERO
var _beam_key := Vector3.ZERO
var _sky_key := Vector4(-1., -2., -1., -1.)
var _ubo: RID
var _frame := 0
var _history_age := 0
var _phase := 0 # 0 full frame, otherwise 1-based phase within a cycle
var _interleave_period := 2 # 8 is experimental, used by the cadence benchmark.
var _sample_index := 0
var _cycle_delta := Vector2.ZERO
var _size := Vector2i.ZERO
var _previous := PackedFloat32Array()
var _wind := Vector2.ZERO
var _last_layers := PackedFloat32Array()
var _last_sun := Vector3.ZERO
var _last_lunar := Vector4.ZERO
var _failed := false
var _profile_passes := false


func _init() -> void:
	effect_callback_type = EFFECT_CALLBACK_TYPE_PRE_TRANSPARENT
	access_resolved_color = true
	access_resolved_depth = true
	_path_lights.resize(PATH_SIZES.size() * PATH_PHASES)
	_path_offsets.resize(PATH_SIZES.size() * PATH_PHASES)


# Pass immutable snapshots to the render thread. Never access scene nodes there.
func configure(values: PackedFloat32Array, images: Array[Texture2D], cache_light := false,
		water_heights: Texture2D = null, water_grid := Vector3.ZERO, cache_paths := true,
		hero_time := 0., v4_options := 0, v4_group := false) -> void:
	var rids: Array[RID] = []
	for image in images:
		rids.append(image.get_rid())
	var water_rid := water_heights.get_rid() if water_heights else RID()
	_lock.lock()
	_water_heights = water_heights
	_water_rid = water_rid
	_water_grid = water_grid
	_state = values
	_request_volume = cache_light
	_request_paths = cache_paths
	_request_time = maxf(0., hero_time) if is_finite(hero_time) else 0.
	_request_v4 = v4_options
	_request_group = v4_group
	_images = images
	_image_rids = rids
	_lock.unlock()


func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE and _rd:
		for rid in _targets + _resources + _shaders:
			if rid.is_valid():
				_rd.free_rid(rid)


func _sampler(linear: bool, tile := false, wrap_depth := true) -> RID:
	var state := RDSamplerState.new()
	if linear:
		state.mip_filter = RenderingDevice.SAMPLER_FILTER_LINEAR
		state.mag_filter = RenderingDevice.SAMPLER_FILTER_LINEAR
		state.min_filter = RenderingDevice.SAMPLER_FILTER_LINEAR
	if tile:
		state.repeat_u = RenderingDevice.SAMPLER_REPEAT_MODE_REPEAT
		state.repeat_v = RenderingDevice.SAMPLER_REPEAT_MODE_REPEAT
		if wrap_depth:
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


# One volume per camera. Non-baked modes bind the existing fallback sampler.
func _prepare_hero(state: PackedFloat32Array, frame_v4 := 0, group := false) -> void:
	var mode := int(state[121]) if state[111] > .001 and state[121] >= 5. else 0
	var options := (frame_v4 & V4_OPTIONS) if mode == 8 else 0
	if state[20] < 2.:
		options &= ~V4_NEAR
	group = mode == 8 and group
	if mode == _hero_mode and options == _v4 and group == _v4_group:
		return
	_v4 = options
	_v4_group = group
	_shadow_key.clear()
	# v2 and modeled clouds have different brick sizes. Never reuse a field
	# across a model switch, including seeks to the same animation time.
	for rid in [_hero, _hero_model_static, _hero_transport, _hero_scatter, _hero_near, _distance, _scratch]:
		if rid.is_valid():
			_resources.erase(rid)
			_rd.free_rid(rid)
	_hero = RID()
	_hero_model_static = RID()
	_hero_transport = RID()
	_hero_scatter = RID()
	_hero_near = RID()
	_distance = RID()
	_scratch = RID()
	_hero_key.clear()
	_hero_mode = mode
	# A fixed-time version change also needs a new advected model.
	_last_hero_time = -1.
	_history_age = 0
	_hero_model_fields_ready = false
	_hero_model_fields_time = -1.
	if mode >= 7:
		_hero_model_static = _hero_model_texture()
		if _v4 & V4_NEAR:
			_hero_near = _motion_texture(NEAR_GRID, RenderingDevice.DATA_FORMAT_R8_UNORM)
	elif mode:
		_hero = _hero_texture(mode)
	if mode >= 6 and not _failed:
		var lightGrid := HERO_LIGHT_GRID_V3 if mode >= 7 else HERO_GRID
		_hero_transport = _motion_texture(lightGrid, RenderingDevice.DATA_FORMAT_R8G8B8A8_UNORM)
		var scatter_grid := SCATTER_GRID if _v4 & V4_LIGHT else lightGrid
		_hero_scatter = _motion_texture(scatter_grid, RenderingDevice.DATA_FORMAT_R8_UNORM)


func _motion_texture(extent: Vector3i, format: int) -> RID:
	var fmt := RDTextureFormat.new()
	fmt.texture_type = RenderingDevice.TEXTURE_TYPE_3D
	fmt.width = extent.x
	fmt.height = extent.y
	fmt.depth = extent.z
	fmt.format = format
	fmt.usage_bits = RenderingDevice.TEXTURE_USAGE_SAMPLING_BIT | RenderingDevice.TEXTURE_USAGE_STORAGE_BIT
	var rid := _rd.texture_create(fmt, RDTextureView.new())
	if rid.is_valid():
		_resources.append(rid)
	else:
		_failed = true
		push_error("Cannot allocate cloud volume %s" % extent)
	return rid


func _model_field_grid() -> Vector3i:
	if _v4 & V4_FINE:
		return FLOW_GRID
	return Vector3i(FLOW_GRID.x >> 1, FLOW_GRID.y >> 1, FLOW_GRID.z >> 1)


func _prepare_motion() -> void:
	if _hero_mode >= 7:
		# Full-resolution v2 density is never retained. Positive hero_time uses
		# a dynamic low-resolution model; zero keeps the static baked model.
		if _evolved.is_valid():
			_resources.erase(_evolved)
			_rd.free_rid(_evolved)
		_evolved = RID()
		if _hero_time > 0.:
			if not _flow.is_valid():
				_flow = _motion_texture(FLOW_GRID, HALF4)
			if not _model.is_valid():
				_model = _motion_texture(FLOW_GRID, RenderingDevice.DATA_FORMAT_R8G8B8A8_UNORM)
		else:
			for rid in [_flow, _model]:
				if rid.is_valid():
					_resources.erase(rid)
					_rd.free_rid(rid)
			_flow = RID()
			_model = RID()
		if not _filaments.is_valid():
			_filaments = _texture("hero_detail", 128, 128)
		var bricks := _model_field_grid()
		if not _distance.is_valid():
			_distance = _motion_texture(bricks, RenderingDevice.DATA_FORMAT_R8G8_UNORM)
		if not _scratch.is_valid():
			_scratch = _motion_texture(bricks, RenderingDevice.DATA_FORMAT_R8G8_UNORM)
		return
	if _hero_mode == 6 and _hero_time > 0.:
		if not _evolved.is_valid():
			_evolved = _motion_texture(_hero_extent, RenderingDevice.DATA_FORMAT_R8_UNORM)
			_last_hero_time = 0.
		if not _flow.is_valid():
			_flow = _motion_texture(FLOW_GRID, HALF4)
		if not _model.is_valid():
			_model = _motion_texture(FLOW_GRID, RenderingDevice.DATA_FORMAT_R8G8B8A8_UNORM)
		if not _filaments.is_valid():
			_filaments = _texture("hero_detail", 128, 128)
		var bricks := (_hero_extent + Vector3i.ONE * 7) / 8
		if not _distance.is_valid():
			_distance = _motion_texture(bricks, RenderingDevice.DATA_FORMAT_R8G8_UNORM)
		if not _scratch.is_valid():
			_scratch = _motion_texture(bricks, RenderingDevice.DATA_FORMAT_R8G8_UNORM)
		return
	var had_any := false
	for rid in [_evolved, _flow, _model, _filaments, _distance, _scratch]:
		if rid.is_valid():
			had_any = true
			_resources.erase(rid)
			_rd.free_rid(rid)
	_flow = RID()
	_model = RID()
	_filaments = RID()
	_distance = RID()
	_scratch = RID()
	_evolved = RID()
	if had_any:
		_last_hero_time = 0.


# Advect from the immutable density, never from the last resampled frame.
# Re-seeking to a timestamp reconstructs identical droplets without drift.
func _evolve_hero(list: int) -> void:
	if _hero_mode >= 7:
		if _hero_time <= 0. or _hero_time == _last_hero_time:
			return
		if not _flow.is_valid() or not _model.is_valid() or not _hero_model_static.is_valid():
			return
		# v3 updates only the low-resolution model and flow. The fine density
		# is reconstructed on demand by the runtime noise sampler.
		_dispatch(list, HERO_FLOW, Vector2i(FLOW_GRID.x, FLOW_GRID.y),
			[_binding(4, _flow), _binding(5, _model), _binding(6, _hero_model_static, _linear),
			_binding(7, _filaments, _repeat)], FLOW_GRID.z)
		_rd.compute_list_add_barrier(list)
		return
	if not _evolved.is_valid() or _hero_time == _last_hero_time:
		return
	_dispatch(list, HERO_FLOW, Vector2i(FLOW_GRID.x, FLOW_GRID.y),
			[_binding(4, _flow), _binding(5, _model), _binding(6, _hero, _linear),
			_binding(7, _filaments, _repeat)], FLOW_GRID.z)
	_rd.compute_list_add_barrier(list)
	_dispatch(list, HERO_EVOLVE, Vector2i(_hero_extent.x, _hero_extent.y),
			[_binding(4, _evolved), _binding(5, _hero, _linear), _binding(6, _flow, _linear),
			_binding(7, _model, _linear), _binding(8, _filaments, _repeat)], _hero_extent.z)
	_rd.compute_list_add_barrier(list)
	# Seed with actual R8 samples after erosion. Three axis passes leave the
	# distance to water and the depth below the surface in the same texture.
	var bricks := (_hero_extent + Vector3i.ONE * 7) / 8
	var area := Vector2i(bricks.x, bricks.y)
	_dispatch(list, HERO_BLOCKS, area * 8, [_binding(4, _scratch), _binding(5, _evolved, _point)], bricks.z)
	_rd.compute_list_add_barrier(list)
	for axis in [Vector3i.RIGHT, Vector3i.UP, Vector3i.BACK]:
		_distance_axis = axis
		var output := _scratch if axis == Vector3i.UP else _distance
		var source := _distance if axis == Vector3i.UP else _scratch
		_dispatch(list, HERO_DISTANCE, area, [_binding(4, output), _binding(5, source, _point)], bricks.z)
		_rd.compute_list_add_barrier(list)


func _update_hero_light(list: int, state: PackedFloat32Array) -> void:
	if _hero_mode < 6:
		return
	var src := 33 if state[1] < -.093 else 0
	var key := state.slice(src, src+3)
	key.append_array(state.slice(109, 113))
	key.append(_hero_time)
	key.append(src)
	if key == _hero_key:
		return
	if (_v4 & V4_LIGHT) and not _hero_key.is_empty() and key.slice(3) == _hero_key.slice(3):
		# Compare with the last solve so very slow sun motion still accumulates.
		var old_dir := Vector3(_hero_key[0], _hero_key[1], _hero_key[2])
		if old_dir.angle_to(Vector3(key[0], key[1], key[2])) < deg_to_rad(.1):
			return
	_hero_key = key
	var grid := HERO_LIGHT_GRID_V3 if _hero_mode >= 7 else HERO_GRID
	var area := Vector2i(grid.x, grid.y)
	_dispatch(list, HERO_LIGHT, area, [_binding(4, _hero_transport)], grid.z)
	_rd.compute_list_add_barrier(list)
	# Only the diffuse return is band limited. The direct light and sky
	# fields keep the original resolution, and all three have the same age.
	var scatter := SCATTER_GRID if _v4 & V4_LIGHT else grid
	_dispatch(list, HERO_SCATTER, Vector2i(scatter.x, scatter.y), [_binding(4, _hero_scatter),
		_binding(5, _hero_transport, _linear)], scatter.z)
	_rd.compute_list_add_barrier(list)


func _build_hero_model_fields(list: int) -> void:
	if _hero_mode < 7 or (_hero_model_fields_ready and _hero_model_fields_time == _hero_time):
		return
	if not _distance.is_valid() or not _scratch.is_valid() or not _hero_model_static.is_valid():
		return
	var bricks := _model_field_grid()
	var area := Vector2i(bricks.x, bricks.y)
	var model := _hero_model_static
	if _hero_time > 0. and _model.is_valid():
		model = _model
	# Only the model version and time affect this local field. Reuse across
	# camera and sun changes. The block pass barrier covers both writes.
	if _hero_near.is_valid():
		_dispatch(list, HERO_NEAR, Vector2i(NEAR_GRID.x, NEAR_GRID.y),
			[_binding(4, _hero_near)], NEAR_GRID.z)
	# Fine seeding writes two adjacent slices per invocation. All three
	# distance transforms still span the full model lattice.
	var seed_area := area if _v4 & (V4_LIGHT | V4_FINE) else area * 8
	var seed_slices := (bricks.z >> 1) if _v4 & V4_FINE else bricks.z
	_dispatch(list, HERO_MODEL_BLOCKS, seed_area,
		[_binding(4, _scratch), _binding(5, model, _point)], seed_slices)
	_rd.compute_list_add_barrier(list)
	for axis in [Vector3i.RIGHT, Vector3i.UP, Vector3i.BACK]:
		_distance_axis = axis
		var output := _scratch if axis == Vector3i.UP else _distance
		var source := _distance if axis == Vector3i.UP else _scratch
		_dispatch(list, HERO_DISTANCE, area,
			[_binding(4, output), _binding(5, source, _point)], bricks.z)
		_rd.compute_list_add_barrier(list)
	_hero_model_fields_ready = true
	_hero_model_fields_time = _hero_time


func _hero_texture(mode: int) -> RID:
	var file := ROOT + ("noise/hero_v2.bin" if mode == 6 else "noise/hero.bin")
	var bytes := FileAccess.get_file_as_bytes(file)
	if bytes.size() < 32 or bytes.slice(0, 4).get_string_from_ascii() != "GDLC" or bytes.decode_u32(4) != 1:
		push_error("Missing or invalid baked cloud volume: " + file)
		_failed = true
		return RID()
	var width := bytes.decode_u32(8)
	var height := bytes.decode_u32(12)
	var depth := bytes.decode_u32(16)
	_hero_extent = Vector3i(width, height, depth)
	if mode == 6 and (bytes.decode_float(20) != 3. or bytes.decode_float(28) != 1.5
			or not is_equal_approx(bytes.decode_float(24), 1.9)):
		push_error("Unexpected v2 cloud bounds: " + file)
		_failed = true
		return RID()
	if bytes.size() != 32 + width * height * depth:
		push_error("Unexpected baked cloud volume size: " + file)
		_failed = true
		return RID()
	var fmt := RDTextureFormat.new()
	fmt.texture_type = RenderingDevice.TEXTURE_TYPE_3D
	fmt.format = RenderingDevice.DATA_FORMAT_R8_UNORM
	fmt.width = width
	fmt.height = height
	fmt.depth = depth
	fmt.usage_bits = RenderingDevice.TEXTURE_USAGE_SAMPLING_BIT
	var rid := _rd.texture_create(fmt, RDTextureView.new(), [bytes.slice(32)])
	if not rid.is_valid():
		push_error("Cannot allocate the baked cloud volume: " + file)
		_failed = true
		return RID()
	_resources.append(rid)
	return rid


func _hero_model_texture() -> RID:
	var file := ROOT + ("noise/hero_v4_model.bin" if _hero_mode == 8 else "noise/hero_v3_model.bin")
	if _v4_group:
		file = ROOT + "noise/hero_v4_group.bin"
	var bytes := FileAccess.get_file_as_bytes(file)
	if bytes.size() < 32 or bytes.slice(0, 4).get_string_from_ascii() != "GDLC" or bytes.decode_u32(4) != 1:
		push_error("Missing or invalid compact modeling volume: " + file)
		_failed = true
		return RID()
	var width := bytes.decode_u32(8)
	var height := bytes.decode_u32(12)
	var depth := bytes.decode_u32(16)
	if Vector3i(width, height, depth) != FLOW_GRID:
		push_error("Unexpected compact modeling volume dimensions: " + file)
		_failed = true
		return RID()
	if not is_equal_approx(bytes.decode_float(20), 3.) \
			or not is_equal_approx(bytes.decode_float(24), 1.9) \
			or not is_equal_approx(bytes.decode_float(28), 1.5) \
			or bytes.size() != 32 + width * height * depth * 4:
		push_error("Unexpected compact modeling volume layout: " + file)
		_failed = true
		return RID()
	_hero_extent = Vector3i(width, height, depth)
	var fmt := RDTextureFormat.new()
	fmt.texture_type = RenderingDevice.TEXTURE_TYPE_3D
	fmt.format = RenderingDevice.DATA_FORMAT_R8G8B8A8_UNORM
	fmt.width = width
	fmt.height = height
	fmt.depth = depth
	fmt.usage_bits = RenderingDevice.TEXTURE_USAGE_SAMPLING_BIT
	var rid := _rd.texture_create(fmt, RDTextureView.new(), [bytes.slice(32)])
	if not rid.is_valid():
		push_error("Cannot allocate the compact modeling volume: " + file)
		_failed = true
		return RID()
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
		if file == "march":
			# Keep one source and one descriptor layout. Compile out the
			# tower code for regular decks and the event sweep for low only.
			_march_variants.append(_pipelines[0])
			for mode in [1,2,3]:
				var variant_id := RDPipelineSpecializationConstant.new()
				variant_id.constant_id = 0
				variant_id.value = mode
				var pipeline := _rd.compute_pipeline_create(shader, [variant_id])
				_march_variants.append(pipeline if pipeline.is_valid() else _pipelines[0])
	_ubo = _rd.uniform_buffer_create(FRAME_VECTORS * 16)
	_resources.append(_ubo)
	_repeat = _sampler(true, true)
	_path_sampler = _sampler(true, true, false)
	_linear = _sampler(true)
	_point = _sampler(false)
	_shape = _texture("shape", 128, 128)
	_detail = _texture("detail", 64, 64)
	_weather = _texture("weather", 512, 1)
	_regions = _texture("regions", 512, 1)
	if _failed:
		return
	var fmt := RDTextureFormat.new()
	fmt.width = SHADOW_ATLAS.x
	fmt.height = SHADOW_ATLAS.y
	fmt.format = HALF4
	fmt.usage_bits = RenderingDevice.TEXTURE_USAGE_SAMPLING_BIT | RenderingDevice.TEXTURE_USAGE_STORAGE_BIT
	_shadow = _rd.texture_create(fmt, RDTextureView.new())
	_resources.append(_shadow)
	fmt.width = MEAN_SIZE.x
	fmt.height = MEAN_SIZE.y
	fmt.format = RenderingDevice.DATA_FORMAT_R16G16_SFLOAT
	_local_mean = _rd.texture_create(fmt, RDTextureView.new())
	_resources.append(_local_mean)
	fmt.format = HALF4
	fmt.width = BEAM_SIZE.x
	fmt.height = BEAM_SIZE.y
	_beam = _rd.texture_create(fmt, RDTextureView.new())
	_resources.append(_beam)
	fmt.width = MULTIPLE_SIZE.x
	fmt.height = MULTIPLE_SIZE.y
	_multiple = _rd.texture_create(fmt, RDTextureView.new())
	_resources.append(_multiple)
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
	_shaft_key.clear()
	_frame = 0
	var fmt := RDTextureFormat.new()
	fmt.width = size.x
	fmt.height = size.y
	fmt.usage_bits = RenderingDevice.TEXTURE_USAGE_SAMPLING_BIT | RenderingDevice.TEXTURE_USAGE_STORAGE_BIT
	fmt.format = HALF4
	for i in 4:
		_targets.append(_rd.texture_create(fmt, RDTextureView.new()))
	# Four depth intervals per shaft ray. At Balanced this is 1/4 on each
	# axis of the final viewport. History and ray buffers stay independent.
	fmt.width = (size.x + 1) >> 1
	fmt.height = (size.y + 1) >> 1
	_targets.append(_rd.texture_create(fmt, RDTextureView.new()))


func _prepare_flash(size: Vector2i) -> void:
	if size == _flash_size:
		return
	if _flash.is_valid():
		_resources.erase(_flash)
		_rd.free_rid(_flash)
	var fmt := RDTextureFormat.new()
	fmt.width = size.x
	fmt.height = size.y
	fmt.format = RenderingDevice.DATA_FORMAT_R16_SFLOAT
	fmt.usage_bits = RenderingDevice.TEXTURE_USAGE_SAMPLING_BIT | RenderingDevice.TEXTURE_USAGE_STORAGE_BIT
	_flash = _rd.texture_create(fmt, RDTextureView.new())
	_flash_size = size
	_resources.append(_flash)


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


# Godot 4.8 requires a closed list at timestamp boundaries. Keep the
# normal path on a single list, splitting only in the benchmark.
func _mark_pass(list: int, index: int) -> int:
	if not _profile_passes:
		return list
	_rd.compute_list_end()
	_rd.capture_timestamp("Cloud/" + STAGES[index])
	return _rd.compute_list_begin()


func _dispatch(list: int, index: int, size: Vector2i, extra: Array[RDUniform], z := 1) -> void:
	var bindings: Array[RDUniform] = [_binding(0, _ubo)]
	bindings.append_array([_binding(1, _shape, _repeat), _binding(2, _detail, _repeat),
		_binding(3, _weather, _repeat), _binding(16, _regions, _repeat)])
	bindings.append_array(extra)
	if index == 0 or index == 3 or index == 5 or index == PATH_STAGE or index == HERO_LIGHT or index == HERO_NEAR:
		# The v4 flow uses the otherwise idle turret slot for view and shadow rays.
		if _hero_mode == 8 and _flow.is_valid():
			bindings.append(_binding(8, _flow, _linear))
		else:
			bindings.append(_binding(8, _towers if _towers.is_valid() else _shape, _repeat))
	if index == 0 or index == 3 or index == PATH_STAGE or index == HERO_LIGHT or index == HERO_NEAR:
		var density := _evolved if _evolved.is_valid() else _hero
		if _hero_mode >= 7:
			density = _model if _hero_time > 0. and _model.is_valid() else _hero_model_static
		bindings.append(_binding(19, density if density.is_valid() else _shape, _linear))
		bindings.append(_binding(22, _filaments if _filaments.is_valid() else _detail, _repeat))
	if index == HERO_LIGHT:
		bindings.append(_binding(10, _distance if _distance.is_valid() else _shape, _linear))
	if index == 0:
		bindings.append(_binding(20, _hero_transport if _hero_mode >= 6 else _shape, _linear))
		bindings.append(_binding(21, _hero_scatter if _hero_mode >= 6 else _shape, _linear))
		var volume := _light_volume if _use_volume else _shape
		bindings.append(_binding(9, _hero_near if _hero_near.is_valid() else volume, _linear))
		# Mode 4 and the evolving hero are mutually exclusive.
		if _distance.is_valid():
			bindings.append(_binding(10, _distance, _linear))
		else:
			bindings.append(_binding(10, _occupancy if _occupancy.is_valid() else _shape, _repeat))
		bindings.append(_binding(14, _flash))
		for deck in 3:
			var texture := _path_textures[deck] if _path_scale[deck] > 0. else _shape
			bindings.append(_binding([11,12,15][deck], texture, _path_sampler))
	if index == 0 or index == 2 or index == 3:
		bindings.append(_binding(13, _sky, _linear))
	if index == 2:
		bindings.append(_binding(14, _beam, _linear))
		bindings.append(_binding(15, _flash, _linear))
	var uniforms := UniformSetCacheRD.get_cache(_shaders[index], 0, bindings)
	var pipeline := _march_variants[_march_variant] if index == 0 else _pipelines[index]
	_rd.compute_list_bind_compute_pipeline(list, pipeline)
	_rd.compute_list_bind_uniform_set(list, uniforms, 0)
	if index == 2:
		_rd.compute_list_set_push_constant(list, _water_params, _water_params.size())
	elif index == 0:
		var t := _hero_time if hero_skip_enabled else -_hero_time
		if _hero_mode >= 7:
			# Static v3 still has a valid distance pair. A non-zero signed age
			# enables empty-space jumps and the inner-light depth estimate.
			var age := maxf(_hero_time, 8.) if _hero_model_fields_ready else 0.
			t = age if hero_skip_enabled else -age
		var scales := PackedFloat32Array([_path_scale.x, _path_scale.y, _path_scale.z, t])
		_rd.compute_list_set_push_constant(list, scales.to_byte_array(), 16)
	elif index == HERO_DISTANCE:
		var axis := PackedInt32Array([_distance_axis.x, _distance_axis.y, _distance_axis.z, 0])
		_rd.compute_list_set_push_constant(list, axis.to_byte_array(), 16)
	elif index == HERO_FLOW or index == HERO_EVOLVE or index == HERO_LIGHT:
		var t := _hero_time if index != HERO_LIGHT or hero_skip_enabled else 0.
		if index == HERO_LIGHT and (_v4 & V4_FINE):
			# Light uses clock.x only as a skip flag, including static models.
			t = 1. if hero_skip_enabled and _hero_model_fields_ready else 0.
		var clock := PackedFloat32Array([t, 0., 0., 0.])
		_rd.compute_list_set_push_constant(list, clock.to_byte_array(), 16)
	elif index == PATH_STAGE:
		_rd.compute_list_set_push_constant(list, _path_rect, _path_rect.size())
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


func _path_region(list: int, deck: int, rect: Rect2i, phase := -1) -> void:
	if not rect.has_area():
		return
	var stride := 1 if phase < 0 else PATH_PHASES
	_path_rect = PackedInt32Array([rect.position.x, rect.position.y, rect.size.x, rect.size.y,
		deck, 0, maxi(phase,0), stride]).to_byte_array()
	_path_rect.encode_float(20, PATH_PITCH[deck])
	_dispatch(list, PATH_STAGE, rect.size, [_binding(4, _path_textures[deck]),
		_binding(7, _shadow, _linear)], PATH_SIZES[deck].z / stride)


# A sliding, wrapped volume per deck. A camera pan costs nothing. When the
# camera or wind crosses a grid boundary only the newly exposed strips change.
func _update_paths(list: int, state: PackedFloat32Array, camera: Vector3) -> void:
	_path_scale = Vector4.ZERO
	if not _paths_enabled or state[19] <= 0. or (state[1] <= -.093 and state[36] <= 0.):
		return
	var src := 33 if state[1] < -.093 else 0
	var light := Vector3(state[src], state[src+1], state[src+2])
	var updated := false
	for deck in 3:
		if state[[8,111,115][deck]] <= .001 or (deck == 1 and (_use_volume or state[121] >= 5.)):
			continue
		var size: Vector3i = PATH_SIZES[deck]
		var pitch: float = PATH_PITCH[deck]
		var side := size.x
		var off: int = [4,125,127][deck]
		var wind := Vector2(state[off],state[off+1])
		var center := (Vector2(camera.x,camera.z)*.001-wind)/pitch
		var origin := Vector2i(center.round()) - Vector2i(side >> 1,side >> 1)
		var key := PackedFloat32Array([state[6],state[7],src,LIGHT_STEPS[clampi(int(state[20]),0,3)],
			float(state[132] > 0.)])
		# Diffuse gain, incident spectrum and local erosion remain live.
		if deck == 0:
			key.append_array(state.slice(8,15))
		else:
			var start := 109 if deck == 1 else 113
			key.append_array(state.slice(start,start+4))
			key.append(state[116+deck])
			if deck == 1:
				key.append(state[121])
				if state[121] == 2.:
					key.append_array(state.slice(122,124))
		var delta := origin-_path_origins[deck]
		var rebuild := key != _path_keys[deck] or absi(delta.x) >= side or absi(delta.y) >= side
		# Each group was lit on a different frame. Track the actual samples
		# so a reversing sun can't leave stale slices when it stops, and a
		# steady sweep never compares against an already replaced slice.
		var first := deck * PATH_PHASES
		var phase := -1
		if not rebuild:
			for i in PATH_PHASES:
				var slot := (_path_phases[deck] + i) % PATH_PHASES
				var turn := light.distance_squared_to(_path_lights[first + slot])
				var drift := wind.distance_squared_to(_path_offsets[first + slot])
				if turn >= .014*.014 or drift > .5*.5:
					rebuild = true
					break
				if phase < 0 and (turn >= .001*.001 or drift >= .125*.125):
					phase = slot
		if not _path_textures[deck].is_valid():
			var fmt := RDTextureFormat.new()
			fmt.texture_type = RenderingDevice.TEXTURE_TYPE_3D
			fmt.format = RenderingDevice.DATA_FORMAT_R8G8B8A8_UNORM
			fmt.width = side
			fmt.height = side
			fmt.depth = size.z
			fmt.usage_bits = RenderingDevice.TEXTURE_USAGE_SAMPLING_BIT | RenderingDevice.TEXTURE_USAGE_STORAGE_BIT
			_path_textures[deck] = _rd.texture_create(fmt, RDTextureView.new())
			if not _path_textures[deck].is_valid():
				continue
			_resources.append(_path_textures[deck])
			rebuild = true
		_path_scale[deck] = 1./(pitch*side)
		if not rebuild and phase < 0 and delta == Vector2i.ZERO:
			continue
		updated = true
		if rebuild:
			_path_region(list, deck, Rect2i(origin, Vector2i(side,side)))
			_path_keys[deck] = key
			for i in PATH_PHASES:
				_path_lights[first + i] = light
				_path_offsets[first + i] = wind
			_path_phases[deck] = 0
		else:
			# The Y strip excludes the X strip, so both writes are disjoint.
			var x := origin.x + (side-delta.x if delta.x > 0 else 0)
			var y := origin.y + (side-delta.y if delta.y > 0 else 0)
			_path_region(list, deck, Rect2i(x, origin.y, absi(delta.x), side))
			_path_region(list, deck, Rect2i(origin.x+maxi(0,-delta.x), y, side-absi(delta.x), absi(delta.y)))
			if phase >= 0:
				# Cycle through height slices while the source moves. The new
				# strips above already contain every slice at the current angle.
				var common := Rect2i(origin, Vector2i(side,side)).intersection(
					Rect2i(_path_origins[deck], Vector2i(side,side)))
				_path_region(list, deck, common, phase)
				_path_lights[first + phase] = light
				_path_offsets[first + phase] = wind
				_path_phases[deck] = (phase+1) % PATH_PHASES
		_path_origins[deck] = origin
	if updated:
		_rd.compute_list_add_barrier(list)


func _update_atmosphere(list: int, state: PackedFloat32Array, origin: Vector3) -> void:
	if state.size() < FRAME_SETTINGS or state[AIR_MODEL] == 0.:
		return
	var profile := Vector3(state[16], state[124], state[AIR_MODEL+2])
	var rebuild := _beam_key != profile
	if rebuild:
		_dispatch(list, 6, BEAM_SIZE, [_binding(4, _beam)])
		_rd.compute_list_add_barrier(list)
		# One 8x8 group per LUT cell. Isotropic redistribution depends only
		# on the same optical profile as the beam, even for a moving sun.
		_dispatch(list, 8, MULTIPLE_SIZE * 8, [_binding(4, _multiple), _binding(5, _beam, _linear)])
		_rd.compute_list_add_barrier(list)
		_beam_key = profile
		_sky_key = Vector4(-1., -2., -1., -1.)
	# A high observer can still see the solar disc during twilight.
	if state[1] <= -.092:
		return
	var p := origin * .001
	var height := clampf(p.y + (p.x*p.x+p.z*p.z)/(2.*6371.), 0., 79.9)
	var up := (p + Vector3.UP*6371.).normalized()
	var sun_y := up.dot(Vector3(state[0],state[1],state[2]))
	var scatter := state[AIR_SCATTER] if state.size() >= WEATHER_END else 1.
	# Reuse the view table for pans, wind, exposure edits and sub-metre motion.
	if (rebuild or absf(_sky_key.x-height) > .0005 or absf(_sky_key.y-sun_y) > .00005
			or _sky_key.z != state[AIR_MODEL+3] or _sky_key.w != scatter):
		_dispatch(list, 7, SKY_SIZE, [_binding(4, _sky), _binding(5, _beam, _linear),
			_binding(6, _multiple, _linear)])
		_rd.compute_list_add_barrier(list)
		_sky_key = Vector4(height, sun_y, state[AIR_MODEL+3], scatter)
		_probe_key.clear()


func _probes_changed(state: PackedFloat32Array, camera: Vector3) -> bool:
	# The two irradiance samples depend on sky colour and the local horizon,
	# independently of cloud motion, camera orientation and shadow resolution.
	var p := camera * .001
	var up := (p + Vector3.UP * 6371.).normalized()
	var key := PackedFloat32Array([state[0], state[1], state[2], state[16], state[18], state[23],
		state[124], floorf(p.y * 1000.), floorf((p.x*p.x + p.z*p.z) * (500./6371.)),
		roundf(up.x * 10000.), roundf(up.z * 10000.)])
	key.append_array(state.slice(113, 117))
	key.append_array(state.slice(129, 132))
	if state.size() >= FRAME_SETTINGS:
		key.append_array(state.slice(AIR_MODEL, FRAME_SETTINGS))
	if key == _probe_key:
		return false
	_probe_key = key
	return true


func _shadow_changed(state: PackedFloat32Array, camera: Vector3, clear_sky: bool) -> bool:
	if clear_sky:
		_shadow_key.clear()
		return false
	var low := state[8] > .001
	var ac := state[111] > .001
	var high := state[115] > .001
	var single := int(low) + int(ac) + int(high) == 1
	var drift := Vector2.ZERO
	if single:
		var index := 4 if low else (125 if ac else 127)
		drift = Vector2(state[index], state[index+1])
	# Anchor all grids to the same moving layer. Upload the snapped centres
	# once so CPU cache decisions and shader lookups agree at texel boundaries.
	var moon := state[1] < -.093
	var src := 33 if moon else 0
	var light := Vector3(state[src], state[src+1], state[src+2])
	var lit := light.y > .015 and (not moon or state[36] > 0.)
	var p := Vector2(camera.x, camera.z) * .001 - drift
	# Match lowestBase(), even when the user reorders the decks. Focus between
	# the deck and its ground projection, keeping the latter within 8 km of
	# the centre as the sun sets. Vertical camera motion needs no rebake.
	var projection_base := minf(state[12] if low else INF, state[109] if ac else INF)
	if high:
		projection_base = minf(projection_base, state[113])
	var reach := projection_base / maxf(.015, light.y) if lit else 0.
	var focus := p + Vector2(light.x, light.z) * maxf(.5*reach, reach-8.)
	var center := (focus * 16.).floor() / 16.
	var outer := (center / .75).floor() * .75
	var column := (p * (254./48.)).floor() * (48./254.)
	_cascade_center = Vector4(center.x+drift.x, center.y+drift.y, outer.x+drift.x, outer.y+drift.y)
	_column_center = column + drift
	# Only the coarse quality tier changes the atlas quadrature.
	var key := PackedFloat32Array([light.x, light.y, light.z, float(lit), float(state[20] > 0.),
		state[6], state[7], projection_base, center.x, center.y, column.x, column.y,
		float(low), float(ac), float(high)])
	if state.size() >= AIR_MODEL and state[121] >= 6.:
		key.append(state[RESOLVE+2])
		key.append(_hero_time)
	if low:
		key.append_array(state.slice(8, 15))
	if ac:
		key.append_array(state.slice(109, 113))
		key.append(state[117])
		key.append(state[121])
		if state[121] == 2.:
			key.append_array(state.slice(122, 124))
	if high:
		key.append_array(state.slice(113, 117))
		key.append(state[118])
	var ac_wind := Vector2(state[125], state[126])
	var as_wind := Vector2(state[127], state[128])
	if not single:
		drift = Vector2(state[4], state[5])
	if key == _shadow_key:
		if single:
			if drift.distance_squared_to(_baked_wind) < .016*.016:
				return false
		else:
			# Translate only the common component of the active winds. Bound
			# each layer's residual to less than 1/100 of a near texel.
			var a := drift - _baked_wind if low else Vector2.ZERO
			var b := ac_wind - _baked_ac if ac else Vector2.ZERO
			var c := as_wind - _baked_as if high else Vector2.ZERO
			var shift := (a + b + c) / float(int(low) + int(ac) + int(high))
			const LIMIT_SQ := .0006*.0006
			if shift.length_squared() < .004*.004 and (
					(not low or shift.distance_squared_to(a) < LIMIT_SQ)
					and (not ac or shift.distance_squared_to(b) < LIMIT_SQ)
					and (not high or shift.distance_squared_to(c) < LIMIT_SQ)):
				_cascade_center += Vector4(shift.x, shift.y, shift.x, shift.y)
				_column_center += shift
				return false
	_shadow_key = key
	_baked_wind = drift
	_baked_ac = ac_wind
	_baked_as = as_wind
	return true


func _shafts_changed(state: PackedFloat32Array) -> bool:
	# _upload has saved the current view in _previous. Depth, history jitter
	# and the two strength sliders are applied later, during composition.
	var key := _previous.duplicate()
	key.append_array(PackedFloat32Array([_cascade_center.x, _cascade_center.y,
		_cascade_center.z, _cascade_center.w, _column_center.x, _column_center.y, state[124]]))
	if key == _shaft_key:
		return false
	_shaft_key = key
	return true


func _can_interleave(state: PackedFloat32Array, view: PackedFloat32Array, sun: Vector3, delta: Vector2) -> bool:
	if state.size() >= WEATHER_END and state[FRAME_SETTINGS+1] > 0.:
		return false
	if state.size() < AIR_MODEL or state[RESOLVE+3] == 0. or _history_age < 10 or _size.x < 2:
		return false
	if _hero_time > 0.:
		return false
	# Only reuse samples when the view matches and the wind moves less
	# than half a pixel per frame. Longer cycles can accumulate more drift.
	if view != _previous or sun.distance_squared_to(_last_sun) > 1e-8:
		return false
	var altitude := view[1] + (view[0]*view[0]+view[2]*view[2])/(2.*6371.)
	var angular_step := view[11] / float(_size.y)
	for layer: int in [8, 111, 115]:
		if state[layer] <= .001:
			continue
		var base := 12 if layer == 8 else layer - 2
		var distance := maxf(state[base] - altitude, altitude - state[base] - state[base+1])
		var speed := 1. if layer == 8 else state[119 if layer == 111 else 120]
		if distance < .35 or delta.length()*speed > angular_step*distance:
			return false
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
	layers.append(state[16])
	layers.append_array(state.slice(18, 20))
	if sun.y < .09:
		layers.append(state[23])
	layers.append(state[132])
	if state.size() >= AIR_MODEL:
		layers.append(state[RESOLVE+2])
		layers.append_array(state.slice(AIR_MODEL, FRAME_SETTINGS))
	if state.size() >= WEATHER_END and state[AIR_MODEL] > 0.:
		layers.append(state[AIR_SCATTER])
	layers.append(float(_use_volume))
	layers.append(float(_paths_enabled))
	if (_frame == 0 or layers != _last_layers or _last_sun.dot(sun) <= .999
			or not continuous or movement >= .27 or d.dot(Vector3(old[12], old[13], old[14])) < .8):
		_history_age = 0
	if absf(_hero_time - _last_hero_time) > .5 or _hero_time < _last_hero_time:
		_history_age = 0 # Seek/reset, not normal continuous convection.
	old[3] = minf(.89, float(_history_age)/(_history_age+1.)) * (1.0 - smoothstep(.015, .27, movement))
	# The baked hero cloud carries finer lighting detail than the noise decks.
	# Keep more of each fresh sample so temporal denoising does not erase it.
	if state[121] == 5.:
		old[3] = minf(old[3], .75)
	elif state[121] == 6.:
		old[3] = minf(old[3], .81)
	elif _hero_mode == 8 and _hero_time != _last_hero_time:
		# Reprojection accounts for camera motion but not local convection.
		old[3] = minf(old[3], .70)
	# All phases use the same jitter and read the same completed history.
	# The provisional result is displayed but never accumulated twice.
	if _can_interleave(state, current, sun, delta):
		_phase = _phase % _interleave_period + 1
	else:
		_phase = 0
	if _frame == 0:
		_sample_index = 0
	elif _phase > 1:
		old[0] += _cycle_delta.x
		old[2] += _cycle_delta.y
		delta += _cycle_delta
	else:
		_sample_index += 1
	_cycle_delta = delta
	_history_age = mini(_history_age + 1, 10)
	_last_layers = layers
	_last_lunar = lunar
	var packed := current.duplicate()
	packed.append_array(old)
	packed.append_array(state.slice(0,20))
	# The march shares a quality-scaled cap across all intersected intervals.
	var light_steps: int = HERO_LIGHT_STEPS[quality] if state[121] == 5. else LIGHT_STEPS[quality]
	packed.append_array(PackedFloat32Array([STEPS[quality],light_steps,90.,
			fmod(float(_sample_index % 1024) * .618033989, 1.)]))
	packed.append_array(state.slice(21, 133))
	packed.append_array(PackedFloat32Array([delta.x,delta.y,float(_use_volume),LIGHT_SPAN]))
	# v4 never uses tower lighting. Reuse its enable word for per-view flags.
	if _hero_mode == 8:
		packed[packed.size()-2] = float(_v4)
	packed.append_array(state.slice(RESOLVE, AIR_MODEL) if state.size() >= AIR_MODEL else PackedFloat32Array([0., .55, 0., 0.]))
	if _hero_mode == 8:
		# Resolve.z is unused by a single modeled hero. Share time with the atlas.
		packed[packed.size()-2] = _hero_time
	packed[packed.size()-1] = -_phase if _interleave_period == 8 else _phase
	packed.append_array(state.slice(AIR_MODEL, FRAME_SETTINGS) if state.size() >= FRAME_SETTINGS else PackedFloat32Array([0., 1., 1., .76]))
	var height := clampf(o.y + (o.x*o.x + o.z*o.z)/(2.*6371.), 0., 79.9)
	var horizon := -sqrt(height*(2.*6371.+height))/(6371.+height)
	packed.append_array(PackedFloat32Array([_cascade_center.x, _cascade_center.y, _cascade_center.z,
		_cascade_center.w, _column_center.x, _column_center.y, horizon, asin(horizon)]))
	if state.size() >= WEATHER_END:
		packed.append_array(state.slice(FRAME_SETTINGS, WEATHER_END))
	else:
		packed.resize(FRAME_VECTORS * 4)
		packed[packed.size()-1] = 1. # Default multiple scattering for short frames.
		packed[packed.size()-2] = 1. # Legacy frame without a separate shaft gain.
	assert(packed.size() == FRAME_VECTORS * 4)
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
	var cache_paths := _request_paths
	_last_hero_time = _hero_time
	_hero_time = _request_time
	var frame_v4 := _request_v4
	var frame_group := _request_group
	var images := _images # Hold the Texture2Ds alive until all commands have been recorded.
	var image_rids := _image_rids
	var water_heights := _water_heights
	var water_rid := _water_rid
	var water_grid := _water_grid
	_lock.unlock()
	if snapshot.is_empty():
		return
	if not _rd:
		_setup()
		if _failed:
			return
	_prepare_hero(snapshot, frame_v4, frame_group)
	if not _failed:
		_prepare_motion()
	if _failed:
		return
	var full := buffers.get_internal_size()
	var quality := clampi(int(snapshot[20]), 0, 3)
	# With all volume layers off, a single transparent sample represents every
	# ray. Cirrus, celestial bodies and scene fog still run at full resolution.
	var clear_sky := snapshot[8] <= .001 and snapshot[111] <= .001 and snapshot[115] <= .001
	_march_variant = 0 if snapshot[111] > .001 and snapshot[121] == 4. else 2
	if _v4 != 0:
		_march_variant = 3
	if snapshot[8] > .001 and snapshot[111] <= .001 and snapshot[115] <= .001:
		_march_variant = 1
	_resize(Vector2i.ONE if clear_sky else Vector2i((Vector2(full) * SCALES[quality]).ceil()))
	_prepare_flash(_size if snapshot.size() >= WEATHER_END and snapshot[FRAME_SETTINGS+1] > 0. else Vector2i.ONE)
	var scene := data.get_render_scene_data()
	var origin := scene.get_cam_transform().origin
	var update_light := _prepare_light(snapshot, origin, cache_light)
	var local_banks := snapshot.size() >= AIR_MODEL and snapshot[121] == 6. and snapshot[RESOLVE+2] < 0.
	_paths_enabled = cache_paths and not clear_sky and not local_banks
	if clear_sky:
		_path_scale = Vector4.ZERO
	var update_shadow := _shadow_changed(snapshot, origin, clear_sky)
	var shafts := not clear_sky and snapshot[1] > .015 and snapshot[17] > 0. and snapshot[18] < 1. and (
		snapshot.size() < WEATHER_END or snapshot[SHAFT_GAIN] > 0.)
	# The local mean is in atlas coordinates. It survives camera changes,
	# target reallocations and switching off the rays between frames.
	if update_shadow or clear_sky:
		_mean_valid = false
	if update_shadow or not shafts:
		_shaft_key.clear()
	_upload(scene, snapshot, quality)
	var depth := buffers.get_depth_layer(0)
	var prev := _targets[2 + (_sample_index + 1) % 2]
	var out := _targets[2 + _sample_index % 2]
	var composite: Array[RDUniform] = [_binding(4, out, _linear), _binding(5, _targets[1], _linear),
		_binding(6, depth, _point), _binding(7, buffers.get_color_layer(0)), _binding(8, _shadow, _linear),
		_binding(17, _targets[4], _linear)]
	var terrain := RID()
	if water_heights and water_rid.is_valid():
		terrain = RenderingServer.texture_get_rd_texture(water_rid, false)
	if not terrain.is_valid():
		water_grid = Vector3.ZERO
		terrain = _weather
	composite.append(_binding(18, terrain, _linear))
	_water_params = PackedFloat32Array([water_grid.x, water_grid.y, water_grid.z, 0.]).to_byte_array()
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
	_evolve_hero(list)
	_build_hero_model_fields(list)
	_update_hero_light(list, snapshot)
	if bake:
		_dispatch(list, 4, Vector2i(TOWER_SIZE.x, TOWER_SIZE.y),
			[_binding(4, _towers), _binding(5, _occupancy)], TOWER_SIZE.z >> 2)
		_rd.compute_list_add_barrier(list)
	if _probes_changed(snapshot, origin) or update_shadow:
		_dispatch(list, 3, SHADOW_ATLAS if update_shadow else Vector2i.ONE, [_binding(4, _shadow)])
		_rd.compute_list_add_barrier(list)
	if update_light:
		_dispatch(list, 5, Vector2i(LIGHT_SIZE.x, LIGHT_SIZE.y), [_binding(4, _light_volume),
			_binding(7, _shadow, _linear)], LIGHT_SIZE.z)
		_rd.compute_list_add_barrier(list)
	if not clear_sky:
		_update_paths(list, snapshot, origin)
		if shafts and _shafts_changed(snapshot):
			if not _mean_valid:
				_dispatch(list, 9, MEAN_SIZE, [_binding(4, _shadow, _linear), _binding(5, _local_mean)])
				_rd.compute_list_add_barrier(list)
				_mean_valid = true
			_dispatch(list, 10, Vector2i((_size.x+1)>>1, (_size.y+1)>>1),
				[_binding(4, _shadow, _linear), _binding(5, _local_mean, _linear), _binding(6, _targets[4])])
		var march_size := _size
		if _phase != 0:
			march_size = Vector2i((_size.x+1)>>1, _size.y)
			if _interleave_period == 8:
				march_size = Vector2i((_size.x+3)>>2, (_size.y+1)>>1)
		list = _mark_pass(list, 0)
		_dispatch(list, 0, march_size, [_binding(4, _targets[0]), _binding(5, _targets[1]),
			_binding(6, depth, _point), _binding(7, _shadow, _linear)])
		_rd.compute_list_add_barrier(list)
		list = _mark_pass(list, 1)
		_dispatch(list, 1, _size, [_binding(4, _targets[0], _linear), _binding(5, _targets[1], _linear),
			_binding(6, prev, _linear), _binding(7, out)])
		_rd.compute_list_add_barrier(list)
	list = _mark_pass(list, 2)
	_dispatch(list, 2, full, composite)
	_rd.compute_list_end()
	_frame += 1
