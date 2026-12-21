"""Recovery watchdog for Hermes sessions on this machine.

When a session is stuck (Hermes died, the local model server is down, or the model has
been silent while its server sits idle) this script gets it running again:

  1. A cloud coding agent (Claude Code by default) is given the facts and a fixed brief:
     repair the machinery only. It is never given the task prompt and is told never to
     message the model.
  2. Hermes is restarted on the same session. If the model still owed a reply, the last
     prompt the user typed is sent again, byte for byte, from a file.

Nothing here writes a new prompt for the model. Run by the per-user observer:
  recover.py --auto            check every live session once
  recover.py --sid ID --profile NAME [--manual]
"""
import importlib.util, json, os, re, signal, sqlite3, subprocess, sys, time
from pathlib import Path

HOME = Path.home()
BASE = HOME/'Library/Application Support/Hermes View'
REC = BASE/'recovery'
HERE = Path(__file__).resolve().parent
PATHS = f"{HOME}/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
ID = re.compile(r'[A-Za-z0-9_.:-]{1,180}')
SLUG = re.compile(r'[A-Za-z0-9._-]{1,64}')
GAP = 15*60          # minimum seconds between two automatic attempts on one session
LIMIT = 3            # automatic attempts allowed per session in WINDOW
WINDOW = 6*3600
AGENT_TIMEOUT = 20*60

def read(path, default):
    try: return json.loads(Path(path).read_text())
    except (OSError, ValueError): return default
def write(path, data):
    tmp = Path(str(path)+'.new')
    tmp.write_text(json.dumps(data, indent=1)); os.chmod(tmp, 0o600); tmp.replace(path)
def log(msg):
    try:
        with open(REC/'log.txt', 'a') as f: f.write(time.strftime('[%Y-%m-%d %H:%M:%S] ')+msg+'\n')
    except OSError: pass
def status(sid, **fields):
    data = read(REC/(sid+'.json'), {})
    data.update(fields, at=time.time())
    write(REC/(sid+'.json'), data)
    if 'phase' in fields: log(f"{sid} {fields['phase']}: {fields.get('detail','')}")
    return data
def alive(pid):
    try: os.kill(int(pid), 0); return True
    except (OSError, TypeError, ValueError): return False
def other_homes():
    """Hermes data folders outside ~/.hermes that the observer has found."""
    data = read(BASE/'homes.json', {})
    return {k: Path(v) for k, v in data.items() if SLUG.fullmatch(str(k)) and isinstance(v, str) and (Path(v)/'state.db').exists()} if isinstance(data, dict) else {}
def profile_dir(profile):
    if profile in ('', 'hermes', 'default'): return HOME/'.hermes'
    if (HOME/'.hermes/profiles'/profile).is_dir(): return HOME/'.hermes/profiles'/profile
    return other_homes().get(profile, HOME/'.hermes/profiles'/profile)
def bridge():
    spec = importlib.util.spec_from_file_location('hermes_view_bridge', HERE/'bridge.py')
    mod = importlib.util.module_from_spec(spec); spec.loader.exec_module(mod)
    return mod
def leases(prof):
    data = read(prof/'runtime/active_sessions.json', {})
    return (data.get('entries', []) if isinstance(data, dict) else data) or []
def flags_of(pid):
    """Launch switches worth keeping across a restart, read from the live process."""
    try: cmd = subprocess.run(['/bin/ps', '-ww', '-o', 'command=', '-p', str(int(pid))], capture_output=True, text=True, timeout=5).stdout
    except (OSError, ValueError, subprocess.SubprocessError): return []
    tail = ' '+cmd.strip().splitlines()[-1][-600:]+' ' if cmd.strip() else ''
    return [f for f in ('--yolo', '--tui', '--cli') if re.search(r'\s'+f+r'\s', tail)]
def last_prompt(db, sid):
    row = db.execute("""SELECT content FROM messages WHERE session_id=? AND active=1 AND role='user'
        AND coalesce(_compressed_summary,0)=0 ORDER BY id DESC LIMIT 1""", (sid,)).fetchone()
    text = row[0] if row and isinstance(row[0], str) else ''
    if text.startswith('['):
        try: text = '\n'.join(p.get('text', '') for p in json.loads(text) if isinstance(p, dict) and p.get('type') == 'text')
        except ValueError: pass
    return text

