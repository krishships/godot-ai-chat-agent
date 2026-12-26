extends Node2D
## Knight Run — a small, polished 2D platformer built with the addon's texture pack.
## Run with arrow keys / A D and Space, or the on-screen buttons on a phone.

const W := 960.0
const H := 540.0
const GROUND_Y := 470.0
const GRAVITY := 1900.0
const MAX_FALL := 950.0
const SPEED := 265.0
const ACCEL := 2300.0
const FRICTION := 2600.0
const JUMP_V := -625.0
const COYOTE := 0.10
const BUFFER := 0.12
const STOMP_BOUNCE := -430.0
const HURT_TIME := 1.0

var player: CharacterBody2D
var sprite: Sprite2D
var vel := Vector2.ZERO
var jumps_left := 1
var coyote := 0.0
var buffer := 0.0
var coins := 0
var hearts := 3
var t := 0.0
var hurt := 0.0
var shake := 0.0
var won := false
var spawn := Vector2(70, 400)
var coin_nodes: Array = []
var heart_nodes: Array = []
var slimes: Array = []
var coin_label: Label
var win_label: Label
var btn_left: Button
var btn_right: Button
var btn_jump: Button
var touch_left := false
var touch_right := false
var touch_jump := false
var touch_jump_held := false
var clouds: Array = []
var squash := Vector2.ONE
var sq_vel := Vector2.ZERO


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


