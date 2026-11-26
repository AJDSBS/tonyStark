import AppKit
import Diagnostics

/// A small always-on-top readout of frame rate and latency, for debugging smoothness.
public final class TimingOverlay {
    private let panel: NSPanel
    private let label = NSTextField(labelWithString: "")
    public private(set) var isVisible = false

    public init() {
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 330, height: 96), styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        panel.level = .statusBar; panel.isOpaque = false
        panel.backgroundColor = NSColor.black.withAlphaComponent(0.72)
        panel.ignoresMouseEvents = true; panel.hasShadow = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        label.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        label.textColor = .white
        label.maximumNumberOfLines = 0
        label.frame = NSRect(x: 10, y: 8, width: 310, height: 80)
        panel.contentView?.addSubview(label)
    }

    public func show() {
        isVisible = true
        if let area = NSScreen.main?.visibleFrame {
            panel.setFrameOrigin(NSPoint(x: area.maxX - panel.frame.width - 12, y: area.maxY - panel.frame.height - 12))
        }
        panel.orderFrontRegardless()
    }

    public func hide() {
        isVisible = false
        panel.orderOut(nil)
    }

    public func update(_ snapshot: LatencySnapshot) {
        guard isVisible else { return }
        label.stringValue = snapshot.overlayLines.joined(separator: "\n")
    }
}
