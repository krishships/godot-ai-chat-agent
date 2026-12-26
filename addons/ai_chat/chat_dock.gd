@tool
extends VBoxContainer
## Chat dock UI for the AI chat agent.

const AgentScript = preload("res://addons/ai_chat/agent.gd")
const ToolsScript = preload("res://addons/ai_chat/tools.gd")
const ErrorLogScript = preload("res://addons/ai_chat/error_log.gd")
const VoiceScript = preload("res://addons/ai_chat/voice.gd")
const Hf3dScript = preload("res://addons/ai_chat/hf3d.gd")

const KEY_PAGE_URL := "https://indus.sarvam.ai/key-management"

var plugin: EditorPlugin = null
var agent = null
var tools = null

var _http: HTTPRequest = null
var _log: RichTextLabel = null
var _input: TextEdit = null
var _send_btn: Button = null
var _stop_btn: Button = null
var _undo_btn: Button = null
var _status: Label = null
var _settings_panel: VBoxContainer = null
var _url_edit: LineEdit = null
var _key_edit: LineEdit = null
var _model_edit: LineEdit = null
var _steps_spin: SpinBox = null
var _shot_check: CheckBox = null
var _hf_token_edit: LineEdit = null
var _hf_space_edit: LineEdit = null
var _blender_edit: LineEdit = null

var error_log = null
var voice = null
var _mic_btn: Button = null
var _settings_box: Control = null
var _save_row: HBoxContainer = null
var hf3d = null

var _fix_btn: Button = null
var _full_log: PackedStringArray = []
var _step := 0
var _backups: Dictionary = {}
var _backup_order: Array = []


func _ready() -> void:
	custom_minimum_size = Vector2(340, 420)
	size_flags_horizontal = Control.SIZE_EXPAND_FILL
	size_flags_vertical = Control.SIZE_EXPAND_FILL
	_build_ui()
	_apply_mobile_sizes()

	voice = VoiceScript.new()
	add_child(voice)
	voice.transcribed.connect(_on_transcribed)
	voice.failed.connect(func(m): _on_entry("error", m))
	voice.state_changed.connect(_on_voice_state)

	_http = HTTPRequest.new()
	_http.timeout = 240.0
	add_child(_http)

	if error_log == null:
		error_log = ErrorLogScript.new()
	error_log.install()

	hf3d = Hf3dScript.new()
	hf3d.http = _http

	tools = ToolsScript.new()
	tools.plugin = plugin
	tools.dock = self
	tools.error_log = error_log
	tools.hf3d = hf3d
	tools.http = _http

	agent = AgentScript.new()
	agent.tools = tools
	agent.http = _http
	agent.entry.connect(_on_entry)
	agent.busy_changed.connect(_on_busy)
	_load_settings_to_ui()
	if agent.api_key.strip_edges() == "":
		var env_key := OS.get_environment("SARVAM_API_KEY").strip_edges()
		if env_key != "":
			agent.api_key = env_key
			_key_edit.text = env_key
			_on_entry("system", "Using the SARVAM_API_KEY environment variable for the API key.")
	if agent.api_key.strip_edges() == "":
		_show_settings(true)
		_on_entry("system", "Paste your Sarvam API key in Settings (Open Sarvam API keys page) and press Save settings.")
	_on_busy(false)


# ---------------------------------------------------------------------------
# UI
# ---------------------------------------------------------------------------

