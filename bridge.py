"""Small read-only Hermes adapter. Runs over stdin on either Mac, no installation."""
import hashlib, os, sys, json, contextlib, sqlite3, base64, re, time, subprocess, signal, stat, socket
from pathlib import Path
from urllib.parse import quote

HOME = Path.home()
DEV = HOME/'Developer'
GAMES = HOME/'Games'
PROJECTS = HOME/'Projects'
TOYS = set()
BLOCKED_ROOTS = {'Library', 'Applications', 'Movies', 'Music', 'Pictures', 'Public', '.ssh', '.gnupg', '.aws', '.kube', '.config'}
PREVIEW_DIR = '.hermes-preview'
WEB = set('html htm css js mjs json wasm png webp jpg jpeg gif svg ico avif woff woff2 ttf otf mp3 wav ogg glb gltf bin'.split())
IMAGES = set('png gif webp jpg jpeg heic svg avif'.split())
MOVIES = set('mp4 m4v mov'.split())
TEXT = set('md txt swift py js ts tsx jsx css html htm gd godot json rs cpp c h hpp rb go lua metal scn scene vue cnf tscn ini cfg yaml yml uproject'.split())
IGNORE = set('node_modules vendor Pods DerivedData __pycache__ venv target coverage Saved Intermediate DerivedDataCache Binaries'.split())
def ext(p): return p.suffix[1:].lower()
def sig(p):
    try:
        s=p.stat()
        return str(s.st_mtime_ns)+'-'+str(s.st_size)
    except OSError: return '-'
def inside(p,base):
    return p==base or base in p.parents
def safe(p):
    return not any(s.startswith('.') or s in IGNORE or re.search(r'(?i)(?:^|[-_])(credentials?|secrets?|passwords?|tokens?|private[-_]key|auth)(?:[._-]|$)',s) for s in p.parts)
def pathof(raw,cwd):
    if not isinstance(raw,str) or not raw or len(raw)>1024: return None
    try:
        p=(cwd/Path(raw).expanduser()).resolve()
        if p == HOME or not inside(p, HOME): return None
        rel = p.relative_to(HOME)
        if not rel.parts or rel.parts[0] in BLOCKED_ROOTS: return None
        if safe(rel): return p
        if len(rel.parts) >= 2 and PREVIEW_DIR in rel.parts and ext(p) in IMAGES|MOVIES|{'html','htm'}: return p
    except (RuntimeError,OSError,ValueError): pass
def read_db(path):
    uri='file:'+quote(str(path))+'?mode=ro'
    if path.exists() and not Path(str(path)+'-wal').exists() and not Path(str(path)+'-shm').exists():uri+='&immutable=1'
    return sqlite3.connect(uri,uri=True,timeout=.45)
def _redact(text):
    if not text: return ''
    s=re.sub(r'(?i)(sk-[A-Za-z0-9_-]{12,}|ghp_[A-Za-z0-9]{16,}|Bearer\s+[A-Za-z0-9._-]{12,}|(?:api[_-]?key|token|secret|password)\s*[=:]\s*\S+)','[redacted]',str(text))
    return re.sub(r'\s+',' ',s).strip()

def _extract_thread_preview(text):
    if not text or '```' not in text: return None
    blocks=re.findall(r'```([a-zA-Z0-9_-]*)\n(.*?)```',text,re.S)
    for lang,code in reversed(blocks):
        l=lang.lower().strip(); body=code.strip()
        if not body or len(body)>400000: continue
        if l in ('html','htm') and ('<' in body):
            return body
        if l=='svg' and '<svg' in body.lower():
            return '<!doctype html><html><body style="margin:0;background:#111318;display:grid;place-items:center;min-height:100vh">'+body+'</body></html>'
        if l in ('js','javascript') and any(k in body for k in ('THREE.','getContext','createElement','requestAnimationFrame')):
            return ('<!doctype html><html><head><meta charset="utf-8"><style>html,body{margin:0;height:100%;overflow:hidden;background:#111318;color:#e8ebef;font-family:-apple-system,sans-serif}canvas{display:block;width:100vw;height:100vh}</style>'
                    '<script type="module">import * as THREE from "./three.module.js"; window.THREE = THREE;\n'+body+'\n</script></head><body></body></html>')
    return None

SESSION_ROOTS = HOME/'Library/Application Support/Hermes View/session-roots.json'
def _load_session_roots():
    try: return json.loads(SESSION_ROOTS.read_text()) if SESSION_ROOTS.exists() else {}
    except (OSError, ValueError): return {}
def _save_session_root(sid, root_path):
    if not sid or not root_path: return
    try:
        data = _load_session_roots()
        if data.get(sid) == str(root_path): return
        data[sid] = str(root_path)
        if len(data) > 64:
            for k in list(data.keys())[:-64]: data.pop(k, None)
        SESSION_ROOTS.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
        tmp = SESSION_ROOTS.with_suffix('.new')
        tmp.write_text(json.dumps(data, separators=(',', ':')))
        tmp.replace(SESSION_ROOTS)
    except OSError: pass

