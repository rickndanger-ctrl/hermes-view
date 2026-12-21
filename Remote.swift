import SwiftUI
import AppKit
import CoreImage.CIFilterBuiltins
import SceneKit
import WebKit

/// Phone access: starts the small private web page (remote.py), shows its link as a QR
/// code, and feeds it pictures of this window only while a phone is actually connected.
@MainActor final class PhoneAccess:ObservableObject {
    static let shared=PhoneAccess()
    struct Access:Decodable {let key,url:String;let expires:Double;let tailscale:Bool}
    @Published var access:Access?
    @Published var starting=false
    @Published var problem=""
    private var process:Process?
    private var timer:Timer?
    private let dir=ObserverFiles.dir.appendingPathComponent("remote")
    var link:String? {access.map{$0.url+"#k="+$0.key}}
    var expires:Date? {access.map{Date(timeIntervalSince1970:$0.expires)}}

    func start(){
        guard process?.isRunning != true,let script=Bundle.main.url(forResource:"remote",withExtension:"py") else {return}
        problem="";starting=true
        let p=Process()
        p.executableURL=URL(fileURLWithPath:"/usr/bin/python3")
        p.arguments=["-I","-B","-u",script.path,"--hours","12"]
        p.standardInput=FileHandle.nullDevice;p.standardOutput=FileHandle.nullDevice;p.standardError=FileHandle.nullDevice
        p.terminationHandler={[weak self] _ in Task{@MainActor in self?.stopped()}}
        do {try p.run()} catch {starting=false;problem="Could not start phone access.";return}
        process=p
        Task{
            for _ in 0..<25 {
                try? await Task.sleep(nanoseconds:200_000_000)
                if let d=try? Data(contentsOf:dir.appendingPathComponent("access.json")),let a=try? JSONDecoder().decode(Access.self,from:d),a.expires>Date().timeIntervalSince1970 {access=a;break}
            }
            starting=false
            if access==nil {problem="Phone access did not start."}
        }
        timer?.invalidate()
        timer=Timer.scheduledTimer(withTimeInterval:2,repeats:true){[weak self] _ in Task{@MainActor in self?.frame()}}
    }
    func revoke(){
        try? FileManager.default.removeItem(at:dir.appendingPathComponent("access.json"))
        process?.terminate()
        stopped()
    }
    private func stopped(){
        process=nil;access=nil;starting=false
        timer?.invalidate();timer=nil
        try? FileManager.default.removeItem(at:dir.appendingPathComponent("view.jpg"))
    }
    /// One small JPEG of the window, and only while a phone asked for something in the last 12 seconds.
    private func frame(){
        let seen=(try? dir.appendingPathComponent("active").resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate) ?? .distantPast
        guard access != nil,Date().timeIntervalSince(seen)<12 else {return}
        guard let w=NSApp.windows.first(where:{$0.isVisible && $0.contentView != nil && !($0 is NSPanel) && $0.sheetParent==nil}),let v=w.contentView?.superview ?? w.contentView,
              let rep=v.bitmapImageRepForCachingDisplay(in:v.bounds) else {return}
        v.cacheDisplay(in:v.bounds,to:rep)
        // 3D scenes and web pages do not draw into a cached display, so paint them in afterwards.
        var layers=[(NSRect,NSImage)](),webs=[WKWebView]()
        func walk(_ x:NSView){
            if x.isHidden {return}
            if let scene=x as? SCNView {layers.append((scene.convert(scene.bounds,to:v),scene.snapshot()))}
            else if let web=x as? WKWebView {webs.append(web)}
            else {x.subviews.forEach(walk)}
        }
        walk(v)
        let out=dir.appendingPathComponent("view.jpg")
        func finish(){
            if !layers.isEmpty,let ctx=NSGraphicsContext(bitmapImageRep:rep) {
                NSGraphicsContext.saveGraphicsState();NSGraphicsContext.current=ctx
                for (r,img) in layers {
                    let rect=v.isFlipped ? NSRect(x:r.minX,y:v.bounds.height-r.maxY,width:r.width,height:r.height):r
                    img.draw(in:rect,from:.zero,operation:.copy,fraction:1)
                }
                NSGraphicsContext.restoreGraphicsState()
            }
            if let data=rep.representation(using:.jpeg,properties:[.compressionFactor:0.6]) {try? data.write(to:out,options:.atomic)}
        }
        guard let web=webs.first else {finish();return}
        web.takeSnapshot(with:nil){img,_ in
            if let img {layers.append((web.convert(web.bounds,to:v),img))}
            finish()
        }
    }
}

struct PhoneSheet:View {
    @ObservedObject var phone=PhoneAccess.shared
    @Environment(\.dismiss) var dismiss
    static func qr(_ text:String)->NSImage? {
        let f=CIFilter.qrCodeGenerator()
        f.message=Data(text.utf8);f.correctionLevel="M"
        guard let out=f.outputImage?.transformed(by:CGAffineTransform(scaleX:8,y:8)),let cg=CIContext().createCGImage(out,from:out.extent) else {return nil}
        return NSImage(cgImage:cg,size:NSSize(width:out.extent.width,height:out.extent.height))
    }
    var body:some View {
        VStack(spacing:14){
            HStack(spacing:8){Mark(size:15);Text("Phone access").font(.system(size:15,weight:.semibold)).foregroundStyle(Color.label);Spacer()
                Tool("xmark","Close"){dismiss()}}
            if let link=phone.link,let a=phone.access {
                if let img=PhoneSheet.qr(link) {
                    Image(nsImage:img).interpolation(.none).resizable().frame(width:208,height:208).padding(10).background(Color.white,in:RoundedRectangle(cornerRadius:12))
                }
                Text(a.url).font(.mono(11)).foregroundStyle(Color.sub).textSelection(.enabled)
                Text(a.tailscale ? "Scan with your phone. It must be signed in to Tailscale.":"No Tailscale address found, so this link only works on the same Wi-Fi and is not encrypted.")
                    .font(.system(size:11.5)).foregroundStyle(a.tailscale ? Color.sub:Color.coral).multilineTextAlignment(.center).fixedSize(horizontal:false,vertical:true)
                if let e=phone.expires {Text("Works until \(e.formatted(date:.omitted,time:.shortened)). Anyone with this code can see this window and type to Hermes.").font(.system(size:11)).foregroundStyle(Color.quiet).multilineTextAlignment(.center).fixedSize(horizontal:false,vertical:true)}
                HStack(spacing:8){
                    Button("Copy link"){NSPasteboard.general.clearContents();NSPasteboard.general.setString(link,forType:.string)}.buttonStyle(Pill(kind:.soft))
                    Button("Revoke phone access"){phone.revoke()}.buttonStyle(Pill(kind:.ghost))
                }
            } else {
                Image(systemName:"qrcode").font(.system(size:54,weight:.light)).foregroundStyle(Color.bronze).padding(.vertical,18)
                Text("See this window and type to Hermes from your phone. The page shows the live view, the Hermes terminal and repair status.")
                    .font(.system(size:12)).foregroundStyle(Color.sub).multilineTextAlignment(.center).fixedSize(horizontal:false,vertical:true)
                if !phone.problem.isEmpty {Text(phone.problem).font(.system(size:11.5)).foregroundStyle(Color.coral)}
                Button(phone.starting ? "Starting…":"Turn on for 12 hours"){phone.start()}.buttonStyle(Pill(kind:.solid)).disabled(phone.starting)
            }
        }.padding(18).frame(width:300).background(Color.shell)
    }
}