func _build_ui() -> void:
	var header := HBoxContainer.new()
	add_child(header)

	var title := Label.new()
	title.text = "AI Chat Agent"
	title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	header.add_child(title)

	var settings_btn := Button.new()
	settings_btn.text = "Settings"
	settings_btn.pressed.connect(_on_toggle_settings)
	header.add_child(settings_btn)

	var copy_log_btn := Button.new()
	copy_log_btn.text = "Copy log"
	copy_log_btn.tooltip_text = "Copy the whole chat log to the clipboard"
	copy_log_btn.pressed.connect(_on_copy_log)
	header.add_child(copy_log_btn)

	var clear_btn := Button.new()
	clear_btn.text = "Clear"
	clear_btn.pressed.connect(_on_clear)
	header.add_child(clear_btn)

	_settings_panel = VBoxContainer.new()
	_settings_panel.visible = false
	add_child(_settings_panel)

	_url_edit = _add_setting_row("API base URL", "https://api.sarvam.ai/v2")
	_key_edit = _add_setting_row("API key", "sk_... (stored locally)")
	_key_edit.secret = true
	var paste_btn := Button.new()
	paste_btn.text = "Paste"
	paste_btn.tooltip_text = "Paste the API key from your clipboard"
	paste_btn.pressed.connect(_on_paste_key)
	_key_edit.get_parent().add_child(paste_btn)
	_model_edit = _add_setting_row("Model", "sarvam-105b")
	_hf_token_edit = _add_setting_row("HF token", "hf_... (free: huggingface.co/settings/tokens)")
	_hf_token_edit.secret = true
	var hf_btn := Button.new()
	hf_btn.text = "Get token"
	hf_btn.tooltip_text = "Open Hugging Face's new-token page in your browser"
	hf_btn.pressed.connect(_on_open_hf_token_page)
	_hf_token_edit.get_parent().add_child(hf_btn)
	_hf_space_edit = _add_setting_row("HF Space", "stabilityai/TripoSR")
	_blender_edit = _add_setting_row("Blender", "blender.exe path (PC only)")

	var key_row := HBoxContainer.new()
	_settings_panel.add_child(key_row)
	var get_key_btn := Button.new()
	get_key_btn.text = "Open Sarvam API keys page"
	get_key_btn.tooltip_text = "Opens indus.sarvam.ai/key-management in your browser. Create a key, copy it, paste it above."
	get_key_btn.pressed.connect(_on_open_key_page)
	key_row.add_child(get_key_btn)
	var key_note := Label.new()
	key_note.text = "Copy the key into the API key field above."
	key_note.add_theme_color_override("font_color", Color(0.6, 0.6, 0.6))
	key_row.add_child(key_note)

	var row := HBoxContainer.new()
	_settings_panel.add_child(row)
	var l := Label.new()
	l.text = "Max steps"
	l.custom_minimum_size = Vector2(90, 0)
	row.add_child(l)
	_steps_spin = SpinBox.new()
	_steps_spin.min_value = 1
	_steps_spin.max_value = 200
	_steps_spin.value = 60
	_steps_spin.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(_steps_spin)

	_shot_check = CheckBox.new()
	_shot_check.text = "Send playtest screenshots to the model (needs a vision model)"
	_settings_panel.add_child(_shot_check)

	var save_row := HBoxContainer.new()
	_save_row = save_row
	_settings_panel.add_child(save_row)
	var save_btn := Button.new()
	save_btn.text = "Save settings"
	save_btn.pressed.connect(_on_save_settings)
	save_row.add_child(save_btn)
	var note := Label.new()
	note.text = "Stored in user://ai_chat_agent.cfg"
	note.add_theme_color_override("font_color", Color(0.6, 0.6, 0.6))
	save_row.add_child(note)

	_log = RichTextLabel.new()
	_log.bbcode_enabled = true
	_log.scroll_active = true
	_log.scroll_following = true
	_log.selection_enabled = true
	_log.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_log.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_log.custom_minimum_size = Vector2(0, 200)
	_log.append_text("[color=#8a8a8a]Set your API key in Settings, then describe what to build. Example: \"add a double jump to the player script and run the scene to check it\".[/color]\n")
	add_child(_log)

	_input = TextEdit.new()
	_input.custom_minimum_size = Vector2(0, 80)
	_input.wrap_mode = TextEdit.LINE_WRAPPING_BOUNDARY
	_input.placeholder_text = "Type what to build or fix, or tap Speak"
	_input.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_input.gui_input.connect(_on_input_gui_input)
	add_child(_input)

	var buttons := HBoxContainer.new()
	add_child(buttons)

	_mic_btn = Button.new()
	_mic_btn.text = "Speak"
	_mic_btn.tooltip_text = "Tap, speak, tap again. Your words are typed into the box."
	_mic_btn.pressed.connect(_on_mic)
	buttons.add_child(_mic_btn)

	_send_btn = Button.new()
	_send_btn.text = "Send"
	_send_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_send_btn.pressed.connect(_on_send)
	for state in ["normal", "hover", "pressed"]:
		var box := StyleBoxFlat.new()
		box.bg_color = Color(0.2, 0.42, 0.85) if state != "pressed" else Color(0.15, 0.32, 0.68)
		box.set_corner_radius_all(6)
		box.set_content_margin_all(8)
		_send_btn.add_theme_stylebox_override(state, box)
	buttons.add_child(_send_btn)

	_stop_btn = Button.new()
	_stop_btn.text = "Stop"
	_stop_btn.pressed.connect(_on_stop)
	buttons.add_child(_stop_btn)

	_fix_btn = Button.new()
	_fix_btn.text = "Fix errors"
	_fix_btn.tooltip_text = "Find every error and warning, fix them, then run the game."
	_fix_btn.pressed.connect(_on_fix)
	buttons.add_child(_fix_btn)

	_undo_btn = Button.new()
	_undo_btn.text = "Undo files"
	_undo_btn.tooltip_text = "Restore the files the agent overwrote in the last request."
	_undo_btn.pressed.connect(_on_undo)
	buttons.add_child(_undo_btn)

	_status = Label.new()
	_status.text = "Idle"
	_status.add_theme_color_override("font_color", Color(0.6, 0.6, 0.6))
	add_child(_status)


