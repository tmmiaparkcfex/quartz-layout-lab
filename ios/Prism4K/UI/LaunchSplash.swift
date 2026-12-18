import SwiftUI
import UIKit

/// Original 1.15s prism dispersion opening: laser -> glass prism -> cyan,
/// violet and champagne aurora -> Prism wordmark -> prism sinks into the
/// home gravity core. Reduced Motion collapses to a 0.25s fade.
struct LaunchSplash: View {
    @Environment(\.accessibilityReduceMotion) private var reduce
    let hold: Bool
    let onFinish: () -> Void
    @State private var laser = false
    @State private var prism = false
    @State private var aurora = false
    @State private var title = false
    @State private var sink = false
    @State private var fade = false

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            ZStack {
                Color(rgb:0x04060A).ignoresSafeArea()
                // 0.00-0.30s cold white laser from the left edge.
                Rectangle().fill(LinearGradient(colors:[.clear,.white.opacity(0.95),Color(rgb:0xE0F2FE)],startPoint:.leading,endPoint:.trailing))
                    .frame(width:w*(laser ? 0.62:0.0),height:2)
                    .shadow(color:Color(rgb:0xBAE6FD).opacity(0.9),radius:8)
                    .position(x:w*(laser ? 0.28:0.0),y:h*0.42)
                    .opacity(sink ? 0:1)
                // Refracted aurora ribbons (0.30-0.72s).
                ZStack {
                    AuroraRibbon(color:Color(rgb:0x38BDF8),spread:aurora ? 1:0.05,flip:false)
                    AuroraRibbon(color:Color(rgb:0x8B5CF6),spread:aurora ? 1:0.05,flip:true)
                    AuroraRibbon(color:Color(rgb:0xF59E0B),spread:aurora ? 1:0.05,flip:false)
                }
                .frame(width:w,height:h*0.46)
                .position(x:w*0.58,y:h*0.43)
                .blur(radius:14).opacity(aurora ? 0.72:0).blendMode(.screen)
                // Liquid glass prism.
                PrismGlass()
                    .frame(width:122,height:128)
                    .scaleEffect(prism ? (sink ? 0.34:1):0.52)
                    .rotationEffect(.degrees(sink ? -16:0))
                    .offset(x:sink ? 8:16,y:sink ? h*0.31:h*0.42-h/2)
                    .opacity(prism ? (sink ? 0.0:1):0)
                    .shadow(color:Color(rgb:0x38BDF8).opacity(0.5),radius:prism ? 24:6)
                    .animation(.spring(response:0.42,dampingFraction:0.72),value:prism)
                    .animation(.easeInOut(duration:0.42),value:sink)
                // Wordmark.
                Text("Prism")
                    .font(.system(size:54,weight:.heavy,design:.rounded))
                    .tracking(1.4)
                    .foregroundStyle(LinearGradient(colors:[Color(rgb:0x38BDF8),Color(rgb:0xC4B5FD),Color(rgb:0xF59E0B)],
                                                    startPoint:.leading,endPoint:.trailing))
                    .shadow(color:Color(rgb:0x38BDF8).opacity(0.45),radius:18)
                    .scaleEffect(title ? 1:0.82).opacity(title && !sink ? 1:0)
                    .offset(y:sink ? -18:2)
                    .animation(.spring(response:0.36,dampingFraction:0.8),value:title)
                    .animation(.easeIn(duration:0.28),value:sink)
                VStack(spacing:8) {
                    Spacer()
                    Text("棱镜 4K · 看见每一种色彩")
                        .font(.caption.weight(.semibold)).tracking(2)
                        .foregroundStyle(.white.opacity(0.42))
                        .padding(.bottom,geo.safeAreaInsets.bottom+26)
                }.opacity(title && !sink ? 1:0).animation(.easeIn(duration:0.25),value:title)
            }
            .frame(width:w,height:h)
            .opacity(fade ? 0:1)
        }.ignoresSafeArea()
            .accessibilityElement(children:.ignore)
            .accessibilityLabel("Prism 启动页")
            .accessibilityIdentifier("launchSplash").contentShape(Rectangle()).onTapGesture { if !hold { onFinish() } }
            .task { await play() }
    }

    private func finish() {
        onFinish()
    }

    @MainActor private func play() async {
        if reduce {
            laser = true; prism = true; aurora = true; title = true
            try? await Task.sleep(for:.milliseconds(150))
            withAnimation(.easeOut(duration:0.10)) { fade = true }
            try? await Task.sleep(for:.milliseconds(100))
            finish()
            return
        }
        if hold {
            // Screenshot hook: settle on the complete dispersion composition.
            withAnimation(.easeOut(duration:0.25)) { laser = true }
            withAnimation(.spring(response:0.4,dampingFraction:0.75)) { prism = true }
            withAnimation(.easeOut(duration:0.4)) { aurora = true }
            withAnimation(.spring(response:0.36,dampingFraction:0.8)) { title = true }
            return
        }
        withAnimation(.easeOut(duration:0.30)) { laser = true }
        try? await Task.sleep(for:.milliseconds(300))
        withAnimation(.spring(response:0.34,dampingFraction:0.74)) { prism = true }
        withAnimation(.easeOut(duration:0.42)) { aurora = true }
        UIImpactFeedbackGenerator(style:.soft).impactOccurred()
        try? await Task.sleep(for:.milliseconds(420))
        withAnimation(.spring(response:0.30,dampingFraction:0.8)) { title = true }
        try? await Task.sleep(for:.milliseconds(230))
        withAnimation(.easeInOut(duration:0.20)) { sink = true }
        try? await Task.sleep(for:.milliseconds(190))
        finish()
    }
}

