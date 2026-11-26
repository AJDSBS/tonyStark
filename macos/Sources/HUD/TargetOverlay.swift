import AppKit

private final class TargetBadge: NSView {
    var color = NSColor.systemCyan { didSet { needsDisplay = true } }
    var scale: CGFloat = 1 { didSet { needsDisplay = true } }
    override func draw(_ dirtyRect: NSRect) {
        color.setStroke()
        let center = NSPoint(x: bounds.midX, y: bounds.midY)
        let r = 14 * scale, arm = 22 * scale
        let ring = NSBezierPath(ovalIn: NSRect(x: center.x - r, y: center.y - r, width: 2 * r, height: 2 * r))
        ring.lineWidth = 3 * scale; ring.stroke()
        let cross = NSBezierPath()
        cross.move(to: NSPoint(x: center.x - arm, y: center.y)); cross.line(to: NSPoint(x: center.x + arm, y: center.y))
        cross.move(to: NSPoint(x: center.x, y: center.y - arm)); cross.line(to: NSPoint(x: center.x, y: center.y + arm))
        cross.lineWidth = 2 * scale; cross.stroke()
    }
}

/// A ring and caption that follow the aimed point on screen.
public final class TargetOverlay {
    private let panel: NSPanel
    private let label: NSTextField
    private let badge = TargetBadge()
    private var scale: CGFloat = 1
    public init() {
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 260, height: 120), styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        panel.level = .statusBar; panel.isOpaque = false; panel.backgroundColor = .clear
        panel.ignoresMouseEvents = true; panel.hasShadow = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        label = NSTextField(labelWithString: "")
        label.alignment = .center; label.font = .monospacedSystemFont(ofSize: 13, weight: .semibold)
        badge.frame = NSRect(x: 0, y: 0, width: 260, height: 120)
        panel.contentView?.addSubview(badge)
        label.textColor = .systemCyan; label.frame = NSRect(x: 0, y: 0, width: 260, height: 32)
        panel.contentView?.addSubview(label)
    }
    public var isVisible: Bool { panel.isVisible }
    /// Moves the ring without touching its caption, cheap enough to call on every screen refresh.
    public func move(to point: CGPoint) {
        // Quartz is top-left based; AppKit is bottom-left based relative to the primary display.
        let primaryHeight = CGDisplayBounds(CGMainDisplayID()).height
        panel.setFrameOrigin(NSPoint(x: point.x - panel.frame.width / 2, y: primaryHeight - point.y - panel.frame.height / 2))
    }
    /// Draws the ring and caption `scale` times their design size, so they subtend the same visual angle on any screen
    /// at any distance (`Spatial.ViewingAngleSizing` computes it). 1 is the 13-inch laptop at arm's length.
    public func setScale(_ value: Double) {
        let next = CGFloat(min(6, max(0.5, value)))
        guard abs(next - scale) > 0.01 else { return }
        scale = next
        let centre = NSPoint(x: panel.frame.midX, y: panel.frame.midY)
        let size = NSSize(width: 260 * next, height: 120 * next)
        panel.setFrame(NSRect(x: centre.x - size.width / 2, y: centre.y - size.height / 2, width: size.width, height: size.height), display: false)
        badge.frame = NSRect(origin: .zero, size: size)
        badge.scale = next
        label.font = .monospacedSystemFont(ofSize: 13 * next, weight: .semibold)
        label.frame = NSRect(x: 0, y: 0, width: size.width, height: 32 * next)
    }
    public func show(at point: CGPoint, message: String, live: Bool, moves: Bool = true) {
        if moves { move(to: point) }
        label.textColor = live ? .systemGreen : .systemCyan
        badge.color = label.textColor ?? .systemCyan
        label.stringValue = message
        panel.orderFrontRegardless()
    }
    public func hide() { panel.orderOut(nil) }
}
