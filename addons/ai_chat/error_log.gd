@tool
extends RefCounted
## Captures the errors the Godot editor logs (script parse errors, runtime
## errors, failed loads) so the agent can read them with get_editor_errors.
##
## Uses the Logger class added in Godot 4.5 (OS.add_logger). On older versions
## install() returns false and nothing is captured.
## The Logger subclass is built at runtime from source so this file still
## parses on Godot 4.2-4.4, where the Logger class does not exist.

const MAX_ENTRIES := 200

var entries: Array = []
var messages: Array = []
var _logger = null
var _registered := false


func install() -> bool:
	if _registered:
		return true
	if not ClassDB.class_exists("Logger"):
		return false
	if not OS.has_method("add_logger"):
		return false
	var src := "extends Logger\n"
	src += "var entries: Array = []\n"
	src += "var messages: Array = []\n"
	src += "func _log_error(function: String, file: String, line: int, code: String, rationale: String, editor_notify: bool, error_type: int, script_backtraces: Array) -> void:\n"
	src += "\tvar text := rationale\n"
	src += "\tif text == \"\":\n"
	src += "\t\ttext = code\n"
	src += "\tif text == \"\":\n"
	src += "\t\treturn\n"
	src += "\tif file != \"\":\n"
	src += "\t\ttext += \"  (\" + file + \":\" + str(line) + \")\"\n"
	src += "\tentries.append(text)\n"
	src += "\tif entries.size() > 200:\n"
	src += "\t\tentries.pop_front()\n"
	src += "func _log_message(message: String, error: bool) -> void:\n"
	src += "\tif error:\n"
	src += "\t\tentries.append(message)\n"
	src += "\t\tif entries.size() > 200:\n"
	src += "\t\t\tentries.pop_front()\n"
	src += "\telse:\n"
	src += "\t\tmessages.append(message)\n"
	src += "\t\tif messages.size() > 400:\n"
	src += "\t\t\tmessages.pop_front()\n"
	var gd := GDScript.new()
	gd.source_code = src
	if gd.reload() != OK:
		return false
	var obj = gd.new()
	if obj == null:
		return false
	obj.entries = entries
	obj.messages = messages
	OS.call("add_logger", obj)   # dynamic call: keeps this file compilable on Godot < 4.5
	_logger = obj
	_registered = true
	return true


func clear() -> void:
	entries.clear()
	messages.clear()