## On a phone the editor font is tiny and buttons are hard to hit, so the dock
## gets bigger text and taller touch targets there.
func _apply_mobile_sizes() -> void:
	if not _is_phone():
		return
	custom_minimum_size = Vector2.ZERO
	for node in find_children("*", "Button", true, false):
		var b := node as Button
		b.add_theme_font_size_override("font_size", 18)
		b.custom_minimum_size = Vector2(b.custom_minimum_size.x, maxf(b.custom_minimum_size.y, 48))
	for node in find_children("*", "Label", true, false):
		(node as Label).add_theme_font_size_override("font_size", 17)
	for node in find_children("*", "LineEdit", true, false):
		(node as LineEdit).add_theme_font_size_override("font_size", 18)
	for node in find_children("*", "CheckBox", true, false):
		(node as CheckBox).add_theme_font_size_override("font_size", 17)
	if _log != null:
		_log.add_theme_font_size_override("normal_font_size", 20)
		_log.add_theme_font_size_override("bold_font_size", 20)
		_log.add_theme_font_size_override("italics_font_size", 20)
	if _input != null:
		_input.add_theme_font_size_override("font_size", 20)
		_input.custom_minimum_size = Vector2(0, 100)
	if _status != null:
		_status.add_theme_font_size_override("font_size", 16)
	# Typing box and buttons go on top, where the on-screen keyboard and a
	# short screen cannot hide them.
	var row := _send_btn.get_parent()
	move_child(_input, 1)
	move_child(row, 2)
	move_child(_status, 3)
	var scroll := ScrollContainer.new()
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.visible = false
	add_child(scroll)
	move_child(scroll, 4)
	_settings_panel.reparent(scroll)
	_settings_panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_settings_box = scroll
	_log.custom_minimum_size = Vector2.ZERO
	_blender_edit.get_parent().visible = false   # no Blender on phones
	for row_node in _settings_panel.get_children():
		if row_node is HBoxContainer and row_node.get_child(0) is Label:
			(row_node.get_child(0) as Label).custom_minimum_size.x = 140
	# Save sits right under the API key, so it is visible without scrolling.
	_settings_panel.move_child(_save_row, _key_edit.get_parent().get_index() + 1)


