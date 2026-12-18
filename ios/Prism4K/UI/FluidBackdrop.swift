import SwiftUI
import UIKit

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
                guard !reduce, !ProcessInfo.processInfo.isLowPowerModeEnabled else { return }
                withAnimation(.easeInOut(duration:14).repeatForever(autoreverses:true)) { drift = true }
            }
        }.ignoresSafeArea().allowsHitTesting(false)
    }

    private func blob(_ color: Color, size: CGFloat) -> some View {
        Circle().fill(RadialGradient(colors:[color.opacity(0.88),color.opacity(0.30),.clear],center:.center,startRadius:0,endRadius:size*0.52))
            .frame(width:size,height:size)
    }
}

struct FilmGrain: View {
    private static let tile: UIImage = {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size:CGSize(width:96,height:96),format:format).image { output in
            var state: UInt64 = 0x9E3779B97F4A7C15
            for y in stride(from:0,to:96,by:6) {
                for x in stride(from:0,to:96,by:6) {
                    state = state &* 6364136223846793005 &+ 1442695040888963407
                    let ink = ((state >> 33) & 1) == 1 ? UIColor.white : UIColor.black
                    output.cgContext.setFillColor(ink.cgColor)
                    output.cgContext.fillEllipse(in:CGRect(x:x,y:y,width:3,height:3))
                }
            }
        }
    }()
    var body: some View {
        Image(uiImage:Self.tile).resizable(resizingMode:.tile).accessibilityHidden(true)
    }
}
