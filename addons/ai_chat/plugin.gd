@tool
extends EditorPlugin

const ChatDock = preload("res://addons/ai_chat/chat_dock.gd")
const DebugErrors = preload("res://addons/ai_chat/debug_errors.gd")

var _dock: Control = null
var _debugger_plugin = null


func _enter_tree() -> void:
	_dock = ChatDock.new()
	_dock.name = "AIChatDock"
	_dock.plugin = self
	if _on_phone():
		# A side dock is hard to reach on a phone: make the chat a full screen
		# tab at the top, and open it when the editor starts.
		_dock.size_flags_vertical = Control.SIZE_EXPAND_FILL
		EditorInterface.get_editor_main_screen().add_child(_dock)
		_dock.visible = false
		get_tree().create_timer(2.0).timeout.connect(_open_chat)
	else:
		add_control_to_dock(DOCK_SLOT_RIGHT_UL, _dock)
	_debugger_plugin = DebugErrors.new()
	if _dock.error_log != null:
		_debugger_plugin.entries = _dock.error_log.entries
	add_debugger_plugin(_debugger_plugin)


func _exit_tree() -> void:
	if _debugger_plugin != null:
		remove_debugger_plugin(_debugger_plugin)
		_debugger_plugin = null
	if is_instance_valid(_dock):
		if not _on_phone():
			remove_control_from_docks(_dock)
		_dock.queue_free()
	_dock = null


func _on_phone() -> bool:
	return OS.has_feature("mobile") or OS.get_environment("AI_CHAT_PHONE") == "1"


func _open_chat() -> void:
	EditorInterface.set_main_screen_editor("AI Chat")


func _has_main_screen() -> bool:
	return _on_phone()


func _get_plugin_name() -> String:
	return "AI Chat"


func _get_plugin_icon() -> Texture2D:
	return EditorInterface.get_editor_theme().get_icon("Script", "EditorIcons")


func _make_visible(visible: bool) -> void:
	if not _on_phone() or not is_instance_valid(_dock):
		return
	_dock.visible = visible
