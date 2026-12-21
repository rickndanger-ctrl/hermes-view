"""Universal live 3D geometry preview compiler for Godot 4 and Unreal Engine 5 projects."""
import ast, difflib, functools, tempfile, math, json, os, re, subprocess, hashlib, time
from pathlib import Path

class GeometryError(Exception):pass
def require(condition):
    if not condition:raise GeometryError()

def literal(n):
    require(type(n) in (float,int) and math.isfinite(n) and abs(n)<1000000000)
    return repr(n)

def geometry_expression(text, names=()):
    """Emit fresh expressions. No raw identifiers, strings or source lines pass through."""
    require(len(text)<3500)
    def emit(x):
        if isinstance(x,ast.Constant):
            if type(x.value)==str:
                require(re.fullmatch(r'[A-Za-z0-9_ -]{1,48}',x.value))
                return json.dumps(x.value)
            return literal(x.value)
        if isinstance(x,ast.Name):
            if x.id in ('true','false','PI','TAU'):return x.id
            require(x.id in names)
            return 'hv_'+x.id
        if isinstance(x,ast.List):
            require(len(x.elts)<=100)
            return '['+', '.join(map(emit,x.elts))+']'
        if isinstance(x,ast.Subscript):
            require(isinstance(x.slice,ast.Constant) and type(x.slice.value)==int)
            return emit(x.value)+'['+literal(x.slice.value)+']'
        if isinstance(x,ast.UnaryOp) and isinstance(x.op,ast.USub):return '(-'+emit(x.operand)+')'
        if isinstance(x,ast.BinOp):
            op={ast.Add:'+',ast.Sub:'-',ast.Mult:'*',ast.Div:'/',ast.Mod:'%'}.get(type(x.op))
            require(op is not None)
            return '('+emit(x.left)+' '+op+' '+emit(x.right)+')'
        if isinstance(x,ast.Compare) and len(x.ops)==1:
            op={ast.Lt:'<',ast.Gt:'>',ast.Eq:'==',ast.LtE:'<=',ast.GtE:'>='}.get(type(x.ops[0]))
            require(op is not None)
            return '('+emit(x.left)+op+emit(x.comparators[0])+')'
        if isinstance(x,ast.Call) and not x.keywords:
            f=x.func
            if isinstance(f,ast.Name) and f.id in ('Vector3','Color','_mat','_std','_emit','sin','cos','deg_to_rad','absf','minf','maxf'):name=f.id
            elif isinstance(f,ast.Attribute) and isinstance(f.value,ast.Name) and f.value.id=='rng' and f.attr in ('randf','randf_range','randi_range'):name='hv_rng.'+f.attr
            else:raise GeometryError()
            return name+'('+','.join(map(emit,x.args))+')'
        raise GeometryError()
    return emit(ast.parse(text.strip(),mode='eval').body)

GODOT_HEADER="""extends SceneTree
static var MAT = {}
static var parts = []
static var lights = []
static var marks = []
static var group = ""
static func _std(c,r,m):
    var mat = StandardMaterial3D.new()
    mat.albedo_color = c
    mat.roughness = r
    mat.metallic = m
    return mat
static func _emit(c,energy=1.6):
    var mat = _std(c,0.5,0.0)
    mat.emission_enabled = true
    mat.emission_energy_multiplier = energy
    return mat
static func _mat(key):
    return MAT[key]
static func vec(v):
    return [v.x,v.y,v.z]
static func record(shape,size,pos,mat,line,rot=Vector3.ZERO):
    if parts.size()>=2500: return
    var color = mat.albedo_color
    parts.append({"kind":shape,"size":vec(size),"pos":vec(pos),"rot":vec(rot),"color":[color.r,color.g,color.b],"glow":mat.emission_energy_multiplier if mat.emission_enabled else 0.0,"material":MAT.find_key(mat),"group":group,"line":line})
static func _box(line,size,pos,mat,_collision=true,_layer=1):
    var box = BoxMesh.new()
    box.size = size
    record("box",box.size,pos,mat,line)
static func _cyl(line,radius,height,pos,mat,_collision=true,rot_deg=Vector3.ZERO):
    var cyl = CylinderMesh.new()
    cyl.top_radius = radius
    cyl.bottom_radius = radius
    cyl.height = height
    var r = Vector3(deg_to_rad(rot_deg.x), deg_to_rad(rot_deg.y), deg_to_rad(rot_deg.z))
    record("cylinder",Vector3(radius,height,radius),pos,mat,line,r)
static func walk_mesh(node,base,line):
    if not node.visible:return
    var t = base * node.transform
    if node is MeshInstance3D:
        var m = node.mesh
        line = node.get_meta("source_line",line)
        if m is BoxMesh:
            record("box",m.size,t.origin,node.material_override,line,t.basis.get_euler())
        if m is SphereMesh:
            record("sphere",Vector3(m.radius,m.height,m.radius),t.origin,node.material_override,line,t.basis.get_euler())
        if m is CylinderMesh:
            record("cylinder",Vector3(m.bottom_radius,m.height,m.top_radius),t.origin,node.material_override,line,t.basis.get_euler())
    if node is OmniLight3D:
        var c = node.light_color
        lights.append({"pos":vec(t.origin),"color":[c.r,c.g,c.b],"power":node.light_energy,"radius":node.omni_range})
    for child in node.get_children():
        if child is Node3D:walk_mesh(child,t,line)
static func actor(n,pos,line):
    walk_mesh(n,Transform3D(Basis.IDENTITY,pos),line)
    n.free()
"""

