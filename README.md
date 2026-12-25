# AI Chat Agent — Godot editor addon

Version 1.5.0 · Godot 4.2+ · Windows / macOS / Linux
Tested on Godot 4.2.2 and Godot 4.8-stable (headless editor + playtest).

A chat panel inside the Godot editor. You describe a job, the AI reads your
project, edits scripts and scenes, runs the game to check its work, and reports
back — like Ziva, but with your own API key and any OpenAI-compatible
chat-completions endpoint.

## Install

1. Copy the `addons/ai_chat` folder into your project's `addons` folder, next to
   `project.godot`, so this exists:

   ```
   project.godot
   addons/
   └── ai_chat/
       └── plugin.cfg
   ```

2. Open the project in Godot, then **Project → Project Settings → Plugins** and
   tick **AI Chat Agent**.
3. The **AI Chat Agent** dock appears on the right side of the editor.

## Sarvam API key (one-time setup)

The addon talks to Sarvam's chat API (`https://api.sarvam.ai/v2`, model
`sarvam-105b`). Sarvam authenticates its API with an **API subscription key** —
there is no OAuth / "sign in" flow for third-party apps, so the key has to be
pasted once:

1. In the dock, open **Settings** and click **Open Sarvam API keys page**
   (goes to `https://indus.sarvam.ai/key-management`).
2. Sign in to the Sarvam dashboard, create a key and copy it — the dashboard
   shows the key only once.
3. Paste it into the **API key** field (the **Paste** button fills it from your
   clipboard) and press **Save settings**.

If the `SARVAM_API_KEY` environment variable is set when the editor starts and
no key is saved yet, the addon uses that value automatically — handy for a
machine where the key is already in your environment.

The key is stored in `user://ai_chat_agent.cfg` on your machine in plain text
and is sent as both `api-subscription-key` and `Authorization: Bearer`.

## Settings

Open **Settings** in the dock and fill in:

| Field | Default | Notes |
| --- | --- | --- |
| API base URL | `https://api.sarvam.ai/v2` | Leave this as is for Sarvam. The addon POSTs to `<base>/chat/completions`. |
| API key | — | Your Sarvam API subscription key. |
| Model | `sarvam-105b` | Must support tool calling. |
| Max steps | `60` | How many model round-trips one message may use. |
| Send playtest screenshots | off | Sends the playtest PNG to the model. Only enable with a vision model. |
| HF token | — | Free Hugging Face token for image-to-3D. The **Get token** button opens huggingface.co/settings/tokens/new; create, copy, paste. |
| HF Space | `stabilityai/TripoSR` | Which Hugging Face Space to call. Others: `tencent/Hunyuan3D-2`, `microsoft/TRELLIS.2`. |
| Blender | — | Path to `blender.exe` on a PC (leave empty if `blender` is on PATH). Not used on Android. |

Settings are saved to `user://ai_chat_agent.cfg` in plain text (the key is not
encrypted — keep that file private).

## Connect Indus Cowork (MCP bridge)

Indus Cowork (indus.sarvam.ai/indus) can add your own connector: a server
address that speaks MCP over HTTP and offers tools. The second addon in this
zip, `addons/godot_mcp_bridge`, runs that server inside the Godot editor and
exposes the same 13 tools.

1. Enable both plugins: **AI Chat Agent** and **Godot MCP Bridge**.
2. In the Godot MCP Bridge dock press **Start**. It listens on
   `http://127.0.0.1:8765/mcp` with a generated shared key.
3. Indus runs in Sarvam's cloud and cannot reach `127.0.0.1` on your PC. Expose
   the port with a tunnel, e.g. `cloudflared tunnel --url http://127.0.0.1:8765`
   (free, no account), and note the `https://<something>.trycloudflare.com` URL
   it prints.
