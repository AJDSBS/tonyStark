import AppKit
import Perception

/// The camera image, mirrored, with the tracked hand skeleton drawn over it.
public final class CameraPreview: NSView {
    public var frameData: CameraFrame? { didSet { needsDisplay = true } }
    public override var isFlipped: Bool { true }
    public override func draw(_ dirtyRect: NSRect) {
        NSColor(calibratedWhite: 0.06, alpha: 1).setFill(); bounds.fill()
        guard let frame = frameData, let image = frame.image, let cg = NSGraphicsContext.current?.cgContext else { return }
        let scale = min(bounds.width / CGFloat(image.width), bounds.height / CGFloat(image.height))
        let rect = CGRect(x: (bounds.width - CGFloat(image.width) * scale) / 2,
                          y: (bounds.height - CGFloat(image.height) * scale) / 2,
                          width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
        cg.saveGState()
        cg.translateBy(x: rect.maxX, y: rect.maxY)
        cg.scaleBy(x: -1, y: -1)
        cg.draw(image, in: CGRect(origin: .zero, size: rect.size))
        cg.restoreGState()
        for (index, hand) in frame.tracked.hands.enumerated() {
            drawHand(hand.image, in: rect, color: index == 0 ? .systemCyan : .systemMint, showIndex: frame.tracked.hands.count == 1)
        }
    }

    private func drawHand(_ joints: [String: Point], in rect: CGRect, color: NSColor, showIndex: Bool) {
        color.withAlphaComponent(0.75).setStroke()
        for finger in [["wrist", "thumbCMC", "thumbMP", "thumbIP", "thumbTip"],
                       ["wrist", "indexMCP", "indexPIP", "indexDIP", "indexTip"],
                       ["wrist", "middleMCP", "middlePIP", "middleDIP", "middleTip"],
                       ["wrist", "ringMCP", "ringPIP", "ringDIP", "ringTip"],
                       ["wrist", "littleMCP", "littlePIP", "littleDIP", "littleTip"]] {
            let path = NSBezierPath(); path.lineWidth = 1.5
            for i in 1..<finger.count {
                if let a = joints[finger[i-1]], let b = joints[finger[i]] {
                    path.move(to: NSPoint(x: rect.minX + a.x * rect.width, y: rect.minY + a.y * rect.height))
                    path.line(to: NSPoint(x: rect.minX + b.x * rect.width, y: rect.minY + b.y * rect.height))
                }
            }
            path.stroke()
        }
        color.setFill()
        for p in joints.values {
            NSBezierPath(ovalIn: NSRect(x: rect.minX + p.x * rect.width - 3,
                                       y: rect.minY + p.y * rect.height - 3, width: 6, height: 6)).fill()
        }
        if showIndex, let tip = joints["indexTip"] {
            let position = NSPoint(x: rect.minX + tip.x * rect.width, y: rect.minY + tip.y * rect.height)
            NSColor.systemYellow.setStroke()
            let ring = NSBezierPath(ovalIn: NSRect(x: position.x - 9, y: position.y - 9, width: 18, height: 18))
            ring.lineWidth = 2; ring.stroke()
            ("INDEX" as NSString).draw(at: NSPoint(x: min(rect.maxX - 44, position.x + 12), y: max(rect.minY, position.y - 16)),
                                      withAttributes: [.font: NSFont.monospacedSystemFont(ofSize: 11, weight: .bold), .foregroundColor: NSColor.systemYellow])
        }
    }
}