BRIEF = """You are a repair technician for an AI agent session that has stopped making progress on this Mac.
Another program (Hermes Agent) runs a model on a task. Your job is ONLY to get the machinery working again.
A separate watchdog restarts Hermes on the same session after you finish.

Facts collected by the watchdog:
{facts}

Hard rules:
- Never send a message, prompt or instruction to the model or to Hermes. Do not run `hermes` with a query,
  do not type into its terminal, and do not edit its conversation database or session files.
- Do not start, resume or stop Hermes itself. The watchdog does that. You may read its logs and config.
- Do not edit, move or delete anything inside the project folder, and do not do the model's task for it.
- Do not delete user data. Do not touch other sessions, other models that are working, or unrelated apps.
- Do not install paid software or change accounts, passwords or keys. Prefer the smallest fix that works.

What you may do:
- Inspect processes, ports, logs, disk space, memory pressure and configuration.
- Restart or start the model server this session uses. Find how it is normally started (launch agents,
  launcher scripts, the server's own app or CLI, process history) and start it the same way, in the
  background so it keeps running after you exit.
- Clear a stale lock, free a blocked port held by a dead helper, or fix a broken runtime setting, when that
  is what stops the session.

Finish with a short report: what was wrong, what you changed, what you checked. The very last line must be
exactly one of:
VERDICT: READY
VERDICT: BLOCKED - <one sentence on what a person must do>
READY means the model endpoint answers now (or the session uses a cloud model and nothing local is broken),
so restarting Hermes should work."""

def agent_command(brief):
    cfg = read(BASE/'config.json', {})
    want = str(cfg.get('recoverAgent') or 'claude') if isinstance(cfg, dict) else 'claude'
    table = dict(claude=['-p', brief, '--dangerously-skip-permissions', '--output-format', 'text'],
                 codex=['exec', '--dangerously-bypass-approvals-and-sandbox', '--skip-git-repo-check', brief])
    for name in [want]+[n for n in table if n != want]:
        if name not in table: continue
        for folder in PATHS.split(':'):
            exe = Path(folder)/name
            if exe.is_file() and os.access(exe, os.X_OK): return name, [str(exe)]+table[name]
    return None, None

def run_agent(sid, facts):
    work = REC/'work'; work.mkdir(exist_ok=True)
    name, cmd = agent_command(BRIEF.format(facts=json.dumps(facts, indent=1)))
    if not cmd: return 'BLOCKED', 'No repair agent (claude or codex) is installed on this machine.'
    env = dict(os.environ, PATH=PATHS, HOME=str(HOME))
    report = REC/f"{sid}-report-{time.strftime('%Y%m%d-%H%M%S')}.md"
    try:
        p = subprocess.run(cmd, cwd=work, env=env, stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=AGENT_TIMEOUT)
        text = (p.stdout or '').strip() or (p.stderr or '').strip()[-2000:]
    except subprocess.TimeoutExpired as exc:
        text = (exc.stdout or b'').decode(errors='replace') if isinstance(exc.stdout, bytes) else (exc.stdout or '')
        text += '\nVERDICT: BLOCKED - The repair agent ran out of time.'
    except OSError as exc:
        text = f'VERDICT: BLOCKED - Could not start {name}: {exc}'
    report.write_text(f'# Repair report ({name})\n\n{text}\n'); os.chmod(report, 0o600)
    found = re.findall(r'(?m)^VERDICT:\s*(READY|BLOCKED)\s*[-:]?\s*(.*)$', text)
    if not found: return 'BLOCKED', 'The repair agent did not give a verdict. See '+report.name
    return found[-1][0], found[-1][1].strip()[:240] or report.name

