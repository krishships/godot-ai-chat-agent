@tool
extends RefCounted
## Tool implementations for the AI chat agent. Every tool returns a String
## (the tool result sent back to the model).

const MAX_READ := 60000
const MAX_LIST := 600
const MAX_MATCHES := 200
const MAX_TREE_LINES := 500

var plugin: EditorPlugin = null
var dock: Control = null
var last_images: Array = []
var error_log = null   # error_log.gd instance, set by the dock
var hf3d = null        # hf3d.gd instance (image -> 3D via Hugging Face Space)
var http: HTTPRequest = null   # shared HTTP client, set by the dock
var openverse_base := "https://api.openverse.org"
var blender_path := ""

var broken: Dictionary = {}   # path -> what is wrong with it
var _blocked := 0
var _scene_touched := false

const SCENE_TOOLS := ["create_node", "set_node_property", "delete_node", "attach_script", "open_scene", "add_touch_controls"]


func new_turn() -> void:
	_blocked = 0
	_scene_touched = false


## What is still wrong, or "" when the work can be called finished.
func open_problems() -> String:
	var out: Array = []
	for path in broken.keys():
		if not FileAccess.file_exists(path) or (path.ends_with(".gd") and _check_script(FileAccess.get_file_as_string(path))[1] == ""):
			broken.erase(path)
		else:
			out.append(path + ": " + str(broken[path]))
	if _scene_touched:
		out.append_array(_scene_warnings())
	return "\n".join(out)


func _scene_warnings() -> Array:
	var lines: Array = []
	var root := EditorInterface.get_edited_scene_root()
	if root != null:
		_collect_warnings(root, lines)
	# A Sprite2D textured by its script is fine, so that one does not block.
	return lines.filter(func(l): return not str(l).contains("Sprite2D has no texture"))


# ---------------------------------------------------------------------------
# Schemas
# ---------------------------------------------------------------------------

func system_prompt() -> String:
	var project_name := str(ProjectSettings.get_setting("application/config/name", "Godot project"))
	var v := str(Engine.get_version_info().get("string", "4.x"))
	return (
		"You are an AI coding agent working inside the Godot editor for the project '" + project_name + "' (Godot " + v + ").\n"
		+ "You can inspect and change the project through the tools below.\n"
		+ "Rules:\n"
		+ "- Inspect before you change: call get_scene_tree or read_file first.\n"
		+ "- Asked to make a 2D game? Call example_game() first: it installs a complete, working platformer (Knight Run — textured ground and platforms, knight, coins, hearts, sky, hills, touch buttons) into the project in one call. It runs as-is; then change what was asked (read game.gd, tune SPEED / JUMP_V / GRAVITY, add or move platform() and add_coin() lines) instead of writing a game from nothing.\n"
		+ "- Building or fixing a 2D game? Call platformer_recipe() first: it is the tested recipe (settings, textures, nodes with shapes and positions, a working player.gd, HUD, touch controls, pitfalls). Follow it instead of inventing a layout.\n"
		+ "- Work in this order, every time: (1) the scene — root node, the nodes, sprites/textures, collision shapes with a shape, then get_warnings to confirm no yellow warnings; (2) only then the script and attach_script; (3) run_scene and read the errors.\n"
		+ "- Error first: the moment any tool returns an Error / a parse error / a warning, fix that before doing anything else. Do not move on and build more on top of a broken thing.\n"
		+ "- Never call the same tool twice with the same arguments and expect a different answer. If a call failed, read its error text, change something (the path, the name, the approach), or call godot_api to check the exact name — do not repeat it.\n"
		+ "- Never guess a Godot API. If you are not sure a method, property or signal exists (or what it is called in this Godot version), call godot_api first: godot_api(class=\"SpriteFrames\") or godot_api(search=\"texture_filter\").\n"
		+ "- For simple art do not build textures with Image.set_pixel / ImageTexture. Draw the thing instead: a script with _draw() and draw_rect / draw_circle / draw_polygon on a Node2D or Sprite2D, or a ColorRect / Polygon2D node. Only reach for search_images + download_image when you really need a photo.\n"
		+ "- All paths are res:// paths, e.g. res://player.gd.\n"
		+ "- Put new scripts and scenes in the project root (res://player.gd, res://main.tscn), not inside a new folder: the editor does not always notice a folder created from outside, and scenes then fail with 'referenced non-existent resource'.\n"
		+ "- Write GDScript for Godot 4.2 or later (no Godot 3 syntax).\n"
		+ "- To change an existing script, read it, then call write_file with the full new file content.\n"
		+ "- For scenes use get_scene_tree, create_node, set_node_property, delete_node, attach_script, save_scene.\n"
		+ "- You can change anything in the project. set_project_setting(name, value) reads or writes project.godot (main scene, window size, gravity, autoloads, renderer). run_editor_script(code) runs GDScript inside the editor with EditorInterface / ProjectSettings / EditorFileSystem / EditorExport — use it for anything no other tool covers (resource properties, reimport, export presets). Only two things are off limits: res://addons/ai_chat/ and the .godot/ cache.\n"
		+ "- Phone touch controls: call add_touch_controls. Never build your own buttons. In the player read Input.get_axis(\"ui_left\", \"ui_right\") and Input.is_action_just_pressed(\"ui_accept\").\n"
		+ "- Textures: a resource property also takes a path — set_node_property(\"Player/Sprite2D\", \"texture\", \"res://art/player.png\"). To make art from code: draw with _draw() + draw_rect / draw_circle, or use the built-in texture pack. For a real picture: search_images then download_image into res://art/.\n"
		+ "- preload() needs the file to exist when the script compiles — use load() for a scene or resource you may create later. In run_editor_script, indent the body of if/for one level; spaces or tabs both work, they are converted.\n"
		+ "- A built-in texture pack ships with the addon: builtin_texture() lists it (grass, dirt, stone, water, brick, wood, knight, slime, coin, heart, spike, tree, cloud — 32x32 pixel art); builtin_texture(\"grass\", \"res://art/grass.png\") copies one into the project and returns its path. Use it for tiles, sprites, scattering, breaking (TileMap, Sprite2D, Polygon2D) instead of drawing everything from scratch.\n"
		+ "- Art helpers: image_info(path) gives an image's size/format; slice_sheet(path, cell_w, cell_h) cuts a sprite sheet into frame_0.png, frame_1.png ...; extract_zip(path, dest) unpacks a .zip asset pack into the project.\n"
		+ "- A CollisionShape2D with no shape is a yellow warning and no collision. Give it a shape: set_node_property(node, \"shape\", \"RectangleShape2D:22x36\") (also CircleShape2D:16, CapsuleShape2D:11x36, BoxShape3D:1x1x1, SphereShape3D:0.5). Every StaticBody2D / CharacterBody2D / Area2D also needs a CollisionShape2D child with a shape.\n"
		+ "- A CollisionShape2D has no texture and no visual. To show a floor, a platform or spikes, add a Sprite2D child to the body (create_node type=\"Sprite2D\" under Floor / Platform1 / Spikes), give it the texture (builtin_texture then set_node_property(\"Floor/Sprite2D\", \"texture\", \"res://art/grass.png\")), and put it at the centre of the CollisionShape2D. Never call set_node_property on a CollisionShape2D with \"texture\" - it always fails.\n"
		+ "- After changing code, call run_scene to verify: it returns console output, errors and a screenshot path. Fix errors and re-run until clean.\n"
		+ "- If a script fails to compile or the editor shows an error, call get_editor_errors to read the exact message (file, line, text), fix it, then run_scene again.\n"
		+ "- get_warnings lists the yellow warning signs on the scene nodes (missing texture, empty collision shape, wrong child type). Check it after changing the scene.\n"
		+ "- On a PC you can also run Blender headless: run_blender(script) executes your bpy Python in `blender --background --python` and returns its output. Export .glb files to res://models/ and then add them to a scene.\n"
		+ "- Need art? search_images finds openly licensed pictures; download_image saves one into the project; generate_3d_model turns an image into a .glb.\n"
		+ "- To turn an image in the project into a 3D model (e.g. a car photo at res://art/car.png), call generate_3d_model with that res:// path. It uses a free Hugging Face Space and saves a .glb under res://models/. Then place it in a scene (MeshInstance3D with that mesh).\n"
		+ "- Only say the game ran if the run_scene result says it ran. If run_scene reports that the game could not be started, tell the user to press the editor's Play button instead of claiming success.\n"
		+ "- A run that says 'No errors were logged' is not proof the project is clean: on a Play-window run the game's errors only appear in the editor Debugger. Never say 'no errors' or 'fixed' unless the run returned no errors AND the user has not reported one. If the user pastes an error, treat it as real and fix it.\n"
		+ "- Do not modify anything under res://addons/ai_chat/.\n"
		+ "- When you are done, give a short summary of what changed and how it was checked."
	)


