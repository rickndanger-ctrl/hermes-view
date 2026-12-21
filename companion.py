"""Per-user macOS companion. Read terminal owners and session metadata only.
No prompts, tool output, secrets, or terminal contents are read by this helper.
From a running Hermes process it reads one thing: where that Hermes keeps its data
(its HERMES_HOME), so sessions kept outside ~/.hermes are found too.
"""
import json, os, pathlib, re, select, signal, sqlite3, subprocess, sys, time
from urllib.parse import quote

Path = pathlib.Path
HOME = Path.home()
BASE = HOME/'Library/Application Support/Hermes View'
APP = HOME/'Applications/Hermes View.app'
STATE = BASE/'watch.json'
CONFIG = BASE/'config.json'
PROFILES = {
    'hermes': HOME/'.hermes',
}
def remote_host():
    env = os.environ.get('HERMES_VIEW_REMOTE_HOST', '').strip()
    if env: return env
    cfg = read(CONFIG, {})
    return str(cfg.get('remoteHost') or '').strip() if isinstance(cfg, dict) else ''
ID = re.compile(r'[A-Za-z0-9_.:-]{1,180}')
def read(path,default):
    try:return json.loads(path.read_text())
    except (OSError,ValueError):return default

def stamp(f):
    try:
        st=f.stat()
        return st.st_mtime_ns,st.st_size,st.st_ino
    except OSError:return None

def owners(path):
    reg=read(path/'runtime/active_sessions.json',{})
    entries=reg.get('entries',[]) if isinstance(reg,dict) else reg
    result=[]
    for entry in entries or []:
        try:
            if entry['surface'] not in ('cli','tui','terminal'):continue
            pid=int(entry['pid'])
            if pid<=1:continue
            os.kill(pid,0)
            result.append((entry['session_id'],float(entry['started_at'])))
        except (OSError,ValueError,KeyError,TypeError):pass
    return result

def discover(profile,root):
    db=root/'state.db'
    if not db.exists():return []
    live=owners(root)
    uri='file:'+quote(str(db))+'?mode=ro'
    if not Path(str(db)+'-wal').exists() and not Path(str(db)+'-shm').exists():uri+='&immutable=1'
    c=sqlite3.connect(uri,uri=True,timeout=0.15)
    try:
        rows=c.execute("""SELECT id,source,created_source,started_at,coalesce(last_activity_at,started_at)
             FROM sessions WHERE ended_at IS NULL AND hidden=0 AND archived=0
             AND (source IN ('cli','tui') OR (source='local' AND created_source IN ('cli','tui')))
             ORDER BY started_at DESC LIMIT 24""").fetchall()
    finally:c.close()
    now=time.time()
    found=[]
    for sid,source,created,started,updated in rows:
        if not ID.fullmatch(sid):continue
        direct=[t for key,t in live if key==sid]
        # The classic CLI lease may have a different ID than its canonical
        # conversation. /new replaces the row without replacing that lease.
        valid=bool(direct) or (live and max(updated,started)>=min(x[1] for x in live)-90)
        if not valid and (source=='tui' or created=='tui'):
            # The current native TUI uses no CLI lease and sets ended_at on exit.
            valid=now-max(updated,started)<86400
        if not valid:continue
        found.append(dict(id=sid,profile=profile,started=max([started]+direct),changed=max(updated,started),remote=False))
    return found

PROFILE_SLUG = re.compile(r'[A-Za-z0-9._-]{1,64}')
def all_profiles():
    items = dict(PROFILES)
    seen = {p.resolve() for p in items.values() if p.exists()}
    pdir = HOME/'.hermes/profiles'
    if pdir.is_dir():
        for d in sorted(pdir.iterdir()):
            if not d.is_dir() or d.is_symlink() or not PROFILE_SLUG.fullmatch(d.name): continue
            if d.resolve() in seen: continue
            if (d/'state.db').exists():
                items[d.name] = d
    return items

HOMES = BASE/'homes.json'
HOME_ENV = re.compile(r'(?:^|\s)HERMES_HOME=(/.*?)(?=\s[A-Za-z_][A-Za-z0-9_]*=|$)', re.M)
def usable_home(path):
    """A Hermes data folder of this user that the standard places do not already cover."""
    try:
        d=Path(path).resolve()
        if not d.is_dir() or d.stat().st_uid!=os.getuid() or not (d/'state.db').exists(): return None
        std=(HOME/'.hermes').resolve()
        if d==std or d.parent==std/'profiles': return None
        return d
    except OSError: return None
