import Foundation
import Spatial

/// What the simulated user does, in order, after calibrating.
public enum SceneStep {
    /// Moves the head (chair, standing up, walking) to a new pose over some seconds, hand down.
    case move(to: HeadPose, seconds: Double)
    /// Points at `count` random targets on `displays` (all when nil), with the face hidden for part of each hold
    /// when `faceHidden`.
    case aim(count: Int, displays: [UInt32]? = nil, faceHidden: Bool = false)
    /// Moves the pointing hand around for some seconds, as on a trackpad, with occasional clutches.
    case wander(seconds: Double)
    /// Points at one target so the pointer's residual can be checked.
    case spotCheck
    /// Knocks the camera: it rotates by this rotation vector (radians) relative to the world.
    case bump(Vec3)
}

/// A synthetic room: screens, where the user calibrates, and what they do.
public struct SpatialScene {
    public var name: String
    public var screens: [TrueScreen]
    public var seat: HeadPose
    /// Where the head goes for the second round of calibration, relative to `seat`.
    public var secondSeat: Vec3
    public var steps: [SceneStep]
    /// Changes between absolute and trackpad pointing that the script calls for.
    public var expectedModeChanges: ClosedRange<Int>
    /// Whether something happens that should make the recalibration monitor speak up.
    public var invalidatesCalibration: Bool
    /// The screen the camera is on, as the app would tell calibration.
    public var cameraMount: (displayID: UInt32, mount: CameraMount)?

    public init(name: String, cameraMount: (displayID: UInt32, mount: CameraMount)? = nil, screens: [TrueScreen], seat: HeadPose, secondSeat: Vec3 = Vec3(-200, 0, 0), steps: [SceneStep],
                expectedModeChanges: ClosedRange<Int> = 0...0, invalidatesCalibration: Bool = false) {
        self.name = name; self.screens = screens; self.seat = seat; self.secondSeat = secondSeat; self.steps = steps
        self.expectedModeChanges = expectedModeChanges; self.invalidatesCalibration = invalidatesCalibration
        self.cameraMount = cameraMount
    }
}

public enum SceneLibrary {
    /// A laptop display seen from its own camera, which sits in the bezel above it and tilts with the lid, so in the
    /// camera's frame the display is upright however far the lid is opened, apart from a slight `tiltDegrees` of
    /// assembly.
    static func laptop(id: UInt32, widthMM: Double, heightMM: Double, points: (Double, Double), tiltDegrees: Double = 1) -> TrueScreen {
        let tilt = tiltDegrees * .pi / 180
        let down = Vec3(0, cos(tilt), sin(tilt))
        let top = Vec3(0, 10, 0)
        let plane = ScreenPlane(centre: top + down * (heightMM / 2), right: Vec3(-1, 0, 0), down: down, widthMM: widthMM, heightMM: heightMM)
        return TrueScreen(displayID: id, plane: plane, bounds: DesktopRect(x: 0, y: 0, width: points.0, height: points.1),
                          reportedMM: (widthMM, heightMM))
    }

    /// A monitor with its image centre at `centre`, swung about the vertical by `swingDegrees` (positive turns its face
    /// toward the camera's -x, the user's right), upright.
    static func monitor(id: UInt32, centre: Vec3, swingDegrees: Double, widthMM: Double, heightMM: Double,
                        bounds: DesktopRect, reported: Bool = true) -> TrueScreen {
        let a = swingDegrees * .pi / 180
        let right = Vec3(-cos(a), 0, -sin(a))
        let plane = ScreenPlane(centre: centre, right: right, down: Vec3(0, 1, 0), widthMM: widthMM, heightMM: heightMM)
        return TrueScreen(displayID: id, plane: plane, bounds: bounds, reportedMM: reported ? (widthMM, heightMM) : nil)
    }

    static func checks(_ steps: [SceneStep]) -> [SceneStep] {
        var out: [SceneStep] = []
        for (i, step) in steps.enumerated() {
            out.append(step)
            if i % 2 == 1 { out.append(.spotCheck) }
        }
        return out + [.spotCheck, .spotCheck]
    }

    public static let laptop13 = SpatialScene(
        name: "laptop-13in-chair-moves", cameraMount: (1, .builtIn),
        screens: [laptop(id: 1, widthMM: 286, heightMM: 179, points: (1470, 919))],
        seat: HeadPose(midpoint: Vec3(0, -120, 550)),
        steps: checks([.aim(count: 8), .move(to: HeadPose(midpoint: Vec3(160, -100, 760), yaw: 0.1), seconds: 1.5), .aim(count: 10),
                       .move(to: HeadPose(midpoint: Vec3(-170, -150, 430), yaw: -0.15), seconds: 1.5), .aim(count: 10)]))

