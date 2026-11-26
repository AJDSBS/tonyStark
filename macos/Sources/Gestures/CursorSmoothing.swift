import Foundation
import Perception

/// Look-ahead that offsets the pipeline's delay. It only acts on clear, fast motion, so a
/// still hand never drifts, and it is capped in both time and distance so it cannot overshoot.
public struct PredictionConfig: Equatable {
    public var enabled: Bool
    /// Longest look-ahead in seconds.
    public var maxHorizon: Double
    /// Share of the filter's own lag (1 / 2πf at its current cutoff) that is looked ahead over.
    public var lagCompensation: Double
    /// Speeds in points per second below which there is no look-ahead and above which it is full.
    public var minSpeed: Double
    public var fullSpeed: Double
    /// Farthest the cursor may be drawn ahead of the filtered position, in points.
    public var maxLead: Double
    /// Slowing down faster than this, in points per second squared, ends the look-ahead where the hand
    /// would stop. Below it, speed changes are treated as tracker noise.
    public var brakingFloor: Double
    /// Look-ahead fades out between these speeds. A ballistic flick ends in a frame or two, too fast for any
    /// estimate to see it coming, and the filter has almost no lag at that speed anyway.
    public var taperStart: Double
    public var taperEnd: Double
    /// The look-ahead never exceeds this fraction of the distance moved since the hand last paused, so a short
    /// flick cannot be overshot by more than a small share of its own length.
    public var strokeFraction: Double

    public init(enabled: Bool = true, maxHorizon: Double, lagCompensation: Double, minSpeed: Double, fullSpeed: Double,
                maxLead: Double, brakingFloor: Double = 20000, taperStart: Double = 2500, taperEnd: Double = 6000,
                strokeFraction: Double = 0.25) {
        self.enabled = enabled; self.maxHorizon = maxHorizon; self.lagCompensation = lagCompensation
        self.minSpeed = minSpeed; self.fullSpeed = fullSpeed; self.maxLead = maxLead; self.brakingFloor = brakingFloor
        self.taperStart = taperStart; self.taperEnd = taperEnd; self.strokeFraction = strokeFraction
    }

    public static let off = PredictionConfig(enabled: false, maxHorizon: 0, lagCompensation: 0, minSpeed: 0, fullSpeed: 1, maxLead: 0)
}

/// Everything that shapes the cursor between the tracker's aim point and the pointer.
public struct CursorSmoothingConfig: Equatable {
    public var filter: OneEuroParameters
    public var acceleration: PointerAcceleration
    /// See `AcceleratedPointer.leashTime`.
    public var leashTime: Double
    public var prediction: PredictionConfig
    /// Filter units are points on a display this wide, so the same settings behave the same
    /// on every screen: the tracker's error is in camera pixels, not screen pixels.
    public var referenceWidth: Double

    public init(filter: OneEuroParameters, acceleration: PointerAcceleration, leashTime: Double,
                prediction: PredictionConfig, referenceWidth: Double = 2560) {
        self.filter = filter; self.acceleration = acceleration; self.leashTime = leashTime
        self.prediction = prediction; self.referenceWidth = referenceWidth
    }

    /// The shipped settings, tuned on the simulation scorecard (see Benchmarks/README.md).
    public static let standard = CursorSmoothingConfig(
        filter: OneEuroParameters(minCutoff: 0.5, beta: 0.1, derivativeCutoff: 4, deadSpeed: 250),
        acceleration: PointerAcceleration(minGain: 0.7, maxGain: 1.0, slowSpeed: 50, fastSpeed: 600), leashTime: 0.12,
        prediction: PredictionConfig(maxHorizon: 0.1, lagCompensation: 1, minSpeed: 150, fullSpeed: 600, maxLead: 120,
                                     brakingFloor: 10000, taperStart: 2500, taperEnd: 6000, strokeFraction: 0.05))
}

/// One filtered aim sample, in normalized display coordinates.
public struct CursorEstimate {
    public var position: Point
    /// How fast the position is moving, in display widths per second, with look-ahead already
    /// gated by speed and by whether the hand is slowing down. Multiply by the time to look ahead.
    public var lead: Point
    /// Seconds of the filter's own delay to look ahead over.
    public var lag: Double
    /// How fast the hand is slowing, in display widths per second squared; zero when it is not.
    public var deceleration: Double
    /// Farthest to look ahead, in display widths, given how far this stroke has gone.
    public var leadLimit: Double
}

