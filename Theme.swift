import SwiftUI
import AppKit

// Hermes View's look follows the Hermes CLI default skin: gold title, amber
// accent, bronze rules and cream text on a warm near-black. One palette, used
// everywhere, so the window reads as part of the terminal it sits beside.
extension Color {
    init(hex:Int){self.init(nsColor:NSColor(hex:hex))}
    // Surfaces, darkest to lightest.
    static let ink=Color(hex:0x0B0A08)       // preview stage
    static let shell=Color(hex:0x11100D)     // window body
    static let bar=Color(hex:0x171511)       // title bar, raised strips
    static let raised=Color(hex:0x1E1B15)    // controls, hovered rows
    static let well=Color(hex:0x080706)      // code and command wells
    // Rules.
    static let divider=Color(hex:0x2B261D)
    static let line=Color(hex:0xFFF8DC).opacity(0.08)
    // Text.
    static let label=Color(hex:0xF7F0DC)
    static let sub=Color(hex:0xB9AE93)
    static let quiet=Color(hex:0x847A64)
    static let muted=Color(hex:0xB9AE93)
    // Hermes accents.
    static let amber=Color(hex:0xFFBF00)
    static let gold=Color(hex:0xFFD700)
    static let bronze=Color(hex:0xCD7F32)
    static let green=Color(hex:0x8FCB9B)
    static let coral=Color(hex:0xFF8C5A)
    static let code=Color(hex:0xEADBA8)
    // Older names kept for the preview views.
    static let panel=Color.bar, aqua=Color.amber, lilac=Color.gold
}
extension Font {
    static func mono(_ size:CGFloat=11,_ weight:Weight = .regular)->Font { .system(size:size,weight:weight,design:.monospaced) }
}

