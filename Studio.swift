import SwiftUI
import AppKit
@main struct HermesView:App {
    @StateObject var m=Studio()
    @NSApplicationDelegateAdaptor(Life.self) var delegate
    var body:some Scene {
        Window("Hermes View",id:"view") {
            Bezel().environmentObject(m).preferredColorScheme(.dark)
                .frame(minWidth:430,minHeight:354)
                .background(WindowAccessor{win in delegate.store=m;m.prepare(win)})
        }.windowStyle(.hiddenTitleBar).defaultSize(width:604,height:500)
        .commands {
            CommandGroup(replacing:.newItem){}
            CommandMenu("Monitor"){
                Button("Follow active terminal"){m.resumeAutomatic()}.keyboardShortcut("j")
                Button("Open output"){if m.showingWorld {m.expandWorld()}else if let f=m.screen?.output {m.open(f)}}.keyboardShortcut("o").disabled(m.screen==nil && !m.showingWorld)
                Button("Watch folder…"){m.folderPanel()}.keyboardShortcut("o",modifiers:[.command,.shift])
                Button(m.showProjects ? "Show live preview":"Show projects"){m.showProjects.toggle()}.keyboardShortcut("p")
                Button("Previous frame"){m.step(-1)}.keyboardShortcut(.leftArrow,modifiers:[.command])
                Button("Next frame"){m.step(1)}.keyboardShortcut(.rightArrow,modifiers:[.command])
                Button("Follow newest"){m.select(nil)}.keyboardShortcut("l")
                Button("Toggle inspector"){m.inspector.toggle()}.keyboardShortcut("i",modifiers:[.command,.option])
                Button("Toggle focus mode"){m.focusMode.toggle()}.keyboardShortcut("f",modifiers:[.command,.shift])
                Toggle("Open automatically",isOn:Binding(get:{m.automatic},set:{m.setAuto($0)}))
                Button("Detach"){m.detach()}.keyboardShortcut("d")
            }
        }
    }
}
@MainActor final class Life:NSObject,NSApplicationDelegate {
    weak var store:Studio?
    func applicationShouldTerminateAfterLastWindowClosed(_ sender:NSApplication)->Bool{true}
    func applicationWillTerminate(_ notification:Notification){PhoneAccess.shared.revoke();if let t=store?.temp {try? FileManager.default.removeItem(at:t)}}
}
struct WindowAccessor:NSViewRepresentable{
    var done:(NSWindow)->Void
    func makeNSView(context:Context)->NSView{let v=NSView();DispatchQueue.main.async{if let w=v.window{done(w)}};return v}
    func updateNSView(_ v:NSView,context:Context){}
}
