import Foundation
import Hologram
import Simulation

/// Sound design measurements: how the cues sound, how fast the scheduler gets one to the mixer, and what a storm of events does.
public enum AudioBench {
    public static let sampleRate = 48_000.0
    public static let blockFrames = 256

    struct CueResult {
        var reports: [CueReport] = []
        var clipped = 0
        var clicks = 0
        var peakMax: Float = 0
        var pitchErrorMax = 0.0
        var leastDistinct = (distance: 0.0, pair: "")
    }

    static func cues() -> CueResult {
        var result = CueResult()
        result.reports = SoundAnalysis.canonicalCues.map { SoundAnalysis.report($0, sampleRate: sampleRate) }
        var all = result.reports
        for semitone in [-12, -5, 0, 7, 12] {
            all.append(SoundAnalysis.report(.zoomTick(semitone: semitone))); all.append(SoundAnalysis.report(.rotateTick(semitone: semitone)))
        }
        all.append(SoundAnalysis.report(.whoosh(direction: -1))); all.append(SoundAnalysis.report(.spaceSwipe(direction: -1)))
        for report in all { result.clipped += report.clippedSamples; result.clicks += report.clicks; result.peakMax = max(result.peakMax, report.peak) }
        result.leastDistinct = SoundAnalysis.leastDistinct(result.reports)
        var targets: [(SoundCue, Double)] = [(.tick, 2400), (.select, 1046.5)]
        for semitone in [-12, -5, 0, 7, 12] {
            targets.append((.zoomTick(semitone: semitone), 440 * pow(2, Double(semitone) / 12)))
            targets.append((.rotateTick(semitone: semitone), 880 * pow(2, Double(semitone) / 12)))
        }
        for (cue, expected) in targets {
            result.pitchErrorMax = max(result.pitchErrorMax, abs(SoundAnalysis.report(cue).dominantHz / expected - 1) * 100)
        }
        return result
    }

    struct LatencyResult { var milliseconds: [Double] = []; var played = 0 }

    /// Events arrive at random moments between the audio thread's blocks. A cue reaches the mixer's output in the first block that
    /// renders after the scheduler accepted it. The cost of deciding is measured, not modelled. The device's own output buffer
    /// (typically 5 to 11 ms on a Mac) is not part of this number.
    static func latency(seeds: Int) -> LatencyResult {
        var result = LatencyResult()
        let block = Double(blockFrames) / sampleRate
        var random = SeededRandom(seed: 42)
        var scheduler = CueScheduler(sampleRate: sampleRate)
        scheduler.warm()
        var mixer = CueMixer()
        let requests: [SoundCue] = [.confirm, .radialOpen, .tick, .select, .zoomTick(semitone: 3), .rotateTick(semitone: -4), .whoosh(direction: 1), .thud, .sweep, .spaceSwipe(direction: -1), .error]
        var time = 0.0
        for index in 0..<(300 * max(1, seeds)) {
            time += random.uniform(0.4, 1.2)
            let cue = requests[index % requests.count]
            var decision: CueDecision?
            let decide = Stats.microseconds { decision = scheduler.schedule(SoundRequest(cue, pan: random.uniform(-0.8, 0.8)), at: time) }
            guard case .play(let voice)? = decision else { continue }
            mixer.add(voice)
            let wait = block - time.truncatingRemainder(dividingBy: block)
            let out = mixer.render(frames: blockFrames)
            guard let first = out.left.indices.first(where: { abs(out.left[$0]) > 1e-4 || abs(out.right[$0]) > 1e-4 }) else { continue }
            result.played += 1
            result.milliseconds.append((wait + Double(first) / sampleRate) * 1000 + decide / 1000)
            _ = mixer.render(frames: Int(cue.duration * sampleRate) + blockFrames)
        }
        return result
    }

    struct StormResult { var startsPerSecondMax = 0; var voicesMax = 0; var peakMax: Float = 0; var requests = 0; var played = 0 }

    /// Thousands of cue requests, ticks at frame rate and big sounds at random, through the scheduler and mixer block by block.
    static func storm(seeds: Int) -> StormResult {
        var result = StormResult()
        var random = SeededRandom(seed: 7)
        var scheduler = CueScheduler(sampleRate: sampleRate)
        scheduler.warm()
        var mixer = CueMixer()
        var starts: [Double] = []
        let big: [SoundCue] = [.confirm, .radialOpen, .select, .whoosh(direction: 1), .thud, .sweep, .spaceSwipe(direction: 1), .error]
        let blocks = 1500 * max(1, seeds)
        for block in 0..<blocks {
            let time = Double(block) * Double(blockFrames) / sampleRate
            var requests: [SoundCue] = []
            if random.chance(0.7) { requests.append(.tick) }
            if random.chance(0.5) { requests.append(.zoomTick(semitone: random.int(-12...12))) }
            if random.chance(0.5) { requests.append(.rotateTick(semitone: random.int(-12...12))) }
            if random.chance(0.12) { requests.append(big[random.int(0...big.count - 1)]) }
            for cue in requests {
                result.requests += 1
                guard case .play(let voice) = scheduler.schedule(SoundRequest(cue, pan: random.uniform(-0.9, 0.9)), at: time) else { continue }
                mixer.add(voice); starts.append(time); result.played += 1
            }
            starts.removeAll { time - $0 >= 1 }
            result.startsPerSecondMax = max(result.startsPerSecondMax, starts.count)
            result.voicesMax = max(result.voicesMax, mixer.voices.count)
            let out = mixer.render(frames: blockFrames)
            result.peakMax = max(result.peakMax, out.left.map(abs).max() ?? 0, out.right.map(abs).max() ?? 0)
        }
        return result
    }

    /// The system sampler driven every 1/240 s for 30 s.
    static func panelRate() -> (hz: Double, kib: Double) {
        final class Counting: SystemMetricsProvider {
            var reads = 0
            func read() -> SystemMetricsSample { reads += 1; return SystemMetricsSample(cpu: 0.4, memory: 0.5, battery: 0.9, networkDown: 1000, networkUp: 100) }
        }
        let provider = Counting()
        var sampler = SystemMetricsSampler(minimumInterval: 0.001)
        var time = 0.0
        var window: [Double] = [], worst = 0.0
        while time < 30 {
            if sampler.sample(provider, at: time) { window.append(time) }
            window.removeAll { time - $0 >= 1 }
            worst = max(worst, Double(window.count))
            time += 1.0 / 240
        }
        return (worst, Double(sampler.historyBytes) / 1024)
    }
}
