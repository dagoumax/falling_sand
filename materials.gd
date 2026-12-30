extends RefCounted
## ID 只在此定义。GPU 通过 push constants 接收同一套编号和寿命参数。
enum { EMPTY, WALL, SAND, WATER, OIL, FIRE, SMOKE, STONE, LAVA, COUNT }
const NAMES := ["擦除", "墙", "沙", "水", "油", "火", "烟", "石", "岩浆"]
const KEYS := [EMPTY, SAND, WATER, OIL, FIRE, SMOKE, STONE, WALL, LAVA]
const HP := 100
const SMOKE_LIFE := 150
const FIRE_LIFE := 120
# 非零表项的低 8 位是产物，随后 8 位是寿命，高 16 位为概率（零表示必定触发）。
const RULES := [
	[SAND, LAVA, LAVA, 0, 256],
	[WATER, FIRE, SMOKE, SMOKE_LIFE, 0],
	[WATER, LAVA, SMOKE, SMOKE_LIFE, 0],
	[OIL, FIRE, FIRE, 140, 0],
	[OIL, LAVA, FIRE, 140, 0],
	[FIRE, WATER, SMOKE, SMOKE_LIFE, 0],
	[LAVA, WATER, STONE, 0, 0],
]

static func table() -> PackedByteArray:
	var rules := PackedInt32Array()
	rules.resize(COUNT * COUNT)
	for row in RULES:
		rules[row[0] * COUNT + row[1]] = row[2] | (row[3] << 8) | (row[4] << 16)
	return rules.to_byte_array()

static func parameters() -> PackedInt32Array:
	# 与 common.glslinc 里的 Params 顺序一致。
	return PackedInt32Array([EMPTY, WALL, SAND, WATER, OIL, FIRE, SMOKE, STONE, LAVA, COUNT, HP, SMOKE_LIFE, FIRE_LIFE, 0, 0, 0])
