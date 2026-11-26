import Foundation
import Hologram
import Intent
import Simulation
import Spatial

/// A display and the distances a person views it from, the scene classes of the Phase 4 spatial card in millimetres.
public struct ViewingCase {
    public var name: String
    public var widthMM: Double
    public var widthPoints: Double
    public var heightPoints: Double
    public var backingScale: Double
    public var waypointsMM: [Double]

    public var millimetresPerPoint: Double { widthMM / widthPoints }

    public static let all: [ViewingCase] = [
        ViewingCase(name: "10-inch notebook, held close", widthMM: 215, widthPoints: 1280, heightPoints: 800, backingScale: 2, waypointsMM: [400, 300, 520, 350]),
        ViewingCase(name: "13-inch laptop, chair moves", widthMM: 286, widthPoints: 1470, heightPoints: 956, backingScale: 2, waypointsMM: [550, 760, 430, 550]),
        ViewingCase(name: "16-inch laptop", widthMM: 344, widthPoints: 1728, heightPoints: 1117, backingScale: 2, waypointsMM: [450, 700, 900, 550]),
        ViewingCase(name: "27-inch monitor", widthMM: 597, widthPoints: 2560, heightPoints: 1440, backingScale: 2, waypointsMM: [500, 750, 1000, 650]),
        ViewingCase(name: "24-inch monitor", widthMM: 531, widthPoints: 1920, heightPoints: 1080, backingScale: 1, waypointsMM: [700, 1000, 1100, 800]),
        ViewingCase(name: "65-inch TV from the sofa", widthMM: 1439, widthPoints: 1920, heightPoints: 1080, backingScale: 1, waypointsMM: [1100, 2700, 1500]),
        ViewingCase(name: "120-inch projector across the room", widthMM: 2657, widthPoints: 1920, heightPoints: 1080, backingScale: 1, waypointsMM: [1050, 3200, 6000, 2000])
    ]
}

/// The HUD measurements: angular size, radial geometry, scene build time, the frame-cost model and idleness.
public enum HudBench {
    struct Element {
        enum Kind { case geometry, text, stroke }
        var name: String
        var degrees: Double
        var kind: Kind
    }

    static let elements: [Element] = {
        let d = HologramDesign()
        return [
            Element(name: "radial outer radius", degrees: d.radialOuter, kind: .geometry), Element(name: "radial dead zone", degrees: d.radialInner, kind: .geometry),
            Element(name: "wedge icon", degrees: d.radialIcon, kind: .geometry), Element(name: "wedge label text", degrees: d.radialLabelText, kind: .text),
            Element(name: "panel width", degrees: d.panelWidth, kind: .geometry), Element(name: "panel value text", degrees: d.panelValueText, kind: .text),
            Element(name: "preview card width", degrees: d.previewWidth, kind: .geometry), Element(name: "transform ring", degrees: d.transformRing, kind: .geometry),
            Element(name: "toast text", degrees: d.toastText, kind: .text), Element(name: "line width", degrees: d.lineWidth, kind: .stroke)
        ]
    }()

    struct AngleResult {
        var errors: [Double] = []
        var unclamped: [Double] = []
        var fixed: [Double] = []
        var clampedFrames = 0
        var evaluations = 0
        var byElement: [String: [Double]] = [:]
        var byCase: [String: [Double]] = [:]
    }

    static func distance(_ waypoints: [Double], at time: Double) -> Double {
        let move = 6.0, dwell = 3.0, leg = move + dwell
        let index = min(waypoints.count - 2, Int(time / leg))
        let local = time - Double(index) * leg
        let u = max(0, min(1, (local - dwell) / move))
        let eased = u * u * (3 - 2 * u)
        return waypoints[index] + (waypoints[index + 1] - waypoints[index]) * eased
    }