/// Smooths absolute aim positions: One Euro filtering, then the acceleration curve, with a
/// look-ahead velocity for the renderer. State is one hand's aiming; reset it when aiming restarts.
public struct CursorSmoother {
    public var config: CursorSmoothingConfig
    private var filter: OneEuroFilter2D
    private var pointer: AcceleratedPointer
    private var lastRaw: Point?
    private var lastRawTime = 0.0
    private var lastInstant = 0.0
    private var lastFiltered = Point(0, 0)
    private var stroke = 0.0

    public init(_ config: CursorSmoothingConfig = .standard) {
        self.config = config
        filter = OneEuroFilter2D(config.filter)
        pointer = AcceleratedPointer(curve: config.acceleration, leashTime: config.leashTime)
    }

    public mutating func reset() {
        filter.reset(); pointer.reset(); lastRaw = nil; stroke = 0
    }

    private func toReference(_ p: Point, aspect: Double) -> Point {
        Point(p.x * config.referenceWidth, p.y * config.referenceWidth * aspect)
    }

    private func fromReference(_ p: Point, aspect: Double) -> Point {
        Point(p.x / config.referenceWidth, p.y / (config.referenceWidth * aspect))
    }

    /// Filters only, with no acceleration or look-ahead; for relative motion such as a window drag.
    public mutating func smooth(_ point: Point, aspect: Double, at time: Double) -> Point {
        filter.parameters = config.filter
        return fromReference(filter.update(toReference(point, aspect: aspect), at: time), aspect: aspect)
    }

    /// `aspect` is display height over width, so speeds are the same in both axes.
    public mutating func update(_ point: Point, aspect: Double, at time: Double) -> CursorEstimate {
        filter.parameters = config.filter
        pointer.curve = config.acceleration; pointer.leashTime = config.leashTime
        let raw = toReference(point, aspect: aspect)
        let filtered = filter.update(raw, at: time)
        let velocity = filter.velocity
        let speed = hypot(velocity.x, velocity.y)
        let output = pointer.update(filtered, speed: speed, at: time)

        // Speed between the last two raw samples. The filtered speed lags a hand that stops, so
        // look-ahead is scaled down to the raw speed the moment the hand slows or halts.
        var instant = speed
        var braking = 0.0
        if let previous = lastRaw, time > lastRawTime, time - lastRawTime < 0.2 {
            let dt = time - lastRawTime
            instant = hypot((raw.x - previous.x) / dt, (raw.y - previous.y) / dt)
            braking = max(0, (lastInstant - instant) / dt - config.prediction.brakingFloor)
        }
        lastRaw = raw; lastRawTime = time; lastInstant = instant

        let p = config.prediction
        if speed >= p.minSpeed { stroke += hypot(filtered.x - lastFiltered.x, filtered.y - lastFiltered.y) } else { stroke = 0 }
        lastFiltered = filtered
        var lead = Point(0, 0), lag = 0.0, deceleration = 0.0
        if p.enabled, speed > 1e-6 {
            let u = min(1, max(0, (speed - p.minSpeed) / max(1, p.fullSpeed - p.minSpeed)))
            let taper = min(1, max(0, (speed - p.taperStart) / max(1, p.taperEnd - p.taperStart)))
            let gate = u * u * (3 - 2 * u) * (1 - taper * taper * (3 - 2 * taper))
            let slowing = min(1, instant / speed)
            let gain = config.acceleration.gain(atSpeed: speed)
            let scale = gate * slowing * gain
            lead = Point(velocity.x * scale, velocity.y * scale)
            lag = p.lagCompensation / (2 * .pi * max(1e-3, filter.cutoff)) * gate
            deceleration = braking / config.referenceWidth
        }
        let leadNormalized = fromReference(lead, aspect: aspect)
        return CursorEstimate(position: fromReference(output, aspect: aspect), lead: leadNormalized, lag: lag, deceleration: deceleration,
                              leadLimit: p.strokeFraction * stroke / config.referenceWidth)
    }
}
