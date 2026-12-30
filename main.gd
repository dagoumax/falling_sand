extends Node2D
## GPU 像素物理原型 v2（Noita 式分块模拟 + 多子步 + 可破坏地形）
##
## 世界 = 1024x1024 的 rgba32f 纹理：R=材质ID，G=生命/计时，B=血量，A=保留。
## 每帧流程（全部在 GPU 上）：
##   1. 物理模拟 SUBSTEPS 步，只 dispatch"活跃"的 64x64 块（脏块 + 一圈缓冲）
##   2. 爆炸（E）/画笔 写入当前状态
##   3. 调色：未活跃的块变暗（Noita 式战争迷雾），石头随血量变暗
##   4. 读回脏块标记 → 扩展一圈 → 得到下一帧的调度列表
##
## 操作：鼠标左键涂抹、右键/0 擦除、E 爆炸；1沙 2水 3油 4火 5烟 6石 7墙；R 重置

const W := 1024
const H := 1024
const SCALE := 1
const BRUSH_RADIUS := 16
const EXPLODE_RADIUS := 36
const STEP_TIME := 1.0 / 240.0 # 固定时间步：物理始终 240 步/秒
const MAX_STEPS := 8 # 掉帧时的追赶上限
const CHUNK := 64
const CHUNKS_X := W / CHUNK
const CHUNKS_Y := H / CHUNK
const NCHUNKS := CHUNKS_X * CHUNKS_Y

const EMPTY := 0
const WALL := 1
const SAND := 2
const WATER := 3
const OIL := 4
const FIRE := 5
const SMOKE := 6
const STONE := 7
const LAVA := 8

const BRUSH_NAMES := ["擦除", "墙", "沙", "水", "油", "火", "烟", "石", "岩"]

const NMAT := 9
# 通用反应表：reaction[a * NMAT + b] = "材质 a 碰到材质 b 变成什么"
# 编码：目标材质 | (生命值 << 8) | (概率 << 16)
# 概率：0 = 必触发；N = N/65536 概率/步（做慢速反应用，如沙熔化）。加新反应只需在这张表里加一行！
var reaction_table := PackedInt32Array([
	#      空   墙   沙   水   油   火   烟   石   岩浆
	# 空
	0, 0, 0, 0, 0, 0, 0, 0, 0,
	# 墙
	0, 0, 0, 0, 0, 0, 0, 0, 0,
	# 沙（熔进岩浆：1/256 概率/步 ≈ 平均 1 秒一格，整堆沙慢慢沉没）
	0, 0, 0, 0, 0, 0, 0, 0, (256 << 16) | LAVA,
	# 水
	0, 0, 0, 0, 0, SMOKE | (150 << 8), 0, 0, SMOKE | (150 << 8),
	# 油
	0, 0, 0, 0, 0, FIRE | (140 << 8), 0, 0, FIRE | (140 << 8),
	# 火
	0, 0, 0, SMOKE | (150 << 8), 0, 0, 0, 0, 0,
	# 烟
	0, 0, 0, 0, 0, 0, 0, 0, 0,
	# 石
	0, 0, 0, 0, 0, 0, 0, 0, 0,
	# 岩浆
	0, 0, 0, STONE, 0, 0, 0, 0, 0,
])

var rd: RenderingDevice

var sim_pipeline: RID
var paint_pipeline: RID
var explode_pipeline: RID
var pal_pipeline: RID

var tex_a: RID
var tex_b: RID
var disp_tex: RID
var chunk_buf: RID
var reaction_buf: RID

var set_ab: RID
var set_ba: RID
var paint_set_a: RID
var paint_set_b: RID
var exp_set_a: RID
var exp_set_b: RID
var pal_set_a: RID
var pal_set_b: RID

var frame := 0
var step_counter := 0
var accum := 0.0
var front_is_a := true

var brush_mat := SAND
var mouse_world := Vector2i(W / 2, 200)
var mouse_left := false
var mouse_right := false
var explode_pending := false

var world_bytes := PackedByteArray()
var chunk_flags := PackedInt32Array()
var active_list: Array[Vector2i] = []
var zero_flags := PackedByteArray()

var img: Image
var img_tex: ImageTexture

