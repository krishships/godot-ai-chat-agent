@tool
extends RefCounted
## Minimal MCP (Model Context Protocol) server over Streamable HTTP on 127.0.0.1.
## Exposes the same Godot tools the AI Chat dock uses, so a remote MCP client
## (Indus Cowork "custom connector", Claude, etc.) can drive the editor.
##
## Rules enforced here:
##   - every request needs the shared key (Authorization: Bearer <key>) when a key is set
##   - optional switches: allow_edit (write tools), allow_run (run_scene)
##   - rate limit (requests per minute)
##   - tools.gd itself refuses paths outside res:// and the addon folder

signal log_line(text: String)

const ToolsScript = preload("res://addons/ai_chat/tools.gd")
const PROTOCOL_VERSION := "2025-06-18"

const EDIT_TOOLS := ["write_file", "create_node", "set_node_property", "delete_node", "attach_script", "save_scene", "open_scene"]
const RUN_TOOLS := ["run_scene"]

var plugin: EditorPlugin = null
var port := 8765
var api_key := ""
var allow_edit := true
var allow_run := true
var rate_limit_per_min := 60

var _tcp := TCPServer.new()
var _running := false
var _conns: Array = []
var _tools = null
var _tool_meta: Dictionary = {}
var _recent: Array = []


func is_running() -> bool:
	return _running


func start() -> bool:
	if _running:
		return true
	if _tcp.listen(port, "127.0.0.1") != OK:
		return false
	_tools = ToolsScript.new()
	_tools.plugin = plugin
	_tools.dock = null
	_index_tools()
	_running = true
	log_line.emit("Listening on http://127.0.0.1:%d/mcp" % port)
	return true


func stop() -> void:
	_running = false
	for st in _conns:
		if st["conn"] != null:
			st["conn"].disconnect_from_host()
	_conns.clear()
	if _tcp.is_listening():
		_tcp.stop()
	log_line.emit("Stopped.")


func _index_tools() -> void:
	_tool_meta.clear()
	for t in _tools.tool_schemas():
		var fn: Dictionary = t.get("function", {})
		var nm := str(fn.get("name", ""))
		if nm == "":
			continue
		var schema = fn.get("parameters", {})
		if not (schema is Dictionary) or schema.is_empty():
			schema = {"type": "object", "properties": {}}
		_tool_meta[nm] = {"description": str(fn.get("description", "")), "inputSchema": schema}


func _tool_allowed(tname: String) -> bool:
	if EDIT_TOOLS.has(tname):
		return allow_edit
	if RUN_TOOLS.has(tname):
		return allow_run
	return true


# ---------------------------------------------------------------------------
# Socket pump — call once per frame from the dock
# ---------------------------------------------------------------------------

func poll() -> void:
	if not _running:
		return
	while _tcp.is_connection_available():
		var c := _tcp.take_connection()
		c.poll()
		_conns.append({"conn": c, "buf": PackedByteArray(), "t0": Time.get_ticks_msec()})
	var i := _conns.size() - 1
	while i >= 0:
		var st: Dictionary = _conns[i]
		var c: StreamPeerTCP = st["conn"]
		c.poll()
		var avail := c.get_available_bytes()
		if avail > 0:
			var got = c.get_partial_data(avail)
			if got[0] == OK:
				st["buf"].append_array(got[1])
		var text: String = st["buf"].get_string_from_utf8()
		var sep := text.find("\r\n\r\n")
		if sep < 0:
			if Time.get_ticks_msec() - int(st["t0"]) > 5000:
				c.disconnect_from_host()
				_conns.remove_at(i)
			i -= 1
			continue
		var header_part := text.substr(0, sep)
		var content_length := 0
		for line in header_part.split("\r\n"):
			if line.to_lower().begins_with("content-length:"):
				content_length = int(line.split(":")[1].strip_edges())
		var body_bytes: PackedByteArray = st["buf"].slice(sep + 4)
		if body_bytes.size() < content_length:
			i -= 1
			continue
		var body := body_bytes.slice(0, content_length).get_string_from_utf8()
		_conns.remove_at(i)
		_handle_connection(c, header_part, body)
		i -= 1


# ---------------------------------------------------------------------------
# HTTP + JSON-RPC
# ---------------------------------------------------------------------------

func _http(code: int, reason: String, body: String, content_type := "application/json") -> PackedByteArray:
	var size := body.to_utf8_buffer().size()
	var head := "HTTP/1.1 %d %s\r\nContent-Type: %s\r\nContent-Length: %d\r\nConnection: close\r\n\r\n" % [code, reason, content_type, size]
	return (head + body).to_utf8_buffer()


