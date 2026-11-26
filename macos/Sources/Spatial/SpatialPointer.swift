import Foundation
import Gestures
import Perception

public struct SpatialPointerConfiguration: Equatable {
    /// Smoothing of the sighting point across the image (x, y), in millimetres.
    public var eyeFilter: OneEuroParameters
    /// Smoothing of the sighting point's depth, which is several times noisier than its lateral position.
    public var eyeDepthFilter: OneEuroParameters
    /// Smoothing of the fingertip's depth. Its lateral position is left to the cursor smoother downstream.
    public var tipDepthFilter: OneEuroParameters
    /// Face readings below this confidence are not used to place the eye.
    public var minimumFaceConfidence: Double
    /// Seconds the last eye position stays usable after the face is lost, before the 2D fallback takes over.
    public var faceHold: Double
    /// How far beside a screen, in degrees, the ray may pass and still count as aiming at its edge.
    public var gapToleranceDegrees: Double
    /// Seconds of pointing past every calibrated screen before the trackpad takes over, when the desktop has a display
    /// calibration did not place (one the ray cannot reach). Never when every display is calibrated.
    public var offScreenToTrackpad: Double
    public var modes: DistanceModeSwitch.Configuration
    public var trackpad: AirTrackpad.Configuration
    public var handoffTime: Double
    public var handoffDistance: Double

    public init(eyeFilter: OneEuroParameters, eyeDepthFilter: OneEuroParameters, tipDepthFilter: OneEuroParameters,
                minimumFaceConfidence: Double, faceHold: Double, gapToleranceDegrees: Double, offScreenToTrackpad: Double,
                modes: DistanceModeSwitch.Configuration, trackpad: AirTrackpad.Configuration, handoffTime: Double, handoffDistance: Double) {
        self.eyeFilter = eyeFilter; self.eyeDepthFilter = eyeDepthFilter; self.tipDepthFilter = tipDepthFilter
        self.minimumFaceConfidence = minimumFaceConfidence; self.faceHold = faceHold; self.gapToleranceDegrees = gapToleranceDegrees
        self.offScreenToTrackpad = offScreenToTrackpad; self.modes = modes; self.trackpad = trackpad
        self.handoffTime = handoffTime; self.handoffDistance = handoffDistance
    }

    public static let standard = SpatialPointerConfiguration(
        eyeFilter: OneEuroParameters(minCutoff: 0.6, beta: 0.005, derivativeCutoff: 1, deadSpeed: 15),
        eyeDepthFilter: OneEuroParameters(minCutoff: 0.3, beta: 0.003, derivativeCutoff: 1, deadSpeed: 30),
        tipDepthFilter: OneEuroParameters(minCutoff: 0.8, beta: 0.005, derivativeCutoff: 1, deadSpeed: 40),
        minimumFaceConfidence: 0.35, faceHold: 0.35, gapToleranceDegrees: 6, offScreenToTrackpad: 2,
        modes: .standard, trackpad: .standard, handoffTime: 0.5, handoffDistance: 250)
}

/// One pointer position.
public struct PointerOutput: Equatable {
    public var time: Double
    public var mode: PointingMode
    /// The display under the cursor.
    public var displayID: UInt32?
    /// Global desktop points (Quartz: origin top-left of the primary display, y down).
    public var x: Double
    public var y: Double
    /// The smoothed sighting point and the pointing ray, when the face is tracked.
    public var eye: Vec3?
    public var ray: Ray?
    /// False while the ray points past every screen and the cursor is holding its last position.
    public var onScreen: Bool
    /// The distance reading the mode switch saw (1 or more is far).
    public var farness: Double = 0
}

/// Turns face and hand tracking into a cursor position on any calibrated screen.
///
/// In ray mode the cursor is where the line from the user's sighting eye through their fingertip meets a screen,
/// computed from the current eye position every frame, so moving the chair or the head does not invalidate the
/// calibration. Far from the screens it switches to the air trackpad (`DistanceModeSwitch`), and while the face is
/// lost it uses the Phase 0 four-point mapping. Every switch goes through a `Handoff`, so the cursor never jumps.
public struct SpatialPointer {
    public private(set) var model: SpatialModel
    public var configuration: SpatialPointerConfiguration
    /// Every display on the desktop, calibrated or not, so the trackpad can reach all of them.
    public var desktop: [UInt32: DesktopRect]
    public private(set) var mode: PointingMode?
    public private(set) var lastRay: Ray?
    private var eyeLateral: OneEuroFilter2D
    private var eyeDepth: OneEuroFilter2D
    private var tipDepth: OneEuroFilter2D
    private var eye: Vec3?
    private var lastFaceTime: Double?
    private var modeSwitch: DistanceModeSwitch
    private var trackpad: AirTrackpad
<<<<<<< HEAD
=======
    /// Millimetres per image pixel for the hand on the trackpad, fixed for each stroke: the fingertip's depth is noisy
    /// at a distance, and letting it rescale the hand's position would move the cursor while the hand holds still.
    private var strokeScale: Double?
>>>>>>> origin/capy/phase-4-any-screen
    private var handoff: Handoff
    private var lastShown: (x: Double, y: Double)?
    private var offScreenSince: Double?