func add_slime(x: float, y: float, x0: float, x1: float) -> void:
	var s := Sprite2D.new()
	s.texture = tex("slime")
	s.position = Vector2(x, y)
	s.z_index = 1
	add_child(s)
	slimes.append({"node": s, "x0": x0, "x1": x1, "dir": 1.0, "alive": true})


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

	# sun + glow
	var glow := Sprite2D.new()
	glow.texture = circle_tex(78, Color(1.0, 0.95, 0.7, 0.18))
	glow.position = Vector2(790, 96)
	glow.z_index = -19
	add_child(glow)
	var sun := Sprite2D.new()
	sun.texture = circle_tex(46, Color(1.0, 0.93, 0.62, 0.95))
	sun.position = Vector2(790, 96)
	sun.z_index = -18
	add_child(sun)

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

	# trees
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

	# ---- slimes ----
	add_slime(300, 434, 250, 360)
	add_slime(790, 314, 730, 850)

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
	player.position = spawn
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

	win_label = Label.new()
	win_label.text = "You made it!"
	win_label.position = Vector2(360, 200)
	win_label.add_theme_font_size_override("font_size", 48)
	win_label.visible = false
	ui.add_child(win_label)

	btn_left = make_button("<", Rect2(24, 420, 96, 96), ui)
	btn_right = make_button(">", Rect2(136, 420, 96, 96), ui)
	btn_jump = make_button("JUMP", Rect2(788, 420, 150, 96), ui)
	btn_left.button_down.connect(func(): touch_left = true)
	btn_left.button_up.connect(func(): touch_left = false)
	btn_right.button_down.connect(func(): touch_right = true)
	btn_right.button_up.connect(func(): touch_right = false)
	btn_jump.button_down.connect(func(): touch_jump = true; touch_jump_held = true)
	btn_jump.button_up.connect(func(): touch_jump_held = false)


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
	shake = maxf(0.0, shake - delta * 40.0)
	hurt = maxf(0.0, hurt - delta)

	# ---------- input ----------
	var dir := 0.0
	if Input.is_action_pressed("ui_left") or touch_left:
		dir -= 1.0
	if Input.is_action_pressed("ui_right") or touch_right:
		dir += 1.0
	if Input.is_action_just_pressed("ui_accept") or touch_jump:
		buffer = BUFFER
	touch_jump = false
	var held := Input.is_action_pressed("ui_accept") or touch_jump_held

	# ---------- horizontal: accelerate, then friction ----------
	if dir != 0.0:
		vel.x = move_toward(vel.x, dir * SPEED, ACCEL * delta)
	else:
		vel.x = move_toward(vel.x, 0.0, FRICTION * delta)

	# ---------- jump: coyote time, jump buffer, double jump ----------
	var on_floor := player.is_on_floor()
	if on_floor:
		coyote = COYOTE
		jumps_left = 1
	else:
		coyote = maxf(0.0, coyote - delta)
	buffer = maxf(0.0, buffer - delta)

	if buffer > 0.0 and (coyote > 0.0 or jumps_left > 0):
		if coyote <= 0.0:
			jumps_left -= 1
		vel.y = JUMP_V
		buffer = 0.0
		coyote = 0.0
		squash = Vector2(0.82, 1.22)          # stretch on take-off
		sq_vel = Vector2.ZERO

	# ---------- variable jump height + gravity ----------
	if vel.y < 0.0 and not held:
		vel.y += GRAVITY * 1.8 * delta
	vel.y = minf(vel.y + GRAVITY * delta, MAX_FALL)

	player.velocity = vel
	player.move_and_slide()
	if player.is_on_floor() and vel.y > 500.0:
		squash = Vector2(1.18, 0.82)          # squash on landing
	vel = player.velocity

	# ---------- squash & stretch spring ----------
	sq_vel += (Vector2.ONE - squash) * 90.0 * delta
	sq_vel *= 0.86
	squash += sq_vel
	sprite.scale = Vector2(1.5, 1.5) * squash
	sprite.flip_h = vel.x < -5.0
	if hurt > 0.0:
		sprite.modulate = Color(1, 0.5, 0.5) if int(hurt * 20.0) % 2 == 0 else Color(1, 1, 1)
	else:
		sprite.modulate = Color(1, 1, 1)

	# ---------- fell off the world ----------
	if player.position.y > 700.0:
		_lose_heart()

	# ---------- coins ----------
	for c in coin_nodes:
		if c["got"]:
			continue
		var n: Sprite2D = c["node"]
		n.position.y = c["y"] + sin(t * 4.0 + c["y"]) * 4.0
		n.scale.x = 0.7 + 0.3 * absf(sin(t * 5.0))
		if n.position.distance_to(player.position) < 34.0:
			c["got"] = true
			n.visible = false
			coins += 1
			coin_label.text = str(coins)

	# ---------- slimes ----------
	for sl in slimes:
		if not sl["alive"]:
			continue
		var n: Sprite2D = sl["node"]
		n.position.x += sl["dir"] * 60.0 * delta
		if n.position.x < sl["x0"]:
			sl["dir"] = 1.0
		elif n.position.x > sl["x1"]:
			sl["dir"] = -1.0
		n.scale.x = 1.0
		var d := n.position.distance_to(player.position)
		if d < 30.0 and hurt <= 0.0:
			if vel.y > 120.0 and player.position.y < n.position.y - 6.0:
				sl["alive"] = false
				n.visible = false
				vel.y = STOMP_BOUNCE
				shake = 5.0
				coins += 1
				coin_label.text = str(coins)
			else:
				_lose_heart()

	# ---------- win ----------
	if not won and player.position.x > 900.0:
		won = true
		win_label.visible = true

	# ---------- clouds drift + screen shake ----------
	for i in clouds.size():
		var cl: Sprite2D = clouds[i]
		cl.position.x += (6.0 + i * 2.0) * delta
		if cl.position.x > W + 80:
			cl.position.x = -80.0
	position = Vector2(randf_range(-shake, shake), randf_range(-shake, shake)) if shake > 0.0 else Vector2.ZERO

	btn_left.modulate = Color(1.6, 1.6, 1.6) if (Input.is_action_pressed("ui_left") or touch_left) else Color(1, 1, 1)
	btn_right.modulate = Color(1.6, 1.6, 1.6) if (Input.is_action_pressed("ui_right") or touch_right) else Color(1, 1, 1)
	btn_jump.modulate = Color(1.6, 1.6, 1.6) if vel.y < -120.0 else Color(1, 1, 1)


func _lose_heart() -> void:
	hearts -= 1
	hurt = HURT_TIME
	shake = 8.0
	for i in heart_nodes.size():
		heart_nodes[i].visible = i < hearts
	player.position = spawn
	vel = Vector2.ZERO
	if hearts <= 0:
		hearts = 3
		for i in heart_nodes.size():
			heart_nodes[i].visible = true
		coins = 0
		coin_label.text = "0"
		for c in coin_nodes:
			c["got"] = false
			c["node"].visible = true