func _is_phone() -> bool:
	return OS.has_feature("mobile") or OS.get_environment("AI_CHAT_PHONE") == "1"


func _show_settings(show: bool) -> void:
	_settings_panel.visible = show
	if _settings_box != null:
		_settings_box.visible = show
		_log.visible = not show


func _on_mic() -> void:
	if voice.recording:
		voice.stop()
	else:
		voice.start(agent.api_key)


func _on_voice_state(state: String) -> void:
	_mic_btn.text = "Stop mic" if state == "recording" else "Speak"
	_mic_btn.disabled = state == "working"
	if state == "recording":
		_status.text = "Listening... tap Stop mic when done"
	elif state == "working":
		_status.text = "Writing down what you said..."
	else:
		_status.text = "Working..." if agent.busy else "Idle"


func _on_transcribed(text: String) -> void:
	_input.text = (_input.text.strip_edges() + " " + text).strip_edges()


func _add_setting_row(label_text: String, placeholder: String) -> LineEdit:
	var row := HBoxContainer.new()
	_settings_panel.add_child(row)
	var l := Label.new()
	l.text = label_text
	l.custom_minimum_size = Vector2(90, 0)
	row.add_child(l)
	var e := LineEdit.new()
	e.placeholder_text = placeholder
	e.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(e)
	return e


func _load_settings_to_ui() -> void:
	_url_edit.text = agent.api_base_url
	_key_edit.text = agent.api_key
	_model_edit.text = agent.model
	_steps_spin.value = agent.max_steps
	_shot_check.button_pressed = agent.send_screenshots
	_hf_token_edit.text = agent.hf_token
	_hf_space_edit.text = agent.hf_space
	_blender_edit.text = agent.blender_path
	if hf3d != null:
		hf3d.token = agent.hf_token
		hf3d.space = agent.hf_space
	if tools != null:
		tools.blender_path = agent.blender_path


func _on_toggle_settings() -> void:
	_show_settings(not _settings_panel.visible)


func _on_save_settings() -> void:
	agent.api_base_url = _url_edit.text.strip_edges()
	agent.api_key = _key_edit.text.strip_edges()
	agent.model = _model_edit.text.strip_edges()
	agent.max_steps = int(_steps_spin.value)
	agent.send_screenshots = _shot_check.button_pressed
	agent.hf_token = _hf_token_edit.text.strip_edges()
	agent.hf_space = _hf_space_edit.text.strip_edges()
	agent.blender_path = _blender_edit.text.strip_edges()
	if tools != null:
		tools.blender_path = agent.blender_path
	if hf3d != null:
		hf3d.token = agent.hf_token
		hf3d.space = agent.hf_space
	agent.save_settings()
	_on_entry("system", "Settings saved. Model: " + agent.model + " at " + agent.api_base_url)
	_show_settings(false)


# ---------------------------------------------------------------------------
# Chat actions
# ---------------------------------------------------------------------------

func _on_input_gui_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and event.keycode == KEY_ENTER and event.ctrl_pressed:
		get_viewport().set_input_as_handled()
		_on_send()


func _on_send() -> void:
	if agent == null or agent.busy:
		return
	var text := _input.text.strip_edges()
	if text == "":
		return
	_input.text = ""
	_send(text)


func _on_fix() -> void:
	if agent != null and not agent.busy:
		_send("Check get_editor_errors and get_warnings, fix every error and warning, then run_scene to confirm.")


func _send(text: String) -> void:
	_backups.clear()
	_backup_order.clear()
	_step = 0
	agent.send_user_message(text)


func _on_stop() -> void:
	if agent != null:
		agent.stop_requested = true
		_status.text = "Stopping..."


func _on_copy_log() -> void:
	var text := "\n".join(_full_log)
	DisplayServer.clipboard_set(text)
	_on_entry("system", "Copied the chat log to the clipboard (%d characters)." % text.length())