    public init(model: SpatialModel, desktop: [UInt32: DesktopRect]? = nil, configuration: SpatialPointerConfiguration = .standard) {
        self.model = model; self.configuration = configuration
        self.desktop = desktop ?? Dictionary(uniqueKeysWithValues: model.screens.map { ($0.displayID, $0.bounds) })
        eyeLateral = OneEuroFilter2D(configuration.eyeFilter)
        eyeDepth = OneEuroFilter2D(configuration.eyeDepthFilter)
        tipDepth = OneEuroFilter2D(configuration.tipDepthFilter)
        modeSwitch = DistanceModeSwitch(configuration: configuration.modes)
        trackpad = AirTrackpad(configuration: configuration.trackpad)
        handoff = Handoff(absorbTime: configuration.handoffTime, absorbDistance: configuration.handoffDistance)
    }

    /// Forgets the aim: the next pointing hand starts fresh. The learned eye position is kept.
    public mutating func reset() {
        mode = nil; lastShown = nil; lastRay = nil; offScreenSince = nil
<<<<<<< HEAD
        tipDepth.reset(); trackpad.clutch(); handoff.clear(); modeSwitch.reset()
=======
        tipDepth.reset(); trackpad.clutch(); strokeScale = nil; handoff.clear(); modeSwitch.reset()
>>>>>>> origin/capy/phase-4-any-screen
    }

    /// The last smoothed sighting point, however old.
    public var lastEye: Vec3? { eye }

    /// Points of handoff offset still being absorbed: how far the cursor would have jumped without it.
    public var handoffOffset: Double { handoff.magnitude }

    /// The display containing a global point.
    public func display(at x: Double, _ y: Double) -> UInt32? {
        desktop.first { $0.value.contains(x: x, y: y) }?.key
    }

    /// The smoothed sighting point, while the face is fresh.
    public func sightingPoint(at time: Double) -> Vec3? {
        guard let eye, let seen = lastFaceTime, time - seen <= configuration.faceHold else { return nil }
        return eye
    }

    /// Feeds the face, when this frame has one, so the eye stays current even when no hand is pointing.
    public mutating func observe(face: FaceEstimate?, at time: Double) {
        guard let face, face.confidence >= configuration.minimumFaceConfidence else { return }
        let raw = model.user.sightingPoint(left: Vec3(face.leftEye), right: Vec3(face.rightEye))
        guard raw.finite else { return }
        if let seen = lastFaceTime, time - seen > configuration.faceHold { eyeLateral.reset(); eyeDepth.reset() }
        eyeLateral.parameters = configuration.eyeFilter; eyeDepth.parameters = configuration.eyeDepthFilter
        let lateral = eyeLateral.update(Point(raw.x, raw.y), at: time)
        let depth = eyeDepth.update(Point(raw.z, 0), at: time).x
        eye = Vec3(lateral.x, lateral.y, depth)
        lastFaceTime = time
    }

