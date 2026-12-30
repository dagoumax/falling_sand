extends RefCounted
## ID 只在此定义。GPU 通过 push constants 接收同一套编号和寿命参数。
enum { EMPTY, WALL, SAND, WATER, OIL, FIRE, SMOKE, STONE, LAVA,
	ICE, WOOD, CHARCOAL, METAL, MOLTEN, ACID, POWER, STEAM, BEAM, COUNT }
const HEAT := COUNT
const CHILL := COUNT + 1
const EXTRA := [ICE, WOOD, CHARCOAL, METAL, MOLTEN, ACID, POWER, STEAM, BEAM, HEAT, CHILL]
const HOTKEYS := [KEY_I, KEY_W, KEY_C, KEY_M, KEY_L, KEY_A, KEY_P, KEY_T, KEY_B, KEY_F, KEY_G]
const NAMES := ["擦除", "墙", "沙", "水", "油", "火", "烟", "石", "岩浆",
	"冰", "木材", "木炭", "金属", "熔铁", "酸液", "电源", "蒸汽", "承重块", "加热", "冷却"]
const KEYS := [EMPTY, SAND, WATER, OIL, FIRE, SMOKE, STONE, WALL, LAVA]
const HP := 100
const SMOKE_LIFE := 150
const FIRE_LIFE := 120
# 非零表项的低 8 位是产物，随后 8 位是寿命，高 16 位为概率（零表示必定触发）。
const RULES := [
	[SAND, LAVA, LAVA, 0, 256],
	[WATER, FIRE, STEAM, 230, 0],
	[WATER, LAVA, STEAM, 230, 0],
	[OIL, FIRE, FIRE, 140, 0],
	[OIL, LAVA, FIRE, 140, 0],
	[FIRE, WATER, SMOKE, SMOKE_LIFE, 0],
	[LAVA, WATER, STONE, 0, 0],
	[WATER, MOLTEN, STEAM, 230, 0],
	[MOLTEN, WATER, METAL, 0, 0],
	[OIL, MOLTEN, FIRE, 180, 0],
	[ICE, LAVA, WATER, 0, 0],
	[ICE, FIRE, WATER, 0, 0],
	[ICE, MOLTEN, WATER, 0, 0],
	[OIL, POWER, FIRE, 160, 0],
]

static func table() -> PackedByteArray:
	var rules := PackedInt32Array()
	rules.resize(COUNT * COUNT)
	for row in RULES:
		rules[row[0] * COUNT + row[1]] = row[2] | (row[3] << 8) | (row[4] << 16)
	return rules.to_byte_array()

static func parameters() -> PackedInt32Array:
	# 与 common.glslinc 里的 Params 顺序一致。
	return PackedInt32Array([EMPTY, WALL, SAND, WATER, OIL, FIRE, SMOKE, STONE, LAVA, COUNT, HP, SMOKE_LIFE, FIRE_LIFE,
		ICE, WOOD, CHARCOAL, METAL, MOLTEN, ACID, POWER, STEAM, BEAM, HEAT, CHILL])
