extends RefCounted
## 只在渲染线程操作全局 RenderingDevice；所有资源都由本对象持有。
const M = preload("res://materials.gd")
const SHADERS := ["schedule", "environment", "sand_sim", "resolve", "paint", "explode", "classic",
	"burst", "inspect", "skylight", "emit", "propagate", "palette"]
const LIGHT_STEPS := 20 # 4×4 光照网格，偶数轮回到 light[0]
const BURST_TICKS := 264
const MAX_BURSTS := 6
const BURST_EXTENT := 272 # 包含重力抛物线的最大绘制范围
static var cave_image: Image
const CHUNK := 64
const MAX_CHUNKS := 256
const MAX_STEPS := 8
const BLAST_PHASES := 14 # 清空、六轮申请与搬移、中心伤害
const BRUSH_RADIUS := 16
const BLAST_RADIUS := 36
enum { NONE, PAINT, ERASE, EXPLODE }

var rd: RenderingDevice
var width: int
var tick := 0
var front := 0
var display: RID
var enhanced := true
var light: Array[RID] = []
var gas: RID
var effects: RID
var plume: RID
var probe: RID
var roof: RID
var cave: RID
var linear_filter: RID
var bursts: Array[Vector3i] = []
var conditioned: RID
var states: Array[RID] = []
var tiles: RID
var plans: RID
var rules: RID
var _resources: Array[RID] = []
var _sets := {}
var _pipelines := {}
var _params := PackedInt32Array()
var _initial_flags := PackedByteArray()

static func load_shaders() -> Dictionary:
	if not cave_image:
		cave_image = preload("res://grotto.png").get_image()
		cave_image.convert(Image.FORMAT_RGBA8)
	var shaders := {}
	for key in SHADERS:
		var shader := load("res://%s.glsl" % key) as RDShaderFile
		if shader == null:
			push_error("无法加载计算着色器 %s" % key)
			return {}
		var spirv := shader.get_spirv()
		if spirv == null or not spirv.compile_error_compute.is_empty():
			push_error("%s 编译失败 %s" % [key, spirv.compile_error_compute if spirv else ""])
			return {}
		shaders[key] = spirv
	return shaders

func _own(rid: RID) -> RID:
	if rid.is_valid():
		_resources.append(rid)
	return rid

func _texture(display_only: bool, data := PackedByteArray()) -> RID:
	var fmt := RDTextureFormat.new()
	fmt.width = width
	fmt.height = width
	fmt.format = RenderingDevice.DATA_FORMAT_R8G8B8A8_UNORM if display_only else RenderingDevice.DATA_FORMAT_R32G32B32A32_SFLOAT
	fmt.usage_bits = RenderingDevice.TEXTURE_USAGE_STORAGE_BIT | RenderingDevice.TEXTURE_USAGE_CAN_COPY_FROM_BIT
	if display_only:
		fmt.usage_bits |= RenderingDevice.TEXTURE_USAGE_SAMPLING_BIT
	else:
		fmt.usage_bits |= RenderingDevice.TEXTURE_USAGE_CAN_UPDATE_BIT
	var layers: Array[PackedByteArray] = []
	if not data.is_empty():
		layers.append(data)
	return _own(rd.texture_create(fmt, RDTextureView.new(), layers))

func _field(size: int) -> RID:
	var fmt := RDTextureFormat.new()
	fmt.width = size
	fmt.height = size
	fmt.format = RenderingDevice.DATA_FORMAT_R16G16B16A16_SFLOAT
	fmt.usage_bits = RenderingDevice.TEXTURE_USAGE_STORAGE_BIT | RenderingDevice.TEXTURE_USAGE_SAMPLING_BIT
	return _own(rd.texture_create(fmt, RDTextureView.new()))