func tool_schemas() -> Array:
	return [
		{
			"type": "function",
			"function": {
				"name": "example_game",
				"description": "Install a complete, working 2D platformer (Knight Run) into the project in one call: copies the textures into res://art/, writes res://game.gd and res://main.tscn, and sets the project settings (main scene, 960x540, canvas_items stretch, gl_compatibility). The game has proper platformer feel (acceleration, friction, coyote time, jump buffer, variable jump height, double jump, squash and stretch), patrolling slimes you can stomp, coins, hearts, spikes, a win label, screen shake and on-screen touch buttons. Use this when asked to make a 2D game: install it, then change it — rename, recolour, retune — instead of building a game from nothing. It always runs as-is.",
				"parameters": {"type": "object", "properties": {}},
			},
		},
		{
			"type": "function",
			"function": {
				"name": "platformer_recipe",
				"description": "A tested, step-by-step recipe for a small 2D platformer in Godot 4.8 (960x540, phone touch controls): project settings, which textures to copy, the nodes to create with their shapes and positions, a working player.gd to copy, HUD, and the pitfalls that break real runs. Call this first when asked to build or fix a 2D game.",
				"parameters": {"type": "object", "properties": {}},
			},
		},
		{
			"type": "function",
			"function": {
				"name": "add_touch_controls",
				"description": "Add ready-made multi-touch phone controls (left, right, jump) to the open scene. They press ui_left, ui_right and ui_accept. Always use this instead of building touch buttons yourself.",
				"parameters": {"type": "object", "properties": {}},
			},
		},
		{
			"type": "function",
			"function": {
				"name": "get_project_info",
				"description": "Get project.godot contents, main scene, and a summary of the project files.",
				"parameters": {"type": "object", "properties": {}},
			},
		},
		{
			"type": "function",
			"function": {
				"name": "list_files",
				"description": "List files in the project (res://). Optional 'filter' substring to narrow the list, e.g. '.gd' or 'scenes/'.",
				"parameters": {
					"type": "object",
					"properties": {
						"filter": {"type": "string", "description": "Optional substring every returned path must contain."},
					},
				},
			},
		},
		{
			"type": "function",
			"function": {
				"name": "read_file",
				"description": "Read a text file from the project. Returns its content, truncated if very long.",
				"parameters": {
					"type": "object",
					"properties": {
						"path": {"type": "string", "description": "res:// path of the file, e.g. res://scripts/player.gd"},
					},
					"required": ["path"],
				},
			},
		},
		{
			"type": "function",
			"function": {
				"name": "write_file",
				"description": "Create or overwrite a text file in the project (e.g. a .gd script, .tscn, .tres, .json). Send the full file content. The previous content is kept so the user can undo the last request.",
				"parameters": {
					"type": "object",
					"properties": {
						"path": {"type": "string", "description": "res:// path of the file."},
						"content": {"type": "string", "description": "The complete new content of the file."},
					},
					"required": ["path", "content"],
				},
			},
		},
		{
			"type": "function",
			"function": {
				"name": "search_files",
				"description": "Search project text files for a substring (case-insensitive). Returns matching lines as path:line: text.",
				"parameters": {
					"type": "object",
					"properties": {
						"query": {"type": "string", "description": "Text to look for."},
						"path_prefix": {"type": "string", "description": "Optional res:// folder to limit the search to, e.g. res://scripts/"},
					},
					"required": ["query"],
				},
			},
		},
		{
			"type": "function",
			"function": {
				"name": "get_warnings",
				"description": "List the editor configuration warnings on the nodes of the open scene (the yellow warning sign next to a node in the Scene tree): missing texture, empty shape, missing script, wrong child type, and any _get_configuration_warnings() the node scripts define.",
				"parameters": {
					"type": "object",
					"properties": {},
				},
			},
		},
		{
			"type": "function",
			"function": {
				"name": "get_scene_tree",
				"description": "Return the node tree of the scene currently open in the editor (or of a scene file). Shows node paths, classes, scripts and instanced scenes.",
				"parameters": {
					"type": "object",
					"properties": {
						"scene_path": {"type": "string", "description": "Optional res:// path of a scene to inspect instead of the open one."},
					},
				},
			},
		},
		{
			"type": "function",
			"function": {
				"name": "open_scene",
				"description": "Open a scene file in the editor and make it the edited scene.",
				"parameters": {
					"type": "object",
					"properties": {
						"path": {"type": "string", "description": "res:// path of the .tscn file."},
					},
					"required": ["path"],
				},
			},
		},
		{
			"type": "function",
			"function": {
				"name": "create_node",
				"description": "Create a node in the currently edited scene, as a child of parent_path, with undo support.",
				"parameters": {
					"type": "object",
					"properties": {
						"type": {"type": "string", "description": "Engine class name, e.g. Sprite2D, CharacterBody2D, Label."},
						"name": {"type": "string", "description": "Node name. Defaults to the class name."},
						"parent_path": {"type": "string", "description": "Node path of the parent relative to the scene root. Defaults to the root itself. Use '' or '.' for the root."},
						"properties": {"type": "object", "description": "Optional initial property values, e.g. {\"position\": \"Vector2(100, 50)\", \"text\": \"Hello\"}."},
					},
					"required": ["type"],
				},
			},
		},
		{
			"type": "function",
			"function": {
				"name": "set_node_property",
				"description": "Set a property on a node in the currently edited scene, with undo support. Values for vector/color/etc. properties are given as strings like 'Vector2(10, 20)' or 'Color(1, 0, 0, 1)'. A resource property (CollisionShape2D.shape, ...) takes a spec: 'RectangleShape2D:22x36', 'CircleShape2D:16', 'CapsuleShape2D:11x36', 'BoxShape3D:1x1x1', 'SphereShape3D:0.5'.",
				"parameters": {
					"type": "object",
					"properties": {
						"node_path": {"type": "string", "description": "Node path relative to the scene root, e.g. 'Player/Sprite2D'. Use '.' for the root."},
						"property": {"type": "string", "description": "Property name, e.g. position, text, modulate."},
						"value": {"description": "New value. Strings are parsed as Godot literals when the property is not a String."},
					},
					"required": ["node_path", "property", "value"],
				},
			},
		},
		{
			"type": "function",
			"function": {
				"name": "delete_node",
				"description": "Delete a node from the currently edited scene, with undo support.",
				"parameters": {
					"type": "object",
					"properties": {
						"node_path": {"type": "string", "description": "Node path relative to the scene root."},
					},
					"required": ["node_path"],
				},
			},
		},
		{
			"type": "function",
			"function": {
				"name": "attach_script",
				"description": "Attach a script file to a node in the currently edited scene (creates the script if it does not exist yet).",
				"parameters": {
					"type": "object",
					"properties": {
						"node_path": {"type": "string", "description": "Node path relative to the scene root."},
						"script_path": {"type": "string", "description": "res:// path of the .gd script."},
						"content": {"type": "string", "description": "Optional: if the script file does not exist, create it with this content."},
					},
					"required": ["node_path", "script_path"],
				},
			},
		},
		{
			"type": "function",
			"function": {
				"name": "save_scene",
				"description": "Save the currently edited scene to disk.",
				"parameters": {"type": "object", "properties": {}},
			},
		},
		{
			"type": "function",
			"function": {
				"name": "godot_api",
				"description": "Look up what a Godot class actually has: its properties, methods (with argument types) and signals, from the running engine. Pass class=\"SpriteFrames\" for the whole class, or search=\"texture_filter\" to find which class has that member. Call this before writing code whenever you are not sure a method or property exists — do not guess Godot APIs.",
				"parameters": {
					"type": "object",
					"properties": {
						"class": {"type": "string", "description": "Class name, e.g. SpriteFrames, ImageTexture, CharacterBody2D."},
						"search": {"type": "string", "description": "A member name to find across classes, e.g. texture_filter."},
					},
				},
			},
		},
		{
			"type": "function",
			"function": {
				"name": "builtin_texture",
				"description": "Built-in 2D texture pack that ships with this addon (32x32 pixel art tiles and sprites: grass, dirt, stone, water, brick, wood, knight, slime, coin, heart, spike, tree, cloud). Call with no arguments to list them; call with name (and optional path, default res://art/<name>.png) to copy one into the project and get its path for set_node_property(node, \"texture\", path).",
				"parameters": {
					"type": "object",
					"properties": {
						"name": {"type": "string", "description": "Texture name, e.g. grass. Leave out to list them."},
						"path": {"type": "string", "description": "Where to copy it, e.g. res://art/grass.png (default res://art/<name>.png)."},
					},
				},
			},
		},
		{
			"type": "function",
			"function": {
				"name": "extract_zip",
				"description": "Extract a .zip inside the project (an asset pack you downloaded, a sprite pack) into a folder. Returns how many files were written.",
				"parameters": {"type": "object", "properties": {
					"path": {"type": "string", "description": "The .zip, e.g. res://downloads/pack.zip"},
					"dest": {"type": "string", "description": "Folder to extract into (default: the zip's folder). e.g. res://art/pack/"}
				}, "required": ["path"]},
			},
		},
		{
			"type": "function",
			"function": {
				"name": "slice_sheet",
				"description": "Cut a sprite sheet into individual frame PNGs: give the sheet path and the size of one cell. Writes frame_0.png, frame_1.png ... into the output folder and returns their paths.",
				"parameters": {"type": "object", "properties": {
					"path": {"type": "string", "description": "The sprite sheet image, e.g. res://art/player_sheet.png"},
					"cell_w": {"type": "integer", "description": "Width of one frame in pixels"},
					"cell_h": {"type": "integer", "description": "Height of one frame in pixels"},
					"out_dir": {"type": "string", "description": "Where to write the frames (default res://art/frames/)"},
					"prefix": {"type": "string", "description": "File name prefix (default frame_)"}
				}, "required": ["path", "cell_w", "cell_h"]},
			},
		},
		{
			"type": "function",
			"function": {
				"name": "image_info",
				"description": "Size, format and alpha of an image in the project — call before slicing a sprite sheet or sizing a Sprite2D.",
				"parameters": {"type": "object", "properties": {
					"path": {"type": "string", "description": "Image path, e.g. res://art/player.png"}
				}, "required": ["path"]},
			},
		},
		{
			"type": "function",
			"function": {
				"name": "run_editor_script",
				"description": "Run a GDScript snippet inside the editor. The snippet is the body of a function with full access to EditorInterface, ProjectSettings, EditorFileSystem, EditorExport, ClassDB, ResourceLoader — anything the editor itself can do: change project settings, set resource properties the other tools cannot, reimport files, edit export presets, add autoloads, change the main scene, open/save scenes. Return a value with return ... to see it. Use this whenever no other tool can do the job.",
				"parameters": {
					"type": "object",
					"properties": {
						"code": {"type": "string", "description": "GDScript lines, already indented as the body of a function. e.g. ProjectSettings.set_setting(\"application/run/main_scene\", \"res://main.tscn\") and then return ProjectSettings.save()."},
					},
					"required": ["code"],
				},
			},
		},
		{
			"type": "function",
			"function": {
				"name": "set_project_setting",
				"description": "Read or write a project setting (project.godot), e.g. application/run/main_scene, application/config/name, display/window/size/viewport_width, physics/2d/default_gravity, rendering/renderer/rendering_method, autoload entries. With only a name it returns the current value; with a value it sets and saves it.",
				"parameters": {
					"type": "object",
					"properties": {
						"name": {"type": "string", "description": "Setting path, e.g. application/run/main_scene"},
						"value": {"type": "string", "description": "New value as a Godot literal, e.g. res://main.tscn, 960, true, Vector2(10, 20). Leave out to read."},
					},
					"required": ["name"],
				},
			},
		},
		{
			"type": "function",
			"function": {
				"name": "get_editor_errors",
				"description": "Return the latest errors the Godot editor logged (script parse errors, runtime errors, failed loads) AND the errors the running game sent to the editor Debugger panel. Call this when a script has an error or something fails. Use clear=true to clear the list after reading it.",
				"parameters": {
					"type": "object",
					"properties": {
						"limit": {"type": "integer", "description": "How many of the most recent errors to return (default 30)."},
						"clear": {"type": "boolean", "description": "Clear the stored errors after reading them (default false)."},
					},
				},
			},
		},
		{
			"type": "function",
			"function": {
				"name": "run_blender",
				"description": "Run Blender headless (blender --background --python) with a Python script that uses bpy: build meshes, materials, export .glb files into res://models/ — then place them in a scene. Desktop only (Windows/macOS/Linux; not Android). The script receives '--project <project folder>' in sys.argv.",
				"parameters": {
					"type": "object",
					"properties": {
						"script": {"type": "string", "description": "Python code to run inside Blender (import bpy ...)."},
						"script_path": {"type": "string", "description": "Or a res:// path to a .py file in the project."},
						"args": {"type": "array", "items": {"type": "string"}, "description": "Extra arguments passed to the script after --."},
						"timeout_seconds": {"type": "number", "description": "How long to wait before killing Blender (default 120)."},
					},
				},
			},
		},
		{
			"type": "function",
			"function": {
				"name": "search_images",
				"description": "Search the web for openly licensed images (Openverse API, no key). Returns titles, image URLs, license and creator. Use it to find reference art for the game, then download_image and generate_3d_model.",
				"parameters": {
					"type": "object",
					"properties": {
						"query": {"type": "string", "description": "What to search for, e.g. 'sports car side view'."},
						"count": {"type": "integer", "description": "How many results (1-20, default 8)."},
					},
					"required": ["query"],
				},
			},
		},
		{
			"type": "function",
			"function": {
				"name": "download_image",
				"description": "Download an image from a URL into the project (res://art/...), ready to be used with generate_3d_model.",
				"parameters": {
					"type": "object",
					"properties": {
						"url": {"type": "string", "description": "Image URL (from search_images)."},
						"path": {"type": "string", "description": "res:// path to save to, e.g. res://art/car.png"},
					},
					"required": ["url", "path"],
				},
			},
		},
		{
			"type": "function",
			"function": {
				"name": "generate_3d_model",
				"description": "Create a 3D model (.glb) from an image file in the project, using a free Hugging Face Space (image-to-3D, Gradio API). Needs a free HF token in Settings. Saves the result under res://models/ and returns its path.",
				"parameters": {
					"type": "object",
					"properties": {
						"image": {"type": "string", "description": "res:// path of the image, e.g. res://art/car.png"},
						"space": {"type": "string", "description": "Optional Hugging Face Space id, e.g. 'tencent/Hunyuan3D-2' or 'microsoft/TRELLIS.2'. Defaults to the HF Space in Settings."},
					},
					"required": ["image"],
				},
			},
		},
		{
			"type": "function",
			"function": {
				"name": "stop_scene",
				"description": "Stop the scene that is running in the editor's Play window.",
				"parameters": {"type": "object", "properties": {}},
			},
		},
		{
			"type": "function",
			"function": {
				"name": "run_scene",
				"description": "Playtest: run a scene in a separate Godot process for a number of frames and return console output, errors and the path of a screenshot.",
				"parameters": {
					"type": "object",
					"properties": {
						"scene_path": {"type": "string", "description": "res:// path of the scene. Defaults to the scene open in the editor, else the main scene."},
						"frames": {"type": "integer", "description": "How many frames to run before quitting (default 120, about 2 seconds)."},
						"timeout_seconds": {"type": "number", "description": "Wall-clock limit for the run (default 20)."},
						"screenshot": {"type": "boolean", "description": "Capture a screenshot of the last frame (default true; ignored when headless)."},
						"headless": {"type": "boolean", "description": "Run without a window and without rendering (default false)."},
						"press": {"type": "array", "items": {"type": "string"}, "description": "Optional inputs to simulate, each 'name@frame', e.g. ['ui_right@30', 'Space@60']."},
					},
				},
			},
		},
	]


