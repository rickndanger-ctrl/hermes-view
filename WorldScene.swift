import AppKit
import SwiftUI
import SceneKit
import simd

private typealias V=SIMD3<Double>
private func vec(_ a:[Double])->V { V(a[0],a[1],a[2]) }
private func point(_ v:V)->SCNVector3 { SCNVector3(v.x,v.y,v.z) }
private func tint(_ x:[Double],_ gain:Double=1)->NSColor {
    NSColor(srgbRed:min(1,max(0,x[0]*gain)),green:min(1,max(0,x[1]*gain)),blue:min(1,max(0,x[2]*gain)),alpha:1)
}

struct MapViewport:NSViewRepresentable {
    let frame:WorldFrame
    let camera:String
    let reset:Int
    let count:Int
    let chosen:Int?
    let wire,labels:Bool
    let changed:Set<String>
    let choose:(Int?)->Void
    func makeNSView(context:Context)->WorldStage {WorldStage(frame:.zero)}
    func updateNSView(_ v:WorldStage,context:Context){v.apply(self)}
}

final class MapPins:NSView {
    var pins:[(NSPoint,String)]=[]
    override func hitTest(_ point:NSPoint)->NSView? {nil}
    override func draw(_ dirtyRect:NSRect){
        for (p,name) in pins {
            let amber=name=="LIFT"
            let ink=NSColor(hex:amber ? 0xFFB354:0x8FE8F7)
            let a:NSAttributedString=NSAttributedString(string:name,attributes:[.font:NSFont.monospacedSystemFont(ofSize:10,weight:.bold),.foregroundColor:ink])
            let size=a.size()
            let r=NSRect(x:p.x-(size.width+11)/2,y:p.y+12,width:size.width+11,height:17)
            guard bounds.insetBy(dx:4,dy:4).contains(r) else{continue}
            let line=NSBezierPath();line.move(to:p);line.line(to:CGPoint(x:p.x,y:r.minY))
            ink.withAlphaComponent(0.9).setStroke();line.lineWidth=1;line.stroke()
            ink.setFill();NSBezierPath(ovalIn:NSRect(x:p.x-2,y:p.y-2,width:4,height:4)).fill()
            NSColor(hex:0x101925).withAlphaComponent(0.92).setFill()
            let path=NSBezierPath(roundedRect:r,xRadius:4,yRadius:4);path.fill()
            ink.withAlphaComponent(0.6).setStroke();path.stroke()
            a.draw(at:NSPoint(x:r.midX-size.width/2,y:r.midY-size.height/2))
        }
    }
}