func _handle_connection(c: StreamPeerTCP, header_part: String, body: String) -> void:
	var lines := header_part.split("\r\n")
	var req_line := lines[0].split(" ")
	var method := req_line[0] if req_line.size() > 0 else ""
	var path := req_line[1] if req_line.size() > 1 else ""
	var headers := {}
	for k in range(1, lines.size()):
		var idx := lines[k].find(":")
		if idx > 0:
			headers[lines[k].substr(0, idx).strip_edges().to_lower()] = lines[k].substr(idx + 1).strip_edges()

	if path == "/" and method == "GET":
		c.put_data(_http(200, "OK", "Godot MCP Bridge is running. POST JSON-RPC to /mcp", "text/plain"))
		c.disconnect_from_host()
		return
	if method != "POST":
		c.put_data(_http(405, "Method Not Allowed", "{\"error\":\"use POST /mcp\"}"))
		c.disconnect_from_host()
		return
	if api_key != "" and str(headers.get("authorization", "")) != "Bearer " + api_key:
		log_line.emit("401 unauthorized request")
		c.put_data(_http(401, "Unauthorized", "{\"error\":\"unauthorized\"}"))
		c.disconnect_from_host()
		return
	if not _rate_ok():
		c.put_data(_http(429, "Too Many Requests", "{\"error\":\"rate limit\"}"))
		c.disconnect_from_host()
		return
	var msg = JSON.parse_string(body)
	if msg is Dictionary:
		# Godot parses JSON numbers as float; JSON-RPC ids must echo back unchanged.
		var mid = msg.get("id", null)
		if mid is float and mid == floor(mid):
			msg["id"] = int(mid)
	if not (msg is Dictionary):
		c.put_data(_http(400, "Bad Request", "{\"error\":\"invalid JSON\"}"))
		c.disconnect_from_host()
		return
	var mname := str(msg.get("method", ""))
	if msg.get("id", null) == null:
		# notification (notifications/initialized, notifications/cancelled): accept, no reply
		log_line.emit("notify " + mname)
		c.put_data("HTTP/1.1 202 Accepted\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".to_utf8_buffer())
		c.disconnect_from_host()
		return
	var resp: Dictionary = await _dispatch(msg)
	c.put_data(_http(200, "OK", JSON.stringify(resp)))
	c.disconnect_from_host()


func _rate_ok() -> bool:
	var now := Time.get_ticks_msec()
	while _recent.size() > 0 and now - int(_recent[0]) > 60000:
		_recent.pop_front()
	if _recent.size() >= rate_limit_per_min:
		return false
	_recent.append(now)
	return true


func _ok(id, result: Dictionary) -> Dictionary:
	return {"jsonrpc": "2.0", "id": id, "result": result}


func _err(id, code: int, message: String) -> Dictionary:
	return {"jsonrpc": "2.0", "id": id, "error": {"code": code, "message": message}}


func _dispatch(msg: Dictionary) -> Dictionary:
	var id = msg.get("id")
	var method := str(msg.get("method", ""))
	var params: Dictionary = {}
	if msg.get("params") is Dictionary:
		params = msg["params"]
	match method:
		"initialize":
			var pv := str(params.get("protocolVersion", PROTOCOL_VERSION))
			if pv == "":
				pv = PROTOCOL_VERSION
			log_line.emit("initialize (protocol %s)" % pv)
			return _ok(id, {
				"protocolVersion": pv,
				"capabilities": {"tools": {}},
				"serverInfo": {"name": "godot-mcp-bridge", "version": "0.1.0"},
			})
		"ping":
			return _ok(id, {})
		"tools/list":
			var arr: Array = []
			for k in _tool_meta.keys():
				arr.append({"name": k, "description": _tool_meta[k]["description"], "inputSchema": _tool_meta[k]["inputSchema"]})
			log_line.emit("tools/list -> %d tools" % arr.size())
			return _ok(id, {"tools": arr})
		"tools/call":
			var tname := str(params.get("name", ""))
			var args = params.get("arguments", {})
			if not (args is Dictionary):
				args = {}
			if not _tool_meta.has(tname):
				return _err(id, -32602, "Unknown tool: " + tname)
			if not _tool_allowed(tname):
				log_line.emit("blocked: " + tname)
				return _ok(id, {"content": [{"type": "text", "text": "Blocked: tool '" + tname + "' is switched off in the Godot MCP Bridge settings."}], "isError": true})
			log_line.emit("call " + tname + " " + JSON.stringify(args).substr(0, 200))
			var text := str(await _tools.call_tool(tname, args))
			log_line.emit("  -> " + text.substr(0, 300).replace("\n", " "))
			return _ok(id, {"content": [{"type": "text", "text": text}], "isError": false})
		_:
			return _err(id, -32601, "Method not found: " + method)
