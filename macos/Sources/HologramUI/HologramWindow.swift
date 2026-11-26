import AppKit
import SwiftUI
import Hologram

/// The text and symbols of a scene, in a window's own coordinates. SwiftUI draws them over the Metal view.
final class SceneOverlayModel: ObservableObject {
    @Published var texts: [HologramText] = []
    @Published var symbols: [HologramSymbol] = []
}

private func swiftUIColor(_ color: HologramColor) -> Color {
    Color(.sRGB, red: Double(color.red), green: Double(color.green), blue: Double(color.blue), opacity: Double(color.alpha))
}

struct SceneOverlayView: View {
    @ObservedObject var model: SceneOverlayModel

    var body: some View {
        Canvas { context, _ in
            for symbol in model.symbols {
                var image = context.resolve(Image(systemName: symbol.name).renderingMode(.template))
                image.shading = .color(swiftUIColor(symbol.color))
                let side = symbol.points
                context.draw(image, in: CGRect(x: symbol.center.x - side / 2, y: symbol.center.y - side / 2, width: side, height: side))
            }
            for text in model.texts {
                let resolved = context.resolve(Text(text.string).font(.system(size: text.fontPoints, weight: .medium, design: .monospaced)).foregroundColor(swiftUIColor(text.color)))
                let anchor: UnitPoint
                switch text.anchor {
                case .center: anchor = .center
                case .leading: anchor = .leading
                case .trailing: anchor = .trailing
                }
                context.draw(resolved, at: text.position, anchor: anchor)
            }
        }
        .allowsHitTesting(false)
    }
}

/// A transparent, borderless, click-through window over one display. It joins every Space, floats above ordinary windows, and never
/// takes focus.
final class HologramWindow: NSPanel {
    let displayID: CGDirectDisplayID
    let renderer: HologramRenderer?
    let overlay = SceneOverlayModel()

    init(screen: NSScreen, displayID: CGDirectDisplayID, renderer: HologramRenderer?) {
        self.displayID = displayID
        self.renderer = renderer
        super.init(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        let container = NSView(frame: NSRect(origin: .zero, size: screen.frame.size))
        container.wantsLayer = true
        if let metal = renderer?.view {
            metal.frame = container.bounds
            metal.autoresizingMask = [.width, .height]
            container.addSubview(metal)
        }
        let host = NSHostingView(rootView: SceneOverlayView(model: overlay))
        host.frame = container.bounds
        host.autoresizingMask = [.width, .height]
        container.addSubview(host)
        contentView = container
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// Moves the window to its screen's current frame, for when displays are rearranged.
    func fit(to screen: NSScreen) { setFrame(screen.frame, display: false) }
}
