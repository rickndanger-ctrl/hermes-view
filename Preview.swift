import SwiftUI
import AppKit
import WebKit
import AVKit
import UniformTypeIdentifiers

extension Color {
    init(hex:Int){self.init(nsColor:NSColor(hex:hex))}
    static let ink=Color(hex:0x101014), panel=Color(hex:0x1a1a2e), line=Color.white.opacity(0.095), aqua=Color(hex:0xFFBF00), lilac=Color(hex:0xFFD700), muted=Color(hex:0xB3AC9D), coral=Color(hex:0xFFA184)
}
final class LocalSite:NSObject,WKURLSchemeHandler,WKNavigationDelegate,WKScriptMessageHandler {
    let interaction=PreviewInteraction()
    var files:[String:Data]=[:]
    var note:((String)->Void)?
    var thumbnail:((NSImage)->Void)?
    func webView(_ webView:WKWebView,didFinish navigation:WKNavigation!){
        guard thumbnail != nil else{return}
        DispatchQueue.main.asyncAfter(deadline:.now()+0.45){[weak self,weak webView] in
            guard let webView,webView.window != nil else{return}
            let options=WKSnapshotConfiguration()
            options.snapshotWidth=NSNumber(value:142)
            webView.takeSnapshot(with:options){[weak self] image,_ in if let image {self?.thumbnail?(image)}}
        }
    }
    func webView(_ webView:WKWebView,start task:WKURLSchemeTask){
        guard let u=task.request.url,u.host=="project" else{ task.didFailWithError(URLError(.badURL));return}
        let key=String(u.path.dropFirst())
        let e=u.pathExtension.lowercased()
        let mime=["js":"text/javascript","mjs":"text/javascript","html":"text/html","htm":"text/html","css":"text/css","svg":"image/svg+xml","wasm":"application/wasm"][e] ?? UTType(filenameExtension:e)?.preferredMIMEType ?? "application/octet-stream"
        guard let bytes=files[key] else{task.didFailWithError(URLError(.fileDoesNotExist));return}
        let resp=HTTPURLResponse(url:u,statusCode:200,httpVersion:"HTTP/1.1",headerFields:[
            "Content-Type":mime,"Access-Control-Allow-Origin":"*","Cache-Control":"no-store",
            "Content-Security-Policy":"default-src qstudio: data: blob:; script-src qstudio: 'unsafe-inline' 'unsafe-eval' blob:; style-src qstudio: 'unsafe-inline'; connect-src qstudio:; frame-src 'none'; form-action 'none'; object-src 'none'; base-uri 'none'"])!
        task.didReceive(resp); task.didReceive(bytes); task.didFinish()
    }
    func webView(_ webView:WKWebView,stop task:WKURLSchemeTask){}
    func webView(_ webView:WKWebView,decidePolicyFor action:WKNavigationAction,decisionHandler:@escaping(WKNavigationActionPolicy)->Void){
        decisionHandler(action.request.url?.scheme=="qstudio" && action.request.url?.host=="project" ? .allow:.cancel)
    }
    func webView(_ webView:WKWebView,didFailProvisionalNavigation navigation:WKNavigation!,withError error:Error){note?(error.localizedDescription)}
    func webViewWebContentProcessDidTerminate(_ webView:WKWebView){note?("WebKit stopped. Reload to try again.")}
    func userContentController(_ userContentController:WKUserContentController,didReceive message:WKScriptMessage) {
        if let s=message.body as? String {note?(String(s.prefix(160)))}
    }
}
// Only clicks delivered to this app's own preview hold the displayed revision.
// Forward the original event so WebKit and AVKit still receive the first click.
final class PreviewInteraction: NSObject {
    var monitor:Any?
    func attach(to v:NSView, hold:@escaping ()->Void) {
        monitor=NSEvent.addLocalMonitorForEvents(matching:.leftMouseDown){[weak v] event in
            if let v,let w=v.window,event.window===w,v.visibleRect.contains(v.convert(event.locationInWindow,from:nil)) {hold()}
            return event
        }
    }
    func stop(){
        if let monitor {NSEvent.removeMonitor(monitor);self.monitor=nil}
    }
    deinit {stop()}
}
struct Site:NSViewRepresentable {
    let view:Display
    var player=false
    var thumbnail:((NSImage)->Void)?=nil
    var hold:(()->Void)?=nil
    var note:(String)->Void
    func makeCoordinator()->LocalSite {LocalSite()}
    func makeNSView(context:Context)->WKWebView {
        let a=context.coordinator
        a.files=view.bundle;a.note=note;a.thumbnail=thumbnail
        if let u=Bundle.main.url(forResource:"three.module",withExtension:"js"),let b=try? Data(contentsOf:u) {
            a.files["_studio/three.module.js"]=b
        }
        for (k,bytes) in view.bundle where ["html","htm","js","mjs"].contains((k as NSString).pathExtension.lowercased()) {
            if let s=String(data:bytes,encoding:.utf8) {
                a.files[k]=Data(s.replacingOccurrences(of:"https://cdn.jsdelivr.net/npm/three@0.160.0/build/three.module.js",with:"qstudio://project/_studio/three.module.js").utf8)
            }
        }
        let c=WKWebViewConfiguration()
        c.websiteDataStore = .nonPersistent()
        c.setURLSchemeHandler(a,forURLScheme:"qstudio")
        c.userContentController.add(a,name:"report")
        let js="""
        const studioReport = s => window.webkit.messageHandlers.report.postMessage(String(s));
        window.addEventListener('error',e=>studioReport(e.message || "Resource unavailable in offline preview"),true);
        window.addEventListener('unhandledrejection',e=>studioReport(e.reason));
        window.addEventListener('securitypolicyviolation',()=>studioReport('This page requested an unavailable external resource.'));
        """
        c.userContentController.addUserScript(WKUserScript(source:js,injectionTime:.atDocumentStart,forMainFrameOnly:true))
        let w=WKWebView(frame:.zero,configuration:c)
        w.navigationDelegate=a
        if let hold {a.interaction.attach(to:w,hold:hold)}
        w.pageZoom=player ? 1:0.66
        w.allowsMagnification=true
        let url=URL(string:"qstudio://project/")!.appendingPathComponent(view.output.name)
        w.load(URLRequest(url:url))
        return w
    }
    func updateNSView(_ v:WKWebView,context:Context){}
    static func dismantleNSView(_ v:WKWebView,coordinator:LocalSite) {
        coordinator.interaction.stop();coordinator.note=nil;coordinator.thumbnail=nil
        v.stopLoading();v.configuration.userContentController.removeScriptMessageHandler(forName:"report")
    }
}
struct Movie:NSViewRepresentable {
    let url:URL
    var hold:(()->Void)?=nil
    func makeCoordinator()->PreviewInteraction{PreviewInteraction()}
    func makeNSView(context:Context)->AVPlayerView {
        let v=AVPlayerView();v.player=AVPlayer(url:url);v.controlsStyle = .floating; v.showsFullScreenToggleButton=true
        if let hold {context.coordinator.attach(to:v,hold:hold)}
        return v
    }
    func updateNSView(_ v:AVPlayerView,context:Context){}
    static func dismantleNSView(_ v:AVPlayerView,coordinator:PreviewInteraction){coordinator.stop();v.player?.pause();v.player=nil}
}
struct OutputView:View {
    let display:Display
    var player=false
    var thumbnail:((NSImage)->Void)?=nil
    var hold:(()->Void)?=nil
    @State private var message=""
    var body:some View {
        ZStack(alignment:.bottom) {
            Color(hex:0x101014)
            switch display.output.kind {
            case "Canvas":
                if let bytes=display.bundle[display.output.name] {CanvasView(source:bytes,simple:display.output.name=="simple_fidget.py")}
                else {EmptyViewLabel("gear","Waiting for the canvas…")}
            case "Web":
                Site(view:display,player:player,thumbnail:thumbnail,hold:hold){v in if message.isEmpty {message=v} }
            case "Image","Capture":
                if let img=NSImage(contentsOf:display.fileURL) {
                    Image(nsImage:img).resizable().scaledToFit().frame(maxWidth:.infinity,maxHeight:.infinity)
                } else {EmptyViewLabel("photo","Waiting for a readable image")}
            case "Video":Movie(url:display.fileURL,hold:hold)
            case "Source":
                ScrollView([.horizontal,.vertical]){
                    Text(verbatim:display.code ?? "").font(.system(size:12,design:.monospaced)).foregroundStyle(Color.aqua).textSelection(.enabled).padding()
                }.frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
            default:EmptyViewLabel(display.output.icon,display.output.name)
            }
            if !message.isEmpty {
                HStack {Text(message).font(.caption).lineLimit(3);Spacer();Button{message=""}label:{Image(systemName:"xmark")}.buttonStyle(.plain)}.padding(10).background(Color.ink.opacity(0.94)).foregroundStyle(Color.coral)
            }
        }
    }
}
@MainActor enum PlayerWindow {
    static func show(_ v:Display,title:String) {
        let w=NSWindow(contentRect:NSRect(x:0,y:0,width:1040,height:680),styleMask:[.titled,.closable,.miniaturizable,.resizable],backing:.buffered,defer:false)
        w.isReleasedWhenClosed=false
        w.title=(v.output.kind=="Canvas" ? (v.output.name=="simple_fidget.py" ? "Simple Fidget":"Desktop Fidget"):title)+"   ·   Hermes View"
        w.contentView=NSHostingView(rootView:OutputView(display:v,player:true).preferredColorScheme(.dark))
        w.minSize=NSSize(width:480,height:340)
        w.center();w.makeKeyAndOrderFront(nil);NSApp.activate(ignoringOtherApps:true)
        w.delegate=PlayerDelegate.shared
        PlayerDelegate.shared.windows.append(w)
    }
}
struct EmptyViewLabel:View {
    let icon,title:String
    init(_ icon:String,_ title:String){self.icon=icon;self.title=title}
    var body:some View{VStack(spacing:12){Image(systemName:icon).font(.system(size:32)).foregroundStyle(Color.lilac);Text(title).font(.callout).foregroundStyle(Color.muted).multilineTextAlignment(.center)}.padding().frame(maxWidth:.infinity,maxHeight:.infinity)}
}

@MainActor final class PlayerDelegate:NSObject,NSWindowDelegate{
    static let shared=PlayerDelegate()
    var windows=[NSWindow]()
    func windowWillClose(_ notification:Notification){
        guard let w=notification.object as? NSWindow else{return}
        w.contentView=nil
        windows.removeAll{$0===w}
        NSApp.windows.first{$0.isVisible && $0.level == .floating}?.makeKeyAndOrderFront(nil)
    }
}
