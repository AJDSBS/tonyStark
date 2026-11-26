import Foundation
import Gestures
import Intent
import Perception

/// Where a person's hand is in the camera image when they point at a spot on the display. A short arm and a small
/// screen make the hand move little; a big screen takes a wide sweep of the arm, which bends the mapping: the hand
/// travels on an arc around the shoulder and sags at the sides.
public struct PointingModel: Equatable {
    /// Where the middle of the display lands in the image.
    public var center: Point
    /// The share of the image the display's width and height cover for a flat, linear mapping.
    public var spanX: Double
    public var spanY: Double
    /// Arm-arc nonlinearity: 0 is linear; larger bends the horizontal mapping the way a sweeping arm does.
    public var sweep: Double
    /// How far the hand drops at the sides, as a share of image height.
    public var sag: Double
    /// Scale change across the height, from the hand being nearer the camera when it is lower.
    public var keystone: Double

    public init(center: Point = Point(0.5, 0.5), spanX: Double, spanY: Double, sweep: Double = 0, sag: Double = 0, keystone: Double = 0) {
        self.center = center; self.spanX = spanX; self.spanY = spanY; self.sweep = sweep; self.sag = sag; self.keystone = keystone
    }

    /// The middle of the palm, in the image, for a fingertip meant for display position `p` (fractions of the display).
    public func palmCenter(forDisplay p: Point) -> Point {
        let a = p.x - 0.5, b = p.y - 0.5
        let horizontal = sweep > 0.01 ? tan(sweep * a) / (2 * tan(sweep / 2)) : a
        return Point(center.x + spanX * horizontal * (1 + keystone * b), center.y + spanY * b + sag * 4 * a * a)
    }
}

public enum DisplayKind: String, CaseIterable {
    case compact, laptop, laptopLarge = "laptop-large", desktop, ultrawide, tv, projector

    public var geometry: DisplayGeometry {
        switch self {
        case .compact: return DisplayGeometry(widthPoints: 1366, heightPoints: 768, widthMM: 223, heightMM: 125)
        case .laptop: return DisplayGeometry(widthPoints: 1440, heightPoints: 900, widthMM: 286, heightMM: 179)
        case .laptopLarge: return DisplayGeometry(widthPoints: 1728, heightPoints: 1117, widthMM: 345, heightMM: 215)
        case .desktop: return DisplayGeometry(widthPoints: 2560, heightPoints: 1440, widthMM: 597, heightMM: 336)
        case .ultrawide: return DisplayGeometry(widthPoints: 3440, heightPoints: 1440, widthMM: 800, heightMM: 335)
        case .tv: return DisplayGeometry(widthPoints: 3840, heightPoints: 2160, widthMM: 1218, heightMM: 685)
        // The system reports no physical size for a projector; the person says it is one.
        case .projector: return DisplayGeometry(widthPoints: 1920, heightPoints: 1080, declaredLarge: true)
        }
    }

    /// How far from the camera people sit: a bigger screen is used from farther away, which also keeps the hand, at arm's
    /// length from a big screen, small enough that its fingertip stays in the camera's view.
    var minimumDistance: Double {
        switch self {
        case .compact, .laptop: return 0.4
        case .laptopLarge: return 0.45
        case .desktop: return 0.5
        case .ultrawide: return 0.6
        case .tv: return 0.8
        case .projector: return 0.9
        }
    }

    /// A typical pointing model; each user varies it with their arm length and where they sit.
    var pointing: PointingModel {
        switch self {
        case .compact: return PointingModel(spanX: 0.30, spanY: 0.28, sweep: 0.15, sag: 0.005)
        case .laptop: return PointingModel(spanX: 0.40, spanY: 0.34, sweep: 0.3, sag: 0.012)
        case .laptopLarge: return PointingModel(spanX: 0.45, spanY: 0.38, sweep: 0.4, sag: 0.015)
        case .desktop: return PointingModel(spanX: 0.55, spanY: 0.42, sweep: 0.6, sag: 0.025, keystone: 0.04)
        case .ultrawide: return PointingModel(spanX: 0.74, spanY: 0.34, sweep: 0.9, sag: 0.03, keystone: 0.05)
        case .tv: return PointingModel(spanX: 0.68, spanY: 0.50, sweep: 0.9, sag: 0.045, keystone: 0.06)
        case .projector: return PointingModel(spanX: 0.74, spanY: 0.52, sweep: 1.0, sag: 0.06, keystone: 0.08)
        }
    }
}

/// One simulated person at one desk: their hand, camera, light, display, how they point, and how they use Tony Stark.
public struct SyntheticUser {
    public var id: String
    public var kind: DisplayKind
    public var sensor: SensorProfile
    public var pointing: PointingModel
    /// How quickly they respond to a prompt, in seconds.
    public var reaction: Double
    /// How long the system's permission dialogs take this person.
    public var cameraPermissionSeconds: Double
    public var accessibilityPermissionSeconds: Double
    /// The options they turn on.
    public var accessibility: AccessibilityOptions

    public var display: DisplayGeometry { kind.geometry }

    /// A fixed point (the camera sees the world differently for each kind of user), by axis, for slicing the scorecard.
    public var segments: [(axis: String, value: String)] {
        let scale = sensor.handScale
        return [("display", kind.rawValue),
                ("light", sensor.lighting.name),
                ("tremor", sensor.tremor.map { $0.amplitudeMM > 2 ? "strong" : "mild" } ?? "none"),
                ("fingers", sensor.flexibility == .typical ? "typical" : "stiff"),
                ("hand", scale < 0.95 ? "small" : scale > 1.1 ? "large" : "medium")]
    }

