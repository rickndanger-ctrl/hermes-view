import SwiftUI
import AppKit

struct WorldPanel:View {
    @EnvironmentObject var m:Studio
    @State private var camera="Orbit"
    @State private var labels=true
    @State private var wire=false
    @State private var showCode=false
    @State private var playing=false
    @State private var reset=0
    @State private var selection:Int?
    @State private var cursor:Int?
    @State private var history:WorldFrame?
    @State private var run:Task<Void,Never>?
    @State private var savedMessage=""
    @State private var messageTask:Task<Void,Never>?
    private func showSave(_ message:String) {
        messageTask?.cancel()
        savedMessage=message
        messageTask=Task{@MainActor in
            do {try await Task.sleep(nanoseconds:6500000000)}catch{return}
            savedMessage=""
        }
    }
    private var frame:WorldFrame? {history ?? m.world}
    private var maximum:Int {frame?.parts.count ?? 0}
    private var count:Int {min(maximum,cursor ?? maximum)}
    private var active:Int? {
        if let selection,selection<count {return selection}
        if cursor != nil && count>0 {return count-1}
        return nil
    }
    private var part:MapMesh? {if let active {return frame?.parts[active]};return nil}
    func stop(){run?.cancel();run=nil;playing=false}
    func live(){stop();history=nil;cursor=nil;selection=nil}
    func replay(){
        if playing {stop();return}
        if history==nil {history=frame}
        selection=nil
        if count==maximum {cursor=0}
        playing=true
        run=Task{@MainActor in
            while !Task.isCancelled && count<maximum {
                cursor=count+1
                let step=part?.group=="Skyline" ? 55:180
                do{try await Task.sleep(nanoseconds:UInt64(step)*1000000)}catch{return}
            }
            if !Task.isCancelled {live()}
        }
    }
    private func cameraMenu()->some View {
        Menu {
            ForEach(["Orbit","Courtyard","Entry","Lift","Scout","Plan"],id:\.self){name in
                Button{camera=name;reset+=1}label:{if name==camera {Label(name,systemImage:"checkmark")}else{Text(name)}}
            }
        } label:{Label(camera,systemImage:"viewfinder").font(.system(size:11,weight:.medium))}
            .menuStyle(.borderlessButton).menuIndicator(.visible).fixedSize().help("Choose camera")
    }
    @ViewBuilder private var controls:some View {
        HStack(spacing:5) {
            Image(systemName:"cube").foregroundStyle(Color.amber)
            Text(m.current?.name ?? "Live world").font(.system(size:12,weight:.semibold)).lineLimit(1)
            Spacer(minLength:3)
            cameraMenu()
            Tool("scope","Reset camera"){reset+=1}
            Tool("tag","Show relay and lift markers",labels){labels.toggle()}
            Tool("cube.transparent","Wireframe",wire){wire.toggle()}
            Tool("chevron.left.forwardslash.chevron.right","Show saved code",showCode){showCode.toggle()}
            Menu {
                Button("Latest world"){live()}
                ForEach(m.previousWorlds.reversed()){v in
                    Button(Date(timeIntervalSince1970:v.time).formatted(date:.omitted,time:.standard)+" · \(v.parts.count) parts"){live();history=v}
                }
            }label:{Image(systemName:"clock.arrow.circlepath").frame(width:20)}
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().disabled(m.previousWorlds.isEmpty).help("Earlier world saves")
        }.padding(.horizontal,11).frame(height:32).foregroundStyle(Color.label).background(Color(hex:0x1D2128))
    }
    @ViewBuilder private var timeline:some View {
        HStack(spacing:6){
            Tool(playing ? "pause.fill":"play.fill",playing ? "Pause replay":"Replay construction",playing){replay()}
            Tool("backward.end","Previous construction step"){stop();history=frame;selection=nil;cursor=max(0,count-1)}.disabled(count==0)
            Slider(value:Binding(get:{Double(count)},set:{value in
                stop();history=frame;selection=nil;cursor=Int(value.rounded())
            }),in:0...Double(max(1,maximum)))
            .controlSize(.small).tint(.amber).help("Scrub the construction order")
            Tool("forward.end","Next construction step"){stop();selection=nil;cursor=min(maximum,count+1)}.disabled(count==maximum)
            Text("\(count) / \(maximum)").font(.mono(10)).fixedSize().foregroundStyle(Color.sub)
            if history != nil || cursor != nil {
                Button("Latest"){live()}.buttonStyle(.plain).foregroundStyle(Color.amber).fixedSize()
            }
        }.padding(.horizontal,9).frame(height:31).background(Color.shell)
    }
    @ViewBuilder private func caption(_ v:WorldFrame)->some View {
        HStack(spacing:7){
            if m.worldPending {Image(systemName:"clock");Text("Rebuilding · last good scene")}
            else if cursor != nil {Text("REPLAY");Text(part?.group ?? "Start")}
            else if history != nil {Text("EARLIER SAVE")}
            else if let note=v.notes.first {Text(note+" · partial")}
            else if let p=part {Text(p.label)}
            else if !savedMessage.isEmpty {Image(systemName:"checkmark.circle").foregroundStyle(Color.green);Text(savedMessage)}
            else {Text(m.finished || m.disconnected ? "LAST BUILD":"3D  /  LIVE");Text("\(maximum) meshes").foregroundStyle(Color.sub)}
        }.font(.mono(10,.medium)).lineLimit(1)
            .foregroundStyle(m.worldPending || history != nil ? Color.amber:Color.label)
            .padding(.horizontal,9).padding(.vertical,5).background(Color(hex:0x10151C).opacity(0.86),in:RoundedRectangle(cornerRadius:5))
            .padding(10).allowsHitTesting(false)
    }
    @ViewBuilder private func code(_ v:WorldFrame)->some View {
        let p=part
        let edit=m.sourceEdit
        let isSave=p==nil && history==nil
        let file=p?.file ?? (isSave ? edit?.path:nil) ?? "world_builder.gd"
        let line=p?.line ?? (isSave ? edit?.line:nil) ?? v.parts.first?.line ?? 1
        let snippet=p?.code ?? (isSave ? edit?.code:nil) ?? v.parts.first?.code ?? ""
        VStack(alignment:.leading,spacing:5){
            HStack(spacing:7){
                Image(systemName:"chevron.left.forwardslash.chevron.right").foregroundStyle(Color.amber)
                Text(file+"  L\(line)").font(.mono(10.5,.medium)).lineLimit(1)
                Spacer()
                if let p {Text(p.group).lineLimit(1)}
                else if isSave {Text("Latest source").lineLimit(1)}
                Button{selection=nil;showCode=false}label:{Image(systemName:"xmark")}.buttonStyle(.plain).help("Close source")
            }.font(.system(size:11)).foregroundStyle(Color.sub)
            Text(verbatim:snippet).font(.mono(11)).foregroundStyle(Color(hex:0xA7E4CE)).textSelection(.enabled).lineLimit(showCode && p==nil ? 5:2).help(snippet)
        }.frame(maxWidth:.infinity,alignment:.leading).padding(.horizontal,13).padding(.vertical,8).background(Color(hex:0x11151C))
    }
    var body:some View {
        VStack(spacing:0){
            if let v=frame {
                controls
                Rule()
                ZStack(alignment:.topLeading) {
                    MapViewport(frame:v,camera:camera,reset:reset,count:count,chosen:active,wire:wire,labels:labels,changed:history==nil ? m.highlights:[]){i in
                        stop();selection=i
                    }.frame(minHeight:90)
                    caption(v)
                }.frame(maxWidth:.infinity,maxHeight:.infinity).clipped()
                .help("Drag to orbit. Shift-drag to pan. Scroll to zoom. Click for source or double-click to focus.")
                if showCode || selection != nil || cursor != nil {Rule();code(v)}
                Rule()
                timeline
            }else{EmptyViewLabel("cube","Waiting for a 3D project")}
        }.font(.system(size:12)).foregroundStyle(Color.label).background(Color.shell).tint(.amber)
            .onChange(of:m.sourceEdit?.token){a,b in
                if a != nil,let edit=m.sourceEdit {showSave(edit.path+"  ·  line "+String(edit.line))}
            }
            .onChange(of:m.world?.version){a,b in
                if history==nil {selection=nil}
                if a != nil && b != nil && !m.worldDelta.isEmpty && m.worldDelta != "Geometry unchanged" {showSave(m.worldDelta)}
            }
            .onChange(of:m.current?.root){_,_ in live();reset+=1}
            .onDisappear{stop();messageTask?.cancel();savedMessage=""}
    }
}
