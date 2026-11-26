import Foundation
import Gestures
import Perception

/// How this user points, as solved by calibration.
public struct UserGeometry: Codable, Equatable, Sendable {
    /// Multiplies face-derived positions: absorbs an iris that is not 11.7 mm, glasses, and a field-of-view error.
    public var eyeScale: Double
    /// Multiplies hand-derived positions: absorbs a hand larger or smaller than MediaPipe's average.
    public var handScale: Double
    /// Where along the line from the left to the right eye the user sights along their finger: 0 is the left eye,
    /// 1 the right, 0.5 the bridge of the nose. Most people sight with their dominant eye.
    public var sightingBlend: Double
    /// Multiplies the depth (z) of every tracked position: absorbs the camera's unknown field of view. An assumed focal
    /// length that is off by a factor stretches all depths by that factor and leaves x and y alone.
    public var depthScale: Double

    public init(eyeScale: Double = 1, handScale: Double = 1, sightingBlend: Double = 0.5, depthScale: Double = 1) {
        self.eyeScale = eyeScale; self.handScale = handScale; self.sightingBlend = sightingBlend; self.depthScale = depthScale
    }

    public static let uncalibrated = UserGeometry()

    private func corrected(_ p: Vec3) -> Vec3 { Vec3(p.x, p.y, p.z * depthScale) }

    /// The sighting point in the camera frame from raw (unscaled) eye positions.
    public func sightingPoint(left: Vec3, right: Vec3) -> Vec3 {
        corrected(Vec3.mix(left, right, sightingBlend)) * eyeScale
    }

    /// The fingertip in the camera frame from its raw position.
    public func fingertip(_ raw: Vec3) -> Vec3 { corrected(raw) * handScale }
}

/// One screen as calibration placed it.
public struct CalibratedScreen: Codable, Equatable {
    public var displayID: UInt32
    /// Where the display sits on the desktop, in global points, when it was calibrated.
    public var bounds: DesktopRect
    public var plane: ScreenPlane
    /// The size calibration started from, and where it came from.
    public var reportedSize: PhysicalSize
    /// The Phase 0 four-point mapping from fingertip image position to this display, captured from the same
    /// pointing samples at the first seat. Used when the face is lost.
    public var fallback: Calibration?

    public init(displayID: UInt32, bounds: DesktopRect, plane: ScreenPlane, reportedSize: PhysicalSize, fallback: Calibration?) {
        self.displayID = displayID; self.bounds = bounds; self.plane = plane; self.reportedSize = reportedSize; self.fallback = fallback
    }

    /// The physical size to use for this screen: the calibrated plane's.
    public var size: PhysicalSize { PhysicalSize(widthMM: plane.widthMM, heightMM: plane.heightMM, source: .calibrated) }
}

/// Everything the spatial pointer needs for one camera, stored with Settings. Screen poses are in that camera's
/// frame, so the model stays valid when the user moves; it is invalid when the camera or a screen moves.
public struct SpatialModel: Codable, Equatable {
    public static let currentVersion = 1
    public var version: Int
    public var cameraID: String
    public var intrinsics: CameraIntrinsics
    public var screens: [CalibratedScreen]
    public var user: UserGeometry
    /// The user's sighting point during calibration, for the recalibration heuristics.
    public var calibrationEye: Vec3
    /// The user's interocular distance learned by the face estimator, in millimetres; a later change means the
    /// face scale no longer matches (for example glasses on or off).
    public var interocularMM: Double?
    /// Root-mean-square pointing residual of the calibration, in degrees.
    public var residualDegrees: Double

    public init(cameraID: String, intrinsics: CameraIntrinsics, screens: [CalibratedScreen], user: UserGeometry,
                calibrationEye: Vec3, interocularMM: Double?, residualDegrees: Double) {
        version = Self.currentVersion
        self.cameraID = cameraID; self.intrinsics = intrinsics; self.screens = screens; self.user = user
        self.calibrationEye = calibrationEye; self.interocularMM = interocularMM; self.residualDegrees = residualDegrees
    }

    public func screen(_ id: UInt32) -> CalibratedScreen? { screens.first { $0.displayID == id } }

    /// Whether the desktop still matches: the same displays at the same places.
    public func matches(desktop: [(id: UInt32, bounds: DesktopRect)]) -> Bool {
        Set(screens.map(\.displayID)).isSubset(of: Set(desktop.map(\.id))) &&
            screens.allSatisfy { screen in desktop.contains { $0.id == screen.displayID && $0.bounds == screen.bounds } }
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(self)
    }

    public static func decode(_ data: Data) throws -> SpatialModel {
        let model = try JSONDecoder().decode(SpatialModel.self, from: data)
        guard model.version == currentVersion else {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Unsupported spatial model version \(model.version)"))
        }
        return model
    }
}
