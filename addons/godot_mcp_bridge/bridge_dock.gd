@tool
extends VBoxContainer
## Dock for the Godot MCP Bridge: start/stop the local MCP server and show
## the URL + shared key to paste into Indus Cowork's "Add your own connector".

const ServerScript = preload("res://addons/godot_mcp_bridge/mcp_server.gd")
const CONFIG_PATH := "user://godot_mcp_bridge.cfg"
const INDUS_URL := "https://indus.sarvam.ai/indus"

var plugin: EditorPlugin = null
var server = null

var _port_edit: LineEdit = null
var _key_edit: LineEdit = null
var _edit_check: CheckBox = null
var _run_check: CheckBox = null
var _status: Label = null
var _url_label: LineEdit = null
var _log: RichTextLabel = null
var _start_btn: Button = null
var _stop_btn: Button = null


func _ready() -> void:
	custom_minimum_size = Vector2(320, 260)
	size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_build_ui()
	_load_config()
	server = ServerScript.new()
	server.plugin = plugin
	_apply_config()
	server.log_line.connect(_on_log)
	_refresh_status()
	set_process(false)


func _process(_delta: float) -> void:
	if server != null:
		server.poll()


func _build_ui() -> void:
	var header := HBoxContainer.new()
	add_child(header)
	var title := Label.new()
	title.text = "Godot MCP Bridge"
	title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	header.add_child(title)
	var indus_btn := Button.new()
	indus_btn.text = "Open Indus"
	indus_btn.tooltip_text = "Open Indus Cowork in your browser"
	indus_btn.pressed.connect(func(): OS.shell_open(INDUS_URL))
	header.add_child(indus_btn)

	var row := HBoxContainer.new()
	add_child(row)
	var l := Label.new()
	l.text = "Port"
	l.custom_minimum_size = Vector2(80, 0)
	row.add_child(l)
	_port_edit = LineEdit.new()
	_port_edit.text = "8765"
	_port_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(_port_edit)

	var krow := HBoxContainer.new()
	add_child(krow)
	var kl := Label.new()
	kl.text = "Shared key"
	kl.custom_minimum_size = Vector2(80, 0)
	krow.add_child(kl)
	_key_edit = LineEdit.new()
	_key_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	krow.add_child(_key_edit)
	var regen := Button.new()
	regen.text = "New"
	regen.tooltip_text = "Generate a new shared key"
	regen.pressed.connect(_on_new_key)
	krow.add_child(regen)
	var copy := Button.new()
	copy.text = "Copy"
	copy.tooltip_text = "Copy the shared key"
	copy.pressed.connect(func(): DisplayServer.clipboard_set(_key_edit.text); _on_log("Key copied."))
	krow.add_child(copy)

	_edit_check = CheckBox.new()
	_edit_check.text = "Allow edits (write files, add/change nodes)"
	add_child(_edit_check)
	_run_check = CheckBox.new()
	_run_check.text = "Allow running scenes (playtest)"
	add_child(_run_check)

	var btns := HBoxContainer.new()
	add_child(btns)
	_start_btn = Button.new()
	_start_btn.text = "Start"
	_start_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_start_btn.pressed.connect(_on_start)
	btns.add_child(_start_btn)
	_stop_btn = Button.new()
	_stop_btn.text = "Stop"
	_stop_btn.pressed.connect(_on_stop)
	btns.add_child(_stop_btn)

	_status = Label.new()
	_status.text = "Stopped"
	_status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	# An autowrap Label reports a huge minimum height while its width is still
	# tiny — that made the dock 6000 px tall and pushed the editor layout past
	# the window, so nothing could scroll. Give it a width to wrap at.
	_status.custom_minimum_size = Vector2(300, 0)
	add_child(_status)

	var urow := HBoxContainer.new()
	add_child(urow)
	var ul := Label.new()
	ul.text = "MCP URL"
	ul.custom_minimum_size = Vector2(80, 0)
	urow.add_child(ul)
	_url_label = LineEdit.new()
	_url_label.editable = false
	_url_label.select_all_on_focus = true
	_url_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	urow.add_child(_url_label)
	var ucopy := Button.new()
	ucopy.text = "Copy"
	ucopy.pressed.connect(func(): DisplayServer.clipboard_set(_url_label.text); _on_log("URL copied."))
	urow.add_child(ucopy)

	var hint := Label.new()
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	hint.text = "In Indus Cowork: Connectors > Add your own connector > paste the URL above. Indus runs in the cloud, so a 127.0.0.1 URL only works locally: for Indus to reach it, run a tunnel (e.g. cloudflared tunnel --url http://127.0.0.1:8765) and paste the https URL it prints, with /mcp on the end."
	hint.add_theme_color_override("font_color", Color(0.65, 0.65, 0.65))
	hint.custom_minimum_size = Vector2(300, 0)
	add_child(hint)

	_log = RichTextLabel.new()
	_log.bbcode_enabled = true
	_log.scroll_active = true
	_log.scroll_following = true
	_log.selection_enabled = true
	_log.custom_minimum_size = Vector2(0, 110)
	_log.size_flags_vertical = Control.SIZE_EXPAND_FILL
	add_child(_log)


