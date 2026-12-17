import SwiftUI

/// Three large blurred color volumes drifting and breathing behind the whole
/// app, plus a subtle deterministic film grain (~2% opacity).
struct FluidBackdrop: View {
    let colors: [Color]
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var drift = false

    private var palette: [Color] {
        let base = colors.isEmpty ? [Color(rgb:0x244A6E),Color(rgb:0x6D4FA8),Color(rgb:0xA8783A)] : colors
        return (0..<3).map { base[$0 % base.count] }
    }

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            ZStack {
                LinearGradient(colors:[Color(rgb:0x05070C),Color(rgb:0x080B14),Color(rgb:0x04060A)],startPoint:.top,endPoint:.bottom)
                blob(palette[0], size:max(w,h)*0.92)
                    .offset(x:drift ? w*0.22:-w*0.18, y:drift ? -h*0.20:-h*0.28)
                    .opacity(0.55)
                blob(palette[1], size:max(w,h)*0.82)
                    .offset(x:drift ? -w*0.26:w*0.20, y:drift ? h*0.22:h*0.12)
                    .opacity(0.46)
                blob(palette[2], size:max(w,h)*0.62)
                    .offset(x:drift ? w*0.10:-w*0.12, y:drift ? h*0.36:h*0.28)
                    .opacity(0.34)
                FilmGrain().opacity(0.028).blendMode(.overlay).allowsHitTesting(false)
                LinearGradient(colors:[.clear,Ink.black.opacity(0.30),Ink.black.opacity(0.72)],startPoint:.center,endPoint:.bottom)
                    .allowsHitTesting(false)
            }
            .frame(width:w,height:h)
            .onChange(of:colors.count) { _, _ in }
            .onAppear {
                guard !reduce else { return }
                withAnimation(.easeInOut(duration:14).repeatForever(autoreverses:true)) { drift = true }
            }
        }.ignoresSafeArea().allowsHitTesting(false)
    }

    private func blob(_ color: Color, size: CGFloat) -> some View {
        Circle().fill(RadialGradient(colors:[color.opacity(0.88),color.opacity(0.30),.clear],center:.center,startRadius:0,endRadius:size*0.52))
            .frame(width:size,height:size).blur(radius:56)
    }
}

struct FilmGrain: View {
    var body: some View {
        Canvas { context, size in
            var state: UInt64 = 0x9E3779B97F4A7C15
            let step = max(4.0, sqrt((size.width * size.height) / 2200.0))
            var y = 0.0
            while y < size.height {
                var x = 0.0
                while x < size.width {
                    state = state &* 6364136223846793005 &+ 1442695040888963407
                    let value = Double((state >> 33) & 0xFF) / 255.0
                    let rect = CGRect(x:x,y:y,width:step*0.55,height:step*0.55)
                    context.fill(Path(ellipseIn:rect),with:.color(value > 0.5 ? .white:.black))
                    x += step
                }
                y += step
            }
        }
    }
}