def rows(db, sid, full):
    # Read bounded thread activity (tool calls, status summaries, and visual code blocks) with secret redaction.
    sql="""SELECT role, timestamp,tool_calls,tool_name,tool_call_id,finish_reason,
           CASE WHEN role='tool' AND json_valid(content) THEN
           COALESCE(json_extract(content,'$.exit_code') != 0, json_extract(content,'$.success')=0, json_extract(content,'$.error') is not null,0) ELSE 0 END,
           CASE WHEN role='assistant' THEN substr(coalesce(content,''),1,32000)
                WHEN role='user' THEN substr(coalesce(content,''),1,400) ELSE '' END
           FROM messages WHERE session_id=? AND active=1 ORDER BY id DESC LIMIT 240"""
    if not full:
        sql="""SELECT role,timestamp,tool_calls,NULL,NULL,NULL,0,'' FROM messages
            WHERE session_id=? AND tool_calls is not null ORDER BY id DESC LIMIT 48"""
    return db.execute(sql,(sid,))

def _recover_compacted_root(db, sid, cwd, top_containers):
    """Recover last concrete project path from compacted (active=0) messages or saved cache."""
    saved = _load_session_roots().get(sid)
    if saved:
        sp = Path(saved)
        if sp.is_dir() and sp not in top_containers and inside(sp, HOME):
            return sp
    try:
        for (tc,) in db.execute("SELECT tool_calls FROM messages WHERE session_id=? AND active=0 AND tool_calls is not null ORDER BY id DESC LIMIT 60", (sid,)):
            try: calls = json.loads(tc)
            except ValueError: continue
            for c in reversed(calls or []):
                if not isinstance(c, dict): continue
                a = c.get('function', {}).get('arguments', {})
                if isinstance(a, str):
                    try: a = json.loads(a)
                    except ValueError: a = {}
                if not isinstance(a, dict): continue
                for raw in (a.get('path'), a.get('workdir'), a.get('cwd')):
                    p = pathof(raw, cwd)
                    if p and p not in top_containers:
                        cand = p if p.is_dir() else p.parent
                        if cand not in top_containers and cand.is_dir():
                            return cand
    except sqlite3.Error:
        pass
    return None
def inspect(db,r,mini,full):
    sid,src,model,start,ended,title,directory,n,latest,activity=r
    cwd=Path(directory or HOME)
    root=pathof(str(cwd),cwd)
    written=[]; reads=[]; events=[]; ops={}; hints=[]; errors={}; thread_preview=None
    for role,stamp,tc,name,cid,finish,bad,content in rows(db,sid,full):
        if role=='tool':
            errors[cid]=bool(bad)
            continue
        if full and role=='assistant' and content and thread_preview is None:
            html=_extract_thread_preview(content)
            if html:
                thread_preview=(stamp,html)
        if tc:
            try: calls=json.loads(tc)
            except ValueError: continue
            for c in reversed(calls or []):
                if not isinstance(c,dict): continue
                f=c.get('function',{}); op=f.get('name','tool')
                try:
                    a=f.get('arguments',{})
                    if isinstance(a,str): a=json.loads(a)
                    if not isinstance(a,dict): a={}
                except ValueError: a={}
                workdir=pathof(a.get('workdir') or a.get('cwd'),cwd) or cwd
                path=pathof(a.get('path'),workdir)
                if workdir!=cwd:hints.append(workdir)
                if path:
                    (written if op in ('write_file','patch','edit_file') else reads).append(path)
                cmd_preview=''
                if op=='terminal':
                    cmd=str(a.get('command','')).replace('$HOME/', '~/')
                    cmd_preview=_redact(cmd.splitlines()[0] if cmd.splitlines() else cmd)[:92]
                    # Accept quoted paths and plain relative outputs in the recorded
                    # project directory. Do not run or expand shell commands.
                    import shlex
                    try:tokens=shlex.split(cmd[:16384])
                    except ValueError:tokens=[]
                    for tok in tokens[:180]:
                        if len(tok)>640 or '\n' in tok:continue
                        if tok.startswith(('~/Games/',str(GAMES)+'/')):
                            dest=pathof(tok,workdir)
                            if dest:hints.append(dest)
                            continue
                        if ext(Path(tok)) not in IMAGES|MOVIES|{'html','htm','app','py','godot'}:continue
                        dest=pathof(tok,workdir)
                        if dest and dest.exists():hints.append(dest)
                    for ref in re.findall(r"""(?:~/|/Users/[^/\s]+/)(?:[A-Za-z0-9_.-]+\.(?:png|gif|jpg|jpeg|svg|webp|mov|mp4|html))\b""",cmd[:16384]):
                        single=pathof(ref,cwd)
                        if single: hints.append(single)
                    for match in re.findall(r"""(?:~/|/Users/[^/\s]+/)(?:Developer/|Games/|Projects/|Documents/|Code/|Workspace/)[^\s'"`;&|<>]+""",cmd[:8192]):
                        h=pathof(match,cwd)
                        if h: hints.append(h)
                label={'terminal':'Terminal','write_file':'Write','patch':'Edit','edit_file':'Edit','read_file':'Read','search_files':'Search','skill_view':'Skill'}.get(op,op.replace('_',' ').title()[:28])
                detail=path.name if path else (cmd_preview if label=='Terminal' and cmd_preview else {'Terminal':'Shell command','Search':'Project files','Skill':'Load instructions'}.get(label,'Tool call'))
                fail=errors.get(c.get('id'))
                if label=='Terminal' and fail: detail='Failed: '+detail[:84]
                events.append(dict(time=stamp,label=label,detail=detail,bad=bool(fail)))
                ops[label]=ops.get(label,0)+1
        elif full and role in ('user','assistant'):
            summary=_redact(content.split('```')[0])[:100] if content else ''
            detail=summary or ('Request received' if role=='user' else 'Assistant update')
            events.append(dict(time=stamp,label='Prompt' if role=='user' else 'Hermes',detail=detail,bad=finish in ('error','length')))
    # Prefer a recent explicit output to an older script or a read-only path.
    visual=[q for q in written+hints if ext(q) in IMAGES|MOVIES|{'html','htm','app'}]
    top_containers={HOME, DEV, GAMES, PROJECTS, HOME/'Documents', HOME/'Desktop'}
    if not root or root in top_containers or visual:
        if visual:visual.sort(key=lambda q:q.stat().st_mtime if q.is_file() else 0,reverse=True)
        for p in visual+written+hints+reads+([root] if root else []):
            if not p or not inside(p, HOME) or p == HOME: continue
            rel = p.relative_to(HOME)
            if len(rel.parts) >= 2 and (HOME/rel.parts[0]) in top_containers:
                root = HOME/rel.parts[0]/rel.parts[1]; break
            if p.is_dir():
                root = p; break
            root = p.parent; break
    if not root or root in top_containers:
        recovered = _recover_compacted_root(db, sid, cwd, top_containers)
        if recovered:
            root = recovered
    if root in top_containers and not (written or reads or hints): root=None
    if root and root not in top_containers and root.is_dir():
        _save_session_root(sid, root)
    label=root.name if root and root not in top_containers else (written[0].stem if written else '')

    label=label or ('Hermes '+src.upper())
    if '-' in label or '_' in label: label=label.replace('_',' ').replace('-',' ').title()
    item=dict(id=sid,name=label,model=model or 'Hermes',source=src,start=start,time=max(start,latest or 0,activity or 0),ended=ended is not None,count=n,root=str(root or ''),mini=mini)
    return item,events,written+hints+reads,thread_preview
