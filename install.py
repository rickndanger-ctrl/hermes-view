"""Install or remove the per-user watcher without changing Hermes or shell configuration."""
from pathlib import Path
import subprocess,sys,plistlib,os
home=Path.home()
label='io.hermesview.observer'
gui='gui/'+str(os.getuid())
plist=home/'Library/LaunchAgents'/(label+'.plist')
program=home/'Applications/Hermes View.app/Contents/Resources/companion.py'
def ctl(*args,required=True):
    return subprocess.run(['/bin/launchctl',*args],check=required,capture_output=not required)
if not program.is_file() and '--remove' not in sys.argv:raise SystemExit('Install Hermes View in ~/Applications first.')
if plist.exists() and plistlib.loads(plist.read_bytes()).get('ProgramArguments',[])[-1:]!=[str(program)]:raise SystemExit('A different job already uses this name.')
if ctl('print',gui+'/'+label,required=False).returncode==0:ctl('bootout',gui+'/'+label)
if '--remove' in sys.argv:
    if plist.exists():plist.unlink()
    print('Removed the Hermes View observer.')
else:
    plist.parent.mkdir(parents=True,exist_ok=True)
    config=dict(Label=label,ProgramArguments=['/usr/bin/python3','-I','-B','-u',str(program)],RunAtLoad=True,
                KeepAlive=True,LimitLoadToSessionType='Aqua',ProcessType='Background',ThrottleInterval=10,Umask=63)
    plist.write_bytes(plistlib.dumps(config));plist.chmod(0o600)
    ctl('bootstrap',gui,str(plist))
    print('Installed',label)