func _setup_lighting() -> bool:
	light = [_field(width / 4), _field(width / 4)]
	gas = _field(width / 4)
	effects = _field(width)
	plume = _texture(true)
	probe = _own(rd.storage_buffer_create(16))
	roof = _own(rd.storage_buffer_create(width * 4))
	var sampler := RDSamplerState.new()
	sampler.mag_filter = RenderingDevice.SAMPLER_FILTER_LINEAR
	sampler.min_filter = RenderingDevice.SAMPLER_FILTER_LINEAR
	linear_filter = _own(rd.sampler_create(sampler))
	var fmt := RDTextureFormat.new()
	fmt.width = cave_image.get_width()
	fmt.height = cave_image.get_height()
	fmt.format = RenderingDevice.DATA_FORMAT_R8G8B8A8_UNORM
	fmt.usage_bits = RenderingDevice.TEXTURE_USAGE_SAMPLING_BIT
	cave = _own(rd.texture_create(fmt, RDTextureView.new(), [cave_image.get_data()]))
	for rid in [light[0], light[1], gas, effects, plume, probe, roof, linear_filter, cave]:
		if not rid.is_valid():
			return false
	return true

func _bindings(key: String, shader: RID, items: Array) -> bool:
	var uniforms: Array[RDUniform] = []
	for rid in items:
		var u := RDUniform.new()
		u.binding = uniforms.size()
		if key == "palette" and u.binding in [2, 3, 4]:
			u.uniform_type = RenderingDevice.UNIFORM_TYPE_SAMPLER_WITH_TEXTURE
			u.add_id(linear_filter)
		elif rid in [tiles, rules, plans, roof, probe]:
			u.uniform_type = RenderingDevice.UNIFORM_TYPE_STORAGE_BUFFER
		else:
			u.uniform_type = RenderingDevice.UNIFORM_TYPE_IMAGE
		u.add_id(rid)
		uniforms.append(u)
	var binding := _own(rd.uniform_set_create(uniforms, shader, 0))
	_sets[key].append(binding)
	return binding.is_valid()

func setup(device: RenderingDevice, shaders: Dictionary, size: int, seed_data: PackedByteArray) -> bool:
	rd = device
	width = size
	if not rd or shaders.size() != SHADERS.size() or size < CHUNK or size % CHUNK != 0:
		return false
	var tile_count := (width / CHUNK) * (width / CHUNK)
	if tile_count > MAX_CHUNKS:
		return false
	if seed_data.size() != width * width * 16:
		return false
	_params = PackedInt32Array([0, 0, 0, 0, width, 0, width / CHUNK, 0])
	_params.append_array(M.parameters())
	var flags := PackedInt32Array()
	flags.resize(1 + 2 * MAX_CHUNKS)
	for i in tile_count:
		flags[i + 1] = 1
	_initial_flags = flags.to_byte_array()
	var table := M.table()
	tiles = _own(rd.storage_buffer_create(_initial_flags.size(), _initial_flags))
	plans = _own(rd.storage_buffer_create(width * width * 4))
	rules = _own(rd.storage_buffer_create(table.size(), table))
	states = [_texture(false, seed_data), _texture(false, seed_data)]
	conditioned = _texture(false)
	display = _texture(true)
	if _resources.size() != 7 or not _setup_lighting():
		return false
	for key in SHADERS:
		var shader := _own(rd.shader_create_from_spirv(shaders[key]))
		if not shader.is_valid():
			return false
		_pipelines[key] = _own(rd.compute_pipeline_create(shader))
		if not _pipelines[key].is_valid():
			return false
		_sets[key] = []
		for i in 2:
			var inputs: Array
			match key:
				"schedule": inputs = [tiles]
				"environment": inputs = [tiles, states[i], conditioned]
				"sand_sim": inputs = [tiles, conditioned, plans, rules, states[i]]
				"resolve": inputs = [tiles, conditioned, plans, states[1 - i]]
				"paint": inputs = [tiles, states[i]]
				"explode": inputs = [tiles, states[i], plans]
				"classic": inputs = [states[i], display]
				"burst": inputs = [effects, plume, states[i]]
				"inspect": inputs = [states[i], probe]
				"skylight": inputs = [states[i], roof]
				"emit": inputs = [states[i], roof, light[0], gas, effects]
				"propagate": inputs = [light[i], light[1 - i]]
				"palette": inputs = [states[i], display, light[LIGHT_STEPS % 2], gas, cave, effects, plume]
			if not _bindings(key, shader, inputs):
				return false
	return true

func reset(data: PackedByteArray) -> void:
	for texture in states:
		rd.texture_update(texture, 0, data)
	rd.buffer_update(tiles, 0, _initial_flags.size(), _initial_flags)
	tick = 0
	front = 0
	bursts.clear()

