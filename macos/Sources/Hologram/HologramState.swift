import Foundation
import Gestures
import Intent

/// Turns the engine's `HologramEvent`s and the passage of time into the scene to draw. It holds no clock: every call
/// takes monotonic seconds. An idle state produces an empty scene, which is the renderer's cue to stop drawing.
public struct HologramState {
    public var design = HologramDesign()
    public private(set) var sizer = HologramSizer()
    public var displays: [DisplayID: CGRect] = [:]
    public var mainDisplay: DisplayID?
    public var reduceMotion = false
    public var reduceTransparency = false
    public var effects = EffectsLevel.full
    public var panels: [PanelModel] = []

    private struct Radial {
        var center: CGPoint
        var items: [RadialMenuItem]
        var openedAt: Double
        var highlighted: Int?
        var levels: [Double]
        var confirmed: Int?
        var closedAt: Double?
        var lastUpdate: Double
    }

    private struct Readout {
        var zoom: Double
        var rotation: Double
        var center: CGPoint
        var startedAt: Double
        var endedAt: Double?
    }

    private enum PulseKind: Equatable { case dismiss, space(SpaceDirection) }
    private struct Pulse { var kind: PulseKind; var center: CGPoint; var start: Double }

    private var radial: Radial?
    private var card: WindowPreviewCard?
    private var readout: Readout?
    private var toast: (text: String, start: Double, duration: Double)?
    private var prompt: (text: String, start: Double)?
    private var help: (lines: [String], start: Double)?
    private var pulses: [Pulse] = []
    private var lastPoint: CGPoint?

    public static let openDuration = 0.18
    public static let closeDuration = 0.15
    public static let toastDuration = 1.1
    /// Voice feedback carries a transcript or a reason, so it stays readable longer than a gesture label.
    public static let voiceToastDuration = 2.4
    public static let promptDuration = 12.0
    public static let helpDuration = 15.0
    public static let pulseDuration = 0.5
    public static let highlightTimeConstant = 0.07

    public init() {}

    /// True while a radial menu is open: the cue to run the system sampler, which is idle otherwise.
    public var wantsMetrics: Bool { radial != nil }

    public mutating func updateViewing(distanceMM: Double?, millimetresPerPoint: Double, at time: Double) {
        sizer.update(distanceMM: distanceMM, millimetresPerPoint: millimetresPerPoint, at: time)
    }

    public mutating func handle(_ event: HologramEvent, at time: Double) {
        switch event {
        case .recognized(let id):
            let name = GestureGrammar.entries.first { $0.id == id }?.name ?? (id == "radialMenu" ? "Radial menu" : id)
            toast = (name.uppercased(), time, Self.toastDuration)
        case .radialOpened(let center, let items):
            radial = Radial(center: center, items: items, openedAt: time, highlighted: nil,
                            levels: [Double](repeating: 0, count: items.count), confirmed: nil, closedAt: nil, lastUpdate: time)
            lastPoint = center
        case .radialHighlighted(let index):
            radial?.highlighted = index
        case .radialConfirmed(let index):
            radial?.confirmed = index
        case .radialClosed:
            if radial?.closedAt == nil { radial?.closedAt = time }
        case .windowLifted(let preview):
            let start = CGPoint(x: preview.frame.midX, y: preview.frame.midY)
            var lifted = WindowPreviewCard(preview: preview, at: start, time: time)
            lifted.followsInstantly = reduceMotion
            card = lifted; lastPoint = start
        case .windowMoved(let point):
            card?.follow(point); lastPoint = point
        case .windowSent(let id):
            guard card != nil else { return }
            let destination = displays[id].map { CGPoint(x: $0.midX, y: $0.midY) } ?? card!.position
            card?.send(to: destination, at: time)
        case .windowTossed(let velocity):
            card?.toss(velocity: velocity, at: time)
        case .windowDropped:
            card?.drop(at: time)
        case .transform(let zoom, let rotation, let center):
            if readout == nil || readout?.endedAt != nil { readout = Readout(zoom: zoom, rotation: rotation, center: center, startedAt: time) }
            readout?.zoom = zoom; readout?.rotation = rotation; readout?.center = center; lastPoint = center
        case .transformEnded:
            readout?.endedAt = time
        case .dismissed:
            help = nil
            pulses.append(Pulse(kind: .dismiss, center: lastPoint ?? mainRect.center, start: time))
        case .confirmationAsked(let text):
            prompt = (text, time)
        case .confirmationEnded(let confirmed):
            prompt = nil
            if let confirmed { toast = (confirmed ? "CONFIRMED" : "CANCELLED", time, Self.toastDuration) }
        case .helpShown(let lines):
            help = (lines, time)
        case .helpHidden:
            help = nil
        case .voiceStatus(let text):
            toast = (text, time, Self.voiceToastDuration)
        case .spaceSwiped(let direction):
            pulses.append(Pulse(kind: .space(direction), center: mainRect.center, start: time))
        }
    }

