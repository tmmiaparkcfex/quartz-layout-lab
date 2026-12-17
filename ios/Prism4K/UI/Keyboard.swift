import SwiftUI
import UIKit

@MainActor enum CinemaKeyboard {
    static func dismiss() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),to:nil,from:nil,for:nil)
    }
}

// One recognizer per actual UIWindow. SwiftUI overlays can share a host or
// move to another window; the last anchor releases the recognizer in either case.
private final class BackgroundTap: UITapGestureRecognizer, UIGestureRecognizerDelegate {
    var owners = 0
    init() {
        super.init(target:nil,action:nil)
        addTarget(self,action:#selector(resign))
        delegate = self
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
    }
    @objc private func resign() { CinemaKeyboard.dismiss() }
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,shouldReceive touch: UITouch) -> Bool {
        var node = touch.view
        while let view = node {
            if view is UITextField || view is UITextView || view is UIControl || view is UITextInput { return false }
            node = view.superview
        }
        return true
    }
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}

private struct WindowKeyboardAnchor: UIViewRepresentable {
    final class Anchor: UIView {
        private weak var recognizer: BackgroundTap?
        func detach() {
            if let recognizer {
                recognizer.owners -= 1
                if recognizer.owners == 0 { recognizer.view?.removeGestureRecognizer(recognizer) }
            }
            recognizer = nil
        }
        override func didMoveToWindow() {
            super.didMoveToWindow()
            detach()
            guard let window else { return }
            let tap = window.gestureRecognizers?.compactMap { $0 as? BackgroundTap }.first ?? BackgroundTap()
            if tap.view == nil { window.addGestureRecognizer(tap) }
            tap.owners += 1
            recognizer = tap
        }
    }
    func makeUIView(context: Context) -> Anchor {
        let anchor = Anchor()
        anchor.isUserInteractionEnabled = false
        return anchor
    }
    func updateUIView(_ uiView: Anchor,context: Context) {}
    static func dismantleUIView(_ uiView: Anchor,coordinator: ()) { uiView.detach() }
}

extension View {
    func keyboardHost() -> some View {
        background(WindowKeyboardAnchor().frame(width:0,height:0))
            .scrollDismissesKeyboard(.interactively)
    }
    // Theatre owns a single keyboard toolbar for all its ZStack descendants.
    func keyboardTools() -> some View {
        keyboardHost().toolbar {
            ToolbarItemGroup(placement:.keyboard) {
                Spacer()
                Button("完成") { CinemaKeyboard.dismiss() }.accessibilityIdentifier("keyboardDone")
            }
        }
    }
}