func _dispatch(list: int, key: String, groups: int, phase := 0) -> void:
	_params[0] = tick
	_params[1] = phase
	var push := _params.to_byte_array()
	rd.compute_list_bind_compute_pipeline(list, _pipelines[key])
	var variant := (phase & 1) if key == "propagate" else front
	rd.compute_list_bind_uniform_set(list, _sets[key][variant], 0)
	rd.compute_list_set_push_constant(list, push, push.size())
	rd.compute_list_dispatch(list, groups, 1 if key == "skylight" else groups, 1)
	# 后续阶段会读取本阶段结果。全局设备由 Godot 提交，无需 CPU 等待。
	if key != "palette" and key != "classic":
		rd.compute_list_add_barrier(list)

func advance(steps: int, action := NONE, mouse := Vector2i.ZERO, brush := M.EMPTY) -> void:
	assert(steps >= 1 and steps <= MAX_STEPS)
	_params[2] = mouse.x
	_params[3] = mouse.y
	_params[5] = BLAST_RADIUS if action == EXPLODE else BRUSH_RADIUS
	_params[7] = M.EMPTY if action == ERASE else brush
	var list := rd.compute_list_begin()
	_dispatch(list, "schedule", 1)
	for s in steps:
		_dispatch(list, "environment", width / 16)
		_dispatch(list, "sand_sim", width / 16)
		_dispatch(list, "resolve", width / 16)
		front = 1 - front
		tick += 1
	if action == EXPLODE:
		bursts.append(Vector3i(mouse.x, mouse.y, tick))
		if bursts.size() > MAX_BURSTS:
			bursts.pop_front()
		for phase in BLAST_PHASES:
			var span := BLAST_RADIUS + 15 if phase == 0 else BLAST_RADIUS
			_dispatch(list, "explode", (span * 2 + 16) / 16, phase)
	elif action == PAINT or action == ERASE:
		_dispatch(list, "paint", (BRUSH_RADIUS * 2 + 16) / 16)
	_draw_world(list)
	rd.compute_list_end()

func _draw_world(list: int) -> void:
	while not bursts.is_empty() and tick - bursts[0].z >= BURST_TICKS:
		bursts.pop_front()
	if not enhanced:
		_dispatch(list, "classic", width / 16)
		return
	var has_burst := int(not bursts.is_empty())
	if has_burst:
		_dispatch(list, "burst", width / 16)
		for event in bursts:
			_params[2] = event.x
			_params[3] = event.y
			_params[5] = tick - event.z
			_dispatch(list, "burst", BURST_EXTENT * 2 / 16, 1)
	_dispatch(list, "skylight", width)
	_dispatch(list, "emit", width / 64, has_burst)
	for i in LIGHT_STEPS:
		_dispatch(list, "propagate", width / 64, i)
	_dispatch(list, "palette", width / 16, has_burst)

func request_probe(p: Vector2i, callback: Callable) -> void:
	_params[2] = p.x
	_params[3] = p.y
	var list := rd.compute_list_begin()
	_dispatch(list, "inspect", 1)
	rd.compute_list_end()
	rd.buffer_get_data_async(probe, callback, 0, 16)

func request_active_count(callback: Callable) -> void:
	rd.buffer_get_data_async(tiles, callback, 0, 4)

func snapshot() -> PackedFloat32Array:
	return rd.texture_get_data(states[front], 0).to_float32_array()

func screenshot() -> Image:
	return Image.create_from_data(width, width, false, Image.FORMAT_RGBA8, rd.texture_get_data(display, 0))

static func counts(data: PackedFloat32Array) -> PackedInt32Array:
	var result := PackedInt32Array()
	result.resize(M.COUNT)
	for i in range(0, data.size(), 4):
		result[int(data[i])] += 1
	return result

func release() -> void:
	# 逆创建顺序释放，先解绑 uniform set 和 pipeline，最后释放纹理与缓冲区。
	_resources.reverse()
	for rid in _resources:
		rd.free_rid(rid)
	_resources.clear()
	_sets.clear()
	_pipelines.clear()
	states.clear()
	light.clear()
	bursts.clear()
	display = RID()
	rd = null
