import XCTest
import Hologram
import Intent

private final class ScriptedMetrics: SystemMetricsProvider {
    var reads = 0
    func read() -> SystemMetricsSample {
        reads += 1
        return SystemMetricsSample(cpu: Double(reads % 10) / 10, memory: 0.5, battery: 0.8, isCharging: true, networkDown: 2_500_000, networkUp: 100_000, thermal: .fair)
    }
}

final class PanelsAndFrameTests: XCTestCase {
    func testTheSamplerNeverReadsFasterThanTwiceASecond() {
        var sampler = SystemMetricsSampler()
        let provider = ScriptedMetrics()
        var time = 0.0
        while time < 10 { sampler.sample(provider, at: time); time += 1.0 / 120 }
        XCTAssertLessThanOrEqual(provider.reads, 21)
        XCTAssertGreaterThanOrEqual(provider.reads, 19)
        var hungry = SystemMetricsSampler(minimumInterval: 0.01)
        let other = ScriptedMetrics()
        time = 0
        while time < 10 { hungry.sample(other, at: time); time += 0.001 }
        XCTAssertLessThanOrEqual(other.reads, 21, "a faster ask is clamped to the maximum rate")
    }

    func testHistoryIsBoundedAndOrdered() {
        var buffer = RingBuffer(capacity: 4)
        for value in 1...6 { buffer.append(Double(value)) }
        XCTAssertEqual(buffer.values, [3, 4, 5, 6]); XCTAssertEqual(buffer.last, 6); XCTAssertEqual(buffer.bytes, 32)
        var sampler = SystemMetricsSampler(capacity: 240)
        let provider = ScriptedMetrics()
        for i in 0..<2000 { sampler.sample(provider, at: Double(i)) }
        XCTAssertEqual(sampler.cpu.count, 240)
        XCTAssertLessThan(sampler.historyBytes, 64 * 1024)
    }

    func testPanelsDescribeTheLatestSample() {
        var sampler = SystemMetricsSampler()
        XCTAssertTrue(SystemPanels.models(for: sampler).isEmpty)
        let provider = ScriptedMetrics()
        for i in 0..<5 { sampler.sample(provider, at: Double(i)) }
        let panels = SystemPanels.models(for: sampler)
        XCTAssertEqual(panels.map(\.title), ["CPU", "MEMORY", "BATTERY · CHARGING", "NETWORK", "THERMAL"])
        XCTAssertEqual(panels[0].value, "50%")
        XCTAssertEqual(panels[0].sparkline.count, 5)
        XCTAssertTrue(panels[3].value.contains("2.5 MB/s"))
        XCTAssertEqual(panels[4].value, "FAIR")
        XCTAssertTrue(panels.allSatisfy { $0.sparkline.allSatisfy { (0...1).contains($0) } })
    }

    func testTheCardSpringSettlesWithoutRunningAway() {
        var card = WindowPreviewCard(preview: WindowPreview(title: "t", appName: "a", frame: CGRect(x: 0, y: 0, width: 100, height: 100), displayID: 1), at: .zero, time: 0)
        card.follow(CGPoint(x: 500, y: 0))
        var farthest = 0.0
        for frame in 1...180 {
            card.advance(to: Double(frame) / 60)
            farthest = max(farthest, Double(card.position.x))
        }
        XCTAssertEqual(Double(card.position.x), 500, accuracy: 1)
        XCTAssertLessThan(farthest, 540, "damped: overshoot under 8 percent")
        XCTAssertEqual(Double(card.velocity.x), 0, accuracy: 5)
    }

    func testTheCardTiltsIntoItsMotion() {
        var card = WindowPreviewCard(preview: WindowPreview(title: "t", appName: "a", frame: CGRect(x: 0, y: 0, width: 100, height: 100), displayID: 1), at: .zero, time: 0)
        card.follow(CGPoint(x: 600, y: 0))
        for frame in 1...12 { card.advance(to: Double(frame) / 60) }
        XCTAssertGreaterThan(card.tilt.y, 0.05)
        XCTAssertLessThanOrEqual(card.tilt.y, WindowPreviewCard.maximumTilt + 1e-9)
        XCTAssertGreaterThan(card.tilt.rotation, 0)
    }

    func testAnEmptySceneCostsNothingAndABusyOneStaysInBudget() {
        let empty = FrameCostModel.estimate(HologramScene(), displaySize: CGSize(width: 1470, height: 956), backingScale: 2)
        XCTAssertEqual(empty.estimatedMilliseconds, 0); XCTAssertEqual(empty.drawCalls, 0)
        var state = HologramState()
        state.displays = [1: CGRect(x: 0, y: 0, width: 1470, height: 956)]
        state.mainDisplay = 1
        state.panels = (0..<5).map { PanelModel(title: "P\($0)", value: "100%", sparkline: [Double](repeating: 0.5, count: 48), warning: false) }
        state.handle(.radialOpened(center: CGPoint(x: 700, y: 480), items: (0..<12).map { RadialMenuItem(id: "\($0)", title: "Item \($0)", symbol: "circle", action: .builtin("dismiss")) }), at: 0)
        state.handle(.windowLifted(WindowPreview(windowID: 1, title: "A window", appName: "App", frame: CGRect(x: 100, y: 100, width: 800, height: 600), displayID: 1)), at: 0)
        state.handle(.transform(zoom: 1.4, rotation: 0.4, center: CGPoint(x: 700, y: 480)), at: 0)
        state.handle(.recognized("radialMenu"), at: 0)
        let cost = FrameCostModel.estimate(state.scene(at: 0.5), displaySize: CGSize(width: 1470, height: 956), backingScale: 2)
        let budget = FrameBudget.baseM1At60
        XCTAssertGreaterThanOrEqual(cost.drawCalls, 3)
        XCTAssertLessThan(budget.fraction(of: cost), 1, "\(cost)")
    }

    func testTheEffectsGovernorDropsEffectsOneAtATimeAndRecoversSlowly() {
        var governor = EffectsGovernor(budgetMilliseconds: 8)
        for _ in 0..<5 { governor.record(frameMilliseconds: 14) }
        XCTAssertEqual(governor.level, .full, "needs a sustained overrun")
        for _ in 0..<40 { governor.record(frameMilliseconds: 14) }
        XCTAssertEqual(governor.level, .minimal)
        for _ in 0..<100 { governor.record(frameMilliseconds: 2) }
        XCTAssertEqual(governor.level, .minimal, "recovery is slower than the drop")
        for _ in 0..<700 { governor.record(frameMilliseconds: 2) }
        XCTAssertEqual(governor.level, .full)
    }
}
