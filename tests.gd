extends RefCounted
## 由 --self-test 在渲染线程调用。仅测试/截图允许同步读回。
const M = preload("res://materials.gd")
const World = preload("res://gpu_world.gd")
const SIZE = 128
const P = Vector2i(63, 63) # 跨越四个区块的交界

var failures: Array[String] = []
var checks := 0
var sim: World

func check(condition: bool, title: String) -> void:
	checks += 1
	if not condition:
		failures.append(title)

func empty() -> PackedFloat32Array:
	var a := PackedFloat32Array()
	a.resize(SIZE * SIZE * 4)
	return a

func put(a: PackedFloat32Array, p: Vector2i, id: int, life := 0) -> void:
	var i := (p.y * SIZE + p.x) * 4
	a[i] = id
	a[i + 1] = life
	a[i + 2] = M.HP if id == M.STONE else 0

func at(a: PackedFloat32Array, p: Vector2i) -> int:
	return int(a[(p.y * SIZE + p.x) * 4])

func column(before: Array, expected: Array) -> void:
	var a := empty()
	for j in before.size():
		put(a, P + Vector2i.DOWN * j, before[j])
	sim.reset(a.to_byte_array())
	sim.advance(1)
	var b := sim.snapshot()
	var got := []
	for j in expected.size():
		got.append(at(b, P + Vector2i.DOWN * j))
	check(got == expected, "column %s -> %s (expected %s)" % [before, got, expected])
	check(World.counts(b)[M.EMPTY] == SIZE * SIZE - expected.size() + expected.count(0), "extra particles %s" % [before])

func rules() -> void:
	column([M.SAND, M.WATER, 0], [M.WATER, M.SAND, 0])
	column([M.SAND, M.OIL, 0], [M.OIL, M.SAND, 0])
	column([M.WATER, M.OIL, 0], [M.OIL, M.WATER, 0])
	# 沙水完成上方互换，未参与交换的油可以独立下落。
	column([M.SAND, M.WATER, M.OIL, 0], [M.WATER, M.SAND, 0, M.OIL])
	column([M.LAVA, M.OIL, 0], [M.LAVA, M.FIRE, 0])
	column([M.LAVA, M.WATER, 0], [M.STONE, M.SMOKE, 0])
	column([M.SAND, 0, 0], [0, M.SAND, 0])
	column([M.WATER, 0, 0], [0, M.WATER, 0])
	var a := empty()
	put(a, P, M.FIRE, 100)
	put(a, P + Vector2i.RIGHT, M.WATER)
	sim.reset(a.to_byte_array())
	sim.advance(1)
	check(World.counts(sim.snapshot())[M.SMOKE] == 2, "fire + water duplicated smoke")
	a = empty()
	for dx in [-1, 1]:
		put(a, P + Vector2i(dx, -1), M.SAND)
		put(a, P + Vector2i(dx, 0), M.WALL)
		put(a, P + Vector2i(2 * dx, 0), M.WALL)
	sim.reset(a.to_byte_array())
	sim.advance(1)
	var b := sim.snapshot()
	check(at(b, P) == M.SAND and World.counts(b)[M.SAND] == 2, "two sand grains compete for one cell")
	sim.reset(empty().to_byte_array())
	sim.advance(1, World.PAINT, P, M.SMOKE)
	b = sim.snapshot()
	check(b[(P.y * SIZE + P.x) * 4 + 1] > 1, "smoke lifetime")
	var n := World.counts(b)[M.SMOKE]
	sim.advance(1)
	check(n > 0 and World.counts(sim.snapshot())[M.SMOKE] == n, "smoke survived first step")
	sim.advance(1, World.ERASE, P, M.EMPTY)
	check(at(sim.snapshot(), P) == M.EMPTY, "eraser")

func reactions() -> void:
	# 正下方液体正在反应时，沙不能把它复制到自己所在的旧格。
	var a := empty()
	put(a, P, M.SAND)
	put(a, P + Vector2i.DOWN, M.WATER)
	put(a, P + Vector2i(1, 1), M.FIRE, 120)
	sim.reset(a.to_byte_array())
	sim.advance(1)
	var b := sim.snapshot()
	check(at(b, P) == M.SAND and World.counts(b)[M.WATER] == 0, "reaction blocks swap")
	check(World.counts(b)[M.SMOKE] == 2, "reaction output count")
	# 最后一单位寿命只能产生一份烟，烟耗尽后消失。
	a = empty()
	put(a, P, M.FIRE, 1)
	put(a, P + Vector2i(20, 0), M.SMOKE, 1)
	sim.reset(a.to_byte_array())
	sim.advance(1)
	var n := World.counts(sim.snapshot())
	check(n[M.SMOKE] == 1 and n[M.FIRE] == 0, "gas expiry")
	# 同一空位上方是沙，下方是烟。烟失去该目标后留在原地并老化。
	a = empty()
	put(a, P + Vector2i.UP, M.SAND)
	put(a, P + Vector2i.DOWN, M.SMOKE, 50)
	sim.reset(a.to_byte_array())
	sim.advance(1)
	b = sim.snapshot()
	check(at(b, P) == M.SAND and at(b, P + Vector2i.DOWN) == M.SMOKE, "gas destination conflict")
	check(b[((P.y + 1) * SIZE + P.x) * 4 + 1] == 49, "gas ages when blocked")