    public static let notebook10 = SpatialScene(
        name: "notebook-10in-close", cameraMount: (1, .builtIn),
        screens: [laptop(id: 1, widthMM: 215, heightMM: 135, points: (1280, 800), tiltDegrees: 20)],
        seat: HeadPose(midpoint: Vec3(0, -110, 400)),
        secondSeat: Vec3(-160, 0, 0),
        steps: checks([.aim(count: 8), .move(to: HeadPose(midpoint: Vec3(60, -90, 310)), seconds: 1.2), .aim(count: 10),
                       .move(to: HeadPose(midpoint: Vec3(-110, -130, 520), yaw: 0.12), seconds: 1.5), .aim(count: 10)]))

    public static let deskDual: [TrueScreen] = [
        laptop(id: 1, widthMM: 302, heightMM: 196, points: (1512, 982)),
        monitor(id: 2, centre: Vec3(-500, -90, -90), swingDegrees: -28, widthMM: 597, heightMM: 336,
                bounds: DesktopRect(x: 1512, y: -300, width: 2560, height: 1440))
    ]

    public static let desk = SpatialScene(
        name: "laptop-plus-27in-monitor", cameraMount: (1, .builtIn),
        screens: deskDual,
        seat: HeadPose(midpoint: Vec3(-150, -130, 600)),
        secondSeat: Vec3(180, 0, 0),
        steps: checks([.aim(count: 10), .move(to: HeadPose(midpoint: Vec3(-380, -150, 720), yaw: -0.2), seconds: 1.5), .aim(count: 12),
                       .move(to: HeadPose(midpoint: Vec3(80, -100, 470), yaw: 0.2), seconds: 1.5), .aim(count: 12)]))

    public static let distanceSweep = SpatialScene(
        name: "distance-sweep-30-to-80cm", cameraMount: (1, .builtIn),
        screens: deskDual,
        seat: HeadPose(midpoint: Vec3(-150, -130, 600)),
        secondSeat: Vec3(180, 0, 0),
        steps: checks([.aim(count: 6), .move(to: HeadPose(midpoint: Vec3(-150, -120, 300)), seconds: 1.5), .aim(count: 6),
                       .move(to: HeadPose(midpoint: Vec3(-200, -140, 800), yaw: -0.1), seconds: 2.0), .aim(count: 6),
                       .move(to: HeadPose(midpoint: Vec3(-100, -110, 420), yaw: 0.25), seconds: 1.5), .aim(count: 6),
                       .move(to: HeadPose(midpoint: Vec3(-250, -150, 700), yaw: -0.3), seconds: 1.5), .aim(count: 6)]))

    static let tripleBounds = [DesktopRect(x: -1920, y: 0, width: 1920, height: 1080), DesktopRect(x: 0, y: 0, width: 1920, height: 1080),
                               DesktopRect(x: 1920, y: 0, width: 1920, height: 1080)]

    public static let triple: [TrueScreen] = {
        let w = 531.0, h = 299.0, swing = 30.0 * .pi / 180
        let side = w / 2 + 15 + w / 2 * cos(swing)
        return [monitor(id: 11, centre: Vec3(side, 160, w / 2 * sin(swing)), swingDegrees: 30, widthMM: w, heightMM: h, bounds: tripleBounds[0]),
                monitor(id: 12, centre: Vec3(0, 160, 0), swingDegrees: 0, widthMM: w, heightMM: h, bounds: tripleBounds[1]),
                monitor(id: 13, centre: Vec3(-side, 160, w / 2 * sin(swing)), swingDegrees: -30, widthMM: w, heightMM: h, bounds: tripleBounds[2])]
    }()

    public static let tripleMonitors = SpatialScene(
        name: "three-24in-monitors-webcam", cameraMount: (12, .clippedOnTop),
        screens: triple,
        seat: HeadPose(midpoint: Vec3(0, 80, 900)),
        secondSeat: Vec3(-220, 0, 0),
        steps: checks([.aim(count: 12), .move(to: HeadPose(midpoint: Vec3(230, 100, 1000), yaw: 0.15), seconds: 1.5), .aim(count: 12),
                       .move(to: HeadPose(midpoint: Vec3(-200, 70, 780), yaw: -0.15), seconds: 1.5), .aim(count: 12)]))