    private var mainRect: CGRect {
        mainDisplay.flatMap { displays[$0] } ?? displays.values.first ?? CGRect(x: 0, y: 0, width: 1470, height: 956)
    }

    /// Advances every animation to `time` and returns what to draw. Finished animations are dropped here.
    public mutating func scene(at time: Double) -> HologramScene {
        var scene = HologramScene()
        advanceAndPrune(to: time)
        addRadial(to: &scene, at: time)
        addCard(to: &scene, at: time)
        addReadout(to: &scene, at: time)
        addToast(to: &scene, at: time)
        addPrompt(to: &scene, at: time)
        addHelp(to: &scene, at: time)
        addPulses(to: &scene, at: time)
        if effects >= .noTrails { scene.polylines.removeAll { $0.isTrail } }
        if effects >= .noGlow || reduceTransparency { scene.glows.removeAll() }
        if effects >= .minimal || reduceTransparency { scene.grids.removeAll() }
        return scene
    }

    private mutating func advanceAndPrune(to time: Double) {
        if var open = radial {
            let dt = max(0, time - open.lastUpdate)
            let step = reduceMotion ? 1 : 1 - exp(-dt / Self.highlightTimeConstant)
            for index in open.levels.indices {
                let goal = (open.highlighted == index || open.confirmed == index) ? 1.0 : 0.0
                open.levels[index] += (goal - open.levels[index]) * step
            }
            open.lastUpdate = time
            radial = open
            if let closed = open.closedAt, time - closed >= Self.closeDuration { radial = nil }
        }
        card?.advance(to: time)
        if card?.isFinished == true { card = nil }
        if let finished = readout?.endedAt, time - finished >= 0.3 { readout = nil }
        if let shown = toast, time - shown.start >= shown.duration { toast = nil }
        if let asked = prompt, time - asked.start >= Self.promptDuration { prompt = nil }
        if let shown = help, time - shown.start >= Self.helpDuration { help = nil }
        pulses.removeAll { time - $0.start >= Self.pulseDuration }
    }

    private func smoothstep(_ t: Double) -> Double { let c = max(0, min(1, t)); return c * c * (3 - 2 * c) }

