import SwiftUI
import AppKit

// Window chrome: title bar with tabs, session bar, stage, filmstrip and the
// Hermes-style status line.
struct Bezel:View {
    @EnvironmentObject var m:Studio
    @State private var dropping=false
    var body:some View {
        VStack(spacing:0){
            Header()
            Rule()
            if !m.focusMode && !m.showProjects {ContextBar();Rule()}
            ZStack{
                Color.ink
                if m.showProjects {ProjectsView().environmentObject(m).transition(.opacity)}
                else if m.showingWorld {WorldPanel().environmentObject(m)}
                else if m.hasReport && (m.screen==nil || m.overview) {ProjectReport()}
                else if let v=m.screen {
                    OutputView(display:v,thumbnail:{img in if m.screen?.uid==v.uid {m.thumbs[v.output.id]=img;m.saveProjectThumb(img)}},hold:{
                        if m.following && m.screen?.uid==v.uid && !m.finished {m.select(v.output)}
                    }).id(v.uid)
                }else {Standby()}
                if dropping {
                    ZStack {
                        Color.ink.opacity(0.82)
                        RoundedRectangle(cornerRadius:10).strokeBorder(Color.amber,style:StrokeStyle(lineWidth:1.5,dash:[6,5])).padding(12)
                        VStack(spacing:8){
                            Image(systemName:"arrow.down.to.line").font(.system(size:22,weight:.medium)).foregroundStyle(Color.amber)
                            Text("Drop a folder to watch it").font(.system(size:13,weight:.semibold))
                        }
                    }
                }
            }.frame(maxWidth:.infinity,maxHeight:.infinity).clipped()
            if !m.testNote.isEmpty {
                Rule()
                HStack(spacing:8){
                    if m.testing {ProgressView().controlSize(.small)}
                    Text(m.testNote).font(.system(size:11)).lineLimit(2)
                    Spacer()
                    if !m.testing {Tool("xmark","Dismiss test status"){m.testNote=""}}
                }.foregroundStyle(Color.sub).padding(.vertical,4).padding(.horizontal,13).background(Color.bar)
            }
            if let h=m.health,m.watching,!m.finished,(!h.ok || (h.recovery.map{Date().timeIntervalSince1970-$0.at<600 && $0.phase != "healthy"} ?? false)) {
                let rec=h.recovery,asked=Date().timeIntervalSince(m.repairAsked)<20
                let good=h.ok && rec?.phase=="restarted"
                let tint:Color=good ? .green:((rec?.working ?? false) || asked ? .amber:.coral)
                HStack(spacing:8){
                    if (rec?.working ?? false) || asked {ProgressView().controlSize(.small).scaleEffect(0.7).frame(width:12,height:12)}
                    else {Image(systemName:good ? "checkmark.circle.fill":"stethoscope").font(.system(size:11,weight:.semibold))}
                    Text(asked && !(rec?.working ?? false) ? "Starting repair":(rec.map{$0.working || h.ok || $0.phase != "restarted" ? $0.title:h.title} ?? h.title)).font(.system(size:11,weight:.semibold))
                    Text((rec?.detail.isEmpty ?? true) || (!h.ok && rec?.phase=="restarted") ? h.detail:rec!.detail).font(.system(size:11)).foregroundStyle(Color.label.opacity(0.85)).lineLimit(1)
                    Spacer(minLength:0)
                    if !h.ok && !(rec?.working ?? false) && !asked {
                        Button("Diagnose and restart"){m.control(recover:"run")}.buttonStyle(Pill(kind:.soft))
                            .help("A repair agent fixes the model server or Hermes, then Hermes restarts on this session with the same prompt. The agent never messages the model.")
                    }
                }.foregroundStyle(tint).padding(.vertical,5).padding(.horizontal,13).background(tint.opacity(0.12))
            }
            if !m.warning.isEmpty {
                HStack(spacing:8){
                    Image(systemName:"exclamationmark.triangle.fill").font(.system(size:10))
                    Text(m.warning).lineLimit(2).font(.system(size:11))
                    Spacer()
                }.foregroundStyle(Color.coral).padding(.vertical,6).padding(.horizontal,13).background(Color.coral.opacity(0.09))
            }
            if !m.focusMode && !m.strip.isEmpty && !m.showingWorld && !m.showProjects {Rule();Filmstrip()}
            Rule();Foot()
        }.font(.system(size:12)).foregroundStyle(Color.label).tint(.amber).background(Color.shell)
        .ignoresSafeArea(.container,edges:.top)
        .animation(.easeOut(duration:0.16),value:m.showProjects)
        .onDrop(of:["public.file-url"],isTargeted:$dropping){items in
            guard let first=items.first else{return false}
            first.loadDataRepresentation(forTypeIdentifier:"public.file-url"){data,_ in
                if let data,let url=URL(dataRepresentation:data,relativeTo:nil),url.isFileURL {
                    DispatchQueue.main.async{m.mini=false;m.showProjects=false;m.attach(path:url.hasDirectoryPath ? url.path:url.deletingLastPathComponent().path)}
                }
            };return true
        }
    }
}
struct TabButton:View {
    let title:String
    let selected:Bool
    var live=false
    var count=0
    let action:()->Void
    @State private var hover=false
    var body:some View {
        Button(action:action){
            HStack(spacing:5){
                if live {LiveDot()}
                Text(title).font(.system(size:11.5,weight:selected ? .semibold:.medium))
                if count>0 {Text("\(count)").font(.mono(9.5,.medium)).foregroundStyle(selected ? Color.amber:Color.quiet)}
            }.foregroundStyle(selected ? Color.label:(hover ? Color.label:Color.sub))
                .padding(.horizontal,10).frame(height:22)
                .background {
                    if selected {
                        RoundedRectangle(cornerRadius:5.5).fill(Color.label.opacity(0.1))
                            .overlay(RoundedRectangle(cornerRadius:5.5).strokeBorder(Color.line,lineWidth:0.5))
                    }
                }.contentShape(Rectangle())
        }.buttonStyle(.plain).onHover{hover=$0}
    }
}
struct Header:View {
    @EnvironmentObject var m:Studio
    var body:some View{
        HStack(spacing:6){
            Mark(size:16).padding(.trailing,1)
            ViewThatFits(in:.horizontal){
                HStack(spacing:6){wordmark;tabs;Spacer(minLength:4);controls}
                HStack(spacing:6){tabs;Spacer(minLength:4);controls}
            }
        }.padding(.leading,78).padding(.trailing,9).frame(height:44)
            .background(LinearGradient(colors:[Color(hex:0x1B1813),Color.bar],startPoint:.top,endPoint:.bottom))
    }
    private var wordmark:some View {
        Text("Hermes View").font(.system(size:13,weight:.semibold)).foregroundStyle(Color.label).fixedSize().padding(.trailing,5)
    }
    private var tabs:some View {
        HStack(spacing:2){
            TabButton(title:"Live",selected:!m.showProjects,live:m.stateText=="Live"){m.showProjects=false}
                .help("Live preview of the session Hermes is working in")
            TabButton(title:"Projects",selected:m.showProjects,count:m.savedProjects.count){m.showProjects=true}
                .help("Saved projects and start commands (⌘P)")
        }.padding(2).background(Color.ink.opacity(0.7),in:RoundedRectangle(cornerRadius:7.5))
            .overlay(RoundedRectangle(cornerRadius:7.5).strokeBorder(Color.line,lineWidth:0.5)).fixedSize()
    }
    private var controls:some View {
        HStack(spacing:2){
            Button{m.setAuto(!m.automatic)}label:{
                HStack(spacing:4){
                    Image(systemName:m.automatic ? "bolt.fill":"bolt.slash").font(.system(size:9))
                    Text(m.automatic ? "AUTO":"OFF").font(.mono(9.5,.semibold)).tracking(0.5)
                }.padding(.horizontal,7).frame(height:22).foregroundStyle(m.automatic ? Color.amber:Color.quiet)
                    .background((m.automatic ? Color.amber:Color.label).opacity(m.automatic ? 0.12:0.05),in:RoundedRectangle(cornerRadius:6))
                    .overlay(RoundedRectangle(cornerRadius:6).strokeBorder((m.automatic ? Color.amber:Color.label).opacity(m.automatic ? 0.25:0.08),lineWidth:0.5))
            }.buttonStyle(.plain).fixedSize().padding(.trailing,3)
                .help(m.automatic ? "Following Hermes automatically. Click to pause.":"Paused. Click to follow Hermes automatically.")
            Tool(m.focusMode ? "arrow.down.right.and.arrow.up.left":"arrow.up.left.and.arrow.down.right","Focus mode: preview only",m.focusMode){m.focusMode.toggle()}
            Tool(m.pinned ? "pin.fill":"pin","Keep above other windows",m.pinned){m.pinned.toggle();m.terminal.win?.level=m.pinned ? .floating:.normal}
            Tool("qrcode","Phone access",PhoneAccess.shared.access != nil){m.phoneSheet=true}
                .popover(isPresented:$m.phoneSheet,arrowEdge:.bottom){PhoneSheet()}
            Tool("sidebar.right","Session inspector",m.inspector){m.inspector.toggle()}
                .popover(isPresented:$m.inspector,arrowEdge:.bottom){Inspector().environmentObject(m)}
            Menu{
                Button("Follow active terminal"){m.resumeAutomatic()}.keyboardShortcut("j")
                Toggle("Open with Hermes",isOn:Binding(get:{m.automatic},set:{m.setAuto($0)}))
                if !ObserverFiles.remoteHost.isEmpty {
                    Toggle("Monitor \(ObserverFiles.remoteHostLabel) over SSH",isOn:Binding(get:{m.mirror},set:{m.setRemote($0)}))
                }
                Toggle("Repair stalled sessions automatically",isOn:Binding(get:{m.autoRecover},set:{m.control(recover:$0 ? "auto-on":"auto-off")}))
                if m.health?.screen==false {Button("Allow window capture\(m.mini ? " on "+ObserverFiles.remoteHostLabel:"")…"){m.control(capture:"request")}}
                Toggle("Unreal auto-snapshots",isOn:Binding(get:{m.ueSnapEnabled},set:{m.setUESnap($0)}))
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
                Button("Configure remote SSH host…"){m.configureRemoteHost()}
                Divider()
                Button("Quit Hermes View"){NSApp.terminate(nil)}
            } label:{Image(systemName:"ellipsis").font(.system(size:12,weight:.medium)).foregroundStyle(Color.sub).frame(width:24,height:24)}
                .menuStyle(.borderlessButton).menuIndicator(.hidden).tint(Color.sub).fixedSize().help("More options")
        }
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
        HStack(spacing:7){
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
                HStack(spacing:5){
                    Image(systemName:(m.mini || onMini || localIsMacMini) ? "macmini":"laptopcomputer").font(.system(size:10.5))
                    Text(m.watching ? m.machine:"Sessions").font(.system(size:11.5,weight:.medium)).lineLimit(1)
                }.foregroundStyle(Color.label)
            }.menuStyle(.borderlessButton).menuIndicator(.visible).tint(Color.label).fixedSize().help("Switch session")
            if m.watching {
                Tag(m.displayedProfile,.bronze)
                if let s=m.current,!s.name.isEmpty {
                    Text(s.name).font(.system(size:12,weight:.semibold)).lineLimit(1).truncationMode(.middle)
                        .help((s.root as NSString).abbreviatingWithTildeInPath)
                }
                if !m.short.isEmpty{
                    Text(m.short).font(.mono(10)).foregroundStyle(Color.quiet).lineLimit(1).help("Session "+m.threadID).textSelection(.enabled).layoutPriority(-1)
                }
            }
            Spacer(minLength:0)
            if !m.followTerminal && m.watching {
                Button{m.resumeAutomatic()}label:{Image(systemName:"lock.fill").font(.system(size:10)).foregroundStyle(Color.amber).frame(width:22,height:24)}
                    .buttonStyle(.plain).help("Locked to this session. Click to follow new terminals.")
            }
            if m.world != nil {
                if m.screen != nil {Tool(m.showingWorld ? "photo.stack":"cube",m.showingWorld ? "Saved media":"Live world"){m.showMedia=m.showingWorld;m.overview=false}}
                Tool(m.overview ? "cube":"list.bullet.rectangle",m.overview ? "Return to live world":"Project status",m.overview){m.overview.toggle();m.showMedia=false}
            }else if m.hasReport && m.screen != nil {Tool(m.overview ? "photo":"list.bullet.rectangle",m.overview ? "Show preview":"Project status",m.overview){m.overview.toggle()}}
            if let f=m.app,!(m.mini && f.kind=="Xcode"),f.kind != "Godot" {
                Button(m.mini ? "Run on \(ObserverFiles.remoteHostLabel)":(f.kind=="Xcode" ? "Xcode":"Run")){m.open(f)}.buttonStyle(Pill(kind:.ghost))
            }
            if m.game != nil && m.ready {
                Button{m.testGame()}label:{Label(m.testing ? "Preparing":"Test",systemImage:"play.fill")}
                    .buttonStyle(Pill(kind:.solid)).disabled(m.testing).help("Test a separate copy in a window on this Mac")
            }
            if m.showingWorld {
                Tool("arrow.up.forward.square","Open larger live world"){m.expandWorld()}
            }else if let v=m.screen {
                if !m.overview {Tool("arrow.clockwise","Reload preview"){m.reload()}}
                Button{m.open(v.output)}label:{Label("Open",systemImage:"arrow.up.forward")}
                    .buttonStyle(Pill()).help("Open this result in its own window")
            }else if !m.hasReport {
                Button{m.folderPanel()}label:{Label("Watch folder",systemImage:"folder")}.buttonStyle(Pill(kind:.ghost))
            }
        }.padding(.leading,13).padding(.trailing,9).frame(height:36).background(Color.shell)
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
    private var detail:String {
        if m.watching {return "Images, video, web pages and 3D scenes appear here as Hermes saves them."}
        return m.automatic && m.helperReady ? "Start Hermes in any terminal. This window follows it on its own.":"Turn on Auto, or start from a saved project."
    }
    var body:some View{
        ZStack {
            Grid()
            RadialGradient(colors:[Color.amber.opacity(0.07),.clear],center:.center,startRadius:0,endRadius:210).allowsHitTesting(false)
            VStack(spacing:0){
                Spacer(minLength:6)
                Gem().frame(width:64,height:52).help("Hermes View")
                Text(title).font(.system(size:16,weight:.semibold)).padding(.top,10)
                Text(detail).font(.system(size:12)).foregroundStyle(Color.sub).multilineTextAlignment(.center).lineSpacing(2)
                    .frame(maxWidth:320).padding(.top,5)
                if !m.choices.isEmpty {
                    Menu("Running sessions"){ForEach(m.choices,id:\.self){id in Button(String(id.prefix(24))){m.attach(id:id)}}}.fixedSize().padding(.top,12)
                }else if !m.watching {
                    HStack(spacing:7){
                        Button{m.launchTerminal(remote:false,profile:"hermes")}label:{Label("Start Hermes",systemImage:"terminal.fill")}
                            .buttonStyle(Pill(kind:.solid,height:27)).help("Open Terminal and start Hermes")
                        Button{m.showProjects=true}label:{Label("Projects",systemImage:"square.stack.3d.up")}
                            .buttonStyle(Pill(height:27))
                    }.padding(.top,14)
                }
                Spacer(minLength:6)
                if !m.watching,!m.savedProjects.isEmpty {recents}
            }.padding(.horizontal,16)
        }
    }
    private var recents:some View {
        VStack(alignment:.leading,spacing:6){
            SectionLabel("Recent · click to copy")
            HStack(spacing:6){
                ForEach(m.savedProjects.prefix(3)){p in
                    let copied=m.copiedProjectID==p.id
                    Button{m.copyProject(p)}label:{
                        HStack(spacing:6){
                            Image(systemName:copied ? "checkmark":p.icon).font(.system(size:10)).foregroundStyle(copied ? Color.green:Color.amber)
                            Text(copied ? "Copied":p.name).font(.system(size:11,weight:.medium)).lineLimit(1)
                        }.frame(maxWidth:.infinity).frame(height:28).padding(.horizontal,8)
                            .background(Color.raised.opacity(0.9),in:RoundedRectangle(cornerRadius:7))
                            .overlay(RoundedRectangle(cornerRadius:7).strokeBorder(Color.line,lineWidth:0.5))
                    }.buttonStyle(.plain).help(p.command(m.commandMode))
                }
            }
        }.padding(.bottom,14).frame(maxWidth:460)
    }
}
struct Filmstrip:View {
    @EnvironmentObject var m:Studio
    var body:some View{
        let items=m.strip
        let index=items.firstIndex(where:{$0.id==m.screen?.output.id})
        VStack(spacing:5){
            HStack(spacing:7){
                if let v=m.screen {
                    Image(systemName:v.output.icon).font(.system(size:10.5)).foregroundStyle(Color.amber)
                    Text(v.output.name).font(.mono(11,.medium)).lineLimit(1).truncationMode(.middle).help(v.output.path)
                    if v.output.kind=="Canvas" {
                        Text(v.output.name=="simple_fidget.py" ? "Click to spin":"Drag to throw").foregroundStyle(Color.sub).font(.system(size:11)).lineLimit(1)
                    }
                }
                Spacer(minLength:0)
                if !m.following {Button{m.select(nil)}label:{Label("Latest",systemImage:"forward.end.fill")}.buttonStyle(Pill(kind:.solid,height:19))}
                Text("\((index ?? -1)+1)/\(items.count)").font(.mono(10)).foregroundStyle(Color.quiet).fixedSize()
            }.padding(.horizontal,13).frame(height:21)
            HStack(spacing:3){
                Tool("chevron.left","Previous frame"){m.step(-1)}.disabled(index==nil || index==0)
                ScrollViewReader{proxy in
                    ScrollView(.horizontal,showsIndicators:false){
                        LazyHStack(spacing:5){
                            ForEach(items){f in
                                let selected=f.id==m.screen?.output.id
                                Button{m.select(f)}label:{
                                    ZStack {
                                        Color.raised
                                        if let img=m.thumbs[f.id]{Image(nsImage:img).resizable().scaledToFill().frame(width:70,height:42).clipped()}
                                        else if f.kind=="Canvas" {
                                            VStack(spacing:2){
                                                Image(systemName:f.name=="simple_fidget.py" ? "gearshape":"gearshape.2").font(.system(size:14))
                                                Text(f.name=="simple_fidget.py" ? "Simple":"Desktop").font(.mono(9,.medium))
                                            }.foregroundStyle(selected ? Color.amber:Color.sub)
                                        }else{Image(systemName:f.icon).foregroundStyle(selected ? Color.amber:Color.quiet)}
                                    }.frame(width:70,height:42).clipShape(RoundedRectangle(cornerRadius:5))
                                    .overlay(RoundedRectangle(cornerRadius:5).strokeBorder(selected ? Color.amber:Color.line,lineWidth:selected ? 1.5:0.5))
                                    .opacity(selected ? 1:0.78)
                                }.id(f.id).buttonStyle(.plain).onAppear{m.thumbnail(f)}.accessibilityLabel(f.name).help(f.path+" · "+Date(timeIntervalSince1970:f.time).formatted())
                            }
                        }.padding(.vertical,1)
                    }.onChange(of:m.screen?.uid,initial:true){_,_ in if let id=m.screen?.output.id {proxy.scrollTo(id,anchor:m.following ? .trailing:.center)}}
                }
                Tool("chevron.right","Next frame"){m.step(1)}.disabled(index==nil || index==items.count-1)
            }.frame(height:44).padding(.horizontal,5)
        }.padding(.top,6).padding(.bottom,7).background(Color.shell)
    }
}
// Status line in the manner of the Hermes CLI: state │ model │ activity … time.
struct Foot:View {
    @EnvironmentObject var m:Studio
    var body:some View{
        let live=m.stateText=="Live"
        let color:Color=live ? .green:(m.stateText=="Stalled" ? .coral:(m.disconnected || !m.following ? .amber:.quiet))
        HStack(spacing:7){
            HStack(spacing:4){
                LiveDot(color:color,pulsing:live)
                Text(m.stateText.uppercased()).font(.mono(9.5,.semibold)).foregroundStyle(color).tracking(0.6)
            }.fixedSize()
            if let model=m.current?.model,!model.isEmpty,m.folder.isEmpty {
                Sep()
                Text(model).font(.mono(10)).foregroundStyle(Color.gold.opacity(0.85)).lineLimit(1).truncationMode(.middle).frame(maxWidth:150,alignment:.leading).fixedSize(horizontal:true,vertical:false).help("Model")
            }
            Sep()
            Text(m.summary).font(.mono(10)).foregroundStyle(m.recent.first?.bad==true ? Color.coral:Color.sub).lineLimit(1).truncationMode(.middle)
            Spacer(minLength:4)
            if !m.following && m.focusMode {Button("Latest"){m.select(nil)}.buttonStyle(.plain).foregroundStyle(Color.amber)}
            if let t=m.lastSync,m.watching,!m.finished {
                Text(t,format:.dateTime.hour().minute().second()).font(.mono(9.5)).foregroundStyle(Color.quiet).fixedSize().help("Last successful check")
            }else if !ObserverFiles.remoteHost.isEmpty && m.mirror && m.automatic {
                HStack(spacing:4){
                    Circle().fill(m.network=="online" ? Color.green:Color.quiet).frame(width:4,height:4)
                    Text(ObserverFiles.remoteHostLabel).font(.mono(9.5)).foregroundStyle(Color.quiet)
                }.fixedSize().help(m.network=="online" ? "Remote host reachable":"Waiting for the remote host")
            }
        }.padding(.horizontal,11).frame(height:25).background(Color.bar)
    }
}
struct Inspector:View{
    @EnvironmentObject var m:Studio
    func row(_ key:String,_ value:String)->some View{
        HStack(alignment:.firstTextBaseline,spacing:8){
            Text(key).font(.system(size:11)).foregroundStyle(Color.quiet).frame(width:68,alignment:.leading)
            Text(value).font(.mono(10.5)).foregroundStyle(Color.label).textSelection(.enabled).lineLimit(2).truncationMode(.middle).help(value)
            Spacer(minLength:0)
        }
    }
    var body:some View {
        VStack(alignment:.leading,spacing:9){
            HStack(spacing:6){
                Mark(size:13)
                Text("Session").font(.system(size:13,weight:.semibold))
                Spacer()
                Tool("xmark","Close inspector"){m.inspector=false}
            }
            row("Observer",m.automatic ? (m.helperReady ? "Running":"Not installed"):"Paused")
            if !ObserverFiles.remoteHost.isEmpty {row(ObserverFiles.remoteHostLabel,m.mirror ? m.network.capitalized:"Disabled")}
            if m.watching {
                row("Session",m.short.isEmpty ? m.displayedProfile:m.short+" · "+m.displayedProfile)
                if let s=m.current {
                    row("Model",s.model)
                    row("Directory",s.root.isEmpty ? "Waiting for project":(s.root as NSString).abbreviatingWithTildeInPath)
                    row("Outputs","\(m.media.count) saved · \(m.versions.count) earlier")
                }
                if let v=m.screen {row("File",v.output.path);row("Modified",Date(timeIntervalSince1970:v.output.time).formatted())}
            }
            Rule().padding(.vertical,2)
            SectionLabel("Activity")
            if m.recent.isEmpty {Text("Nothing recorded yet").foregroundStyle(Color.quiet).font(.system(size:11))}
            else {
                ScrollView{
                    LazyVStack(spacing:7){
                        ForEach(Array(m.recent.enumerated()),id:\.offset){_,e in
                            HStack(spacing:7){
                                Text(Date(timeIntervalSince1970:e.time),format:.dateTime.hour().minute().second()).foregroundStyle(Color.quiet).frame(width:74,alignment:.leading)
                                Text(e.label).foregroundStyle(e.bad ? Color.coral:Color.amber).frame(width:56,alignment:.leading)
                                Text(e.detail).foregroundStyle(Color.sub).lineLimit(1).truncationMode(.middle);Spacer(minLength:0)
                            }.font(.mono(10))
                        }
                    }
                }.frame(height:150)
            }
        }.padding(15).frame(width:350).background(Color.shell).foregroundStyle(Color.label).preferredColorScheme(.dark)
    }
}
