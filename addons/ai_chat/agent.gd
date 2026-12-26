@tool
extends RefCounted
## Agent loop: sends the chat history + tool schemas to an OpenAI-compatible
## /chat/completions endpoint, runs the requested tools, feeds results back.

signal entry(role: String, text: String)
signal busy_changed(is_busy: bool)

const SETTINGS_PATH := "user://ai_chat_agent.cfg"
const MAX_HISTORY_CHARS := 600000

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
var _last_sig := ""
var _last_result := ""
var _repeat_count := 0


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
		var assistant: Dictionary = {"role": "assistant", "content": str(content)}
		if calls.size() > 0:
			assistant["tool_calls"] = calls
		history.append(assistant)
		if str(content).strip_edges() != "":
			entry.emit("assistant", str(content))
		if calls.is_empty():
			return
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
			var result := str(await tools.call_tool(fname, parsed))
			var sig := fname + "|" + raw_args
			if sig == _last_sig and result == _last_result:
				_repeat_count += 1
			else:
				_repeat_count = 0
			_last_sig = sig
			_last_result = result
			if _repeat_count >= 1:
				result += "\n[You have now called " + fname + " with the same arguments " + str(_repeat_count + 1) + " times and got the same answer. Stop repeating it. Read the error text, change something, or call godot_api to check the exact name.]"
			entry.emit("tool", _clip(result, 1500))
			history.append({"role": "tool", "tool_call_id": call_id, "content": result})
			if send_screenshots and tools.last_images.size() > 0:
				for img_path in tools.last_images:
					_attach_image(img_path)
				tools.last_images.clear()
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
	}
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
	var err := http.request(url, headers, HTTPClient.METHOD_POST, payload)
	if err != OK:
		entry.emit("error", "Could not start the request: " + error_string(err))
		return null
	var res: Array = await http.request_completed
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
	# Drop the oldest user/assistant turns, keeping the newest few.
	while history.size() > 4:
		history.pop_front()
		while history.size() > 0 and history[0].get("role", "") == "tool":
			history.pop_front()
		entry.emit("system", "Trimmed old history to stay under the request size limit.")


func _clip(s: String, n: int) -> String:
	if s.length() <= n:
		return s
	return s.substr(0, n) + " ...[truncated]"
