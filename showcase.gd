extends RefCounted
## 演示场景只生成初始像素。开口的蓄水池和熔岩池靠原有物理规则自然排空。
const M = preload("res://materials.gd")
const W := 1024
var data := PackedFloat32Array()

func _column(x: int, top: int, bottom: int, mat: int, life := 0) -> void:
	for y in range(maxi(0, top), mini(W, bottom)):
		var i := (y * W + x) * 4
		data[i] = mat
		data[i + 1] = life
		data[i + 2] = M.HP if mat == M.STONE else 0
		data[i + 3] = 1120.0 if mat == M.LAVA else (650.0 if mat == M.FIRE else 20.0)

func _jag(x: float) -> int:
	return roundi(5.0 * sin(0.089 * x) + 2.5 * sin(0.23 * x) + 1.8 * cos(0.59 * x))

func _peak(x: int, center: int, half_width: int, height: int) -> int:
	return roundi(height * maxf(0.0, 1.0 - absf(float(x - center) / half_width)))

# 石台从左右两侧向洞内伸出，沿边缘收窄。缺口让液体落入下一层。
func _shelf(left: bool, length: int, level: int, depth: int, material: int, gap: int, flow: int, fall: int) -> void:
	for u in length:
		var x := u if left else W - 1 - u
		var floor_y := level + depth + _jag(u) - _peak(u, length - 22, 45, depth + 28)
		if u > length - 22:
			floor_y = mini(floor_y, level - 4 - (length - u) / 2)
		var hanging := _peak(u, 65, 100, 79) + _peak(u, 123, 19, 65) + _peak(u, length - 48, 30, 49)
		var base := level + depth + 26 + hanging + _jag(7 + u / 2.0) * 2
		if u >= gap and u < gap + flow:
			_column(x, level, fall + _jag(x), material)
		else:
			_column(x, level, floor_y, material)
			_column(x, floor_y, base, M.STONE)

func build() -> PackedByteArray:
	data.resize(W * W * 4)
	for x in W:
		var ridge := _peak(x, 328, 112, 161) + _peak(x, 274, 22, 81)
		ridge += _peak(x, 940, 103, 66) + _peak(x, 989, 59, 87)
		var ground := 972 + _jag(x / 2.0) * 2 - ridge
		_column(x, 906 if x < 330 else 914, ground, M.LAVA if x < 330 else M.WATER)
		_column(x, ground, 1000, M.STONE)
		_column(x, 1000, W, M.WALL)
		# 拱门和门顶的沙丘
		if x >= 340 and x < 675:
			var arc := (x - 500.0) / 161.0
			var top := 787 + int(41 * arc * arc) + _jag(x) - _peak(x, 630, 25, 86)
			var bottom := 844 + int(101 * pow(absf(arc), 2.8)) + _jag(x + 40)
			if x < 368 or x > 639:
				bottom = 985
			_column(x, top, bottom, M.STONE)
			_column(x, 800 - _peak(x, 475, 134, 137), top, M.SAND)
		if x >= 472 and x < 543:
			_column(x, 892, 914, M.OIL)
			if x >= 507 and x <= 510:
				_column(x, 885, 892, M.FIRE, 225)
	_shelf(true, 293, 418, 57, M.LAVA, 194, 29, 890)
	_shelf(false, 358, 284, 63, M.WATER, 259, 40, 574)
	_shelf(false, 317, 593, 44, M.WATER, 179, 30, 892)
	return data.to_byte_array()