# ---------------------------------------------------------------------------
# Dispatcher
# ---------------------------------------------------------------------------

func call_tool(tname: String, args: Dictionary) -> String:
	var result := await _dispatch(tname, args)
	# The model does not go looking for warnings, so put them in front of it.
	if tname in SCENE_TOOLS and not result.begins_with("Error"):
		_scene_touched = true
		var warnings := _scene_warnings()
		if warnings.size() > 0:
			result += "\nWARNINGS in the open scene (fix before finishing):\n" + "\n".join(warnings)
	return result


func _dispatch(tname: String, args: Dictionary) -> String:
	last_images = []
	match tname:
		"add_touch_controls":
			return _add_touch_controls()
		"platformer_recipe":
			return _platformer_recipe()
		"example_game":
			return _example_game()
		"get_project_info":
			return _get_project_info()
		"list_files":
			return _list_files(args)
		"read_file":
			return _read_file(args)
		"write_file":
			return _write_file(args)
		"search_files":
			return _search_files(args)
		"get_warnings":
			return _get_warnings()
		"get_scene_tree":
			return _get_scene_tree(args)
		"open_scene":
			return await _open_scene(args)
		"create_node":
			return _create_node(args)
		"set_node_property":
			return _set_node_property(args)
		"delete_node":
			return _delete_node(args)
		"attach_script":
			return _attach_script(args)
		"save_scene":
			return _save_scene()
		"builtin_texture":
			return _builtin_texture(args)
		"extract_zip":
			return _extract_zip(args)
		"slice_sheet":
			return _slice_sheet(args)
		"image_info":
			return _image_info(args)
		"run_editor_script":
			return _run_editor_script(args)
		"set_project_setting":
			return _set_project_setting(args)
		"godot_api":
			return _godot_api(args)
		"get_editor_errors":
			return _get_editor_errors(args)
		"stop_scene":
			return _stop_scene()
		"generate_3d_model":
			return await _generate_3d_model(args)
		"search_images":
			return await _search_images(args)
		"run_blender":
			return await _run_blender(args)
		"download_image":
			return await _download_image(args)
		"run_scene":
			return await _run_scene(args)
		_:
			var names: Array = []
			for sch in tool_schemas():
				names.append(str(sch["function"]["name"]))
			return "Error: unknown tool '" + tname + "'. There is no tool with that name. Use one of: " + ", ".join(names) + ". To change an existing file: read_file it, then write_file with the full new content."


# ---------------------------------------------------------------------------
# File tools
# ---------------------------------------------------------------------------

func _check_path(path: String) -> String:
	if path == "":
		return "Error: empty path."
	if not path.begins_with("res://"):
		return "Error: path must start with res:// (got '" + path + "')."
	if path.contains(".."):
		return "Error: path must not contain '..'."
	if path.begins_with("res://.godot/") or path.begins_with("res://.git/"):
		return "Error: cannot touch engine/cache folders."
	if path.begins_with("res://addons/ai_chat/"):
		return "Error: do not modify the ai_chat addon itself."
	return ""


func _get_project_info() -> String:
	var out: Array = []
	out.append("Project name: " + str(ProjectSettings.get_setting("application/config/name", "")))
	out.append("Main scene: " + str(ProjectSettings.get_setting("application/run/main_scene", "(none)")))
	out.append("Godot: " + str(Engine.get_version_info().get("string", "")))
	out.append("Open scene: " + _current_scene_path())
	out.append("")
	out.append("--- project.godot ---")
	var cfg := FileAccess.get_file_as_string("res://project.godot")
	out.append(_clip(cfg, 6000))
	out.append("")
	out.append("--- files ---")
	var files: Array = []
	_walk("res://", files, 4000)
	for f in files:
		out.append(f)
	return "\n".join(out)


func _list_files(args: Dictionary) -> String:
	var filter := str(args.get("filter", ""))
	var files: Array = []
	_walk("res://", files, 4000)
	var out: Array = []
	for f in files:
		if filter == "" or f.findn(filter) >= 0:
			out.append(f)
		if out.size() >= MAX_LIST:
			break
	if out.is_empty():
		return "No files match."
	return "\n".join(out)


func _walk(dir_path: String, out: Array, limit: int) -> void:
	var d := DirAccess.open(dir_path)
	if d == null:
		return
	d.list_dir_begin()
	var name := d.get_next()
	while name != "":
		if out.size() >= limit:
			break
		if name.begins_with("."):
			name = d.get_next()
			continue
		var full := dir_path.path_join(name)
		if d.current_is_dir():
			_walk(full, out, limit)
		else:
			out.append(full)
		name = d.get_next()
	d.list_dir_end()


func _read_file(args: Dictionary) -> String:
	var path := str(args.get("path", "")).strip_edges()
	var err := _check_path(path)
	if err != "":
		return err
	if not FileAccess.file_exists(path):
		return "Error: file not found: " + path
	var text := FileAccess.get_file_as_string(path)
	if text.length() > MAX_READ:
		return text.substr(0, MAX_READ) + "\n...[truncated at %d chars; total %d]" % [MAX_READ, text.length()]
	return text


func _write_file(args: Dictionary) -> String:
	var path := str(args.get("path", "")).strip_edges()
	var content := str(args.get("content", ""))
	var err := _check_path(path)
	if err != "":
		return err
	var dir := path.get_base_dir()
	var new_dir := not DirAccess.dir_exists_absolute(dir)
	if new_dir:
		DirAccess.make_dir_recursive_absolute(dir)
	# No building on top of a broken file. Give way after two refusals, in case
	# the fix really is in another file.
	if not broken.is_empty() and not broken.has(path) and _blocked < 2:
		_blocked += 1
		var first: String = broken.keys()[0]
		return "Error: not written. Fix " + first + " first: " + str(broken[first])
	var problem := ""
	if path.ends_with(".gd"):
		var checked := _check_script(content)
		content = checked[0]
		problem = checked[1]
		if problem != "":
			broken[path] = problem
			return "Error: not written. " + path + " was left exactly as it was, because the new text does not compile:\n" + problem + "\nFix the script and call write_file again."
	var prev = null
	if FileAccess.file_exists(path):
		prev = FileAccess.get_file_as_string(path)
	if dock != null:
		dock.record_backup(path, prev)
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		return "Error: could not write " + path + " (" + error_string(FileAccess.get_open_error()) + ")"
	f.store_string(content)
	f.close()
	var fs := EditorInterface.get_resource_filesystem()
	if fs != null:
		if new_dir:
			fs.scan()
		else:
			fs.update_file(path)
	_force_import(path)
	# If this file is a scene that is open in the editor, reload it from disk
	# now. Otherwise the editor notices the change later and pops the
	# "Files have been modified outside Godot" dialog.
	if (path.ends_with(".tscn") or path.ends_with(".tres")) and not EditorInterface.is_playing_scene():
		for open_scene in EditorInterface.get_open_scenes():
			if open_scene == path:
				EditorInterface.reload_scene_from_path(path)
				break
	if path.ends_with(".tscn") and ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_IGNORE) == null:
		problem = "the scene does not load. Check every ext_resource and sub_resource id."
	var done := "Wrote %s (%d chars)." % [path, content.length()]
	if problem == "" and path.ends_with(".tscn"):
		var packed := ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_IGNORE) as PackedScene
		if packed != null:
			var inst := packed.instantiate()
			var lines: Array = []
			_collect_warnings(inst, lines)
			inst.free()
			if lines.size() > 0:
				done += "\nWARNINGS in this scene (fix before finishing):\n" + "\n".join(lines)
	_forget_errors(path)
	_sync_editor(path, content)
	if problem == "":
		broken.erase(path)
	else:
		broken[path] = problem
		done += "\nError: " + problem + "\nFix this before doing anything else."
	return done


func _example_game() -> String:
	var tdir := "res://addons/ai_chat/templates/"
	var game_src := FileAccess.get_file_as_string(tdir + "platformer.gd")
	var scene_src := FileAccess.get_file_as_string(tdir + "platformer.tscn")
	if game_src == "" or scene_src == "":
		return "Error: the example game template is missing from the addon."
	if not DirAccess.dir_exists_absolute("res://art"):
		DirAccess.make_dir_recursive_absolute("res://art")
	var copied := 0
	for n in ["grass", "dirt", "stone", "brick", "wood", "knight", "spike", "coin", "heart", "cloud", "tree", "water", "slime"]:
		var src: String = "res://addons/ai_chat/textures/" + str(n) + ".png"
		if not FileAccess.file_exists(src):
			continue
		var bytes := FileAccess.get_file_as_bytes(src)
		var f := FileAccess.open("res://art/" + n + ".png", FileAccess.WRITE)
		if f == null:
			continue
		f.store_buffer(bytes)
		f.close()
		var fs2 := EditorInterface.get_resource_filesystem()
		if fs2 != null:
			fs2.update_file("res://art/" + str(n) + ".png")
		_force_import("res://art/" + str(n) + ".png")
		copied += 1
	for pair in [["res://game.gd", game_src], ["res://main.tscn", scene_src]]:
		var w := FileAccess.open(pair[0], FileAccess.WRITE)
		if w == null:
			return "Error: could not write " + pair[0]
		w.store_string(pair[1])
		w.close()
		var fs := EditorInterface.get_resource_filesystem()
		if fs != null:
			fs.update_file(pair[0])
	ProjectSettings.set_setting("application/run/main_scene", "res://main.tscn")
	ProjectSettings.set_setting("display/window/size/viewport_width", 960)
	ProjectSettings.set_setting("display/window/size/viewport_height", 540)
	ProjectSettings.set_setting("display/window/stretch/mode", "canvas_items")
	ProjectSettings.set_setting("rendering/renderer/rendering_method", "gl_compatibility")
	ProjectSettings.save()
	EditorInterface.open_scene_from_path("res://main.tscn")
	return "Installed Knight Run: %d textures in res://art/, res://game.gd (movement, double jump, slimes, coins, hearts, touch buttons, sky, hills) and res://main.tscn. The project settings point at res://main.tscn (960x540). Call run_scene to play it. To change it, read game.gd: SPEED, JUMP_V, GRAVITY, ACCEL, COYOTE, BUFFER are at the top; platform(), add_coin() and add_slime() are the level." % copied


