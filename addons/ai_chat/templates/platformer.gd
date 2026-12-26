extends Node2D
## Knight Run — a small platformer built with the addon's texture pack.

const W := 960.0
const H := 540.0
const GROUND_Y := 470.0
const GRAVITY := 1500.0
const SPEED := 220.0
const JUMP_V := -580.0

var player: CharacterBody2D
var sprite: Sprite2D
var vel := Vector2.ZERO
var jumps_left := 2
var coins := 0
var t := 0.0
var last_jump := -10.0
var coin_nodes: Array = []
var heart_nodes: Array = []
var coin_label: Label
var btn_left: Button
var btn_right: Button
var btn_jump: Button
var clouds: Array = []


func tex(n: String) -> Texture2D:
	return load("res://art/%s.png" % n)


func circle_tex(r: int, c: Color) -> ImageTexture:
	var img := Image.create(r * 2, r * 2, false, Image.FORMAT_RGBA8)
	img.fill(Color(0, 0, 0, 0))
	for y in r * 2:
		for x in r * 2:
			if Vector2(x - r, y - r).length() <= r:
				img.set_pixel(x, y, c)
	return ImageTexture.create_from_image(img)


func tile_row(n: String, x0: float, y: float, count: int, z := -1) -> void:
	var t0 := tex(n)
	for i in count:
		var s := Sprite2D.new()
		s.texture = t0
		s.position = Vector2(x0 + 16 + i * 32, y + 16)
		s.z_index = z
		add_child(s)


func solid(rect: Rect2) -> void:
	var body := StaticBody2D.new()
	var cs := CollisionShape2D.new()
	var sh := RectangleShape2D.new()
	sh.size = rect.size
	cs.shape = sh
	body.position = rect.position + rect.size * 0.5
	body.add_child(cs)
	add_child(body)


func platform(x: float, y: float, count: int, n: String) -> void:
	tile_row(n, x, y, count)
	solid(Rect2(x, y, count * 32, 32))


func add_coin(x: float, y: float) -> void:
	var s := Sprite2D.new()
	s.texture = tex("coin")
	s.position = Vector2(x, y)
	s.z_index = 2
	add_child(s)
	coin_nodes.append({"node": s, "y": y, "got": false})


func _ready() -> void:
	# ---- sky ----
	var g := Gradient.new()
	g.set_color(0, Color(0.16, 0.38, 0.72))
	g.set_color(1, Color(0.74, 0.89, 0.98))
	var gt := GradientTexture2D.new()
	gt.gradient = g
	gt.width = 8
	gt.height = 256
	gt.fill_from = Vector2(0, 0)
	gt.fill_to = Vector2(0, 1)
	var sky := TextureRect.new()
	sky.texture = gt
	sky.size = Vector2(W, H)
	sky.stretch_mode = TextureRect.STRETCH_SCALE
	sky.z_index = -20
	add_child(sky)

	# sun
	var sun := Sprite2D.new()
	sun.texture = circle_tex(46, Color(1.0, 0.93, 0.62, 0.95))
	sun.position = Vector2(790, 96)
	sun.z_index = -18
	add_child(sun)
	var glow := Sprite2D.new()
	glow.texture = circle_tex(78, Color(1.0, 0.95, 0.7, 0.18))
	glow.position = Vector2(790, 96)
	glow.z_index = -19
	add_child(glow)

	# clouds
	for p in [Vector2(120, 90), Vector2(420, 140), Vector2(660, 70), Vector2(880, 150)]:
		var c := Sprite2D.new()
		c.texture = tex("cloud")
		c.position = p
		c.scale = Vector2(2.2, 2.2)
		c.modulate = Color(1, 1, 1, 0.92)
		c.z_index = -15
		add_child(c)
		clouds.append(c)

	# hills
	var hill := Polygon2D.new()
	var pts := PackedVector2Array()
	pts.append(Vector2(0, GROUND_Y))
	var x := 0.0
	while x <= W:
		pts.append(Vector2(x, GROUND_Y - 60 - 38 * sin(x / 150.0)))
		x += 20.0
	pts.append(Vector2(W, GROUND_Y))
	hill.polygon = pts
	hill.color = Color(0.20, 0.42, 0.36)
	hill.z_index = -12
	add_child(hill)

	# trees on the hills
	for tx in [90.0, 330.0, 610.0, 860.0]:
		var tr := Sprite2D.new()
		tr.texture = tex("tree")
		tr.position = Vector2(tx, GROUND_Y - 78)
		tr.scale = Vector2(1.6, 1.6)
		tr.z_index = -11
		add_child(tr)

	# ---- ground ----
	tile_row("grass", 0, GROUND_Y, 30)
	tile_row("dirt", 0, GROUND_Y + 32, 30)
	solid(Rect2(0, GROUND_Y, W, 70))

	# ---- platforms ----
	platform(240, 350, 3, "stone")
	platform(470, 250, 3, "brick")
	platform(720, 330, 5, "stone")
	platform(120, 250, 2, "wood")

	# ---- spikes ----
	for i in 2:
		var s := Sprite2D.new()
		s.texture = tex("spike")
		s.position = Vector2(400 + i * 32, GROUND_Y - 16)
		s.z_index = 1
		add_child(s)

	# ---- coins ----
	for cx in [150.0, 190.0, 230.0, 270.0, 310.0, 350.0, 500.0, 540.0, 580.0, 630.0, 670.0, 710.0, 750.0]:
		add_coin(cx, 420)
	add_coin(270, 310)
	add_coin(305, 310)
	add_coin(500, 210)
	add_coin(535, 210)
	add_coin(760, 290)
	add_coin(800, 290)
	add_coin(840, 290)
	add_coin(150, 210)

	# ---- player ----
	player = CharacterBody2D.new()
	player.position = Vector2(70, 400)
	var cs := CollisionShape2D.new()
	var sh := RectangleShape2D.new()
	sh.size = Vector2(26, 34)
	cs.shape = sh
	player.add_child(cs)
	sprite = Sprite2D.new()
	sprite.texture = tex("knight")
	sprite.scale = Vector2(1.5, 1.5)
	player.add_child(sprite)
	add_child(player)

	# ---- HUD + touch controls ----
	var ui := CanvasLayer.new()
	add_child(ui)

	for i in 3:
		var h := TextureRect.new()
		h.texture = tex("heart")
		h.position = Vector2(18 + i * 40, 16)
		h.size = Vector2(32, 32)
		h.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		h.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		ui.add_child(h)
		heart_nodes.append(h)

	var coin_icon := TextureRect.new()
	coin_icon.texture = tex("coin")
	coin_icon.position = Vector2(18, 56)
	coin_icon.size = Vector2(28, 28)
	coin_icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	ui.add_child(coin_icon)
	coin_label = Label.new()
	coin_label.text = "0"
	coin_label.position = Vector2(52, 52)
	coin_label.add_theme_font_size_override("font_size", 24)
	ui.add_child(coin_label)

	btn_left = make_button("◀", Rect2(24, 420, 96, 96), ui)
	btn_right = make_button("▶", Rect2(136, 420, 96, 96), ui)
	btn_jump = make_button("JUMP", Rect2(788, 420, 150, 96), ui)


