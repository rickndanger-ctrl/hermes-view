"""Generic detached Unreal Engine 5 offscreen screenshot worker for Hermes View.
Runs at most one UE capture at a time, never blocks Hermes View, and writes
real Metal-rendered PNGs into <project>/Saved/Screenshots/hv-preview-*.png.
"""
import glob, json, os, pathlib, signal, subprocess, sys, tempfile, time

Path = pathlib.Path
BASE = Path.home() / 'Library/Application Support/Hermes View'
LOCK = BASE / 'ue-snap.lock'
STATE = BASE / 'ue-snap-state.json'
LOG = BASE / 'ue-snap.log'

UE_CAPTURE_SCRIPT = r'''
import os, sys, unreal

out_png = os.environ.get("HV_SNAP_OUT", "")
map_pkg = os.environ.get("HV_SNAP_MAP", "")

def log(msg):
    unreal.log("[HermesViewSnap] " + str(msg))

if map_pkg:
    try:
        log("Loading map: " + map_pkg)
        unreal.EditorLoadingAndSavingUtils.load_map(map_pkg)
    except Exception as e:
        log("load_map failed: " + str(e))

# Compute a clean elevated overview camera from level actors
try:
    sub = unreal.get_editor_subsystem(unreal.EditorActorSubsystem)
    actors = sub.get_all_level_actors() if sub else unreal.EditorLevelLibrary.get_all_level_actors()
except Exception:
    actors = []

pts = []
for a in actors:
    try:
        cname = a.get_class().get_name()
        if cname in ("StaticMeshActor", "PlayerStart"):
            loc = a.get_actor_location()
            pts.append((float(loc.x), float(loc.y), float(loc.z)))
    except Exception:
        pass

if pts:
    xs = [p[0] for p in pts]; ys = [p[1] for p in pts]; zs = [p[2] for p in pts]
    cx = (min(xs) + max(xs)) * 0.5
    cy = (min(ys) + max(ys)) * 0.5
    cz = (min(zs) + max(zs)) * 0.5
    span = max(max(xs) - min(xs), max(ys) - min(ys), 20.0)
    dist = min(span * 0.65, 22000.0)
    cam_loc = unreal.Vector(cx - dist * 0.55, cy - dist * 0.65, cz + max(dist * 0.42, 400.0))
    try:
        look = unreal.MathLibrary.find_look_at_rotation(cam_loc, unreal.Vector(cx, cy, cz))
        unreal.EditorLevelLibrary.set_level_viewport_camera_info(cam_loc, look)
        log(f"Camera framed at {cam_loc} -> ({cx:.1f},{cy:.1f},{cz:.1f})")
    except Exception as e:
        log("camera frame skipped: " + str(e))

try:
    unreal.EditorLevelLibrary.editor_set_game_view(True)
except Exception:
    pass

if out_png:
    os.makedirs(os.path.dirname(out_png), exist_ok=True)
    try:
        unreal.AutomationLibrary.take_high_res_screenshot(1280, 720, out_png)
        log("Requested screenshot: " + out_png)
    except Exception as e:
        log("take_high_res_screenshot failed: " + str(e))
'''


def log_line(msg):
    try:
        BASE.mkdir(parents=True, exist_ok=True, mode=0o700)
        ts = time.strftime('%Y-%m-%d %H:%M:%S')
        with LOG.open('a') as f:
            f.write(f'[{ts}] {msg}\n')
    except OSError:
        pass


def find_ue_cmd():
    patterns = [
        '/Volumes/*/UE_*/Engine/Binaries/Mac/UnrealEditor-Cmd',
        '/Users/Shared/Epic Games/UE_*/Engine/Binaries/Mac/UnrealEditor-Cmd',
        '/Applications/UE_*/Engine/Binaries/Mac/UnrealEditor-Cmd',
    ]
    found = []
    for pat in patterns:
        found.extend(glob.glob(pat))
    found = [p for p in found if os.path.isfile(p) and os.access(p, os.X_OK)]
    return sorted(found)[-1] if found else None


