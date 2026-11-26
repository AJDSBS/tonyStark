import AppKit

/// The help sheet: every gesture, the radial menu, plugin commands and voice phrases that are available right now.
/// The same lines appear on the hologram when the Help wedge is chosen.
final class HelpWindow {
    private let window: NSWindow
    private let text = NSTextView()

    init() {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 560), styleMask: [.titled, .closable, .resizable],
                          backing: .buffered, defer: false)
        window.title = "Tony Stark help"
        window.isReleasedWhenClosed = false
        let scroll = NSScrollView(frame: window.contentView!.bounds)
        scroll.autoresizingMask = [.width, .height]; scroll.hasVerticalScroller = true
        text.isEditable = false
        text.font = .systemFont(ofSize: 13)
        text.textContainerInset = NSSize(width: 14, height: 14)
        text.autoresizingMask = [.width]
        scroll.documentView = text
        window.contentView?.addSubview(scroll)
        window.center()
    }

    func show(lines: [String]) {
        text.string = lines.joined(separator: "\n")
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}