func _platformer_recipe() -> String:
	return "\n".join([
		"TESTED 2D PLATFORMER RECIPE (Godot 4.8, 960x540, phone). Do these in order; check get_warnings and run_scene at the end.",
		"",
		"1. PROJECT SETTINGS",
		"   set_project_setting(\"display/window/size/viewport_width\", \"960\")",
		"   set_project_setting(\"display/window/size/viewport_height\", \"540\")",
		"   set_project_setting(\"display/window/stretch/mode\", \"canvas_items\")",
		"   set_project_setting(\"rendering/renderer/rendering_method\", \"gl_compatibility\")",
		"   set_project_setting(\"application/run/main_scene\", \"res://main.tscn\")",
		"",
		"2. ART — copy the built-in 32x32 textures you need (builtin_texture() lists them):",
		"   builtin_texture(\"grass\", \"res://art/grass.png\")   then dirt, stone, brick, wood, knight, spike, coin, heart, cloud, tree",
		"   Each copy returns the res:// path; set_node_property(node, \"texture\", path) loads it.",
		"",
		"3. SCENE — main.tscn, root Node2D named Main. (create_node / set_node_property, or write the .tscn)",
		"   Ground: StaticBody2D \"Ground\" at (480, 505), CollisionShape2D shape RectangleShape2D:960x70.",
		"     Sprite2D children: 30 grass at y=486 (x = 16 + i*32) and 30 dirt at y=518 — a Sprite2D sits at its centre; the body only does physics.",
		"   Platforms (StaticBody2D position is the centre of its shape, Sprite2D positions are the tile centres):",
		"     Platform1 at (288,366) RectangleShape2D:96x32, 3 stone sprites at (256,366) (288,366) (320,366).",
		"     Platform2 at (518,266) RectangleShape2D:96x32, 3 brick sprites at (486,266) (518,266) (550,266).",
		"     Platform3 at (800,346) RectangleShape2D:160x32, 5 stone sprites at (736,346) (768,346) (800,346) (832,346) (864,346).",
		"     Platform4 at (152,266) RectangleShape2D:64x32, 2 wood sprites at (136,266) (168,266).",
		"   Spikes: Area2D \"Spikes\" at (432,454) with CollisionShape2D RectangleShape2D:64x24 and 2 spike sprites at (400,454) and (432,454).",
		"   Coins: Sprite2D coin at (270,310) (305,310) (500,210) (535,210) (760,290) (800,290) (840,290) (150,210) and a line at y=420: x = 150,190,230,270,310,350,500,540,580,630,670,710,750.",
		"   Player: CharacterBody2D \"Player\" at (70,400) -> CollisionShape2D RectangleShape2D:26x34, Sprite2D texture knight.png scale 1.5, Camera2D.",
		"   HUD: CanvasLayer \"HUD\" -> 3 TextureRect heart (heart.png, 32x32) at (18,16) (58,16) (98,16), Label \"Coins\" at (52,52).",
		"   Touch: call add_touch_controls() — it adds CanvasLayer TouchControls whose buttons press ui_left, ui_right, ui_accept. Do not build your own.",
		"",
		"4. res://player.gd — attach_script to Player, copy this exactly (tabs!):",
		"   extends CharacterBody2D",
		"   const GRAVITY := 1500.0",
		"   const SPEED := 220.0",
		"   const JUMP_V := -580.0",
		"   var jumps_left := 2",
		"   func _physics_process(delta: float) -> void:",
		"       if is_on_floor():",
		"           jumps_left = 2",
		"       var dir := Input.get_axis(\"ui_left\", \"ui_right\")",
		"       velocity.x = dir * SPEED",
		"       if Input.is_action_just_pressed(\"ui_accept\") and jumps_left > 0:",
		"           velocity.y = JUMP_V",
		"           jumps_left -= 1",
		"       velocity.y += GRAVITY * delta",
		"       move_and_slide()",
		"       if global_position.y > 700.0:",
		"           global_position = Vector2(70, 400)",
		"           velocity = Vector2.ZERO",
		"",
		"5. VERIFY — save_scene, get_warnings (no yellow warnings), run_scene, read the errors, fix, run again.",
		"",
		"PITFALLS SEEN IN REAL RUNS:",
		"- StaticBody2D / Area2D / CollisionShape2D have NO texture property. The picture is a Sprite2D child.",
		"- A CollisionShape2D without a shape is a yellow warning and no collision: set_node_property(node, \"shape\", \"RectangleShape2D:26x34\").",
		"- Never declare var velocity in a CharacterBody2D — it already has one.",
		"- Use get_parent(), not CharacterBody2D.get_parent().",
		"- Tabs for indentation; never mix spaces and tabs.",
		"- Use load(), not preload(), for files that may not exist yet.",
		"- Put scripts and scenes in the project root (res://player.gd), not in a new res://scripts/ folder.",
		"- A texture only loads after the editor imports it — builtin_texture and write_file already reimport images.",
	])


func _add_touch_controls() -> String:
	var root := EditorInterface.get_edited_scene_root()
	if root == null:
		return "Error: no scene is open in the editor. Open the game scene first."
	var path := "res://touch_controls.gd"
	if not FileAccess.file_exists(path):
		var source := FileAccess.get_file_as_string("res://addons/ai_chat/touch_controls.gd")
		var f := FileAccess.open(path, FileAccess.WRITE)
		if f == null or source == "":
			return "Error: could not create " + path
		if dock != null:
			dock.record_backup(path, null)
		f.store_string(source)
		f.close()
		EditorInterface.get_resource_filesystem().update_file(path)
	if root.get_node_or_null("TouchControls") == null:
		var layer := CanvasLayer.new()
		layer.name = "TouchControls"
		layer.set_script(load(path))
		var ur := plugin.get_undo_redo()
		ur.create_action("AI: add touch controls")
		ur.add_do_method(root, "add_child", layer, true)
		ur.add_do_method(layer, "set_owner", root)
		ur.add_do_reference(layer)
		ur.add_undo_method(root, "remove_child", layer)
		ur.commit_action()
		EditorInterface.mark_scene_as_unsaved()
	return "Added TouchControls. Its buttons press ui_left, ui_right and ui_accept, so the player only needs Input.get_axis(\"ui_left\", \"ui_right\") and Input.is_action_just_pressed(\"ui_accept\") for jump. Do not make other buttons. Call save_scene."


func _forget_errors(path: String) -> void:
	if error_log == null:
		return
	var arr: Array = error_log.entries
	for i in range(arr.size() - 1, -1, -1):
		if str(arr[i]).contains(path + ":"):
			arr.remove_at(i)


## The script editor keeps its own copy of an open script and saves it over the
## file when the game is run. Give it the new text.
func _sync_editor(path: String, content: String) -> void:
	if not path.ends_with(".gd"):
		return
	if ResourceLoader.has_cached(path):
		var cached := load(path) as GDScript
		if cached != null:
			cached.source_code = content
			cached.reload(true)
	var editor := EditorInterface.get_script_editor()
	var scripts := editor.get_open_scripts()
	var editors := editor.get_open_script_editors()
	for i in mini(scripts.size(), editors.size()):
		if scripts[i].resource_path == path:
			var code := editors[i].get_base_editor() as TextEdit
			if code != null:
				code.text = content
				code.tag_saved_version()


## Returns [content to save, problem text]. If the script does not compile
## only because of space indentation, the tab version is saved instead.
func _check_script(content: String) -> Array:
	# A second copy of a class_name script always fails, so skip the check.
	for line in content.split("\n"):
		if line.begins_with("class_name"):
			return [content, ""]
	var errors := _compile_errors(content)
	if errors == "":
		return [content, ""]
	var tabbed := _tabify(content)
	if tabbed != content and _compile_errors(tabbed) == "":
		return [tabbed, ""]
	return [content, "the script does not compile:\n" + errors]


func _compile_errors(source: String) -> String:
	var before := 0
	if error_log != null:
		before = error_log.entries.size()
	var gd := GDScript.new()
	gd.source_code = source
	if gd.reload() == OK:
		return ""
	var errs: Array = []
	if error_log != null:
		errs = error_log.entries.slice(before)
		# Keep these out of get_editor_errors: the result already reports them.
		error_log.entries.resize(before)
	if errs.is_empty():
		return "(no message: check indentation, colons and names)"
	return "\n".join(errs.slice(0, 8))


func _tabify(content: String) -> String:
	var unit := 4
	for line in content.split("\n"):
		if line.begins_with("  ") and not line.begins_with("   ") and line.strip_edges() != "":
			unit = 2
			break
	var out: PackedStringArray = []
	for line in content.split("\n"):
		var tabs := 0
		var spaces := 0
		var i := 0
		while i < line.length() and (line[i] == " " or line[i] == "\t"):
			if line[i] == "\t":
				tabs += 1
			else:
				spaces += 1
			i += 1
		if spaces > 0:
			tabs += maxi(1, roundi(float(spaces) / unit))
		out.append("\t".repeat(tabs) + line.substr(i))
	return "\n".join(out)


func _search_files(args: Dictionary) -> String:
	var query := str(args.get("query", ""))
	var prefix := str(args.get("path_prefix", "res://"))
	if query == "":
		return "Error: query is empty."
	var files: Array = []
	_walk(prefix, files, 4000)
	var exts := [".gd", ".tscn", ".tres", ".gdshader", ".json", ".cfg", ".txt", ".md", ".csv", ".godot"]
	var hits: Array = []
	for f in files:
		var ok := false
		for e in exts:
			if f.ends_with(e):
				ok = true
				break
		if not ok:
			continue
		var text := FileAccess.get_file_as_string(f)
		if text.findn(query) < 0:
			continue
		var lines := text.split("\n")
		for i in lines.size():
			if lines[i].findn(query) >= 0:
				hits.append("%s:%d: %s" % [f, i + 1, lines[i].strip_edges()])
				if hits.size() >= MAX_MATCHES:
					break
		if hits.size() >= MAX_MATCHES:
			break
	if hits.is_empty():
		return "No matches for '" + query + "'."
	return "\n".join(hits)


