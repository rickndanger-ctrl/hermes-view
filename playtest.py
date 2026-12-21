"""Prepare a disposable playtest. Invoked only by the confirmed Test button."""
import os,sys,stat,shutil,subprocess,tempfile,json,tarfile,re
from pathlib import Path
HOME=Path.home()
ENGINE=Path('/Applications/Godot.app')
CACHE=HOME/'Library/Caches/io.hermesview.app'
LIMIT=650*1024*1024
def _remote_host():
    env = os.environ.get('HERMES_VIEW_REMOTE_HOST', '').strip()
    if env: return env
    cfg_p = HOME/'Library/Application Support/Hermes View/config.json'
    try: return str(json.loads(cfg_p.read_text()).get('remoteHost') or '').strip()
    except (OSError, ValueError): return ''
def _ssh_cmd():
    host = _remote_host()
    if not host: raise RuntimeError('No remote SSH host configured')
    return ['/usr/bin/ssh','-T','-oBatchMode=yes','-oStrictHostKeyChecking=yes','-oClearAllForwardings=yes',
            '-oForwardAgent=no','-oConnectTimeout=6','-oServerAliveInterval=8','-oServerAliveCountMax=2',host]
def valid(app):
    if not app.is_dir() or app.is_symlink():return False
    requirement='anchor apple generic and identifier "org.godotengine.godot" and certificate leaf[subject.OU] = "6K46PWY5DM"'
    return subprocess.run(['/usr/bin/codesign','--verify','--deep','--strict','-R='+requirement,str(app)],
                          stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL,timeout=40).returncode==0

def publish(root,runtime=False):
    # This function is also the entire remote sender. It only packs regular files.
    import os,sys,stat,tarfile,re,signal
    from pathlib import Path
    signal.alarm(240)
    root=Path(root)
    if root.resolve()!=root or not root.is_dir():raise ValueError()
    if runtime:
        if root!=Path('/Applications/Godot.app'):raise ValueError()
    elif __name__=='__remote__':
        if not any(base in root.parents for base in (Path.home()/'Games',Path.home()/'Developer')):raise ValueError()
    skip={'builds','node_modules','__pycache__','venv','backups','scratch','dist','target'}
    def permit(name):
        return runtime or (not name.startswith('.') and name not in skip and not name.endswith(('.app','.pck','.zip','.dmg','.pem','.key','.p12')) and not re.search(r'(?i)(?:^|[-_])(credentials?|secrets?|passwords?|tokens?|private[-_]key|auth)(?:[._-]|$)',name))
    total=count=0
    with tarfile.open(mode='w|',fileobj=sys.stdout.buffer,bufsize=256*1024) as tar:
        for base,dirs,files in os.walk(root):
            dirs[:]=[x for x in dirs if permit(x) and not (Path(base)/x).is_symlink()]
            for name in files:
                p=Path(base)/name
                if not permit(name) or p.resolve()!=p or not p.is_file():continue
                with p.open('rb') as f:
                    st=os.fstat(f.fileno())
                    if not stat.S_ISREG(st.st_mode):continue
                    total+=st.st_size;count+=1
                    if total>650*1024*1024 or count>24000:raise ValueError()
                    info=tarfile.TarInfo(p.relative_to(root).as_posix())
                    info.size=st.st_size;info.mode=st.st_mode&0o777;info.mtime=int(st.st_mtime)
                    tar.addfile(info,f)
                if not runtime and p.stat().st_mtime_ns!=st.st_mtime_ns:raise ValueError()
def receive(root,dst,remote,runtime=False):
    import inspect
    code="__name__="+repr('__remote__' if remote else '__local__')+"\n"+inspect.getsource(publish)+"\npublish("+repr(str(root))+","+repr(runtime)+")\n"
    cmd=_ssh_cmd()+['exec /usr/bin/python3 -I -B -'] if remote else ['/usr/bin/python3','-I','-B','-']
    dst.mkdir(mode=0o700)
    if shutil.disk_usage(dst).free<2*LIMIT:raise ValueError()
    with subprocess.Popen(cmd,stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=subprocess.DEVNULL) as proc:
        proc.stdin.write(code.encode());proc.stdin.close()
        try:
            total=count=0
            with tarfile.open(mode='r|',fileobj=proc.stdout,bufsize=256*1024) as tar:
                for item in tar:
                    path=Path(item.name)
                    total+=item.size;count+=1
                    if path.is_absolute() or '..' in path.parts or not item.isreg() or item.size<0 or total>LIMIT or count>24000:raise ValueError()
                    target=dst/path
                    target.parent.mkdir(parents=True,exist_ok=True)
                    with tar.extractfile(item) as src,target.open('xb') as out:shutil.copyfileobj(src,out,256*1024)
                    target.chmod(0o700 if runtime and item.mode&0o111 else 0o600)
                    if target.stat().st_size!=item.size:raise ValueError()
            while proc.stdout.read(65536):pass
            if proc.wait(timeout=8)!=0:raise ValueError()
        finally:
            if proc.poll() is None:proc.kill()
def obtain_engine(remote):
    if valid(ENGINE):return ENGINE
    if not remote:raise RuntimeError()
    local=CACHE/'Playtest-Godot.app'
    if valid(local):return local
    with tempfile.TemporaryDirectory(dir=CACHE) as raw:
        staged=Path(raw)/'Godot.app'
        receive(ENGINE,staged,True,True)
        if not valid(staged):raise RuntimeError()
        if local.exists():raise RuntimeError()
        staged.rename(local)
    return local

def test(root,remote):
    os.umask(0o077)
    CACHE.mkdir(mode=0o700,parents=True,exist_ok=True)
    try:engine=obtain_engine(remote)
    except Exception:
        print('Could not verify the signed Godot runtime. Check your remote host or install Godot locally.',flush=True);return
    with tempfile.TemporaryDirectory(prefix='HermesView-Play-') as raw:
        folder=Path(raw).resolve()/'game'
        try:
            receive(root,folder,remote)
            if not (folder/'project.godot').is_file():raise ValueError()
        except Exception:
            print('Could not snapshot the game. Check the connection, free space and 650 MiB limit.',flush=True);return
        try:
            with (Path(raw)/'import.log').open('wb') as log:
                args=[str(engine/'Contents/MacOS/Godot'),'--headless','--path',str(folder),'--import']
                subprocess.run(args,stdout=log,stderr=log,stdin=subprocess.DEVNULL,timeout=120,check=True)
            launch=subprocess.Popen(['/usr/bin/open','-n','-W','-a',str(engine),'--args','--path',str(folder),'--windowed','--resolution','960x540'],stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
            try:
                launch.wait(timeout=2)
                print('Test closed early. The game may still be missing scripts or assets.',flush=True)
            except subprocess.TimeoutExpired:
                print('Godot launched. Close its window when finished.',flush=True)
                sys.stdout.close()
                launch.wait()
        except Exception:print('Godot could not prepare this copy. Try again after the next save.',flush=True)
if __name__=='__main__':test(Path(sys.argv[1]),sys.argv[2]=='remote')