4. In Indus Cowork: **Connectors → Add your own connector** → URL =
   `https://<tunnel-host>/mcp`, sign-in = shared key, paste the key from the
   dock. Test the connection, then attach the connector to your chat/agent.
5. Chat in Indus — the model can now call the Godot tools.

Rules the bridge enforces:

- the shared key is required on every request (`Authorization: Bearer <key>`);
  requests without it get HTTP 401
- **Allow edits** and **Allow running scenes** switches — with a switch off the
  tool answers "Blocked" and does nothing
- 60 requests per minute
- the tool layer refuses paths outside `res://`, blocks `addons/ai_chat`, and
  refuses to delete the scene root
- every call is logged in the bridge dock

Anyone with the tunnel URL *and* the key can drive your editor while the bridge
is running — stop it (Stop button) when you are done. Keep the Godot editor open
on the machine where the project lives.

## Using it

Type a request and press **Send** (or Ctrl+Enter), for example:

- "Add a double jump to the player script and run the scene to check it."
- "Create a main menu scene with Play / Quit buttons."
- "The game throws a null instance error when I start it — find and fix it."
- "Make a Label called Score in the HUD and attach a script that shows Game.score."

**Buttons**

- **Stop** — cancels the current turn (also kills a running playtest).
- **Clear** — clears the conversation.
- **Copy log** — copies the whole chat transcript to the clipboard.
- **Undo files** — restores every file the agent overwrote or created during the
  last request. Scene edits made through the tools are in Godot's own undo
  history (Ctrl+Z in the editor).

## Tools the agent can use

| Tool | What it does |
| --- | --- |
| `get_project_info` | project.godot, main scene, file list |
| `list_files` | list `res://` files, optional filter |
| `read_file` | read a text file |
| `write_file` | create or overwrite a file (backed up for Undo files) |
| `search_files` | case-insensitive text search across the project |
| `get_scene_tree` | node tree of the open scene or a scene file (paths, classes, scripts) |
| `open_scene` | open a scene in the editor |
| `create_node` | add a node to the open scene (undoable) |
| `set_node_property` | set a property, e.g. `Vector2(10, 20)` / `Color(1,0,0,1)` (undoable) |
| `delete_node` | delete a node (undoable) |
| `attach_script` | attach a .gd script to a node, creating the file if needed |
| `save_scene` | save the open scene |
| `get_editor_errors` | latest errors the editor logged — script parse errors, runtime errors, failed loads (needs Godot 4.5+ for the capture) |
| `stop_scene` | stop the scene running in the editor's Play window |
| `search_images` | search the web for openly licensed images (Openverse API, no key) |
| `download_image` | download an image URL into the project (`res://art/…`) |
| `generate_3d_model` | image → 3D model (.glb) through a free Hugging Face Space, saved under `res://models/` |
| `run_blender` | PC only: run a bpy Python script in `blender --background --python`, returns Blender's output |
| `run_scene` | playtest: run a scene in a second Godot process, capture output, errors and a screenshot; optional simulated input |

## Seeing errors the editor shows

On Godot 4.5+ the addon installs a `Logger` (OS.add_logger) that records every
error the editor logs — script parse errors such as
`Parse Error: Cannot assign a value of type "float" as "Vector2". (res://enemy.gd:4)`,
runtime errors and failed loads. The agent reads them with the
`get_editor_errors` tool, so it can fix a script that does not compile.

On Godot 4.2–4.4 this capture is not available; the agent only sees errors from
a playtest run.

## Blender (PC only)

On Windows, macOS or Linux the agent can drive Blender headless:

- Set the **Blender** path in Settings (e.g.
  `C:\Program Files\Blender Foundation\Blender 5.3\blender.exe`), or leave it
  empty if `blender` is on your PATH.
- `run_blender(script)` writes your bpy Python to a temp file and runs
  `blender --background --python script.py -- --project <project folder>`.
  The script gets `--project <folder>` in `sys.argv` and can export a `.glb`
  into that project's `models/` folder; the agent then adds a `MeshInstance3D`
  to a scene.

