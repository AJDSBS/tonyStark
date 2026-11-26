import Foundation
import Hologram
import Intent
import Plugins
import Simulation

/// A long, random stream of gesture episodes through the scene builder, the sound path and the plugin queue at once, drawn at 120 Hz.
public enum StressBench {
    struct Result {
        var events = 0
        var frames = 0
        var frameMicroseconds: [Double] = []
        var elementsMax = 0
        var returnsToIdle = true
        var pluginRequests = 0
        var pluginIgnored = 0
        var starts = 0
        var cuesRequested = 0
    }

    static func episode(_ random: inout SeededRandom, start: Double, display: CGRect) -> [(Double, HologramEvent)] {
        var out: [(Double, HologramEvent)] = []
        func point() -> CGPoint { CGPoint(x: random.uniform(Double(display.minX) + 100, Double(display.maxX) - 100), y: random.uniform(100, Double(display.height) - 100)) }
        switch random.int(0...6) {
        case 0:
            let centre = point(), count = random.int(3...12), length = random.uniform(0.6, 2.5)
            let items = HudBench.radialItems(count)
            out.append((start, .radialOpened(center: centre, items: items)))
            var t = 0.1
            while t < length { out.append((start + t, .radialHighlighted(random.chance(0.15) ? nil : random.int(0...count - 1)))); t += random.uniform(0.04, 0.2) }
            if random.chance(0.6) { out.append((start + length, .radialConfirmed(random.int(0...count - 1)))) }
            out.append((start + length + 0.01, .radialClosed))
        case 1, 2:
            let length = random.uniform(0.5, 2.0), frame = CGRect(x: random.uniform(0, 400), y: random.uniform(0, 300), width: random.uniform(300, 900), height: random.uniform(200, 600))
            out.append((start, .windowLifted(WindowPreview(windowID: UInt32(random.int(1...50)), title: "Window \(random.int(1...99))", appName: "App", frame: frame, displayID: 1))))
            var t = 0.016
            var position = point()
            while t < length {
                position = CGPoint(x: Double(position.x) + random.uniform(-25, 25), y: Double(position.y) + random.uniform(-25, 25))
                out.append((start + t, .windowMoved(to: position))); t += 1.0 / 60
            }
            switch random.int(0...2) {
            case 0: out.append((start + length, .windowDropped))
            case 1: out.append((start + length, .windowSent(to: DisplayID(random.int(1...2)))))
            default: out.append((start + length, .windowTossed(velocity: CGPoint(x: random.uniform(-800, 800), y: random.uniform(-3000, -1200)))))
            }
        case 3:
            let length = random.uniform(0.6, 3), centre = point()
            var t = 0.0
            while t < length {
                out.append((start + t, .transform(zoom: exp(0.8 * sin(t * 2)), rotation: 1.5 * sin(t * 1.3), center: centre))); t += 1.0 / 60
            }
            out.append((start + length, .transformEnded))
        case 4: out.append((start, .dismissed))
        case 5: out.append((start, .spaceSwiped(random.chance(0.5) ? .left : .right)))
        default: out.append((start, .recognized(["grab", "click", "missionControl", "radialMenu", "scroll"][random.int(0...4)])))
        }
        return out
    }

    static func run(seeds: Int) -> Result {
        var result = Result()
        let display = CGRect(x: 0, y: 0, width: 1470, height: 956)
        let registry = PluginRegistry()
        let quick = ClosurePlugin(manifest: PluginManifest(id: "com.stress.quick", name: "Quick", version: "1.0", commands: [PluginCommandSpec(id: "go", title: "Go", symbol: "bolt")])) { _ in PluginResponse(ok: true) }
        registry.register(quick)
        let executor = PluginDispatchingExecutor(wrapping: NullExecutor(), host: PluginHost(registry: registry))
        var scheduler = CueScheduler()
        scheduler.warm()
        let panels = ["CPU", "MEMORY", "BATTERY", "NETWORK", "THERMAL"].map { PanelModel(title: $0, value: "50%", sparkline: [Double](repeating: 0.5, count: 48), warning: false) }
        let dt = 1.0 / 120
        for seed in 0..<max(1, seeds) {
            var random = SeededRandom(seed: UInt64(seed) &+ 99)
            var timeline: [(Double, HologramEvent)] = []
            var start = 0.0
            while start < 60 {
                timeline += episode(&random, start: start, display: display)
                start += random.uniform(0.05, 0.6)
            }
            timeline.sort { $0.0 < $1.0 }
            var state = HologramState()
            state.displays = [1: display, 2: CGRect(x: 1470, y: 0, width: 1920, height: 1080)]
            state.mainDisplay = 1
            var design = SoundDesign()
            design.desktop = CGRect(x: 0, y: 0, width: 3390, height: 1080); design.displays = state.displays
            var mixer = CueMixer()
            var governor = EffectsGovernor()
            var next = 0, frame = 0
            let end = (timeline.last?.0 ?? 0) + 6
            var scene = HologramScene()
            while Double(frame) * dt < end {
                let time = Double(frame) * dt
                let micros = Stats.microseconds {
                    while next < timeline.count, timeline[next].0 <= time {
                        let event = timeline[next].1
                        state.handle(event, at: time)
                        for request in design.requests(for: event) {
                            result.cuesRequested += 1
                            if case .play(let voice) = scheduler.schedule(request, at: time) { mixer.add(voice); result.starts += 1 }
                        }
                        result.events += 1; next += 1
                    }
                    state.panels = state.wantsMetrics ? panels : []
                    if frame % 40 == 0 { result.pluginRequests += 1; if executor.perform(.plugin(id: "com.stress.quick.go", argument: nil)) == .ignored { result.pluginIgnored += 1 } }
                    state.effects = governor.level
                    scene = state.scene(at: time)
                    _ = mixer.render(frames: 400)
                    let cost = FrameCostModel.estimate(scene, displaySize: display.size, backingScale: 2)
                    governor.record(frameMilliseconds: cost.estimatedMilliseconds)
                }
                result.frameMicroseconds.append(micros)
                result.elementsMax = max(result.elementsMax, scene.elementCount)
                result.frames += 1; frame += 1
            }
            if !(scene.isEmpty && !state.wantsMetrics) { result.returnsToIdle = false }
        }
        return result
    }
}
