extends Node2D
## 主线程负责输入与时间，GPUWorld 在渲染线程运行。
const M = preload("res://materials.gd")
const Hud = preload("res://hud.gd")
const World = preload("res://gpu_world.gd")
const Showcase = preload("res://showcase.gd")
const Lab = preload("res://lab.gd")
const Tests = preload("res://tests.gd")
const W := 1024
const H := W
const STEP_TIME := 1.0 / 240.0

var world := World.new()
var surface := Texture2DRD.new()
var seed_data: PackedByteArray
var brush := M.SAND
var enhanced := not OS.get_cmdline_user_args().has("--classic")
var probe_text := "移动鼠标查看物性"
var pending_explosion := false
var elapsed := 0.0
var step_count := 0
var active_count := 256
var update_count := 0
var last_stats := 0
var last_step := 0
var steps_per_second := 0
var args := OS.get_cmdline_user_args()
var shot_step := -1
var lab := args.has("--lab") and not args.has("--self-test")
var showcase := args.has("--showcase") and not lab and not args.has("--self-test")
var replay := false
@onready var sprite: Sprite2D = $Sprite2D
@onready var label: Hud = $Label

func _ready() -> void:
	set_process(false)
	var index := args.find("--debug-shot")
	if index != -1 and index + 1 < args.size():
		shot_step = maxi(1, int(args[index + 1]))
	replay = shot_step > 0 or args.has("--debug-explode") or args.has("--debug-pour") or args.has("--debug-sand")
	if DisplayServer.get_name() == "headless" or not RenderingServer.get_rendering_device():
		_fail("需要支持计算着色器的 GPU，请使用 Vulkan / Forward+ 并关闭 headless。")
		return
	var shaders := World.load_shaders()
	if shaders.is_empty():
		_fail("计算着色器加载失败，请重新导入项目。")
		return
	seed_data = _build_scene()
	sprite.position = Vector2(W / 2, H / 2)
	sprite.texture = surface
	RenderingServer.call_on_render_thread(_initialize_gpu.bind(shaders, args.has("--self-test")))

func _initialize_gpu(shaders: Dictionary, testing: bool) -> void:
	var rd := RenderingServer.get_rendering_device()
	if not world.setup(rd, shaders, W, seed_data):
		_fail.call_deferred("GPU 初始化失败。")
		return
	if testing:
		var failures := Tests.new().run(rd, shaders, world, seed_data)
		_finish_tests.call_deferred(failures)
		return
	surface.texture_rd_rid = world.display
	_start.call_deferred()

func _finish_tests(failures: Array[String]) -> void:
	for message in failures:
		printerr("FAIL ", message)
	print("GPU TESTS PASSED" if failures.is_empty() else "GPU TESTS FAILED")
	get_tree().quit(0 if failures.is_empty() else 1)

func _fail(message: String) -> void:
	push_error(message)
	label.text = message
	if args.has("--self-test") or replay:
		get_tree().quit(1)

func _start() -> void:
	last_stats = Time.get_ticks_msec()
	set_process(true)
	_update_label()

func _process(delta: float) -> void:
	elapsed = minf(elapsed, World.MAX_STEPS * STEP_TIME) + delta
	var steps := 1 if replay else mini(int(elapsed / STEP_TIME), World.MAX_STEPS)
	if steps == 0:
		return
	elapsed = 0.0 if replay else elapsed - steps * STEP_TIME
	var p := Vector2i(get_global_mouse_position().floor())
	var action := World.NONE
	var selected := brush
	if Rect2i(0, 0, W, H).has_point(p) and not replay and label.button_at(label.get_local_mouse_position()) < 0:
		if pending_explosion:
			action = World.EXPLODE
		elif Input.is_mouse_button_pressed(MOUSE_BUTTON_RIGHT):
			action = World.ERASE
		elif Input.is_mouse_button_pressed(MOUSE_BUTTON_LEFT):
			action = World.PAINT
	pending_explosion = false
	# 使用本次更新的临时输入，回放结束时没有残留的鼠标按压。
	if replay:
		if step_count == 40 and args.has("--debug-explode"):
			action = World.EXPLODE
			p = Vector2i(333, 646) if lab else Vector2i(477, 684) if showcase else Vector2i(446, H - 60)
		elif step_count >= 30 and step_count <= 45 and (args.has("--debug-pour") or args.has("--debug-sand")):
			action = World.PAINT
			p = Vector2i(130, 395) if showcase else Vector2i(96, H - 100)
			selected = M.SAND if args.has("--debug-sand") else M.WATER
	step_count += steps
	if replay and shot_step < 0 and step_count >= 46:
		replay = false
	update_count += 1
	var finish := shot_step > 0 and step_count >= shot_step
	RenderingServer.call_on_render_thread(_render.bind(steps, action, p, selected, update_count % 30 == 0, finish, enhanced, update_count % 8 == 0 and label.visible))
	if finish:
		set_process(false)
	var now := Time.get_ticks_msec()
	if now - last_stats >= 500:
		steps_per_second = roundi((step_count - last_step) * 1000.0 / (now - last_stats))
		last_step = step_count
		last_stats = now
		_update_label()

func _render(steps: int, action: int, p: Vector2i, selected: int, stats: bool, finish: bool, use_effects: bool, inspect_cell: bool) -> void:
	world.enhanced = use_effects
	world.advance(steps, action, p, selected)
	if finish:
		var shot := world.screenshot()
		var counts := World.counts(world.snapshot())
		_save_shot.call_deferred(shot, counts)
	else:
		if stats:
			world.request_active_count(_receive_stats)
		if inspect_cell:
			world.request_probe(p, _receive_sample)

