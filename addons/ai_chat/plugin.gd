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
		remove_control_from_docks(_dock)
		_dock.queue_free()
	_dock = null
