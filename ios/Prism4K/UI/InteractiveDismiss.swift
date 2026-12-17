import SwiftUI
import UIKit

/// Any-direction interactive back gesture. Starts from the left 44pt edge or
/// when a horizontal pan clearly dominates vertical scrolling. The page
/// follows the finger 1:1, shrinking into a floating rounded card with a
/// subtle tilt; release springs back below 110pt or flings out above it.
struct InteractiveDismissModifier: ViewModifier {
    let onDismiss: () -> Void
    @State private var translation: CGSize = .zero
    @State private var active = false
    @State private var finished = false

    private var progress: CGFloat {
        let distance = max(abs(translation.width), abs(translation.height))
        return min(1, distance / 230)
    }
    private var scale: CGFloat { finished ? 0.72 : 1 - 0.28 * progress }
    private var corner: CGFloat { finished ? 36 : 36 * progress }
    private var rotation: Double { Double(max(-1,min(1,translation.width / 260))) * 4 }
    private var opacity: Double { finished ? 0 : 1 }

    func body(content: Content) -> some View {
        // 静止态绝不裁剪：clipShape 会把 Detail 的 ignoresSafeArea 底部 34pt 切掉。
        Group {
            if active || finished {
                content
                    .scaleEffect(scale)
                    .clipShape(RoundedRectangle(cornerRadius:corner,style:.continuous))
                    .rotationEffect(.degrees(rotation))
                    .offset(translation)
                    .opacity(opacity)
                    .shadow(color:.black.opacity(0.42 * progress),radius:26 * progress,y:14 * progress)
            } else {
                content
            }
        }
        .simultaneousGesture(
                DragGesture(minimumDistance:8,coordinateSpace:.global)
                    .onChanged { value in
                        guard !finished else { return }
                        if !active {
                            let horizontal = abs(value.translation.width) > abs(value.translation.height) * 1.05
                            let edge = value.startLocation.x <= 44
                            guard edge || horizontal else { return }
                            active = true
                        }
                        translation = value.translation
                    }
                    .onEnded { value in
                        guard active, !finished else { return }
                        let distance = max(abs(value.translation.width), abs(value.translation.height))
                        let predicted = max(abs(value.predictedEndTranslation.width), abs(value.predictedEndTranslation.height))
                        if distance >= 110 || predicted >= 190 {
                            let dx = value.translation.width == 0 ? (value.predictedEndTranslation.width) : value.translation.width
                            let dy = value.translation.height == 0 ? (value.predictedEndTranslation.height) : value.translation.height
                            let length = max(1, hypot(dx, dy))
                            withAnimation(.easeOut(duration:0.24)) {
                                finished = true
                                translation = CGSize(width:dx / length * 1400,height:dy / length * 1400)
                            }
                            UIImpactFeedbackGenerator(style:.soft).impactOccurred()
                            DispatchQueue.main.asyncAfter(deadline:.now() + 0.18) {
                                onDismiss()
                            }
                        } else {
                            withAnimation(.spring(response:0.36,dampingFraction:0.76)) {
                                translation = .zero
                                active = false
                            }
                        }
                    }
            )
    }
}

extension View {
    func interactiveDismiss(_ action: @escaping () -> Void) -> some View {
        modifier(InteractiveDismissModifier(onDismiss:action))
    }
}
