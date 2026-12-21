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

## Live capture

When a session has saved nothing to look at yet, Hermes View still shows you something. Every 45 seconds, while you watch a live session, a small helper (`Hermes View Capture`) takes:

- a picture of any window the session's own processes have opened (a game, an app, a simulator);
- a snapshot of any local web page those processes serve;
- a picture of the Terminal window Hermes runs in, when there is nothing else to show.

Window and Terminal pictures need macOS Screen Recording permission for the helper. It never asks by itself: choose **Allow window capture…** in the **…** menu. Web snapshots work without it. Set `"captureEnabled": false` in `config.json` to turn capture off.

## Phone access

Click the QR button in the header and choose **Turn on for 12 hours**. Scan the code with your phone to open a private page with three tabs:

- **View**: this Hermes View window, refreshed every few seconds.
- **Terminal**: the Hermes terminal. Read it, type a prompt, answer an approval, or send Enter, arrows, Esc and Ctrl-C.
- **Repairs**: the latest repair report and live repair status.

How it is kept private:

- The page listens on this Mac's Tailscale address only, or on its local network address when Tailscale is not installed (that link is unencrypted and works only on the same Wi-Fi).
- The QR code carries a one-time key that expires after 12 hours. **Revoke phone access** ends it at once, and so does quitting Hermes View.
- The terminal is not a new shell. It attaches only to Hermes sessions that Hermes View started, which now run inside `tmux` when it is installed and the built-in `screen` otherwise. Sessions you start by hand in a plain Terminal window can be watched in the View tab but not typed into.

The page is a ~20 MB Python process, and the window is only pictured while a phone is connected.

## Stall detection and automatic repair

The reader checks each watched session and flags it when Hermes has died, the local model server stops answering, the model has been silent for 10 minutes while its server sits idle, one command has run for over 30 minutes, or the same command has failed four times in a row.

The observer on the machine that runs the session then repairs it (`recover.py`):

1. A coding agent (`claude`, or `codex` if that is what is installed) gets the facts and a fixed brief: fix the machinery only. It is never given your prompt and is told never to message the model or touch the project.
2. If Hermes picks the work back up by itself, nothing else happens. Otherwise Hermes is restarted on the same session and, if the model still owed a reply, your last prompt is sent again unchanged.

Automatic repair handles a dead Hermes, a dead model server and a silent model. It waits 15 minutes between attempts and stops after three in six hours. The **Diagnose and restart** button on the banner runs it on demand, and **Repair stalled sessions automatically** in the **…** menu turns it off. The repair agent runs with full permissions on that machine, so leave it off on machines where you would not run an unattended agent. Reports are kept in `~/Library/Application Support/Hermes View/recovery/`.

Build with `HV_SIGN_IDENTITY="<your signing identity>" ./build.sh` so macOS keeps the Screen Recording permission across rebuilds.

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
