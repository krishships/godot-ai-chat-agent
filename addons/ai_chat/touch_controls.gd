extends CanvasLayer
## Phone controls. TouchScreenButton handles several fingers at once and
## presses normal input actions, so the player script needs no extra code.


func _ready() -> void:
	var view := get_viewport().get_visible_rect().size
	_button("<", "ui_left", Vector2(20, view.y - 110))
	_button(">", "ui_right", Vector2(130, view.y - 110))
	_button("JUMP", "ui_accept", Vector2(view.x - 130, view.y - 110))


func _button(text: String, action: String, at: Vector2) -> void:
	var img := Image.create_empty(96, 96, false, Image.FORMAT_RGBA8)
	img.fill(Color(1, 1, 1, 0.3))
	var button := TouchScreenButton.new()
	button.texture_normal = ImageTexture.create_from_image(img)
	button.action = action
	button.position = at
	add_child(button)
	var label := Label.new()
	label.text = text
	label.size = Vector2(96, 96)
	label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	label.add_theme_font_size_override("font_size", 28)
	button.add_child(label)
