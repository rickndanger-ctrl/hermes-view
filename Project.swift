import SwiftUI
import AppKit

struct ProjectReport:View {
    @EnvironmentObject var m:Studio
    var body:some View {
        ScrollView{
            VStack(alignment:.leading,spacing:13) {
                HStack(spacing:10) {
                    Image(systemName:m.engine=="Godot" ? "gamecontroller":"folder").font(.system(size:19)).foregroundStyle(Color.amber)
                    VStack(alignment:.leading,spacing:3){
                        Text(m.current?.name ?? "Project").font(.system(size:17,weight:.semibold)).lineLimit(1)
                        Text((m.current?.root ?? "").replacingOccurrences(of:NSHomeDirectory(),with:"~")).font(.mono(10.5)).foregroundStyle(Color.quiet).lineLimit(1).truncationMode(.middle)
                    }
                    Spacer(minLength:0)
                    if !m.engine.isEmpty {
                        HStack(spacing:5){
                            Image(systemName:m.ready ? "checkmark.circle":"circle.dotted")
                            Text(m.ready ? "Main scene found":"Waiting for scene").font(.system(size:11,weight:.medium))
                        }.foregroundStyle(m.ready ? Color.green:Color.sub).help(m.scene.isEmpty ? m.engine:m.scene)
                    }
                }
                if !m.milestones.isEmpty {
                    Rule()
                    HStack{
                        Text("PROJECT STATUS").font(.mono(10,.semibold)).foregroundStyle(Color.sub)
                        Spacer()
                        Text("STATUS.md").font(.mono(10)).foregroundStyle(Color.quiet)
                    }
                    ForEach(Array(m.milestones.suffix(3).enumerated()),id:\.offset){_,milestone in
                        HStack(alignment:.firstTextBaseline,spacing:9){
                            Image(systemName:milestone.label=="Done" ? "checkmark.circle.fill":"arrow.right.circle").foregroundStyle(milestone.label=="Done" ? Color.green:Color.amber)
                            Text(milestone.text).font(.system(size:12)).lineSpacing(2).foregroundStyle(milestone.label=="Done" ? Color.sub:Color.label).lineLimit(4).textSelection(.enabled)
                        }
                    }
                }
                if let edit=m.sourceEdit {
                    Rule()
                    HStack {
                        Text("LATEST CODE CHANGE").font(.mono(10,.semibold)).foregroundStyle(Color.sub)
                        Spacer()
                        Text(edit.path+"  L\(edit.line)").font(.mono(10)).foregroundStyle(Color.amber)
                    }
                    Text(verbatim:edit.code).font(.mono(10.5)).foregroundStyle(Color(hex:0xA7E4CE))
                        .padding(9).frame(maxWidth:.infinity,alignment:.leading)
                        .background(Color(hex:0x0E1117),in:RoundedRectangle(cornerRadius:5))
                        .textSelection(.enabled).lineLimit(6)
                }
                if !m.recent.isEmpty {
                    Rule()
                    HStack {
                        Text("LIVE HERMES TERMINAL").font(.mono(10,.semibold)).foregroundStyle(Color.sub)
                        Spacer()
                        Text("\(m.recent.count) events").font(.mono(10)).foregroundStyle(Color.quiet)
                    }
                    ForEach(Array(m.recent.prefix(12).enumerated()),id:\.offset) { _,ev in
                        HStack(alignment:.firstTextBaseline,spacing:8) {
                            Image(systemName:ev.bad ? "xmark.circle.fill":(ev.label=="Terminal" ? "terminal":(ev.label=="Write" || ev.label=="Edit" ? "pencil":"bubble.left")))
                                .foregroundStyle(ev.bad ? Color.red:(ev.label=="Terminal" ? Color.amber:Color.green)).frame(width:14)
                            Text(ev.label).font(.mono(10,.semibold)).foregroundStyle(Color.sub).frame(width:58,alignment:.leading)
                            Text(ev.detail).font(.mono(10.5)).foregroundStyle(Color.label).lineLimit(2).truncationMode(.tail)
                            Spacer(minLength:0)
                            Text(Date(timeIntervalSince1970:ev.time),format:.dateTime.hour().minute().second()).font(.mono(9.5)).foregroundStyle(Color.quiet)
                        }
                    }
                }
                Rule()
                HStack {
                    Text("RECENT FILES").font(.mono(10,.semibold)).foregroundStyle(Color.sub)
                    Spacer()
                    Text(m.worldPending ? "Waiting for valid world code":(m.world != nil ? "\(m.world?.parts.count ?? 0) meshes":(m.media.isEmpty ? "Waiting for visual output":"\(m.media.count) visual outputs"))).foregroundStyle(Color.quiet).font(.system(size:11))
                }
                ForEach(m.changes,id:\.path){c in
                    HStack(spacing:9){
                        let ext=(c.path as NSString).pathExtension.lowercased()
                        Image(systemName:["tscn","tres"].contains(ext) ? "cube":(["md","txt"].contains(ext) ? "doc.text":"chevron.left.forwardslash.chevron.right")).foregroundStyle(Color.amber).frame(width:16)
                        Text(c.path).lineLimit(1).truncationMode(.middle).help(c.path)
                        Spacer(minLength:0)
                        Text(ByteCountFormatter.string(fromByteCount:Int64(c.size),countStyle:.file)).foregroundStyle(Color.quiet)
                        Text(Date(timeIntervalSince1970:c.time),format:.dateTime.hour().minute().second()).foregroundStyle(Color.sub).frame(width:85,alignment:.trailing)
                    }.font(.mono(11))
                }
            }.padding(.horizontal,18).padding(.vertical,16)
        }.background(Color(hex:0x14171C))
    }
}
