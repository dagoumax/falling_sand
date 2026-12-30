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
	a[i + 2] = M.HP if id in [M.STONE, M.WOOD, M.CHARCOAL, M.METAL, M.BEAM, M.ICE, M.POWER] else 0
	a[i + 3] = {M.EMPTY: 0, M.FIRE: 650, M.LAVA: 1120, M.ICE: -90, M.MOLTEN: 930, M.STEAM: 134}.get(id, 20)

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
	column([M.LAVA, M.WATER, 0], [M.STONE, M.STEAM, 0])
	column([M.SAND, 0, 0], [0, M.SAND, 0])
	column([M.WATER, 0, 0], [0, M.WATER, 0])
	var a := empty()
	put(a, P, M.FIRE, 100)
	put(a, P + Vector2i.RIGHT, M.WATER)
	sim.reset(a.to_byte_array())
	sim.advance(1)
	var products := World.counts(sim.snapshot())
	check(products[M.STEAM] == 1 and products[M.SMOKE] == 1, "water boils and fire goes out exactly once")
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
	check(World.counts(b)[M.SMOKE] == 1 and World.counts(b)[M.STEAM] == 1, "reaction output count")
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

func blast_materials() -> void:
	var a := empty()
	var center := (P.y * SIZE + P.x) * 4
	var wood := P + Vector2i(-6, 0)
	var ice := P + Vector2i(6, 0)
	var metal := P + Vector2i(0, 6)
	var beam := P + Vector2i(0, -6)
	put(a, wood, M.WOOD)
	a[center - 6*4 + 2] = 58.0
	put(a, ice, M.ICE)
	put(a, metal, M.METAL)
	put(a, beam, M.BEAM, 255)
	sim.reset(a.to_byte_array())
	sim.advance(1, World.EXPLODE, P)
	var b := sim.snapshot()
	check(b[center+2] > 100.0, "blast creates pressure at source")
	check(at(b, ice) == M.WATER, "blast melts ice")
	var w := center - 6*4
	check(at(b, wood) == M.WOOD and b[w+1] > 0 and b[w+2] == 58.0, "blast ignites without repairing wood")
	var m := center + 6*SIZE*4
	check(at(b, metal) == M.METAL and b[m+2] > 0 and b[m+2] < M.HP and b[m+3] > 100, "blast heats and dents metal")
	check(at(b, beam) == M.SAND, "blast breaks weaker beam at same distance")
	sim.advance(1)
	check(sim.snapshot()[center+2] < b[center+2], "blast pressure disperses")
	# 将高压烟雾抛到普通空气中，确保压力不被携带到远端。
	a = empty()
	var smoke := P + Vector2i(26, 0)
	put(a, smoke, M.SMOKE, 100)
	a[center + 26*4 + 2] = 100.0
	sim.reset(a.to_byte_array())
	sim.advance(1, World.EXPLODE, P)
	b = sim.snapshot()
	var ejected := false
	for i in range(0, b.size(), 4):
		if int(b[i]) == M.SMOKE:
			ejected = b[i+2] == 0 and (i / 4) % SIZE > P.x + World.BLAST_RADIUS
	check(ejected and b[center+26*4+2] > 10, "gas ejection leaves pressure behind")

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

func advance_steps(n: int) -> void:
	while n > 0:
		var batch := mini(n, World.MAX_STEPS)
		sim.advance(batch)
		n -= batch

