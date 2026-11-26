import AppKit
import Diagnostics
import QuartzCore

/// Calls `onRefresh` once per screen refresh, up to 120 times a second on a ProMotion display, on the main thread.
/// The tracker delivers fewer frames than the screen draws, so the cursor and the ring are updated here from the
/// engine's cursor track rather than only when a camera frame arrives.
public final class DisplayLoop: NSObject {
    public var onRefresh: ((Double) -> Void)?
    private var link: CADisplayLink?

    public func start(on screen: NSScreen? = NSScreen.main) {
        stop()
        guard let screen else { return }
        let link = screen.displayLink(target: self, selector: #selector(refresh(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    public func stop() {
        link?.invalidate(); link = nil
    }

    public var isRunning: Bool { link != nil }

    @objc private func refresh(_ link: CADisplayLink) {
        onRefresh?(MonotonicClock.now())
    }
}
