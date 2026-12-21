# Hermes View

A native macOS live preview companion for [Hermes](https://github.com/NousResearch/hermes-agent) coding sessions.

Open your Hermes terminal as usual — Hermes View follows your active session automatically (or any folder you drop onto it) and renders live visual previews as your agent builds.

## What It Previews Automatically

- **Web, HTML, SVG & Three.js:** Live WebKit preview with bundled Three.js 0.160.0 and automatic reload on save (plus inline HTML/SVG/Three.js code blocks in agent replies).
- **Images & Video:** PNG, JPG, WebP, GIF, SVG, HEIC, AVIF, MP4, MOV, M4V with filmstrip version history.
- **Universal Agent Drop Folder (`.hermes-preview/`):** Any project or framework (Unity, Blender, SwiftUI, React, Python, Rust, etc.) can drop images, HTML, or videos into `<project>/.hermes-preview/` and Hermes View displays them live.
- **Godot 4 (Live 3D SceneKit):** Extracts geometry from Godot 4 scenes/scripts into an interactive orbit/pan/zoom SceneKit viewport with click-to-inspect source lines, plus a one-click sandboxed **Test** runner.
- **Unreal Engine 5 (Live 3D + Periodic Offscreen Renders):**
  - Instant SceneKit 3D reconstruction from Unreal Python world-builder scripts (`import unreal` + `StaticMeshActor` / `PointLight` / `Material`) with zero GPU overhead while your agent codes.
  - Optional detached offscreen UE5 Metal snapshots (`ue_snap.py`) into `Saved/Screenshots/` — change-gated with a 45-minute cooldown (configurable in `config.json` or the `…` menu) so it never fights local LLMs for GPU/RAM.
  - Automatically picks up `Saved/AutoScreenshot.png` and `Saved/Screenshots/*.png`.
- **Projects Tab (`⌘P`):** Every folder Hermes works in is saved on its own (and survives session compaction), with a thumbnail of its latest preview. Click a project to copy a ready-to-paste command, in one of three forms:
  - **Start** — `hermes --in <folder>` starts Hermes in the project.
  - **Resume** — `hermes --in <folder> --resume latest` reopens the project's most recent session.
  - **In chat** — a line you can paste into a Hermes session that is already running.

  Hover a row to start Hermes there in a new Terminal window, watch the folder without a session, or pin it to the top. Filter by name, path or engine; add folders with **Add** or by dropping them on the window.
- **Optional Remote SSH Mirroring:** Configure any SSH host alias from `~/.ssh/config` via **… → Configure Remote SSH Host…** (or `HERMES_VIEW_REMOTE_HOST`) to mirror remote Hermes sessions over your existing SSH connection.

## Requirements

- macOS 15+ (Apple Silicon)
- Xcode Command Line Tools (`swiftc`, `codesign`) and macOS Python 3 (`/usr/bin/python3`)

## Build & Install

```bash
./build.sh "$HOME/Applications/Hermes View.app"
```

Optional: install the lightweight per-user LaunchAgent observer (`io.hermesview.observer`) so Hermes View opens automatically when you start a Hermes terminal session:

```bash
/usr/bin/python3 install.py
```

To remove the observer:

```bash
/usr/bin/python3 install.py --remove
```

## Configuration

Settings live in `~/Library/Application Support/Hermes View/config.json`:

```json
{
  "remoteHost": "",
  "ueSnapCooldownMinutes": 45,
  "ueSnapEnabled": true
}
```

## Run Smoke Tests

```bash
/usr/bin/python3 tests/smoke_test.py
```

## License

MIT — see [LICENSE](LICENSE). Bundled Three.js is MIT-licensed ([Vendor/THREE-LICENSE.txt](Vendor/THREE-LICENSE.txt)).