    private func addRadial(to scene: inout HologramScene, at time: Double) {
        guard let open = radial else { return }
        let opening = smoothstep((time - open.openedAt) / (reduceMotion ? 0.05 : Self.openDuration))
        let closing = open.closedAt.map { 1 - smoothstep((time - $0) / Self.closeDuration) } ?? 1
        let visibility = opening * closing
        guard visibility > 0 else { return }
        let growth = reduceMotion ? 1 : 0.75 + 0.25 * opening
        let layout = RadialMenuLayout(center: open.center, items: open.items, design: design, sizer: sizer)
        let line = sizer.strokePoints(design.lineWidth)
        let plate = reduceTransparency ? 0.34 : 0.0
        scene.grids.append(HologramGrid(center: open.center, radius: layout.outerRadius * 1.9 * growth, spacing: sizer.points(design.gridSpacing), alpha: 0.3 * visibility))
        scene.glows.append(HologramGlow(center: open.center, radius: layout.outerRadius * 1.25 * growth, color: HologramColor.cyan.fading(0.22 * visibility)))
        scene.rings.append(HologramRing(center: open.center, radius: sizer.points(design.radialRing) * growth, lineWidth: line, color: HologramColor.cyan.fading(0.55 * visibility)))
        scene.rings.append(HologramRing(center: open.center, radius: layout.innerRadius * growth, lineWidth: line, color: HologramColor.cyan.fading(0.4 * visibility)))
        for wedge in layout.wedges {
            let level = open.levels.indices.contains(wedge.index) ? open.levels[wedge.index] : 0
            let confirmed = open.confirmed == wedge.index
            let accent = confirmed ? HologramColor.amber : HologramColor.cyan
            scene.arcs.append(HologramArc(
                center: open.center, innerRadius: layout.innerRadius * growth, outerRadius: layout.outerRadius * growth * (1 + 0.06 * level),
                startAngle: wedge.startAngle, endAngle: wedge.endAngle,
                fill: accent.fading((0.10 + plate + 0.36 * level) * visibility), edge: accent.fading((0.5 + 0.5 * level) * visibility),
                edgeWidth: line * (1 + level), tag: wedge.index))
            let iconPoints = sizer.points(design.radialIcon)
            let icon = open.items.indices.contains(wedge.index) ? open.items[wedge.index] : wedge.item
            scene.symbols.append(HologramSymbol(name: icon.symbol, center: wedge.iconCenter, points: iconPoints * (1 + 0.15 * level),
                                                color: (confirmed ? HologramColor.amber : HologramColor.ice).fading((0.7 + 0.3 * level) * visibility)))
            scene.texts.append(HologramText(string: icon.title, position: wedge.labelCenter, anchor: .center, fontPoints: sizer.fontPoints(design.radialLabelText),
                                            color: HologramColor.ice.fading((0.55 + 0.45 * level) * visibility)))
        }
        addPanels(to: &scene, menu: layout, visibility: visibility)
    }

    private func addPanels(to scene: inout HologramScene, menu: RadialMenuLayout, visibility: Double) {
        guard !panels.isEmpty else { return }
        let width = sizer.points(design.panelWidth), row = sizer.points(design.panelRow), gap = sizer.points(design.panelGap)
        let padding = sizer.points(design.panelPadding), spark = sizer.points(design.sparklineHeight)
        let reach = sizer.points(design.radialLabelRadius) + sizer.points(design.radialLabelText) * 6 + gap
        let bounds = displays.values.first { $0.contains(menu.center) } ?? mainRect
        let onRight = menu.center.x + reach + width <= bounds.maxX || menu.center.x - reach - width < bounds.minX
        let left = onRight ? menu.center.x + reach : menu.center.x - reach - width
        let height = Double(panels.count) * row + Double(panels.count - 1) * gap
        let top = max(Double(bounds.minY) + gap, min(Double(menu.center.y) - height / 2, Double(bounds.maxY) - height - gap))
        for (index, panel) in panels.enumerated() {
            let y = top + Double(index) * (row + gap)
            let color = panel.warning ? HologramColor.amber : HologramColor.cyan
            scene.quads.append(HologramQuad(style: .panel, center: CGPoint(x: left + width / 2, y: y + row / 2), size: CGSize(width: width, height: row),
                                            rotation: 0, tiltX: 0, tiltY: 0, windowID: nil,
                                            fill: color.fading((reduceTransparency ? 0.34 : 0.07) * visibility), edge: color.fading(0.55 * visibility),
                                            edgeWidth: sizer.strokePoints(design.edgeWidth)))
            scene.texts.append(HologramText(string: panel.title, position: CGPoint(x: left + padding, y: y + padding + sizer.fontPoints(design.panelTitleText) / 2),
                                            anchor: .leading, fontPoints: sizer.fontPoints(design.panelTitleText), color: HologramColor.ice.fading(0.7 * visibility)))
            scene.texts.append(HologramText(string: panel.value, position: CGPoint(x: left + width - padding, y: y + padding + sizer.fontPoints(design.panelValueText) / 2),
                                            anchor: .trailing, fontPoints: sizer.fontPoints(design.panelValueText), color: color.fading(visibility)))
            guard panel.sparkline.count > 1 else { continue }
            let innerWidth = width - 2 * padding, baseline = y + row - padding
            let points = panel.sparkline.enumerated().map { offset, value in
                CGPoint(x: left + padding + innerWidth * Double(offset) / Double(panel.sparkline.count - 1), y: baseline - spark * value)
            }
            scene.polylines.append(HologramPolyline(points: points, lineWidth: sizer.strokePoints(design.lineWidth) * 1.2, color: color.fading(0.9 * visibility), closed: false))
        }
    }

