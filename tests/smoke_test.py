"""End-to-end smoke tests for Hermes View bridge, universal previews, and repo hygiene."""
import json, os, re, shutil, subprocess, sys, tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent


def run_bridge(combined_py, req):
    p = subprocess.run(
        ['/usr/bin/python3', '-I', '-B', '-u', str(combined_py), '--stdio'],
        input=(json.dumps(req) + '\n').encode(),
        capture_output=True,
        timeout=15,
        check=True,
    )
    return json.loads(p.stdout.decode().strip())


def test_no_personal_hardcoding():
    banned = re.compile(r'mini-1|Qwen Internal|Signal Break|signalbreak|Black Team|Omarchy|richardholguin|qwen4-iq4xs|qwen4-splash|qwen4-blackteam', re.I)
    hits = []
    for p in list(ROOT.glob('*.swift')) + list(ROOT.glob('*.py')):
        txt = p.read_text(errors='replace')
        for i, line in enumerate(txt.splitlines(), 1):
            if banned.search(line):
                hits.append(f'{p.name}:{i}: {line.strip()[:100]}')
    assert not hits, 'Found personal/fleet hardcoding:\n' + '\n'.join(hits)
    print('PASS: zero personal/fleet hardcoding')


def test_previews():
    # Build combined bridge.py just like build.sh
    combined_src = (ROOT / 'adapter.py').read_text() + '\n' + (ROOT / 'world.py').read_text() + '\n' + (ROOT / 'bridge.py').read_text()
    tmp_home = Path.home() / 'hermes-view-smoke-tmp'
    if tmp_home.exists():
        shutil.rmtree(tmp_home)
    tmp_home.mkdir(parents=True)
    combined_py = tmp_home / 'bridge.py'
    combined_py.write_text(combined_src)

    try:
        # 1. Universal .hermes-preview/ drop folder test
        drop_proj = tmp_home / 'any-app'
        (drop_proj / '.hermes-preview').mkdir(parents=True)
        (drop_proj / '.hermes-preview/shot.svg').write_text('<svg xmlns="http://www.w3.org/2000/svg" width="64" height="64"><rect width="64" height="64" fill="gold"/></svg>')
        out = run_bridge(combined_py, {'mini': False, 'folder': str(drop_proj), 'metadataOnly': True})
        assert any(f['path'] == '.hermes-preview/shot.svg' and f['kind'] == 'Image' for f in out.get('files', [])), f'Drop folder missed: {out}'
        print('PASS: universal .hermes-preview/ drop folder')

        # 2. Unreal Engine 5 Python builder + Saved/AutoScreenshot.png test
        ue_proj = tmp_home / 'ue-demo'
        (ue_proj / 'Scripts').mkdir(parents=True)
        (ue_proj / 'Saved/Screenshots').mkdir(parents=True)
        (ue_proj / 'Demo.uproject').write_text('{"FileVersion": 3}')
        (ue_proj / 'Saved/AutoScreenshot.png').write_bytes(b'\x89PNG\r\n\x1a\n' + b'\x00' * 32)
        (ue_proj / 'Scripts/build_level.py').write_text('''
import unreal
def build():
    a = unreal.EditorLevelLibrary.spawn_actor_from_class(unreal.StaticMeshActor, unreal.Vector(0, 0, 1), unreal.Rotator(0, 0, 0))
    a.set_actor_label("Tower_Base")
    a.set_actor_scale3d(unreal.Vector(4, 4, 10))
    a.static_mesh_component.set_static_mesh(unreal.load_asset("/Engine/BasicShapes/Cube.Cube"))
    l = unreal.EditorLevelLibrary.spawn_actor_from_class(unreal.PointLight, unreal.Vector(0, 0, 8), unreal.Rotator(0, 0, 0))
    l.light_component.set_editor_property("intensity", 3000)
    unreal.EditorLevelLibrary.spawn_actor_from_class(unreal.PlayerStart, unreal.Vector(-10, 0, 1), unreal.Rotator(0, 0, 0))
if __name__ == "__main__":
    build()
''')
        out = run_bridge(combined_py, {'mini': False, 'folder': str(ue_proj), 'metadataOnly': True})
        assert out.get('engine') == 'Unreal', f'Expected Unreal engine: {out}'
        assert out.get('worldState') == 'current', f'Expected current worldState: {out}'
        assert len(out.get('world', {}).get('parts', [])) == 1, f'Expected 1 part: {out.get("world")}'
        assert len(out.get('world', {}).get('lights', [])) == 1, f'Expected 1 light: {out.get("world")}'
        assert any(f['path'] == 'Saved/AutoScreenshot.png' for f in out.get('files', [])), f'Missing AutoScreenshot: {out.get("files")}'
        print('PASS: Unreal 3D preview + Saved/AutoScreenshot.png')

        # 3. Godot static .tscn fallback test
        gd_proj = tmp_home / 'gd-demo'
        gd_proj.mkdir(parents=True)
        (gd_proj / 'project.godot').write_text('config/name="Demo"\nrun/main_scene="res://main.tscn"\n')
        (gd_proj / 'main.tscn').write_text('[gd_scene format=3]\n[node name="Root" type="Node3D"]\n[node name="Floor" type="CSGBox3D" parent="."]\nsize = Vector3(10, 1, 10)\n')
        out = run_bridge(combined_py, {'mini': False, 'folder': str(gd_proj), 'metadataOnly': True})
        assert out.get('engine') == 'Godot', f'Expected Godot engine: {out}'
        assert len(out.get('world', {}).get('parts', [])) >= 1, f'Expected Godot world parts: {out.get("world")}'
        print('PASS: Godot 3D preview')
    finally:
        shutil.rmtree(tmp_home, ignore_errors=True)


if __name__ == '__main__':
    test_no_personal_hardcoding()
    test_previews()
    print('ALL SMOKE TESTS PASSED')