func thermal() -> void:
	var a := empty()
	var idx := (P.y * SIZE + P.x) * 4
	put(a, P, M.METAL)
	put(a, P + Vector2i.RIGHT, M.METAL)
	a[idx + 3] = 420
	sim.reset(a.to_byte_array())
	sim.advance(1)
	var b := sim.snapshot()
	check(b[idx+3] < 420 and b[idx+7] > 50, "heat conducted through metal across tile seam")
	a = empty()
	put(a, P, M.ICE)
	put(a, P + Vector2i.RIGHT, M.WATER)
	for x in [0, 1, 2]:
		put(a, P + Vector2i(x, 1), M.WALL)
	put(a, P + Vector2i(2, 0), M.WALL)
	sim.reset(a.to_byte_array())
	advance_steps(4)
	check(at(sim.snapshot(), P + Vector2i.RIGHT) == M.ICE, "ice freezes adjacent trapped water")
	sim.advance(1, World.PAINT, P, M.HEAT)
	sim.advance(1)
	check(at(sim.snapshot(), P) == M.WATER, "thaw with heat brush")
	sim.advance(1, World.PAINT, P, M.CHILL)
	sim.advance(1)
	var frozen := World.counts(sim.snapshot())
	check(frozen[M.ICE] == 2 and frozen[M.WATER] == 0, "cold brush freezes both moving cells")
	a = empty()
	put(a, P, M.WATER)
	a[idx+3] = 130
	sim.reset(a.to_byte_array())
	sim.advance(1)
	check(at(sim.snapshot(), P) == M.STEAM, "boil water")
	advance_steps(238)
	check(World.counts(sim.snapshot())[M.WATER] == 1, "condense steam without loss")
	a = empty()
	put(a, P, M.METAL)
	a[idx+3] = 750
	sim.reset(a.to_byte_array())
	sim.advance(1)
	check(at(sim.snapshot(), P) == M.MOLTEN, "metal liquefies")
	advance_steps(168)
	check(World.counts(sim.snapshot())[M.METAL] == 1, "molten metal solidifies")
	column([M.MOLTEN, M.WATER, 0], [M.METAL, M.STEAM, 0])
	a = empty()
	put(a, P, M.WATER)
	a[idx+3] = 74
	sim.reset(a.to_byte_array())
	sim.advance(1)
	check(sim.snapshot()[idx+SIZE*4+3] > 73, "falling water transports heat")

func chemistry() -> void:
	var a := empty()
	put(a, P, M.WOOD)
	put(a, P + Vector2i.LEFT, M.FIRE, 100)
	put(a, P + Vector2i.RIGHT, M.WOOD)
	sim.reset(a.to_byte_array())
	sim.advance(3)
	var idx := (P.y * SIZE + P.x) * 4
	check(sim.snapshot()[idx+5] > 0, "fire spreads between logs")
	advance_steps(220)
	check(World.counts(sim.snapshot())[M.CHARCOAL] == 2, "burning logs carbonize")
	a = empty()
	put(a, P, M.ACID, 230)
	put(a, P + Vector2i.DOWN, M.STONE)
	put(a, P + Vector2i.LEFT, M.WALL)
	put(a, P + Vector2i.RIGHT, M.WALL)
	sim.reset(a.to_byte_array())
	advance_steps(10)
	var b := sim.snapshot()
	check(b[idx+1] < 230 and b[idx+SIZE*4+2] < M.HP, "acid and wall durability")
	advance_steps(42)
	var n := World.counts(sim.snapshot())
	check(n[M.STONE] == 0 and n[M.WALL] == 2 and n[M.ACID] == 1, "acid opens rock, not fixed wall")
	put(a, P, M.ACID, 7)
	put(a, P + Vector2i.LEFT, M.WATER)
	sim.reset(a.to_byte_array())
	sim.advance(1)
	check(at(sim.snapshot(), P) == M.WATER, "spent acid becomes water")

func circuits() -> void:
	var a := empty()
	put(a, P + Vector2i(-8, 0), M.POWER, 255)
	for dx in range(-7, 1):
		put(a, P + Vector2i(dx, 0), M.METAL)
	put(a, P + Vector2i.RIGHT, M.WATER)
	put(a, P + Vector2i(2, 0), M.WALL)
	put(a, P + Vector2i(1, 1), M.WALL)
	sim.reset(a.to_byte_array())
	advance_steps(12)
	var idx := (P.y * SIZE + P.x) * 4
	var b := sim.snapshot()
	check(b[idx+1] > 200 and b[idx+5] > 200, "charge reaches water through metal")
	check(b[idx+9] == 0, "fixed wall insulates")
	put(b, P + Vector2i(-8,0), M.EMPTY)
	sim.reset(b.to_byte_array())
	advance_steps(258)
	check(sim.snapshot()[idx+1] == 0, "charge dissipates after disconnect")
	a = empty()
	put(a, P, M.POWER, 255)
	put(a, P + Vector2i.RIGHT, M.OIL)
	sim.reset(a.to_byte_array())
	sim.advance(1)
	check(at(sim.snapshot(), P + Vector2i.RIGHT) == M.FIRE, "power ignites oil")

