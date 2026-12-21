import SwiftUI
import SceneKit

struct MapMesh:Decodable,Equatable {
    let kind,group,material,file,code:String
    let size,pos,rot,color:[Double]
    let line:Int
    let glow:Double
    var label:String { group+" · "+material.replacingOccurrences(of:"_",with:" ") }
    var fingerprint:String {"\(kind)\(group)\(material)\(size)\(pos)\(rot)\(color)\(glow)"}
}
struct MapMark:Decodable {let name:String;let pos:[Double]}
struct MapLight:Decodable {let pos,color:[Double];let power,radius:Double}
struct WorldFrame:Decodable,Identifiable {
    let parts:[MapMesh]
    let marks:[MapMark]
    let lights:[MapLight]
    let notes:[String]
    let version:String
    let time:Double
    var id:String {version}
}
struct SourceEdit:Decodable,Equatable {
    let path,code,token:String
    let line:Int
    let time:Double
}
@MainActor extension Studio {
    var showingWorld:Bool {world != nil && !overview && !showMedia}
    func receiveWorld(_ r:Reply) {
        if let edit=r.edit,sourceEdit != edit {sourceEdit=edit}
        if let incoming=r.world,!incoming.parts.isEmpty,incoming.version != world?.version {
            if let old=world {
                let before=Set(old.parts.map(\.fingerprint)),after=Set(incoming.parts.map(\.fingerprint))
                let added=after.subtracting(before),removed=before.subtracting(after)
                highlights=added
                worldDelta=added.isEmpty && removed.isEmpty ? "Geometry unchanged":"\(added.count) added  ·  \(removed.count) removed"
                previousWorlds.append(old)
                if previousWorlds.count>16 {previousWorlds.removeFirst()}
            } else {showMedia=false;overview=false}
            world=incoming
        }
        let pending=r.worldState=="pending" || (world != nil && r.worldState==nil)
        if pending != worldPending {worldPending=pending}
    }
    func resetWorld() {
        world=nil;previousWorlds=[];highlights=[];worldDelta="";worldPending=false;showMedia=false;sourceEdit=nil
    }
    func expandWorld() {
        if let w=PlayerDelegate.shared.windows.first(where:{$0.identifier?.rawValue=="HV.world"}) {
            w.makeKeyAndOrderFront(nil);return
        }
        let w=NSWindow(contentRect:NSRect(x:0,y:0,width:1060,height:720),styleMask:[.titled,.closable,.miniaturizable,.resizable],backing:.buffered,defer:false)
        w.identifier=NSUserInterfaceItemIdentifier("HV.world");w.isReleasedWhenClosed=false
        w.title="Hermes View   /   Live world"
        w.contentView=NSHostingView(rootView:WorldPanel().environmentObject(self).preferredColorScheme(.dark))
        w.minSize=NSSize(width:510,height:370)
        w.center();w.makeKeyAndOrderFront(nil)
        w.delegate=PlayerDelegate.shared
        PlayerDelegate.shared.windows.append(w)
    }
}