def walk(base,depth=4,limit=1600):
    if not base or not base.is_dir() or base.resolve()!=base: return
    count=0
    for here,dirs,files in os.walk(base):
        d=Path(here)
        for name in sorted(dirs+files):
            p=d/name
            if not safe(Path(name)) or p.is_symlink(): continue
            count+=1
            if count>limit: return
            if name in files or ext(p) in ('app','xcodeproj','xcworkspace'): yield p
        dirs[:]=sorted(x for x in dirs if len(d.relative_to(base).parts)<depth and safe(Path(x)) and ext(Path(x)) not in ('app','xcodeproj','xcworkspace') and not (d/x).is_symlink())
def active_ids(profile):
    try:
        data=json.loads((profile/'runtime/active_sessions.json').read_text())
        entries=data.get('entries',[]) if isinstance(data,dict) else data
    except (OSError,ValueError): return []
    result=[]
    for row in entries:
        try:
            pid=int(row['pid'])
            if pid<2: continue
            os.kill(pid,0)
            if row.get('session_id'): result.append(row['session_id'])
        except (OSError,TypeError,KeyError,ValueError): continue
    return list(dict.fromkeys(result))
SUPPORT=HOME/'Library/Application Support/Hermes View'
HELPER=HOME/'Applications/Hermes View.app/Contents/Helpers/Hermes View Capture.app'
def _read_json(path):
    try:
        data=json.loads(path.read_text())
        return data if isinstance(data,dict) else {}
    except (OSError,ValueError): return {}
def _config(): return _read_json(SUPPORT/'config.json')
def control(req):
    # The only writes the reader makes: a repair request for the observer to pick up,
    # the automatic-repair switch, and asking macOS for window capture permission.
    sid=str(req.get('id') or ''); flv=str(req.get('flavor') or 'hermes'); what=str(req.get('recover') or '')
    SUPPORT.mkdir(parents=True,exist_ok=True)
    if what in ('auto-on','auto-off'):
        cfg=_config(); cfg['autoRecover']=what=='auto-on'
        tmp=SUPPORT/'config.json.new'; tmp.write_text(json.dumps(cfg,indent=2,sort_keys=True)); tmp.replace(SUPPORT/'config.json')
    elif what=='run' and re.fullmatch(r'[A-Za-z0-9_.:-]{1,180}',sid) and re.fullmatch(r'[A-Za-z0-9._-]{1,64}',flv):
        (SUPPORT/'recovery').mkdir(exist_ok=True)
        (SUPPORT/'recovery'/(sid+'.request')).write_text(json.dumps(dict(sid=sid,profile=flv)))
    if req.get('capture')=='request' and HELPER.is_dir():
        subprocess.Popen(['/usr/bin/open','-n','-g',str(HELPER),'--args','--request','--status',str(SUPPORT/'capture-status.json')],
            stdin=subprocess.DEVNULL,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL,start_new_session=True)
