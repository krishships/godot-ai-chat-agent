@tool
extends RefCounted
## Agent loop: sends the chat history + tool schemas to an OpenAI-compatible
## /chat/completions endpoint, runs the requested tools, feeds results back.

signal entry(role: String, text: String)
signal busy_changed(is_busy: bool)

const SETTINGS_PATH := "user://ai_chat_agent.cfg"
const MAX_HISTORY_CHARS := 300000
## Room for reasoning plus a whole file in one write_file call.
const MAX_OUTPUT_TOKENS := 16384
## Stop the run when the same call gives the same answer this many times.
const MAX_SAME_CALL := 4
const MAX_NUDGES := 3
const AUTO_TAG := "[automatic check]"

var api_base_url := "https://api.sarvam.ai/v2"
var api_key := ""
var model := "sarvam-105b"
var temperature := 0.2
var max_steps := 60
var send_screenshots := false
var hf_token := ""
var hf_space := "stabilityai/TripoSR"
var blender_path := ""

var http: HTTPRequest = null
var tools = null
var history: Array = []
var busy := false
var stop_requested := false
var _seen: Dictionary = {}


func _init() -> void:
	load_settings()


func load_settings() -> void:
	var cf := ConfigFile.new()
	if cf.load(SETTINGS_PATH) != OK:
		# No settings saved on this machine yet: use the project's default
		# settings file (res://ai_chat_agent.cfg) if it has one.
		if cf.load("res://ai_chat_agent.cfg") != OK:
			return
	api_base_url = str(cf.get_value("api", "base_url", api_base_url))
	api_key = str(cf.get_value("api", "key", api_key))
	model = str(cf.get_value("api", "model", model))
	temperature = float(cf.get_value("api", "temperature", temperature))
	max_steps = int(cf.get_value("api", "max_steps", max_steps))
	send_screenshots = bool(cf.get_value("api", "send_screenshots", send_screenshots))
	hf_token = str(cf.get_value("api", "hf_token", hf_token))
	hf_space = str(cf.get_value("api", "hf_space", hf_space))
	blender_path = str(cf.get_value("api", "blender_path", blender_path))


func save_settings() -> void:
	var cf := ConfigFile.new()
	cf.set_value("api", "base_url", api_base_url)
	cf.set_value("api", "key", api_key)
	cf.set_value("api", "model", model)
	cf.set_value("api", "temperature", temperature)
	cf.set_value("api", "max_steps", max_steps)
	cf.set_value("api", "send_screenshots", send_screenshots)
	cf.set_value("api", "hf_token", hf_token)
	cf.set_value("api", "hf_space", hf_space)
	cf.set_value("api", "blender_path", blender_path)
	cf.save(SETTINGS_PATH)


func clear_history() -> void:
	history.clear()


## Called from the UI. Runs the whole agent turn (several model round-trips).
func send_user_message(text: String) -> void:
	if busy:
		return
	busy = true
	stop_requested = false
	busy_changed.emit(true)
	history.append({"role": "user", "content": text})
	entry.emit("user", text)
	await _run()
	busy = false
	busy_changed.emit(false)