var debug_shot := false
var debug_frames := 60
var debug_explode := false
var debug_pour := false
var debug_sand_pour := false

@onready var sprite: Sprite2D = $Sprite2D
@onready var label: Label = $Label


func _ready() -> void:
	var args := OS.get_cmdline_user_args()
	var idx := args.find("--debug-shot")
	if idx >= 0 and idx + 1 < args.size():
		debug_shot = true
		debug_frames = int(args[idx + 1])
	if args.find("--debug-explode") >= 0:
		debug_explode = true
	if args.find("--debug-pour") >= 0:
		debug_pour = true
	if args.find("--debug-sand") >= 0:
		debug_sand_pour = true
	if DisplayServer.get_name() == "headless":
		label.text = "headless 模式：跳过 GPU 模拟"
		return
	rd = RenderingServer.create_local_rendering_device()
	if rd == null:
		push_error("RenderingDevice 创建失败：需要 Forward+ 渲染器（Vulkan）。")
		label.text = "RenderingDevice 创建失败：需要 Forward+ 渲染器（Vulkan）。"
		return
	_create_textures_and_buffers()
	_init_world()
	_create_shaders()
	img = Image.create(W, H, false, Image.FORMAT_RGBA8)
	img_tex = ImageTexture.create_from_image(img)
	sprite.texture = img_tex
	sprite.scale = Vector2(SCALE, SCALE)
	sprite.position = Vector2(W * SCALE / 2.0, H * SCALE / 2.0)
	_update_label()


func _create_textures_and_buffers() -> void:
	tex_b = rd.texture_create(_fmt(RenderingDevice.DATA_FORMAT_R32G32B32A32_SFLOAT, _sim_usage()), RDTextureView.new(), [])
	disp_tex = rd.texture_create(_fmt(RenderingDevice.DATA_FORMAT_R8G8B8A8_UNORM, _disp_usage()), RDTextureView.new(), [])
	# 脏块标记缓冲区：初始全 1（第一帧全量模拟一次，随后自然收敛）
	var ones := PackedInt32Array()
	ones.resize(NCHUNKS)
	ones.fill(1)
	chunk_buf = rd.storage_buffer_create(NCHUNKS * 4, ones.to_byte_array())
	reaction_buf = rd.storage_buffer_create(reaction_table.size() * 4, reaction_table.to_byte_array())
	zero_flags.resize(NCHUNKS * 4)
	chunk_flags = ones
	active_list = _all_chunks()


func _fmt(format: RenderingDevice.DataFormat, usage: int) -> RDTextureFormat:
	var f := RDTextureFormat.new()
	f.width = W
	f.height = H
	f.format = format
	f.usage_bits = usage
	return f


func _sim_usage() -> int:
	return RenderingDevice.TEXTURE_USAGE_STORAGE_BIT | RenderingDevice.TEXTURE_USAGE_CAN_UPDATE_BIT | RenderingDevice.TEXTURE_USAGE_CAN_COPY_FROM_BIT


func _disp_usage() -> int:
	return RenderingDevice.TEXTURE_USAGE_STORAGE_BIT | RenderingDevice.TEXTURE_USAGE_CAN_COPY_FROM_BIT


func _all_chunks() -> Array[Vector2i]:
	var list: Array[Vector2i] = []
	for i in range(NCHUNKS):
		list.append(Vector2i((i % CHUNKS_X) * CHUNK, (i / CHUNKS_X) * CHUNK))
	return list