    private func addCard(to scene: inout HologramScene, at time: Double) {
        guard let card else { return }
        let frame = card.preview.frame
        if card.ghostFade > 0 {
            scene.quads.append(HologramQuad(style: .ghost, center: CGPoint(x: frame.midX, y: frame.midY), size: frame.size, rotation: 0, tiltX: 0, tiltY: 0,
                                            windowID: nil, fill: HologramColor.cyan.fading(0.03 * card.ghostFade), edge: HologramColor.cyan.fading(0.35 * card.ghostFade),
                                            edgeWidth: sizer.strokePoints(design.lineWidth)))
        }
        guard card.fade > 0 else { return }
        let aspect = frame.width > 1 ? Double(frame.height / frame.width) : 0.625
        var width = sizer.points(design.previewWidth)
        let maxHeight = sizer.points(design.previewMaxHeight)
        if width * aspect > maxHeight { width = maxHeight / max(0.1, aspect) }
        let grow = reduceMotion ? 1 : card.lift(at: time)
        let size = CGSize(width: width * card.scale * (0.6 + 0.4 * grow), height: width * aspect * card.scale * (0.6 + 0.4 * grow))
        let tilt = card.tilt
        let alpha = card.fade * grow
        if card.trail.count > 1 {
            scene.polylines.append(HologramPolyline(points: card.trail, lineWidth: sizer.strokePoints(design.edgeWidth) * 1.4, color: HologramColor.cyan.fading(0.4 * card.fade), closed: false, isTrail: true))
        }
        scene.glows.append(HologramGlow(center: card.position, radius: Double(max(size.width, size.height)) * 0.75, color: HologramColor.cyan.fading(0.2 * alpha)))
        scene.quads.append(HologramQuad(style: .window, center: card.position, size: size, rotation: tilt.rotation, tiltX: tilt.x, tiltY: tilt.y,
                                        windowID: card.preview.windowID, fill: HologramColor.cyan.fading((reduceTransparency ? 0.4 : 0.1) * alpha),
                                        edge: HologramColor.cyan.fading(alpha), edgeWidth: sizer.strokePoints(design.edgeWidth)))
        let caption = [card.preview.appName, card.preview.title].filter { !$0.isEmpty }.joined(separator: " — ")
        scene.texts.append(HologramText(string: String(caption.prefix(48)), position: CGPoint(x: card.position.x, y: card.position.y + size.height / 2 + sizer.points(0.8)),
                                        anchor: .center, fontPoints: sizer.fontPoints(design.previewTitleText), color: HologramColor.ice.fading(alpha)))
    }