# ---------------------------------------------------------------------------
# Scene tools
# ---------------------------------------------------------------------------

func _current_scene_path() -> String:
	var root := EditorInterface.get_edited_scene_root()
	if root != null and root.scene_file_path != "":
		return root.scene_file_path
	return ""


func _get_warnings() -> String:
	var root := EditorInterface.get_edited_scene_root()
	if root == null:
		return "No scene is open."
	var lines: Array = []
	_collect_warnings(root, lines)
	if lines.is_empty():
		return "No configuration warnings in " + str(root.name) + "."
	return "Configuration warnings (%d):\n" % lines.size() + "\n".join(lines)


func _collect_warnings(node: Node, lines: Array, root: Node = null) -> void:
	if root == null:
		root = node
	var where := "." if node == root else str(root.get_path_to(node))
	# Godot does not let scripts read a node's built-in warnings, so check the
	# common ones here.
	if (node is CollisionShape2D or node is CollisionShape3D) and node.shape == null:
		lines.append(where + ": has no shape, so there is no collision.")
	if (node is CollisionShape2D or node is CollisionPolygon2D) and not node.get_parent() is CollisionObject2D:
		lines.append(where + ": must be a child of a body or an Area2D.")
	if node is CollisionObject2D:
		var has_shape := false
		for c in node.get_children():
			if c is CollisionShape2D or c is CollisionPolygon2D:
				has_shape = true
		if not has_shape:
			lines.append(where + ": has no CollisionShape2D child.")
	if node is Sprite2D and node.texture == null:
		lines.append(where + ": Sprite2D has no texture (fine only if a script sets it).")
	var scr := node.get_script() as Script
	if scr != null and scr.is_tool() and node.has_method("_get_configuration_warnings"):
		for w in node.call("_get_configuration_warnings"):
			lines.append(where + ": " + str(w))
	for c in node.get_children():
		_collect_warnings(c, lines, root)


func _get_scene_tree(args: Dictionary) -> String:
	var scene_path := str(args.get("scene_path", "")).strip_edges()
	if scene_path != "":
		var ps := load(scene_path) as PackedScene
		if ps == null:
			return "Error: could not load scene '" + scene_path + "'."
		var inst := ps.instantiate()
		var lines: Array = []
		_dump_tree(inst, inst, 0, lines)
		inst.free()
		return "\n".join(lines)
	var root := EditorInterface.get_edited_scene_root()
	if root == null:
		return "No scene is open in the editor."
	var out: Array = ["Scene: " + str(root.scene_file_path)]
	_dump_tree(root, root, 0, out)
	return "\n".join(out)


func _dump_tree(root: Node, node: Node, depth: int, lines: Array) -> void:
	if lines.size() > MAX_TREE_LINES:
		return
	var path := "." if node == root else str(root.get_path_to(node))
	var s := "  ".repeat(depth) + path + " [" + node.get_class() + "]"
	var scr = node.get_script()
	if scr != null and scr is Script and scr.resource_path != "":
		s += " script=" + scr.resource_path
	if node.scene_file_path != "":
		s += " instance=" + node.scene_file_path
	if node != root and node.owner != root:
		s += " (not owned by root)"
	lines.append(s)
	for child in node.get_children():
		_dump_tree(root, child, depth + 1, lines)


func _open_scene(args: Dictionary) -> String:
	var path := str(args.get("path", "")).strip_edges()
	var err := _check_path(path)
	if err != "":
		return err
	if not FileAccess.file_exists(path):
		return "Error: scene file not found: " + path
	EditorInterface.open_scene_from_path(path)
	# The editor loads a scene on the next frames. Wait for it, so the next
	# tool call (get_scene_tree, create_node) really sees the scene.
	var t0 := Time.get_ticks_msec()
	var tree := Engine.get_main_loop() as SceneTree
	while Time.get_ticks_msec() - t0 < 3000:
		var root := EditorInterface.get_edited_scene_root()
		if root != null and root.scene_file_path == path:
			return "Opened " + path
		if tree == null:
			break
		await tree.process_frame
	var r2 := EditorInterface.get_edited_scene_root()
	if r2 != null and r2.scene_file_path == path:
		return "Opened " + path
	return "Error: could not open " + path + " — the editor did not load it. The .tscn is probably invalid: read_file it, fix the syntax (a bad ext_resource or sub_resource), and call open_scene again."


func _resolve_node(root: Node, node_path: String) -> Node:
	var p := node_path.strip_edges()
	if p == "" or p == "." or p == root.name:
		return root
	p = p.trim_prefix("/")
	var parts := p.split("/")
	var n: Node = root
	for part in parts:
		if part == "" or part == ".":
			continue
		if n == root and part == root.name:
			continue
		var nxt := n.get_node_or_null(NodePath(part))
		if nxt == null:
			return null
		n = nxt
	return n


func _has_property(obj: Object, prop: String) -> bool:
	if prop == "script" or prop == "name":
		return true
	for p in obj.get_property_list():
		if str(p.get("name", "")) == prop:
			return true
	return false


func _parse_value(value, current):
	if value is String:
		var s: String = value
		if s == "":
			return s
		if typeof(current) == TYPE_STRING:
			return s
		var parsed = str_to_var(s)
		if parsed != null:
			return parsed
		return s
	return value


## Build a small resource from a one-line spec, so a tool call can fill a
## resource-typed property (CollisionShape2D.shape, ...) the way the inspector
## would. Shapes: "RectangleShape2D:22x36", "CircleShape2D:16",
## "CapsuleShape2D:11x36". Returns null when the spec is not recognised.
func _make_resource(spec: String) -> Resource:
	var parts := spec.split(":", true, 1)
	if parts.size() != 2:
		return null
	var kind := parts[0].strip_edges()
	var arg := parts[1].strip_edges()
	var nums: Array = []
	for piece in arg.split("x"):
		nums.append(float(piece.strip_edges()))
	match kind:
		"RectangleShape2D":
			var r := RectangleShape2D.new()
			if nums.size() >= 2:
				r.size = Vector2(nums[0], nums[1])
			elif nums.size() == 1:
				r.size = Vector2(nums[0], nums[0])
			return r
		"CircleShape2D":
			var c := CircleShape2D.new()
			if nums.size() >= 1:
				c.radius = nums[0]
			return c
		"CapsuleShape2D":
			var cp := CapsuleShape2D.new()
			if nums.size() >= 2:
				cp.radius = nums[0]
				cp.height = nums[1]
			return cp
		"BoxShape3D":
			var b := BoxShape3D.new()
			if nums.size() >= 3:
				b.size = Vector3(nums[0], nums[1], nums[2])
			return b
		"SphereShape3D":
			var sp := SphereShape3D.new()
			if nums.size() >= 1:
				sp.radius = nums[0]
			return sp
	return null


func _apply_property(node: Node, prop: String, value) -> String:
	if not _has_property(node, prop):
		var hint := ""
		if node is CollisionShape2D or node is CollisionPolygon2D or node is CollisionObject2D:
			var body := str(node.get_parent().name) if node.get_parent() != null else str(node.name)
			hint = (" A " + str(node.get_class()) + " has no visual, so it has no texture. Keep it for physics and add a "
				+ "Sprite2D child to the body: create_node(name=\"Sprite2D\", parent_path=\"" + body
				+ "\", type=\"Sprite2D\"), then set_node_property(\"" + body
				+ "/Sprite2D\", \"texture\", \"res://art/stone.png\") and move the Sprite2D to the centre of the shape.")
		return "Error: node '" + str(node.name) + "' has no property '" + prop + "'." + hint
	if prop == "script":
		var sp := str(value).strip_edges()
		if sp == "":
			node.set_script(null)
			return "Removed script from " + str(node.name) + "."
		var scr := load(sp) as Script
		if scr == null:
			return "Error: could not load script '" + sp + "'."
		node.set_script(scr)
		return "Set script of " + str(node.name) + " to " + sp + "."
	var cur = node.get(prop)
	var v = _parse_value(value, cur)
	if typeof(cur) == TYPE_OBJECT and value is String:
		var spec := str(value).strip_edges()
		if spec.begins_with("res://"):
			var res = load(spec)
			if res != null:
				v = res
		else:
			var made := _make_resource(spec)
			if made != null:
				v = made
	var ur := plugin.get_undo_redo()
	ur.create_action("AI: set " + prop + " on " + str(node.name))
	ur.add_do_property(node, prop, v)
	ur.add_undo_property(node, prop, cur)
	ur.commit_action()
	return "Set %s.%s = %s" % [str(node.name), prop, str(v)]


func _create_node(args: Dictionary) -> String:
	var root := EditorInterface.get_edited_scene_root()
	if root == null:
		return "Error: no scene is open in the editor. Open or create a scene first."
	var type_name := str(args.get("type", "")).strip_edges()
	if type_name == "" or not ClassDB.class_exists(type_name) or not ClassDB.can_instantiate(type_name):
		return "Error: unknown or non-instantiable class '" + type_name + "'."
	var node: Node = ClassDB.instantiate(type_name)
	if node == null:
		return "Error: could not instantiate '" + type_name + "'."
	var node_name := str(args.get("name", "")).strip_edges()
	if node_name == "":
		node_name = type_name
	node.name = node_name
	var parent_path := str(args.get("parent_path", "."))
	var parent := _resolve_node(root, parent_path)
	if parent == null:
		node.free()
		return "Error: parent node not found: '" + parent_path + "'."
	var ur := plugin.get_undo_redo()
	ur.create_action("AI: add " + str(node.name))
	ur.add_do_method(parent, "add_child", node, true)
	ur.add_do_method(node, "set_owner", root)
	ur.add_do_reference(node)
	ur.add_undo_method(parent, "remove_child", node)
	ur.commit_action()
	var notes: Array = []
	var props = args.get("properties", {})
	if props is Dictionary:
		for k in props.keys():
			var msg := _apply_property(node, str(k), props[k])
			if msg.begins_with("Error"):
				notes.append(msg)
	EditorInterface.mark_scene_as_unsaved()
	var res := "Created node " + str(root.get_path_to(node)) + " (" + type_name + ")."
	if notes.size() > 0:
		res += "\n" + "\n".join(notes)
	return res


func _set_node_property(args: Dictionary) -> String:
	var root := EditorInterface.get_edited_scene_root()
	if root == null:
		return "Error: no scene is open in the editor."
	var node_path := str(args.get("node_path", "."))
	var node := _resolve_node(root, node_path)
	if node == null:
		return "Error: node not found: '" + node_path + "'."
	var prop := str(args.get("property", "")).strip_edges()
	if prop == "":
		return "Error: property name is empty."
	var res := _apply_property(node, prop, args.get("value", null))
	if res.begins_with("Error"):
		return res
	EditorInterface.mark_scene_as_unsaved()
	return res


func _delete_node(args: Dictionary) -> String:
	var root := EditorInterface.get_edited_scene_root()
	if root == null:
		return "Error: no scene is open in the editor."
	var node_path := str(args.get("node_path", ""))
	var node := _resolve_node(root, node_path)
	if node == null:
		return "Error: node not found: '" + node_path + "'."
	if node == root:
		return "Error: refusing to delete the scene root."
	var parent := node.get_parent()
	var ur := plugin.get_undo_redo()
	ur.create_action("AI: delete " + str(node.name))
	ur.add_do_method(parent, "remove_child", node)
	ur.add_do_reference(node)
	ur.add_undo_method(parent, "add_child", node, true)
	ur.add_undo_method(node, "set_owner", root)
	ur.commit_action()
	EditorInterface.mark_scene_as_unsaved()
	return "Deleted node " + node_path + "."