    public var tremulous: Bool { sensor.tremor != nil }
    public var needsAssistance: Bool { accessibility != AccessibilityOptions() }

    /// The interaction profile that results once onboarding has fitted `pose`.
    public func interaction(pose: PersonalPoseProfile, adapts: Bool = true, lightingCompensation: Bool = true) -> InteractionProfile {
        InteractionProfile(grammar: .unified, accessibility: accessibility, pose: pose, adaptsToUser: adapts,
                           compensatesLighting: lightingCompensation)
    }

    /// What the display looks like to the engine: one display at the origin, in points.
    public var layout: StaticDisplayLayout {
        StaticDisplayLayout(displays: [.init(id: 1, name: id, frame: CGRect(x: 0, y: 0, width: display.widthPoints, height: display.heightPoints))])
    }
}

public enum Population {
    private static let lightings: [LightingCondition] = [.office, .dim, .office, .backlit, .office, .harsh, .office, .flickering, .dim,
                                                         .office, .backlit, .veryDim, .flickering, .harsh]
    private static let scales = [1.0, 0.8, 1.15, 0.9, 1.2, 1.0, 0.85, 1.1]
    private static let distances = [0.5, 0.6, 0.45, 0.7, 0.55, 0.4, 0.65, 0.5]
    private static let cameras: [(fps: ClosedRange<Double>, latency: Double, hz: Double)] = [
        (25...25, 30, 60), (25...60, 25, 60), (45...45, 20, 120), (60...60, 15, 120)
    ]
    /// Which users shake and which have stiff fingers.
    private static let mildTremor: Set<Int> = [3, 11, 19, 26]
    private static let strongTremor: Set<Int> = [6, 17, 24]
    private static let stiff: Set<Int> = [4, 9, 14, 21, 27]

    /// 28 people spread across the axes, plus four who use accessibility options. Everything is a fixed function of the
    /// index, so the same population is drawn on every run.
    public static func standard() -> [SyntheticUser] {
        var users: [SyntheticUser] = []
        for i in 0..<28 {
            let kind = DisplayKind.allCases[i % DisplayKind.allCases.count]
            var random = SeededRandom(seed: UInt64(i) * 7919 + 17)
            let camera = cameras[i % cameras.count]
            var sensor = SensorProfile(name: "user-\(i)", fps: camera.fps, latencyMs: camera.latency,
                                       handScale: scales[i % scales.count], distance: distances[(i / 2) % distances.count],
                                       handedness: i % 2 == 0 ? .right : .left, displayHz: camera.hz)
            sensor.lighting = lightings[i % lightings.count]
            if mildTremor.contains(i) { sensor.tremor = .mild }
            if strongTremor.contains(i) { sensor.tremor = .strong }
            if stiff.contains(i) { sensor.flexibility = .stiff }
            users.append(make(index: i, kind: kind, sensor: sensor, random: &random, accessibility: AccessibilityOptions()))
        }
        func assisted(_ i: Int, _ kind: DisplayKind, tweak: (inout SensorProfile) -> Void, options: AccessibilityOptions) -> SyntheticUser {
            var random = SeededRandom(seed: UInt64(i) * 7919 + 17)
            let camera = cameras[i % cameras.count]
            var sensor = SensorProfile(name: "user-\(i)", fps: camera.fps, latencyMs: camera.latency, handScale: scales[i % scales.count],
                                       distance: distances[(i / 2) % distances.count], handedness: i % 2 == 0 ? .right : .left, displayHz: camera.hz)
            tweak(&sensor)
            return make(index: i, kind: kind, sensor: sensor, random: &random, accessibility: options)
        }
        users.append(assisted(28, .laptop, tweak: { _ in }, options: AccessibilityOptions(oneHanded: true)))
        users.append(assisted(29, .desktop, tweak: { $0.tremor = .mild; $0.flexibility = .stiff },
                              options: AccessibilityOptions(dwellClick: DwellConfig(seconds: 1.0))))
        users.append(assisted(30, .desktop, tweak: { $0.tremor = .strong },
                              options: AccessibilityOptions(stabilization: .strong, timeScale: 2)))
        users.append(assisted(31, .tv, tweak: { $0.lighting = .dim; $0.handScale = 0.8 }, options: AccessibilityOptions(reduceMotion: true)))
        return users
    }

    private static func make(index: Int, kind: DisplayKind, sensor: SensorProfile, random: inout SeededRandom,
                             accessibility: AccessibilityOptions) -> SyntheticUser {
        var pointing = kind.pointing
        // Arm length and where they sit change how far the hand travels and where the middle of the screen lands.
        let reach = random.uniform(0.88, 1.15)
        pointing.spanX *= reach; pointing.spanY *= reach
        pointing.center = Point(0.5 + random.uniform(-0.05, 0.05), 0.5 + random.uniform(-0.05, 0.05))
        pointing.sweep *= random.uniform(0.85, 1.15); pointing.sag *= random.uniform(0.8, 1.2)
        let id = "u\(index)-\(kind.rawValue)"
        var sensor = sensor
        sensor.distance = max(sensor.distance, kind.minimumDistance)
        return SyntheticUser(id: id, kind: kind, sensor: sensor, pointing: pointing,
                             reaction: random.uniform(0.45, 0.95) * (sensor.tremor == nil ? 1 : 1.3),
                             cameraPermissionSeconds: random.uniform(3, 9), accessibilityPermissionSeconds: random.uniform(15, 40),
                             accessibility: accessibility)
    }
}