def find_newest_map(root):
    content = root / 'Content'
    if not content.is_dir():
        return ''
    maps = [p for p in content.rglob('*.umap') if p.is_file() and not p.is_symlink()]
    if not maps:
        return ''
    newest = max(maps, key=lambda p: p.stat().st_mtime)
    rel = newest.relative_to(content).with_suffix('')
    return '/Game/' + rel.as_posix()


def acquire_lock():
    BASE.mkdir(parents=True, exist_ok=True, mode=0o700)
    if LOCK.exists():
        try:
            pid = int(LOCK.read_text().strip())
            os.kill(pid, 0)
            return False
        except (ValueError, OSError):
            pass
    LOCK.write_text(str(os.getpid()))
    return True


def release_lock():
    try:
        if LOCK.exists() and LOCK.read_text().strip() == str(os.getpid()):
            LOCK.unlink()
    except OSError:
        pass


def update_state(root_key, **fields):
    try:
        data = json.loads(STATE.read_text()) if STATE.exists() else {}
    except (OSError, ValueError):
        data = {}
    entry = data.get(root_key, {})
    entry.update(fields)
    data[root_key] = entry
    tmp = STATE.with_suffix('.new')
    tmp.write_text(json.dumps(data, indent=2))
    tmp.replace(STATE)


def prune_old_snaps(shots_dir, keep=20):
    try:
        snaps = sorted(shots_dir.glob('hv-preview-*.png'), key=lambda p: p.stat().st_mtime, reverse=True)
        for old in snaps[keep:]:
            old.unlink()
    except OSError:
        pass


def main():
    if len(sys.argv) < 3:
        sys.exit(2)
    root = Path(sys.argv[1]).resolve()
    uproj = Path(sys.argv[2]).resolve()
    sig_val = sys.argv[3] if len(sys.argv) > 3 else ''

    if not acquire_lock():
        log_line(f'Skip {root.name}: another UE snapshot is already running')
        return

    try:
        ue_cmd = find_ue_cmd()
        if not ue_cmd:
            log_line(f'Skip {root.name}: UnrealEditor-Cmd not found')
            update_state(str(root), last_run=time.time(), signature=sig_val, last_rc=-1, note='UE binary not found')
            return

        map_pkg = find_newest_map(root)
        shots_dir = root / 'Saved/Screenshots'
        shots_dir.mkdir(parents=True, exist_ok=True)
        out_png = shots_dir / f"hv-preview-{time.strftime('%Y%m%d-%H%M%S')}.png"

        with tempfile.NamedTemporaryFile('w', suffix='.py', delete=False) as tf:
            tf.write(UE_CAPTURE_SCRIPT)
            script_path = tf.name

        env = os.environ.copy()
        env['HV_SNAP_OUT'] = str(out_png)
        env['HV_SNAP_MAP'] = map_pkg
        log_line(f'Starting UE offscreen snap for {root.name} (map={map_pkg or "default"}) -> {out_png.name}')

        rc = -1
        try:
            proc = subprocess.run(
                [
                    ue_cmd, str(uproj),
                    f'-run=pythonscript', f'-script={script_path}',
                    '-unattended', '-nop4', '-nosplash', '-RenderOffScreen', '-NoSound', '-stdout',
                ],
                env=env,
                stdout=subprocess.PIPE,
                stderr=subprocess.STDOUT,
                text=True,
                timeout=180,
            )
            rc = proc.returncode
            tail = '\n'.join(proc.stdout.splitlines()[-8:])
            log_line(f'Finished {root.name} rc={rc} exists={out_png.is_file()} tail={tail[:300]}')
        except subprocess.TimeoutExpired:
            log_line(f'Timeout (180s) snapping {root.name}')
            rc = 124
        finally:
            try:
                os.unlink(script_path)
            except OSError:
                pass

        ok = out_png.is_file() and out_png.stat().st_size > 1000
        if ok:
            prune_old_snaps(shots_dir, keep=20)
        update_state(
            str(root),
            last_run=time.time(),
            last_ok=time.time() if ok else None,
            signature=sig_val,
            last_rc=rc,
            last_image=str(out_png) if ok else '',
        )
    finally:
        release_lock()


if __name__ == '__main__':
    signal.signal(signal.SIGTERM, lambda *_: (release_lock(), sys.exit(0)))
    main()