func mechanics() -> void:
	var a := empty()
	var idx := (P.y * SIZE + P.x) * 4
	put(a, P, M.STEAM, 230)
	sim.reset(a.to_byte_array())
	advance_steps(40)
	var vented := sim.snapshot()[idx+2]
	for direction in [Vector2i.UP, Vector2i.DOWN, Vector2i.LEFT, Vector2i.RIGHT]:
		put(a, P + direction, M.WALL)
	sim.reset(a.to_byte_array())
	advance_steps(40)
	var b := sim.snapshot()
	check(b[idx+2] > 35 and b[idx+2] > vented + 30, "confined steam builds pressure")
	put(b, P + Vector2i.UP, M.EMPTY)
	sim.reset(b.to_byte_array())
	advance_steps(12)
	check(sim.snapshot()[idx+2] < 15, "opening releases pressure")
	put(a, P + Vector2i.LEFT, M.STONE)
	a[idx-1] = 124.0
	sim.reset(a.to_byte_array())
	advance_steps(62)
	var remaining := sim.snapshot()[idx-2]
	check(remaining > 0 and remaining < M.HP, "pressure gradually damages stone")
	advance_steps(16)
	check(World.counts(sim.snapshot())[M.STONE] == 0, "pressure ruptures weak enclosure")
	check(sim.snapshot()[idx+2] < 30.0, "steam vents through the broken seal")
	a = empty()
	put(a, P + Vector2i.LEFT, M.STONE)
	for i in 40:
		put(a, P + Vector2i(i, 0), M.BEAM, 255)
	sim.reset(a.to_byte_array())
	advance_steps(260)
	b = sim.snapshot()
	check(World.counts(b)[M.BEAM] == 40, "anchored bridge stays intact")
	sim.advance(1, World.ERASE, P - Vector2i(17, 0))
	advance_steps(264)
	var n := World.counts(sim.snapshot())
	check(n[M.BEAM] == 0 and n[M.SAND] == 40, "remove anchor to collapse bridge")
	for mat in M.EXTRA:
		if mat >= M.COUNT:
			continue
		sim.reset(empty().to_byte_array())
		sim.advance(1, World.PAINT, P, mat)
		check(at(sim.snapshot(), P) == mat, "brush %s" % M.NAMES[mat])

func workshop(demo: World) -> void:
	var data := preload("res://lab.gd").new().build()
	var baseline := PackedFloat32Array()
	for batch in [1, 8]:
		demo.reset(data)
		for i in range(256 / batch):
			demo.advance(batch)
			if (i + 1) * batch == 128:
				var mid := demo.snapshot()
				check(mid[(850*1024+188)*4+2] > 0.5, "workshop steam escapes the chamber")
		var b := demo.snapshot()
		print("LAB batch=", batch, " counts=", World.counts(b), " hash=", hash(b))
		if batch == 1:
			baseline = b
		else:
			check(b == baseline, "workshop state equality with different batching")
	# 验证电路、酸液、热传导和支点同时处于工作状态。
	check(baseline[(370*1024+760)*4+1] > 0, "live water in workshop")
	check(baseline[(382*1024+190)*4] != M.STONE, "acid opens workshop plug")
	check(int(baseline[(640*1024+500)*4]) == M.BEAM, "workshop bridge intact")
	check(int(baseline[(862*1024+188)*4]) != M.STONE, "steam breaks the workshop seal")
	check(World.counts(baseline)[M.ICE] > 73 * 104, "workshop ice grows")
	demo.advance(1, World.EXPLODE, Vector2i(327, 645))
	demo.advance(1, World.EXPLODE, Vector2i(696, 645))
	for i in 36:
		demo.advance(8)
	check(World.counts(demo.snapshot())[M.BEAM] == 0, "workshop bridge falls after both cuts")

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
	blast_materials()
	visuals()
	thermal()
	chemistry()
	circuits()
	mechanics()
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
	workshop(demo)
	demo.reset(seed_data)
	check(demo.snapshot() == seed_data.to_float32_array(), "reset")
	print("GPU checks: ", checks, " failures: ", failures.size())
	return failures
