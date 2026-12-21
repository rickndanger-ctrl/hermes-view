import SwiftUI
import AppKit
import CryptoKit

// What a click on a project puts on the clipboard.
enum CommandMode:String,CaseIterable,Identifiable {
    case start,resume,chat
    var id:String {rawValue}
    var title:String {["start":"Start","resume":"Resume","chat":"In chat"][rawValue]!}
    var hint:String {
        switch self {
        case .start:return "Click a project to copy a command that starts Hermes there. Paste it in any terminal."
        case .resume:return "Click a project to copy a command that reopens its latest Hermes session."
        case .chat:return "Click a project to copy a line you can paste into a Hermes session that is already running."
        }
    }
}
func shellQuote(_ s:String,inner:Bool=false)->String {
    if s.range(of:"^[A-Za-z0-9_./+:@%-]+$",options:.regularExpression) != nil {return s}
    if inner {
        var t=s
        for c in ["\\","\"","$","`"] {t=t.replacingOccurrences(of:c,with:"\\"+c)}
        return "\""+t+"\""
    }
    return "'"+s.replacingOccurrences(of:"'",with:"'\\''")+"'"
}

struct SavedProject: Codable, Identifiable, Equatable {
    let path: String
    var name: String
    var engine: String
    var remote: Bool
    var lastOpened: Double
    var profile: String?
    var model: String?
    var pinned: Bool?
    var id: String { (remote ? "r:" : "l:") + path }
    var isPinned:Bool {pinned ?? false}
    var displayPath: String {
        path.hasPrefix(NSHomeDirectory()) ? "~"+path.dropFirst(NSHomeDirectory().count):path
    }
    var icon: String {
        switch engine {
        case "Unreal": return "cube.transparent"
        case "Godot": return "gamecontroller"
        case "Web": return "globe"
        case "Xcode": return "hammer"
        default: return "folder"
        }
    }
    private var hermes:String {
        let p=profile ?? ""
        return (p.isEmpty || p=="hermes" || p=="default") ? "hermes":"hermes --profile "+shellQuote(p)
    }
    // Home-relative paths are written as ~/… so the command stays short and still expands.
    private var shellPath:String {
        let home=NSHomeDirectory()
        if !remote,path.hasPrefix(home+"/") {return "~/"+shellQuote(String(path.dropFirst(home.count+1)))}
        return shellQuote(path,inner:remote)
    }
    // `pretty` is the short form shown in the list: it drops the remote PATH setup and shortens the chat path.
    func command(_ mode:CommandMode,pretty:Bool=false)->String {
        if mode == .chat {return "Work in \(pretty ? displayPath:path) from now on. Read the project there and pick up where it left off."}
        let tail=mode == .resume ? " --resume latest":""
        if remote {
            let host=ObserverFiles.remoteHost.isEmpty ? "<host>":ObserverFiles.remoteHost
            if pretty {return "ssh -t \(host) 'hermes --in \(shellPath)\(tail)'"}
            return "ssh -t \(host) 'PATH=\"$HOME/.local/bin:/opt/homebrew/bin:$PATH\" hermes --in \(shellPath)\(tail)'"
        }
        return "\(hermes) --in \(shellPath)\(tail)"
    }
    var thumbURL:URL {
        let h=SHA256.hash(data:Data(id.utf8)).prefix(8).map{String(format:"%02x",$0)}.joined()
        return ProjectStore.thumbs.appendingPathComponent(h+".jpg")
    }
}

