@tool
extends Node
## Speak instead of typing: records the microphone and sends it to Sarvam
## speech-to-text. One take is limited to 30 seconds by the API.

signal transcribed(text: String)
signal failed(message: String)
signal state_changed(state: String)   # "idle", "recording", "working"

const BUS := "AIChatMic"
const MAX_SECONDS := 29.0

var url := "https://api.sarvam.ai/speech-to-text"
var recording := false

var _key := ""
var _player: AudioStreamPlayer = null
var _effect: AudioEffectRecord = null
var _http: HTTPRequest = null
var _take := 0


func start(api_key: String) -> void:
	if recording:
		return
	_key = api_key.strip_edges()
	if _key == "":
		failed.emit("Set your Sarvam API key in Settings first.")
		return
	if OS.get_name() == "Android" and not OS.request_permission("RECORD_AUDIO"):
		failed.emit("Allow the microphone for Godot, then tap Speak again.")
		return
	if not bool(ProjectSettings.get_setting("audio/driver/enable_input", false)):
		ProjectSettings.set_setting("audio/driver/enable_input", true)
		ProjectSettings.save()
	_drop_bus()
	AudioServer.add_bus()
	var bus := AudioServer.bus_count - 1
	AudioServer.set_bus_name(bus, BUS)
	AudioServer.set_bus_mute(bus, true)   # record it, do not play it back
	_effect = AudioEffectRecord.new()
	AudioServer.add_bus_effect(bus, _effect)
	_player = AudioStreamPlayer.new()
	_player.stream = AudioStreamMicrophone.new()
	_player.bus = BUS
	add_child(_player)
	_player.play()
	_effect.set_recording_active(true)
	recording = true
	state_changed.emit("recording")
	_take += 1
	var take := _take
	await get_tree().create_timer(MAX_SECONDS).timeout
	if recording and take == _take:
		stop()


func stop() -> void:
	if not recording:
		return
	recording = false
	_effect.set_recording_active(false)
	var wav := _effect.get_recording()
	_player.stop()
	_player.queue_free()
	_drop_bus()
	if wav == null or wav.data.count(0) == wav.data.size():
		_fail("The microphone gave only silence. Check the mic permission, then restart Godot once.")
		return
	var path := "user://ai_chat_voice.wav"
	if wav.save_to_wav(path) != OK:
		_fail("Could not save the recording.")
		return
	await send(FileAccess.get_file_as_bytes(path))


func send(audio: PackedByteArray) -> void:
	state_changed.emit("working")
	if _http == null:
		_http = HTTPRequest.new()
		_http.timeout = 60.0
		add_child(_http)
	var edge := "----godotaichat"
	var body := PackedByteArray()
	var fields := {"model": "saaras:v3", "mode": "codemix", "language_code": "unknown"}
	for field in fields:
		body.append_array(("--%s\r\nContent-Disposition: form-data; name=\"%s\"\r\n\r\n%s\r\n" % [edge, field, fields[field]]).to_utf8_buffer())
	body.append_array(("--%s\r\nContent-Disposition: form-data; name=\"file\"; filename=\"voice.wav\"\r\nContent-Type: audio/wav\r\n\r\n" % edge).to_utf8_buffer())
	body.append_array(audio)
	body.append_array(("\r\n--%s--\r\n" % edge).to_utf8_buffer())
	var headers := ["api-subscription-key: " + _key, "Content-Type: multipart/form-data; boundary=" + edge]
	if _http.request_raw(url, headers, HTTPClient.METHOD_POST, body) != OK:
		_fail("Could not start the speech request.")
		return
	var res: Array = await _http.request_completed
	var reply := (res[3] as PackedByteArray).get_string_from_utf8()
	if res[0] != HTTPRequest.RESULT_SUCCESS or res[1] != 200:
		_fail("Speech-to-text failed (HTTP %d): %s" % [res[1], reply.substr(0, 300)])
		return
	var data = JSON.parse_string(reply)
	var text := str(data.get("transcript", "")).strip_edges() if data is Dictionary else ""
	if text == "":
		_fail("I did not catch any words. Try again.")
		return
	state_changed.emit("idle")
	transcribed.emit(text)


func _fail(message: String) -> void:
	state_changed.emit("idle")
	failed.emit(message)


func _drop_bus() -> void:
	var bus := AudioServer.get_bus_index(BUS)
	if bus >= 0:
		AudioServer.remove_bus(bus)


func _exit_tree() -> void:
	_drop_bus()