func _run() -> void:
	_seen.clear()
	if tools.has_method("new_turn"):
		tools.new_turn()
	var nudges := 0
	var step := 0
	while step < max_steps:
		if stop_requested:
			entry.emit("system", "Stopped by user.")
			return
		var reply = await _chat()
		if reply == null:
			return
		var msg: Dictionary = reply["choices"][0]["message"]
		var content = msg.get("content")
		if content == null:
			content = ""
		var calls: Array = []
		if msg.get("tool_calls") != null:
			calls = msg["tool_calls"]
		var cut_off := str(reply["choices"][0].get("finish_reason", "")) == "length"
		# A cut-off call has broken JSON in it. Keep a valid copy in the history,
		# or the API can reject every request after this one.
		var bad_args: Dictionary = {}
		for i in calls.size():
			var f: Dictionary = calls[i].get("function", {})
			var a := str(f.get("arguments", ""))
			var j := JSON.new()
			if a.strip_edges() != "" and not (j.parse(a) == OK and j.data is Dictionary):
				bad_args[str(calls[i].get("id", ""))] = true
				f["arguments"] = "{}"
		var assistant: Dictionary = {"role": "assistant", "content": str(content)}
		if calls.size() > 0:
			assistant["tool_calls"] = calls
		history.append(assistant)
		if str(content).strip_edges() != "":
			entry.emit("assistant", str(content))
		if calls.is_empty():
			if cut_off:
				entry.emit("system", "The reply hit the output limit and was cut off. Send 'continue'.")
				return
			var problems := ""
			if tools.has_method("open_problems"):
				problems = tools.open_problems()
			if problems == "":
				return
			if nudges >= MAX_NUDGES:
				entry.emit("system", "Still broken:\n" + problems)
				return
			nudges += 1
			step += 1
			entry.emit("system", "Not done yet, sending the problems back to the model:\n" + problems)
			history.append({"role": "user", "content": AUTO_TAG + " You are not done. Fix these first, then run_scene:\n" + problems})
			continue
		var looping := ""
		for call in calls:
			var call_id := str(call.get("id", ""))
			if stop_requested:
				history.append({"role": "tool", "tool_call_id": call_id, "content": "Cancelled by the user."})
				continue
			var fn: Dictionary = call.get("function", {})
			var fname := str(fn.get("name", ""))
			var raw_args := str(fn.get("arguments", ""))
			var parsed: Dictionary = {}
			if raw_args.strip_edges() != "":
				var p = JSON.parse_string(raw_args)
				if p is Dictionary:
					parsed = p
			entry.emit("tool", "> " + fname + "(" + _clip(raw_args, 400) + ")")
			var result := ""
			if bad_args.has(call_id):
				result = "Error: the arguments of " + fname + " were not valid JSON"
				if cut_off:
					result += " because the reply was cut off. Send less at once: a shorter file, or split it into two scripts."
				else:
					result += ". Send them again as one valid JSON object, with newlines and quotes escaped."
			else:
				result = str(await tools.call_tool(fname, parsed))
			var ids := RegEx.create_from_string("gdscript://-?[0-9]+(\\.gd)?")
			result = ids.sub(result, "snippet", true)
			# The same error again counts even if the code was changed a little.
			var sig := fname + "|" + ("" if result.begins_with("Error") else raw_args) + "|" + result
			var times := int(_seen.get(sig, 0)) + 1
			# A real change to the project makes older answers stale.
			if times == 1 and not result.begins_with("Error") and fname in ["write_file", "create_node", "set_node_property", "delete_node", "attach_script", "set_project_setting", "run_editor_script"]:
				_seen.clear()
			_seen[sig] = times
			if times >= MAX_SAME_CALL:
				looping = fname
			elif times >= 2:
				result += "\n[You have called " + fname + " " + str(times) + " times and got the same answer. Stop repeating it. Read the error text, change something, or call godot_api to check the exact name.]"
			entry.emit("tool", _clip(result, 1500))
			history.append({"role": "tool", "tool_call_id": call_id, "content": result})
			if send_screenshots and tools.last_images.size() > 0:
				for img_path in tools.last_images:
					_attach_image(img_path)
				tools.last_images.clear()
		if looping != "":
			entry.emit("system", "Stopped: the model kept repeating " + looping + " with the same result. Tell it what to try instead.")
			return
		step += 1
	if step >= max_steps:
		entry.emit("system", "Reached the step limit (%d). Send another message to continue." % max_steps)


