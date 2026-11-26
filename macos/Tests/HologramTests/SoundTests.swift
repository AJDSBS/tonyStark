import XCTest
import Hologram
import HologramSimulation
import Intent

final class SoundTests: XCTestCase {
    func testEveryCueHasItsDurationAndStaysUnderTheCeiling() {
        for cue in SoundAnalysis.canonicalCues {
            let report = SoundAnalysis.report(cue)
            XCTAssertEqual(report.duration, cue.duration, accuracy: 1.0 / 48_000, "\(cue)")
            XCTAssertLessThanOrEqual(report.peak, cue.targetPeak + 0.001, "\(cue)")
            XCTAssertGreaterThan(report.peak, 0.2, "\(cue) is too quiet")
            XCTAssertEqual(report.clippedSamples, 0, "\(cue)")
        }
    }

    func testNoCueClicksAtItsEdgesOrWithinItself() {
        for cue in SoundAnalysis.canonicalCues + [.zoomTick(semitone: 24), .rotateTick(semitone: -24), .whoosh(direction: -1), .spaceSwipe(direction: -1)] {
            XCTAssertEqual(SoundAnalysis.report(cue).clicks, 0, "\(cue)")
        }
    }

    func testPitchedCuesSoundAtTheirPitch() {
        func dominant(_ cue: SoundCue) -> Double { SoundAnalysis.report(cue).dominantHz }
        XCTAssertEqual(dominant(.tick), 2400, accuracy: 2400 * 0.02)
        XCTAssertEqual(dominant(.select), 1046.5, accuracy: 1046.5 * 0.02)
        XCTAssertTrue([880.0, 1320.0].contains { abs(dominant(.confirm) - $0) < $0 * 0.02 }, "confirm sounded at \(dominant(.confirm))")
        XCTAssertLessThan(dominant(.thud), 80)
        for semitone in [-12, 0, 7, 24] {
            XCTAssertEqual(dominant(.zoomTick(semitone: semitone)), 440 * pow(2, Double(semitone) / 12), accuracy: 440 * pow(2, Double(semitone) / 12) * 0.03)
            XCTAssertEqual(dominant(.rotateTick(semitone: semitone)), 880 * pow(2, Double(semitone) / 12), accuracy: 880 * pow(2, Double(semitone) / 12) * 0.03)
        }
    }

    func testZoomAndRotatePitchFollowTheValue() {
        XCTAssertEqual(SoundCue.zoom(factor: 1), .zoomTick(semitone: 0))
        XCTAssertEqual(SoundCue.zoom(factor: 2), .zoomTick(semitone: 12))
        XCTAssertEqual(SoundCue.zoom(factor: 0.5), .zoomTick(semitone: -12))
        XCTAssertEqual(SoundCue.rotate(radians: 0), .rotateTick(semitone: 0))
        XCTAssertGreaterThan(SoundAnalysis.report(.zoom(factor: 1.8)).dominantHz, SoundAnalysis.report(.zoom(factor: 1.1)).dominantHz * 1.3)
        XCTAssertGreaterThan(SoundAnalysis.report(.rotate(radians: 1.0)).dominantHz, SoundAnalysis.report(.rotate(radians: 0.2)).dominantHz * 1.3)
    }

    func testCuesAreDistinctFromEachOther() {
        let least = SoundAnalysis.leastDistinct(SoundAnalysis.canonicalCues.map { SoundAnalysis.report($0) })
        XCTAssertGreaterThan(least.distance, 0.75, "least distinct pair: \(least.pair)")
    }

    func testRenderingIsDeterministic() {
        for cue in SoundAnalysis.canonicalCues { XCTAssertEqual(SoundSynthesizer().render(cue), SoundSynthesizer().render(cue)) }
    }

