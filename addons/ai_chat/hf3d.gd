@tool
extends RefCounted
## Image → 3D model through a Hugging Face Space (its Gradio HTTP API).
##
## Free to use: a public Space runs on Hugging Face's ZeroGPU pool. A free HF
## token is strongly recommended — anonymous callers share a tiny daily quota
## (about 2 minutes of GPU time) and often hit "exceeded your ZeroGPU runs limit".
##
## Flow: upload the image -> read /gradio_api/info -> call the endpoint ->
## read the result (SSE) -> download the .glb -> save it into res://models/.

const DEFAULT_SPACE := "stabilityai/TripoSR"
const IMAGE_HINTS := ["image", "img", "photo", "picture", "input", "file"]

var http: HTTPRequest = null
var token := ""
var space := DEFAULT_SPACE
var base_url_override := ""   # used by tests


func _base() -> String:
	if base_url_override != "":
		return base_url_override
	return "https://" + space.strip_edges().to_lower().replace("/", "-") + ".hf.space"


func _auth_headers() -> Array:
	var h: Array = []
	var t := token.strip_edges()
	if t != "":
		h.append("X-HF-Authorization: Bearer " + t)
		h.append("Authorization: Bearer " + t)
	return h


func _send(url: String, method: int, body: PackedByteArray, headers: Array) -> Dictionary:
	if http == null:
		return {"code": 0, "text": "", "error": "no HTTPRequest node"}
	http.timeout = 300.0
	var err := http.request_raw(url, headers, method, body)
	if err != OK:
		return {"code": 0, "text": "", "error": "could not start request (" + error_string(err) + ")"}
	var res: Array = await http.request_completed
	var result_code: int = res[0]
	var code: int = res[1]
	var text: String = (res[3] as PackedByteArray).get_string_from_utf8()
	if result_code != HTTPRequest.RESULT_SUCCESS:
		return {"code": code, "text": text, "error": "network error (result %d)" % result_code}
	return {"code": code, "text": text, "error": "" if (code >= 200 and code < 300) else "HTTP %d" % code}


func _upload(base: String, bytes: PackedByteArray, fname: String) -> Dictionary:
	var boundary := "----aichatboundary" + str(Time.get_ticks_usec())
	var body := PackedByteArray()
	body.append_array(("--" + boundary + "\r\nContent-Disposition: form-data; name=\"files\"; filename=\"" + fname + "\"\r\nContent-Type: application/octet-stream\r\n\r\n").to_utf8_buffer())
	body.append_array(bytes)
	body.append_array(("\r\n--" + boundary + "--\r\n").to_utf8_buffer())
	var headers := _auth_headers()
	headers.append("Content-Type: multipart/form-data; boundary=" + boundary)
	var r := await _send(base + "/gradio_api/upload", HTTPClient.METHOD_POST, body, headers)
	if r["error"] != "":
		return {"error": r["error"], "text": r["text"]}
	var parsed = JSON.parse_string(r["text"])
	if parsed is Array and parsed.size() > 0 and str(parsed[0]) != "":
		return {"path": str(parsed[0])}
	return {"error": "unexpected upload reply", "text": r["text"]}


func _info(base: String) -> Dictionary:
	var headers := _auth_headers()
	headers.append("Accept: application/json")
	var r := await _send(base + "/gradio_api/info", HTTPClient.METHOD_GET, PackedByteArray(), headers)
	if r["error"] != "":
		return {"error": r["error"], "text": r["text"]}
	var parsed = JSON.parse_string(r["text"])
	if not (parsed is Dictionary) or not parsed.has("named_endpoints"):
		return {"error": "no named_endpoints in /gradio_api/info", "text": r["text"]}
	var endpoints: Dictionary = parsed["named_endpoints"]
	if endpoints.is_empty():
		return {"error": "the Space exposes no named API endpoint", "text": ""}
	var ep_name := ""
	var image_param := ""
	var ep_keys: Array = endpoints.keys()
	if ep_keys.has("/predict"):
		ep_name = "/predict"
	else:
		ep_name = str(ep_keys[0])
	var ep: Dictionary = endpoints[ep_name]
	var params: Array = ep.get("parameters", []) if ep.get("parameters") is Array else []
	for p in params:
		if not (p is Dictionary):
			continue
		var pn := str(p.get("parameter_name", ""))
		if pn == "":
			continue
		if str(p.get("component", "")).to_lower() == "image":
			image_param = pn
			break
		var low := pn.to_lower()
		for h in IMAGE_HINTS:
			if low.find(h) >= 0:
				image_param = pn
				break
		if image_param != "":
			break
	if image_param == "" and params.size() > 0 and params[0] is Dictionary:
		image_param = str(params[0].get("parameter_name", ""))
	if image_param == "":
		return {"error": "could not find an image parameter in " + ep_name}
	return {"endpoint": ep_name.trim_prefix("/"), "param": image_param}


func _extract_file_urls(text: String) -> Array:
	# Result arrives as Server-Sent Events; look for the complete event's data line.
	var urls: Array = []
	var lines := text.split("\n")
	for i in lines.size():
		var line := lines[i].strip_edges()
		if not line.begins_with("data:"):
			continue
		var data := line.substr(5).strip_edges()
		if data == "" or data == "null":
			continue
		var parsed = JSON.parse_string(data)
		if parsed == null:
			continue
		_collect_urls(parsed, urls)
	return urls