    public static let cameraBump = SpatialScene(
        name: "webcam-knocked-after-calibration", cameraMount: (12, .clippedOnTop),
        screens: triple,
        seat: HeadPose(midpoint: Vec3(0, 80, 900)),
        secondSeat: Vec3(-220, 0, 0),
        steps: [.aim(count: 6), .spotCheck, .bump(Vec3(0.07, 0.03, 0)), .aim(count: 8), .spotCheck, .aim(count: 6), .spotCheck, .spotCheck, .spotCheck],
        invalidatesCalibration: true)

    public static let faceLoss = SpatialScene(
        name: "face-lost-while-aiming", cameraMount: (1, .builtIn),
        screens: [laptop(id: 1, widthMM: 286, heightMM: 179, points: (1470, 919))],
        seat: HeadPose(midpoint: Vec3(0, -120, 550)),
        steps: checks([.aim(count: 5), .move(to: HeadPose(midpoint: Vec3(150, -110, 700)), seconds: 1.5),
                       .aim(count: 12, faceHidden: true), .move(to: HeadPose(midpoint: Vec3(-120, -140, 460)), seconds: 1.5),
                       .aim(count: 12, faceHidden: true)]))

    public static let projector = SpatialScene(
        name: "projector-120in-across-room", cameraMount: (21, CameraMount(edge: .bottom, offsetMM: 50, toleranceMM: 40, tiltToleranceDegrees: 20)),
        screens: [monitor(id: 21, centre: Vec3(0, -800, -100), swingDegrees: 0, widthMM: 2657, heightMM: 1494,
                          bounds: DesktopRect(x: 0, y: 0, width: 1920, height: 1080), reported: false)],
        seat: HeadPose(midpoint: Vec3(200, -350, 1050), pitch: 0.2),
        secondSeat: Vec3(-300, 0, 0),
<<<<<<< HEAD
        steps: [.aim(count: 8), .spotCheck, .move(to: HeadPose(midpoint: Vec3(150, -500, 3200)), seconds: 3), .wander(seconds: 10),
=======
        steps: [.aim(count: 8), .spotCheck, .move(to: HeadPose(midpoint: Vec3(150, -500, 3200)), seconds: 3), .wander(seconds: 10), .aim(count: 6),
>>>>>>> origin/capy/phase-4-any-screen
                .move(to: HeadPose(midpoint: Vec3(250, -400, 1000), pitch: 0.2), seconds: 3), .aim(count: 8), .spotCheck, .spotCheck],
        expectedModeChanges: 2...2)

    public static let tvSofa = SpatialScene(
        name: "65in-tv-from-the-sofa", cameraMount: (31, .clippedOnTop),
        screens: [monitor(id: 31, centre: Vec3(0, 415, 0), swingDegrees: 0, widthMM: 1439, heightMM: 809,
                          bounds: DesktopRect(x: 0, y: 0, width: 1920, height: 1080))],
        seat: HeadPose(midpoint: Vec3(0, 150, 1100)),
        secondSeat: Vec3(-250, 0, 0),
<<<<<<< HEAD
        steps: [.aim(count: 6), .spotCheck, .move(to: HeadPose(midpoint: Vec3(150, 350, 2700), pitch: -0.05), seconds: 3), .wander(seconds: 15)],
=======
        steps: [.aim(count: 6), .spotCheck, .move(to: HeadPose(midpoint: Vec3(150, 350, 2700), pitch: -0.05), seconds: 3), .wander(seconds: 15), .aim(count: 6)],
>>>>>>> origin/capy/phase-4-any-screen
        expectedModeChanges: 1...1)

    public static let hover = SpatialScene(
        name: "standing-at-the-mode-threshold", cameraMount: (41, .clippedOnTop),
        screens: [monitor(id: 41, centre: Vec3(0, 350, 0), swingDegrees: 0, widthMM: 1209, heightMM: 680,
                          bounds: DesktopRect(x: 0, y: 0, width: 1920, height: 1080))],
        seat: HeadPose(midpoint: Vec3(0, 100, 1000)),
        secondSeat: Vec3(-250, 0, 0),
        steps: [.aim(count: 4), .move(to: HeadPose(midpoint: Vec3(50, 80, 1480)), seconds: 2), .wander(seconds: 8),
                .move(to: HeadPose(midpoint: Vec3(0, 90, 1560)), seconds: 1.5), .wander(seconds: 8),
                .move(to: HeadPose(midpoint: Vec3(-40, 100, 1440)), seconds: 1.5), .wander(seconds: 8)],
        expectedModeChanges: 0...1)

    public static let all: [SpatialScene] = [laptop13, notebook10, desk, distanceSweep, tripleMonitors, cameraBump, faceLoss,
                                             projector, tvSofa, hover]
}