def restart(prof, profile, sid, cwd, resend, flags):
    folder = Path(cwd) if cwd and Path(cwd).is_dir() else HOME
    q = lambda s: "'"+str(s).replace("'", "'\\''")+"'"
    if prof != HOME/'.hermes' and prof.parent != HOME/'.hermes/profiles':
        entry = 'HERMES_HOME='+q(prof)+' hermes chat --resume '+q(sid)   # a Hermes home outside ~/.hermes
    else:
        entry = 'hermes'+('' if profile in ('', 'hermes', 'default') else ' --profile '+q(profile))+' chat --resume '+q(sid)
    if resend: entry += ' --query-file '+q(REC/(sid+'.prompt.txt'))
    entry += ''.join(' '+f for f in flags)
    script = REC/f'Resume {sid[:24]}.command'
    name = 'hv-r'+re.sub(r'[^A-Za-z0-9]', '', sid)[-6:]
    conf = HERE/'tmux.conf'
    script.write_text(f'''#!/bin/zsh -f
export PATH="{PATHS}"
cd {q(folder)} || exit 1
# Inside tmux (or the built-in screen) so phone access can attach to the same terminal.
if command -v tmux >/dev/null 2>&1; then
  tmux -L hermesview kill-session -t {name} 2>/dev/null
  exec tmux -L hermesview -f {q(conf)} new-session -s {name} {q(entry)}
else
  exec /usr/bin/screen -S {name} -T xterm-256color /bin/zsh -f -c {q(entry)}
fi
''')
    os.chmod(script, 0o700)
    subprocess.run(['/usr/bin/open', '-a', 'Terminal', str(script)], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=20)

def recover(profile, sid, manual=False):
    if not ID.fullmatch(sid) or not SLUG.fullmatch(profile or 'hermes'): return
    prof = profile_dir(profile)
    lock = REC/(sid+'.lock')
    if lock.exists() and alive(read(lock, {}).get('pid')): return
    write(lock, dict(pid=os.getpid()))
    try:
        B = bridge()
        db = B.read_db(prof/'state.db')
        try:
            row = B.row_for(db, sid)
            if not row: return
            h = B.health(db, prof, sid, row, [])
            pid = B.session_proc(prof, sid, row)[0]
            prompt = last_prompt(db, sid)
        finally: db.close()
        now = time.time()
        st = read(REC/(sid+'.json'), {})
        attempts = [t for t in st.get('attempts', []) if now-t < WINDOW]
        if not manual:
            if alive(st.get('successor_pid')): return
            if h['state'] not in ('server_down', 'crashed', 'stalled') or (h['state'] == 'stalled' and h['waiting'] != 'model'): return
            if h['state'] == 'crashed' and (h['waiting'] == 'user' or h['idle'] > 3*3600): return
            if attempts and now-attempts[-1] < GAP: return
            if len(attempts) >= LIMIT:
                if st.get('phase') != 'gave_up': status(sid, phase='gave_up', detail=f'{LIMIT} automatic repairs did not hold. This one needs you.')
                return
        elif h['state'] == 'ok':
            status(sid, phase='healthy', detail='Nothing to fix: the session is running.'); return
        attempts.append(now)
        status(sid, attempts=attempts, state=h['state'], phase='diagnosing', detail=h['detail'])
        flags = flags_of(pid) if alive(pid) else read(REC/(sid+'.seen'), {}).get('flags', [])
        ep = B._endpoint(prof)
        simple = h['state'] == 'crashed' and len(attempts) == 1 and not manual and (not ep or B._listening(ep))
        if not simple:
            facts = dict(problem=h['title'] if 'title' in h else h['state'], detail=h['detail'], seconds_since_last_activity=h['idle'],
                         session_waiting_on=h['waiting'], hermes_profile_folder=str(prof), hermes_config=str(prof/'config.yaml'),
                         hermes_logs=str(prof/'logs'), session_id=sid, project_folder=str(row[6] or ''),
                         hermes_process_id=pid if alive(pid) else None, hermes_process_alive=alive(pid),
                         local_model_endpoint=(f'http://{ep[0]}:{ep[1]}' if ep else None),
                         local_model_endpoint_listening=(B._listening(ep) if ep else None), model=row[2],
                         earlier_attempts_in_last_6_hours=len(attempts)-1, watchdog_log=str(REC/'log.txt'))
            verdict, why = run_agent(sid, facts)
            if verdict != 'READY':
                status(sid, phase='blocked', detail=why or 'The repair agent could not fix this.'); return
        if ep:
            B._probe.clear()
            for _ in range(20):
                if B._listening(ep): break
                time.sleep(3); B._probe.clear()
            else:
                status(sid, phase='blocked', detail=f'The model server on port {ep[1]} is still not answering.'); return
        if alive(pid) and not simple:
            # Hermes retries by itself. If it picks the work back up once the machinery is
            # fixed, leave it alone: restarting would send the prompt a second time.
            def newest():
                c = B.read_db(prof/'state.db')
                try: return c.execute('SELECT max(id) FROM messages WHERE session_id=?', (sid,)).fetchone()[0]
                finally: c.close()
            before = newest()
            for _ in range(50):
                time.sleep(3); B._probe.clear()
                if not alive(pid): break
                if newest() != before or (ep and B._busy(ep[1])):
                    status(sid, phase='restarted', detail='Hermes carried on by itself once the repair was done.'); return
        resend = h['waiting'] != 'user' and bool(prompt.strip())
        if resend:
            (REC/(sid+'.prompt.txt')).write_text(prompt); os.chmod(REC/(sid+'.prompt.txt'), 0o600)
        status(sid, phase='restarting', detail='Restarting Hermes on the same session.')
        if alive(pid):
            os.kill(int(pid), signal.SIGTERM)
            for _ in range(20):
                if not alive(pid): break
                time.sleep(0.5)
            else: os.kill(int(pid), signal.SIGKILL)
            time.sleep(1.5)
        restart(prof, profile, sid, row[6], resend, flags)
        for _ in range(60):
            time.sleep(2)
            fresh = [e for e in leases(prof) if alive(e.get('pid')) and e.get('pid') != pid and float(e.get('started_at') or 0) > now]
            if fresh:
                status(sid, phase='restarted', detail='Hermes is running again'+(' with the same prompt.' if resend else '.'), successor=fresh[-1].get('session_id'), successor_pid=fresh[-1].get('pid'))
                return
        status(sid, phase='failed', detail='Hermes did not come back after the restart.')
    except Exception as exc:
        status(sid, phase='failed', detail=f'Recovery error: {type(exc).__name__}')
        log(repr(exc))
    finally:
        try: lock.unlink()
        except OSError: pass

