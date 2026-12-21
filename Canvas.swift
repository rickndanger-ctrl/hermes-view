import AppKit
import SwiftUI

struct CanvasView:NSViewRepresentable {
    let source:Data
    let simple:Bool
    func makeNSView(context:Context)->InkCanvas {
        let v=InkCanvas(frame:.zero)
        v.simple=simple;v.start(source)
        return v
    }
    func updateNSView(_ v:InkCanvas,context:Context){}
    static func dismantleNSView(_ v:InkCanvas,coordinator:()){v.stop()}
}
private struct Stroke:Decodable {
    let kind:String,points:[CGFloat],fill:String,border:String,width:CGFloat,dash:Bool
    init(from decoder:Decoder)throws{
        var row=try decoder.unkeyedContainer()
        kind=try row.decode(String.self);points=try row.decode([CGFloat].self)
        fill=try row.decode(String.self);border=try row.decode(String.self)
        width=try row.decode(CGFloat.self);dash=try row.decode(Bool.self)
    }
}
final class InkCanvas:NSView {
    var simple=false
    private var extent:CGFloat {simple ? 400:360}
    private var strokes=[Stroke]()
    private let process=Process(),input=Pipe(),output=Pipe()
    private var timer:Timer?,events=[[Any]](),waiting=false,failed=false
    private var palette=[String:NSColor]()
    override var isFlipped:Bool {true}
    override var mouseDownCanMoveWindow:Bool {false}
    override func acceptsFirstMouse(for event:NSEvent?)->Bool{true}
    private var scaleFactor:CGFloat {max(0.01,min(bounds.width/600,bounds.height/extent))}
    private var offset:CGPoint {CGPoint(x:bounds.midX-300*scaleFactor,y:bounds.midY-extent*0.5*scaleFactor)}
    func start(_ source:Data){
        process.executableURL=URL(fileURLWithPath:"/usr/bin/python3")
        process.arguments=["-I","-S","-B","-u",Bundle.main.url(forResource:"canvas",withExtension:"py")!.path]
        process.standardInput=input;process.standardOutput=output;process.standardError=FileHandle.nullDevice
        process.environment=["LANG":"en_US.UTF-8","PATH":"/usr/bin:/bin"]
        toolTip=simple ? "Click to spin, bounce, or reverse":"Interactive canvas · Drag to throw, or click the background for sparks"
        do {
            try process.run()
            try input.fileHandleForWriting.write(contentsOf:source.base64EncodedData()+Data([10]))
        } catch {failed=true;return}
        let t=Timer(timeInterval:1/30,repeats:true){[weak self] _ in
            Task{@MainActor in self?.next()}
        }
        timer=t;RunLoop.main.add(t,forMode:.common)
    }
    override func viewDidMoveToWindow(){
        super.viewDidMoveToWindow()
        if window==nil && timer != nil {
            DispatchQueue.main.asyncAfter(deadline:.now()+0.35){[weak self] in
                if let self,self.window==nil {self.stop()}
            }
        }
    }
    func stop(){
        timer?.invalidate();timer=nil
        try? input.fileHandleForWriting.close()
        if process.isRunning {process.terminate()}
    }
    private func next() {
        guard !waiting,let win=window,!win.isMiniaturized else{return}
        // A non-activating launch may stay marked occluded on another Space.
        // Always paint a first frame and keep a floating test view responsive.
        if !strokes.isEmpty && !win.isVisible && events.isEmpty {return}
        let batch=events;events=[]
        guard let line=try? JSONSerialization.data(withJSONObject:batch) else{return}
        waiting=true
        let w=input.fileHandleForWriting,r=output.fileHandleForReading
        DispatchQueue.global(qos:.userInitiated).async{[weak self] in
            var data=Data()
            do {
                try w.write(contentsOf:line+Data([10]))
                while data.last != 10 && data.count<1500000 {
                    let part=r.availableData
                    if part.isEmpty {break}
                    data.append(part)
                }
            }catch{}
            let decoded=try? JSONDecoder().decode([Stroke].self,from:data)
            DispatchQueue.main.async{[weak self] in
                guard let self else{return}
                self.waiting=false
                if let decoded {self.strokes=decoded} else {self.failed=true;self.stop()}
                self.needsDisplay=true
            }
        }
    }
    private func send(_ op:String,_ e:NSEvent){
        let p=convert(e.locationInWindow,from:nil)
        let x=min(600,max(0,(p.x-offset.x)/scaleFactor))
        let y=min(extent,max(0,(p.y-offset.y)/scaleFactor))
        if op=="drag",events.last?.first as? String=="drag" {events.removeLast()}
        events.append([op,x,y])
    }
    override func mouseDown(with event:NSEvent){send("down",event)}
    override func mouseDragged(with event:NSEvent){send("drag",event)}
    override func mouseUp(with event:NSEvent){send("up",event)}
    private func color(_ key:String)->NSColor {
        if let c=palette[key]{return c}
        let c=NSColor(hex:Int(key.dropFirst(),radix:16) ?? 0xFFFFFF)
        palette[key]=c
        return c
    }
    override func draw(_ dirtyRect:NSRect){
        NSColor(hex:simple ? 0x1a1a2e:0x101014).setFill();bounds.fill()
        if failed {("Canvas unavailable" as NSString).draw(at:NSPoint(x:15,y:15),withAttributes:[.foregroundColor:NSColor.orange]);return}
        guard let ctx=NSGraphicsContext.current?.cgContext else{return}
        ctx.saveGState();ctx.translateBy(x:offset.x,y:offset.y);ctx.scaleBy(x:scaleFactor,y:scaleFactor)
        for s in strokes {
            let a=s.points
            guard a.count>=4 else{continue}
            let path:NSBezierPath
            switch s.kind {
            case "oval":path=NSBezierPath(ovalIn:NSRect(x:a[0],y:a[1],width:a[2]-a[0],height:a[3]-a[1]))
            case "poly":
                path=NSBezierPath()
                let n=a.count/2
                func pt(_ j:Int)->CGPoint{CGPoint(x:a[2*(j%n)],y:a[2*(j%n)+1])}
                func mid(_ i:Int)->CGPoint{CGPoint(x:(pt(i).x+pt(i+1).x)/2,y:(pt(i).y+pt(i+1).y)/2)}
                path.move(to:mid(n-1))
                for i in 0..<n {path.curve(to:mid(i),controlPoint1:pt(i),controlPoint2:pt(i))}
                path.close()
            default:
                path=NSBezierPath();path.move(to:CGPoint(x:a[0],y:a[1]));path.line(to:CGPoint(x:a[2],y:a[3]))
                path.lineCapStyle = .round
                if s.dash {path.setLineDash([4,4],count:2,phase:0)}
            }
            path.lineWidth=s.width
            if s.kind=="line"{color(s.fill).setStroke();path.stroke()}
            else{
                if !s.fill.isEmpty {color(s.fill).setFill();path.fill()}
                if !s.border.isEmpty && s.width>0 {color(s.border).setStroke();path.stroke()}
            }
        }
        ctx.restoreGState()
    }
}
