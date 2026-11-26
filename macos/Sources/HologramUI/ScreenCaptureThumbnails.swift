import AppKit
import ScreenCaptureKit
import Hologram
import Intent

/// Window thumbnails for the mid-air preview, from ScreenCaptureKit. Capturing a window needs the Screen Recording permission,
/// which the rest of the app does not use, so this never asks by itself: without the permission the preview is a wireframe card
/// with the window's title. `snapshot(of:)` returns nil at once and delivers the image to `onReady` when the capture finishes.
public final class ScreenCaptureThumbnails: WindowSnapshotProvider {
    public var onReady: ((UInt32, Data) -> Void)?
    private let lock = NSLock()
    private var inFlight = Set<UInt32>()

    public init() {}

    public var isAuthorized: Bool { CGPreflightScreenCaptureAccess() }

    /// Shows the system's permission prompt. Call it only when the user turns thumbnails on.
    public func requestAccess() { _ = CGRequestScreenCaptureAccess() }

    public func snapshot(of preview: WindowPreview) -> Data? {
        guard let id = preview.windowID, isAuthorized else { return nil }
        lock.lock()
        let started = inFlight.insert(id).inserted
        lock.unlock()
        guard started else { return nil }
        Task.detached { [weak self] in await self?.capture(id) }
        return nil
    }

    private func capture(_ id: UInt32) async {
        defer { lock.lock(); inFlight.remove(id); lock.unlock() }
        guard let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true),
              let window = content.windows.first(where: { $0.windowID == CGWindowID(id) }), window.frame.width > 1, window.frame.height > 1 else { return }
        let scale = min(1, 640 / Double(window.frame.width))
        let configuration = SCStreamConfiguration()
        configuration.width = max(1, Int(Double(window.frame.width) * scale))
        configuration.height = max(1, Int(Double(window.frame.height) * scale))
        configuration.showsCursor = false
        guard let image = try? await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: window), configuration: configuration),
              let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { return }
        await MainActor.run { onReady?(id, data) }
    }
}
