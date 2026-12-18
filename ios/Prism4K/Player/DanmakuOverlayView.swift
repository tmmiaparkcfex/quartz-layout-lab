import SwiftUI
import UIKit

struct CommentPreferences: Equatable, Codable {
    var enabled = UserDefaults.standard.object(forKey:"comments.enabled") as? Bool ?? true
    var area = 1
    var opacity = 0.94
    var size = 21.0
    var speed = 1.0
    var offset = 0.0
    var blockTop = false
    var blockBottom = false
}

struct DanmakuOverlayView: UIViewRepresentable {
    @ObservedObject var player: Playback
    func makeUIView(context: Context) -> CommentCanvas { CommentCanvas() }
    func updateUIView(_ view: CommentCanvas,context: Context) { view.sync(player) }
    static func dismantleUIView(_ view: CommentCanvas,coordinator: ()) { view.stop() }
}

/// A separate fill pass prevents the black stroke from crossing overlapping
/// CJK contours. UIKit caches the label backing store between position updates.
private final class OutlinedText: UILabel {
    override func drawText(in rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        ctx.saveGState()
        let color = textColor
        ctx.setLineWidth(2.1)
        ctx.setLineJoin(.round)
        ctx.setTextDrawingMode(.stroke)
        textColor = .black
        super.drawText(in:rect)
        ctx.setTextDrawingMode(.fill)
        textColor = color
        super.drawText(in:rect)
        ctx.restoreGState()
    }
}

@MainActor final class CommentCanvas: UIView {
    private var clock: CADisplayLink?
    private var scheduler = CommentScheduler()
    private var preferences = CommentPreferences()
    private var rows = [Comment]()
    private var revision = UUID()
    private var seek = 0
    private var origin = 0.0
    private var timestamp = 0.0
    private var rate = 0.0
    private var font = UIFont.boldSystemFont(ofSize:21)
    private var sprites = [Comment:UILabel]()
    private var canvasSize = CGSize.zero

    override func didMoveToWindow() {
        super.didMoveToWindow()
        stop()
        guard let window else { return }
        isUserInteractionEnabled = false
        let link = CADisplayLink(target:self,selector:#selector(drawFrame))
        let cap = Float(min(120,window.screen.maximumFramesPerSecond))
        link.preferredFrameRateRange = CAFrameRateRange(minimum:min(60,cap),maximum:cap,preferred:cap)
        link.add(to:.main,forMode:.common)
        clock = link
    }
    func stop() { clock?.invalidate(); clock = nil }
    func sync(_ player: Playback) {
        let next = player.commentsConfig
        let f = player.frame
        let paused = player.paused || player.dragging || player.waiting || f.buffering || f.seeking
        if timestamp != player.frameStamp || revision != player.commentsRevision || seek != player.seekGeneration {
            origin = f.position
            timestamp = player.frameStamp
        } else if paused && rate > 0 {
            origin += max(0,min(0.32,CACurrentMediaTime()-timestamp))*rate
            timestamp = CACurrentMediaTime()
        }
        rate = paused ? 0:player.speed
        let reset = revision != player.commentsRevision || seek != player.seekGeneration || preferences != next || player.dragging
        if revision != player.commentsRevision {
            revision = player.commentsRevision
            rows = player.comments
        }
        seek = player.seekGeneration
        preferences = next
        alpha = next.opacity
        if reset {
            font = .boldSystemFont(ofSize:next.size)
            clear()
        }
        isHidden = !next.enabled || player.dragging || f.seeking || player.waiting
        clock?.isPaused = isHidden || paused || rows.isEmpty
        if !isHidden && paused { drawFrame() }
    }
    private func clear() {
        for label in sprites.values { label.removeFromSuperview() }
        sprites.removeAll(keepingCapacity:true)
        scheduler.seek(origin-preferences.offset,in:rows)
    }
    @objc private func drawFrame() {
        guard bounds.width > 0, !isHidden, !rows.isEmpty else { return }
        if canvasSize != bounds.size { canvasSize = bounds.size; clear() }
        let t = origin + min(0.32,max(0,CACurrentMediaTime()-timestamp))*rate-preferences.offset
        let width = Double(bounds.width)
        let height = ceil(font.lineHeight)+6
        let usable = max(0,bounds.height-82)*CGFloat(preferences.area+1)/4
        let lines = max(1,Int(usable/height))
        let currentFont = font
        scheduler.advance(t,comments:rows,screen:width,lines:lines,speed:preferences.speed,
                          blockTop:preferences.blockTop,blockBottom:preferences.blockBottom) { text in
            ceil((text as NSString).size(withAttributes:[.font:currentFont]).width)+8
        }
        let visible = Set(scheduler.live.map(\.comment))
        for key in Array(sprites.keys) where !visible.contains(key) { sprites.removeValue(forKey:key)?.removeFromSuperview() }
        for flight in scheduler.live {
            let c = flight.comment
            let label: UILabel
            if let existing = sprites[c] { label = existing }
            else {
                label = OutlinedText()
                label.textAlignment = .center
                label.font = font
                label.textColor = UIColor(Color(rgb:c.colorRGB))
                label.text = c.text
                label.layer.shadowColor = UIColor.black.cgColor
                label.layer.shadowOpacity = 0.86
                label.layer.shadowRadius = 1.8
                label.layer.shadowOffset = CGSize(width:0,height:1)
                addSubview(label)
                sprites[c] = label
            }
            label.frame = CGRect(x:flight.x(at:t,screen:width),y:51+CGFloat(flight.row)*height,width:flight.width,height:height)
        }
    }
}