func _on_clear() -> void:
	if agent != null and agent.busy:
		return
	if agent != null:
		agent.clear_history()
	tools.broken.clear()
	_full_log.clear()
	_log.clear()


func _on_busy(is_busy: bool) -> void:
	_send_btn.visible = not is_busy
	_stop_btn.visible = is_busy
	_fix_btn.disabled = is_busy
	_undo_btn.disabled = is_busy or _backups.is_empty()
	_input.editable = not is_busy
	_status.text = "Working..." if is_busy else "Idle"


## The chat shows one short line per tool step. "Copy log" still has it all.
func _on_entry(role: String, text: String) -> void:
	_full_log.append(role + ": " + text)
	var esc := _escape_bb(text)
	match role:
		"user":
			_log.append_text("\n[color=#6fb3ff][b]You[/b][/color]\n" + esc + "\n")
		"assistant":
			_log.append_text("\n[color=#8fd18f][b]AI[/b][/color]\n" + esc + "\n")
		"tool":
			if text.begins_with("> "):
				_step += 1
				var tool_name := text.substr(2).get_slice("(", 0)
				_status.text = "Step %d: %s..." % [_step, tool_name]
				_log.append_text("[color=#8a8a8a]%d. %s[/color]" % [_step, tool_name])
			else:
				var error := text.find("Error")
				if error >= 0:
					_log.append_text(" [color=#ff6b6b]failed: " + _escape_bb(text.substr(error).trim_prefix("Error: ").replace("\n", " ").left(140)) + "[/color]\n")
				elif text.contains("WARNINGS"):
					_log.append_text(" [color=#d9b44a]done, with warnings[/color]\n")
				else:
					_log.append_text(" [color=#8fd18f]done[/color]\n")
		"error":
			_log.append_text("\n[color=#ff6b6b][b]Error:[/b] " + esc + "[/color]\n")
		_:
			_log.append_text("[color=#d9b44a]" + esc + "[/color]\n")


func _escape_bb(s: String) -> String:
	return s.replace("[", "[lb]")


# ---------------------------------------------------------------------------
# Sarvam API key helper
# ---------------------------------------------------------------------------

func _on_paste_key() -> void:
	var txt := DisplayServer.clipboard_get().strip_edges()
	if txt == "":
		_on_entry("system", "Clipboard is empty.")
		return
	_key_edit.text = txt
	_on_entry("system", "Pasted the API key from the clipboard. Press Save settings.")


func _on_open_hf_token_page() -> void:
	OS.shell_open("https://huggingface.co/settings/tokens/new")
	_on_entry("system", "Opened Hugging Face's token page. Sign in, click Create token, copy it, paste it into HF token, then Save settings.")


func _on_open_key_page() -> void:
	OS.shell_open(KEY_PAGE_URL)
	_on_entry("system", "Opened the Sarvam API keys page. Create a key there, copy it, paste it into Settings > API key, then press Save settings.")


# ---------------------------------------------------------------------------
# File backups (for the "Undo files" button)
# ---------------------------------------------------------------------------

func record_backup(path: String, prev) -> void:
	if _backups.has(path):
		return
	_backups[path] = prev
	_backup_order.append(path)


func _on_undo() -> void:
	if _backups.is_empty():
		_on_entry("system", "Nothing to undo.")
		return
	var count := 0
	for path in _backup_order:
		var prev = _backups[path]
		if prev == null:
			if FileAccess.file_exists(path):
				DirAccess.remove_absolute(ProjectSettings.globalize_path(path))
				count += 1
		else:
			var f := FileAccess.open(path, FileAccess.WRITE)
			if f != null:
				f.store_string(str(prev))
				f.close()
				count += 1
		var fs := EditorInterface.get_resource_filesystem()
		if fs != null:
			fs.update_file(path)
		if prev != null:
			tools._sync_editor(path, str(prev))
	tools.broken.clear()
	_undo_btn.disabled = true
	_backups.clear()
	_backup_order.clear()
	_on_entry("system", "Restored %d file(s) to their state before the last request." % count)
