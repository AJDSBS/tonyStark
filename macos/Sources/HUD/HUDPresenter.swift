import AppKit
import Intent

/// The on-screen feedback for the gesture engine: the setup window's status lines
/// and the ring that follows the aimed point.
public final class HUDPresenter: IntentPresenter {
    public let overlay = TargetOverlay()
    public let statusLabel = NSTextField(wrappingLabelWithString: "Start in preview mode. Your camera stays off until you press Start camera.")
    public let gestureLabel = NSTextField(labelWithString: "DISARMED · PREVIEW")
    public let closeTabStatus = NSTextField(wrappingLabelWithString: "")

    public init() {
        gestureLabel.font = .monospacedSystemFont(ofSize: 15, weight: .bold)
        gestureLabel.textColor = .systemCyan
        closeTabStatus.isHidden = true
        closeTabStatus.textColor = .secondaryLabelColor
        statusLabel.textColor = .secondaryLabelColor
    }

    public func setGesture(_ text: String) { gestureLabel.stringValue = text }
    public func setStatus(_ text: String) { statusLabel.stringValue = text }
    public func setCloseTabStatus(_ text: String) {
        closeTabStatus.stringValue = text
        closeTabStatus.isHidden = false
    }
    public func hideCloseTabStatus() { closeTabStatus.isHidden = true }
    public func showTarget(at point: CGPoint, message: String, live: Bool) {
        overlay.show(at: point, message: message, live: live)
    }
    public func hideTarget() { overlay.hide() }
}