# Live capture: pictures of what the session's own processes show on screen.
_capture_at={}
def maybe_capture(profile,sid,row,root,want_terminal):
    if _config().get('captureEnabled') is False or not HELPER.is_dir(): return
    now=time.monotonic()
    if now-_capture_at.get(sid,-99)<45: return
    _capture_at[sid]=now
    pid,up=session_proc(profile,sid,row)
    if not up: return
    pid=int(pid)
    table={}
    for line in subprocess.run(['/bin/ps','-axo','pid=,ppid=,tty=,comm='],capture_output=True,text=True,timeout=5).stdout.splitlines():
        parts=line.split(None,3)
        if len(parts)==4 and parts[0].isdigit(): table[int(parts[0])]=(int(parts[1]),parts[2],parts[3])
    kids={pid}
    for _ in range(8): kids|={k for k,v in table.items() if v[0] in kids}
    kids.discard(pid)
    if root and root not in (HOME,DEV,GAMES,PROJECTS):
        kids|={k for k,v in table.items() if v[2].startswith(str(root)+'/')}
    term=None; cur=pid
    for _ in range(12):
        cur=table.get(cur,(0,'',''))[0]
        if cur<2: break
        if '.app/Contents/MacOS/' in table.get(cur,(0,'',''))[2]: term=cur; break
    urls=[]
    if kids:
        try:
            listing=subprocess.run(['/usr/sbin/lsof','-nP','-iTCP','-sTCP:LISTEN','-a','-p',','.join(map(str,sorted(kids)[:200]))],capture_output=True,text=True,timeout=5).stdout
            ports=sorted({int(m) for m in re.findall(r':(\d{2,5}) \(LISTEN\)',listing)})[:6]
        except (OSError,subprocess.SubprocessError): ports=[]
        import urllib.request
        for port in ports:
            try:
                with urllib.request.urlopen('http://127.0.0.1:%d/'%port,timeout=0.6) as r:
                    if 'html' in (r.headers.get('Content-Type') or ''): urls.append('http://127.0.0.1:%d/'%port)
            except Exception: pass
    # Without Screen Recording only web snapshots are possible; re-check the permission now and then.
    allowed=_read_json(SUPPORT/'capture-status.json').get('screen')
    if allowed is False and not urls and now-_capture_at.get('recheck',-9999)<600: return
    if allowed is False: _capture_at['recheck']=now
    if not (kids or urls or (want_terminal and term)): return
    job={'id':'%s-%d'%(sid[-12:],int(time.time())),'--out':str(SUPPORT/'captures'/sid),'--status':str(SUPPORT/'capture-status.json'),
         '--pids':','.join(map(str,sorted(kids)[:200])),'--urls':','.join(urls[:2]),
         '--term-pid':str(term) if want_terminal and term else '','--tty':table[pid][1] if want_terminal and term else ''}
    tmp=SUPPORT/'capture-request.json.new'; tmp.write_text(json.dumps(job)); tmp.replace(SUPPORT/'capture-request.json')
    # One quiet background helper serves every request, so no app is launched per picture.
    beat=SUPPORT/'capture-alive'
    try: fresh=time.time()-beat.stat().st_mtime<8
    except OSError: fresh=False
    if not fresh and now-_capture_at.get('launched',-99)>20:
        _capture_at['launched']=now
        subprocess.Popen(['/usr/bin/open','-g','-j',str(HELPER),'--args','--daemon','--requests',str(SUPPORT/'capture-request.json'),'--alive',str(beat)],
            stdin=subprocess.DEVNULL,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL,start_new_session=True)
def capture_entries(sid,entries,mapping):
    visual=any(x['kind'] in ('Web','Image','Video','Canvas','Godot','Unreal','Xcode','App') for x in entries)
    folder=SUPPORT/'captures'/sid
    if folder.is_dir() and not folder.is_symlink():
        for p in sorted(folder.glob('*.png')):
            if p.is_symlink() or (p.name=='terminal.png' and visual): continue
            rel='Live capture/'+p.name
            entries.append(dict(path=rel,kind='Image',version=sig(p),time=p.stat().st_mtime)); mapping[rel]=p
        entries.sort(key=lambda x:(x['time'],x['path']))
    return not visual
# Read-only health check for the watched session. It never talks to the model or
# to Hermes: it looks at the session database, the process table and, for a model
# served on this machine, whether its port accepts a connection.
STALL_MODEL=600      # seconds without a reply while the model owes one
STALL_TOOL=1800      # seconds a single command may run before it is flagged
_probe={}
def _endpoint(profile):
    try: text=(profile/'config.yaml').read_text(errors='replace')[:40000]
    except OSError: return None
    m=re.search(r'(?m)^\s+base_url:\s*["\']?https?://(?:127\.0\.0\.1|localhost)(?::(\d+))?',text)
    return ('127.0.0.1',int(m.group(1) or 80)) if m else None
def _listening(ep):
    hit=_probe.get(ep)
    if hit and time.monotonic()-hit[0]<8: return hit[1]
    try:
        with socket.create_connection(ep,timeout=0.4): ok=True
    except OSError: ok=False
    _probe[ep]=(time.monotonic(),ok)
    return ok
