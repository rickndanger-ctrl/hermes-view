import Foundation
import AppKit

let localMachineName:String = {
    let raw = (Host.current().localizedName ?? ProcessInfo.processInfo.hostName).trimmingCharacters(in: .whitespacesAndNewlines)
    return raw.isEmpty ? "This Mac" : raw
}()
let localIsMacMini:Bool = localMachineName.lowercased().contains("mini")

struct RunningThread:Decodable,Equatable,Identifiable {
    let id,profile:String
    let started,changed:Double
    let remote:Bool
    var key:String {"\(remote)/\(profile)/\(id)"}
    var name:String {profileLabel(profile)}
    var code:String {String(id.replacingOccurrences(of:"local-",with:"").prefix(8))}
    var host:String {remote ? ObserverFiles.remoteHostLabel : localMachineName}
}
struct ObserverState:Decodable {
    let target:RunningThread?
    let local,remote:[RunningThread]
    let network:String
    let paused:Bool
    let at:Double
}
func profileLabel(_ profile:String)->String {
    if profile == "hermes" || profile == "default" || profile.isEmpty { return "Hermes" }
    return profile.replacingOccurrences(of:"-",with:" ").replacingOccurrences(of:"_",with:" ").capitalized
}
struct HVConfig:Codable {
    var remoteHost:String = ""
    var ueSnapEnabled:Bool = true
    var ueSnapCooldownMinutes:Int = 45
    var autoRecover:Bool?
    var captureEnabled:Bool?
    var recoverAgent:String?
}
enum ObserverFiles {
    static let dir=FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Hermes View")
    static let configURL=dir.appendingPathComponent("config.json")
    static func exists(_ name:String)->Bool {FileManager.default.fileExists(atPath:dir.appendingPathComponent(name).path)}
    static func mark(_ name:String,_ set:Bool)throws {
        let f=dir.appendingPathComponent(name)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        if set {try Data().write(to:f,options:.atomic)}
        else if exists(name) {try FileManager.default.removeItem(at:f)}
    }
    static func loadConfig()->HVConfig {
        var cfg = (try? JSONDecoder().decode(HVConfig.self, from: Data(contentsOf: configURL))) ?? HVConfig()
        if let env = ProcessInfo.processInfo.environment["HERMES_VIEW_REMOTE_HOST"], !env.isEmpty {
            cfg.remoteHost = env
        }
        return cfg
    }
    static func saveConfig(_ cfg:HVConfig) throws {
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(cfg).write(to:configURL, options:.atomic)
    }
    static var remoteHost:String {
        loadConfig().remoteHost.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    static var remoteHostLabel:String {
        let h = remoteHost
        return h.isEmpty ? "Remote" : h
    }
    static func discoveredProfiles()->[String] {
        var list = ["hermes"]
        let pdir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".hermes/profiles")
        if let items = try? FileManager.default.contentsOfDirectory(at: pdir, includingPropertiesForKeys: nil) {
            for u in items.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                if FileManager.default.fileExists(atPath: u.appendingPathComponent("state.db").path) {
                    list.append(u.lastPathComponent)
                }
            }
        }
        // Hermes homes the observer found outside ~/.hermes.
        let homes = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Hermes View/homes.json")
        if let d = try? Data(contentsOf: homes), let m = try? JSONSerialization.jsonObject(with: d) as? [String:String] {
            for k in m.keys.sorted() where !list.contains(k) { list.append(k) }
        }
        return list
    }
}
@MainActor extension Studio {
    var displayedProfile:String {
        if !folder.isEmpty {return "Project folder"}
        if toy {return "Canvas preview"}
        return profileLabel(flavor)
    }
    var machine:String {
        return mini ? ObserverFiles.remoteHostLabel : localMachineName
    }
    var stateText:String {
        if !watching {return !automatic ? "Paused":(helperReady ? "Standby":"Manual")}
        if finished {return "Ended"}
        if disconnected {return "Retrying"}
        if !following {return "Review"}
        if current==nil {return "Connecting"}
        if let h=health,!h.ok {return "Stalled"}
        return "Live"
    }
    var summary:String {
        if !watching {return automatic && helperReady ? "Watching for Hermes":"Manual connection"}
        if finished {return "Terminal closed · preview retained"}
        if disconnected {return "Connection interrupted"}
        if !folder.isEmpty {return current==nil ? "Opening folder":"Watching "+rootURL.lastPathComponent}
        if toy {return "Interactive canvas"}
        if !following,let v=screen {return "Reviewing "+v.output.name}
        if let c=changes.first,c.time > (recent.first?.time ?? .zero),c.time >= (current?.start ?? 0),c.time >= (screen?.output.time ?? 0) {
            return "Saved · "+(c.path as NSString).lastPathComponent
        }
        if let e=recent.first {
            switch e.label {
            case "Prompt":return "Request received"
            case "Reply":return "Response saved"
            default:return e.label+" · "+e.detail
            }
        }
        if let screen {return screen.output.kind+" preview"}
        return current==nil ? "Connecting to Hermes":"Monitoring project files"
    }
    func setAuto(_ enabled:Bool){
        do {try ObserverFiles.mark("paused",!enabled)}
        catch {warning="Could not update automatic opening.";return}
        automatic=enabled
        if enabled {followTerminal=true;lastTarget="";scan(force:true)}
        else {followTerminal=false;attachedByWatcher=false;running=[];network="off"}
    }
    func setRemote(_ enabled:Bool){
        do {try ObserverFiles.mark("local-only",!enabled)}
        catch {warning="Could not update remote monitoring.";return}
        mirror=enabled
        if !enabled {
            running.removeAll{$0.remote}
            if mini {reset();mini=false;flavor="local"}
        }
        lastTarget="";scan(force:true)
    }
    func scan(force:Bool=false) {
        let now=Date()
        guard force || now.timeIntervalSince(lastRead)>0.85 else{return}
        lastRead=now
        let url=ObserverFiles.dir.appendingPathComponent("watch.json")
        guard let data=try? Data(contentsOf:url),let state=try? JSONDecoder().decode(ObserverState.self,from:data),now.timeIntervalSince1970-state.at<22 else {
            if helperReady {helperReady=false;running=[]}
            return
        }
        if !helperReady {helperReady=true}
        guard automatic,!state.paused else{return}
        if network != state.network {network=state.network}
        let sessions=(state.local+(mirror ? state.remote:[])).sorted{$0.started>$1.started}
        if sessions != running {running=sessions}
        guard followTerminal else{return}
        let chosen=state.target.flatMap{!$0.remote || mirror ? $0:nil} ?? sessions.first
        guard let next=chosen else {
            lastTarget=""
            if attachedByWatcher && !finished {
                if screen != nil || app != nil || hasReport {
                    finished=true;rev+=1;busy=false;terminal.detach()
                } else {reset()}
            }
            return
        }
        guard lastTarget != next.key || force else{return}
        if !following && watching && !force && !finished {return}
        lastTarget=next.key
        if threadID==next.id && mini==next.remote && flavor==next.profile && !finished {
            attachedByWatcher=true;return
        }
        connect(next,locked:false)
    }
    func connect(_ t:RunningThread,locked:Bool){
        mini=t.remote;flavor=t.profile
        attach(id:t.id,byWatcher:!locked)
        lastTarget=t.key
        if locked {followTerminal=false}
        if let w=terminal.win,!w.isMiniaturized {
            DispatchQueue.main.asyncAfter(deadline:.now()+0.25){[weak w] in
                if let w,!w.isMiniaturized {w.orderFrontRegardless()}
            }
        }
    }
    func resumeAutomatic(){
        if !automatic {setAuto(true)}
        followTerminal=true;lastTarget="";following=true;requested=""
        if running.isEmpty {reset()}
        scan(force:true)
    }
    func detach(){
        reset()
        // Do not instantly reconnect to the thread the user just detached.
        lastTarget=running.first?.key ?? ""
        followTerminal=true
    }
    func reload(){
        guard watching else{return}
        if let v=screen,!following {screen=Display(output:v.output,root:v.root,bundle:v.bundle,fileURL:v.fileURL);return}
        rev+=1;busy=false;warning=""
        if let v=screen {screen=Display(output:v.output,root:v.root,bundle:v.bundle,fileURL:v.fileURL);live=screen}
        last = .distantPast;poll()
    }
}
@MainActor extension Studio {
    func pickID(_ other:Bool,_ profile:String){
        let previous=(mini,flavor,rev)
        mini=other;flavor=profile
        enterID()
        if previous.2==rev {mini=previous.0;flavor=previous.1}
    }
}