    func testSampleRateChangesLengthNotCharacter() {
        let low = SoundSynthesizer(sampleRate: 44_100).render(.select), high = SoundSynthesizer(sampleRate: 48_000).render(.select)
        XCTAssertEqual(low.duration, high.duration, accuracy: 0.001)
        XCTAssertEqual(Spectrum.dominantFrequency(low.samples, sampleRate: 44_100), Spectrum.dominantFrequency(high.samples, sampleRate: 48_000), accuracy: 15)
    }

    func testPanPlacesTheSoundAndAWhooshSweepsAcrossTheField() {
        let tick = SoundSynthesizer().render(.tick)
        let left = tick.stereo(pan: -1), right = tick.stereo(pan: 1), centre = tick.stereo(pan: 0)
        XCTAssertLessThan(right.left.map(abs).max() ?? 1, 0.001); XCTAssertLessThan(left.right.map(abs).max() ?? 1, 0.001)
        XCTAssertEqual(centre.left.map(abs).max() ?? 0, centre.right.map(abs).max() ?? 1, accuracy: 0.001)
        let whoosh = SoundSynthesizer().render(.whoosh(direction: 1)).stereo(pan: 0)
        func energy(_ x: ArraySlice<Float>) -> Float { x.reduce(0) { $0 + $1 * $1 } }
        let half = whoosh.left.count / 2
        XCTAssertGreaterThan(energy(whoosh.left[..<half]) / max(1e-9, energy(whoosh.right[..<half])), 1.3, "starts on the left")
        XCTAssertGreaterThan(energy(whoosh.right[half...]) / max(1e-9, energy(whoosh.left[half...])), 1.3, "ends on the right")
    }

    func testSchedulerRateLimitsTicksAndDucksThemUnderBigSounds() {
        var scheduler = CueScheduler()
        var played = 0
        for i in 0..<1000 { if case .play = scheduler.schedule(SoundRequest(.tick), at: Double(i) * 0.001) { played += 1 } }
        XCTAssertLessThanOrEqual(played, 17, "one second of ticks at 1 kHz")
        XCTAssertEqual(scheduler.schedule(SoundRequest(.tick), at: 5), .play(SoundVoice(cue: .tick, buffer: SoundSynthesizer().render(.tick), pan: 0, gain: 1)))
        _ = scheduler.schedule(SoundRequest(.thud), at: 10)
        XCTAssertEqual(scheduler.schedule(SoundRequest(.tick), at: 10.1), .dropped(.ducked))
        guard case .play(let confirm) = scheduler.schedule(SoundRequest(.confirm), at: 10.2) else { return XCTFail("confirm dropped") }
        XCTAssertLessThan(confirm.gain, 1, "a confirmation is quieter while a thud rings")
        XCTAssertEqual(scheduler.schedule(SoundRequest(.tick), at: 11), .play(SoundVoice(cue: .tick, buffer: SoundSynthesizer().render(.tick), pan: 0, gain: 1)), "ducking ends with the thud")
    }

    func testSchedulerEnforcesTheKindIntervalAndTheVoiceLimit() {
        var scheduler = CueScheduler()
        XCTAssertNotEqual(scheduler.schedule(SoundRequest(.confirm), at: 0), .dropped(.tooSoon))
        XCTAssertEqual(scheduler.schedule(SoundRequest(.confirm), at: 0.05), .dropped(.tooSoon))
        var busy = CueScheduler()
        for (i, cue) in [SoundCue.confirm, .radialOpen, .whoosh(direction: 0), .sweep].enumerated() { _ = busy.schedule(SoundRequest(cue), at: Double(i) * 0.01) }
        XCTAssertEqual(busy.schedule(SoundRequest(.thud), at: 0.05), .dropped(.busy))
        var spare = busy
        if case .dropped = busy.schedule(SoundRequest(.select), at: 0.06) { XCTFail("a selection may use the reserve voice") }
        if case .dropped = spare.schedule(SoundRequest(.error), at: 0.07) { XCTFail("an error may use the reserve voice") }
    }