final class WorldStage:NSView {
    private let viewport=SCNView(frame:.zero)
    private let pins=MapPins()
    private let stage=SCNScene(),camera=SCNNode(),geometry=SCNNode()
    private var objects=[SCNNode](),lighting=[SCNNode]()
    private var selected:Int?,visible=0,version="",resetID = -1
    private var yaw=0.0,elevation=0.0,radius=1.0,center=V.zero
    private var preset="",labels=true,wire=false,drag=0.0
    private var model:WorldFrame?
    private var pick:((Int?)->Void)?
    private var lastSize=NSSize.zero
    override var mouseDownCanMoveWindow:Bool {false}
    override func hitTest(_ point:NSPoint)->NSView? {isHidden || !frame.contains(point) ? nil:self}
    override func acceptsFirstMouse(for event:NSEvent?)->Bool {true}
    required init?(coder:NSCoder){fatalError()}
    override init(frame:NSRect){
        super.init(frame:frame)
        addSubview(viewport);addSubview(pins)
        viewport.scene=stage;viewport.backgroundColor=NSColor(hex:0x1F2D43)
        viewport.antialiasingMode = .multisampling4X
        viewport.preferredFramesPerSecond=45
        viewport.rendersContinuously=false
        viewport.autoenablesDefaultLighting=false
        camera.camera=SCNCamera()
        camera.camera?.zNear=0.18;camera.camera?.zFar=340
        camera.camera?.fieldOfView=43
        camera.camera?.wantsHDR=true
        camera.camera?.wantsExposureAdaptation=false
        camera.camera?.bloomIntensity=0.36;camera.camera?.bloomThreshold=0.95;camera.camera?.bloomBlurRadius=6
        stage.rootNode.addChildNode(camera)
        stage.rootNode.addChildNode(geometry)
        viewport.pointOfView=camera
        let background=NSImage(size:NSSize(width:8,height:512),flipped:false){rect in
            NSGradient(starting:NSColor(hex:0x344B63),ending:NSColor(hex:0x0A1425))?.draw(in:rect,angle:90)
            return true
        }
        stage.background.contents=background
        stage.fogColor=NSColor(hex:0x415774);stage.fogDensityExponent=1.12
        func light(_ kind:SCNLight.LightType,_ color:Int,_ power:CGFloat,_ origin:V)->SCNLight{
            let n=SCNNode(),l=SCNLight()
            n.light=l;l.type=kind;l.color=NSColor(hex:color);l.intensity=power
            n.position=point(origin)
            if kind == .directional {n.look(at:SCNVector3Zero)}
            stage.rootNode.addChildNode(n)
            return l
        }
        _=light(.ambient,0xCFDFFF,680,.zero)
        let sun=light(.directional,0xFFF2DA,1660,V(-28,52,31))
        sun.castsShadow=true;sun.shadowMode = .forward;sun.shadowRadius=3
        sun.shadowMapSize=CGSize(width:2048,height:2048)
        sun.maximumShadowDistance=142;sun.shadowSampleCount=12
        sun.shadowColor=NSColor(hex:0x061023).withAlphaComponent(0.65)
        sun.forcesBackFaceCasters=true;sun.shadowBias=1.65;sun.shadowCascadeCount=2
        _=light(.directional,0x8CC9FF,710,V(12,22,-42))
    }
    override func layout(){
        super.layout()
        viewport.frame=bounds;pins.frame=bounds
        if bounds.size != lastSize {lastSize=bounds.size;updateCamera()}
    }
    private func makeNode(_ part:MapMesh,index:Int)->SCNNode {
        let shape:SCNGeometry
        let s=part.size
        switch part.kind {
        case "sphere":
            let g=SCNSphere(radius:max(0.02,s[0]));g.segmentCount=24;shape=g
        case "cylinder":
            if abs(s[0]-s[2])>0.0001 {shape=SCNCone(topRadius:max(0.0,s[2]),bottomRadius:max(0.0,s[0]),height:max(0.02,s[1]))}
            else {let g=SCNCylinder(radius:max(0.02,s[0]),height:max(0.02,s[1]));g.radialSegmentCount=36;shape=g}
        case "capsule":
            shape=SCNCapsule(capRadius:max(0.02,s[0]),height:max(0.04,s[1]))
        case "torus":
            let outer=max(0.05,s[0]); let inner=max(0.01,min(outer*0.8,s[1]))
            shape=SCNTorus(ringRadius:(outer+inner)/2,pipeRadius:max(0.01,(outer-inner)/2))
        case "prism":
            shape=SCNPyramid(width:max(0.02,s[0]),height:max(0.02,s[1]),length:max(0.02,s[2]))
        default:
            let bevel=part.group=="Skyline" ? 0:min(0.04,(s.min() ?? 1)*0.04)
            shape=SCNBox(width:max(0.02,s[0]),height:max(0.02,s[1]),length:max(0.02,s[2]),chamferRadius:bevel)
        }
        let m=SCNMaterial()
        m.lightingModel = .blinn
        m.diffuse.contents=tint(part.color,part.group=="Skyline" ? 0.95:(part.group=="Scout" ? 0.85:1.42))
        m.shininess=0.26;m.specular.contents=NSColor(white:part.material=="metal" ? 0.38:0.1,alpha:1)
        if part.glow>0 {m.emission.contents=tint(part.color);m.emission.intensity=part.glow}
        shape.materials=[m]
        let n=SCNNode(geometry:shape);n.name="part-\(index)"
        if part.kind=="sphere" && s[0]>0 {n.scale=SCNVector3(1,s[1]/(2*s[0]),1)}
        n.position=point(vec(part.pos));n.eulerAngles=point(vec(part.rot))
        n.castsShadow=part.group != "Skyline"
        return n
    }
    func apply(_ spec:MapViewport){
        pick=spec.choose
        let rebuild=spec.frame.version != version
        let change=spec.reset != resetID || spec.camera != preset
        if !rebuild && !change && spec.count==visible && selected==spec.chosen && wire==spec.wire && labels==spec.labels{return}
        SCNTransaction.begin();SCNTransaction.animationDuration=0
        if rebuild {
            model=spec.frame;version=spec.frame.version
            for n in objects+lighting {n.removeFromParentNode()}
            objects=[];lighting=[]
            var entering=0
            for (i,p) in spec.frame.parts.enumerated(){
                let n=makeNode(p,index:i);geometry.addChildNode(n);objects.append(n)
                if spec.changed.contains(p.fingerprint) && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                    n.opacity=0.18
                    n.runAction(.sequence([.wait(duration:min(1.4,Double(entering)*0.085)),.fadeIn(duration:0.38)]))
                    entering+=1
                }
            }
            for l in spec.frame.lights.prefix(5) {
                let n=SCNNode();let source=SCNLight();source.type = .omni;source.color=tint(l.color)
                source.intensity=(l.radius>12 ? 3100:7200)*l.power;source.attenuationStartDistance=0.8;source.attenuationEndDistance=l.radius
                source.attenuationFalloffExponent=1.3;n.light=source;n.position=point(vec(l.pos))
                geometry.addChildNode(n);lighting.append(n)
            }
        }
        labels=spec.labels;wire=spec.wire;visible=spec.count;selected=spec.chosen
        for (i,n) in objects.enumerated(){
            guard let mat=n.geometry?.firstMaterial else{continue}
            let p=spec.frame.parts[i],isPicked=i==selected
            mat.fillMode=wire ? .lines:.fill
            mat.emission.contents=isPicked ? NSColor(hex:0xFF9E2C):(wire ? NSColor(hex:0x72B4C9):(p.glow>0 ? tint(p.color):NSColor.black))
            mat.emission.intensity=isPicked ? 0.92:(wire ? 0.8:max(0.02,p.glow))
        }
        if change {
            preset=spec.camera;resetID=spec.reset
            chooseCamera(spec.camera)
        }
        updateCamera()
        SCNTransaction.commit()
        viewport.needsDisplay=true
    }
    private func autoBounds()->(V,Double) {
        guard let parts=model?.parts,!parts.isEmpty else {return (V(0,1.6,3),81)}
        let inner=parts.filter{$0.group != "Skyline"}
        let sample=inner.isEmpty ? parts:inner
        var lo=V(1e9,1e9,1e9),hi=V(-1e9,-1e9,-1e9)
        for p in sample {
            let c=vec(p.pos),e=V(max(0.2,p.size[0]),max(0.2,p.size[1]),max(0.2,p.size[2]))*0.5
            lo=V(min(lo.x,c.x-e.x),min(lo.y,c.y-e.y),min(lo.z,c.z-e.z))
            hi=V(max(hi.x,c.x+e.x),max(hi.y,c.y+e.y),max(hi.z,c.z+e.z))
        }
        let mid=(lo+hi)*0.5
        let span=max(4.0,simd_length(hi-lo))
        return (mid,min(130.0,max(6.0,span*1.12)))
    }
    private func chooseCamera(_ name:String){
        let (mid,dist)=autoBounds()
        center=mid;yaw=0.255;elevation=0.72;radius=dist
        switch name {
        case "Plan":yaw=0;elevation=1.5706;radius=dist*0.95
        case "Entry":
            let origin=vec(model?.marks.first{$0.name=="Entry"}?.pos ?? [mid.x,mid.y,mid.z+dist*0.3])+V(0,1.6,0)
            yaw=0;elevation = -0.065;radius=14;center=origin-V(0,sin(elevation),cos(elevation))*radius
        case "Lift":
            center=vec(model?.parts.first{$0.group=="Lift tower"}?.pos ?? model?.marks.first{$0.name.uppercased()=="LIFT"}?.pos ?? [mid.x,mid.y,mid.z])
            yaw=0.25;elevation=0.24;radius=min(22,max(8,dist*0.28))
        case "Scout":
            center=vec(model?.parts.first{$0.group=="Scout"}?.pos ?? [mid.x,mid.y,mid.z]);yaw=2.52;elevation=0.25;radius=4.7
        case "Courtyard":yaw = -0.28;elevation=0.41;radius=min(30,max(8,dist*0.4));center=mid
        default:break
        }
    }
    private func updateCamera(){
        guard let model,bounds.height>1,bounds.width>1 else{return}
        let aspect=bounds.width/bounds.height
        let correction=max(1,1/aspect)
        let distance=radius*(radius>48 ? correction:1)
        let forward=V(sin(yaw)*cos(elevation),sin(elevation),cos(yaw)*cos(elevation))
        let eye=center+forward*distance
        camera.position=point(eye);camera.look(at:point(center),up:SCNVector3(0,1,0),localFront:SCNVector3(0,0,-1))
        camera.camera?.usesOrthographicProjection=preset=="Plan"
        camera.camera?.orthographicScale=(radius*0.382)*correction
        stage.fogStartDistance=max(17,distance+4)
        stage.fogEndDistance=max(55,distance+65)
        for (i,n) in objects.enumerated(){
            let p=model.parts[i]
            let block=p.group=="Skyline" && (preset=="Plan" || (radius>32 && simd_dot(vec(p.pos),V(sin(yaw),0,cos(yaw)))>22))
            n.isHidden=i>=visible || block
        }
        let right=simd_normalize(simd_cross(V(0,1,0),forward)),up=simd_cross(forward,right)
        var tags=[(NSPoint,String)]()
        func pin(_ pos:V,_ text:String){
            let rel=pos-eye,depth=simd_dot(rel,-forward)
            guard depth>0.2 else{return}
            let half=preset=="Plan" ? (radius*0.382)*correction:depth*tan(43.0*Double.pi/360)
            let x=bounds.midX+simd_dot(rel,right)*bounds.midY/half
            let y=bounds.midY+simd_dot(rel,up)*bounds.midY/half
            tags.append((CGPoint(x:x,y:y),text))
        }
        if labels {
            for m in model.marks where m.name != "Entry" {
                pin(vec(m.pos)+V(0,0.4,0),m.name)
            }
        }
        pins.pins=tags;pins.needsDisplay=true;viewport.needsDisplay=true
    }
    override func mouseDown(with event:NSEvent){drag=0}
    override func mouseDragged(with event:NSEvent) {
        drag+=abs(event.deltaX)+abs(event.deltaY)
        if event.modifierFlags.contains(.shift) || preset=="Plan" {
            let gain=radius/max(250,bounds.height)*0.78
            center+=V(-event.deltaX*cos(yaw)-event.deltaY*sin(yaw),0,event.deltaX*sin(yaw)-event.deltaY*cos(yaw))*gain
        } else {
            yaw-=event.deltaX*0.009
            elevation=min(1.565,max(-0.32,elevation+event.deltaY*0.008))
        }
        updateCamera()
    }
    override func scrollWheel(with event:NSEvent) {
        let delta=event.scrollingDeltaY*(event.hasPreciseScrollingDeltas ? 0.006:0.09)
        radius=min(155,max(1.1,radius*exp(-delta)));updateCamera()
    }
    override func magnify(with event:NSEvent){radius=min(155,max(1.1,radius*exp(-event.magnification)));updateCamera()}
    override func mouseUp(with event:NSEvent) {
        guard drag<4 else{return}
        let p=viewport.convert(event.locationInWindow,from:nil)
        let hit=viewport.hitTest(p,options:[.ignoreHiddenNodes:true,.searchMode:SCNHitTestSearchMode.closest.rawValue]).first
        guard let name=hit?.node.name,let i=Int(name.dropFirst(5)),let model,model.parts.indices.contains(i) else{pick?(nil);return}
        pick?(i)
        if event.clickCount>1 {
            let part=model.parts[i]
            center=vec(part.pos)
            radius=max(3,min(80,(part.size.max() ?? 4)*2.1))
            updateCamera()
        }
    }
}
