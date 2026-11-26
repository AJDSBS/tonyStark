import AppKit

private final class TargetBadge: NSView {
    var color = NSColor.systemCyan { didSet { needsDisplay = true } }
    override func draw(_ dirtyRect: NSRect) {
        color.setStroke()
        let center = NSPoint(x: bounds.midX, y: bounds.midY)
        let ring = NSBezierPath(ovalIn: NSRect(x: center.x - 14, y: center.y - 14, width: 28, height: 28))
        ring.lineWidth = 3; ring.stroke()
        let cross = NSBezierPath()
        cross.move(to: NSPoint(x: center.x - 22, y: center.y)); cross.line(to: NSPoint(x: center.x + 22, y: center.y))
        cross.move(to: NSPoint(x: center.x, y: center.y - 22)); cross.line(to: NSPoint(x: center.x, y: center.y + 22))
        cross.lineWidth = 2; cross.stroke()
    }
}

/// A ring and caption that follow the aimed point on screen.
public final class TargetOverlay {
    private let panel: NSPanel
    private let label: NSTextField
    private let badge = TargetBadge()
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
        panel.setFrameOrigin(NSPoint(x: point.x - 130, y: primaryHeight - point.y - 60))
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