    static func angles(seeds: Int) -> AngleResult {
        var result = AngleResult()
        for viewing in ViewingCase.all {
            for seed in 0..<max(1, seeds) {
                var random = SeededRandom(seed: UInt64(seed) &* 7919 &+ UInt64(viewing.name.count))
                let bias = 0.03 * random.gaussian()
                var sizer = HologramSizer()
                let baseline = HologramSizer()
                let duration = Double(viewing.waypointsMM.count - 1) * 9
                var time = 0.0
                while time < duration {
                    let truth = distance(viewing.waypointsMM, at: time)
                    let measured = truth * (1 + bias) * (1 + 0.02 * random.gaussian())
                    sizer.update(distanceMM: measured, millimetresPerPoint: viewing.millimetresPerPoint, at: time)
                    if time > 2 {
                        for element in elements {
                            let clamped: Bool
                            switch element.kind {
                            case .geometry: clamped = sizer.viewing.clamped
                            case .text: clamped = sizer.viewing.clamped || sizer.isTextClamped(element.degrees)
                            case .stroke: clamped = sizer.viewing.clamped || sizer.points(element.degrees) < 1
                            }
                            result.evaluations += 1
                            if clamped { result.clampedFrames += 1 }
                            func points(_ s: HologramSizer) -> Double {
                                switch element.kind {
                                case .geometry: return s.points(element.degrees)
                                case .text: return s.fontPoints(element.degrees)
                                case .stroke: return s.strokePoints(element.degrees)
                                }
                            }
                            func degrees(_ p: Double) -> Double { ViewingAngleSizing.degrees(points: p, distanceMM: truth, millimetresPerPoint: viewing.millimetresPerPoint) }
                            let error = abs(degrees(points(sizer)) / element.degrees - 1) * 100
                            result.errors.append(error)
                            if !clamped { result.unclamped.append(error) }
                            result.fixed.append(abs(degrees(points(baseline)) / element.degrees - 1) * 100)
                            result.byElement[element.name, default: []].append(error)
                            result.byCase[viewing.name, default: []].append(error)
                        }
                    }
                    time += 1.0 / 30
                }
            }
        }
        return result
    }

    static func radialItems(_ count: Int) -> [RadialMenuItem] {
        (0..<count).map { RadialMenuItem(id: "item\($0)", title: "Item \($0)", symbol: "circle", action: .builtin("dismiss")) }
    }

    /// Fraction of random points (outside the gaps) on which the drawn wedge agrees with the convention, and how far any wedge's
    /// centre is from `i * 360 / n`.
    static func radial(seeds: Int) -> (agreement: Double, centreError: Double) {
        var agree = 0, total = 0, centreError = 0.0
        let design = HologramDesign(), sizer = HologramSizer()
        for count in 2...12 {
            let layout = RadialMenuLayout(center: CGPoint(x: 800, y: 600), items: radialItems(count), design: design, sizer: sizer)
            for (index, wedge) in layout.wedges.enumerated() {
                var centre = (wedge.startAngle + wedge.endAngle) / 2 * 180 / .pi
                if centre < 0 { centre += 360 }
                let expected = RadialMenuGeometry.centreDegrees(of: index, count: count)
                centreError = max(centreError, min(abs(centre - expected), 360 - abs(centre - expected)))
            }
            var random = SeededRandom(seed: UInt64(count) &* 104_729)
            let span = RadialMenuGeometry.spanDegrees(count: count)
            for _ in 0..<(4000 * max(1, seeds)) {
                let degrees = random.uniform(0, 360)
                let fromBoundary = (degrees + span / 2).truncatingRemainder(dividingBy: span)
                guard fromBoundary > 1.5, span - fromBoundary > 1.5 else { continue }
                let radius = random.uniform(layout.innerRadius * 1.02, layout.outerRadius * 0.98)
                let point = CGPoint(x: 800 + radius * sin(degrees * .pi / 180), y: 600 - radius * cos(degrees * .pi / 180))
                let offset = CGPoint(x: point.x - 800, y: point.y - 600)
                total += 1
                let drawn = layout.wedge(containing: point)
                let convention = RadialMenuGeometry.index(forOffset: offset, count: count, deadZoneRadius: layout.innerRadius)
                if drawn == convention && drawn == RadialMenuGeometry.index(forAngleDegrees: degrees, count: count) { agree += 1 }
            }
        }
        return (Double(agree) / Double(max(1, total)), centreError)
    }

    struct FrameResult {
        var cost = FrameCost(drawCalls: 0, instances: 0, vertices: 0, overdraw: 0, estimatedMilliseconds: 0)
        var fraction = 0.0
        var rows: [[String]] = []
        var buildMicroseconds: [Double] = []
        var elements = 0
    }

    static func busyState(for viewing: ViewingCase, panels: Bool = true) -> HologramState {
        var state = HologramState()
        state.displays = [1: CGRect(x: 0, y: 0, width: viewing.widthPoints, height: viewing.heightPoints)]
        state.mainDisplay = 1
        let distance = viewing.waypointsMM[0]
        state.updateViewing(distanceMM: distance, millimetresPerPoint: viewing.millimetresPerPoint, at: 0)
        for step in 1...200 { state.updateViewing(distanceMM: distance, millimetresPerPoint: viewing.millimetresPerPoint, at: Double(step) * 0.05) }
        if panels {
            state.panels = ["CPU", "MEMORY", "BATTERY", "NETWORK", "THERMAL"].map {
                PanelModel(title: $0, value: "↓ 12.3 MB/s  ↑ 1.1 MB/s", sparkline: (0..<48).map { 0.5 + 0.4 * sin(Double($0) / 5) }, warning: $0 == "THERMAL")
            }
        }
        let centre = CGPoint(x: viewing.widthPoints / 2, y: viewing.heightPoints / 2)
        state.handle(.radialOpened(center: centre, items: radialItems(12)), at: 10)
        state.handle(.radialHighlighted(3), at: 10.1)
        state.handle(.windowLifted(WindowPreview(windowID: 9, title: "Quarterly report draft", appName: "Pages", frame: CGRect(x: 80, y: 80, width: 640, height: 420), displayID: 1)), at: 10)
        state.handle(.transform(zoom: 1.35, rotation: 0.4, center: centre), at: 10)
        state.handle(.recognized("radialMenu"), at: 10)
        for frame in 1...20 {
            state.handle(.windowMoved(to: CGPoint(x: Double(centre.x) + Double(frame * 12), y: Double(centre.y) - Double(frame * 6))), at: 10 + Double(frame) / 60)
            _ = state.scene(at: 10 + Double(frame) / 60)
        }
        return state
    }

