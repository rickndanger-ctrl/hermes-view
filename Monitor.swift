import SwiftUI
import AppKit
import Foundation

let onMini = false

struct Session: Decodable, Identifiable, Equatable {
    let id, name, model, source, root: String
    let time, start: Double
    let ended, mini: Bool
    let count: Int
    var key:String { (mini ? "mini:" : "mac:")+id }
    var label:String { mini ? ObserverFiles.remoteHostLabel : "This Mac" }
    var date:Date { Date(timeIntervalSince1970:time) }
    var short:String { String(id.replacingOccurrences(of:"local-",with:"").suffix(6)) }
    var live:Bool { !ended && Date().timeIntervalSince(date)<180 }
}
struct LogEntry: Decodable, Equatable {
    let time:Double
    let label,detail:String
    let bad:Bool
}
struct Output: Decodable, Identifiable, Equatable {
    let path,kind,version:String
    let time:Double
    var id:String { path+"|"+version }
    var name:String { (path as NSString).lastPathComponent }
    var icon:String {
        ["Canvas":"gearshape.2","Web":"globe","Capture":"camera","Video":"film","Image":"photo","Godot":"gamecontroller","Unreal":"cube.transparent","Xcode":"hammer","App":"app.dashed"] [kind] ?? "chevron.left.forwardslash.chevron.right"
    }
}
struct Change:Decodable,Equatable {
    let path:String
    let size:Int
    let time:Double
}
struct Milestone:Decodable,Equatable {let label,text:String}
struct Recovery:Decodable,Equatable {
    let phase,detail:String
    let at:Double
    var working:Bool {phase=="diagnosing" || phase=="restarting"}
    var title:String {["diagnosing":"Repair agent is working","restarting":"Restarting Hermes","restarted":"Recovered","blocked":"Repair needs you","failed":"Restart failed","gave_up":"Repair needs you","healthy":"Checked"][phase] ?? "Repair"}
}
struct Health:Decodable,Equatable {
    let state,detail,waiting:String
    let idle:Int
    var auto,screen:Bool?
    var recovery:Recovery?
    // The idle counter changes on every poll. Leaving it out of equality keeps the window from redrawing each time.
    static func ==(a:Health,b:Health)->Bool {a.state==b.state && a.detail==b.detail && a.waiting==b.waiting && a.auto==b.auto && a.screen==b.screen && a.recovery==b.recovery}
    var ok:Bool {state=="ok"}
    var title:String {["server_down":"Model server down","crashed":"Hermes stopped","stalled":"Session stalled","looping":"Stuck in a loop"][state] ?? "Needs attention"}
}
struct Reply:Decodable {
    var world:WorldFrame?
    var worldState:String?
    var edit:SourceEdit?
    var changes:[Change]?
    var milestones:[Milestone]?
    var health:Health?
    var engine,scene:String?
    var ready:Bool?
    let version:String
    var error,warning,chosen,code:String?
    var identity:String?
    var choices:[String]?
    var movieSize:Int64?
    var thumbs:[String:Data]?
    var thread:Session?
    var events:[LogEntry]?
    var files:[Output]?
    var bundle:[String:Data]?
    var launched:Bool?
}
struct Request:Encodable {
    var mini:Bool
    var geometry=""
    var metadataOnly=false
    var version="",id="",folder="",file="",seen="",showing="",launch="",expected=""
    var directIQ4=false
    var flavor="hermes",toy=false
    var tag="",stream="",oldRoot=""
    var recover="",capture=""
    var thumbs=[String]()
}
enum Bridge {
    static let localReader=ReaderChannel(remote:false)
    static let miniReader=ReaderChannel(remote:true)
    static func read(_ request:Request, movie:URL?=nil) throws -> Reply {
        if movie == nil && request.launch.isEmpty {
            return try (request.mini ? miniReader:localReader).read(request)
        }
        let script=try Data(contentsOf:Bundle.main.url(forResource:"bridge",withExtension:"py")!)
        let payload=try JSONEncoder().encode(request).base64EncodedString()
        var bytes=Data("import json,base64\nREQUEST=json.loads(base64.b64decode('\(payload)'))\n".utf8)
        bytes.append(script)
        let p=Process(), input=Pipe(), output=Pipe()
        let remoteHost = ObserverFiles.remoteHost
        if request.mini && remoteHost.isEmpty { throw URLError(.cannotFindHost) }
        p.executableURL=URL(fileURLWithPath:request.mini ? "/usr/bin/ssh":"/usr/bin/python3")
        p.arguments=request.mini ? ["-T","-oBatchMode=yes","-oStrictHostKeyChecking=yes","-oConnectTimeout=4","-oServerAliveInterval=5","-oServerAliveCountMax=2","-oClearAllForwardings=yes","-oForwardAgent=no",remoteHost,"/usr/bin/python3 -I -B -"] : ["-I","-B","-"]
        p.standardInput=input; p.standardOutput=output; p.standardError=FileHandle.nullDevice
        var target:FileHandle?
        if let movie {
            FileManager.default.createFile(atPath:movie.path,contents:nil)
            target=try FileHandle(forWritingTo:movie)
            p.standardOutput=target
        }
        defer {try? target?.close()}
        try p.run()
        do { try input.fileHandleForWriting.write(contentsOf:bytes) } catch {}
        try? input.fileHandleForWriting.close()
        let result=movie==nil ? output.fileHandleForReading.readDataToEndOfFile():Data()
        p.waitUntilExit()
        guard p.terminationStatus==0 else {throw CocoaError(.fileReadNoSuchFile)}
        if movie != nil {return Reply(version:"")}
        return try JSONDecoder().decode(Reply.self,from:result)
    }
}
struct Display {
    var output:Output
    var root:String
    var code:String?
    var bundle:[String:Data]
    var fileURL:URL
    var uid=UUID()
}
import ImageIO