func _init_world() -> void:
	var cells := PackedInt32Array()
	cells.resize(W * H)
	# 地面（顶部 40 行留空）
	for x in range(W):
		for y in range(H - 40, H):
			cells[y * W + x] = WALL
	# 沙丘（启动后自动塌成 45 度坡）
	for x in range(160, 340):
		var h: int = 80 - int(abs(x - 250) * 0.55)
		for y in range(H - 40 - h, H - 40):
			cells[y * W + x] = SAND
	# 石头水槽 + 水（槽壁可被爆炸破坏 → 洪水演示）
	for y in range(H - 90, H - 39):
		cells[y * W + 440] = STONE
		cells[y * W + 640] = STONE
	for y in range(H - 88, H - 40):
		for x in range(448, 633):
			cells[y * W + x] = WATER
	# 油池 + 火苗（火点燃油，越烧越浅）
	for y in range(H - 64, H - 40):
		for x in range(680, 840):
			cells[y * W + x] = OIL
	for x in range(720, 800):
		cells[(H - 65) * W + x] = FIRE | (200 << 8)
	# 岩浆池 + 石槽（倒水 → 石壳+蒸汽；倒沙 → 熔化）
	for y in range(H - 90, H - 39):
		cells[y * W + 40] = STONE
		cells[y * W + 152] = STONE
	for y in range(H - 80, H - 40):
		for x in range(48, 145):
			cells[y * W + x] = LAVA
	# 打包成 float 纹理数据（R=ID, G=生命, B=血量）
	var floats := PackedFloat32Array()
	floats.resize(W * H * 4)
	var i := 0
	for v in cells:
		var mid := v & 0xFF
		floats[i] = float(mid)
		floats[i + 1] = float((v >> 8) & 0xFF)
		floats[i + 2] = 100.0 if mid == STONE else 0.0
		floats[i + 3] = 1.0
		i += 4
	world_bytes = floats.to_byte_array()
	tex_a = rd.texture_create(_fmt(RenderingDevice.DATA_FORMAT_R32G32B32A32_SFLOAT, _sim_usage()), RDTextureView.new(), [world_bytes])
	if debug_shot:
		var counts := {}
		for v in cells:
			var mid := v & 0xFF
			counts[mid] = counts.get(mid, 0) + 1
		print("INIT_CENSUS: ", counts)


func _reset_world() -> void:
	if rd == null:
		return
	rd.texture_update(tex_a, 0, world_bytes)
	rd.texture_update(tex_b, 0, world_bytes)
	var ones := PackedInt32Array()
	ones.resize(NCHUNKS)
	ones.fill(1)
	var ones_bytes := ones.to_byte_array()
	rd.buffer_update(chunk_buf, 0, ones_bytes.size(), ones_bytes)
	chunk_flags = ones
	active_list = _all_chunks()
	accum = 0.0
	step_counter = 0