    static func frames(buildSamples: Int) -> FrameResult {
        var result = FrameResult()
        for viewing in ViewingCase.all {
            for (label, panels) in [("busiest", true), ("no panels", false)] {
                var state = busyState(for: viewing, panels: panels)
                let scene = state.scene(at: 10.4)
                let cost = FrameCostModel.estimate(scene, displaySize: CGSize(width: viewing.widthPoints, height: viewing.heightPoints), backingScale: viewing.backingScale)
                let fraction = FrameBudget.baseM1At60.fraction(of: cost)
                result.rows.append([viewing.name, label, "\(scene.elementCount)", "\(cost.drawCalls)", "\(cost.vertices)", String(format: "%.2f", cost.overdraw),
                                    String(format: "%.2f", cost.estimatedMilliseconds), String(format: "%.0f%%", fraction * 100)])
                result.cost.drawCalls = max(result.cost.drawCalls, cost.drawCalls)
                result.cost.vertices = max(result.cost.vertices, cost.vertices)
                result.cost.overdraw = max(result.cost.overdraw, cost.overdraw)
                result.cost.estimatedMilliseconds = max(result.cost.estimatedMilliseconds, cost.estimatedMilliseconds)
                result.fraction = max(result.fraction, fraction)
                result.elements = max(result.elements, scene.elementCount)
            }
        }
        let viewing = ViewingCase.all[1]
        let state = busyState(for: viewing)
        for sample in 0..<buildSamples {
            var copy = state
            let time = 10.4 + Double(sample % 60) / 60
            result.buildMicroseconds.append(Stats.microseconds { _ = copy.scene(at: time) })
        }
        return result
    }

    /// Every way a state can come to rest: fresh, and after each kind of event sequence has run its course. The result is the
    /// share that draw nothing six seconds later.
    static func idleness() -> Double {
        let centre = CGPoint(x: 700, y: 400)
        let preview = WindowPreview(title: "t", appName: "a", frame: CGRect(x: 0, y: 0, width: 300, height: 200), displayID: 1)
        let open = HologramEvent.radialOpened(center: centre, items: radialItems(6))
        let lift: [HologramEvent] = [.windowLifted(preview), .windowMoved(to: CGPoint(x: 400, y: 300)), .windowMoved(to: CGPoint(x: 800, y: 300))]
        let spin: [HologramEvent] = [.transform(zoom: 1.2, rotation: 0.2, center: centre), .transform(zoom: 1.6, rotation: 0.9, center: centre)]
        let sequences: [[HologramEvent]] = [
            [], [.recognized("grab")], [.dismissed], [.spaceSwiped(.left)], [.spaceSwiped(.right)],
            [open, .radialHighlighted(1), .radialConfirmed(1), .radialClosed], [open, .radialHighlighted(2), .radialHighlighted(nil), .radialClosed],
            lift + [.windowDropped], lift + [.windowSent(to: 1)], lift + [.windowTossed(velocity: CGPoint(x: 100, y: -2500))],
            spin + [.transformEnded],
            [open, .radialClosed] + lift + [.windowDropped] + spin + [.transformEnded, .dismissed, .spaceSwiped(.right), .recognized("radialMenu")]
        ]
        var empty = 0
        for sequence in sequences {
            var state = HologramState()
            state.displays = [1: CGRect(x: 0, y: 0, width: 1470, height: 956)]
            state.mainDisplay = 1
            var time = 0.0
            for event in sequence {
                state.handle(event, at: time)
                time += 0.12
                _ = state.scene(at: time)
            }
            let end = time + 6
            while time < end { time += 1.0 / 30; _ = state.scene(at: time) }
            if state.scene(at: time).isEmpty && !state.wantsMetrics { empty += 1 }
        }
        return Double(empty) / Double(sequences.count)
    }
}