    func testMixerKeepsAnyBurstUnderFullScale() {
        var scheduler = CueScheduler(), mixer = CueMixer()
        var peak: Float = 0
        for block in 0..<400 {
            let time = Double(block) * 256 / 48_000
            for cue in [SoundCue.select, .error, .thud, .whoosh(direction: 1), .confirm] { if case .play(let voice) = scheduler.schedule(SoundRequest(cue, pan: 0.3), at: time) { mixer.add(voice) } }
            let out = mixer.render(frames: 256)
            peak = max(peak, out.left.map(abs).max() ?? 0, out.right.map(abs).max() ?? 0)
        }
        XCTAssertLessThan(peak, 0.98); XCTAssertGreaterThan(peak, 0.3)
    }

    func testFirstSampleArrivesWithinOneBlockOfTheEvent() {
        var mixer = CueMixer()
        mixer.add(SoundVoice(cue: .tick, buffer: SoundSynthesizer().render(.tick), pan: 0, gain: 1))
        let block = mixer.render(frames: 256)
        let first = block.left.firstIndex { abs($0) > 1e-4 }
        XCTAssertNotNil(first); XCTAssertLessThan(first ?? 999, 64)
    }

    func testEventsMapToCuesAndPanFollowsPosition() {
        var design = SoundDesign()
        design.desktop = CGRect(x: 0, y: 0, width: 2000, height: 1000)
        XCTAssertEqual(design.requests(for: .recognized("grab")).map(\.cue), [.confirm])
        let left = design.requests(for: .radialOpened(center: CGPoint(x: 100, y: 500), items: RadialMenuItem.defaults))
        let right = design.requests(for: .radialOpened(center: CGPoint(x: 1900, y: 500), items: RadialMenuItem.defaults))
        XCTAssertLessThan(left[0].pan, -0.5); XCTAssertGreaterThan(right[0].pan, 0.5)
        XCTAssertEqual(design.requests(for: .radialHighlighted(2)).map(\.cue), [.tick])
        XCTAssertEqual(design.requests(for: .radialHighlighted(2)).count, 0, "no tick without a change")
        XCTAssertEqual(design.requests(for: .radialHighlighted(nil)).count, 0)
        XCTAssertEqual(design.requests(for: .radialConfirmed(2)).map(\.cue), [.select])
        XCTAssertEqual(design.requests(for: .windowTossed(velocity: CGPoint(x: 0, y: -2000))).map(\.cue), [.thud])
        XCTAssertEqual(design.requests(for: .dismissed).map(\.cue), [.sweep])
        XCTAssertEqual(design.requests(for: .spaceSwiped(.left)).map(\.cue), [.spaceSwipe(direction: -1)])
        design.displays = [2: CGRect(x: 2000, y: 0, width: 1000, height: 1000)]
        _ = design.requests(for: .windowMoved(to: CGPoint(x: 1500, y: 500)))
        XCTAssertEqual(design.requests(for: .windowSent(to: 2)).map(\.cue), [.whoosh(direction: 1)])
    }

    func testTransformTicksFollowStepsNotEveryEvent() {
        var design = SoundDesign()
        var cues: [SoundCue] = []
        for step in 0...40 {
            cues += design.requests(for: .transform(zoom: 1 + Double(step) * 0.01, rotation: 0, center: CGPoint(x: 700, y: 400))).map(\.cue)
        }
        XCTAssertEqual(cues.count, 7, "a 40 percent zoom in 1 percent events ticks each time it has grown another 4 percent")
        XCTAssertTrue(cues.allSatisfy { if case .zoomTick = $0 { return true } else { return false } })
        _ = design.requests(for: .transformEnded)
        XCTAssertEqual(design.requests(for: .transform(zoom: 1.01, rotation: 0.2, center: .zero)).map(\.cue), [.rotate(radians: 0.2)])
    }
}