def functions_of(data):
    blocks={};block=None
    for i,row in enumerate(data.splitlines(),1):
        s=row.split('#',1)[0].rstrip()
        if not s:continue
        if not s[0].isspace():
            f=re.match(r'(?:static )?func (\w+)\(',s)
            block=blocks.setdefault(f[1],[]) if f else None
        elif block is not None:
            clean=s.expandtabs(4)
            block.append((i,(len(clean)-len(clean.lstrip()))//4,clean.strip()))
    return blocks

def compile_section(rows,group):
    output=[];names=set();loop=0
    require(len(rows)<500)
    for line,depth,s in rows:
        require(1<=depth<=6)
        if depth<=loop:loop=0
        def expr(text):return geometry_expression(text,names)
        insert=''
        if s=='var rng := RandomNumberGenerator.new()':insert='var hv_rng = RandomNumberGenerator.new()'
        elif s.startswith('rng.seed = '):insert='hv_rng.seed = '+literal(int(s[11:]))
        elif s.startswith(('var ','const ')):
            m=re.fullmatch(r'(?:var|const) ([A-Za-z_]\w*)(?:\s*:\s*(?:Vector3|float|int|String|Color))?\s*(?::?=\s*(.+))?',s)
            require(m is not None)
            insert='var hv_'+m[1]+(' = '+expr(m[2]) if m[2] else '')
            names.add(m[1])
        elif s.startswith('for '):
            m=re.fullmatch(r'for ([A-Za-z_]\w*) in (.+):',s)
            require(m and not loop)
            loop=depth
            arg=m[2]
            if arg.isdigit():require(int(arg)<=256)
            elif re.fullmatch(r'range\(\d+\)',arg):
                arg=arg[6:-1];require(int(arg)<=256)
            else:require(arg.startswith('['))
            insert='for hv_'+m[1]+' in '+expr(arg)+':'
            names.add(m[1])
        elif s.startswith('match ') and s.endswith(':'):insert='match '+expr(s[6:-1])+':'
        elif s.startswith('if ') and s.endswith(':'):insert='if '+expr(s[3:-1])+':'
        elif re.fullmatch(r'(?:_|[0-9]{1,5}|else):',s):insert=s
        elif s.startswith(('_box(','_cyl(')):
            call=ast.parse(s,mode='eval').body
            require(isinstance(call,ast.Call) and isinstance(call.func,ast.Name) and call.func.id in ('_box','_cyl') and not call.keywords)
            require(isinstance(call.args[0],ast.Name) and call.args[0].id=='root')
            insert=call.func.id+'('+str(line)+','+','.join(expr(ast.unparse(a)) for a in call.args[1:])+')'
            if group=='Relay pads' and 'spec' in names and call.func.id=='_cyl':
                insert+='\n'+'    '*depth+'marks.append({"name":str(hv_spec[1]),"pos":vec(hv_spec[0])})'
        elif re.fullmatch(r'\w+\s*=.*',s):
            var,value=s.split('=',1);require(var.strip() in names)
            insert='hv_'+var.strip()+' = '+expr(value)
        else:raise GeometryError()
        output.append('    '*depth+insert)
    return output

def mesh_factory(rows,fn,root,notes,light=''):
    # Rebuild visible primitive hierarchies from assignments and add_child.
    # A group may contain unrelated physics or gameplay nodes. Ignore them.
    result=['static func '+fn+'():','    var hv_'+root+' = Node3D.new()']
    objects={root:'Node3D'}
    loop=0;loops=set();count=0
    for line,depth,s in rows:
        if depth<=loop:loop=0;loops=set()
        indent='    ' if not loop else '        '
        def add(text):result.append(indent+text)
        repeat=re.fullmatch(r'for (\w+) in (\[[-0-9., ]+\]):',s)
        if repeat:
            require(not loop)
            add('for hv_'+repeat[1]+' in '+geometry_expression(repeat[2])+':')
            add('    pass');loops.add(repeat[1]);loop=depth
            continue
        match=re.fullmatch(r'var (\w+)(?:\s*:\s*\w+)?\s*:?=\s*(\w+)\.new\(\)',s)
        if match:
            k,cls=match.groups()
            if k==root:continue
            if cls not in ('Node3D','MeshInstance3D','CylinderMesh','BoxMesh','SphereMesh','TorusMesh','PrismMesh','OmniLight3D'):continue
            add('var hv_'+k+' = '+cls+'.new()')
            objects[k]=cls;continue
        m=re.fullmatch(r'(\w+)\.add_child\((\w+)\)',s)
        if m and m[1] in objects and m[2] in objects:
            add('hv_'+m[1]+'.add_child(hv_'+m[2]+')');continue
        m=re.fullmatch(r'(\w+)\.([\w.]+)\s*=\s*(.+)',s)
        if not m or m[1] not in objects:continue
        who,attr,value=m.groups()
        if attr=='mesh':
            if value not in objects:notes.append('Unsupported mesh');continue
            add('hv_'+who+'.mesh = hv_'+value)
            add('hv_'+who+'.set_meta("source_line",'+str(line)+')')
            count+=1
        elif attr in ('position','rotation','rotation.x','rotation.y','rotation.z','rotation_degrees','radius','height','bottom_radius','top_radius','inner_radius','outer_radius','size','visible','material_override','light_color','omni_range','light_energy'):
            if value=='m' and attr=='material_override':
                value=next((v.split('=',1)[1] for _,_,v in rows if v.startswith('var m := WorldBuilder._mat(')),'')
            if attr=='light_color' and not value.startswith('Color('):continue
            if who=='tl' and attr=='omni_range' and light:add('hv_tl.light_color = '+light)
            try:expression=geometry_expression(value.replace('WorldBuilder._mat','_mat'),loops)
            except Exception:
                notes.append('Partially read '+fn.replace('hv_',''));continue
            add('hv_'+who+'.'+attr+' = '+expression)
    result.append('    return hv_'+root)
    return result

def add_objects(program,init,level,drone,partial,lift):
    light=next((geometry_expression(s.split('=',1)[1]) for _,_,s in functions_of(lift).get('_ready',[]) if s.startswith('tower_light.light_color = ')),'')
    blocks=functions_of(level);visuals=functions_of(drone)
    for group,func,root in [('Lift detail','_build_lift','lift'),('Relay detail','_build_relays','r')]:
        rows=blocks.get(func,[])
        if not rows:continue
        program+=mesh_factory(rows,'hv'+func,root,partial,light)
        placements=[]
        offset=next((geometry_expression(s.split('spec.pos + ',1)[1]) for _,_,s in rows if 'global_position = spec.pos + ' in s),'Vector3.ZERO')
        for line,_,s in rows:
            m=re.search(r'(?:"pos":\s*|lift.global_position = )(Vector3\([^)]+\))',s)
            if m:placements.append((line,geometry_expression(m[1])))
        for line,base in placements:
            init+=['    group = "'+group+'"','    actor(hv'+func+'(),'+base+' + '+offset+','+str(line)+')']
    for kind in ('scout','sentry'):
        rows=visuals.get('make_'+kind,[])
        if not rows:continue
        program+=mesh_factory(rows,'hv_'+kind,'root',partial)
        for line,_,s in blocks.get('_build_enemies',[]):
            m=re.search(r'"pos":\s*(Vector3\([^)]+\))' if kind=='scout' else r'_make_sentry\((Vector3\([^)]+\))',s)
            if m:
                init+=['    group = "'+kind.title()+'"','    actor(hv_'+kind+'(),'+geometry_expression(m[1])+','+str(line)+')']

def build_program(world,level,drone,lift=""):
    blocks=functions_of(world)
    program=[GODOT_HEADER];init=['func _init():']
    for line,depth,s in blocks.get('_ensure_materials',[]):
        match=re.fullmatch(r'MAT\["(\w+)"\]\s*=\s*(.+)',s)
        if match:init.append('    MAT['+json.dumps(match[1])+'] = '+geometry_expression(match[2]))
    calls=[re.fullmatch(r'(_build_\w+)\(root\)',s) for _,_,s in blocks.get('build',[])]
    names=[c[1] for c in calls if c]
    require(names and len(names)<48)
    for i,name in enumerate(names):
        if name=='_build_lighting':continue
        group=name[7:].replace('_',' ').capitalize()
        require(name in blocks)
        program+=['static func section_'+str(i)+'():','    group = '+json.dumps(group)]+compile_section(blocks[name],group)
        init+=['    section_'+str(i)+'()']
    lights=dict()
    for line,depth,s in blocks.get('_build_lighting',[]):
        if s.startswith('for pos in [') and s.endswith(':'):lights['list']=geometry_expression(s[11:-1])
        m=re.fullmatch(r'l\.(light_color|omni_range|light_energy) = (.+)',s)
        if m:lights[m[1]]=geometry_expression(m[2])
    if 'list' in lights:init+=['    for pt in '+lights['list']+':','        var c = '+lights.get('light_color','Color.WHITE'),'        lights.append({"pos":vec(pt),"color":[c.r,c.g,c.b],"power":'+lights.get('light_energy','1.0')+',"radius":'+lights.get('omni_range','10.0')+'})']
    partial=[]
    add_objects(program,init,level,drone,partial,lift)
    for line,_,s in functions_of(level).get('_player_node',[]):
        m=re.search(r'respawn_at\((Vector3\([^)]+\))',s)
        if m:init.append('    marks.append({"name":"Entry","pos":vec('+geometry_expression(m[1])+')})')
    init+=['    print("HV_SCENE",JSON.stringify({"parts":parts,"lights":lights,"marks":marks}))','    quit()']
    return '\n'.join(program+init)+'\n',partial

def run_compiler(program):
    godot=Path('/Applications/Godot.app/Contents/MacOS/Godot')
    if not godot.is_file():
        godot=Path.home()/'Library/Caches/local.neostudio.HermesView/Playtest-Godot.app/Contents/MacOS/Godot'
    require(godot.is_file())
    with tempfile.TemporaryDirectory(prefix='HV-Geometry-') as d:
        p=Path(d)
        (p/'project.godot').write_text('config_version=5\n[application]\nconfig/name="Hermes View Geometry"\nconfig/use_custom_user_dir=false\n')
        (p/'compile.gd').write_text(program)
        env={'HOME':d,'TMPDIR':d,'PATH':'/usr/bin:/bin','GODOT_SILENCE_ROOT_WARNING':'1'}
        result=subprocess.run([str(godot),'--headless','--disable-crash-handler','--path',d,'--script','compile.gd'],cwd=d,env=env,stdin=subprocess.DEVNULL,capture_output=True,text=True,timeout=9)
        payload=next((row[8:] for row in result.stdout.splitlines() if row.startswith('HV_SCENE')),None)
        if not payload or result.returncode or 'SCRIPT ERROR' in result.stderr:raise GeometryError(result.stderr[:550])
        scene=json.loads(payload)
        require(0<len(scene['parts'])<2500)
        return scene

UNIVERSAL_INSPECTOR_GD = r'''extends Node
var _frames := 0
func _process(_delta: float) -> void:
	_frames += 1
	if _frames < 3:
		return
	var parts := []
	var lights := []
	var marks := []
	_walk(get_tree().root, parts, lights, marks, "")
	print("HV_SCENE " + JSON.stringify({"parts": parts, "lights": lights, "marks": marks}))
	get_tree().quit()

func _vec(v: Vector3) -> Array:
	return [snappedf(v.x, 0.001), snappedf(v.y, 0.001), snappedf(v.z, 0.001)]

func _mat_info(mat: Material) -> Array:
	if mat is StandardMaterial3D:
		var c: Color = mat.albedo_color
		var glow: float = mat.emission_energy_multiplier if mat.emission_enabled else 0.0
		var mname := "metal" if mat.metallic >= 0.25 else ("glow" if glow > 0.0 else "matte")
		return [[snappedf(c.r, 0.001), snappedf(c.g, 0.001), snappedf(c.b, 0.001)], snappedf(glow, 0.01), mname]
	return [[0.55, 0.6, 0.68], 0.0, "default"]

func _group_for(node: Node, cur_group: String) -> String:
	var n := String(node.name)
	if n.begins_with("Relay"): return "Relay"
	if n == "Lift": return "Lift tower"
	if n.begins_with("Scout"): return "Scout"
	if n.begins_with("Sentry"): return "Sentry"
	if n == "Player": return "Player"
	if cur_group != "": return cur_group
	return n if n not in ["World", "GameRoot", "Level", "root", "Main"] else "World"

func _script_file(node: Node) -> String:
	var cur := node
	while cur != null:
		var sc = cur.get_script()
		if sc is Script and sc.resource_path != "":
			return sc.resource_path.get_file()
		cur = cur.get_parent()
	return "scene"

func _walk(node: Node, parts: Array, lights: Array, marks: Array, cur_group: String) -> void:
	if parts.size() >= 2400:
		return
	if node is Node3D and not node.visible:
		return
	var grp := _group_for(node, cur_group)
	if node is Node3D:
		var t: Transform3D = node.global_transform
		var pos := t.origin
		var sc := t.basis.get_scale()
		var rot := t.basis.orthonormalized().get_euler()
		var n := String(node.name)
		if n == "Player":
			marks.append({"name": "Entry", "pos": _vec(pos)})
		elif n == "Lift":
			marks.append({"name": "LIFT", "pos": _vec(pos + Vector3(0, 10.5, -2.0))})
		elif n.begins_with("Relay") and n.length() <= 12:
			marks.append({"name": n, "pos": _vec(pos + Vector3(0, 1.5, 0))})
		if node is MeshInstance3D and node.mesh != null:
			var m: Mesh = node.mesh
			var mat: Material = node.material_override
			if mat == null and m.get_surface_count() > 0:
				mat = m.surface_get_material(0)
			var mi := _mat_info(mat)
			var kind := "box"
			var sz := Vector3(1, 1, 1)
			if m is BoxMesh:
				kind = "box"
				sz = m.size * sc
			elif m is SphereMesh:
				kind = "sphere"
				sz = Vector3(m.radius * sc.x, m.height * sc.y, m.radius * sc.z)
			elif m is CylinderMesh:
				kind = "cylinder"
				sz = Vector3(m.bottom_radius * sc.x, m.height * sc.y, m.top_radius * sc.z)
			elif m is CapsuleMesh:
				kind = "capsule"
				sz = Vector3(m.radius * sc.x, m.height * sc.y, m.radius * sc.z)
			elif m is TorusMesh:
				kind = "torus"
				sz = Vector3(m.outer_radius * sc.x, m.inner_radius * sc.y, m.outer_radius * sc.z)
			elif m is PrismMesh:
				kind = "prism"
				sz = m.size * sc
			elif m is PlaneMesh or m is QuadMesh:
				kind = "box"
				var s2: Vector2 = m.size
				sz = Vector3(s2.x * sc.x, 0.05, s2.y * sc.z)
			else:
				var aabb: AABB = m.get_aabb()
				sz = Vector3(maxf(aabb.size.x * sc.x, 0.05), maxf(aabb.size.y * sc.y, 0.05), maxf(aabb.size.z * sc.z, 0.05))
			if cur_group != "Player":
				var out_grp := grp
				if out_grp == "World" and (absf(pos.x) > 30.0 or absf(pos.z) > 30.0):
					out_grp = "Skyline"
				parts.append({
					"kind": kind,
					"size": _vec(sz),
					"pos": _vec(pos),
					"rot": _vec(rot),
					"color": mi[0],
					"glow": mi[1],
					"material": mi[2],
					"group": out_grp,
					"file": _script_file(node),
					"line": 1,
					"code": "%s (%s) at (%.1f, %.1f, %.1f)" % [n, m.get_class(), pos.x, pos.y, pos.z]
				})
		elif node is CSGBox3D:
			var mi := _mat_info(node.material)
			parts.append({"kind":"box","size":_vec(node.size * sc),"pos":_vec(pos),"rot":_vec(rot),"color":mi[0],"glow":mi[1],"material":mi[2],"group":grp,"file":_script_file(node),"line":1,"code":"%s (CSGBox3D)" % n})
		elif node is CSGSphere3D:
			var mi := _mat_info(node.material)
			parts.append({"kind":"sphere","size":_vec(Vector3(node.radius*sc.x, node.radius*2.0*sc.y, node.radius*sc.z)),"pos":_vec(pos),"rot":_vec(rot),"color":mi[0],"glow":mi[1],"material":mi[2],"group":grp,"file":_script_file(node),"line":1,"code":"%s (CSGSphere3D)" % n})
		elif node is CSGCylinder3D:
			var mi := _mat_info(node.material)
			parts.append({"kind":"cylinder","size":_vec(Vector3(node.radius*sc.x, node.height*sc.y, node.radius*sc.z)),"pos":_vec(pos),"rot":_vec(rot),"color":mi[0],"glow":mi[1],"material":mi[2],"group":grp,"file":_script_file(node),"line":1,"code":"%s (CSGCylinder3D)" % n})
		elif node is OmniLight3D and lights.size() < 24:
			var lc: Color = node.light_color
			lights.append({
				"pos": _vec(pos),
				"color": [snappedf(lc.r, 0.001), snappedf(lc.g, 0.001), snappedf(lc.b, 0.001)],
				"power": snappedf(node.light_energy, 0.01),
				"radius": snappedf(node.omni_range, 0.01)
			})
	for child in node.get_children():
		_walk(child, parts, lights, marks, grp)
'''

def _find_godot():
    godot=Path('/Applications/Godot.app/Contents/MacOS/Godot')
    if not godot.is_file():
        godot=Path.home()/'Library/Caches/local.neostudio.HermesView/Playtest-Godot.app/Contents/MacOS/Godot'
    return godot if godot.is_file() else None

def run_universal_godot(base):
    import shutil
    godot=_find_godot()
    require(godot is not None and (base/'project.godot').is_file())
    with tempfile.TemporaryDirectory(prefix='HV-Live-') as d:
        dst=Path(d)/'game'
        shutil.copytree(base,dst,ignore=shutil.ignore_patterns('builds','.git','exported','node_modules'))
        (dst/'_hv_inspector.gd').write_text(UNIVERSAL_INSPECTOR_GD)
        pg=(dst/'project.godot').read_text(errors='replace')
        if '[autoload]' in pg:
            pg=pg.replace('[autoload]','[autoload]\n_HVInspector="*res://_hv_inspector.gd"',1)
        else:
            pg+='\n[autoload]\n_HVInspector="*res://_hv_inspector.gd"\n'
        (dst/'project.godot').write_text(pg)
        env={'HOME':d,'TMPDIR':d,'PATH':'/usr/bin:/bin','GODOT_SILENCE_ROOT_WARNING':'1'}
        result=subprocess.run([str(godot),'--headless','--disable-crash-handler','--path',str(dst),'--quit-after','10'],cwd=d,env=env,stdin=subprocess.DEVNULL,capture_output=True,text=True,timeout=12)
        payload=next((row[9:] for row in result.stdout.splitlines() if row.startswith('HV_SCENE ')),None)
        if not payload:raise GeometryError(result.stderr[:400])
        scene=json.loads(payload)
        require(0<len(scene.get('parts',[]))<2500)
        return scene

def parse_tscn_fallback(base):
    parts=[]; lights=[]; marks=[]
    for tscn in sorted(base.rglob('*.tscn'))[:24]:
        if not safe(tscn.relative_to(base)) or tscn.stat().st_size>512000: continue
        txt=tscn.read_text(errors='replace')
        submeshes={}
        cur_id=None; cur_type=None; cur_props={}
        def flush_sub():
            if cur_id and cur_type:
                submeshes[cur_id]=(cur_type,dict(cur_props))
        for raw in txt.splitlines():
            s=raw.strip()
            m=re.match(r'^\[sub_resource\s+type="(\w+)"[^\]]*id="([^"]+)"',s)
            if m:
                flush_sub(); cur_type,cur_id=m[1],m[2]; cur_props={}; continue
            if s.startswith('['):
                flush_sub(); cur_id=None; cur_type=None; cur_props={}; continue
            if cur_id and '=' in s:
                k,v=s.split('=',1); cur_props[k.strip()]=v.strip()
        flush_sub()
        cur_node=None; cur_ntype=None; nprops={}
        def flush_node():
            if not cur_node or not cur_ntype: return
            pos=[0.0,0.0,0.0]
            tm=re.search(r'Transform3D\(([^)]+)\)',nprops.get('transform',''))
            if tm:
                nums=[float(x) for x in re.findall(r'-?\d+(?:\.\d+)?',tm[1])]
                if len(nums)>=12: pos=[nums[9],nums[10],nums[11]]
            if cur_ntype=='CSGBox3D':
                sm=re.findall(r'-?\d+(?:\.\d+)?',nprops.get('size','1,1,1'))
                sz=[float(x) for x in sm[:3]] if len(sm)>=3 else [1.0,1.0,1.0]
                parts.append(dict(kind='box',size=sz,pos=pos,rot=[0.0,0.0,0.0],color=[0.55,0.62,0.72],glow=0.0,material='matte',group=cur_node,file=tscn.name,line=1,code=cur_node+' (CSGBox3D)'))
            elif cur_ntype=='MeshInstance3D':
                sm=re.search(r'SubResource\("([^"]+)"\)',nprops.get('mesh',''))
                if sm and sm[1] in submeshes:
                    st,sp=submeshes[sm[1]]
                    kind='box'; sz=[1.0,1.0,1.0]
                    if st=='BoxMesh':
                        nums=[float(x) for x in re.findall(r'-?\d+(?:\.\d+)?',sp.get('size','1,1,1'))]
                        if len(nums)>=3: sz=nums[:3]
                    elif st=='SphereMesh':
                        kind='sphere'; r=float(sp.get('radius','0.5')); h=float(sp.get('height',str(r*2))); sz=[r,h,r]
                    elif st=='CylinderMesh':
                        kind='cylinder'; br=float(sp.get('bottom_radius','0.5')); tr=float(sp.get('top_radius','0.5')); h=float(sp.get('height','2.0')); sz=[br,h,tr]
                    parts.append(dict(kind=kind,size=sz,pos=pos,rot=[0.0,0.0,0.0],color=[0.55,0.62,0.72],glow=0.0,material='matte',group=cur_node,file=tscn.name,line=1,code=cur_node+' ('+st+')'))
        for raw in txt.splitlines():
            s=raw.strip()
            m=re.match(r'^\[node\s+name="([^"]+)"(?:\s+type="(\w+)")?',s)
            if m:
                flush_node(); cur_node,cur_ntype=m[1],m[2]; nprops={}; continue
            if s.startswith('['):
                flush_node(); cur_node=None; cur_ntype=None; nprops={}; continue
            if cur_node and '=' in s:
                k,v=s.split('=',1); nprops[k.strip()]=v.strip()
        flush_node()
    require(len(parts)>0)
    return {'parts':parts[:2400],'lights':lights,'marks':marks}

_world_cache={}
_code_cache={}
def update_world(root,game,req,out):
    if not root:return
    base=game.parent if game else (root/'game' if (root/'game/project.godot').is_file() else root)
    if not base.is_dir() or base.resolve()!=base:return
    def stamp(p):
        return (str(p),sig(p)) if p.resolve()==p and p.is_file() else (str(p),'-')
    def read(p):
        require(p.resolve()==p and p.is_file() and p.stat().st_size<480000)
        return p.read_text(errors='replace')
    try:
        candidates=[]
        for q in walk(base,depth=5,limit=800):
            if q.is_file() and ext(q) in ('gd','tscn','tres','godot'):
                candidates.append(q)
                if len(candidates)>=160:break
        if not candidates:return
        # Track latest changed script/scene hunk for the live code bar
        key=str(base)
        if _code_cache.get('base')!=key:
            _code_cache.clear();_code_cache.update(base=key,rows={})
        rows=_code_cache['rows']
        code_files=[p for p in candidates if ext(p) in ('gd','tscn') and p.stat().st_size<480000]
        if code_files:
            newest=max(code_files,key=lambda p:p.stat().st_mtime_ns)
            for p in code_files:
                st=stamp(p)
                if rows.get(p,(None,))[0]==st:continue
                before=rows.get(p,(None,[]))[1]
                lines=read(p).splitlines()
                rows[p]=(st,lines)
                if p!=newest:continue
                start=0
                while start<min(len(lines),len(before)) and lines[start]==before[start]:start+=1
                if not before or start==len(lines):start=next((i for i,s in enumerate(lines) if s.strip().startswith(('func ','static func ','[node '))),0)
                _code_cache['edit']=dict(path=str(p.relative_to(base)),line=start+1,code='\n'.join(lines[start:start+6])[:900],time=p.stat().st_mtime,token=st[1])
            out['edit']=_code_cache.get('edit')
        signature=tuple(stamp(p) for p in sorted(candidates))
        version=hashlib.sha256(repr(signature).encode()).hexdigest()[:20]
        if req.get('geometry')==version:
            out['worldState']='current';return
        if _world_cache.get('version')!=version:
            if _world_cache.get('failed')==version and time.monotonic()-_world_cache.get('at',0)<10:
                out['worldState']='pending';return
            _world_cache.update(failed=version,at=time.monotonic())
            scene=None; notes=[]
            # Tier 1: Universal live Godot SceneTree extractor (works for ANY Godot 4 project!)
            if (base/'project.godot').is_file():
                try:
                    scene=run_universal_godot(base)
                except Exception:
                    scene=None
            # Tier 2a: Bounded procedural fallback for mid-build Godot world scripts
            if scene is None:
                scripts=base/'scripts' if (base/'scripts').is_dir() else base
                files=[scripts/n for n in ('world_builder.gd','level.gd','drone_visuals.gd','lift.gd')]
                if files[0].is_file():
                    try:
                        data=[read(p) if p.exists() else '' for p in files]
                        program,notes=build_program(*data)
                        scene=run_compiler(program)
                        for obj in scene['parts']:
                            ix=2 if obj['group'] in ('Scout','Sentry') else (1 if obj['group'] in ('Relay detail','Lift detail') else 0)
                            lines=data[ix].splitlines()
                            obj['file']=files[ix].name
                            obj['code']=lines[obj['line']-1].strip()[:480]
                        notes.append('Mid-build AST preview')
                    except Exception:
                        scene=None
            # Tier 2b: Generic static .tscn parser fallback
            if scene is None:
                try:
                    scene=parse_tscn_fallback(base)
                    notes.append('Static scene preview')
                except Exception:
                    scene=None
            require(scene is not None and len(scene.get('parts',[]))>0)
            for obj in scene['parts']:
                obj.setdefault('file','scene'); obj.setdefault('line',1); obj.setdefault('code',obj.get('group','Mesh'))
                obj.setdefault('material','matte'); obj.setdefault('group','World'); obj.setdefault('glow',0.0)
                for field in ('pos','rot','size','color'):
                    require(len(obj[field])==3 and all(math.isfinite(x) and abs(x)<5000 for x in obj[field]))
            scene.update(version=version,time=max(p.stat().st_mtime for p in candidates if p.exists()),notes=notes)
            _world_cache.clear();_world_cache.update(version=version,scene=scene)
        out['world']=_world_cache['scene']
        out['worldState']='current'
    except Exception:
        out['worldState']='pending'


# --- Unreal Python World Preview Compiler ---
_UNREAL_HARNESS = """
import json, math, os, sys, traceback, types

_parts = []
_lights = []
_marks = []
_materials = {}
_script_path = os.path.abspath(sys.argv[1])
_script_name = os.path.basename(_script_path)
_script_lines = open(_script_path, errors="replace").read().splitlines()

def _caller_line():
    for fr in reversed(traceback.extract_stack()):
        if os.path.abspath(fr.filename) == _script_path:
            ln = fr.lineno
            code = _script_lines[ln - 1].strip()[:480] if 1 <= ln <= len(_script_lines) else ""
            return ln, code
    return 1, ""

class _Vec:
    def __init__(self, x=0.0, y=0.0, z=0.0):
        self.x, self.y, self.z = float(x), float(y), float(z)
    def __iter__(self):
        yield self.x; yield self.y; yield self.z

class _Rot:
    def __init__(self, roll=0.0, pitch=0.0, yaw=0.0):
        self.roll, self.pitch, self.yaw = float(roll), float(pitch), float(yaw)

class _Color:
    def __init__(self, r=1.0, g=1.0, b=1.0, a=1.0):
        vals = [float(r), float(g), float(b)]
        if max(vals) > 1.5:
            vals = [v / 255.0 for v in vals]
        self.r, self.g, self.b = [max(0.0, min(1.0, v)) for v in vals]
        self.a = float(a)

class _MatExpr:
    def __init__(self, mat, cls):
        self._mat = mat
        self._cls = cls
        self.props = {}
    def set_editor_property(self, k, v):
        self.props[k] = v
    def get_editor_property(self, k):
        return self.props.get(k)

class _Material:
    def __init__(self, name="matte"):
        self.name = name
        self.color = [0.58, 0.62, 0.68]
        self.rough = 0.8
        self.metallic = 0.1
        self.glow = 0.0

class _Comp:
    def __init__(self, actor):
        self._actor = actor
        self.props = {}
    def set_static_mesh(self, mesh):
        self._actor._mesh = str(mesh or "")
    def set_material(self, idx, mat):
        if isinstance(mat, _Material):
            self._actor._mat = mat
    def set_editor_property(self, k, v):
        self.props[k] = v
    def get_editor_property(self, k):
        return self.props.get(k)

class _Actor:
    def __init__(self, cls_name, loc, rot):
        self._cls = cls_name
        self._label = cls_name
        self._loc = [loc.x, loc.y, loc.z] if isinstance(loc, _Vec) else [0.0, 0.0, 0.0]
        self._scale = [1.0, 1.0, 1.0]
        self._rot = [rot.roll, rot.pitch, rot.yaw] if isinstance(rot, _Rot) else [0.0, 0.0, 0.0]
        self._mesh = ""
        self._mat = None
        self._line, self._code = _caller_line()
        self.static_mesh_component = _Comp(self)
        self.light_component = _Comp(self)
        self._comps = [self.static_mesh_component, self.light_component]
    def set_actor_label(self, label):
        self._label = str(label)
    def set_actor_location(self, loc, *a, **kw):
        if isinstance(loc, _Vec):
            self._loc = [loc.x, loc.y, loc.z]
    def set_actor_scale3d(self, sc):
        if isinstance(sc, _Vec):
            self._scale = [sc.x, sc.y, sc.z]
    def set_actor_rotation(self, rot, *a, **kw):
        if isinstance(rot, _Rot):
            self._rot = [rot.roll, rot.pitch, rot.yaw]
    def get_components_by_class(self, cls):
        return self._comps
    def set_editor_property(self, k, v):
        pass

_actors = []

class _DummyMeta(type):
    def __getattr__(cls, name):
        return name

class _DummyClass(metaclass=_DummyMeta):
    def __init__(self, *a, **kw): pass
    def __getattr__(self, name):
        return lambda *a, **kw: None

def _spawn(cls, loc=None, rot=None):
    cname = cls if isinstance(cls, str) else getattr(cls, "__name__", str(cls))
    a = _Actor(cname, loc or _Vec(), rot or _Rot())
    _actors.append(a)
    return a

class _AssetTools:
    def create_asset(self, name, pkg, cls, factory=None):
        cname = cls if isinstance(cls, str) else getattr(cls, "__name__", str(cls))
        if "Material" in cname:
            m = _Material(str(name))
            _materials[f"{pkg}/{name}"] = m
            return m
        return _DummyClass()

class _MaterialEditingLibrary:
    @staticmethod
    def create_material_expression(mat, cls, x=0, y=0):
        return _MatExpr(mat, cls)
    @staticmethod
    def connect_material_property(expr, out_name, prop):
        if not isinstance(expr, _MatExpr) or not isinstance(expr._mat, _Material):
            return
        val = expr.props.get("default_value")
        p = str(prop)
        if "BASE_COLOR" in p and isinstance(val, _Color):
            expr._mat.color = [val.r, val.g, val.b]
        elif "EMISSIVE" in p and isinstance(val, _Color):
            mx = max(val.r, val.g, val.b)
            if mx > 0.01:
                expr._mat.glow = min(2.4, max(0.4, mx * 1.4))
                if expr._mat.color == [0.58, 0.62, 0.68]:
                    expr._mat.color = [val.r, val.g, val.b]
        elif "METALLIC" in p and isinstance(val, (int, float)):
            expr._mat.metallic = float(val)
        elif "ROUGHNESS" in p and isinstance(val, (int, float)):
            expr._mat.rough = float(val)
    @staticmethod
    def recompile_material(mat): pass

class _EditorAssetLibrary:
    @staticmethod
    def save_asset(*a, **kw): return True
    @staticmethod
    def does_asset_exist(*a, **kw): return False
    @staticmethod
    def delete_directory(*a, **kw): return True
    @staticmethod
    def make_directory(*a, **kw): return True
    @staticmethod
    def load_asset(path): return _materials.get(path, path)

class _EditorLevelLibrary:
    @staticmethod
    def spawn_actor_from_class(cls, loc=None, rot=None):
        return _spawn(cls, loc, rot)
    @staticmethod
    def get_editor_world(): return _DummyClass()
    @staticmethod
    def new_level(*a, **kw): return True
    @staticmethod
    def save_current_level(*a, **kw): return True

class _EditorActorSubsystem:
    def spawn_actor_from_class(self, cls, loc=None, rot=None):
        return _spawn(cls, loc, rot)

class _UnrealMod(types.ModuleType):
    Vector = _Vec
    Rotator = _Rot
    LinearColor = _Color
    Color = _Color
    Material = "Material"
    StaticMeshActor = "StaticMeshActor"
    PointLight = "PointLight"
    SpotLight = "SpotLight"
    DirectionalLight = "DirectionalLight"
    SkyLight = "SkyLight"
    SkyAtmosphere = "SkyAtmosphere"
    ExponentialHeightFog = "ExponentialHeightFog"
    PlayerStart = "PlayerStart"
    EditorLevelLibrary = _EditorLevelLibrary
    EditorAssetLibrary = _EditorAssetLibrary
    MaterialEditingLibrary = _MaterialEditingLibrary
    EditorActorSubsystem = _EditorActorSubsystem
    class AssetToolsHelpers:
        @staticmethod
        def get_asset_tools(): return _AssetTools()
    class MaterialProperty:
        MP_BASE_COLOR = "MP_BASE_COLOR"
        MP_ROUGHNESS = "MP_ROUGHNESS"
        MP_METALLIC = "MP_METALLIC"
        MP_EMISSIVE_COLOR = "MP_EMISSIVE_COLOR"
    class EditorLoadingAndSavingUtils:
        @staticmethod
        def new_blank_map(*a, **kw): return _DummyClass()
        @staticmethod
        def save_map(*a, **kw): return True
    @staticmethod
    def log(*a, **kw): pass
    @staticmethod
    def log_warning(*a, **kw): pass
    @staticmethod
    def log_error(*a, **kw): pass
    @staticmethod
    def load_asset(path): return _materials.get(path, path)
    @staticmethod
    def get_editor_subsystem(cls):
        if cls is _EditorActorSubsystem or "Actor" in str(cls):
            return _EditorActorSubsystem()
        return _DummyClass()
    def __getattr__(self, name):
        return _DummyClass

sys.modules["unreal"] = _UnrealMod("unreal")

ns = {"__name__": "__main__", "__file__": _script_path}
with open(_script_path, "r", errors="replace") as fh:
    code = compile(fh.read(), _script_path, "exec")
exec(code, ns)

# Convert UE Z-up (x, y, z) -> SceneKit Y-up (x, z, -y)
def to_scn_pos(p):
    return [p[0], p[2], -p[1]]

for a in _actors:
    if a._cls == "StaticMeshActor":
        mpath = a._mesh.lower()
        sx, sy, sz = [abs(float(v)) for v in a._scale]
        if "plane" in mpath:
            kind = "box"
            size = [max(0.05, sx), max(0.08, sz * 0.08), max(0.05, sy)]
        elif "sphere" in mpath:
            kind = "sphere"
            rad = max(0.05, max(sx, sy) * 0.5)
            size = [rad, max(0.05, sz), rad]
        elif "cylinder" in mpath:
            kind = "cylinder"
            rad = max(0.05, max(sx, sy) * 0.5)
            size = [rad, max(0.05, sz), rad]
        elif "cone" in mpath:
            kind = "prism"
            size = [max(0.05, sx), max(0.05, sz), max(0.05, sy)]
        else:
            kind = "box"
            size = [max(0.05, sx), max(0.05, sz), max(0.05, sy)]
        mat = a._mat if isinstance(a._mat, _Material) else _Material("matte")
        mat_type = "metal" if mat.metallic >= 0.45 else mat.name
        r_roll, r_pitch, r_yaw = a._rot
        rot = [math.radians(r_pitch), math.radians(-r_yaw), math.radians(r_roll)]
        grp = a._label.split("_")[0] if "_" in a._label else a._label
        _parts.append(dict(
            kind=kind,
            size=size,
            pos=to_scn_pos(a._loc),
            rot=rot,
            color=mat.color,
            glow=mat.glow,
            material=mat_type,
            group=grp or "World",
            file=_script_name,
            line=a._line,
            code=a._code or a._label,
        ))
        if a._label.startswith(("OBJ", "Helipad", "Watchtower_Cab", "AmmoDump")):
            _marks.append(dict(name=a._label[:24], pos=to_scn_pos([a._loc[0], a._loc[1], a._loc[2] + sz * 0.6])))
    elif a._cls in ("PointLight", "SpotLight"):
        lp = a.light_component.props
        lc = lp.get("light_color")
        col = [lc.r, lc.g, lc.b] if isinstance(lc, _Color) else [1.0, 0.85, 0.65]
        intensity = float(lp.get("intensity", 2000.0))
        rad = float(lp.get("attenuation_radius", 25.0))
        _lights.append(dict(pos=to_scn_pos(a._loc), color=col, power=min(2.2, max(0.3, intensity / 3500.0)), radius=rad))
    elif a._cls == "PlayerStart":
        _marks.append(dict(name="Entry", pos=to_scn_pos(a._loc)))

# Normalize large UE maps to fit SceneKit frustum (~90 units max span)
if _parts:
    xs = [p["pos"][0] for p in _parts]
    ys = [p["pos"][1] for p in _parts]
    zs = [p["pos"][2] for p in _parts]
    span = max(max(xs) - min(xs), max(ys) - min(ys), max(zs) - min(zs), 1.0)
    max_dim = max(max(p["size"]) for p in _parts)
    ref_span = max(span, max_dim * 0.85)
    if ref_span > 95.0:
        sf = 95.0 / ref_span
        for p in _parts:
            p["pos"] = [round(v * sf, 4) for v in p["pos"]]
            p["size"] = [round(max(0.04, v * sf), 4) for v in p["size"]]
        for l in _lights:
            l["pos"] = [round(v * sf, 4) for v in l["pos"]]
            l["radius"] = round(max(2.0, l["radius"] * sf), 4)
        for m in _marks:
            m["pos"] = [round(v * sf, 4) for v in m["pos"]]

print(json.dumps({"parts": _parts[:2400], "lights": _lights[:24], "marks": _marks[:24]}))
"""

_unreal_world_cache = {}
def update_unreal_world(root, uproj, req, out):
    if not root or not root.is_dir() or root.resolve() != root:
        return
    try:
        py_files = []
        for q in walk(root, depth=4, limit=600):
            if q.is_file() and ext(q) == 'py' and q.stat().st_size < 360000:
                try:
                    txt = q.read_text(errors='replace')
                except OSError:
                    continue
                if 'import unreal' in txt and ('spawn_actor' in txt or 'StaticMeshActor' in txt):
                    py_files.append(q)
        if not py_files:
            return
        py_files.sort(key=lambda p: p.stat().st_mtime, reverse=True)
        signature = tuple((str(p), sig(p)) for p in py_files)
        version = 'ue-' + hashlib.sha256(repr(signature).encode()).hexdigest()[:18]
        if req.get('geometry') == version:
            out['worldState'] = 'current'
            return
        if _unreal_world_cache.get('version') != version:
            if _unreal_world_cache.get('failed') == version and time.monotonic() - _unreal_world_cache.get('at', 0) < 10:
                out['worldState'] = 'pending'
                return
            _unreal_world_cache.update(failed=version, at=time.monotonic())
            scene = None
            target_py = py_files[0]
            with tempfile.NamedTemporaryFile('w', suffix='.py', delete=False) as tf:
                tf.write(_UNREAL_HARNESS)
                harness = tf.name
            try:
                proc = subprocess.run(
                    ['/usr/bin/python3', '-I', '-B', harness, str(target_py)],
                    capture_output=True, text=True, timeout=5
                )
                if proc.returncode == 0 and proc.stdout.strip():
                    scene = json.loads(proc.stdout.strip().splitlines()[-1])
            finally:
                try: os.unlink(harness)
                except OSError: pass
            require(scene is not None and len(scene.get('parts', [])) > 0)
            for obj in scene['parts']:
                obj.setdefault('file', target_py.name)
                obj.setdefault('line', 1)
                obj.setdefault('code', obj.get('group', 'Actor'))
                obj.setdefault('material', 'matte')
                obj.setdefault('group', 'World')
                obj.setdefault('glow', 0.0)
                for field in ('pos', 'rot', 'size', 'color'):
                    require(len(obj[field]) == 3 and all(math.isfinite(x) and abs(x) < 5000 for x in obj[field]))
            scene.update(
                version=version,
                time=max(p.stat().st_mtime for p in py_files),
                notes=[f'Unreal Python preview ({target_py.name})']
            )
            _unreal_world_cache.clear()
            _unreal_world_cache.update(version=version, scene=scene)
        out['world'] = _unreal_world_cache['scene']
        out['worldState'] = 'current'
    except Exception:
        out['worldState'] = 'pending'


_UE_SNAP_INTERVAL = 45 * 60  # default 45 minutes between automatic UE Metal renders per project
def maybe_trigger_unreal_snap(root, uproj):
    """Spawn detached ue_snap.py at most once per cooldown when an Unreal project changes."""
    if not root or not uproj or not root.is_dir():
        return
    try:
        cfg_file = Path.home() / 'Library/Application Support/Hermes View/config.json'
        try:
            cfg = json.loads(cfg_file.read_text()) if cfg_file.exists() else {}
        except (OSError, ValueError):
            cfg = {}
        if isinstance(cfg, dict) and cfg.get('ueSnapEnabled') is False:
            return
        cooldown = max(60, int(cfg.get('ueSnapCooldownMinutes', 45)) * 60) if isinstance(cfg, dict) else _UE_SNAP_INTERVAL
        snap_script = Path(__file__).resolve().parent / 'ue_snap.py'
        if not snap_script.is_file():
            snap_script = Path.home() / 'Applications/Hermes View.app/Contents/Resources/ue_snap.py'
        if not snap_script.is_file():
            return
        # Fingerprint maps, assets, builder scripts, and compiled Mac binaries
        watched = []
        for sub in (root / 'Content', root / 'Scripts', root / 'Binaries/Mac'):
            if sub.is_dir():
                for p in sub.rglob('*'):
                    if p.is_file() and not p.is_symlink() and ext(p) in ('umap', 'uasset', 'py', 'dylib'):
                        watched.append((str(p), sig(p)))
                        if len(watched) >= 200:
                            break
        if not watched:
            return
        ue_sig = hashlib.sha256(repr(sorted(watched)).encode()).hexdigest()[:20]
        state_file = Path.home() / 'Library/Application Support/Hermes View/ue-snap-state.json'
        try:
            state = json.loads(state_file.read_text()) if state_file.exists() else {}
        except (OSError, ValueError):
            state = {}
        entry = state.get(str(root), {})
        now = time.time()
        prev_run = float(entry.get('last_run') or 0)
        prev_sig = str(entry.get('signature') or '')
        if prev_sig == ue_sig:
            return
        if prev_run and (now - prev_run) < cooldown:
            return
        # Stamp immediately so rapid polls never double-spawn
        entry.update(last_run=now, signature=ue_sig)
        state[str(root)] = entry
        state_file.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
        tmp = state_file.with_suffix('.new')
        tmp.write_text(json.dumps(state, indent=2))
        tmp.replace(state_file)
        subprocess.Popen(
            ['/usr/bin/python3', '-I', '-B', str(snap_script), str(root), str(uproj), ue_sig],
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            start_new_session=True,
        )
    except Exception:
        pass