def home_name(d,taken):
    name=d.name if d.name.lower() not in ('hermes','.hermes','default','home') else d.parent.name
    name=re.sub(r'[^A-Za-z0-9._-]+','-',name).strip('-.')[:48] or 'hermes-home'
    if name.lower() in taken or name.lower() in ('hermes','default','local'):
        import hashlib
        name=name[:40]+'-'+hashlib.sha1(str(d).encode()).hexdigest()[:4]
    return name
def extra_homes(scan=True):
    """Hermes data folders outside ~/.hermes: remembered ones, ones named in config.json
    ("hermesHomes"), and the HERMES_HOME of every Hermes this user is running now."""
    known=read(HOMES,{})
    known={k:v for k,v in known.items() if PROFILE_SLUG.fullmatch(str(k)) and usable_home(v)} if isinstance(known,dict) else {}
    before=dict(known)
    paths=[]
    cfg=read(CONFIG,{})
    if isinstance(cfg,dict) and isinstance(cfg.get('hermesHomes'),list):
        paths+=[os.path.expanduser(str(x)) for x in cfg['hermesHomes'][:32]]
    if scan:
        try:
            out=subprocess.run(['/bin/ps','-axEww','-o','command='],capture_output=True,text=True,errors='replace',timeout=6).stdout
        except (OSError,subprocess.SubprocessError): out=''
        for raw in set(HOME_ENV.findall(out)):
            # The process list does not quote spaces: shorten word by word until a folder matches.
            words=raw.split(' ')
            while words and not usable_home(' '.join(words)): words.pop()
            if words: paths.append(' '.join(words))
    have={str(usable_home(v)) for v in known.values()}
    standard={d.name.lower() for d in (HOME/'.hermes/profiles').iterdir()} if (HOME/'.hermes/profiles').is_dir() else set()
    for path in paths:
        d=usable_home(path)
        if not d or str(d) in have: continue
        known[home_name(d,standard|{k.lower() for k in known})]=str(d); have.add(str(d))
    if known!=before:
        try:
            tmp=HOMES.with_suffix('.new'); tmp.write_text(json.dumps(known,indent=1)); tmp.replace(HOMES)
        except OSError: pass
    return {k:Path(v) for k,v in known.items()}

class Scanner:
    def __init__(self):
        self.cache={};self.homes={};self.scanned=-99
    def tick(self):
        allrows=[]
        if time.monotonic()-self.scanned>8:
            self.scanned=time.monotonic()
            try:self.homes=extra_homes()
            except (OSError,ValueError,TypeError):pass
        for profile,p in {**self.homes,**all_profiles()}.items():
            if not p.is_dir():continue
            db=p/'state.db'
            sig=(stamp(db),stamp(p/'state.db-wal'),stamp(p/'runtime/active_sessions.json'))
            previous=self.cache.get(profile)
            if not previous or sig!=previous[0] or time.monotonic()-previous[1]>6:
                try:self.cache[profile]=(sig,time.monotonic(),discover(profile,p))
                except (sqlite3.Error,OSError,ValueError,TypeError):pass
            result=self.cache.get(profile)
            if result and time.monotonic()-result[1]<18:allrows+=result[2]
        return allrows

def relay():
    # Reuse the mini's local observer. The reader exits on pipe closure.
    while True:
        try:
            data=read(STATE,{})
            rows=data.get('local',[]) if time.time()-data.get('at',0)<20 else []
            print(json.dumps([r for r in rows if r.get('profile')!='local' and PROFILE_SLUG.fullmatch(str(r.get('profile','')))],separators=(',',':')),flush=True)
            if select.select([sys.stdin],[],[],1.3)[0] and not os.read(0,1):return
        except (OSError,BrokenPipeError):return

