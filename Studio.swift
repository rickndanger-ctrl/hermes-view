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
                Button("Projects"){m.showProjects.toggle()}.keyboardShortcut("p")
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
    func applicationWillTerminate(_ notification:Notification){if let t=store?.temp {try? FileManager.default.removeItem(at:t)}}
}
struct WindowAccessor:NSViewRepresentable{
    var done:(NSWindow)->Void
    func makeNSView(context:Context)->NSView{let v=NSView();DispatchQueue.main.async{if let w=v.window{done(w)}};return v}
    func updateNSView(_ v:NSView,context:Context){}
}
extension Color {
    static let shell=Color(hex:0x191B20), bar=Color(hex:0x22252B), divider=Color(hex:0x353941)
    static let label=Color(hex:0xE8EBEF),sub=Color(hex:0xABB2BD),quiet=Color(hex:0x89929E)
    static let amber=Color(hex:0xF6B856),green=Color(hex:0x65D8AF)
}
extension Font {
    static func mono(_ size:CGFloat=11,_ weight:Weight = .regular)->Font { .system(size:size,weight:weight,design:.monospaced) }
}
struct Tool:View {
    let icon,hint:String
    var active:Bool
    let action:()->Void
    @State private var hover=false
    init(_ icon:String,_ hint:String,_ active:Bool=false,_ action:@escaping()->Void) {
        self.icon=icon;self.hint=hint;self.action=action;self.active=active
    }
    var body:some View{
        Button(action:action){
            Image(systemName:icon).font(.system(size:13,weight:.medium))
                .foregroundStyle(active ? Color.amber:(hover ? .white:.sub))
                .frame(width:26,height:26).background(hover ? Color.white.opacity(0.1):.clear,in:RoundedRectangle(cornerRadius:5))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).help(hint).accessibilityLabel(hint).onHover{hover=$0}
    }
}
struct Rule:View {
    var body:some View { Color.divider.frame(height:1) }
}
struct Bezel:View {
    @EnvironmentObject var m:Studio
    @State private var dropping=false
    var body:some View {
        VStack(spacing:0){
            Header()
            Rule()
            if !m.focusMode {ContextBar();Rule()}
            ZStack{
                Color(hex:0x111318)
                if m.showProjects {ProjectsView().environmentObject(m)}
                else if m.showingWorld {WorldPanel().environmentObject(m)}
                else if m.hasReport && (m.screen==nil || m.overview) {ProjectReport()}
                else if let v=m.screen {
                    OutputView(display:v,thumbnail:{img in if m.screen?.uid==v.uid {m.thumbs[v.output.id]=img}},hold:{
                        if m.following && m.screen?.uid==v.uid && !m.finished {m.select(v.output)}
                    }).id(v.uid)
                }else {Standby()}
                if dropping {RoundedRectangle(cornerRadius:5).strokeBorder(Color.amber,lineWidth:2)}
            }.frame(maxWidth:.infinity,maxHeight:.infinity).clipped()
            if !m.testNote.isEmpty {
                HStack{
                    if m.testing {ProgressView().controlSize(.small)}
                    Text(m.testNote).font(.system(size:11)).lineLimit(2)
                    Spacer()
                    if !m.testing {Tool("xmark","Dismiss test status"){m.testNote=""}}
                }.foregroundStyle(Color.sub).padding(.vertical,5).padding(.horizontal,12)
            }
            if !m.warning.isEmpty {
                HStack(spacing:8){
                    Image(systemName:"exclamationmark.triangle")
                    Text(m.warning).lineLimit(2).font(.system(size:11))
                    Spacer()
                }.foregroundStyle(Color.coral).padding(.vertical,6).padding(.horizontal,12).background(Color.coral.opacity(0.08))
            }
            if !m.focusMode && !m.strip.isEmpty && !m.showingWorld && !m.showProjects {Rule();Filmstrip()}
            Rule();Foot()
        }.font(.system(size:12)).foregroundStyle(Color.label).tint(.amber).background(Color.shell)
        .ignoresSafeArea(.container,edges:.top)
        .onDrop(of:["public.file-url"],isTargeted:$dropping){items in
            guard let first=items.first else{return false}
            first.loadDataRepresentation(forTypeIdentifier:"public.file-url"){data,_ in
                if let data,let url=URL(dataRepresentation:data,relativeTo:nil),url.isFileURL {
                    DispatchQueue.main.async{m.mini=false;m.attach(path:url.hasDirectoryPath ? url.path:url.deletingLastPathComponent().path)}
                }
            };return true
        }
    }
}
struct Header:View {
    @EnvironmentObject var m:Studio
    var body:some View{
        HStack(spacing:5){
            Image(systemName:"terminal.fill").foregroundStyle(Color.amber).font(.system(size:14))
            Text("Hermes View").font(.system(size:13,weight:.semibold)).fixedSize()
            Text(localMachineName).font(.mono(10,.semibold)).foregroundStyle(Color.sub)
                .padding(.horizontal,6).frame(height:19)
                .background(Color.white.opacity(0.07),in:RoundedRectangle(cornerRadius:4))
                .fixedSize()
            Spacer(minLength:3)
            Button{m.showProjects.toggle()}label:{
                HStack(spacing:4){
                    Image(systemName:"folder.fill").font(.system(size:10))
                    Text("Projects").font(.system(size:11,weight:.medium))
                }.padding(.horizontal,7).frame(height:21).foregroundStyle(m.showProjects ? Color.amber:Color.sub)
                    .background((m.showProjects ? Color.amber:Color.white).opacity(m.showProjects ? 0.12:0.06),in:RoundedRectangle(cornerRadius:5))
            }.buttonStyle(.plain).help("Browse projects & copy path to Terminal (⌘P)")
            Button{m.setAuto(!m.automatic)}label:{
                HStack(spacing:5){
                    Image(systemName:"bolt.fill").font(.system(size:10))
                    Text(m.automatic ? "AUTO":"OFF").font(.mono(10,.semibold))
                }.padding(.horizontal,7).frame(height:21).foregroundStyle(m.automatic ? Color.amber:Color.sub)
                    .background((m.automatic ? Color.amber:Color.sub).opacity(0.09),in:RoundedRectangle(cornerRadius:5))
            }.buttonStyle(.plain).help(m.automatic ? "Pause automatic launch and session switching":"Enable automatic launch and follow Hermes")
            Tool(m.focusMode ? "arrow.down.right.and.arrow.up.left":"arrow.up.left.and.arrow.down.right","Toggle focus mode",m.focusMode){m.focusMode.toggle()}
            Tool(m.pinned ? "pin.fill":"pin","Keep above other windows",m.pinned){m.pinned.toggle();m.terminal.win?.level=m.pinned ? .floating:.normal}
            Tool("sidebar.right","Session inspector",m.inspector){m.inspector.toggle()}
                .popover(isPresented:$m.inspector,arrowEdge:.bottom){Inspector().environmentObject(m)}
            Menu{
                Button("Follow active terminal"){m.resumeAutomatic()}.keyboardShortcut("j")
                Toggle("Open with Hermes",isOn:Binding(get:{m.automatic},set:{m.setAuto($0)}))
                if !ObserverFiles.remoteHost.isEmpty {
                    Toggle("Monitor \(ObserverFiles.remoteHostLabel) over SSH",isOn:Binding(get:{m.mirror},set:{m.setRemote($0)}))
                }
                Toggle("Unreal Auto-Snapshots (45m)",isOn:Binding(get:{m.ueSnapEnabled},set:{m.setUESnap($0)}))
                Toggle("Snap beside Terminal",isOn:Binding(get:{m.docked},set:{b in m.docked=b;if b {m.terminal.connect(new:false);m.terminal.follow()}}))
                if m.watching {
                    if m.game != nil && m.ready,let g=m.game,m.mini {Button("Run original on \(ObserverFiles.remoteHostLabel)…"){m.open(g)}}
                    if !m.threadID.isEmpty {Button("Copy session ID"){NSPasteboard.general.clearContents();NSPasteboard.general.setString(m.threadID,forType:.string)}}
                    if !m.mini,let s=m.current,!s.root.isEmpty {Button("Show folder in Finder"){NSWorkspace.shared.open(m.rootURL)}}
                    Button("Detach"){m.detach()}
                }
                Divider()
                ConnectionMenu()
                Button("Watch folder…"){m.folderPanel()}
                Button("Configure Remote SSH Host…"){m.configureRemoteHost()}
                Divider()
                Button("Quit Hermes View"){NSApp.terminate(nil)}
            } label:{Image(systemName:"ellipsis").frame(width:21,height:25)}.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("Monitor options")
        }.padding(.leading,80).padding(.trailing,11).frame(height:41).background(Color.bar)
    }
}
struct ConnectionMenu:View{
    @EnvironmentObject var m:Studio
    var body:some View{
        Menu("Start Hermes in Terminal"){
            ForEach(ObserverFiles.discoveredProfiles(),id:\.self){p in
                Button("This Mac · "+profileLabel(p)){m.launchTerminal(remote:false,profile:p)}
            }
            if !ObserverFiles.remoteHost.isEmpty {
                Divider()
                Button("\(ObserverFiles.remoteHostLabel) · Hermes"){m.launchTerminal(remote:true,profile:"hermes")}
            }
        }
        Menu("Attach by session ID…"){
            ForEach(ObserverFiles.discoveredProfiles(),id:\.self){p in
                Button("This Mac · "+profileLabel(p)){m.pickID(false,p)}
            }
            if !ObserverFiles.remoteHost.isEmpty {
                Divider()
                Button("\(ObserverFiles.remoteHostLabel) · Hermes"){m.pickID(true,"hermes")}
            }
        }
    }
}
struct ContextBar:View {
    @EnvironmentObject var m:Studio
    var body:some View{
        HStack(spacing:8){
            Menu {
                Button("Follow active terminal"){m.resumeAutomatic()}
                if !m.running.isEmpty {
                    Divider()
                    ForEach(m.running,id:\.key){r in
                        Button(r.host+" · "+r.name+"  "+r.code){m.connect(r,locked:true)}
                    }
                }
                Divider()
                ConnectionMenu()
            } label:{
                Label(m.watching ? m.machine+"  /  "+m.displayedProfile:"Sessions",systemImage:(m.mini || onMini || localIsMacMini) ? "macmini":"laptopcomputer")
                    .font(.system(size:12,weight:.medium)).lineLimit(1)
            }.menuStyle(.borderlessButton).menuIndicator(.visible).fixedSize().help("Switch active terminal")
            if !m.short.isEmpty{
                Text(m.short).font(.mono(10.5)).foregroundStyle(Color.quiet).lineLimit(1).help(m.threadID).textSelection(.enabled)
            }
            Spacer(minLength:0)
            if !m.followTerminal && m.watching {
                Button{m.resumeAutomatic()}label:{Image(systemName:"lock.fill").foregroundStyle(Color.amber)}.buttonStyle(.plain).help("Locked to this selection. Click to follow new terminals.")
            }
            if m.world != nil {
                if m.screen != nil {Tool(m.showingWorld ? "photo.stack":"cube",m.showingWorld ? "Saved media":"Live world"){m.showMedia=m.showingWorld;m.overview=false}}
                Tool(m.overview ? "cube":"list.bullet.rectangle",m.overview ? "Return to live world":"Project status",m.overview){m.overview.toggle();m.showMedia=false}
            }else if m.hasReport && m.screen != nil {Tool(m.overview ? "photo":"list.bullet.rectangle",m.overview ? "Show preview":"Project status",m.overview){m.overview.toggle()}}
            if let f=m.app,!(m.mini && f.kind=="Xcode"),f.kind != "Godot" {
                Button(m.mini ? "Run on \(ObserverFiles.remoteHostLabel)":(f.kind=="Xcode" ? "Xcode":"Run")){m.open(f)}.buttonStyle(.plain).foregroundStyle(Color.amber)
            }
            if m.game != nil && m.ready {
                Button{m.testGame()}label:{
                    Label(m.testing ? "Preparing":"Test",systemImage:"play.fill").font(.system(size:11,weight:.semibold))
                }.buttonStyle(.plain).foregroundStyle(Color.amber).disabled(m.testing).help("Test a separate copy in a window on this Mac")
            }
            if m.showingWorld {
                Tool("arrow.up.forward.square","Open larger live world"){m.expandWorld()}
            }else if let v=m.screen {
                if !m.overview {Tool("arrow.clockwise","Reload preview"){m.reload()}}
                Button{m.open(v.output)}label:{
                    Label("Open",systemImage:"arrow.up.forward.square").font(.system(size:11,weight:.semibold))
                        .foregroundStyle(Color.label).padding(.horizontal,9).frame(height:24)
                        .background(Color.white.opacity(0.085),in:RoundedRectangle(cornerRadius:5))
                        .overlay(RoundedRectangle(cornerRadius:5).strokeBorder(.white.opacity(0.09)))
                }.buttonStyle(.plain).help("Open this result in its own window")
            }else if !m.hasReport {
                Button{m.folderPanel()}label:{Label("Watch folder",systemImage:"folder").foregroundStyle(Color.sub).font(.system(size:11,weight:.medium))}.buttonStyle(.plain)
            }
        }.padding(.horizontal,13).frame(height:35)
    }
}
struct Standby:View {
    @EnvironmentObject var m:Studio
    private var title:String {
        if !m.watching {return m.automatic && m.helperReady ? "Waiting for Hermes":"No session connected"}
        if m.disconnected{return "Reconnecting to "+m.machine}
        if m.current==nil {return m.choices.isEmpty ? "Connecting to Hermes":"Choose a terminal"}
        return "Waiting for visual output"
    }
    var body:some View{
        ZStack {
            Canvas{ctx,s in
                for x in stride(from:s.width/2-22*floor(s.width/44),through:s.width,by:22) {
                    for y in stride(from:s.height/2-22*floor(s.height/44),through:s.height,by:22){
                        ctx.fill(Path(ellipseIn:CGRect(x:x,y:y,width:1.3,height:1.3)),with:.color(Color.white.opacity(0.115)))
                    }
                }
                for x:CGFloat in [16,s.width-16] {for y:CGFloat in [16,s.height-16] {
                    var p=Path();p.move(to:CGPoint(x:x+(x==16 ? 9:-9),y:y));p.addLine(to:CGPoint(x:x,y:y));p.addLine(to:CGPoint(x:x,y:y+(y==16 ? 9:-9)));ctx.stroke(p,with:.color(Color.quiet.opacity(0.45)),lineWidth:1)
                }}
            }
            VStack(spacing:10){
                Gem().frame(minWidth:50,maxWidth:78,minHeight:34,maxHeight:64).help("Hermes View standby indicator")
                Text(title).font(.system(size:16,weight:.semibold))
                Text(m.watching ? "Saved images, videos and web previews appear here." : (m.automatic && m.helperReady ? "Open a Hermes terminal to start watching automatically.":"Enable Auto or choose a project folder."))
                    .font(.system(size:12)).foregroundStyle(Color.sub).multilineTextAlignment(.center)
                if !m.choices.isEmpty {
                    Menu("Running sessions"){ForEach(m.choices,id:\.self){id in Button(String(id.prefix(24))){m.attach(id:id)}}}.fixedSize()
                }else if !m.watching {
                    Menu {ConnectionMenu()} label:{Label("Connect",systemImage:"terminal")}.fixedSize().padding(.top,5)
                }
            }.padding(.horizontal,15)
        }
    }
}
struct Filmstrip:View {
    @EnvironmentObject var m:Studio
    var body:some View{
        let items=m.strip
        let index=items.firstIndex(where:{$0.id==m.screen?.output.id})
        VStack(spacing:4){
            HStack(spacing:7){
                if let v=m.screen {
                    Image(systemName:v.output.icon).foregroundStyle(Color.amber)
                    Text(v.output.name).font(.mono(11.5,.medium)).lineLimit(1).truncationMode(.middle).help(v.output.path)
                    if v.output.kind=="Canvas" {
                        Text(v.output.name=="simple_fidget.py" ? "Click to spin":"Drag to throw").foregroundStyle(Color.sub).font(.system(size:11)).lineLimit(1)
                    }
                }
                Spacer(minLength:0)
                if !m.following {Button("Latest"){m.select(nil)}.buttonStyle(.plain).foregroundStyle(Color.amber)}
                Text("\((index ?? -1)+1) / \(items.count)").font(.mono(10.5)).foregroundStyle(Color.sub).fixedSize()
            }.padding(.horizontal,14).frame(height:22)
            HStack(spacing:4){
                Tool("chevron.left","Previous frame"){m.step(-1)}.disabled(index==nil || index==0)
                ScrollViewReader{proxy in
                    ScrollView(.horizontal,showsIndicators:false){
                        LazyHStack(spacing:6){
                            ForEach(items){f in
                                let selected=f.id==m.screen?.output.id
                                Button{m.select(f)}label:{
                                    ZStack {
                                        Color(hex:0x262931)
                                        if let img=m.thumbs[f.id]{Image(nsImage:img).resizable().scaledToFill().frame(width:68,height:41).clipped()}
                                        else if f.kind=="Canvas" {
                                            VStack(spacing:2){
                                                Image(systemName:f.name=="simple_fidget.py" ? "gearshape":"gearshape.2").font(.system(size:14))
                                                Text(f.name=="simple_fidget.py" ? "Simple":"Desktop").font(.mono(9,.medium))
                                            }.foregroundStyle(selected ? Color.amber:Color.sub)
                                        }else{Image(systemName:f.icon).foregroundStyle(selected ? Color.amber:Color.sub)}
                                    }.frame(width:68,height:41).clipShape(RoundedRectangle(cornerRadius:5))
                                    .overlay(RoundedRectangle(cornerRadius:5).strokeBorder(selected ? Color.amber:Color.white.opacity(0.09),lineWidth:selected ? 1.5:1))
                                }.id(f.id).buttonStyle(.plain).onAppear{m.thumbnail(f)}.accessibilityLabel(f.name).help(f.path+" · "+Date(timeIntervalSince1970:f.time).formatted())
                            }
                        }
                    }.onChange(of:m.screen?.uid,initial:true){_,_ in if let id=m.screen?.output.id {proxy.scrollTo(id,anchor:m.following ? .trailing:.center)}}
                }
                Tool("chevron.right","Next frame"){m.step(1)}.disabled(index==nil || index==items.count-1)
            }.frame(height:43).padding(.horizontal,5)
        }.padding(.top,5).padding(.bottom,8)
    }
}
struct Foot:View {
    @EnvironmentObject var m:Studio
    var body:some View{
        let color:Color=m.stateText=="Live" ? .green:(m.disconnected || !m.following ? .amber:.sub)
        HStack(spacing:7){
            Circle().fill(color).frame(width:6,height:6)
            Text(m.stateText.uppercased()).font(.mono(10,.semibold)).foregroundStyle(color).tracking(0.4)
            Color.divider.frame(width:1,height:12).padding(.horizontal,2)
            Text(m.summary).font(.system(size:11)).foregroundStyle(m.recent.first?.bad==true ? Color.coral:Color.sub).lineLimit(1)
            Spacer(minLength:4)
            if !m.following && m.focusMode {Button("Latest"){m.select(nil)}.buttonStyle(.plain).foregroundStyle(Color.amber)}
            if let t=m.lastSync,m.watching,!m.finished {
                Text(t,format:.dateTime.hour().minute().second()).font(.mono(10)).foregroundStyle(Color.quiet).help("Last successful check")
            }else if !ObserverFiles.remoteHost.isEmpty && m.mirror && m.automatic {
                Text(m.network=="online" ? "\(ObserverFiles.remoteHostLabel) online":"\(ObserverFiles.remoteHostLabel) pending").font(.mono(10)).foregroundStyle(Color.quiet)
            }
        }.padding(.horizontal,13).frame(height:27).background(Color(hex:0x1F2228))
    }
}
struct Inspector:View{
    @EnvironmentObject var m:Studio
    func row(_ key:String,_ value:String)->some View{
        HStack(alignment:.firstTextBaseline){
            Text(key).font(.system(size:11)).foregroundStyle(Color.sub).frame(width:72,alignment:.leading)
            Text(value).font(.mono(11)).textSelection(.enabled).lineLimit(2).truncationMode(.middle).help(value)
            Spacer(minLength:0)
        }
    }
    var body:some View {
        VStack(alignment:.leading,spacing:10){
            HStack {Text("Session inspector").font(.headline);Spacer();Tool("xmark","Close inspector"){m.inspector=false}}
            row("Observer",m.automatic ? (m.helperReady ? "Running":"Unavailable"):"Paused")
            if !ObserverFiles.remoteHost.isEmpty {row(ObserverFiles.remoteHostLabel,m.mirror ? m.network.capitalized:"Disabled")}
            if m.watching {
                row("Session",m.short.isEmpty ? m.displayedProfile:m.short+" · "+m.displayedProfile)
                if let s=m.current {
                    row("Model",s.model)
                    row("Directory",s.root.isEmpty ? "Waiting for project":(s.root as NSString).abbreviatingWithTildeInPath)
                    row("Outputs","\(m.media.count) saved  /  \(m.versions.count) earlier")
                }
                if let v=m.screen {row("File",v.output.path);row("Modified",Date(timeIntervalSince1970:v.output.time).formatted())}
            }
            Rule()
            Text("ACTIVITY").font(.mono(10,.semibold)).foregroundStyle(Color.sub)
            if m.recent.isEmpty {Text("No recorded activity yet").foregroundStyle(Color.sub).font(.callout)}
            else {
                ScrollView{
                    LazyVStack(spacing:9){
                        ForEach(Array(m.recent.enumerated()),id:\.offset){_,e in
                            HStack(spacing:7){
                                Text(Date(timeIntervalSince1970:e.time),format:.dateTime.hour().minute().second()).foregroundStyle(Color.quiet).frame(width:81,alignment:.leading)
                                Text(e.label).foregroundStyle(e.bad ? Color.coral:Color.amber).frame(width:58,alignment:.leading)
                                Text(e.detail).lineLimit(1).truncationMode(.middle);Spacer(minLength:0)
                            }.font(.mono(10.5))
                        }
                    }
                }.frame(height:150)
            }
        }.padding(16).frame(width:353).background(Color.shell).preferredColorScheme(.dark)
    }
}
