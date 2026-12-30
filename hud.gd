extends Label
## 像素材质栏。启动失败时仍使用 Label 显示引擎错误。
const M = preload("res://materials.gd")
const COLORS := ["cedbec", "979fc4", "efb75f", "46d4ff", "bd8a56", "ff853f", "b3c1d2", "bbb5bc", "ff5631",
	"9aeaff", "ac6036", "534355", "9daec4", "ffc349", "bcf939", "36fae9", "d9e7f9", "c08762", "ff743d", "46baff"]
const PITCH := 79
const TAB_X := 722
const VIEW_X := 858
var brush := M.SAND
var scene_name := ""
var enhanced := true
var stats := ""
var reading := ""
var running := false

func refresh(mat: int, scene: String, fx: bool, sample: String, info: String) -> void:
	text = ""
	running = true
	brush = mat
	scene_name = scene
	enhanced = fx
	stats = info
	reading = sample
	queue_redraw()

func button_at(local: Vector2) -> int:
	if not visible or local.y < 0 or local.y > 84 or local.x < 0 or local.x >= 1000:
		return -1
	if local.y >= 44:
		return M.HOTKEYS[mini(10, int(local.x) / 91)]
	if local.x >= VIEW_X:
		return KEY_V
	if local.x >= TAB_X:
		return KEY_TAB
	return KEY_0 + (mini(8, int(local.x) / PITCH) + 1) % 9

func _panel(x: int, w: int, color: Color, selected: bool, y := 0) -> void:
	var box := Rect2(x, y, w, 40)
	draw_rect(box, Color("0a1224ed"))
	draw_rect(box.grow(-1), color if selected else Color("344865"), false, 1)
	if selected:
		draw_rect(box.grow(-2), Color(color, 0.16))
		draw_rect(Rect2(x, y + 37, w, 3), color)

func _draw() -> void:
	if not running:
		return
	var font := get_theme_font("font")
	var white := Color("edf5ff")
	var dim := Color("a6c3dc")
	for i in 9:
		var key := (i + 1) % 9
		var m: int = M.KEYS[key]
		var col := Color(COLORS[m])
		var x := i * PITCH
		_panel(x, PITCH - 3, col, m == brush)
		draw_string(font, Vector2(x + 7, 25), str(key), HORIZONTAL_ALIGNMENT_LEFT, -1, 13, dim)
		draw_rect(Rect2(x + 23, 14, 12, 12), col.darkened(0.38))
		draw_rect(Rect2(x + 23, 14, 12, 9), col)
		draw_rect(Rect2(x + 23, 14, 5, 3), col.lightened(0.56))
		draw_string(font, Vector2(x + 39, 26), M.NAMES[m], HORIZONTAL_ALIGNMENT_LEFT, -1, 16, white)
	_panel(TAB_X, VIEW_X - TAB_X - 4, dim, false)
	_panel(VIEW_X, 1000 - VIEW_X, dim, false)
	draw_string(font, Vector2(TAB_X + 12, 26), "Tab   " + scene_name, HORIZONTAL_ALIGNMENT_LEFT, -1, 16, white)
	draw_string(font, Vector2(VIEW_X + 16, 26), "V    " + ("动态光影" if enhanced else "原始材质"), HORIZONTAL_ALIGNMENT_LEFT, -1, 16, Color("76e7e2") if enhanced else white)
	for i in M.EXTRA.size():
		var m: int = M.EXTRA[i]
		var color := Color(COLORS[m])
		var x := i * 91
		_panel(x, 88, color, m == brush, 44)
		draw_string(font, Vector2(x + 7, 70), OS.get_keycode_string(M.HOTKEYS[i]), HORIZONTAL_ALIGNMENT_LEFT, -1, 13, dim)
		draw_rect(Rect2(x + 23, 58, 12, 12), color.darkened(0.35))
		draw_rect(Rect2(x + 23, 58, 12, 9), color)
		draw_rect(Rect2(x + 23, 58, 5, 3), color.lightened(0.58))
		draw_string(font, Vector2(x + 39, 70), M.NAMES[m], HORIZONTAL_ALIGNMENT_LEFT, -1, 15, white)
	draw_rect(Rect2(0, 89, 484, 27), Color("060d1bd9"))
	draw_rect(Rect2(489, 89, 234, 27), Color("060d1bd9"))
	draw_string(font, Vector2(490, 108), reading, HORIZONTAL_ALIGNMENT_CENTER, 232, 14, Color("99f3e1"))
	draw_rect(Rect2(728, 89, 272, 27), Color("060d1bd9"))
	draw_string(font, Vector2(10, 108), "左键 绘制      右键 擦除      E 爆炸      R 重置      H 隐藏界面", HORIZONTAL_ALIGNMENT_LEFT, -1, 15, white)
	draw_string(font, Vector2(733, 108), stats, HORIZONTAL_ALIGNMENT_CENTER, 262, 14, dim)
