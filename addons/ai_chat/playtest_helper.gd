extends SceneTree
## Playtest helper. Launched by the AI Chat addon as:
##   godot --path <project> --log-file <log> --script res://addons/ai_chat/playtest_helper.gd -- \
##         --scene=res://main.tscn --frames=120 --shot=<png> [--press=ui_right@30] ...
## Loads the scene, runs it for N frames, optionally captures the last frame, then quits.

var _scene_path := ""
var _frames := 120
var _shot := ""
var _presses: Array = []
var _frame := 0
var _shot_done := false


func _initialize() -> void:
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--scene="):
			_scene_path = a.substr(8)
		elif a.begins_with("--frames="):
			_frames = int(a.substr(9))
		elif a.begins_with("--shot="):
			_shot = a.substr(7)
		elif a.begins_with("--press="):
			_parse_press(a.substr(8))
	if _scene_path == "":
		printerr("[ai_chat] playtest: no --scene given")
		quit(2)
		return
	var ps := load(_scene_path) as PackedScene
	if ps == null:
		printerr("[ai_chat] playtest: could not load scene ", _scene_path)
		quit(2)
		return
	var scene := ps.instantiate()
	if scene == null:
		printerr("[ai_chat] playtest: could not instantiate scene ", _scene_path)
		quit(2)
		return
	root.add_child(scene)
	current_scene = scene
	print("[ai_chat] playtest: running ", _scene_path, " for ", _frames, " frames")


func _process(_delta: float) -> bool:
	_frame += 1
	for pr in _presses:
		if int(pr["frame"]) == _frame:
			_send_press(pr, true)
		elif int(pr["frame"]) + 1 == _frame:
			_send_press(pr, false)
	if not _shot_done and _shot != "" and _frame >= _frames - 2:
		_capture()
		_shot_done = true
	if _frame >= _frames:
		print("[ai_chat] playtest: done after ", _frame, " frames")
		return true
	return false


func _parse_press(spec: String) -> void:
	var parts := spec.split("@")
	if parts.size() != 2:
		return
	_presses.append({"name": parts[0], "frame": int(parts[1])})


func _send_press(pr: Dictionary, pressed: bool) -> void:
	var name := str(pr["name"])
	var keycode := 0
	if InputMap.has_action(name):
		for ev in InputMap.action_get_events(name):
			if ev is InputEventKey:
				keycode = ev.keycode if ev.keycode != 0 else ev.physical_keycode
				break
			if ev is InputEventAction:
				# action mapped to another action: emit it directly
				var act := InputEventAction.new()
				act.action = name
				act.pressed = pressed
				act.strength = 1.0 if pressed else 0.0
				Input.parse_input_event(act)
				Input.flush_buffered_events()
				return
	else:
		keycode = OS.find_keycode_from_string(name)
	if keycode == 0:
		printerr("[ai_chat] playtest: unknown key/action: ", name)
		return
	var key := InputEventKey.new()
	key.keycode = keycode
	key.physical_keycode = keycode
	key.pressed = pressed
	Input.parse_input_event(key)
	Input.flush_buffered_events()


func _capture() -> void:
	var img := root.get_texture().get_image()
	if img == null:
		printerr("[ai_chat] playtest: no image from the viewport")
		return
	var err := img.save_png(_shot)
	if err != OK:
		printerr("[ai_chat] playtest: could not save screenshot: ", error_string(err))
	else:
		print("[ai_chat] playtest: screenshot saved ", _shot)
