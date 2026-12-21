"""Drive the reviewed desktop fidget's real physics and drawing methods off-screen."""
import base64, math, json, sys, types, random, time

data=base64.b64decode(sys.stdin.buffer.readline())
variant,body=reviewed(data)
if not body:raise SystemExit('Unreviewed drawing methods')
env={'math':math,'time':time,'random':random}
exec(compile(body,'desktop_fidget.py','exec'),env)
class Canvas:
    def __init__(self): self.commands=[]
    def delete(self,*a):self.commands.clear()
    def after(self,*a):pass
    def bind(self,*a):pass
    def add(self,kind,points,kw):
        self.commands.append([kind,points,kw.get('fill',''),kw.get('outline',''),kw.get('width',1),bool(kw.get('dash'))])
    def create_line(self,*p,**kw):self.add('line',p,kw)
    def create_polygon(self,p,**kw):self.add('poly',p,kw)
    def create_oval(self,*p,**kw):self.add('oval',p,kw)
c=Canvas()
toy=env['FidgetToy'](c,600,360) if variant=='desktop' else env['SimpleFidgetToy'](c)
for line in sys.stdin.buffer:
    for op,x,y in json.loads(line):
        if variant=='simple':
            if op=='down': toy.on_click(types.SimpleNamespace(x=x,y=y))
            continue
        fn={'down':toy.on_mouse_down,'drag':toy.on_mouse_drag,'up':toy.on_mouse_up}[op]
        fn(types.SimpleNamespace(x=x,y=y))
    toy.update()
    toy.draw()
    print(json.dumps(c.commands,separators=(',',':')),flush=True)
