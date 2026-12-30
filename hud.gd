extends Label
## 像素材质栏。启动失败时仍使用 Label 显示引擎错误。
const M = preload("res://materials.gd")
const COLORS := ["cedbec", "979fc4", "efb75f", "46d4ff", "bd8a56", "ff853f", "b3c1d2", "bbb5bc", "ff5631"]
const PITCH := 79
const TAB_X := 722
const VIEW_X := 858
var brush := M.SAND
var showcase := false
var enhanced := true
var stats := ""
var running := false

func refresh(mat: int, scene: bool, fx: bool, info: String) -> void:
	text = ""
	running = true
	brush = mat
	showcase = scene
	enhanced = fx
	stats = info
	queue_redraw()

func button_at(local: Vector2) -> int:
	if not visible or local.y < 0 or local.y > 40 or local.x < 0 or local.x >= 1000:
		return -1
	if local.x >= VIEW_X:
		return KEY_V
	if local.x >= TAB_X:
		return KEY_TAB
	return KEY_0 + (mini(8, int(local.x) / PITCH) + 1) % 9

func _panel(x: int, w: int, color: Color, selected: bool) -> void:
	var box := Rect2(x, 0, w, 40)
	draw_rect(box, Color("0a1224ed"))
	draw_rect(box.grow(-1), color if selected else Color("344865"), false, 1)
	if selected:
		draw_rect(box.grow(-2), Color(color, 0.16))
		draw_rect(Rect2(x, 37, w, 3), color)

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
	draw_string(font, Vector2(TAB_X + 12, 26), "Tab   " + ("双瀑洞窟" if showcase else "沙盒场景"), HORIZONTAL_ALIGNMENT_LEFT, -1, 16, white)
	draw_string(font, Vector2(VIEW_X + 16, 26), "V    " + ("动态光影" if enhanced else "原始材质"), HORIZONTAL_ALIGNMENT_LEFT, -1, 16, Color("76e7e2") if enhanced else white)
	draw_rect(Rect2(0, 45, 484, 27), Color("060d1bd9"))
	draw_rect(Rect2(728, 45, 272, 27), Color("060d1bd9"))
	draw_string(font, Vector2(10, 64), "左键 绘制      右键 擦除      E 爆炸      R 重置      H 隐藏界面", HORIZONTAL_ALIGNMENT_LEFT, -1, 15, white)
	draw_string(font, Vector2(733, 64), stats, HORIZONTAL_ALIGNMENT_CENTER, 262, 14, dim)