private struct AuroraRibbon: View {
    let color: Color
    let spread: Double
    let flip: Bool
    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            Path { path in
                let origin = CGPoint(x:w*0.30,y:h*0.50)
                let end = CGPoint(x:w*(0.36+0.58*spread),y:h*(flip ? 0.68:0.24))
                let c1 = CGPoint(x:w*(0.42+0.22*spread),y:h*(flip ? 0.40:0.48))
                let c2 = CGPoint(x:w*(0.34+0.52*spread),y:h*(flip ? 0.60:0.32))
                path.move(to:origin)
                path.addCurve(to:end,control1:c1,control2:c2)
            }
            .stroke(LinearGradient(colors:[color.opacity(0.0),color,color.opacity(0.15)],startPoint:.leading,endPoint:.trailing),
                    style:StrokeStyle(lineWidth:flip ? 22:16,lineCap:.round))
            .blur(radius:6)
        }
        .allowsHitTesting(false)
    }
}

private struct PrismGlass: View {
    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            ZStack {
                Path { p in
                    p.move(to:CGPoint(x:w*0.5,y:0))
                    p.addLine(to:CGPoint(x:w,y:h))
                    p.addLine(to:CGPoint(x:0,y:h))
                    p.closeSubpath()
                }
                .fill(LinearGradient(colors:[.white.opacity(0.24),Color(rgb:0x38BDF8).opacity(0.20),Color(rgb:0x8B5CF6).opacity(0.24)],
                                     startPoint:.topLeading,endPoint:.bottomTrailing))
                Path { p in
                    p.move(to:CGPoint(x:w*0.5,y:0))
                    p.addLine(to:CGPoint(x:w,y:h))
                    p.addLine(to:CGPoint(x:0,y:h))
                    p.closeSubpath()
                }
                .stroke(LinearGradient(colors:[.white.opacity(0.95),Color(rgb:0xBAE6FD).opacity(0.85),Color(rgb:0xDDD6FE).opacity(0.75)],
                                       startPoint:.topLeading,endPoint:.bottomTrailing),lineWidth:1.4)
                Path { p in
                    p.move(to:CGPoint(x:w*0.5,y:0))
                    p.addLine(to:CGPoint(x:w*0.62,y:h))
                }.stroke(.white.opacity(0.35),lineWidth:1)
                Circle().fill(.white.opacity(0.88)).frame(width:5,height:5)
                    .position(x:w*0.5,y:h*0.56).blur(radius:0.4)
            }
        }
    }
}