def sweep():
    """One automatic pass over every session that holds a lease on this machine."""
    cfg = read(BASE/'config.json', {})
    if (isinstance(cfg, dict) and cfg.get('autoRecover') is False) or (BASE/'paused').exists(): return
    profiles = {'hermes': HOME/'.hermes'}
    if (HOME/'.hermes/profiles').is_dir():
        profiles.update({d.name: d for d in (HOME/'.hermes/profiles').iterdir() if d.is_dir() and SLUG.fullmatch(d.name)})
    profiles = {**other_homes(), **profiles}
    B = bridge()
    for name, prof in profiles.items():
        if not (prof/'state.db').exists(): continue
        try:
            db = B.read_db(prof/'state.db')
            try:
                rows = [B.row_for(db, r[0]) for r in db.execute("""SELECT id FROM sessions WHERE ended_at IS NULL AND hidden=0 AND archived=0
                    AND source IN ('cli','tui','local') AND max(started_at,coalesce(last_activity_at,0))>? ORDER BY started_at DESC LIMIT 12""", (time.time()-86400,))]
            finally: db.close()
        except sqlite3.Error: continue
        for row in rows:
            sid = row[0]
            if not ID.fullmatch(sid): continue
            pid, up = B.session_proc(prof, sid, row)
            if up:
                seen = dict(pid=pid, flags=flags_of(pid))
                old = read(REC/(sid+'.seen'), {})
                if (old.get('pid'), old.get('flags')) != (pid, seen['flags']) or time.time()-float(old.get('at') or 0) > 600:
                    write(REC/(sid+'.seen'), dict(seen, at=time.time()))
            elif up is None: continue
            recover(name, sid)

def main():
    os.umask(0o077)
    REC.mkdir(parents=True, exist_ok=True, mode=0o700)
    a = sys.argv
    if '--auto' in a:
        lock = REC/'sweep.lock'
        if lock.exists() and alive(read(lock, {}).get('pid')): return
        write(lock, dict(pid=os.getpid()))
        try: sweep()
        finally: lock.unlink()
    elif '--sid' in a:
        recover(a[a.index('--profile')+1] if '--profile' in a else 'hermes', a[a.index('--sid')+1], manual='--manual' in a)

if __name__ == '__main__': main()