    /// One frame: the face (if seen this frame), the hand that aims, and whether it is in the pointing pose. Nil
    /// while nothing is aimed; the trackpad clutches.
    public mutating func update(time: Double, face: FaceEstimate?, hand: TrackedHand?, pointing: Bool) -> PointerOutput? {
        observe(face: face, at: time)
        guard pointing, let hand, let tip = FingertipLocator.locate(hand, intrinsics: model.intrinsics) else {
<<<<<<< HEAD
            trackpad.clutch(); tipDepth.reset()
=======
            trackpad.clutch(); tipDepth.reset(); strokeScale = nil
>>>>>>> origin/capy/phase-4-any-screen
            return nil
        }
        var fingertip = model.user.fingertip(tip.position)
        tipDepth.parameters = configuration.tipDepthFilter
        let depth = tipDepth.update(Point(fingertip.z, 0), at: time).x
        fingertip = fingertip * (depth / fingertip.z)

        let eyeNow = sightingPoint(at: time)
        let screens = model.screens.map { (id: $0.displayID, plane: $0.plane) }
        var hit: ScreenHit?
        var ray: Ray?
        if let eyeNow {
            let r = Ray(origin: eyeNow, through: fingertip)
            ray = r
            hit = RayCaster.pick(r, screens: screens, gapTolerance: configuration.gapToleranceDegrees * .pi / 180)
        }
        lastRay = ray
        offScreenSince = eyeNow != nil && hit == nil ? (offScreenSince ?? time) : nil

        let viewer = eyeNow ?? fingertip + fingertip.normalized * 400
        let reference = hit.flatMap { model.screen($0.displayID) } ?? lastShown.flatMap { display(at: $0.x, $0.y) }.flatMap { model.screen($0) }
            ?? model.screens.first
        var farness = modeSwitch.farness(eyeDistanceMM: viewer.length,
                                         angularWidthDegrees: reference.map { $0.plane.angularWidth(from: viewer) * 180 / .pi })
        let uncalibrated = desktop.keys.filter { model.screen($0) == nil }
        if !uncalibrated.isEmpty {
            if let since = offScreenSince, time - since >= configuration.offScreenToTrackpad { farness = max(farness, 2) }
            if let shown = lastShown, let id = display(at: shown.x, shown.y), uncalibrated.contains(id) { farness = max(farness, 2) }
        }
        let relative = modeSwitch.update(farness: farness, at: time)
        let next: PointingMode = relative ? .trackpad : eyeNow != nil ? .ray : .fallback

        var raw: (x: Double, y: Double)
        switch next {
        case .trackpad:
            if mode != .trackpad {
                let start = lastShown ?? desktop.values.first.map { $0.point(normalized: 0.5, 0.5) } ?? (0, 0)
                trackpad.configuration = configuration.trackpad
<<<<<<< HEAD
                trackpad.engage(at: start); handoff.clear()
            }
            let scale = depth / model.intrinsics.focalLength
=======
                trackpad.engage(at: start); handoff.clear(); strokeScale = nil
            }
            let scale = strokeScale ?? depth / model.intrinsics.focalLength
            strokeScale = scale
>>>>>>> origin/capy/phase-4-any-screen
            let hand = Point(tip.image.x * model.intrinsics.width * scale, tip.image.y * model.intrinsics.height * scale)
            raw = trackpad.update(hand: hand, at: time, screens: Array(desktop.values))
        case .ray:
            guard let hit, let bounds = desktop[hit.displayID] ?? model.screen(hit.displayID)?.bounds else {
                guard let shown = lastShown else { return nil }
                mode = next
                return PointerOutput(time: time, mode: next, displayID: display(at: shown.x, shown.y), x: shown.x, y: shown.y,
                                     eye: eyeNow, ray: ray, onScreen: false, farness: farness)
            }
            raw = bounds.point(normalized: hit.s, hit.t)
        case .fallback:
            guard let position = fallbackPosition(tip.image) else {
                guard let shown = lastShown else { return nil }
                mode = next
                return PointerOutput(time: time, mode: next, displayID: display(at: shown.x, shown.y), x: shown.x, y: shown.y,
                                     eye: nil, ray: nil, onScreen: false, farness: farness)
            }
            raw = position
        }

        if mode != next, next != .trackpad, let shown = lastShown {
            handoff.begin(displayed: shown, model: raw, holding: next == .fallback, at: time)
        }
        mode = next
        var shown = next == .trackpad ? raw : handoff.apply(raw, at: time)
        shown = AirTrackpad.clamp(shown, to: Array(desktop.values))
        lastShown = shown
        return PointerOutput(time: time, mode: next, displayID: display(at: shown.x, shown.y), x: shown.x, y: shown.y,
                             eye: eyeNow, ray: ray, onScreen: true, farness: farness)
    }

    /// The Phase 0 mapping's position for a fingertip: on the display the cursor is on if the mapping lands inside
    /// it, else on the first calibrated display whose mapping does.
    private func fallbackPosition(_ image: Point) -> (x: Double, y: Double)? {
        let current = lastShown.flatMap { display(at: $0.x, $0.y) }
        let ordered = model.screens.sorted { a, _ in a.displayID == current }
        var best: (x: Double, y: Double)?
        for screen in ordered {
            guard let mapped = screen.fallback?.map(image), let bounds = desktop[screen.displayID] ?? Optional(screen.bounds) else { continue }
            let inside = (-0.03...1.03).contains(mapped.x) && (-0.03...1.03).contains(mapped.y)
            let p = bounds.point(normalized: min(1, max(0, mapped.x)), min(1, max(0, mapped.y)))
            if inside { return p }
            if best == nil, screen.displayID == current { best = p }
        }
        return best
    }

    /// Degrees between the current pointing ray and a target on a display: the residual of a one-target spot check.
    public func residualDegrees(toward target: Point, on displayID: UInt32) -> Double? {
        guard let ray = lastRay, let screen = model.screen(displayID) else { return nil }
        return ray.direction.angle(to: screen.plane.point(s: target.x, t: target.y) - ray.origin) * 180 / .pi
    }
}
