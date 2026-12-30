extends RefCounted
## 反应工坊只构造起始格子。所有演示走相同的 GPU 规则，不注入额外脚本事件。
const M = preload("res://materials.gd")
const SIZE := 1024
var cells := PackedFloat32Array()

# 使用左闭右开的矩形，留出真实的流动、导电和泄压通道。
func box(x0: int, y0: int, x1: int, y1: int, mat: int, temperature := 20.0, value := 0) -> void:
	var hp := M.HP if mat in [M.WOOD, M.ICE, M.BEAM, M.STONE, M.METAL, M.POWER, M.CHARCOAL] else 0
	for y in range(y0, y1):
		for x in range(x0, x1):
			var i := 4 * (y * SIZE + x)
			cells[i] = mat
			cells[i+1] = value
			cells[i+2] = hp
			cells[i+3] = temperature

func basin(x: int, y: int, w: int, h: int, thickness := 10) -> void:
	box(x, y, x + thickness, y + h, M.WALL)
	box(x + w - thickness, y, x + w, y + h, M.WALL)
	box(x, y + h - thickness, x + w, y + h, M.WALL)

func build() -> PackedByteArray:
	cells.resize(4 * SIZE * SIZE)
	box(0, 993, SIZE, SIZE, M.WALL)
	# 左上：酸液池下方有一层可被蚀穿的石塞，流出的酸会破坏木栅。
	basin(85, 276, 224, 115)
	box(95, 313, 299, 381, M.ACID, 20.0, 230)
	box(168, 381, 226, 386, M.STONE)
	box(168, 386, 226, 391, M.EMPTY, 0.0)
	for x in range(121, 272, 24):
		box(x, 473, x + 14, 529, M.WOOD)
	box(99, 487, 298, 501, M.WOOD)
	# 右上：电源和金属引线接入水中，右端冰层向水传递冷量。
	basin(680, 300, 273, 134)
	box(690, 339, 943, 424, M.WATER)
	box(870, 320, 943, 424, M.ICE, -110.0)
	box(621, 262, 655, 296, M.POWER, 20.0, 255)
	box(655, 274, 751, 284, M.METAL)
	box(741, 284, 751, 380, M.METAL)
	# 中层：两端石台支撑承重桥。炸断两端，中央失去支点后会塌落。
	box(251, 635, 328, 689, M.STONE)
	box(696, 635, 773, 689, M.STONE)
	box(328, 635, 696, 657, M.BEAM, 20.0, 255)
	for x in range(405, 619):
		box(x, 632 - int(0.79 * (107 - absi(512 - x))), x + 1, 635, M.SAND)
	for x in range(696, 790, 9):
		box(x, 572 + absi(736 - x) / 2, x+9, 635, M.WOOD)
	box(742, 562, 747, 581, M.FIRE, 650.0, 205)
	# 左下：绝热腔体和薄石盖。蒸汽积压后冲破盖子，再冷凝回水。
	basin(109, 853, 157, 140)
	box(119, 863, 256, 983, M.STEAM, 134.0, 230)
	box(119, 853, 256, 863, M.WALL)
	box(162, 862, 217, 863, M.STONE, 125.0)
	box(162, 853, 217, 862, M.EMPTY, 0.0)
	# 右下：同一托盘里的熔铁逐渐凝固，岩浆维持热端。
	basin(658, 884, 293, 109)
	box(668, 927, 760, 983, M.LAVA, 1120.0)
	box(760, 927, 941, 983, M.MOLTEN, 930.0)
	return cells.to_byte_array()