func _load_compute(path: String) -> RID:
	var f: RDShaderFile = load(path)
	if f == null:
		push_error("无法加载 shader: " + path)
		return RID()
	var spirv := f.get_spirv()
	if spirv == null:
		push_error("shader 编译失败: " + path)
		return RID()
	var err: String = spirv.compile_error_compute
	if err != "":
		push_error("shader 编译错误: " + path + "
" + err)
		return RID()
	return rd.shader_create_from_spirv(spirv)


func _create_shaders() -> void:
	var sim_shader := _load_compute("res://sand_sim.glsl")
	var paint_shader := _load_compute("res://paint.glsl")
	var explode_shader := _load_compute("res://explode.glsl")
	var pal_shader := _load_compute("res://palette.glsl")
	sim_pipeline = rd.compute_pipeline_create(sim_shader)
	paint_pipeline = rd.compute_pipeline_create(paint_shader)
	explode_pipeline = rd.compute_pipeline_create(explode_shader)
	pal_pipeline = rd.compute_pipeline_create(pal_shader)
	set_ab = _sim_set(sim_shader, tex_a, tex_b)
	set_ba = _sim_set(sim_shader, tex_b, tex_a)
	paint_set_a = _paint_set(paint_shader, tex_a)
	paint_set_b = _paint_set(paint_shader, tex_b)
	exp_set_a = _paint_set(explode_shader, tex_a)
	exp_set_b = _paint_set(explode_shader, tex_b)
	pal_set_a = _pal_set(pal_shader, tex_a)
	pal_set_b = _pal_set(pal_shader, tex_b)


func _sim_set(shader: RID, in_rid: RID, out_rid: RID) -> RID:
	return rd.uniform_set_create([_img_u(0, in_rid), _img_u(1, out_rid), _buf_u(2, chunk_buf), _buf_u(3, reaction_buf)], shader, 0)


func _paint_set(shader: RID, img_rid: RID) -> RID:
	return rd.uniform_set_create([_img_u(0, img_rid), _buf_u(1, chunk_buf)], shader, 0)


func _pal_set(shader: RID, state_rid: RID) -> RID:
	return rd.uniform_set_create([_img_u(0, state_rid), _img_u(1, disp_tex)], shader, 0)


func _img_u(binding: int, rid: RID) -> RDUniform:
	var u := RDUniform.new()
	u.uniform_type = RenderingDevice.UNIFORM_TYPE_IMAGE
	u.binding = binding
	u.add_id(rid)
	return u


func _buf_u(binding: int, rid: RID) -> RDUniform:
	var u := RDUniform.new()
	u.uniform_type = RenderingDevice.UNIFORM_TYPE_STORAGE_BUFFER
	u.binding = binding
	u.add_id(rid)
	return u


func _push(step: int, flag: int, radius: int, origin: Vector2i) -> PackedByteArray:
	return PackedInt32Array([step, 0, mouse_world.x, mouse_world.y, radius, brush_mat, flag, 0, W, H, origin.x, origin.y, CHUNKS_X, 0, 0, 0]).to_byte_array()


func _expand_flags() -> Array[Vector2i]:
	var expanded := PackedInt32Array()
	expanded.resize(NCHUNKS)
	for i in range(NCHUNKS):
		if chunk_flags[i] == 0:
			continue
		var cx := i % CHUNKS_X
		var cy := i / CHUNKS_X
		for dy in range(-1, 2):
			for dx in range(-1, 2):
				var nx := cx + dx
				var ny := cy + dy
				if nx >= 0 and ny >= 0 and nx < CHUNKS_X and ny < CHUNKS_Y:
					expanded[ny * CHUNKS_X + nx] = 1
	var list: Array[Vector2i] = []
	for i in range(NCHUNKS):
		if expanded[i] != 0:
			list.append(Vector2i((i % CHUNKS_X) * CHUNK, (i / CHUNKS_X) * CHUNK))
	return list


func _process(delta: float) -> void:
	if rd == null:
		return
	# 固定时间步：物理速度与渲染帧率无关（vsync 开/关都一样）
	accum = minf(accum, MAX_STEPS * STEP_TIME) # 限制积压：掉帧后不无限追赶
	accum += delta
	var steps := mini(int(accum / STEP_TIME), MAX_STEPS)
	accum -= steps * STEP_TIME
	if steps == 0:
		return
	# 鼠标 → 世界坐标
	var mp := get_global_mouse_position()
	var wx := int(floor((mp.x - sprite.position.x) / SCALE + W / 2.0))
	var wy := int(floor((mp.y - sprite.position.y) / SCALE + H / 2.0))
	if wx >= 0 and wy >= 0 and wx < W and wy < H:
		mouse_world = Vector2i(wx, wy)
	if debug_explode and frame == 40:
		explode_pending = true
		mouse_world = Vector2i(446, H - 60)
	if debug_pour and frame >= 30 and frame <= 45:
		mouse_left = true
		brush_mat = WATER
		mouse_world = Vector2i(96, H - 100)
	if debug_sand_pour and frame >= 30 and frame <= 45:
		mouse_left = true
		brush_mat = SAND
		mouse_world = Vector2i(96, H - 100)
	var flag := 0
	if explode_pending:
		flag = 3
	elif mouse_left:
		flag = 2 if brush_mat == EMPTY else 1
	elif mouse_right:
		flag = 2
	explode_pending = false

	var step_base := step_counter
	var list := rd.compute_list_begin()
	# 1) 物理模拟：本帧 steps 步，每步只跑活跃块
	for s in range(steps):
		var sim_set: RID = set_ab if front_is_a else set_ba
		rd.compute_list_bind_compute_pipeline(list, sim_pipeline)
		rd.compute_list_bind_uniform_set(list, sim_set, 0)
		for origin in active_list:
			var push := _push(step_base + s, 0, BRUSH_RADIUS, origin)
			rd.compute_list_set_push_constant(list, push, push.size())
			rd.compute_list_dispatch(list, CHUNK / 16, CHUNK / 16, 1)
		front_is_a = not front_is_a
	# 2) 爆炸 / 画笔 → 写入当前 front
	if flag != 0:
		if flag == 3:
			rd.compute_list_bind_compute_pipeline(list, explode_pipeline)
			rd.compute_list_bind_uniform_set(list, exp_set_a if front_is_a else exp_set_b, 0)
		else:
			rd.compute_list_bind_compute_pipeline(list, paint_pipeline)
			rd.compute_list_bind_uniform_set(list, paint_set_a if front_is_a else paint_set_b, 0)
		var radius := EXPLODE_RADIUS if flag == 3 else BRUSH_RADIUS
		var push := _push(step_base + steps, flag, radius, Vector2i.ZERO)
		rd.compute_list_set_push_constant(list, push, push.size())
		rd.compute_list_dispatch(list, 1, 1, 1)
	# 3) 材质 → 颜色
	rd.compute_list_bind_compute_pipeline(list, pal_pipeline)
	rd.compute_list_bind_uniform_set(list, pal_set_a if front_is_a else pal_set_b, 0)
	var pal_push := _push(step_base, 0, 0, Vector2i.ZERO)
	rd.compute_list_set_push_constant(list, pal_push, pal_push.size())
	rd.compute_list_dispatch(list, W / 16, H / 16, 1)
	rd.compute_list_end()
	rd.submit()
	rd.sync()

	# 读回脏块标记 → 扩展一圈 → 下一帧调度列表；随后清零标记
	var fdata := rd.buffer_get_data(chunk_buf)
	chunk_flags = fdata.to_int32_array()
	active_list = _expand_flags()
	rd.buffer_update(chunk_buf, 0, zero_flags.size(), zero_flags)

	# 读回颜色纹理并显示
	var data := rd.texture_get_data(disp_tex, 0)
	if img == null:
		img = Image.create_from_data(W, H, false, Image.FORMAT_RGBA8, data)
	else:
		img.set_data(W, H, false, Image.FORMAT_RGBA8, data)
	img_tex.update(img)

	frame += 1
	step_counter += steps
	if frame % 30 == 0:
		_update_label()

	if debug_shot and frame >= debug_frames:
		print("FPS: ", Engine.get_frames_per_second())
		print("ACTIVE_CHUNKS: ", active_list.size(), "/", NCHUNKS)
		img.save_png("user://shot.png")
		var sdata := rd.texture_get_data(tex_a if front_is_a else tex_b, 0)
		var floats := sdata.to_float32_array()
		var counts := {}
		for i in range(0, floats.size(), 4):
			var m: int = int(floats[i])
			counts[m] = counts.get(m, 0) + 1
		print("CENSUS: ", counts)
		var chars := " #.~o*fSl"
		var preview := ""
		for y in range(0, H, 16):
			for x in range(0, W, 16):
				var m: int = int(floats[(y * W + x) * 4])
				preview += chars[m] if m < chars.length() else "?"
			preview += "
"
		print(preview)
		print("DEBUG_SHOT_SAVED: ", ProjectSettings.globalize_path("user://shot.png"))
		get_tree().quit()


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventMouseButton:
		if event.button_index == MOUSE_BUTTON_LEFT:
			mouse_left = event.pressed
		elif event.button_index == MOUSE_BUTTON_RIGHT:
			mouse_right = event.pressed
	elif event is InputEventKey and event.pressed and not event.echo:
		match event.keycode:
			KEY_1:
				brush_mat = SAND
			KEY_2:
				brush_mat = WATER
			KEY_3:
				brush_mat = OIL
			KEY_4:
				brush_mat = FIRE
			KEY_5:
				brush_mat = SMOKE
			KEY_6:
				brush_mat = STONE
			KEY_7:
				brush_mat = WALL
			KEY_8:
				brush_mat = LAVA
			KEY_0:
				brush_mat = EMPTY
			KEY_E:
				explode_pending = true
			KEY_R:
				_reset_world()
			_:
				return
		_update_label()


func _update_label() -> void:
	label.text = "1沙 2水 3油 4火 5烟 6石 7墙 8岩 | E爆炸 0/右键擦除 R重置 | 当前:%s | 活跃块:%d/%d | FPS:%d" % [BRUSH_NAMES[brush_mat], active_list.size(), NCHUNKS, Engine.get_frames_per_second()]