@MainActor final class Studio:ObservableObject {
    @Published var mini=false
    @Published var flavor="hermes"
    @Published var automatic = !ObserverFiles.exists("paused")
    @Published var mirror = !ObserverFiles.exists("local-only") && !ObserverFiles.remoteHost.isEmpty
    @Published var ueSnapEnabled = ObserverFiles.loadConfig().ueSnapEnabled
    @Published var followTerminal=true
    @Published var attachedByWatcher=false
    @Published var helperReady=false
    @Published var running=[RunningThread]()
    @Published var recent=[LogEntry]()
    @Published var changes=[Change]()
    @Published var milestones=[Milestone]()
    @Published var health:Health?
    @Published var autoRecover=ObserverFiles.loadConfig().autoRecover ?? true
    @Published var repairAsked=Date.distantPast
    @Published var phoneSheet=false
    @Published var engine=""
    @Published var scene=""
    @Published var ready=false
    @Published var testing=false
    @Published var testNote=""
    @Published var overview=false
    @Published var showProjects=false
    @Published var savedProjects:[SavedProject]=ProjectStore.load()
    @Published var copiedProjectID=""
    @Published var thumbRev=0
    @Published var commandMode=CommandMode(rawValue:UserDefaults.standard.string(forKey:"commandMode") ?? "") ?? .start {
        didSet{UserDefaults.standard.set(commandMode.rawValue,forKey:"commandMode")}
    }
    @Published var world:WorldFrame?
    @Published var sourceEdit:SourceEdit?
    @Published var previousWorlds=[WorldFrame]()
    @Published var worldPending=false
    @Published var showMedia=false
    @Published var worldDelta=""
    var highlights=Set<String>()
    var hasReport:Bool {current != nil && (!changes.isEmpty || !milestones.isEmpty || !engine.isEmpty)}
    var requestedID=""
    var reviewing:Bool {!following && screen?.output.id==requestedID && screen != nil}
    @Published var finished=false
    @Published var disconnected=false
    @Published var network="off"
    @Published var inspector=false
    @Published var focusMode=false
    @Published var lastSync:Date?
    var lastRead=Date.distantPast
    var lastTarget=""
    @Published var toy=false
    @Published var watching=false
    @Published var docked=UserDefaults.standard.object(forKey:"dockToTerminal") as? Bool ?? true {
        didSet{UserDefaults.standard.set(docked,forKey:"dockToTerminal")}
    }
    @Published var pinned=UserDefaults.standard.object(forKey:"stayAbove") as? Bool ?? true {
        didSet{UserDefaults.standard.set(pinned,forKey:"stayAbove")}
    }
    @Published var following=true
    @Published var warning=""
    @Published var current:Session?
    @Published var choices=[String]()
    @Published var files=[Output]()
    @Published var screen:Display?
    @Published var threadID=""
    var busy=false
    @Published var activity=""
    @Published var marker=""
    @Published var thumbs=[String:NSImage]()
    @Published var versions=[Display]()
    @Published var folder=""
    var terminal=Dock()
    var timer:Timer?
    var live:Display?
    var rev=0
    var requested=""
    var started=Date()
    var last=Date.distantPast
    var wanted=Set<String>(),tried=Set<String>()
    var media:[Output] { files.filter{["Image","Web","Video","Canvas"].contains($0.kind)} }
    var strip:[Output] { (media+versions.map(\.output)).sorted{$0.time==$1.time ? $0.path<$1.path:$0.time<$1.time} }
    var app:Output? {files.last{$0.kind=="App"} ?? files.last{$0.kind=="Godot"} ?? files.last{$0.kind=="Xcode"}}
    var game:Output? {files.last{$0.kind=="Godot"}}
    var short:String {String(threadID.replacingOccurrences(of:"local-",with:"").prefix(8))}
    var source:String { mini ? "\(ObserverFiles.remoteHostLabel) · \(profileLabel(flavor))" : "This Mac" }
    var remoteDir:String {"/private/tmp/hermes-view-"+marker}
    let temp=FileManager.default.temporaryDirectory.appendingPathComponent("HermesView-"+UUID().uuidString)
    var rootURL:URL {URL(fileURLWithPath:current?.root ?? "")}
    func prepare(_ w:NSWindow){
        signal(SIGPIPE,SIG_IGN)
        terminal.win=w;w.level=pinned ? .floating:.normal
        guard timer==nil else{return}
        w.isMovableByWindowBackground=true;w.backgroundColor=NSColor(hex:0x11100D)
        w.titleVisibility = .hidden
        w.collectionBehavior.insert(.fullScreenAuxiliary)
        w.collectionBehavior.insert(.moveToActiveSpace)
        try? FileManager.default.createDirectory(at:temp,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        timer=Timer.scheduledTimer(withTimeInterval:0.32,repeats:true){[weak self] _ in Task{@MainActor in self?.tick()}}
        let args=CommandLine.arguments
        if args.contains("--projects") {showProjects=true}
        if args.contains("--remote") && !ObserverFiles.remoteHost.isEmpty {mini=true;flavor="hermes"}
        if args.contains("--phone") {phoneSheet=true;PhoneAccess.shared.start()}
        if let i=args.firstIndex(of:"--watch"),i+1<args.count {attach(id:args[i+1])}
        else if let i=args.firstIndex(of:"--folder"),i+1<args.count {attach(path:args[i+1])}
        else if args.contains("--start"){launchTerminal()}
        else if args.contains("--attach"){attach()}
        else {scan(force:true)}
    }
    func tick(){
        scan()
        guard watching,!finished else{return}
        if docked && !toy && folder.isEmpty {terminal.follow()}
        if !busy && Date().timeIntervalSince(last) > (mini ? 1.65:0.82) {poll()}
    }
    func attach(id:String="",path:String="",tag:String="",directToy:Bool=false,byWatcher:Bool=false){
        reset()
        attachedByWatcher=byWatcher
        followTerminal=byWatcher || !tag.isEmpty
        toy=directToy;marker=tag;threadID=id;folder=path;watching=true;started=Date()
        terminal.connect(new:!tag.isEmpty)
        poll()
    }
    func reset(){
        resetWorld()
        if watching {clearSnapshots()}
        changes=[];milestones=[];health=nil;engine="";scene="";ready=false;testNote="";overview=false
        finished=false;disconnected=false;attachedByWatcher=false;recent=[];lastSync=nil;focusMode=false
        rev+=1; toy=false;watching=false;busy=false;current=nil;screen=nil;files=[];live=nil;warning="";choices=[];threadID="";folder="";marker="";activity="";following=true;requested="";versions=[];thumbs=[:];wanted=[];tried=[]
        terminal.detach()
    }
    func launchTerminal(remote:Bool?=nil,profile:String?=nil,dir:String?=nil,resume:Bool=false){
        let old=(mini,flavor,rev)
        if let remote {mini=remote}
        if let profile {flavor=profile}
        defer {if old.2==rev {mini=old.0;flavor=old.1}}

        if !mini {flavor = profile ?? "hermes"}
        let t=UUID().uuidString.lowercased().replacingOccurrences(of:"-",with:"")
        let u=temp.appendingPathComponent("Hermes-"+String(t.prefix(7))+".command")
        let cmd="""
        umask 077
        d=/private/tmp/hermes-view-\(t)
        mkdir -m 700 "$d" || exit 1
        export TMPDIR="$d/" PATH="/opt/homebrew/bin:$HOME/.local/bin:/usr/local/bin:$PATH"
        trap 'rmdir "$d" 2>/dev/null || true' EXIT
        """
        var entry = (flavor == "hermes" || flavor.isEmpty) ? "hermes" : "hermes --profile '\(flavor)'"
        var tail = ""
        if let dir,!dir.isEmpty {tail = " --in "+shellQuote(dir)+(resume ? " --resume latest":"")}
        entry += tail
        // A profile kept outside ~/.hermes is started through its own data folder (looked up on the machine that runs it).
        let named = !(flavor == "hermes" || flavor.isEmpty) && flavor.range(of:"^[A-Za-z0-9._-]{1,64}$",options:.regularExpression) != nil
        let lookup = named ? """
        HV_HOME=$(/usr/bin/python3 -I -c 'import json,os,sys;print(json.load(open(os.path.expanduser("~/Library/Application Support/Hermes View/homes.json"))).get(sys.argv[1],""))' \(flavor) 2>/dev/null)
        if [ -n "$HV_HOME" ] && [ ! -d "$HOME/.hermes/profiles/\(flavor)" ]; then HV_CMD="HERMES_HOME=$(printf %q "$HV_HOME") hermes"\(shellQuote(tail)); fi
        """ : ""
        // Run inside tmux (or the built-in screen) so phone access can attach to the same terminal.
        let name="hv-"+String(t.prefix(7))
        let wrapped="""
        HV_CMD=\(shellQuote(entry))
        \(lookup)
        HV_CONF="$HOME/Applications/Hermes View.app/Contents/Resources/tmux.conf"
        if command -v tmux >/dev/null 2>&1; then
          hv_conf=(); [ -f "$HV_CONF" ] && hv_conf=(-f "$HV_CONF")
          tmux -L hermesview "${hv_conf[@]}" new-session -A -s \(name) -e TMPDIR="$TMPDIR" -e PATH="$PATH" "$HV_CMD"
        else
          /usr/bin/screen -S \(name) -T xterm-256color /bin/zsh -f -c "$HV_CMD"
        fi
        """
        let runBody = cmd + "\n\(wrapped)\n"
        let host = ObserverFiles.remoteHost
        if mini && host.isEmpty { warning="Configure a remote SSH host first."; return }
        let shell="#!/bin/zsh -f\n"+(mini ? "exec /usr/bin/ssh -tt -o BatchMode=yes -o StrictHostKeyChecking=yes \(host) '"+runBody.replacingOccurrences(of:"'",with:"'\\''")+"'":runBody)+"\n"
        do {
            try shell.write(to:u,atomically:true,encoding:.utf8)
            try FileManager.default.setAttributes([.posixPermissions:0o700],ofItemAtPath:u.path)
            attach(tag:t)
            NSWorkspace.shared.open([u],withApplicationAt:URL(fileURLWithPath:"/System/Applications/Utilities/Terminal.app"),configuration:NSWorkspace.OpenConfiguration()){[weak self] _,err in
                if err != nil {Task{@MainActor in self?.warning="Could not open Terminal."}}
            }
        }catch{warning="Could not create a private Terminal launcher."}
    }
    func folderPanel() {
        let window=terminal.win
        window?.level = .normal
        defer{window?.level=pinned ? .floating:.normal}
        if mini {
            let a=NSAlert();a.messageText="Watch a folder on \(ObserverFiles.remoteHostLabel)";a.informativeText="Enter a path under your home directory (e.g. ~/Developer/MyProject)."
            let t=NSTextField(frame:NSRect(x:0,y:0,width:320,height:25))
            a.accessoryView=t;a.addButton(withTitle:"Watch");a.addButton(withTitle:"Cancel")
            a.window.initialFirstResponder=t
            if a.runModal() == .alertFirstButtonReturn,!t.stringValue.isEmpty {attach(path:t.stringValue)}
        }else{
            let a=NSOpenPanel();a.canChooseDirectories=true;a.canChooseFiles=false;a.prompt="Watch"
            a.directoryURL=FileManager.default.homeDirectoryForCurrentUser
            if a.runModal() == .OK,let u=a.url {attach(path:u.path)}
        }
    }
    func configureRemoteHost() {
        let window=terminal.win
        window?.level = .normal
        defer{window?.level=pinned ? .floating:.normal}
        let a=NSAlert()
        a.messageText="Configure Remote SSH Host"
        a.informativeText="Optional SSH alias from ~/.ssh/config (e.g. build-mac) to mirror remote Hermes sessions. Leave blank for local-only."
        let t=NSTextField(frame:NSRect(x:0,y:0,width:320,height:25))
        t.stringValue=ObserverFiles.remoteHost
        a.accessoryView=t;a.addButton(withTitle:"Save");a.addButton(withTitle:"Cancel")
        a.window.initialFirstResponder=t
        guard a.runModal() == .alertFirstButtonReturn else { return }
        var cfg=ObserverFiles.loadConfig()
        cfg.remoteHost=t.stringValue.trimmingCharacters(in:.whitespacesAndNewlines)
        do {
            try ObserverFiles.saveConfig(cfg)
            setRemote(!cfg.remoteHost.isEmpty)
        } catch { warning="Could not save remote host settings." }
    }
    func setUESnap(_ enabled:Bool) {
        var cfg=ObserverFiles.loadConfig()
        cfg.ueSnapEnabled=enabled
        do {
            try ObserverFiles.saveConfig(cfg)
            ueSnapEnabled=enabled
        } catch { warning="Could not save Unreal snapshot setting." }
    }
    /// Ask the machine that hosts the session to repair it, switch automatic repair, or request window capture.
    func control(recover:String="",capture:String=""){
        var q=Request(mini:mini,metadataOnly:true,id:threadID,flavor:flavor)
        q.recover=recover;q.capture=capture
        if recover=="auto-on" || recover=="auto-off" {autoRecover=recover=="auto-on"}
        if recover=="run" {repairAsked=Date()}
        Task {
            let r=await Task.detached(priority:.utility){try? Bridge.read(q)}.value
            if r==nil || r?.error != nil {warning="Couldn’t reach \(mini ? ObserverFiles.remoteHostLabel:"the reader") for that."}
        }
    }
    func enterID(){
        let window=terminal.win
        window?.level = .normal
        defer{window?.level=pinned ? .floating:.normal}
        let a=NSAlert();a.messageText="Attach by Hermes session ID";a.informativeText="Paste the full session ID from the \(source) terminal."
        let t=NSTextField(frame:NSRect(x:0,y:0,width:344,height:25))
        a.accessoryView=t;a.addButton(withTitle:"Attach");a.addButton(withTitle:"Cancel")
        a.window.initialFirstResponder=t
        if a.runModal() == .alertFirstButtonReturn,!t.stringValue.isEmpty {attach(id:t.stringValue.trimmingCharacters(in:.whitespacesAndNewlines))}
    }
    func select(_ f:Output?) {
        if f != nil {showMedia=true}
        overview=false;requestedID=f?.id ?? ""
        following=f==nil;requested=f?.path ?? ""
        if f==nil && followTerminal && automatic {scan(force:true)}
        if let f,let prev=versions.first(where:{$0.output==f}){screen=prev;return}
        if let f,let live,live.output==f {screen=live;return}
        if finished {finished=false;attachedByWatcher=false;followTerminal=false}
        last = .distantPast
        if !busy {poll()}
    }
    func step(_ n:Int){
        let all=strip
        if let i=all.firstIndex(where:{$0==screen?.output}),all.indices.contains(i+n){ select(all[i+n]) }
    }
    func thumbnail(_ f:Output){
        if f.kind != "Image" || thumbs[f.id] != nil {return}
        if mini {if !tried.contains(f.id){wanted.insert(f.path)};return}
        let url=versions.first(where:{$0.output==f})?.fileURL ?? rootURL.appendingPathComponent(f.path),generation=rev
        Task {
            let image=await Task.detached(priority:.utility){Self.makeThumbnail(url)}.value
            if let image,generation==rev {thumbs[f.id]=image}
        }
    }
    nonisolated static func makeThumbnail(_ u:URL)->NSImage?{
        guard let s=CGImageSourceCreateWithURL(u as CFURL,nil) else{return nil}
        return scaledThumbnail(s)
    }
    nonisolated static func scaledThumbnail(_ s:CGImageSource)->NSImage?{
        if let cg=CGImageSourceCreateThumbnailAtIndex(s,0,[kCGImageSourceCreateThumbnailFromImageAlways:true,kCGImageSourceCreateThumbnailWithTransform:true,kCGImageSourceThumbnailMaxPixelSize:164] as CFDictionary) {
            return NSImage(cgImage:cg,size:.zero)
        }
        return nil
    }
    func discard(_ d:Display) {
        if d.fileURL.deletingLastPathComponent().standardizedFileURL.path==temp.standardizedFileURL.path {
            try? FileManager.default.removeItem(at:d.fileURL)
        }
    }
    func clearSnapshots(){
        for v in versions {discard(v)}
        if let live {discard(live)}
        if let screen {discard(screen)}
    }
    func trim(){
        while versions.count>40 || versions.reduce(0,{$0+$1.bundle.values.reduce(0,{$0+$1.count})})>48000000 {
            let k=versions.firstIndex(where:{$0.uid != screen?.uid}) ?? 0
            let drop=versions.remove(at:k)
            if drop.uid != live?.uid && drop.uid != screen?.uid {discard(drop)}
        }
        let ids=Set(media.map(\.id)+versions.map{$0.output.id})
        if thumbs.count>ids.count || thumbs.count>180 {
            let keep=Set(strip.suffix(160).map(\.id)+[screen?.output.id ?? ""])
            thumbs=thumbs.filter{ids.contains($0.key) && (thumbs.count<=180 || keep.contains($0.key))}
        }
        tried.formIntersection(ids)
    }
    func poll(){
        guard watching,!busy else{return}
        busy=true;last=Date()
        let gen=rev
        var q=Request(mini:mini,id:threadID,folder:folder,file:following ? "":requested,seen:live?.output.version ?? "",showing:live?.output.path ?? "",tag:marker,oldRoot:live?.root ?? "")
        q.flavor=flavor;q.toy=toy;q.geometry=world?.version ?? "";q.metadataOnly=reviewing
        q.thumbs=Array(wanted.prefix(8));wanted.subtract(q.thumbs)
        let req=q
        Task {
            let r=await Task.detached(priority:.utility){try? Bridge.read(req)}.value
            guard gen==rev else{return}
            defer{busy=false}
            guard let r,r.error==nil else {disconnected=true;warning=mini ? "Couldn’t reach \(ObserverFiles.remoteHostLabel). Retrying…":"Waiting for a readable project…";return}
            if disconnected {disconnected=false}
            if lastSync==nil || Date().timeIntervalSince(lastSync!)>4 {lastSync=Date()}
            if warning != (r.warning ?? "") {warning=r.warning ?? ""}
            if let sid=r.identity,!sid.isEmpty,threadID != sid {
                if !threadID.isEmpty {clearSnapshots();screen=nil;live=nil;files=[];versions=[];thumbs=[:];following=true;requested=""}
                threadID=sid
            }
            if choices != (r.choices ?? []) {choices=r.choices ?? []}
            guard let s=r.thread else {return}
            if current?.root != s.root {resetWorld();clearSnapshots();screen=nil;live=nil;versions=[];thumbs=[:];requested="";following=true;wanted=[];tried=[];overview=false}
            receiveWorld(r)
            if changes != (r.changes ?? []) {changes=r.changes ?? []}
            if milestones != (r.milestones ?? []) {milestones=r.milestones ?? []}
            if health != r.health {health=r.health}
            if let a=r.health?.auto,a != autoRecover {autoRecover=a}
            if engine != (r.engine ?? "") {engine=r.engine ?? ""}
            if scene != (r.scene ?? "") {scene=r.scene ?? ""}
            if ready != (r.ready ?? false) {ready=r.ready ?? false}
            if current != s {
                current=s
                rememberProject(path:s.root,name:s.name,engine:engine,remote:mini,profile:folder.isEmpty && !toy ? flavor:"",model:s.model)
            }
            if recent != (r.events ?? []) {recent=r.events ?? []}
            if let e=r.events?.first,activity != e.label+" · "+e.detail {activity=e.label+" · "+e.detail}
            let a=r.files ?? []
            if files != a {
                files=a
                if reviewing,let v=screen,!a.contains(v.output),["Image","Web"].contains(v.output.kind),!versions.contains(where:{$0.output==v.output}) {versions.append(v)}
                trim()
            }
            for path in req.thumbs {
                guard let f=a.first(where:{$0.path==path}) else{continue}
                tried.insert(f.id)
                if let d=r.thumbs?[path],let data=CGImageSourceCreateWithData(d as CFData,nil),let thumb=Self.scaledThumbnail(data){
                    thumbs[f.id]=thumb
                }
            }
            if req.metadataOnly || reviewing {return}
            guard let f=a.first(where:{$0.path==r.chosen}),["Video","Image","Web","Canvas"].contains(f.kind) else{
                if screen != nil && warning.isEmpty {warning="File removed or rebuilding. Last preview retained."}
                return
            }
            if !following && requested != f.path {
                if !a.contains(where:{$0.path==requested && $0.kind != "Python"}) {following=true;requested=""}
                return
            }
            if req.file != (following ? "":requested){return}
            if live?.output==f,let live {if screen?.uid != live.uid {screen=live};if !following {requestedID=f.id};return}
            var url=rootURL.appendingPathComponent(f.path)
            let privateURL=temp.appendingPathComponent(UUID().uuidString+"."+url.pathExtension)
            do {
                if mini && f.kind=="Video" {
                    guard let count=r.movieSize,count>0 else{return}
                    let free=(try? temp.resourceValues(forKeys:[.volumeAvailableCapacityKey]).volumeAvailableCapacity) ?? 0
                    guard count<free/2 else{warning="Not enough free space for the movie.";return}
                    var video=req;video.file=f.path;video.expected=url.path;video.stream=f.version
                    let download=video
                    activity="Loading video from \(ObserverFiles.remoteHostLabel)…"
                    _=try await Task.detached(priority:.utility){try Bridge.read(download,movie:privateURL)}.value
                    guard gen==rev,(try? privateURL.resourceValues(forKeys:[.fileSizeKey]).fileSize)==Int(count) else {try? FileManager.default.removeItem(at:privateURL);return}
                    url=privateURL
                } else if f.kind=="Image" {
                    if mini {
                        guard let b=r.bundle?[f.name] else{return}
                        try b.write(to:privateURL,options:.atomic)
                    }else{try FileManager.default.copyItem(at:url,to:privateURL)}
                    guard (try? privateURL.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? 0) != 0, NSImage(contentsOf:privateURL) != nil else{
                        try? FileManager.default.removeItem(at:privateURL)
                        warning="Saving image. Keeping the previous preview."
                        return
                    }
                    url=privateURL
                }
            } catch {
                try? FileManager.default.removeItem(at:privateURL)
                if gen==rev {warning="Waiting for the file to finish writing…"}
                return
            }
            guard gen==rev,req.file==(following ? "":requested) else{try? FileManager.default.removeItem(at:privateURL);return}
            if let old=live,old.output.path==f.path,old.output.version != f.version,["Image","Web"].contains(f.kind),!versions.contains(where:{$0.output==old.output}) {
                versions.append(old)
                if old.output.kind=="Image" {thumbs[old.output.id]=Self.makeThumbnail(old.fileURL)}
            } else if let old=live,!versions.contains(where:{$0.output==old.output}) {
                discard(old)
            }
            let next=Display(output:f,root:s.root,bundle:["Web","Canvas"].contains(f.kind) ? (r.bundle ?? [:]):[:],fileURL:url)
            if f.kind=="Image" && thumbs[f.id]==nil {thumbs[f.id]=Self.makeThumbnail(url)}
            if !following {requestedID=f.id}
            live=next;screen=next;trim()
            if let t=thumbs[f.id] {saveProjectThumb(t)}
        }
    }
    func open(_ f:Output){
        guard let s=current else{return}
        if ["Web","Canvas"].contains(f.kind),let v=screen {PlayerWindow.show(v,title:s.name);return}
        let u=rootURL.appendingPathComponent(f.path)
        if ["App","Godot"].contains(f.kind) {
            let window=terminal.win
            window?.level = .normal
            defer{window?.level=pinned ? .floating:.normal}
            let a=NSAlert();a.messageText="Run on "+source+"?";a.informativeText=u.path+"\nOnly run projects you trust."
            a.addButton(withTitle:"Run");a.addButton(withTitle:"Cancel")
            guard a.runModal() == .alertFirstButtonReturn else{return}
            if mini {
                let q=Request(mini:true,id:threadID,folder:folder,file:f.path,launch:f.path,expected:u.path,flavor:flavor)
                Task {let ok=await Task.detached{(try? Bridge.read(q))?.launched==true}.value
                    if !ok {warning="Couldn’t launch on \(ObserverFiles.remoteHostLabel)."}}
                return
            }
        }
        let path=["Image","Video"].contains(f.kind) ? screen?.fileURL ?? u:u
        if f.kind=="Godot",FileManager.default.fileExists(atPath:"/Applications/Godot.app"){
            let c=NSWorkspace.OpenConfiguration()
            c.createsNewApplicationInstance=true;c.arguments=["--path",u.deletingLastPathComponent().path]
            NSWorkspace.shared.openApplication(at:URL(fileURLWithPath:"/Applications/Godot.app"),configuration:c){[weak self] _,error in
                if error != nil {Task{@MainActor in self?.warning="Godot could not launch the project."}}
            }
        } else if !NSWorkspace.shared.open(path){warning="No compatible Mac app found."}
    }
}