func _attach_script(args: Dictionary) -> String:
	var root := EditorInterface.get_edited_scene_root()
	if root == null:
		return "Error: no scene is open in the editor."
	var node_path := str(args.get("node_path", "."))
	var node := _resolve_node(root, node_path)
	if node == null:
		return "Error: node not found: '" + node_path + "'."
	var script_path := str(args.get("script_path", "")).strip_edges()
	var err := _check_path(script_path)
	if err != "":
		return err
	if not script_path.ends_with(".gd"):
		return "Error: script_path must end with .gd"
	if not FileAccess.file_exists(script_path):
		var content := str(args.get("content", ""))
		if content.strip_edges() == "":
			return "Error: script file does not exist and no content was given: " + script_path
		var w := _write_file({"path": script_path, "content": content})
		if w.begins_with("Error"):
			return w
	var scr := load(script_path) as Script
	if scr == null:
		return "Error: could not load script '" + script_path + "'."
	var ur := plugin.get_undo_redo()
	ur.create_action("AI: attach script to " + str(node.name))
	ur.add_do_method(node, "set_script", scr)
	ur.add_undo_method(node, "set_script", node.get_script())
	ur.commit_action()
	EditorInterface.mark_scene_as_unsaved()
	return "Attached %s to %s." % [script_path, str(root.get_path_to(node))]


func _save_scene() -> String:
	var root := EditorInterface.get_edited_scene_root()
	if root == null:
		return "Error: no scene is open in the editor."
	if root.scene_file_path == "":
		return "Error: the scene has never been saved. Use write_file on a .tscn path or save it in the editor."
	var err := EditorInterface.save_scene()
	if err != OK:
		return "Error: save failed (" + error_string(err) + ")."
	return "Saved " + root.scene_file_path


# ---------------------------------------------------------------------------
# Playtest
# ---------------------------------------------------------------------------

func _run_scene(args: Dictionary) -> String:
	var scene_path := str(args.get("scene_path", "")).strip_edges()
	if scene_path == "":
		scene_path = _current_scene_path()
	if scene_path == "":
		scene_path = str(ProjectSettings.get_setting("application/run/main_scene", ""))
	if scene_path == "":
		return "Error: no scene to run. Pass scene_path (res://...)."
	var frames := int(args.get("frames", 120))
	frames = clampi(frames, 5, 3600)
	var timeout_s := float(args.get("timeout_seconds", 20.0))
	var headless := bool(args.get("headless", false))
	var want_shot := bool(args.get("screenshot", true))
	var presses: Array = []
	if args.get("press", null) is Array:
		presses = args["press"]
	if OS.get_name() == "Android":
		# Android cannot start a second Godot process: use the editor's own Play instead.
		return await _run_scene_on_device(scene_path, frames, want_shot)
	var out_dir := OS.get_user_data_dir().path_join("ai_chat_playtest")
	DirAccess.make_dir_recursive_absolute(out_dir)
	var log_path := out_dir.path_join("playtest.log")
	var shot_path := out_dir.path_join("playtest.png")
	if FileAccess.file_exists(log_path):
		DirAccess.remove_absolute(log_path)
	if FileAccess.file_exists(shot_path):
		DirAccess.remove_absolute(shot_path)
	var exe := OS.get_executable_path()
	var child_args: Array = ["--path", ProjectSettings.globalize_path("res://")]
	if headless:
		child_args.append("--headless")
	child_args.append_array(["--script", "res://addons/ai_chat/playtest_helper.gd", "--"])
	child_args.append("--scene=" + scene_path)
	child_args.append("--frames=" + str(frames))
	if want_shot and not headless:
		child_args.append("--shot=" + shot_path)
	for p in presses:
		child_args.append("--press=" + str(p))
	var pid := _spawn_with_log(exe, child_args, log_path)
	if pid <= 0:
		return "Error: could not start Godot (pid=%d)." % pid
	var t0 := Time.get_ticks_msec()
	var timed_out := false
	var cancelled := false
	while OS.is_process_running(pid):
		if dock != null and dock.agent != null and dock.agent.stop_requested:
			OS.kill(pid)
			cancelled = true
			break
		if float(Time.get_ticks_msec() - t0) / 1000.0 > timeout_s:
			OS.kill(pid)
			timed_out = true
			break
		if dock != null and dock.is_inside_tree():
			await dock.get_tree().create_timer(0.15).timeout
		else:
			await Engine.get_main_loop().process_frame
	if cancelled:
		return "Cancelled by the user."
	var elapsed := float(Time.get_ticks_msec() - t0) / 1000.0
	var log_text := ""
	if FileAccess.file_exists(log_path):
		log_text = FileAccess.get_file_as_string(log_path)
	if log_text.find("[ai_chat] playtest: running") < 0:
		# The helper never started (no shell, or process creation blocked).
		return await _run_scene_on_device(scene_path, frames, want_shot)
	var errors: Array = []
	var lines := log_text.split("\n")
	for line in lines:
		if line.contains("ERROR") or line.contains("SCRIPT ERROR"):
			errors.append(line.strip_edges())
	var out: Array = []
	out.append("Ran scene %s for %d frames in %.1fs%s." % [scene_path, frames, elapsed, " (timed out)" if timed_out else ""])
	if frames != int(args.get("frames", 120)):
		out.append("(frames was clamped to %d)" % frames)
	if timed_out:
		out.append("The scene did not quit by itself in time; it was killed. Look for an infinite loop or a script that never finishes.")
	out.append("")
	if errors.size() > 0:
		out.append("Errors (%d):" % errors.size())
		for e in errors:
			out.append("  " + e)
	else:
		out.append("No errors found in the output.")
	out.append("")
	out.append("--- console output ---")
	out.append(_clip(log_text.strip_edges(), 12000))
	if want_shot and not headless:
		if FileAccess.file_exists(shot_path):
			last_images = [shot_path]
			out.append("")
			out.append("Screenshot saved to: " + shot_path)
		else:
			out.append("")
			out.append("No screenshot was produced (the scene may have crashed before the last frame).")
	return "\n".join(out)


func _run_blender(args: Dictionary) -> String:
	if OS.get_name() == "Android":
		return "Blender is not available on Android — there is no Blender build for phones. Run the addon on Windows, macOS or Linux to use Blender."
	var script := str(args.get("script", ""))
	var sp := str(args.get("script_path", "")).strip_edges()
	if sp != "":
		var perr := _check_path(sp)
		if perr != "":
			return perr
		if not FileAccess.file_exists(sp):
			return "Error: script not found: " + sp
		script = FileAccess.get_file_as_string(sp)
	if script.strip_edges() == "":
		return "Error: pass Python code in 'script' or a res:// .py path in 'script_path'."
	var exe := str(blender_path).strip_edges()
	if exe == "":
		exe = "blender"
	var dir := OS.get_user_data_dir().path_join("ai_chat_blender")
	DirAccess.make_dir_recursive_absolute(dir)
	var tmp_script := dir.path_join("script.py")
	var f := FileAccess.open(tmp_script, FileAccess.WRITE)
	if f == null:
		return "Error: could not write the temporary script."
	f.store_string(script)
	f.close()
	var log_path := dir.path_join("blender.log")
	if FileAccess.file_exists(log_path):
		DirAccess.remove_absolute(log_path)
	var child_args: Array = ["--background", "--python", tmp_script, "--", "--project", ProjectSettings.globalize_path("res://")]
	if args.get("args", null) is Array:
		for a in args["args"]:
			child_args.append(str(a))
	var timeout_s := float(args.get("timeout_seconds", 120.0))
	var pid := _spawn_with_log(exe, child_args, log_path)
	if pid <= 0:
		return "Error: could not start Blender. Set the Blender path in Settings (Windows example: C:\\Program Files\\Blender Foundation\\Blender 5.3\\blender.exe)."
	var t0 := Time.get_ticks_msec()
	var timed_out := false
	while OS.is_process_running(pid):
		if dock != null and dock.agent != null and dock.agent.stop_requested:
			OS.kill(pid)
			return "Cancelled by the user."
		if float(Time.get_ticks_msec() - t0) / 1000.0 > timeout_s:
			OS.kill(pid)
			timed_out = true
			break
		if dock != null and dock.is_inside_tree():
			await dock.get_tree().create_timer(0.15).timeout
		else:
			await Engine.get_main_loop().process_frame
	var log_text := ""
	if FileAccess.file_exists(log_path):
		log_text = FileAccess.get_file_as_string(log_path)
	var low := log_text.to_lower()
	if log_text.find("Blender") < 0 and (low.contains("not found") or low.contains("not recognized") or low.contains("no such file") or low.contains("command not found")):
		return "Blender was not found at '" + exe + "'. Set the Blender path in Settings (Windows example: C:\\Program Files\\Blender Foundation\\Blender 5.3\\blender.exe). Output:\n" + _clip(log_text, 800)
	var out: Array = []
	out.append("Blender ran for %.1fs%s." % [float(Time.get_ticks_msec() - t0) / 1000.0, " (timed out, killed)" if timed_out else ""])
	out.append("")
	out.append("--- blender output (tail) ---")
	out.append(_clip(log_text.strip_edges(), 6000))
	return "\n".join(out)


func _http_get(url: String, headers: Array) -> Dictionary:
	if http == null:
		return {"error": "no HTTP client"}
	http.timeout = 60.0
	var err := http.request(url, headers, HTTPClient.METHOD_GET)
	if err != OK:
		return {"error": "could not start request (" + error_string(err) + ")"}
	var res: Array = await http.request_completed
	var result_code: int = res[0]
	var code: int = res[1]
	var body: PackedByteArray = res[3]
	if result_code != HTTPRequest.RESULT_SUCCESS:
		return {"error": "network error (result %d)" % result_code}
	if code < 200 or code >= 300:
		return {"error": "HTTP %d: %s" % [code, body.get_string_from_utf8().substr(0, 200)]}
	return {"bytes": body}


func _search_images(args: Dictionary) -> String:
	var q := str(args.get("query", "")).strip_edges()
	if q == "":
		return "Error: query is empty."
	var count := clampi(int(args.get("count", 8)), 1, 20)
	var url := openverse_base + "/v1/images/?q=" + q.uri_encode() + "&page_size=" + str(count)
	var r := await _http_get(url, ["Accept: application/json"])
	if r.has("error"):
		return "Error: image search failed: " + str(r["error"])
	var body_text: String = (r["bytes"] as PackedByteArray).get_string_from_utf8()
	var parsed = JSON.parse_string(body_text)
	if not (parsed is Dictionary) or not parsed.has("results"):
		return "Error: unexpected search reply: " + body_text.substr(0, 200)
	var results: Array = parsed["results"]
	if results.is_empty():
		return "No images found for '" + q + "'."
	var out: Array = ["Found %d image(s) for '%s' (Openverse, openly licensed):" % [results.size(), q]]
	var i := 0
	for it in results:
		i += 1
		if not (it is Dictionary):
			continue
		out.append("%d. %s" % [i, str(it.get("title", "(no title)")).substr(0, 80)])
		out.append("   url: " + str(it.get("url", "")))
		out.append("   license: %s | creator: %s | %dx%d" % [str(it.get("license", "")), str(it.get("creator", "")), int(it.get("width", 0)), int(it.get("height", 0))])
	out.append("")
	out.append("Use download_image(url, res://art/<name>.png) to save one, then generate_3d_model(path).")
	return "\n".join(out)


