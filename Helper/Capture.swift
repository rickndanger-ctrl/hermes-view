// Hermes View Capture: a short-lived helper that takes pictures of the windows a
// session's own processes have opened, of the Terminal window Hermes runs in, and of
// local web pages the session serves. It is started by the reader, writes PNG files
// and exits. It never asks for Screen Recording by itself: only `--request` does.
import AppKit
import ScreenCaptureKit
import WebKit

nonisolated(unsafe) var job=[String:String]()
func arg(_ key:String)->String? {
    if let v=job[key] {return v.isEmpty ? nil:v}
    let a=CommandLine.arguments
    guard let i=a.firstIndex(of:key),i+1<a.count else {return nil}
    return a[i+1]
}
func clean(_ s:String)->String {
    String(s.lowercased().map{$0.isLetter || $0.isNumber ? $0:"-"}.prefix(32))
}
func png(_ image:CGImage,limit:CGFloat=1600)->Data? {
    let w=CGFloat(image.width),h=CGFloat(image.height),scale=min(1,limit/max(w,h))
    let size=NSSize(width:(w*scale).rounded(),height:(h*scale).rounded())
    guard let rep=NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:Int(size.width),pixelsHigh:Int(size.height),bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0),
          let ctx=NSGraphicsContext(bitmapImageRep:rep) else {return nil}
    ctx.cgContext.interpolationQuality = .high
    ctx.cgContext.draw(image,in:CGRect(origin:.zero,size:size))
    return rep.representation(using:.png,properties:[:])
}
func save(_ data:Data?,_ name:String,in dir:URL){
    guard let data,data.count>2000 else {return}
    let url=dir.appendingPathComponent(name)
    if let old=try? Data(contentsOf:url),old==data {return}
    try? data.write(to:url,options:.atomic)
}

@MainActor final class Page:NSObject,WKNavigationDelegate {
    private var view:WKWebView!
    private var done:CheckedContinuation<Data?,Never>?
    func shoot(_ url:URL) async -> Data? {
        let cfg=WKWebViewConfiguration()
        cfg.websiteDataStore = .nonPersistent()
        view=WKWebView(frame:NSRect(x:0,y:0,width:1280,height:800),configuration:cfg)
        view.navigationDelegate=self
        return await withCheckedContinuation{c in
            done=c
            view.load(URLRequest(url:url,timeoutInterval:6))
            DispatchQueue.main.asyncAfter(deadline:.now()+9){[weak self] in self?.finish(nil)}
        }
    }
    private func finish(_ d:Data?){done?.resume(returning:d);done=nil}
    func webView(_ w:WKWebView,didFinish n:WKNavigation!){
        DispatchQueue.main.asyncAfter(deadline:.now()+1.4){[weak self] in
            w.takeSnapshot(with:nil){image,_ in
                guard let cg=image?.cgImage(forProposedRect:nil,context:nil,hints:nil) else {self?.finish(nil);return}
                self?.finish(png(cg))
            }
        }
    }
    func webView(_ w:WKWebView,didFail n:WKNavigation!,withError e:Error){finish(nil)}
    func webView(_ w:WKWebView,didFailProvisionalNavigation n:WKNavigation!,withError e:Error){finish(nil)}
}

@MainActor func shot(_ w:SCWindow) async -> Data? {
    let filter=SCContentFilter(desktopIndependentWindow:w)
    let cfg=SCStreamConfiguration()
    let scale=CGFloat(filter.pointPixelScale)
    cfg.width=Int(w.frame.width*scale);cfg.height=Int(w.frame.height*scale)
    cfg.showsCursor=false
    guard let image=try? await SCScreenshotManager.captureImage(contentFilter:filter,configuration:cfg) else {return nil}
    return png(image)
}

@MainActor func run() async {
    let out=URL(fileURLWithPath:arg("--out") ?? NSTemporaryDirectory())
    try? FileManager.default.createDirectory(at:out,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
    if CommandLine.arguments.contains("--request") {
        _=CGRequestScreenCaptureAccess()
        try? await Task.sleep(nanoseconds:1_500_000_000)
    }
    let allowed=CGPreflightScreenCaptureAccess()
    if let s=arg("--status") {
        let body="{\"screen\":\(allowed),\"at\":\(Date().timeIntervalSince1970)}"
        try? Data(body.utf8).write(to:URL(fileURLWithPath:s),options:.atomic)
    }
    let pids=Set((arg("--pids") ?? "").split(separator:",").compactMap{Int32($0)})
    let term=Int32(arg("--term-pid") ?? "")
    let tty=arg("--tty") ?? ""
    if allowed,(!pids.isEmpty || term != nil),let content=try? await SCShareableContent.excludingDesktopWindows(true,onScreenWindowsOnly:true) {
        let wins=content.windows.filter{$0.windowLayer==0 && $0.frame.width>=200 && $0.frame.height>=140}
        let mine=wins.filter{w in w.owningApplication.map{pids.contains($0.processID)} ?? false}
            .sorted{$0.frame.width*$0.frame.height>$1.frame.width*$1.frame.height}.prefix(2)
        for (i,w) in mine.enumerated() {
            save(await shot(w),"window-\(i+1)-\(clean(w.owningApplication?.applicationName ?? "app")).png",in:out)
        }
        if let term {
            let own=wins.filter{$0.owningApplication?.processID==term}
            let pick=own.first{w in let t=(w.title ?? "").lowercased();return (!tty.isEmpty && t.contains(tty)) || t.contains("hermes")} ?? (own.count==1 ? own[0]:nil)
            if let pick {save(await shot(pick),"terminal.png",in:out)}
        }
    }
    for raw in (arg("--urls") ?? "").split(separator:",").prefix(2) {
        guard let url=URL(string:String(raw)),let host=url.host,["127.0.0.1","localhost"].contains(host) else {continue}
        save(await Page().shoot(url),"web-\(url.port ?? 80).png",in:out)
    }
}

/// Stay in the background and serve capture requests from a file, so nothing is launched
/// (and nothing flashes on screen) each time a picture is wanted. Leaves after ten quiet minutes.
@MainActor func serve() async {
    guard let requests=arg("--requests"),let alive=arg("--alive") else {return}
    var last="",quiet=Date()
    while Date().timeIntervalSince(quiet)<600 {
        try? Data().write(to:URL(fileURLWithPath:alive))
        if let d=try? Data(contentsOf:URL(fileURLWithPath:requests)),let r=try? JSONSerialization.jsonObject(with:d) as? [String:String],let id=r["id"],id != last {
            last=id;quiet=Date()
            job=r
            await run()
            job=[:]
        }
        try? await Task.sleep(nanoseconds:2_000_000_000)
    }
    try? FileManager.default.removeItem(atPath:alive)
}

@main struct CaptureMain {
    static func main(){
        let app=NSApplication.shared
        app.setActivationPolicy(.accessory)
        let daemon=CommandLine.arguments.contains("--daemon")
        if !daemon {DispatchQueue.main.asyncAfter(deadline:.now()+40){exit(2)}}
        Task{@MainActor in
            if daemon {await serve()} else {await run()}
            exit(0)
        }
        app.run()
    }
}
