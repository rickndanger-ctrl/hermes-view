"""Phone access for Hermes View: a small private web page with the live view, the Hermes
terminal and repair status. Started by the app, never by itself.

- Listens on one address only: this Mac's Tailscale address when there is one, else its
  local network address. Never on every interface.
- Every request needs the key from the QR code. The key lives in the link's fragment, so
  it is never part of a request line, and it expires (12 hours by default).
- The terminal is not a new shell. It reads and types into Hermes sessions that were
  started inside tmux or screen by Hermes View (names starting with "hv-").
- Uses only the Python standard library and stays idle between requests.
"""
import hmac, json, os, re, secrets, shlex, socket, subprocess, sys, threading, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import urlparse, parse_qs

HOME = Path.home()
BASE = HOME/'Library/Application Support/Hermes View'
DIR = BASE/'remote'
STATE = DIR/'access.json'
NAME = re.compile(r'hv-[A-Za-z0-9-]{1,40}')
HOST = re.compile(r'[A-Za-z0-9._-]{1,120}')
PRE = 'PATH=/opt/homebrew/bin:/usr/local/bin:$PATH; '
KEYS = dict(enter='Enter', up='Up', down='Down', left='Left', right='Right', esc='Escape', tab='Tab', ctrlc='C-c', back='BSpace', space='Space')
RAW = dict(enter='\r', up='\033[A', down='\033[B', left='\033[D', right='\033[C', esc='\033', tab='\t', ctrlc='\003', back='\177', space=' ')
fails = {'n': 0, 'until': 0}

def read(path, default):
    try: return json.loads(Path(path).read_text())
    except (OSError, ValueError): return default
def remote_host():
    cfg = read(BASE/'config.json', {})
    host = str(cfg.get('remoteHost') or '').strip() if isinstance(cfg, dict) else ''
    return host if HOST.fullmatch(host) and not (BASE/'local-only').exists() else ''
def sh(host, script, data=None, timeout=6):
    """Run a short snippet here or on the configured remote host (one shared SSH connection)."""
    if host:
        cmd = ['/usr/bin/ssh', '-T', '-oBatchMode=yes', '-oStrictHostKeyChecking=yes', '-oConnectTimeout=4', '-oControlMaster=auto',
               '-oControlPath=~/.ssh/hv-%C', '-oControlPersist=120', '-oClearAllForwardings=yes', '-oForwardAgent=no', host, PRE+script]
    else: cmd = ['/bin/zsh', '-f', '-c', PRE+script]
    try: return subprocess.run(cmd, input=data, capture_output=True, text=True, timeout=timeout, errors='replace').stdout
    except (OSError, subprocess.SubprocessError): return ''
def sessions():
    found = []
    for host in dict.fromkeys(['', remote_host()]):
        out = sh(host, "tmux -L hermesview list-sessions -F '#{session_name}' 2>/dev/null | sed 's/^/tmux /'; "
                       "/usr/bin/screen -ls 2>/dev/null | sed -n 's/^[[:space:]]*[0-9]*\\.\\(hv-[A-Za-z0-9-]*\\).*/screen \\1/p'")
        for line in out.splitlines():
            kind, _, name = line.partition(' ')
            if kind in ('tmux', 'screen') and NAME.fullmatch(name):
                found.append(dict(id=f'{kind}|{host}|{name}', name=name, host=host or 'this Mac'))
    return found
def target(ident):
    kind, host, name = (str(ident).split('|')+['', ''])[:3]
    if kind not in ('tmux', 'screen') or not NAME.fullmatch(name) or host not in ('', remote_host()): raise ValueError('session')
    return kind, host, shlex.quote(name)
def screen_text(ident):
    kind, host, name = target(ident)
    if kind == 'tmux': return sh(host, f'tmux -L hermesview capture-pane -p -e -J -t {name}')
    return sh(host, f'f=$(mktemp); /usr/bin/screen -S {name} -X hardcopy "$f"; sleep 0.15; cat "$f"; rm -f "$f"')