func _collect_urls(v, urls: Array) -> void:
	if v is Dictionary:
		if v.has("url") and str(v["url"]) != "":
			urls.append(str(v["url"]))
		elif v.has("path") and str(v["path"]) != "":
			urls.append(str(v["path"]))
		for k in v.keys():
			if k != "url" and k != "path":
				_collect_urls(v[k], urls)
	elif v is Array:
		for item in v:
			_collect_urls(item, urls)


## Runs the whole flow. Returns {"ok", "text", "file"}.
func generate(image_path: String) -> Dictionary:
	var out := {"ok": false, "text": "", "file": ""}
	if not FileAccess.file_exists(image_path):
		out["text"] = "Error: image not found: " + image_path
		return out
	var bytes := FileAccess.get_file_as_bytes(image_path)
	var fname := image_path.get_file()
	var base := _base()

	var up := await _upload(base, bytes, fname)
	if up.has("error"):
		out["text"] = "Error: uploading the image to the Space failed: %s %s" % [str(up["error"]), str(up.get("text", "")).substr(0, 300)]
		return out
	var server_path := str(up["path"])

	var meta := await _info(base)
	if meta.has("error"):
		out["text"] = "Error: could not read the Space's API info: " + str(meta["error"])
		return out
	var endpoint := str(meta["endpoint"])
	var param := str(meta["param"])

	var file_data := {"path": server_path, "meta": {"_type": "gradio.FileData"}, "orig_name": fname}
	var payload := JSON.stringify({param: file_data})
	var headers := _auth_headers()
	headers.append("Content-Type: application/json")
	headers.append("Accept: application/json")
	var call := await _send(base + "/gradio_api/call/v2/" + endpoint, HTTPClient.METHOD_POST, payload.to_utf8_buffer(), headers)
	if call["error"] != "":
		# fall back to the classic positional API: {"data": [...]}
		var payload2 := JSON.stringify({"data": [file_data]})
		call = await _send(base + "/gradio_api/call/" + endpoint, HTTPClient.METHOD_POST, payload2.to_utf8_buffer(), headers)
		if call["error"] != "":
			out["text"] = "Error: starting the generation failed: %s %s" % [str(call["error"]), str(call["text"]).substr(0, 300)]
			return out
	var cj = JSON.parse_string(call["text"])
	if not (cj is Dictionary) or not cj.has("event_id"):
		out["text"] = "Error: the Space did not return an event id: " + str(call["text"]).substr(0, 300)
		return out
	var event_id := str(cj["event_id"])

	var poll_headers := _auth_headers()
	poll_headers.append("Accept: text/event-stream")
	var poll := await _send(base + "/gradio_api/call/" + endpoint + "/" + event_id, HTTPClient.METHOD_GET, PackedByteArray(), poll_headers)
	if poll["error"] != "":
		out["text"] = "Error: waiting for the result failed: %s %s" % [str(poll["error"]), str(poll["text"]).substr(0, 300)]
		return out
	var urls := _extract_file_urls(poll["text"])
	var file_url := ""
	for u in urls:
		var lu := str(u).to_lower()
		if lu.ends_with(".glb") or lu.ends_with(".gltf") or lu.ends_with(".obj") or lu.ends_with(".zip"):
			file_url = str(u)
			break
	if file_url == "" and urls.size() > 0:
		file_url = str(urls[0])
	if file_url == "":
		out["text"] = "Error: the Space finished but returned no file. Reply: " + str(poll["text"]).substr(0, 400)
		return out
	if file_url.begins_with("/"):
		file_url = base + file_url
	# download
	var raw := await _download_bytes(file_url)
	if raw.size() == 0:
		out["text"] = "Error: downloading the model failed or the file was empty."
		return out
	var ext := file_url.get_extension().to_lower()
	if ext == "" or ext.length() > 5:
		ext = "glb"
	var model_name := fname.get_basename().validate_filename() + "." + ext
	var dir := "res://models"
	if not DirAccess.dir_exists_absolute(dir):
		DirAccess.make_dir_recursive_absolute(dir)
	var res_path := dir.path_join(model_name)
	var f := FileAccess.open(res_path, FileAccess.WRITE)
	if f == null:
		out["text"] = "Error: could not write " + res_path + " (" + error_string(FileAccess.get_open_error()) + ")"
		return out
	f.store_buffer(raw)
	f.close()
	var fs := EditorInterface.get_resource_filesystem()
	if fs != null:
		fs.update_file(res_path)
	out["ok"] = true
	out["file"] = res_path
	out["text"] = "Generated a 3D model from %s via the Hugging Face Space '%s' and saved it to %s (%d bytes). To use it: create a MeshInstance3D in a scene and set its mesh to that .glb (or ask me to place it)." % [image_path, space, res_path, raw.size()]
	return out


func _download_bytes(url: String) -> PackedByteArray:
	if http == null:
		return PackedByteArray()
	var err := http.request_raw(url, _auth_headers(), HTTPClient.METHOD_GET, PackedByteArray())
	if err != OK:
		return PackedByteArray()
	var res: Array = await http.request_completed
	if int(res[0]) != HTTPRequest.RESULT_SUCCESS or int(res[1]) < 200 or int(res[1]) >= 300:
		return PackedByteArray()
	return res[3]