func _load_config() -> void:
	var cf := ConfigFile.new()
	if cf.load(CONFIG_PATH) != OK:
		return
	_port_edit.text = str(cf.get_value("bridge", "port", 8765))
	_key_edit.text = str(cf.get_value("bridge", "key", ""))
	_edit_check.button_pressed = bool(cf.get_value("bridge", "allow_edit", true))
	_run_check.button_pressed = bool(cf.get_value("bridge", "allow_run", true))
	if _key_edit.text.strip_edges() == "":
		_key_edit.text = _new_key()


func _save_config() -> void:
	var cf := ConfigFile.new()
	cf.set_value("bridge", "port", int(_port_edit.text))
	cf.set_value("bridge", "key", _key_edit.text.strip_edges())
	cf.set_value("bridge", "allow_edit", _edit_check.button_pressed)
	cf.set_value("bridge", "allow_run", _run_check.button_pressed)
	cf.save(CONFIG_PATH)


func _apply_config() -> void:
	server.port = int(_port_edit.text) if _port_edit.text.is_valid_int() else 8765
	server.api_key = _key_edit.text.strip_edges()
	server.allow_edit = _edit_check.button_pressed
	server.allow_run = _run_check.button_pressed
	_url_label.text = "http://127.0.0.1:%d/mcp" % server.port


func _new_key() -> String:
	return Crypto.new().generate_random_bytes(18).hex_encode()


func _on_new_key() -> void:
	_key_edit.text = _new_key()
	_save_config()
	_on_log("New shared key generated. Restart the bridge and update the connector.")


func _on_start() -> void:
	if _key_edit.text.strip_edges() == "":
		_key_edit.text = _new_key()
	_apply_config()
	_save_config()
	if not server.start():
		_on_log("Could not listen on 127.0.0.1:%d (port in use?)." % server.port)
		return
	set_process(true)
	_refresh_status()
	# One press = everything you need on the clipboard: the URL, the shared
	# key and the Indus Cowork link, one per line.
	var url := _url_label.text
	var key := _key_edit.text.strip_edges()
	DisplayServer.clipboard_set(url + "\n" + key + "\n" + INDUS_URL)
	_on_log("Started. Copied to the clipboard (3 lines):")
	_on_log("  URL: " + url)
	_on_log("  Key: " + key)
	_on_log("  Indus Cowork: " + INDUS_URL)


func _on_stop() -> void:
	server.stop()
	set_process(false)
	_refresh_status()


func _refresh_status() -> void:
	var running: bool = server != null and server.is_running()
	_start_btn.disabled = running
	_stop_btn.disabled = not running
	_port_edit.editable = not running
	_key_edit.editable = not running
	_edit_check.disabled = running
	_run_check.disabled = running
	if running:
		_status.text = "Running on http://127.0.0.1:%d/mcp  (shared key required)" % server.port
	else:
		_status.text = "Stopped"


func _on_log(text: String) -> void:
	var esc := text.replace("[", "[lb]")
	_log.append_text("[color=#8a8a8a]" + esc + "[/color]\n")