def send(ident, text='', key=''):
    kind, host, name = target(ident)
    text = str(text)[:4000]
    if key and key not in KEYS: raise ValueError('key')
    if kind == 'tmux':
        if text: sh(host, f'tmux -L hermesview send-keys -t {name} -l -- {shlex.quote(text)}')
        if key: sh(host, f'tmux -L hermesview send-keys -t {name} {KEYS[key]}')
    else:
        raw = text+RAW.get(key, '')
        if raw: sh(host, f'/usr/bin/screen -S {name} -X stuff {shlex.quote(raw)}')
def repairs():
    items = []
    for f in sorted((BASE/'recovery').glob('*.json'), key=lambda p: p.stat().st_mtime, reverse=True)[:3] if (BASE/'recovery').is_dir() else []:
        d = read(f, {})
        if d.get('phase') and time.time()-float(d.get('at') or 0) < 6*3600:
            items.append(dict(session=f.stem[-8:], phase=str(d['phase']), detail=str(d.get('detail', ''))[:240], at=float(d.get('at') or 0)))
    return items
def report():
    files = sorted((BASE/'recovery').glob('*-report-*.md'), key=lambda p: p.stat().st_mtime) if (BASE/'recovery').is_dir() else []
    return files[-1].read_text(errors='replace')[-12000:] if files else ''

class Handler(BaseHTTPRequestHandler):
    server_version = 'HermesView'
    def log_message(self, *a): pass
    def out(self, code, body=b'', kind='application/json'):
        self.send_response(code)
        for k, v in (('Content-Type', kind), ('Content-Length', str(len(body))), ('Cache-Control', 'no-store'), ('X-Content-Type-Options', 'nosniff'),
                     ('Referrer-Policy', 'no-referrer'), ('Content-Security-Policy', "default-src 'self'; style-src 'unsafe-inline'; script-src 'unsafe-inline'; img-src blob:")):
            self.send_header(k, v)
        self.end_headers(); self.wfile.write(body)
    def allowed(self):
        st = read(STATE, {})
        if time.time() < fails['until'] or not st.get('key') or time.time() > float(st.get('expires') or 0): return False
        ok = hmac.compare_digest(str(self.headers.get('X-Key') or ''), str(st['key']))
        if not ok:
            fails['n'] += 1
            if fails['n'] >= 20: fails.update(n=0, until=time.time()+600)
        else: fails['n'] = 0
        return ok
    def do_GET(self):
        url = urlparse(self.path)
        if url.path == '/': return self.out(200, PAGE.encode(), 'text/html; charset=utf-8')
        if not self.allowed(): return self.out(403, b'{"error":"key"}')
        try: (DIR/'active').write_text(str(time.time()))
        except OSError: pass
        q = parse_qs(url.query)
        try:
            if url.path == '/api/state':
                return self.out(200, json.dumps(dict(sessions=sessions(), repairs=repairs(), expires=read(STATE, {}).get('expires'))).encode())
            if url.path == '/api/screen':
                return self.out(200, json.dumps(dict(text=screen_text(q.get('s', [''])[0]))).encode())
            if url.path == '/api/report': return self.out(200, json.dumps(dict(text=report())).encode())
            if url.path == '/api/view':
                f = DIR/'view.jpg'
                if not f.is_file() or time.time()-f.stat().st_mtime > 30: return self.out(204)
                return self.out(200, f.read_bytes(), 'image/jpeg')
        except ValueError: return self.out(400, b'{"error":"request"}')
        self.out(404, b'{}')
    def do_POST(self):
        if not self.allowed(): return self.out(403, b'{"error":"key"}')
        if urlparse(self.path).path != '/api/keys': return self.out(404, b'{}')
        try:
            body = json.loads(self.rfile.read(min(int(self.headers.get('Content-Length') or 0), 20000)) or b'{}')
            send(body.get('s', ''), body.get('text', ''), body.get('key', ''))
            self.out(200, b'{"ok":true}')
        except (ValueError, TypeError): self.out(400, b'{"error":"request"}')