enum ProjectStore {
    static let url = ObserverFiles.dir.appendingPathComponent("projects.json")
    static let thumbs = ObserverFiles.dir.appendingPathComponent("thumbs")
    static func order(_ items:[SavedProject])->[SavedProject] {
        items.sorted { $0.isPinned != $1.isPinned ? $0.isPinned : $0.lastOpened > $1.lastOpened }
    }
    static func load() -> [SavedProject] {
        guard let data = try? Data(contentsOf: url),
              let items = try? JSONDecoder().decode([SavedProject].self, from: data) else { return [] }
        return order(items)
    }
    static func save(_ items: [SavedProject]) {
        try? FileManager.default.createDirectory(at: ObserverFiles.dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(Array(items.prefix(80))) {
            try? data.write(to: url, options: .atomic)
        }
    }
}
@MainActor enum ProjectThumbs {
    static var cache=[String:NSImage]()
    static var stamped=[String:Date]()
    static func image(_ p:SavedProject)->NSImage? {
        if let i=cache[p.id] {return i}
        guard let i=NSImage(contentsOf:p.thumbURL) else{return nil}
        cache[p.id]=i;return i
    }
    static func store(_ image:NSImage,for p:SavedProject)->Bool {
        if let t=stamped[p.id],Date().timeIntervalSince(t)<20 {return false}
        guard let tiff=image.tiffRepresentation,let rep=NSBitmapImageRep(data:tiff),
              let jpg=rep.representation(using:.jpeg,properties:[.compressionFactor:0.8]) else{return false}
        try? FileManager.default.createDirectory(at:ProjectStore.thumbs,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        guard (try? jpg.write(to:p.thumbURL,options:.atomic)) != nil else{return false}
        stamped[p.id]=Date();cache[p.id]=image
        return true
    }
    static func forget(_ p:SavedProject){cache[p.id]=nil;stamped[p.id]=nil;try? FileManager.default.removeItem(at:p.thumbURL)}
}

@MainActor extension Studio {
    // Called whenever Hermes is seen working in a folder, so the list fills itself in.
    func rememberProject(path: String, name: String, engine: String, remote: Bool, profile: String = "", model: String = "") {
        let clean = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, clean != NSHomeDirectory(), clean != "/" else { return }
        var list = savedProjects
        let label = name.isEmpty ? (clean as NSString).lastPathComponent : name
        let now = Date().timeIntervalSince1970
        if let idx = list.firstIndex(where: { $0.path == clean && $0.remote == remote }) {
            list[idx].name = label
            if !engine.isEmpty { list[idx].engine = engine }
            if !profile.isEmpty { list[idx].profile = profile }
            if !model.isEmpty { list[idx].model = model }
            if now - list[idx].lastOpened > 60 { list[idx].lastOpened = now }
        } else {
            list.append(SavedProject(path: clean, name: label, engine: engine, remote: remote, lastOpened: now, profile: profile.isEmpty ? nil:profile, model: model.isEmpty ? nil:model))
        }
        list = ProjectStore.order(list)
        if list != savedProjects {
            savedProjects = list
            ProjectStore.save(list)
        }
    }
    func removeProject(_ p: SavedProject) {
        savedProjects.removeAll { $0.id == p.id }
        ProjectThumbs.forget(p)
        ProjectStore.save(savedProjects)
    }
    func togglePin(_ p: SavedProject) {
        guard let i=savedProjects.firstIndex(where:{$0.id==p.id}) else{return}
        savedProjects[i].pinned = !p.isPinned
        savedProjects = ProjectStore.order(savedProjects)
        ProjectStore.save(savedProjects)
    }
    func copyText(_ text:String,flash id:String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copiedProjectID = id
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { [weak self] in
            if self?.copiedProjectID == id { self?.copiedProjectID = "" }
        }
    }
    func copyProject(_ p: SavedProject,mode:CommandMode?=nil) {
        copyText(p.command(mode ?? commandMode),flash:p.id)
    }
    func isActive(_ p:SavedProject)->Bool { watching && current?.root == p.path && mini == p.remote }
    func watchProject(_ p: SavedProject) {
        showProjects = false
        if isActive(p) {return}
        mini = p.remote
        attach(path: p.path)
    }
    func startProject(_ p: SavedProject,resume:Bool) {
        showProjects = false
        launchTerminal(remote:p.remote,profile:p.remote ? "hermes":(p.profile ?? "hermes"),dir:p.path,resume:resume)
    }
    func addProjectFolder() {
        let window=terminal.win
        window?.level = .normal
        defer{window?.level=pinned ? .floating:.normal}
        let a=NSOpenPanel();a.canChooseDirectories=true;a.canChooseFiles=false;a.allowsMultipleSelection=true;a.prompt="Add"
        a.message="Choose project folders to keep in Hermes View"
        a.directoryURL=FileManager.default.homeDirectoryForCurrentUser
        guard a.runModal() == .OK else{return}
        for u in a.urls {rememberProject(path:u.path,name:"",engine:"",remote:false)}
    }
    func saveProjectThumb(_ image:NSImage) {
        guard let root=current?.root,let p=savedProjects.first(where:{$0.path==root && $0.remote==mini}) else{return}
        if ProjectThumbs.store(image,for:p) {thumbRev+=1}
    }
}

struct ProjectsView: View {
    @EnvironmentObject var m: Studio
    @State private var query=""
    @FocusState private var searching:Bool
    private var shown:[SavedProject] {
        let q=query.trimmingCharacters(in:.whitespaces).lowercased()
        if q.isEmpty {return m.savedProjects}
        return m.savedProjects.filter{$0.name.lowercased().contains(q) || $0.path.lowercased().contains(q) || $0.engine.lowercased().contains(q)}
    }
    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Rule()
            if m.savedProjects.isEmpty {empty}
            else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        HStack(spacing:6){
                            Image(systemName:"info.circle").font(.system(size:9.5))
                            Text(m.commandMode.hint).font(.system(size:10.5)).lineLimit(2)
                            Spacer(minLength:0)
                        }.foregroundStyle(Color.quiet).padding(.horizontal,14).padding(.top,9).padding(.bottom,5)
                        ForEach(shown) { p in
                            ProjectRow(p:p,rev:m.thumbRev).environmentObject(m)
                        }
                        if shown.isEmpty {
                            Text("No project matches “\(query)”").font(.system(size:12)).foregroundStyle(Color.sub).padding(.top,34)
                        }
                    }.padding(.bottom,8)
                }
            }
        }.background(Color.shell)
    }
    private var toolbar:some View {
        HStack(spacing: 8) {
            HStack(spacing:5){
                Image(systemName:"magnifyingglass").font(.system(size:10.5)).foregroundStyle(Color.quiet)
                TextField("Filter projects",text:$query).textFieldStyle(.plain).font(.system(size:11.5)).focused($searching)
                if !query.isEmpty {
                    Button{query=""}label:{Image(systemName:"xmark.circle.fill").font(.system(size:10)).foregroundStyle(Color.quiet)}.buttonStyle(.plain)
                }
            }.padding(.horizontal,8).frame(height:24)
                .background(Color.well,in:RoundedRectangle(cornerRadius:6))
                .overlay(RoundedRectangle(cornerRadius:6).strokeBorder(searching ? Color.amber.opacity(0.5):Color.line,lineWidth:searching ? 1:0.5))
            HStack(spacing:1){
                ForEach(CommandMode.allCases){mode in
                    let on=m.commandMode==mode
                    Button{m.commandMode=mode}label:{
                        Text(mode.title).font(.system(size:11,weight:on ? .semibold:.medium))
                            .foregroundStyle(on ? Color(hex:0x1A1300):Color.sub)
                            .padding(.horizontal,8).frame(height:20)
                            .background(on ? Color.amber:Color.clear,in:RoundedRectangle(cornerRadius:4.5))
                            .contentShape(Rectangle())
                    }.buttonStyle(.plain).help(mode.hint)
                }
            }.padding(2).background(Color.well,in:RoundedRectangle(cornerRadius:6.5))
                .overlay(RoundedRectangle(cornerRadius:6.5).strokeBorder(Color.line,lineWidth:0.5)).fixedSize()
            Button { m.addProjectFolder() } label: {Label("Add",systemImage:"plus")}
                .buttonStyle(Pill()).fixedSize().help("Add project folders")
        }
        .padding(.horizontal, 11).frame(height:40).background(Color.shell)
    }
    private var empty:some View {
        ZStack {
            Grid()
            VStack(spacing: 0) {
                Image(systemName: "square.stack.3d.up").font(.system(size: 26,weight:.light)).foregroundStyle(Color.amber)
                Text("No projects yet").font(.system(size: 15, weight: .semibold)).padding(.top,10)
                Text("Every folder Hermes works in is saved here on its own.\nYou can also add folders yourself, or drop one on this window.")
                    .font(.system(size: 12)).foregroundStyle(Color.sub).multilineTextAlignment(.center).lineSpacing(2).padding(.top,5)
                Button{m.addProjectFolder()}label:{Label("Add project folder",systemImage:"plus")}
                    .buttonStyle(Pill(kind:.solid,height:27)).padding(.top,14)
            }.padding(.horizontal,20)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct ProjectRow:View {
    @EnvironmentObject var m:Studio
    let p:SavedProject
    let rev:Int
    @State private var hover=false
    var body:some View {
        let active=m.isActive(p)
        let copied=m.copiedProjectID==p.id
        let missing = !p.remote && !FileManager.default.fileExists(atPath:p.path)
        HStack(spacing:11){
            thumb(active:active)
            VStack(alignment:.leading,spacing:4){
                HStack(spacing:6){
                    if p.isPinned {Image(systemName:"pin.fill").font(.system(size:8)).foregroundStyle(Color.amber).rotationEffect(.degrees(35))}
                    Text(p.name).font(.system(size:12.5,weight:.semibold)).foregroundStyle(missing ? Color.sub:Color.label).lineLimit(1)
                    if active {Tag(m.finished ? "Ended":"Live",m.finished ? .sub:.green)}
                    if !p.engine.isEmpty {Tag(p.engine)}
                    if p.remote {Tag(ObserverFiles.remoteHostLabel,.bronze)}
                    if let pr=p.profile,!pr.isEmpty,pr != "hermes",pr != "default",!p.remote {Tag(profileLabel(pr),.bronze)}
                    if missing {Tag("Missing",.coral)}
                    Spacer(minLength:0)
                }
                HStack(spacing:5){
                    if copied {
                        Image(systemName:"checkmark").font(.system(size:9,weight:.bold))
                        Text(m.commandMode == .chat ? "Copied. Paste it into your Hermes session.":"Copied. Paste it into your terminal.").font(.mono(10.5,.medium)).lineLimit(1)
                    }else{
                        Text(m.commandMode == .chat ? "›":"❯").font(.mono(10.5,.semibold)).foregroundStyle(Color.amber)
                        Text(p.command(m.commandMode,pretty:true)).font(.mono(10.5)).lineLimit(1).truncationMode(.middle)
                    }
                }.foregroundStyle(copied ? Color.green:Color.sub)
            }
            if hover {
                HStack(spacing:1){
                    Tool("terminal",m.commandMode == .resume ? "Resume in a new Terminal window":"Start Hermes here in a new Terminal window"){m.startProject(p,resume:m.commandMode == .resume)}.disabled(missing)
                    Tool("eye",active ? "Show live preview":"Watch this folder now",active){m.watchProject(p)}.disabled(missing)
                    Tool(p.isPinned ? "pin.slash":"pin",p.isPinned ? "Unpin":"Pin to top"){m.togglePin(p)}
                }.transition(.opacity)
            }else{
                Text(relativeAge(p.lastOpened)).font(.mono(10)).foregroundStyle(Color.quiet).fixedSize()
            }
        }
        .padding(.leading,14).padding(.trailing,10).frame(height:58)
        .background(copied ? Color.green.opacity(0.07):(hover ? Color.label.opacity(0.045):Color.clear))
        .overlay(alignment:.leading){if active {Color.amber.frame(width:2).padding(.vertical,9)}}
        .overlay(alignment:.bottom){Color.divider.opacity(0.6).frame(height:1).padding(.leading,89)}
        .contentShape(Rectangle())
        .onTapGesture{m.copyProject(p)}
        .onHover{h in withAnimation(.easeOut(duration:0.1)){hover=h}}
        .animation(.easeOut(duration:0.15),value:copied)
        .help(p.command(m.commandMode))
        .accessibilityElement(children:.combine).accessibilityAddTraits(.isButton)
        .accessibilityAction{m.copyProject(p)}
        .accessibilityLabel("\(p.name). Copy \(m.commandMode.title.lowercased()) command")
        .contextMenu{
            Button("Copy start command"){m.copyProject(p,mode:.start)}
            Button("Copy resume command"){m.copyProject(p,mode:.resume)}
            Button("Copy line for a running session"){m.copyProject(p,mode:.chat)}
            Button("Copy path"){m.copyText(p.path,flash:p.id)}
            Divider()
            Button("Start Hermes here in Terminal"){m.startProject(p,resume:false)}.disabled(missing)
            Button("Resume latest session in Terminal"){m.startProject(p,resume:true)}.disabled(missing)
            Button(active ? "Show live preview":"Watch this folder"){m.watchProject(p)}.disabled(missing)
            if !p.remote {Button("Show in Finder"){NSWorkspace.shared.open(URL(fileURLWithPath:p.path))}.disabled(missing)}
            Divider()
            Button(p.isPinned ? "Unpin":"Pin to top"){m.togglePin(p)}
            Button("Remove from list"){m.removeProject(p)}
        }
    }
    @ViewBuilder private func thumb(active:Bool)->some View {
        ZStack {
            Color.raised
            if let img=ProjectThumbs.image(p) {
                Image(nsImage:img).resizable().scaledToFill().frame(width:64,height:40).clipped()
            }else{
                Image(systemName:p.icon).font(.system(size:15,weight:.light)).foregroundStyle(active ? Color.amber:Color.quiet)
            }
        }.frame(width:64,height:40).clipShape(RoundedRectangle(cornerRadius:5))
            .overlay(RoundedRectangle(cornerRadius:5).strokeBorder(active ? Color.amber.opacity(0.7):Color.line,lineWidth:active ? 1:0.5))
            .id(rev)
    }
}