func interfaces() -> void:
	# 两侧都没有空间流动，仍能从并排的两列分层。
	for direction in [-1, 1]:
		var a := empty()
		for y in 2:
			for dx in [-1, 0, 1, 2]:
				var id := M.WALL
				if dx == 0:
					id = M.WATER
				if dx == 1:
					id = M.OIL
				put(a, P + Vector2i(dx * direction, y), id)
		for dx in [0, 1]:
			put(a, P + Vector2i(dx * direction, 2), M.WALL)
		sim.reset(a.to_byte_array())
		for i in 3:
			sim.advance(1)
		var b := sim.snapshot()
		check(World.counts(b) == World.counts(a), "water/oil interface conservation")
		for dx in [0, 1]:
			check(at(b, P + Vector2i(dx * direction, 0)) == M.OIL and at(b, P + Vector2i(dx * direction, 1)) == M.WATER, "oil floats on water")

func sleeping() -> void:
	sim.reset(empty().to_byte_array())
	sim.advance(4)
	sim.advance(1, World.PAINT, P, M.STONE)
	var painted := sim.snapshot()
	check(World.counts(painted)[M.STONE] > 0, "paint on sleeping tiles")
	for i in 4:
		sim.advance(1)
		check(sim.snapshot() == painted, "sleeping buffer parity")
	sim.advance(1, World.ERASE, P)
	sim.advance(1, World.PAINT, P, M.WATER)
	var n := World.counts(sim.snapshot())[M.WATER]
	sim.advance(8)
	var b := sim.snapshot()
	check(n > 0 and World.counts(b)[M.WATER] == n and at(b, P + Vector2i(0, 22)) == M.WATER, "wake and fall across tiles")

func conservation() -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 4731
	var a := empty()
	for y in SIZE:
		for x in SIZE:
			var id: int = [0, 0, 0, M.WALL, M.SAND, M.WATER, M.OIL][rng.randi_range(0, 6)]
			put(a, Vector2i(x, y), id)
	var initial := World.counts(a)
	var baseline := PackedFloat32Array()
	for batch in [1, 4, 8]:
		sim.reset(a.to_byte_array())
		for i in range(64 / batch):
			sim.advance(batch)
		var end_state := sim.snapshot()
		check(World.counts(end_state) == initial, "mixed material counts, batch %d" % batch)
		if batch == 1:
			baseline = end_state
		else:
			check(end_state == baseline, "mixed material determinism, batch %d" % batch)

func explosions() -> void:
	var a := empty()
	for y in SIZE:
		for x in SIZE:
			var p := Vector2i(x, y)
			if p.distance_to(P) >= 21 and p.distance_to(P) <= 34:
				put(a, p, M.SAND)
	put(a, P, M.STONE)
	put(a, P + Vector2i(1, 0), M.WALL)
	put(a, P + Vector2i(17, 0), M.STONE)
	var baseline := PackedFloat32Array()
	for repeat in 3:
		sim.reset(a.to_byte_array())
		sim.advance(1, World.EXPLODE, P)
		var b := sim.snapshot()
		var counts := World.counts(b)
		check(counts[M.SAND] == World.counts(a)[M.SAND] + 1, "explosion conservation")
		check(at(b, P) == M.SAND and counts[M.WALL] == 1, "rock and wall")
		var hp := b[(P.y * SIZE + P.x + 17) * 4 + 2]
		check(hp > 0 and hp < M.HP, "partial rock damage")
		if repeat == 0:
			baseline = b
		else:
			check(b == baseline, "repeat explosion")
	var outside := 0
	for y in SIZE:
		for x in SIZE:
			if Vector2i(x, y).distance_to(P) > 36 and at(baseline, Vector2i(x, y)) == M.SAND:
				outside += 1
	check(outside > 0, "ejected sand")
	sim.advance(1, World.EXPLODE, Vector2i.ZERO)
	check(World.counts(sim.snapshot())[M.WALL] == 1, "edge explosion")
	sim.reset(a.to_byte_array())
	for i in 8:
		sim.advance(4, World.EXPLODE, P)
	var after := World.counts(sim.snapshot())
	check(after[M.WALL] == 1 and after[M.STONE] == 0, "consecutive blasts preserve walls and break rock")

# 在真实 GPU 上检查显示结果，不依赖特定显卡的精确像素舍入。
func _draw(a: PackedFloat32Array) -> Image:
	sim.reset(a.to_byte_array())
	sim.advance(1)
	return sim.screenshot()