    private func addReadout(to scene: inout HologramScene, at time: Double) {
        guard let readout else { return }
        let ending = readout.endedAt.map { 1 - smoothstep((time - $0) / 0.3) } ?? 1
        let visibility = smoothstep((time - readout.startedAt) / 0.12) * ending
        guard visibility > 0 else { return }
        let radius = sizer.points(design.transformRing) * max(0.4, min(2.2, readout.zoom))
        let line = sizer.strokePoints(design.lineWidth)
        scene.rings.append(HologramRing(center: readout.center, radius: radius, lineWidth: line, color: HologramColor.cyan.fading(0.8 * visibility)))
        scene.rings.append(HologramRing(center: readout.center, radius: sizer.points(design.transformRing) * 0.5, lineWidth: line, color: HologramColor.cyan.fading(0.3 * visibility)))
        let tick = sizer.points(0.5)
        for index in 0..<24 {
            let angle = readout.rotation + Double(index) * .pi / 12
            let inner = radius - (index % 6 == 0 ? tick * 1.6 : tick)
            scene.polylines.append(HologramPolyline(
                points: [CGPoint(x: Double(readout.center.x) + inner * sin(angle), y: Double(readout.center.y) - inner * cos(angle)),
                         CGPoint(x: Double(readout.center.x) + radius * sin(angle), y: Double(readout.center.y) - radius * cos(angle))],
                lineWidth: line, color: HologramColor.cyan.fading((index % 6 == 0 ? 0.9 : 0.5) * visibility), closed: false))
        }
        let degrees = readout.rotation * 180 / .pi
        scene.texts.append(HologramText(string: String(format: "×%.2f   %+.0f°", readout.zoom, degrees),
                                        position: CGPoint(x: readout.center.x, y: Double(readout.center.y) + radius + sizer.points(0.9)),
                                        anchor: .center, fontPoints: sizer.fontPoints(design.transformText), color: HologramColor.ice.fading(visibility)))
        scene.glows.append(HologramGlow(center: readout.center, radius: radius * 1.2, color: HologramColor.cyan.fading(0.14 * visibility)))
    }

    private func addToast(to scene: inout HologramScene, at time: Double) {
        guard let toast else { return }
        let t = time - toast.start
        let visibility = smoothstep(t / 0.15) * (1 - smoothstep((t - (toast.duration - 0.3)) / 0.3))
        guard visibility > 0 else { return }
        let rect = mainRect
        let position = CGPoint(x: rect.midX, y: rect.minY + sizer.points(design.toastOffset))
        scene.texts.append(HologramText(string: toast.text, position: position, anchor: .center, fontPoints: sizer.fontPoints(design.toastText), color: HologramColor.cyan.fading(visibility)))
        let half = sizer.points(design.toastText) * Double(toast.text.count) * 0.42
        let underline = Double(position.y) + sizer.points(design.toastText) * 0.9
        scene.polylines.append(HologramPolyline(points: [CGPoint(x: Double(position.x) - half, y: underline), CGPoint(x: Double(position.x) + half, y: underline)],
                                                lineWidth: sizer.strokePoints(design.lineWidth), color: HologramColor.cyan.fading(0.6 * visibility), closed: false))
    }

    /// The question that waits for a palm or a fist: amber, steady, and pulsing gently so it is not mistaken for a status line.
    private func addPrompt(to scene: inout HologramScene, at time: Double) {
        guard let prompt else { return }
        let t = time - prompt.start
        let visibility = smoothstep(t / 0.2) * (1 - smoothstep((t - (Self.promptDuration - 0.4)) / 0.4))
        guard visibility > 0 else { return }
        let pulse = reduceMotion ? 1 : 0.8 + 0.2 * sin(t * 4)
        let rect = mainRect
        let position = CGPoint(x: rect.midX, y: rect.minY + sizer.points(design.toastOffset) * 2.1)
        let font = sizer.fontPoints(design.toastText)
        scene.texts.append(HologramText(string: prompt.text, position: position, anchor: .center, fontPoints: font, color: HologramColor.amber.fading(visibility * pulse)))
        let half = font * Double(prompt.text.count) * 0.36
        let underline = Double(position.y) + font * 0.9
        scene.polylines.append(HologramPolyline(points: [CGPoint(x: Double(position.x) - half, y: underline), CGPoint(x: Double(position.x) + half, y: underline)],
                                                lineWidth: sizer.strokePoints(design.lineWidth) * 1.4, color: HologramColor.amber.fading(0.7 * visibility), closed: false))
        scene.glows.append(HologramGlow(center: position, radius: half * 0.9, color: HologramColor.amber.fading(0.1 * visibility * pulse)))
    }