def address():
    for exe in ('/Applications/Tailscale.app/Contents/MacOS/Tailscale', '/opt/homebrew/bin/tailscale', '/usr/local/bin/tailscale'):
        if os.access(exe, os.X_OK):
            try:
                ip = subprocess.run([exe, 'ip', '-4'], capture_output=True, text=True, timeout=5).stdout.split()
                if ip and re.fullmatch(r'100\.\d+\.\d+\.\d+', ip[0]): return ip[0], True
            except (OSError, subprocess.SubprocessError): pass
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    try: s.connect(('192.0.2.1', 9)); return s.getsockname()[0], False
    except OSError: return '127.0.0.1', False
    finally: s.close()

def main():
    os.umask(0o077)
    DIR.mkdir(parents=True, exist_ok=True, mode=0o700)
    hours = float(sys.argv[sys.argv.index('--hours')+1]) if '--hours' in sys.argv else 12
    ip, private = address()
    server = None
    for port in (8722, 8723, 8724, 0):
        try: server = ThreadingHTTPServer((ip, port), Handler); break
        except OSError: continue
    if not server: sys.exit(1)
    server.daemon_threads = True
    key = secrets.token_urlsafe(24)
    expires = time.time()+hours*3600
    tmp = DIR/'access.json.new'
    tmp.write_text(json.dumps(dict(key=key, expires=expires, url=f'http://{ip}:{server.server_address[1]}/', tailscale=private, pid=os.getpid())))
    tmp.replace(STATE)
    parent = os.getppid()
    def watch():
        # Stop when the app that started us is gone, the key is revoked, or it has expired.
        while time.time() < expires and os.getppid() == parent and read(STATE, {}).get('key') == key: time.sleep(2)
        try:
            if read(STATE, {}).get('key') == key: STATE.unlink()
        except OSError: pass
        for leftover in ('view.jpg', 'active'):
            try: (DIR/leftover).unlink()
            except OSError: pass
        os._exit(0)
    threading.Thread(target=watch, daemon=True).start()
    server.serve_forever()