def session_proc(profile,sid,row):
    # The CLI's process lease can carry a different ID from its conversation, so match
    # by ID first and by start time second. Returns (pid, alive); alive is None when unknown.
    def up(pid):
        try: os.kill(int(pid),0); return True
        except (OSError,TypeError,ValueError): return False
    data=_read_json(profile/'runtime/active_sessions.json')
    cli=[e for e in data.get('entries',[]) if isinstance(e,dict) and e.get('surface') in ('cli','tui','terminal')]
    hit=next((e for e in cli if sid in (e.get('session_id'),(e.get('metadata') or {}).get('live_session_id'))),None)
    if not hit and row:
        active=max(float(row[8] or 0),float(row[9] or 0),float(row[3] or 0))
        near=[e for e in cli if float(e.get('started_at') or 0)-90<=active and abs(float(e.get('started_at') or 0)-float(row[3] or 0))<=90]
        older=[e for e in cli if float(e.get('started_at') or 0)-90<=float(row[3] or 0)]
        hit=near[-1] if near else (older[0] if len(cli)==1 and older else None)
    if hit: return hit.get('pid'),up(hit.get('pid'))
    seen=_read_json(SUPPORT/'recovery'/(sid+'.seen'))
    if seen.get('pid') and time.time()-float(seen.get('at') or 0)<3*3600: return seen['pid'],up(seen['pid'])
    return None,None
def _busy(port):
    # A local server that is burning CPU is still generating, however long it takes.
    hit=_probe.get(('busy',port))
    if hit and time.monotonic()-hit[0]<20: return hit[1]
    busy=False
    try:
        pids=subprocess.run(['/usr/sbin/lsof','-nP','-iTCP:%d'%port,'-sTCP:LISTEN','-t'],capture_output=True,text=True,timeout=4).stdout.split()
        table=subprocess.run(['/bin/ps','-axo','pid=,ppid=,%cpu='],capture_output=True,text=True,timeout=4).stdout.splitlines()
        rows=[r.split() for r in table]
        group=set(pids)
        for _ in range(4): group|={r[0] for r in rows if len(r)==3 and r[1] in group}
        busy=sum(float(r[2]) for r in rows if len(r)==3 and r[0] in group)>=8.0
    except (OSError,ValueError,subprocess.SubprocessError): pass
    _probe[('busy',port)]=(time.monotonic(),busy)
    return busy
