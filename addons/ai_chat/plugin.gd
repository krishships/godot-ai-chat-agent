@tool
extends EditorPlugin

const ChatDock = preload("res://addons/ai_chat/chat_dock.gd")

var _dock: Control = null


func _enter_tree() -> void:
	_dock = ChatDock.new()
	_dock.name = "AIChatDock"
	_dock.plugin = self
	add_control_to_dock(DOCK_SLOT_RIGHT_UL, _dock)


func _exit_tree() -> void:
	if is_instance_valid(_dock):
		remove_control_from_docks(_dock)
		_dock.queue_free()
	_dock = null