Blender is not available on Android (no Android build), so the tool answers
"Blender is not available on Android" there.

## Finding art (free image search)

`search_images(query, count)` asks the Openverse API for openly licensed
pictures and returns titles, image URLs, licence and creator. `download_image`
saves one into `res://art/…`, ready for `generate_3d_model`.

No key is needed, but anonymous use is limited (about 20 requests/min and 200 a
day; Openverse tightened anonymous image searches to roughly 10 a day per IP).
Registering a free Openverse app raises the limits.

## Making a 3D model from an image (free)

`generate_3d_model(image, space?)` turns a photo in your project into a `.glb`:

1. it uploads the image to a public Hugging Face Space (Gradio API),
2. asks the Space to reconstruct it, waits for the result,
3. downloads the model and saves it to `res://models/<image name>.glb`.

You need a **free Hugging Face token** (huggingface.co/settings/tokens) pasted in
Settings — public Spaces run on ZeroGPU and give a free account about 5 minutes
of GPU time a day (anonymous callers share a smaller pool). Queues and
"exceeded your ZeroGPU quota" errors are normal; try again later or pick a
different Space in Settings (`stabilityai/TripoSR`, `tencent/Hunyuan3D-2`,
`microsoft/TRELLIS.2`, …).

It works from the phone because the GPU work happens on Hugging Face. The result
is an approximation of the photo — not an exact model.

## How playtest works

`run_scene` launches your project's Godot executable again with
`--script res://addons/ai_chat/playtest_helper.gd`, which loads the scene, runs
it for N frames, captures the last frame to a PNG and quits. Output and errors
are read back from a log file in the Godot user-data folder:

- `<user data>/ai_chat_playtest/playtest.log`
- `<user data>/ai_chat_playtest/playtest.png`

Options: `frames` (default 120), `timeout_seconds` (default 20, the process is
killed after it), `screenshot` (default true), `headless` (no window, no
rendering, no screenshot) and `press` — simulated input such as
`["ui_right@30", "Space@60"]` (action or key name, then the frame).

A window will briefly open on your screen while a normal (non-headless)
playtest runs.

**On the Android editor** a second Godot process cannot be started, so
`run_scene` works in three steps instead:

1. compiles every project script and returns any errors;
2. starts the game the same way the editor's Play button does (Godot 4.3+) and
   reports whether the editor really opened it;
3. lets it run a few seconds, reports any errors logged while it ran, and leaves
   the game running — call `stop_scene` or press the editor's Stop button.

Screenshots need a desktop display.

## Limitations

- No streaming: the reply appears when the model finishes the step.
- No image/3D asset generation (Ziva does that; this addon only edits text,
  scenes and runs the game).
- The model must support OpenAI-style tool calling.
- Screenshots need a real display; in `--headless` runs no screenshot is taken.
- The playtest runs the scene on its own — autoloads are loaded, but the editor
  is not involved, so editor-only code does not run there.
- Files under `res://addons/ai_chat/` are protected from the agent.
- The agent only touches `res://`. Files outside the project are refused.

## Files

```
addons/ai_chat/
├── plugin.cfg            plugin entry point
├── plugin.gd             EditorPlugin: adds the dock
├── chat_dock.gd          chat UI, settings, file backups / Undo files
├── agent.gd              request loop, tool-call handling, settings storage
├── tools.gd              the 13 tools above
├── playtest_helper.gd    runs inside the playtest process
└── icon.svg

addons/godot_mcp_bridge/   (second plugin: MCP server for Indus Cowork etc.)
├── plugin.cfg
├── plugin.gd
├── bridge_dock.gd        Start/Stop, port, shared key, allow-edit/run switches, log
└── mcp_server.gd         Streamable-HTTP MCP server (JSON-RPC: initialize, tools/list, tools/call)
```