    /// The cheat sheet: a panel in the middle of the main display with one line per gesture, voice command and plugin.
    private func addHelp(to scene: inout HologramScene, at time: Double) {
        guard let help else { return }
        let t = time - help.start
        let visibility = smoothstep(t / 0.2) * (1 - smoothstep((t - (Self.helpDuration - 0.5)) / 0.5))
        guard visibility > 0 else { return }
        let rect = mainRect
        let font = sizer.fontPoints(design.panelValueText), line = font * 1.55
        let width = min(Double(rect.width) * 0.8, sizer.points(design.panelWidth) * 3.6), padding = sizer.points(design.panelPadding) * 2
        let height = line * Double(help.lines.count + 1) + padding * 2
        let top = Double(rect.midY) - height / 2, left = Double(rect.midX) - width / 2
        scene.quads.append(HologramQuad(style: .panel, center: CGPoint(x: rect.midX, y: rect.midY), size: CGSize(width: width, height: height), rotation: 0, tiltX: 0, tiltY: 0,
                                        windowID: nil, fill: HologramColor.cyan.fading((reduceTransparency ? 0.4 : 0.09) * visibility),
                                        edge: HologramColor.cyan.fading(0.6 * visibility), edgeWidth: sizer.strokePoints(design.edgeWidth)))
        scene.glows.append(HologramGlow(center: CGPoint(x: rect.midX, y: rect.midY), radius: max(width, height) * 0.55, color: HologramColor.cyan.fading(0.1 * visibility)))
        scene.texts.append(HologramText(string: "TONY STARK · WHAT YOU CAN DO", position: CGPoint(x: left + padding, y: top + padding + line / 2), anchor: .leading,
                                        fontPoints: font, color: HologramColor.amber.fading(visibility)))
        for (index, text) in help.lines.enumerated() {
            scene.texts.append(HologramText(string: text, position: CGPoint(x: left + padding, y: top + padding + line * Double(index + 1) + line / 2), anchor: .leading,
                                            fontPoints: font * 0.8, color: HologramColor.ice.fading(0.9 * visibility)))
        }
    }

    private func addPulses(to scene: inout HologramScene, at time: Double) {
        let line = sizer.strokePoints(design.lineWidth)
        for pulse in pulses {
            let t = (time - pulse.start) / Self.pulseDuration
            let eased = reduceMotion ? 1 : 1 - pow(1 - t, 3)
            let fade = 1 - smoothstep(t)
            switch pulse.kind {
            case .dismiss:
                scene.rings.append(HologramRing(center: pulse.center, radius: sizer.points(0.5 + 5.5 * eased), lineWidth: line * 1.5, color: HologramColor.cyan.fading(0.9 * fade)))
                scene.glows.append(HologramGlow(center: pulse.center, radius: sizer.points(1 + 5 * eased), color: HologramColor.cyan.fading(0.18 * fade)))
            case .space(let direction):
                let rect = mainRect, sign = direction == .right ? 1.0 : -1.0
                let size = sizer.points(1.6)
                let travel = Double(rect.width) * 0.3 * eased
                let start = direction == .right ? Double(rect.minX) + Double(rect.width) * 0.3 : Double(rect.maxX) - Double(rect.width) * 0.3
                for chevron in 0..<3 {
                    let x = start + sign * (travel + Double(chevron) * size * 1.1), y = Double(rect.midY)
                    scene.polylines.append(HologramPolyline(
                        points: [CGPoint(x: x - sign * size * 0.5, y: y - size), CGPoint(x: x + sign * size * 0.5, y: y), CGPoint(x: x - sign * size * 0.5, y: y + size)],
                        lineWidth: line * 1.8, color: HologramColor.cyan.fading((0.9 - 0.25 * Double(chevron)) * fade), closed: false))
                }
            }
        }
    }
}

extension CGRect {
    var center: CGPoint { CGPoint(x: midX, y: midY) }
}