class Mirror:
    def __init__(self):
        self.p=None;self.rows=[];self.last=0;self.retry=0;self.buffer=b'';self.delay=3
    def close(self):
        if self.p:
            try:
                self.p.stdin.close()
                self.p.terminate()
                self.p.wait(timeout=1.5)
            except (OSError,subprocess.TimeoutExpired):
                try:self.p.kill()
                except OSError:pass
        self.p=None;self.buffer=b''
    def tick(self,enabled):
        now=time.monotonic()
        host = remote_host()
        if not enabled or not host:
            self.close();self.rows=[];self.last=0
            return [],'off'
        if not self.p and now>=self.retry:
            self.p=subprocess.Popen(['/usr/bin/ssh','-T','-oBatchMode=yes','-oStrictHostKeyChecking=yes',
                '-oClearAllForwardings=yes','-oForwardAgent=no','-oConnectTimeout=5',
                '-oServerAliveInterval=9','-oServerAliveCountMax=2',host,
                'exec /usr/bin/python3 -I -B -u "$HOME/Applications/Hermes View.app/Contents/Resources/companion.py" --relay'],
                stdout=subprocess.PIPE,stdin=subprocess.PIPE,stderr=subprocess.DEVNULL)
            self.since=now
        if self.p:
            if select.select([self.p.stdout],[],[],0)[0]:
                self.buffer+=os.read(self.p.stdout.fileno(),65536)
                while b'\n' in self.buffer:
                    line,self.buffer=self.buffer.split(b'\n',1)
                    try:
                        parsed=json.loads(line)
                        self.rows=[dict(id=r['id'],profile=r['profile'],started=float(r['started']),changed=float(r['changed']),remote=True)
                             for r in parsed if r.get('profile')!='local' and PROFILE_SLUG.fullmatch(str(r.get('profile',''))) and ID.fullmatch(r['id'])]
                        self.last=now;self.delay=3
                    except (ValueError,KeyError,TypeError):pass
            if self.p.poll()!=None or now-max(self.last,self.since)>18 or len(self.buffer)>65536:
                self.close();self.retry=now+self.delay;self.delay=min(45,self.delay*2)
        if self.last and now-self.last<7:return self.rows,'online'
        return [],'retrying'

RECOVER = APP/'Contents/Resources/recover.py'
def spawn_recover(*args):
    if RECOVER.is_file():
        subprocess.Popen(['/usr/bin/python3','-I','-B','-u',str(RECOVER),*args],stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL,start_new_session=True)
def watchdog(state):
    # Manual requests are picked up at once; every live session is checked once a minute.
    for req in (BASE/'recovery').glob('*.request') if (BASE/'recovery').is_dir() else []:
        data=read(req,{})
        try:req.unlink()
        except OSError:continue
        if ID.fullmatch(str(data.get('sid',''))) and PROFILE_SLUG.fullmatch(str(data.get('profile',''))):
            spawn_recover('--sid',data['sid'],'--profile',data['profile'],'--manual')
    if time.monotonic()-state.get('swept',0)>60:
        state['swept']=time.monotonic()
        spawn_recover('--auto')

def save(data):
    temp=STATE.with_suffix('.new')
    temp.write_text(json.dumps(data,separators=(',',':')))
    temp.replace(STATE)

def key(row):return (row['remote'],row['profile'],row['id'])
def choose(rows,prior,keys):
    if not rows:return None
    fresh=[r for r in rows if key(r) not in keys]
    newest=max(rows,key=lambda r:(r['started'],r['changed']))
    if fresh and (not prior or newest['started']>=prior['started']):return newest
    return next((r for r in rows if prior and key(r)==key(prior)),newest)

def main():
    os.umask(0o077)
    BASE.mkdir(exist_ok=True,parents=True,mode=0o700)
    sc=Scanner();mirror=Mirror();guard={'swept':time.monotonic()-30};prev=None;previousKeys=set();missing=None;lastSave=0;lastContents=None
    signal.signal(signal.SIGTERM,lambda *_:sys.exit(0))
    try:
        while True:
            paused=(BASE/'paused').exists()
            try:watchdog(guard)
            except OSError:pass
            local=[] if paused else sc.tick()
            remote,network=mirror.tick(not paused and bool(remote_host()) and not (BASE/'local-only').exists())
            rows=local+remote
            target=choose(rows,prev,previousKeys)
            now=time.monotonic()
            if prev and not paused and not any(key(r)==key(prev) for r in rows):
                if missing is None:missing=now
                grace=35 if prev['remote'] and network=='retrying' else 3
                if now-missing<grace and (not target or target['started']<=prev['started']):target=prev
            else:missing=None
            contents=dict(target=target,local=local,remote=remote,network=network,paused=paused)
            if contents!=lastContents or now-lastSave>6:
                save(dict(contents,at=time.time()))
                lastSave=now;lastContents=contents
            if target and (not prev or key(target)!=key(prev)) and not paused:
                # One launch per new session. A deliberate close stays closed.
                subprocess.run(['/usr/bin/open','-g',str(APP)],stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL,timeout=10)
            if not target or (prev and target and key(target)!=key(prev)):missing=None
            prev=target
            previousKeys={key(r) for r in rows}
            time.sleep(1 if not paused else 3)
    finally:mirror.close()

if __name__=='__main__':
    if '--relay' in sys.argv:relay()
    elif '--check' in sys.argv:print([(r['profile'],r['id'][:14]) for r in Scanner().tick()])
    else:main()