def health(db,profile,sid,row,events):
    if row[4] is not None: return dict(state='ok',detail='',idle=0,waiting='')
    now=time.time()
    idle=max(0,int(now-max(float(row[8] or 0),float(row[9] or 0),float(row[3] or 0))))
    last=db.execute("SELECT role,tool_calls FROM messages WHERE session_id=? AND active=1 ORDER BY id DESC LIMIT 1",(sid,)).fetchone()
    waiting='model'
    if last:
        if last[0]=='assistant': waiting='tool' if last[1] else 'user'
    alive=session_proc(profile,sid,row)[1]
    ep=_endpoint(profile)
    mins=lambda n:'%d min'%(n//60)
    state,detail='ok',''
    if ep and not _listening(ep):
        state,detail='server_down','The model server on port %d is not answering.'%ep[1]
    elif alive is False:
        state,detail='crashed','Hermes stopped without closing this session.'
    elif waiting=='model' and idle>STALL_MODEL and not (ep and _busy(ep[1])):
        state,detail='stalled','No reply from the model for '+mins(idle)+'.'
    elif waiting=='tool' and idle>STALL_TOOL:
        state,detail='stalled','One command has been running for '+mins(idle)+'.'
    else:
        bad=[e.get('detail','') for e in events[:8] if e.get('bad')]
        if len(bad)>=4 and len(set(bad[:4]))==1:
            state,detail='looping','The same command has failed 4 times in a row.'
    out=dict(state=state,detail=detail,idle=idle,waiting=waiting)
    cfg=_config()
    out['auto']=cfg.get('autoRecover') is not False
    rec=_read_json(SUPPORT/'recovery'/(sid+'.json'))
    if rec.get('phase') and time.time()-float(rec.get('at') or 0)<6*3600:
        out['recovery']=dict(phase=str(rec['phase']),detail=str(rec.get('detail',''))[:240],at=float(rec.get('at') or 0))
    cap=_read_json(SUPPORT/'capture-status.json')
    if 'screen' in cap: out['screen']=bool(cap['screen'])
    return out
def marker(tag):
    if not re.fullmatch('[a-f0-9]{32}',tag):return ''
    root=Path('/private/tmp')/('hermes-view-'+tag)
    try:
        if root.is_symlink() or root.stat().st_uid!=os.getuid():return ''
        for p in sorted(root.glob('hermes-tui-active-session-*.json'),key=lambda x:x.stat().st_mtime,reverse=True):
            if not p.is_symlink() and p.stat().st_size<2048:
                return str(json.loads(p.read_text()).get('session_id',''))
    except (OSError,ValueError):pass
    return ''
def row_for(db,sid):
    return db.execute("""SELECT id,source,model,started_at,ended_at,NULL,cwd,message_count,
    (SELECT timestamp FROM messages WHERE session_id=sessions.id ORDER BY id DESC LIMIT 1),last_activity_at
    FROM sessions WHERE id=? LIMIT 1""",(sid,)).fetchone()
def detect(db,profile,req):
    tag=req.get('tag','')
    sid=req.get('id','')
    if tag:
        identity=marker(tag)
        if identity:return identity,[]
        if sid:return sid,[]
        return '',[]
    if sid:return sid,[]
    live=[sid for sid in active_ids(profile) if row_for(db,sid)]
    if not live:
        live=[r[0] for r in db.execute("SELECT id FROM sessions WHERE ended_at is null AND source IN ('cli','local','tui') AND hidden=0 AND archived=0 AND max(started_at,coalesce(last_activity_at,0))>? ORDER BY started_at DESC LIMIT 12",(time.time()-4*3600,))]
    return (live[0] if len(live)==1 else ''),live

def collect(root,paths,mini,since=0,manual=False):
    if not root or not root.is_dir() or root.resolve()!=root: return [],{},[]
    if root in (HOME,DEV,GAMES,PROJECTS) and not manual:
        files=list(dict.fromkeys([q for q in paths if q.parent==root and q.is_file() and q.resolve()==q]))
    else:
        files=list(walk(root,depth=5,limit=3600))
        # Universal agent drop folder: <project>/.hermes-preview/
        pdrop = root / PREVIEW_DIR
        if pdrop.is_dir() and not pdrop.is_symlink():
            for cand in sorted(pdrop.rglob('*')):
                if cand.is_file() and not cand.is_symlink() and ext(cand) in IMAGES|MOVIES|{'html','htm'}:
                    files.append(cand)
        # Also include Unreal Engine viewport screenshots inside Saved/
        for cand in ([root/'Saved/AutoScreenshot.png'] + sorted((root/'Saved/Screenshots').rglob('*'))) if (root/'Saved').is_dir() else []:
            if cand.is_file() and not cand.is_symlink() and ext(cand) in IMAGES:
                files.append(cand)
    entries=[]; mapping={};changes=[]
    edits=max([q.stat().st_mtime_ns for q in files if ext(q) in WEB and ext(q) not in IMAGES and q.exists()] or [0])
    for p in files:
        rel_p=p.relative_to(root)
        is_ue_shot=(len(rel_p.parts)>=2 and rel_p.parts[0]=='Saved' and ext(p) in IMAGES and (rel_p.parts[1]=='AutoScreenshot.png' or rel_p.parts[1]=='Screenshots'))
        is_drop=(len(rel_p.parts)>=2 and rel_p.parts[0]==PREVIEW_DIR and ext(p) in IMAGES|MOVIES|{'html','htm'})
        if not p.exists() or (not safe(rel_p) and not is_ue_shot and not is_drop) or p.resolve()!=p or not (p.is_file() or (p.is_dir() and ext(p) in ('app','xcworkspace','xcodeproj'))): continue
        e=ext(p)
        if e in TEXT|{'tres','gdshader','metal','cs','toml','glsl','sh','html','swift','rs'}:
            st=p.stat()
            changes.append(dict(path=str(p.relative_to(root)),time=st.st_mtime,size=st.st_size))
        if p.name in TOYS and p.stat().st_size<65536:
            kind='Canvas' if reviewed(p.read_bytes())[0] else 'Python'
        elif e in ('html','htm'): kind='Web'
        elif e in IMAGES: kind='Image'
        elif e in MOVIES: kind='Video'
        elif e=='app': kind='App'
        elif p.name=='project.godot': kind='Godot'
        elif e=='uproject': kind='Unreal'
        elif e in ('xcodeproj','xcworkspace') or p.name=='Package.swift': kind='Xcode'
        else: continue
        rel=str(p.relative_to(root))
        v=sig(p)
        if kind=='Web': v+=':'+str(edits)
        stamp=p.stat().st_mtime
        if kind=='Web' and p.stem=='index': stamp=max(stamp,edits/1e9)
        if any(x.lower() in ('backup','backups','old','archive') for x in Path(rel).parts): continue
        entries.append(dict(path=rel,kind=kind,version=v,time=stamp))
        mapping[rel]=p
    entries.sort(key=lambda x:(x['time'],x['path']))
    return entries[-1200:],mapping,sorted(changes,key=lambda x:-x['time'])[:40]

def profile_home(flv):
    """The data folder of a profile: ~/.hermes, one of its profiles, or a Hermes home the
    observer found elsewhere (homes.json)."""
    if flv and flv not in ('hermes','default') and re.fullmatch(r'[A-Za-z0-9._-]{1,64}',flv):
        if (HOME/'.hermes/profiles'/flv).is_dir(): return HOME/'.hermes/profiles'/flv
        other=_read_json(SUPPORT/'homes.json').get(flv)
        if isinstance(other,str) and other.startswith('/') and (Path(other)/'state.db').exists(): return Path(other)
    return HOME/'.hermes'

_cache={}
def main(req):
    mini=req['mini']
    flv=str(req.get('flavor') or 'hermes')
    profile=profile_home(flv)
    dbfile=profile/'state.db'
    resp=dict(version='',files=[],events=[])
    manual=bool(req.get('folder'))
    if req.get('recover') or req.get('capture'):
        control(req)
    events=[]; thread_preview=None
    if manual:paths=[]
    if manual:
        raw=req['folder']
        if mini and not re.fullmatch(r'[a-zA-Z0-9 _./~-]{1,320}',raw):raise ValueError('folder')
        root=(DEV/raw if mini and not raw.startswith(('~','/')) else Path(raw).expanduser()).resolve()
        if root in (HOME,Path('/')) or not inside(root,HOME) or not safe(root.relative_to(HOME)) or not root.is_dir():
            return dict(version='',warning='Choose a readable project folder inside your home directory.')
        item=dict(id='folder',name=root.name,model='Folder',source='folder',start=0,time=0,ended=False,count=0,root=str(root),mini=mini)
    else:
        with contextlib.closing(read_db(dbfile)) as db:
            sid,live=detect(db,profile,req)
            if not sid:
                resp['choices']=live
                return resp
            resp['identity']=sid
            row=row_for(db,sid)
            if not row:return resp
            signature=(str(dbfile),sid,tuple(row),sig(dbfile),sig(Path(str(dbfile)+'-wal')))
            if _cache.get("signature")==signature and time.monotonic()-_cache['at']<12:
                item,events,paths,thread_preview=_cache['result']
            else:
                item,events,paths,thread_preview=inspect(db,row,mini,True)
                _cache.update(signature=signature,at=time.monotonic(),result=(dict(item),events,paths,thread_preview))
            item=dict(item)
            try: resp['health']=health(db,profile,sid,row,events)
            except Exception: pass
        root=Path(item['root']) if item['root'] else None
    entries,mapping,changes=collect(root,paths,mini,item['start'],manual)
    if not manual and not item.get('ended'):
        try: maybe_capture(profile,sid,row,root,capture_entries(sid,entries,mapping))
        except Exception: pass
    synthetic_html=None
    if thread_preview and not any(x['kind'] in ('Web','Image','Video','Canvas') and x['time']>=thread_preview[0] for x in entries):
        ts,html_body=thread_preview
        sname='__hermes_live_preview__.html'
        sver='thread-'+hashlib.sha256(html_body.encode('utf-8',errors='replace')).hexdigest()[:16]
        entries.append(dict(path=sname,kind='Web',version=sver,time=float(ts or time.time())))
        synthetic_html=(sname,sver,html_body)
    resp['changes']=changes
    if root and root not in (HOME,DEV,GAMES,PROJECTS) and root.resolve()==root:
        for status in (root/'docs/STATUS.md',root/'STATUS.md'):
            if not status.is_file() or status.resolve()!=status or status.stat().st_size>150000:continue
            # Only include explicit progress headings and checked milestones.
            notes=[];section=''
            for line in status.read_text(errors='replace').splitlines():
                t=line.strip()
                if t.startswith('#'):
                    section=t.strip('# ').lower();continue
                if not t:continue
                if notes and notes[-1]['label']=='Done' and line.startswith(('  ','\t')) and not t.startswith(('-', '*')):
                    notes[-1]['text']=(notes[-1]['text']+' '+t)[:240]
                    continue
                if re.match(r'^[-*] \[x\]',t,re.I):
                    notes.append({'label':'Done','text':t[5:].strip()[:240]})
                elif section in ('next action','next','next step','next steps','in progress','current task'):
                    tag='Working' if section in ('current task','in progress') else 'Next'
                    if notes and notes[-1]['label']==tag and not t.startswith('-'):notes[-1]['text']=(notes[-1]['text']+' '+t)[:240]
                    else:notes.append({'label':tag,'text':t.lstrip('- ')[:240]})
            resp['milestones']=notes[-4:]
            break
    resp.update(thread=item,events=events[:40],files=entries)
    game=next((mapping[x['path']] for x in reversed(entries) if x['kind']=='Godot'),None)
    uproj=next((mapping[x['path']] for x in reversed(entries) if x['kind']=='Unreal'),None)
    if game and uproj and root:
        # A folder that holds both a Godot and an Unreal project used to show each world in
        # turn. Follow the project whose files changed last.
        def latest(project):
            base=str(project.parent.relative_to(root))
            prefix='' if base=='.' else base+'/'
            return max([c['time'] for c in changes if c['path'].startswith(prefix)] or [project.stat().st_mtime])
        if latest(uproj)>=latest(game): game=None
        else: uproj=None
    if game and game.stat().st_size<512000:
        config=game.read_text(errors='replace')
        name=re.search(r'^config/name="([^"]{1,80})"',config,re.M)
        scene=re.search(r'^run/main_scene="res://([^"]{1,300})"',config,re.M)
        if name: item['name']=name[1]
        resp['engine']='Godot'
        resp['ready']=False
        if scene:
            dest=game.parent/scene[1]
            if inside(dest,game.parent) and dest.resolve()==dest and dest.is_file() and dest.stat().st_size>0:
                resp['ready']=True
            resp['scene']=scene[1]
        elif 'run/main_scene="uid://' in config:resp['ready']=True
    if not req.get('stream') and not req.get('launch') and root and game:
        update_world(root,game,req,resp)
    if uproj and not resp.get('engine'):
        resp['engine']='Unreal'
        resp['ready']=True
        resp['scene']=uproj.name
        item['name']=uproj.stem
    if not req.get('stream') and not req.get('launch') and root and uproj:
        if not resp.get('world'):
            update_unreal_world(root,uproj,req,resp)
        maybe_trigger_unreal_snap(root,uproj)
    if not resp.get('edit') and root and changes:
        for ch in changes[:6]:
            cp=root/ch['path']
            if cp.is_file() and cp.resolve()==cp and cp.stat().st_size<240000 and ext(cp) in ('py','cpp','h','hpp','swift','gd','js','ts','html','ini','uproject'):
                try:
                    clines=cp.read_text(errors='replace').splitlines()
                    start=next((i for i,ln in enumerate(clines) if ln.strip() and not ln.strip().startswith('#!')),0)
                    resp['edit']=dict(path=ch['path'],line=start+1,code='\n'.join(clines[start:start+6])[:900],time=ch['time'],token=sig(cp))
                    break
                except OSError: pass
    if any(x['kind']=='Python' for x in entries):resp['warning']='New Python drawing code needs review. Showing available previews.'
    if mini and req.get('thumbs'):
        thumbs={};total=0
        for name in req['thumbs'][:8]:
            q=mapping.get(name)
            if not q or q.resolve()!=q or ext(q) not in IMAGES or q.stat().st_size>850000:continue
            if total>2500000:break
            thumb=q.read_bytes()
            total+=len(thumb)
            thumbs[name]=base64.b64encode(thumb).decode()
        resp['thumbs']=thumbs
    file=next((x for x in entries if x['path']==req.get('file')),None)
    if not file:file=next((x for x in reversed(entries) if x['kind'] in ('Web','Image','Video','Canvas')),None)
    if not file and entries:file=entries[-1]
    if not file:return resp
    if synthetic_html and file['path']==synthetic_html[0]:
        resp['chosen']=file['path']
        if file['version']==req.get('seen') and item['root']==req.get('oldRoot') and file['path']==req.get('showing'): return resp
        if req.get('metadataOnly'): return resp
        resp['bundle']={synthetic_html[0]:base64.b64encode(synthetic_html[2].encode('utf-8')).decode()}
        return resp
    p=mapping[file['path']]
    if req.get('launch'):
        if not mini or file['path']!=req['launch'] or str(p)!=req.get('expected') or p.resolve()!=p or not (inside(p,DEV) or inside(p,GAMES)): raise ValueError('launch')
        if file['kind']=='Godot' and Path('/Applications/Godot.app').is_dir():
            subprocess.run(['/usr/bin/open','-n','-a','/Applications/Godot.app','--args','--path',str(p.parent)],check=True,stdout=subprocess.DEVNULL)
        elif file['kind']=='App': subprocess.run(['/usr/bin/open',str(p)],check=True,stdout=subprocess.DEVNULL)
        else: raise ValueError('launch')
        return {'version':'','launched':True}
    resp['chosen']=file['path']
    if req.get('stream') and (not mini or file['kind']!='Video' or p.resolve()!=p or req.get('expected')!=str(p) or req.get('stream')!=file['version']):raise ValueError('stale movie')
    if req.get('stream') and mini and file['kind']=='Video' and p.resolve()==p and req.get('expected')==str(p) and req.get('stream')==file['version']:
        import shutil
        with p.open('rb') as src:shutil.copyfileobj(src,sys.stdout.buffer,1024*1024)
        return None
    if mini and file['kind']=='Video':
        resp['movieSize']=p.stat().st_size
        return resp
    if file['version']==req.get('seen') and item['root']==req.get('oldRoot') and file['path']==req.get('showing'): return resp
    if req.get('metadataOnly'):return resp
    if file['kind'] in ('Web','Canvas') or (mini and file['kind'] in ('Video','Capture','Image')):
        # Ship a limited, non-executable asset set. No scripts run on the host.
        bundle={}; size=0
        candidates=[p]
        if file['kind']=='Web' and p.parent not in (HOME,DEV,GAMES,PROJECTS):
            candidates+=[q for q in walk(p.parent) if q!=p and ext(q) in WEB and ext(q) not in ('htm','html')]
        for q in candidates:
            if q.resolve()!=q or not q.is_file(): continue
            if size+q.stat().st_size>24000000:
                resp['warning']='Preview size limit reached (24 MB).'
                continue
            content=q.read_bytes()
            size+=len(content)
            bundle[str(q.relative_to(p.parent))]=base64.b64encode(content).decode()
        if sig(p)!=file['version'].split(':')[0] or p.name not in bundle or not bundle[p.name]:
            resp['warning']=resp.get('warning') or 'Saving output. Keeping the last preview.'
            resp.pop('chosen',None)
            return resp
        resp['bundle']=bundle
    return resp
if __name__=='__main__' and '--stdio' in sys.argv:
    while True:
        signal.alarm(30)
        line=sys.stdin.buffer.readline()
        if not line:break
        signal.alarm(18)
        try:
            request=json.loads(line)
            if request.get('stream') or request.get('launch'):raise ValueError('read-only')
            answer=main(request)
            print(json.dumps(answer,ensure_ascii=True,separators=(',',':')),flush=True)
        except BrokenPipeError:break
        except Exception as exc:print(json.dumps({'version':'','error':type(exc).__name__}),flush=True)
        finally:signal.alarm(0)
elif __name__=='__main__':
    signal.alarm(600 if REQUEST.get('stream') else 18)
    try:
        result=main(REQUEST)
        if result is not None:print(json.dumps(result,ensure_ascii=True,separators=(',',':')))
    except Exception as exc: print(json.dumps({'version':'','error':type(exc).__name__}))