PAGE = r"""<!doctype html><html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
<meta name="apple-mobile-web-app-capable" content="yes"><meta name="theme-color" content="#11100D">
<title>Hermes View</title><style>
:root{--ink:#0B0A08;--bar:#171511;--raised:#1E1B15;--line:#2B261D;--label:#F7F0DC;--sub:#B9AE93;--quiet:#847A64;--amber:#FFBF00;--green:#8FCB9B;--coral:#FF8C5A}
*{box-sizing:border-box;-webkit-tap-highlight-color:transparent}html,body{margin:0;height:100%;background:var(--ink);color:var(--label);font:15px -apple-system,system-ui,sans-serif}
body{display:flex;flex-direction:column;padding:env(safe-area-inset-top) 0 env(safe-area-inset-bottom)}
header{display:flex;align-items:center;gap:10px;padding:10px 14px;background:var(--bar);border-bottom:1px solid var(--line)}
header b{font-weight:650}header .mark{color:var(--amber);font-size:18px}select{margin-left:auto;max-width:52%;background:var(--raised);color:var(--label);border:1px solid var(--line);border-radius:8px;padding:6px 8px;font-size:14px}
nav{display:flex;background:var(--bar);border-bottom:1px solid var(--line)}nav button{flex:1;padding:9px 0;background:none;border:0;color:var(--quiet);font-size:14px;font-weight:600;border-bottom:2px solid transparent}
nav button.on{color:var(--label);border-color:var(--amber)}
#note{display:none;padding:7px 14px;font-size:13px;background:rgba(255,140,90,.12);color:var(--coral)}#note.good{background:rgba(143,203,155,.12);color:var(--green)}
main{flex:1;min-height:0;position:relative}main>div{position:absolute;inset:0;display:none;overflow:auto}main>div.on{display:block}
#view{text-align:center}#view img{max-width:100%;display:block;margin:0 auto}#view p,#empty{color:var(--quiet);padding:40px 24px;text-align:center;line-height:1.5}
#term{background:#080706}#screen{margin:0;padding:8px;font:11px/1.25 ui-monospace,Menlo,monospace;white-space:pre;color:#EADBA8;min-width:max-content}
#report{padding:14px;white-space:pre-wrap;font:13px/1.45 ui-monospace,Menlo,monospace;color:var(--sub)}
footer{background:var(--bar);border-top:1px solid var(--line);padding:8px 10px}
#keys{display:flex;gap:6px;overflow-x:auto;padding-bottom:8px}#keys button{flex:none;min-width:44px;padding:8px 10px;background:var(--raised);color:var(--sub);border:1px solid var(--line);border-radius:8px;font:600 13px ui-monospace,Menlo,monospace}
#keys button:active{background:var(--line)}form{display:flex;gap:8px}textarea{flex:1;resize:none;height:42px;max-height:120px;background:var(--ink);color:var(--label);border:1px solid var(--line);border-radius:10px;padding:10px;font:16px -apple-system,system-ui}
form button{padding:0 16px;border:0;border-radius:10px;background:linear-gradient(#FFD700,#FFBF00);color:#1a1400;font-weight:700;font-size:15px}
</style></head><body>
<header><span class="mark">&#9877;</span><b>Hermes View</b><select id="pick" aria-label="Session"></select></header>
<nav><button data-t="view" class="on">View</button><button data-t="term">Terminal</button><button data-t="report">Repairs</button></nav>
<div id="note"></div>
<main><div id="view" class="on"><img id="shot" alt="Hermes View window" hidden><p id="noview">Waiting for the Hermes View window&hellip;</p></div>
<div id="term"><pre id="screen"></pre><div id="empty" hidden>No Hermes terminal to attach to yet. Start Hermes from Hermes View (Start Hermes, or a project's terminal button) and it will appear here.</div></div>
<div id="report">No repairs yet.</div></main>
<footer id="foot" hidden><div id="keys"><button data-k="enter">&crarr;</button><button data-k="up">&uarr;</button><button data-k="down">&darr;</button><button data-k="left">&larr;</button><button data-k="right">&rarr;</button><button data-k="esc">esc</button><button data-k="tab">tab</button><button data-k="ctrlc">^C</button><button data-k="back">&#9003;</button><button data-x="y">y</button><button data-x="n">n</button></div>
<form id="f"><textarea id="box" placeholder="Type to Hermes" autocapitalize="off" autocorrect="off" spellcheck="false"></textarea><button>Send</button></form></footer>
<script>
const key=(location.hash.match(/k=([\w-]+)/)||[])[1]||sessionStorage.k||'';if(key){sessionStorage.k=key;history.replaceState(null,'',location.pathname)}
const $=id=>document.getElementById(id);let tab='view',sid='',dead=false,lastShot='';
const api=(p,o={})=>fetch(p,{...o,headers:{'X-Key':key,'Content-Type':'application/json'}}).then(r=>{if(r.status==403){dead=true;note('This link has expired or was revoked. Scan a new code in Hermes View.');throw 0}return r});
function note(t,good){const n=$('note');n.textContent=t;n.className=good?'good':'';n.style.display=t?'block':'none'}
const C=['#3b352a','#ff8c5a','#8fcb9b','#ffbf00','#7aa7d8','#c9a0dc','#7fc7c0','#eadba8','#847a64','#ffa98a','#b5e3bf','#ffd700','#a8c6ea','#dcc1ea','#aee0da','#fff8dc'];
function c256(n){if(n<16)return C[n];if(n>231){const v=8+(n-232)*10;return`rgb(${v},${v},${v})`}n-=16;const f=x=>x?55+x*40:0;return`rgb(${f(n/36|0)},${f((n/6|0)%6)},${f(n%6)})`}
function ansi(s){let out='',fg='',bold=false,open=false;const esc=t=>t.replace(/[&<>]/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;'}[c]));
 for(const part of s.split(/(\x1b\[[0-9;]*m)/)){const m=part.match(/^\x1b\[([0-9;]*)m$/);if(!m){if(part)out+=esc(part.replace(/\x1b\[[0-9;?]*[A-Za-z]/g,''));continue}
  const a=m[1].split(';').map(Number);for(let i=0;i<a.length;i++){const v=a[i];if(v===0){fg='';bold=false}else if(v===1)bold=true;else if(v===22)bold=false;else if(v>=30&&v<=37)fg=C[v-30];else if(v>=90&&v<=97)fg=C[v-82];else if(v===39)fg='';
   else if(v===38&&a[i+1]===5){fg=c256(a[i+2]);i+=2}else if(v===38&&a[i+1]===2){fg=`rgb(${a[i+2]},${a[i+3]},${a[i+4]})`;i+=4}else if(v===48&&a[i+1]===5)i+=2;else if(v===48&&a[i+1]===2)i+=4}
  if(open)out+='</span>';open=!!(fg||bold);if(open)out+=`<span style="${fg?'color:'+fg+';':''}${bold?'font-weight:700':''}">`}
 return out+(open?'</span>':'')}
async function state(){if(dead)return;try{const s=await(await api('/api/state')).json();const p=$('pick'),ids=s.sessions.map(x=>x.id);
  if(p.dataset.ids!==ids.join()){p.dataset.ids=ids.join();p.innerHTML=s.sessions.map(x=>`<option value="${x.id}">${x.name.slice(3)} · ${x.host}</option>`).join('');if(!ids.includes(sid))sid=ids[0]||'';p.value=sid;p.hidden=!ids.length}
  $('empty').hidden=!!sid;$('screen').hidden=!sid;$('foot').hidden=!(sid&&tab=='term');
  const r=s.repairs[0];if(r&&Date.now()/1000-r.at<900){const t={diagnosing:'Repair agent is working',restarting:'Restarting Hermes',restarted:'Recovered',blocked:'Repair needs you',failed:'Restart failed',gave_up:'Repair needs you'}[r.phase];if(t)note(t+': '+r.detail,r.phase=='restarted')}else if(!dead)note('')}catch(e){}}
async function screen(){if(dead||tab!='term'||!sid||document.hidden)return;try{const s=await(await api('/api/screen?s='+encodeURIComponent(sid))).json();const el=$('screen'),t=$('term'),stick=t.scrollTop+t.clientHeight>=t.scrollHeight-30;const h=ansi(s.text.replace(/\s+$/,''));if(el.dataset.h!==h){el.dataset.h=h;el.innerHTML=h;if(stick)t.scrollTop=t.scrollHeight}}catch(e){}}
async function view(){if(dead||tab!='view'||document.hidden)return;try{const r=await api('/api/view');if(r.status!=200)return;const b=await r.blob(),u=URL.createObjectURL(b),i=$('shot');i.onload=()=>{if(lastShot)URL.revokeObjectURL(lastShot);lastShot=u};i.src=u;i.hidden=false;$('noview').hidden=true}catch(e){}}
async function rep(){try{const s=await(await api('/api/report')).json();$('report').textContent=s.text||'No repairs yet.'}catch(e){}}
const keys=b=>api('/api/keys',{method:'POST',body:JSON.stringify({s:sid,...b})}).then(()=>setTimeout(screen,150)).catch(()=>{});
document.querySelectorAll('nav button').forEach(b=>b.onclick=()=>{tab=b.dataset.t;document.querySelectorAll('nav button').forEach(x=>x.classList.toggle('on',x==b));document.querySelectorAll('main>div').forEach(d=>d.classList.toggle('on',d.id==tab));$('foot').hidden=!(sid&&tab=='term');if(tab=='term')screen();if(tab=='view')view();if(tab=='report')rep()});
$('pick').onchange=e=>{sid=e.target.value;$('screen').dataset.h='';screen()};
$('keys').onclick=e=>{const b=e.target.closest('button');if(!b)return;keys(b.dataset.k?{key:b.dataset.k}:{text:b.dataset.x})};
$('f').onsubmit=e=>{e.preventDefault();const t=$('box').value;$('box').value='';keys(t?{text:t,key:'enter'}:{key:'enter'})};
if(!key){dead=true;note('Open this page by scanning the code in Hermes View.')}else{state();view();setInterval(state,4000);setInterval(screen,900);setInterval(view,2500)}
</script></body></html>"""

if __name__ == '__main__': main()