func make_button(text: String, r: Rect2, ui: CanvasLayer) -> Button:
	var b := Button.new()
	b.text = text
	b.position = r.position
	b.size = r.size
	b.focus_mode = Control.FOCUS_NONE
	b.add_theme_font_size_override("font_size", 30)
	for state in ["normal", "hover", "pressed", "focus"]:
		var sb := StyleBoxFlat.new()
		sb.bg_color = Color(1, 1, 1, 0.20) if state != "pressed" else Color(1, 1, 1, 0.42)
		sb.set_corner_radius_all(18)
		sb.set_border_width_all(2)
		sb.border_color = Color(1, 1, 1, 0.5)
		b.add_theme_stylebox_override(state, sb)
	b.add_theme_color_override("font_color", Color(1, 1, 1, 0.95))
	ui.add_child(b)
	return b


func _physics_process(delta: float) -> void:
	t += delta

	# auto-play: runs right, jumps on a rhythm, presses the on-screen buttons
	var want_right := player.position.x < 760.0
	var on_floor := player.is_on_floor()
	if on_floor:
		jumps_left = 2
		if t - last_jump > 0.72:
			last_jump = t
			vel.y = JUMP_V
			jumps_left -= 1
	if not want_right and on_floor and t - last_jump > 1.1:
		last_jump = t
		vel.y = JUMP_V

	btn_right.modulate = Color(1.6, 1.6, 1.6) if want_right else Color(1, 1, 1)
	btn_left.modulate = Color(1, 1, 1)
	btn_jump.modulate = Color(1.6, 1.6, 1.6) if vel.y < -100.0 else Color(1, 1, 1)

	vel.x = SPEED if want_right else 0.0
	vel.y += GRAVITY * delta
	player.velocity = vel
	player.move_and_slide()
	vel = player.velocity

	# face the way we run
	sprite.flip_h = false

	# coins bob + pickup
	for c in coin_nodes:
		if c["got"]:
			continue
		var n: Sprite2D = c["node"]
		n.position.y = c["y"] + sin(t * 4.0 + c["y"]) * 4.0
		if n.position.distance_to(player.position) < 34.0:
			c["got"] = true
			n.visible = false
			coins += 1
			coin_label.text = str(coins)

	# clouds drift
	for i in clouds.size():
		var cl: Sprite2D = clouds[i]
		cl.position.x += (6.0 + i * 2.0) * delta
		if cl.position.x > W + 80:
			cl.position.x = -80.0