struct Rule:View {
    var body:some View { Color.divider.frame(height:1) }
}
// The vertical bar Hermes uses between status-bar fields.
struct Sep:View {
    var body:some View { Text("│").font(.mono(10)).foregroundStyle(Color.bronze.opacity(0.55)) }
}
// The Hermes caduceus, used as the app mark.
struct Mark:View {
    var size:CGFloat=15
    var body:some View {
        Text("⚕").font(.system(size:size,weight:.medium)).foregroundStyle(
            LinearGradient(colors:[.gold,.amber,.bronze],startPoint:.top,endPoint:.bottom))
            .accessibilityHidden(true)
    }
}
struct SectionLabel:View {
    let text:String
    init(_ text:String){self.text=text}
    var body:some View { Text(text.uppercased()).font(.mono(9.5,.semibold)).tracking(0.9).foregroundStyle(Color.quiet) }
}
struct Tag:View {
    let text:String
    var color:Color = .amber
    init(_ text:String,_ color:Color = .amber){self.text=text;self.color=color}
    var body:some View {
        Text(text.uppercased()).font(.mono(8.5,.semibold)).tracking(0.5).foregroundStyle(color)
            .padding(.horizontal,5).frame(height:15)
            .background(color.opacity(0.11),in:RoundedRectangle(cornerRadius:3.5))
            .overlay(RoundedRectangle(cornerRadius:3.5).strokeBorder(color.opacity(0.22),lineWidth:0.5))
            .fixedSize()
    }
}
struct LiveDot:View {
    var color:Color = .green
    var pulsing=true
    @Environment(\.accessibilityReduceMotion) var reduce
    @State private var on=false
    var body:some View {
        ZStack {
            if pulsing && !reduce {
                Circle().stroke(color.opacity(0.55),lineWidth:1).frame(width:6,height:6)
                    .scaleEffect(on ? 2.3:1).opacity(on ? 0:0.9)
                    .animation(.easeOut(duration:1.6).repeatForever(autoreverses:false),value:on)
            }
            Circle().fill(color).frame(width:6,height:6).shadow(color:color.opacity(0.7),radius:pulsing ? 3:0)
        }.frame(width:10,height:10).onAppear{on=true}
    }
}
// Icon button for bars.
struct Tool:View {
    let icon,hint:String
    var active:Bool
    let action:()->Void
    @State private var hover=false
    @Environment(\.isEnabled) var enabled
    init(_ icon:String,_ hint:String,_ active:Bool=false,_ action:@escaping()->Void) {
        self.icon=icon;self.hint=hint;self.action=action;self.active=active
    }
    var body:some View{
        Button(action:action){
            Image(systemName:icon).font(.system(size:12,weight:.medium))
                .foregroundStyle(active ? Color.amber:(hover ? Color.label:Color.sub))
                .frame(width:26,height:24)
                .background(active ? Color.amber.opacity(0.12):(hover ? Color.label.opacity(0.07):.clear),in:RoundedRectangle(cornerRadius:6))
                .contentShape(Rectangle()).opacity(enabled ? 1:0.35)
        }.buttonStyle(.plain).help(hint).accessibilityLabel(hint).onHover{hover=$0}
    }
}
// Text button. `.solid` is the one primary action in a view; `.soft` is everything else.
struct Pill:ButtonStyle {
    enum Kind {case solid,soft,ghost}
    var kind:Kind = .soft
    var tint:Color = .amber
    var height:CGFloat=24
    func makeBody(configuration c:Configuration)->some View { Face(c:c,kind:kind,tint:tint,height:height) }
    struct Face:View {
        let c:ButtonStyleConfiguration,kind:Kind,tint:Color,height:CGFloat
        @State private var hover=false
        @Environment(\.isEnabled) var enabled
        var body:some View {
            let fg:Color = kind == .solid ? Color(hex:0x1A1300):(kind == .ghost ? (hover ? Color.label:Color.sub):Color.label)
            c.label.font(.system(size:11,weight:.semibold)).foregroundStyle(fg).lineLimit(1)
                .padding(.horizontal,9).frame(height:height)
                .background {
                    switch kind {
                    case .solid:RoundedRectangle(cornerRadius:6).fill(LinearGradient(colors:[tint,tint.opacity(0.82)],startPoint:.top,endPoint:.bottom)).brightness(hover ? 0.06:0)
                    case .soft:RoundedRectangle(cornerRadius:6).fill(Color.label.opacity(hover ? 0.11:0.065))
                    case .ghost:RoundedRectangle(cornerRadius:6).fill(Color.label.opacity(hover ? 0.07:0))
                    }
                }
                .overlay {if kind == .soft {RoundedRectangle(cornerRadius:6).strokeBorder(Color.line,lineWidth:0.5)}}
                .scaleEffect(c.isPressed ? 0.97:1).opacity(enabled ? 1:0.4)
                .animation(.easeOut(duration:0.12),value:c.isPressed)
                .contentShape(Rectangle()).onHover{hover=$0}
        }
    }
}
// Faint dot grid with corner ticks, behind empty states.
struct Grid:View {
    var body:some View {
        Canvas{ctx,s in
            let step:CGFloat=22
            for x in stride(from:s.width/2-step*floor(s.width/(2*step)),through:s.width,by:step) {
                for y in stride(from:s.height/2-step*floor(s.height/(2*step)),through:s.height,by:step){
                    ctx.fill(Path(ellipseIn:CGRect(x:x,y:y,width:1.2,height:1.2)),with:.color(Color.bronze.opacity(0.2)))
                }
            }
            for x:CGFloat in [14,s.width-14] {for y:CGFloat in [14,s.height-14] {
                var p=Path();p.move(to:CGPoint(x:x+(x==14 ? 10:-10),y:y));p.addLine(to:CGPoint(x:x,y:y));p.addLine(to:CGPoint(x:x,y:y+(y==14 ? 10:-10)))
                ctx.stroke(p,with:.color(Color.bronze.opacity(0.5)),lineWidth:1)
            }}
        }.mask(RadialGradient(colors:[.white,.white.opacity(0.35)],center:.center,startRadius:60,endRadius:420))
        .allowsHitTesting(false)
    }
}
func relativeAge(_ t:Double)->String {
    let s=max(0,Date().timeIntervalSince1970-t)
    if s<60 {return "now"}
    if s<3600 {return "\(Int(s/60))m"}
    if s<86400 {return "\(Int(s/3600))h"}
    if s<86400*14 {return "\(Int(s/86400))d"}
    return Date(timeIntervalSince1970:t).formatted(.dateTime.month(.abbreviated).day())
}
