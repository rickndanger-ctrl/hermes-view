import AppKit
import SwiftUI
import SceneKit

extension NSColor {
    convenience init(hex:Int){self.init(srgbRed:CGFloat(hex>>16&255)/255,green:CGFloat(hex>>8&255)/255,blue:CGFloat(hex&255)/255,alpha:1)}
}
@MainActor final class Dock {
    weak var win:NSWindow?
    var known=Set<Int>()
    var target:Int?
    var previous=CGRect.zero
    var deadline=Date.distantPast
    func terminals()->[(Int,CGRect)]{
        let pids=Set(NSRunningApplication.runningApplications(withBundleIdentifier:"com.apple.Terminal").map{Int($0.processIdentifier)})
        guard !pids.isEmpty,let rows=CGWindowListCopyWindowInfo([.optionOnScreenOnly,.excludeDesktopElements],kCGNullWindowID) as? [[String:Any]] else{return []}
        return rows.compactMap{r in
            guard let pid=r["kCGWindowOwnerPID"] as? Int,pids.contains(pid),let n=r["kCGWindowNumber"] as? Int,r["kCGWindowLayer"] as? Int==0,let d=r["kCGWindowBounds"] as? [String:NSNumber],let x=d["X"]?.doubleValue,let y=d["Y"]?.doubleValue,let w=d["Width"]?.doubleValue,let h=d["Height"]?.doubleValue,w>140,h>90 else{return nil}
            return (n,CGRect(x:x,y:(NSScreen.screens.first?.frame.height ?? 0)-y-h,width:w,height:h))
        }
    }
    func connect(new:Bool){
        target=nil;previous = .zero
        let list=terminals()
        known=new ? Set(list.map{$0.0}):[]
        deadline=Date().addingTimeInterval(new ? 4:0)
    }
    func detach(){target=nil;previous = .zero;known=[]}
    func follow(){
        guard let w=win,!w.styleMask.contains(.fullScreen) else{return}
        let list=terminals()
        if target==nil {target=list.first{!known.contains($0.0)}?.0 ?? (Date()>deadline ? list.first?.0:nil)}
        guard let t=list.first(where:{$0.0==target})?.1,t != previous else{return}
        previous=t
        guard let b=NSScreen.screens.max(by:{a,c in
            let x=a.frame.intersection(t),y=c.frame.intersection(t)
            return x.width*x.height<y.width*y.height
        })?.visibleFrame else{return}
        let sw=w.frame.width,sh=w.frame.height,pad:CGFloat=8
        let right=b.maxX-t.maxX,left=t.minX-b.minX
        var x=t.maxX+pad,y=t.maxY-sh
        if right<sw+pad {
            if left>=sw+pad {x=t.minX-pad-sw}
            else if t.minY-b.minY>=sh+pad {x=t.maxX-sw;y=t.minY-pad-sh}
            else {x=left>right ? b.minX+pad:b.maxX-sw-pad;y=t.maxY-sh-12}
        }
        w.setFrameOrigin(CGPoint(x:max(b.minX,min(x,b.maxX-sw)),y:max(b.minY,min(y,b.maxY-sh))))
    }
}
struct Gem:NSViewRepresentable {
    @Environment(\.accessibilityReduceMotion) var reduce
    func makeNSView(context:Context)->SCNView {
        let v=SCNView(frame:.zero)
        v.backgroundColor = .clear;v.antialiasingMode = .multisampling4X;v.preferredFramesPerSecond=18
        let s=SCNScene(),camera=SCNNode(),pivot=SCNNode()
        camera.camera=SCNCamera();camera.camera?.usesOrthographicProjection=true;camera.camera?.orthographicScale=2.68
        camera.position=SCNVector3(0,0,8)
        s.rootNode.addChildNode(camera);s.rootNode.addChildNode(pivot)
        pivot.eulerAngles=SCNVector3(0.47,0.71,0.05)
        for i in 0...7 {
            let g=SCNBox(width:0.87,height:0.87,length:0.87,chamferRadius:0.088)
            let m=SCNMaterial()
            m.diffuse.contents=NSColor(hex:i==7 ? 0xFFE0A6:0xDF9733)
            m.specular.contents=NSColor(hex:0xFFE8A3);m.shininess=0.7
            g.firstMaterial=m
            let n=SCNNode(geometry:g)
            let k=CGFloat(0.485)
            n.position=SCNVector3(i&1==0 ? -k:k,i&2==0 ? -k:k,i&4==0 ? -k:k)
            pivot.addChildNode(n)
        }
        for (p,intensity) in [(SCNVector3(-3,6,4),1100),(SCNVector3(5,1,1),350),(SCNVector3(1,0,-3),580)]{
            let l=SCNNode();l.position=p;l.look(at:SCNVector3Zero);l.light=SCNLight();l.light?.type = .directional;l.light?.intensity=CGFloat(intensity);s.rootNode.addChildNode(l)
        }
        let a=SCNAction.rotateBy(x:0,y:CGFloat.pi/2,z:0,duration:2.4);a.timingMode = .easeInEaseOut
        pivot.runAction(.repeatForever(.sequence([a,.wait(duration:2.3)])))
        v.scene=s;v.pointOfView=camera
        return v
    }
    func updateNSView(_ v:SCNView,context:Context){v.scene?.isPaused=reduce}
}