func _download_image(args: Dictionary) -> String:
	var url := str(args.get("url", "")).strip_edges()
	var path := str(args.get("path", "")).strip_edges()
	if url == "":
		return "Error: url is empty."
	if path == "":
		return "Error: path is empty (use something like res://art/car.png)."
	var perr := _check_path(path)
	if perr != "":
		return perr
	var r := await _http_get(url, ["Accept: */*"])
	if r.has("error"):
		return "Error: image download failed: " + str(r["error"])
	var bytes: PackedByteArray = r["bytes"]
	if bytes.size() == 0:
		return "Error: the download was empty."
	if not DirAccess.dir_exists_absolute(path.get_base_dir()):
		DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		return "Error: could not write " + path + " (" + error_string(FileAccess.get_open_error()) + ")"
	f.store_buffer(bytes)
	f.close()
	var fs := EditorInterface.get_resource_filesystem()
	if fs != null:
		fs.update_file(path)
	return "Saved %s (%d bytes). Next: generate_3d_model(%s)" % [path, bytes.size(), path]


func _generate_3d_model(args: Dictionary) -> String:
	if hf3d == null:
		return "Error: image-to-3D is not available."
	var image := str(args.get("image", "")).strip_edges()
	var perr := _check_path(image)
	if perr != "":
		return perr
	if not FileAccess.file_exists(image):
		return "Error: image not found: " + image
	var space_arg := str(args.get("space", "")).strip_edges()
	if space_arg != "":
		hf3d.space = space_arg
	var r: Dictionary = await hf3d.generate(image)
	return str(r.get("text", "Error: no result."))


## A new image or audio file is not loadable until the editor imports it.
## reimport_files() does that straight away, even in a folder the editor's
## filesystem has not scanned yet.
func _force_import(path: String) -> void:
	var low := path.to_lower()
	if not (low.ends_with(".png") or low.ends_with(".jpg") or low.ends_with(".jpeg") or low.ends_with(".webp") or low.ends_with(".svg") or low.ends_with(".wav") or low.ends_with(".ogg") or low.ends_with(".mp3")):
		return
	var fs := EditorInterface.get_resource_filesystem()
	if fs != null:
		fs.reimport_files(PackedStringArray([path]))


func _builtin_texture(args: Dictionary) -> String:
	var dir := "res://addons/ai_chat/textures/"
	var name := str(args.get("name", "")).strip_edges().to_lower()
	if name == "":
		var d := DirAccess.open(dir)
		if d == null:
			return "No built-in textures."
		var names: Array = []
		d.list_dir_begin()
		var f := d.get_next()
		while f != "":
			if f.ends_with(".png") and not f.ends_with(".import"):
				names.append(f.get_basename())
			f = d.get_next()
		d.list_dir_end()
		names.sort()
		return "Built-in textures (%d): %s\nCopy one with builtin_texture(name, path), e.g. builtin_texture(\"grass\", \"res://art/grass.png\")." % [names.size(), ", ".join(names)]
	if not name.ends_with(".png"):
		name += ".png"
	var src := dir + name
	if not FileAccess.file_exists(src):
		return "No built-in texture named '" + name.get_basename() + "'. Call builtin_texture() to list them."
	var dest := str(args.get("path", "")).strip_edges()
	if dest == "":
		dest = "res://art/" + name
	elif not dest.begins_with("res://"):
		dest = "res://art/" + dest
	if not dest.ends_with(".png"):
		dest += ".png"
	var perr := _check_path(dest)
	if perr != "":
		return perr
	var bytes := FileAccess.get_file_as_bytes(src)
	if bytes.is_empty():
		return "Error: could not read the built-in texture."
	var ddir := dest.get_base_dir()
	if not DirAccess.dir_exists_absolute(ddir):
		DirAccess.make_dir_recursive_absolute(ddir)
	var fw := FileAccess.open(dest, FileAccess.WRITE)
	if fw == null:
		return "Error: could not write " + dest
	fw.store_buffer(bytes)
	fw.close()
	var fs := EditorInterface.get_resource_filesystem()
	if fs != null:
		fs.update_file(dest)
		fs.reimport_files(PackedStringArray([dest]))
	return "Copied built-in texture '%s' to %s (%d bytes). Use set_node_property(node, \"texture\", \"%s\")." % [name.get_basename(), dest, bytes.size(), dest]


func _image_info(args: Dictionary) -> String:
	var path := str(args.get("path", "")).strip_edges()
	var perr := _check_path(path)
	if perr != "":
		return perr
	if not FileAccess.file_exists(path):
		return "Error: file not found: " + path
	var img := Image.new()
	var err := img.load(path)
	if err != OK:
		return "Error: '" + path + "' is not an image Godot can read (" + error_string(err) + ")."
	return "%s: %d x %d px, format %s, has alpha: %s" % [path, img.get_width(), img.get_height(), str(img.get_format()), str(img.detect_alpha() != Image.ALPHA_NONE)]


func _slice_sheet(args: Dictionary) -> String:
	var path := str(args.get("path", "")).strip_edges()
	var perr := _check_path(path)
	if perr != "":
		return perr
	if not FileAccess.file_exists(path):
		return "Error: file not found: " + path
	var cw := int(args.get("cell_w", 0))
	var ch := int(args.get("cell_h", 0))
	if cw <= 0 or ch <= 0:
		return "Error: cell_w and cell_h must be positive. Call image_info(path) first to see the sheet size."
	var out_dir := str(args.get("out_dir", "res://art/frames/")).strip_edges()
	var prefix := str(args.get("prefix", "frame_")).strip_edges()
	if prefix == "":
		prefix = "frame_"
	perr = _check_path(out_dir)
	if perr != "":
		return perr
	var img := Image.new()
	if img.load(path) != OK:
		return "Error: could not read the image " + path
	var cols := img.get_width() / cw
	var rows := img.get_height() / ch
	if cols < 1 or rows < 1:
		return "Error: %dx%d cell does not fit a %dx%d image." % [cw, ch, img.get_width(), img.get_height()]
	if not DirAccess.dir_exists_absolute(out_dir):
		DirAccess.make_dir_recursive_absolute(out_dir)
	var written: Array = []
	var idx := 0
	for r in range(rows):
		for c in range(cols):
			var sub := img.get_region(Rect2i(c * cw, r * ch, cw, ch))
			var out := out_dir.path_join(prefix + str(idx) + ".png")
			if sub.save_png(out) != OK:
				return "Error: could not write " + out
			written.append(out)
			idx += 1
	var fs := EditorInterface.get_resource_filesystem()
	if fs != null:
		for w in written:
			_force_import(w)
	return "Wrote %d frame(s) of %dx%d from %s into %s: %s" % [written.size(), cw, ch, path, out_dir, ", ".join(written).substr(0, 600)]


func _extract_zip(args: Dictionary) -> String:
	var path := str(args.get("path", "")).strip_edges()
	var perr := _check_path(path)
	if perr != "":
		return perr
	if not FileAccess.file_exists(path):
		return "Error: file not found: " + path
	var dest := str(args.get("dest", "")).strip_edges()
	if dest == "":
		dest = path.get_base_dir()
	perr = _check_path(dest)
	if perr != "":
		return perr
	var zr := ZIPReader.new()
	if zr.open(path) != OK:
		return "Error: could not open " + path + " as a zip."
	var files := zr.get_files()
	var count := 0
	var skipped := 0
	for f in files:
		if f.ends_with("/"):
			continue
		var rel := str(f).replace("\\", "/")
		if rel.contains("..") or rel.begins_with("/"):
			skipped += 1
			continue
		var out := dest.path_join(rel)
		var ddir := out.get_base_dir()
		if not DirAccess.dir_exists_absolute(ddir):
			DirAccess.make_dir_recursive_absolute(ddir)
		var data := zr.read_file(f)
		var fw := FileAccess.open(out, FileAccess.WRITE)
		if fw == null:
			skipped += 1
			continue
		fw.store_buffer(data)
		fw.close()
		count += 1
	zr.close()
	var msg := "Extracted %d file(s) from %s into %s." % [count, path, dest]
	if skipped > 0:
		msg += " Skipped %d (unsafe path or could not write)." % skipped
	return msg


func _run_editor_script(args: Dictionary) -> String:
	var code := str(args.get("code", ""))
	if code.strip_edges() == "":
		return "Error: empty code."
	# Normalise indentation first: models mix 4 spaces and tabs, and GDScript
	# refuses mixed indentation.
	var norm: Array = []
	var defines_func := ""
	for line in code.split("\n"):
		var l := str(line).strip_edges(false, true)
		if l.strip_edges() == "":
			norm.append("")
			continue
		var indent := ""
		var rest := l
		while rest.begins_with("\t") or rest.begins_with("    ") or rest.begins_with("  "):
			if rest.begins_with("\t"):
				indent += "\t"
				rest = rest.substr(1)
			elif rest.begins_with("    "):
				indent += "\t"
				rest = rest.substr(4)
			else:
				indent += "\t"
				rest = rest.substr(2)
		rest = rest.lstrip(" ")
		norm.append(indent + rest)
		if indent == "" and rest.begins_with("func "):
			var nm := rest.substr(5)
			var p := nm.find("(")
			if p > 0:
				defines_func = nm.substr(0, p).strip_edges()
	var src := ""
	if defines_func != "":
		# The snippet defines its own function(s) — a bare "func x():" inside
		# run() would be a lambda. Use the snippet as the class body and call
		# the first function.
		src = "extends RefCounted\n" + "\n".join(norm) + "\nfunc run():\n\tvar __r = " + defines_func + "()\n\treturn __r\n"
	else:
		src = "extends RefCounted\nfunc run():\n"
		for l in norm:
			src += ("\t" + l + "\n") if l != "" else "\n"
	var before := 0
	if error_log != null:
		before = error_log.entries.size()
	var gd := GDScript.new()
	gd.source_code = src
	if gd.reload() != OK:
		var errs: Array = []
		if error_log != null:
			var arr: Array = error_log.entries
			for i in range(before, arr.size()):
				errs.append(str(arr[i]))
		var msg := "Error: the script did not compile."
		if errs.size() > 0:
			msg += "\n" + "\n".join(errs.slice(0, 8))
		else:
			msg += " Check the syntax: indentation inside if/for, colons, and that every name exists."
		return msg
	var obj = gd.new()
	if obj == null:
		return "Error: could not create the script object."
	# Capture print() output too: the model often prints the file it read
	# instead of returning it, and an empty answer made it loop.
	var lg = _PrintLogger.new() if OS.has_method("add_logger") else null
	if lg != null:
		OS.add_logger(lg)
	var r = obj.call("run")
	if lg != null:
		OS.remove_logger(lg)
	var printed := ""
	if lg != null:
		printed = "\n".join(lg.lines).strip_edges()
	if r == null:
		if printed != "":
			return "OK. It printed:\n" + printed
		return "OK (no return value). To get a value back, use `return ...` instead of print()."
	if printed != "":
		return "OK: " + str(r) + "\nIt printed:\n" + printed
	return "OK: " + str(r)