func visuals() -> void:
	var a := empty()
	var bg := _draw(a)
	check(bg.get_size() == Vector2i(SIZE, SIZE), "native display resolution")
	check(bg.get_pixel(60, 64).a == 1.0, "opaque output")
	# 一格厚的水平顶板应遮住下方天光。
	for x in SIZE:
		put(a, Vector2i(x, 30), M.WALL)
	var shade := _draw(a)
	check(shade.get_pixel(63, 72).b < bg.get_pixel(63, 72).b * 0.65, "thin ceiling shades the cave")
	a = empty()
	for m in [M.LAVA, M.FIRE]:
		put(a, Vector2i(44, 63), m, 160 if m == M.FIRE else 0)
		var lit := _draw(a)
		var near_heat := lit.get_pixel(56, 63).r - bg.get_pixel(56, 63).r
		var far_heat := lit.get_pixel(110, 63).r - bg.get_pixel(110, 63).r
		check(near_heat > 0.15 and near_heat > far_heat + 0.1, "falloff of material %d" % m)
	for y in SIZE:
		put(a, Vector2i(64, y), M.STONE)
	var blocked := _draw(a)
	check(blocked.get_pixel(74, 63).r <= bg.get_pixel(74, 63).r + 0.012, "thin wall blocks warm light")
	a = empty()
	for x in SIZE:
		for y in range(75, SIZE):
			put(a, Vector2i(x, y), M.WATER)
	var before := _draw(a)
	var cells := sim.snapshot()
	for i in 5:
		sim.advance(8)
	var after := sim.screenshot()
	check(sim.snapshot() == cells, "animated water leaves physics unchanged")
	check(before.get_region(Rect2i(8, 75, 96, 30)).get_data() != after.get_region(Rect2i(8, 75, 96, 30)).get_data(), "water ripple animation")
	check(after.get_pixel(48, 75).g > after.get_pixel(48, 120).g, "water surface highlights")
	a = empty()
	put(a, P, M.SMOKE, 150)
	var dense := _draw(a)
	put(a, P, M.SMOKE, 3)
	var fading := _draw(a)
	check(dense.get_pixel(63, 62).r > fading.get_pixel(63, 62).r, "smoke fades with life")
	sim.advance(2)
	check(sim.screenshot().get_data() == bg.get_data(), "no smoke after expiry")
	a = empty()
	sim.reset(a.to_byte_array())
	sim.advance(1, World.EXPLODE, P)
	var flash := sim.screenshot()
	check(flash.get_pixelv(P).r > 0.9, "blast flash")
	sim.advance(8)
	sim.advance(8)
	var shock := sim.screenshot()
	var bright := 0
	for y in SIZE:
		for x in SIZE:
			if shock.get_pixel(x, y).r > 0.7:
				bright += 1
	check(bright > 25, "visible spark trails")
	check(shock.get_data() != flash.get_data(), "expanding shockwave")
	for i in range(World.BURST_TICKS / 8):
		sim.advance(8)
	check(sim.screenshot().get_data() == bg.get_data(), "effect expires")
	for i in range(World.MAX_BURSTS + 3):
		sim.advance(1, World.EXPLODE, Vector2i(i * 12, 0))
	check(sim.bursts.size() == World.MAX_BURSTS, "effect pool is bounded")
	check(_draw(a).get_data() == bg.get_data(), "reset removes all effects")
	var enhanced_cells := PackedFloat32Array()
	for enabled in [true, false]:
		sim.enhanced = enabled
		sim.reset(a.to_byte_array())
		sim.advance(1, World.PAINT, P, M.SAND)
		sim.advance(4, World.PAINT, Vector2i(66, 83), M.WATER)
		sim.advance(8, World.EXPLODE, P)
		if enabled:
			enhanced_cells = sim.snapshot()
		else:
			check(sim.snapshot() == enhanced_cells, "identical state with effects disabled")
			check(sim.screenshot().get_pixel(0, 0).is_equal_approx(Color8(15, 15, 23)), "classic background")
	sim.enhanced = true

func run(device: RenderingDevice, shaders: Dictionary, demo: World, seed_data: PackedByteArray) -> Array[String]:
	sim = World.new()
	if not sim.setup(device, shaders, SIZE, empty().to_byte_array()):
		sim.release()
		return ["test device setup"]
	rules()
	reactions()
	interfaces()
	sleeping()
	conservation()
	explosions()
	visuals()
	sim.release()
	var baseline := PackedFloat32Array()
	var initial := World.counts(seed_data.to_float32_array())
	for batch in [1, 4, 8]:
		demo.reset(seed_data)
		for j in range(240 / batch):
			demo.advance(batch)
		var b := demo.snapshot()
		var counts := World.counts(b)
		print("DEMO batch=", batch, " counts=", counts, " hash=", hash(b))
		for id in [M.SAND, M.STONE, M.WATER, M.WALL, M.LAVA]:
			check(counts[id] == initial[id], "demo material %d batch %d" % [id, batch])
		check(counts[M.FIRE] + counts[M.SMOKE] + counts[M.OIL] <= initial[M.FIRE] + initial[M.OIL], "combustion")
		if batch == 1:
			baseline = b
		else:
			check(b == baseline, "demo full-state equality, batch %d" % batch)
	demo.reset(seed_data)
	check(demo.snapshot() == seed_data.to_float32_array(), "reset")
	print("GPU checks: ", checks, " failures: ", failures.size())
	return failures