func _attach_image(path: String) -> void:
	var img := Image.new()
	if img.load(path) != OK:
		return
	var bytes := img.save_png_to_buffer()
	var b64 := Marshalls.raw_to_base64(bytes)
	history.append({
		"role": "user",
		"content": [
			{"type": "text", "text": "Screenshot of the running game from the playtest above:"},
			{"type": "image_url", "image_url": {"url": "data:image/png;base64," + b64}},
		],
	})


func _messages_for_request() -> Array:
	var out: Array = [{"role": "system", "content": tools.system_prompt()}]
	out.append_array(history)
	return out


func _chat() -> Variant:
	if http == null:
		entry.emit("error", "No HTTPRequest node attached to the agent.")
		return null
	if api_base_url.strip_edges() == "":
		entry.emit("error", "Set the API base URL in Settings first.")
		return null
	if api_key.strip_edges() == "":
		entry.emit("error", "Set your API key in Settings first.")
		return null
	var body := {
		"model": model,
		"messages": _messages_for_request(),
		"tools": tools.tool_schemas(),
		"tool_choice": "auto",
		"temperature": temperature,
		"max_tokens": MAX_OUTPUT_TOKENS,
	}
	# More thinking gives noticeably more careful code on Sarvam.
	if model == "sarvam-105b":
		body["reasoning_effort"] = "high"
	var url := api_base_url.strip_edges().rstrip("/") + "/chat/completions"
	var headers := [
		"Content-Type: application/json",
		"Authorization: Bearer " + api_key.strip_edges(),
		"api-subscription-key: " + api_key.strip_edges(),
	]
	var payload := JSON.stringify(body)
	if payload.length() > MAX_HISTORY_CHARS:
		_trim_history()
		body["messages"] = _messages_for_request()
		payload = JSON.stringify(body)
	var res: Array = []
	for attempt in 3:
		# Other tools share this node and change the timeout.
		http.timeout = 240.0
		var err := http.request(url, headers, HTTPClient.METHOD_POST, payload)
		if err != OK:
			entry.emit("error", "Could not start the request: " + error_string(err))
			return null
		res = await http.request_completed
		var status: int = res[1]
		if attempt == 2 or stop_requested or not (status == 429 or status >= 500):
			break
		entry.emit("system", "API busy (HTTP %d), retrying..." % status)
		await http.get_tree().create_timer(3.0 * (attempt + 1)).timeout
	var result_code: int = res[0]
	var code: int = res[1]
	var raw: PackedByteArray = res[3]
	var text := raw.get_string_from_utf8()
	if result_code != HTTPRequest.RESULT_SUCCESS:
		entry.emit("error", "Request failed (network): result code %d. %s" % [result_code, _clip(text, 500)])
		return null
	if code < 200 or code >= 300:
		entry.emit("error", "API returned HTTP %d: %s" % [code, _clip(text, 1500)])
		return null
	var parsed = JSON.parse_string(text)
	if not (parsed is Dictionary) or not parsed.has("choices") or parsed["choices"].size() == 0:
		entry.emit("error", "Unexpected API response: " + _clip(text, 1000))
		return null
	return parsed


func _trim_history() -> void:
	# 1. Shorten old tool output. 2. If still too big, drop whole old requests.
	# The latest request from the user is always kept.
	for i in maxi(0, history.size() - 6):
		var m: Dictionary = history[i]
		if m.get("role", "") == "tool":
			m["content"] = _clip(str(m.get("content", "")), 500)
		elif m.get("content") is Array:
			m["content"] = "(old screenshot removed)"
	while JSON.stringify(history).length() > MAX_HISTORY_CHARS:
		var next := -1
		for i in range(1, history.size()):
			if history[i].get("role", "") == "user" and history[i].get("content") is String and not history[i]["content"].begins_with(AUTO_TAG):
				next = i
				break
		if next < 0:
			break
		history = history.slice(next)
	entry.emit("system", "Trimmed old history to stay under the request size limit.")


func _clip(s: String, n: int) -> String:
	if s.length() <= n:
		return s
	return s.substr(0, n) + " ...[truncated]"