func _set_project_setting(args: Dictionary) -> String:
	var name := str(args.get("name", "")).strip_edges()
	if name == "":
		return "Error: give a setting name, e.g. application/run/main_scene."
	var has_value := args.has("value")
	if not has_value:
		var cur = ProjectSettings.get_setting(name)
		if cur == null and not ProjectSettings.has_setting(name):
			return "No setting named '" + name + "'. Check the name (e.g. application/run/main_scene)."
		return name + " = " + str(cur)
	var value = _parse_value(str(args.get("value", "")), ProjectSettings.get_setting(name))
	ProjectSettings.set_setting(name, value)
	var err := ProjectSettings.save()
	if err != OK:
		return "Error: set '" + name + "' but saving project.godot failed (" + error_string(err) + ")."
	return "Set " + name + " = " + str(value) + " and saved project.godot."


func _godot_api(args: Dictionary) -> String:
	var cls := str(args.get("class", "")).strip_edges()
	var search := str(args.get("search", "")).strip_edges()
	if cls == "" and search == "":
		return "Pass a class name, e.g. {\"class\": \"SpriteFrames\"}, or a member name to search, e.g. {\"search\": \"texture_filter\"}."
	if cls != "":
		if not ClassDB.class_exists(cls):
			return "No class named '" + cls + "'. Check the spelling (e.g. SpriteFrames, ImageTexture, CanvasItem, CharacterBody2D)."
		var out: Array = []
		out.append(cls + "   inherits " + str(ClassDB.get_parent_class(cls)))
		var props: Array = []
		for p in ClassDB.class_get_property_list(cls, false):
			var pname := str(p.get("name", ""))
			if pname == "" or pname.begins_with("_") or pname == "script":
				continue
			props.append(pname + ": " + type_string(int(p.get("type", 0))))
		out.append("")
		out.append("properties: " + (", ".join(props) if props.size() > 0 else "(none)"))
		var methods: Array = []
		for m in ClassDB.class_get_method_list(cls, false):
			var mname := str(m.get("name", ""))
			if mname.begins_with("_"):
				continue
			var parts: Array = []
			for a in m.get("args", []):
				parts.append(str(a.get("name", "")) + ": " + type_string(int(a.get("type", 0))))
			var sig := mname + "(" + ", ".join(parts) + ")"
			var rt := int((m.get("return", {}) as Dictionary).get("type", 0))
			if rt != TYPE_NIL:
				sig += " -> " + type_string(rt)
			methods.append(sig)
		out.append("")
		out.append("methods: " + (", ".join(methods) if methods.size() > 0 else "(none)"))
		var sigs: Array = []
		for sg in ClassDB.class_get_signal_list(cls, false):
			sigs.append(str(sg.get("name", "")))
		if sigs.size() > 0:
			out.append("")
			out.append("signals: " + ", ".join(sigs))
		return "\n".join(out)
	# search for a member name across classes
	var hits: Array = []
	for c in ClassDB.get_class_list():
		if hits.size() >= 40:
			break
		if ClassDB.class_has_method(c, search):
			hits.append(c + "." + search + "()")
			continue
		if ClassDB.class_has_integer_constant(c, search):
			hits.append(c + "." + search + " (constant)")
			continue
		for p in ClassDB.class_get_property_list(c, false):
			if str(p.get("name", "")) == search:
				hits.append(c + "." + search + " (property)")
				break
	if hits.is_empty():
		return "Nothing called '" + search + "' found on any Godot class. It probably does not exist — check the spelling."
	return "Classes that have '" + search + "':\n" + "\n".join(hits)


func _get_editor_errors(args: Dictionary) -> String:
	if error_log == null:
		return "Error capture is not available in this Godot version."
	var arr: Array = error_log.entries
	if arr.is_empty():
		return "No errors recorded in the editor."
	var limit := int(args.get("limit", 30))
	if limit <= 0:
		limit = 30
	var start := maxi(0, arr.size() - limit)
	var out: Array = []
	for i in range(start, arr.size()):
		out.append(str(arr[i]))
	var text := "\n".join(out)
	if bool(args.get("clear", false)):
		arr.clear()
	return text


## Compiles every project script and returns the failures.
func _compile_check() -> Dictionary:
	var files: Array = []
	_walk("res://", files, 4000)
	var checked := 0
	var failed: Array = []
	var errs: Array = []
	for f in files:
		if not f.ends_with(".gd"):
			continue
		if f.begins_with("res://addons/ai_chat/") or f.begins_with("res://addons/godot_mcp_bridge/"):
			continue
		checked += 1
		var before := 0
		if error_log != null:
			before = error_log.entries.size()
		var scr = ResourceLoader.load(f, "", ResourceLoader.CACHE_MODE_IGNORE)
		var ok := scr != null
		if ok and scr is GDScript:
			ok = scr.reload() == OK
		var new_errs: Array = []
		if error_log != null:
			var arr: Array = error_log.entries
			for i in range(before, arr.size()):
				new_errs.append(str(arr[i]))
		var in_use := false
		for e in new_errs:
			if e.contains("Cannot reload script while instances exist"):
				in_use = true
		if in_use:
			# A script that is already running in the editor (a @tool script) cannot
			# be reloaded; that is not a compile error. Drop the noise entry.
			if error_log != null:
				error_log.entries.resize(before)
			ok = true
		if not ok:
			failed.append(f)
			for e in new_errs:
				errs.append(e)
	return {"checked": checked, "failed": failed, "errors": errs}


## Used when a separate Godot process cannot be started (Android): compile-check
## the scripts, then start the game through the editor's own Play (the same
## thing the Play button does) and report whether it actually started.
func _run_scene_on_device(scene_path: String, frames: int, want_shot: bool) -> String:
	var tree := Engine.get_main_loop() as SceneTree
	var out: Array = []
	var cc := _compile_check()
	if cc["failed"].size() > 0 or cc["errors"].size() > 0:
		out.append("Could not start the game: the project scripts do not compile.")
		if cc["errors"].size() > 0:
			out.append("Errors (%d):" % cc["errors"].size())
			for e in cc["errors"]:
				out.append("  " + str(e))
		if cc["failed"].size() > 0:
			out.append("Scripts that failed to compile: " + ", ".join(cc["failed"]))
		out.append("Fix these, then call run_scene again.")
		return "\n".join(out)
	if not EditorInterface.has_method("play_custom_scene") or not EditorInterface.has_method("is_playing_scene"):
		out.append("Compiled %d script(s): no errors." % cc["checked"])
		out.append("This Godot version cannot start the game from a plugin (needs Godot 4.3+). Press the Play button yourself.")
		return "\n".join(out)
	# A Play-window run keeps running until it is stopped. If a previous run is
	# still going, stop it first: starting another one on top of it is what
	# makes the editor choke and can crash it.
	if EditorInterface.is_playing_scene() and EditorInterface.has_method("stop_playing_scene"):
		EditorInterface.stop_playing_scene()
		var tw := Time.get_ticks_msec()
		while EditorInterface.is_playing_scene() and Time.get_ticks_msec() - tw < 3000:
			if tree != null:
				await tree.process_frame
			else:
				break
	var err_start := 0
	if error_log != null:
		err_start = error_log.entries.size()
	EditorInterface.play_custom_scene(scene_path)
	var t0 := Time.get_ticks_msec()
	var started := false
	while Time.get_ticks_msec() - t0 < 8000:
		if tree != null:
			await tree.process_frame
		if EditorInterface.is_playing_scene():
			started = true
			break
	if not started:
		out.append("Compiled %d script(s): no errors." % cc["checked"])
		out.append("The editor did not start the game when asked to play %s (it did not open). Press the Play button yourself, then tell me what you see." % scene_path)
		return "\n".join(out)
	var run_secs := maxf(2.0, float(frames) / 60.0)
	var ts := Time.get_ticks_msec()
	while Time.get_ticks_msec() - ts < int(run_secs * 1000.0):
		if tree != null:
			await tree.process_frame
	var new_errors: Array = []
	if error_log != null:
		var arr: Array = error_log.entries
		for i in range(err_start, arr.size()):
			new_errors.append(str(arr[i]))
	out.append("Started %s in the editor's Play window (the same as pressing Play). It is running now, for about %.1fs so far." % [scene_path, run_secs])
	out.append("")
	if new_errors.size() > 0:
		out.append("Errors logged while it ran (%d):" % new_errors.size())
		for e in new_errors:
			out.append("  " + e)
	else:
		out.append("No errors were logged while it ran. Note: a Play-window run does not capture the game's own console — its errors show only in the editor's Debugger panel. If the user pastes an error from there, that error is real: fix it.")
	out.append("")
	out.append("Press the editor's Stop button, or call stop_scene, to stop the game.")
	return "\n".join(out)


func _stop_scene() -> String:
	if not EditorInterface.has_method("stop_playing_scene"):
		return "This Godot version cannot stop the game from a plugin."
	if not EditorInterface.is_playing_scene():
		return "No scene is running."
	EditorInterface.stop_playing_scene()
	return "Stopped the running scene."


## Starts the Godot child process through a small shell script so its stdout
## and stderr are captured into log_path (Godot 4.2 has no --log-file flag).
func _spawn_with_log(exe: String, args: Array, log_path: String) -> int:
	var out_dir := log_path.get_base_dir()
	if OS.get_name() == "Windows":
		var bat := out_dir.path_join("run_playtest.bat")
		var f := FileAccess.open(bat, FileAccess.WRITE)
		if f == null:
			return -1
		var parts: Array = []
		for a in args:
			parts.append(_win_quote(str(a)))
		f.store_string("@echo off\r\n" + _win_quote(exe) + " " + " ".join(parts) + " > " + _win_quote(log_path) + " 2>&1\r\n")
		f.close()
		return OS.create_process("cmd.exe", ["/c", bat])
	var sh := out_dir.path_join("run_playtest.sh")
	var f2 := FileAccess.open(sh, FileAccess.WRITE)
	if f2 == null:
		return -1
	var parts2: Array = []
	for a in args:
		parts2.append(_sh_quote(str(a)))
	f2.store_string("#!/bin/sh\nexec " + _sh_quote(exe) + " " + " ".join(parts2) + " > " + _sh_quote(log_path) + " 2>&1\n")
	f2.close()
	return OS.create_process("/bin/sh", [sh])


func _sh_quote(s: String) -> String:
	return "'" + s.replace("'", "'\\''") + "'"


func _win_quote(s: String) -> String:
	return "\"" + s.replace("\"", "\\\"") + "\""


func _clip(s: String, n: int) -> String:
	if s.length() <= n:
		return s
	return s.substr(0, n) + " ...[truncated]"


## Captures what a run_editor_script snippet prints, so the model can see it.
class _PrintLogger extends Logger:
	var lines: Array = []

	func _log_message(message: String, error: bool) -> void:
		lines.append(str(message))

	func _log_error(function: String, file: String, line: int, code: String, rationale: String, editor_notify: bool, error_type: int, script_backtraces: Array) -> void:
		pass
