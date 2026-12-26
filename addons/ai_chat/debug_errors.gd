@tool
extends EditorDebuggerPlugin
## Captures the errors the running game sends to the editor's Debugger panel.
##
## The editor's own logger (error_log.gd) only sees what the editor process
## logs. Errors raised by the running game go to the Debugger instead, as the
## "error" message of the debugger protocol. This plugin listens to the
## ScriptEditorDebugger "debug_data" signal and appends those errors to the
## same array get_editor_errors reads, so the agent can see them too.

var entries: Array = []

var _hooked: Array = []


func _setup_session(session_id: int) -> void:
	var session := get_session(session_id)
	if session == null:
		return
	# add_session_tab needs a Control; its parent chain leads to the
	# ScriptEditorDebugger node that emits debug_data.
	var tab := Control.new()
	tab.name = "AI Chat errors"
	session.add_session_tab(tab)
	var node: Node = tab.get_parent()
	for i in range(4):
		if node == null:
			break
		if node.has_signal("debug_data"):
			if not node.is_connected("debug_data", _on_debug_data):
				node.connect("debug_data", _on_debug_data)
				_hooked.append(node)
			break
		node = node.get_parent()


func _on_debug_data(message: String, data: Array) -> void:
	if message != "error" or data.is_empty():
		return
	# Godot 4.8 sends the error fields as the data array itself; older
	# versions wrapped them in data[0].
	var err = data
	if err[0] is Array:
		err = err[0]
	if err.size() < 10:
		return
	# wire format: hr, min, sec, msec, source_file, source_func, source_line,
	# error, error_descr, warning, stack size, ...
	var source_file := str(err[4])
	var source_func := str(err[5])
	var source_line := str(err[6])
	var condition := str(err[7])
	var description := str(err[8])
	var is_warning := bool(err[9])
	var text := description if description != "" else condition
	if is_warning:
		text = "warning: " + text
	if source_func != "":
		text = source_func + ": " + text
	if source_file != "":
		text += "  (" + source_file + ":" + source_line + ")"
	entries.append(text)
	if entries.size() > 200:
		entries.pop_front()