func _receive_sample(data: PackedByteArray) -> void:
	if data.size() == 16:
		_show_reading.call_deferred(data.to_float32_array())

func _show_reading(value: PackedFloat32Array) -> void:
	var id := int(value[0])
	if id < 0 or id >= M.COUNT:
		probe_text = ""
		return
	probe_text = "空气" if id == M.EMPTY else "%s  %.0f°" % [M.NAMES[id], value[3]]
	if id in [M.EMPTY, M.STEAM, M.FIRE, M.SMOKE]:
		probe_text += "  压力 %.1f" % value[2]
	elif id == M.BEAM:
		probe_text += "  支撑 %d" % int(value[1])
	elif id in [M.METAL, M.WATER, M.POWER]:
		probe_text += "  电势 %d" % int(value[1])
	elif id == M.ACID:
		probe_text += "  酸度 %d" % int(value[1])
	elif value[2] > 0:
		probe_text += "  耐久 %d" % int(value[2])
	_update_label()

func _receive_stats(data: PackedByteArray) -> void:
	if data.size() >= 4:
		set_deferred("active_count", data.decode_u32(0))

func _save_shot(shot: Image, counts: PackedInt32Array) -> void:
	var path := "user://shot.png"
	var error := shot.save_png(path)
	print("STEP: ", step_count, " ACTIVE_CHUNKS (async): ", active_count)
	print("CENSUS: ", counts)
	if error == OK:
		print("DEBUG_SHOT_SAVED: ", ProjectSettings.globalize_path(path))
	get_tree().quit(0 if error == OK else 1)

func _unhandled_input(event: InputEvent) -> void:
	if not is_processing() or replay:
		return
	var key := -1
	if event is InputEventKey and event.pressed and not event.echo:
		key = event.keycode
	elif event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT and event.pressed:
		key = label.button_at(label.get_local_mouse_position())
	if key < 0:
		return
	if key >= KEY_0 and key <= KEY_8:
		brush = M.KEYS[key - KEY_0]
	elif key in M.HOTKEYS:
		brush = M.EXTRA[M.HOTKEYS.find(key)]
	elif key == KEY_V:
		enhanced = not enhanced
	elif key == KEY_H:
		label.visible = not label.visible
	elif key == KEY_E:
		pending_explosion = true
	elif key == KEY_R or key == KEY_TAB:
		if key == KEY_TAB:
			var next_lab := showcase
			showcase = not showcase and not lab
			lab = next_lab
			seed_data = _build_scene()
		step_count = 0
		last_step = 0
		last_stats = Time.get_ticks_msec()
		elapsed = 0.0
		pending_explosion = false
		RenderingServer.call_on_render_thread(world.reset.bind(seed_data))
	_update_label()

func _update_label() -> void:
	var scene_name := "反应工坊" if lab else "双瀑洞窟" if showcase else "沙盒场景"
	label.refresh(brush, scene_name, enhanced, probe_text, "块 %d/256    ·    %d 步/s    ·    %d FPS" % [active_count, steps_per_second, Engine.get_frames_per_second()])

func _exit_tree() -> void:
	surface.texture_rd_rid = RID()
	RenderingServer.call_on_render_thread(world.release)
	# 只在退出时等待清理命令，防止独立渲染线程尚未执行，场景引用已被释放。
	RenderingServer.force_sync()

func _build_scene() -> PackedByteArray:
	if lab:
		return Lab.new().build()
	if showcase:
		return Showcase.new().build()
	return _demo()

func _demo() -> PackedByteArray:
	var cells := PackedInt32Array()
	cells.resize(W * H)
	# 地面（底部 40 行）
	for x in range(W):
		for y in range(H - 40, H):
			cells[y * W + x] = M.WALL
	# 沙丘（启动后自动塌成 45 度坡）
	for x in range(160, 340):
		var h: int = 80 - int(abs(x - 250) * 0.55)
		for y in range(H - 40 - h, H - 40):
			cells[y * W + x] = M.SAND
	# 石头水槽 + 水（槽壁可被爆炸破坏 → 洪水演示）
	for y in range(H - 90, H - 39):
		cells[y * W + 440] = M.STONE
		cells[y * W + 640] = M.STONE
	for y in range(H - 88, H - 40):
		for x in range(448, 633):
			cells[y * W + x] = M.WATER
	# 油池 + 火苗（火点燃油，越烧越浅）
	for y in range(H - 64, H - 40):
		for x in range(680, 840):
			cells[y * W + x] = M.OIL
	for x in range(720, 800):
		cells[(H - 65) * W + x] = M.FIRE | (200 << 8)
	# 岩浆池 + 石槽（倒水 → 石壳+蒸汽；倒沙 → 熔化）
	for y in range(H - 90, H - 39):
		cells[y * W + 40] = M.STONE
		cells[y * W + 152] = M.STONE
	for y in range(H - 80, H - 40):
		for x in range(48, 145):
			cells[y * W + x] = M.LAVA
	# 打包成 float 纹理数据（R=ID, G=寿命, B=耐久, A=温度）
	var floats := PackedFloat32Array()
	floats.resize(W * H * 4)
	var i := 0
	for v in cells:
		var mid := v & 0xFF
		floats[i] = float(mid)
		floats[i + 1] = float((v >> 8) & 0xFF)
		floats[i + 2] = M.HP if mid == M.STONE else 0.0
		floats[i + 3] = 0.0 if mid == M.EMPTY else 1120.0 if mid == M.LAVA else (650.0 if mid == M.FIRE else 20.0)
		i += 4
	return floats.to_byte_array()
