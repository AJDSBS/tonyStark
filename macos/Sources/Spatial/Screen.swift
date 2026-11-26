import Foundation

/// A rectangle in global desktop points: Quartz coordinates, origin at the top-left of the primary display, y down
/// (the same space as `CGDisplayBounds` and Intent's `DisplayLayout`). AppKit's screen frames are y-up; convert
/// with `appKitY`.
public struct DesktopRect: Codable, Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x; self.y = y; self.width = width; self.height = height
    }

    public var maxX: Double { x + width }
    public var maxY: Double { y + height }

    public func contains(x px: Double, y py: Double) -> Bool { px >= x && px < maxX && py >= y && py < maxY }

    /// Global point of a normalized position (0...1 from the top-left corner).
    public func point(normalized s: Double, _ t: Double) -> (x: Double, y: Double) { (x + s * width, y + t * height) }

    /// Normalized position of a global point; outside 0...1 when the point is off this rectangle.
    public func normalized(x px: Double, y py: Double) -> (s: Double, t: Double) { ((px - x) / width, (py - y) / height) }

    /// AppKit's y for a Quartz y, given the primary display's height in points.
    public static func appKitY(_ quartzY: Double, primaryHeight: Double) -> Double { primaryHeight - quartzY }
}

/// Where a display's physical size came from.
public enum PhysicalSizeSource: String, Codable, Equatable, Sendable {
    /// The display reported it (EDID through `CGDisplayScreenSize`) and it passed the plausibility checks.
    case reported
    /// The report was missing or implausible, so the size assumes `PhysicalSize.assumedPointsPerInch`.
    /// Treat it as a guess: angular sizes and calibration priors that use it are approximate.
    case assumedDensity
    /// The user typed it in or placed the screen themselves (projectors, TVs).
    case userEntered
    /// Solved by the spatial calibration from pointing.
    case calibrated
}

public struct PhysicalSize: Codable, Equatable, Sendable {
    public var widthMM: Double
    public var heightMM: Double
    public var source: PhysicalSizeSource

    public init(widthMM: Double, heightMM: Double, source: PhysicalSizeSource) {
        self.widthMM = widthMM; self.heightMM = heightMM; self.source = source
    }

    /// Typical macOS UI density in points per inch (Retina displays run about 2 pixels per point at roughly this).
    public static let assumedPointsPerInch = 110.0

    public var isGuess: Bool { source == .assumedDensity }
    public var diagonalInches: Double { hypot(widthMM, heightMM) / 25.4 }

    /// Millimetres per display point across, for a display `points` wide.
    public func millimetresPerPoint(widthPoints points: Double) -> Double { widthMM / max(1, points) }

    /// The physical size for a display whose report may be wrong. EDID data is often missing (projectors, some
    /// adapters report 0 × 0), encodes the aspect ratio instead of a size (16 × 9 or 160 × 90 mm), or is otherwise
    /// inconsistent with the pixels. Any of those falls back to `assumedPointsPerInch` on the display's size in
    /// points, flagged as `.assumedDensity`.
    public static func resolve(reportedWidthMM: Double?, reportedHeightMM: Double?, widthPoints: Double, heightPoints: Double) -> PhysicalSize {
        let assumed = PhysicalSize(widthMM: widthPoints / assumedPointsPerInch * 25.4,
                                   heightMM: heightPoints / assumedPointsPerInch * 25.4, source: .assumedDensity)
        guard let w = reportedWidthMM, let h = reportedHeightMM, w.isFinite, h.isFinite,
              widthPoints > 0, heightPoints > 0 else { return assumed }
        guard w >= 60, h >= 40, w <= 4000, h <= 3000 else { return assumed }
        let aspectMismatch = abs(log((w / h) / (widthPoints / heightPoints)))
        guard aspectMismatch < 0.12 else { return assumed }
        let pointsPerInch = widthPoints / (w / 25.4)
        guard (8...220).contains(pointsPerInch) else { return assumed }
        return PhysicalSize(widthMM: w, heightMM: h, source: .reported)
    }
}

/// The physical size macOS reports for a display, behind a protocol so it can be faked. On a Mac it wraps
/// `CGDisplayScreenSize` and `CGDisplayBounds`.
public protocol DisplaySizeProviding {
    var displayIDs: [UInt32] { get }
    func bounds(of id: UInt32) -> DesktopRect?
    /// The size the display reports in millimetres, or nil when it reports nothing.
    func reportedSizeMM(of id: UInt32) -> (width: Double, height: Double)?
}

extension DisplaySizeProviding {
    public func physicalSize(of id: UInt32) -> PhysicalSize? {
        guard let b = bounds(of: id) else { return nil }
        let reported = reportedSizeMM(of: id)
        return PhysicalSize.resolve(reportedWidthMM: reported?.width, reportedHeightMM: reported?.height,
                                    widthPoints: b.width, heightPoints: b.height)
    }
}

/// A flat rectangular screen in the camera frame.
///
/// The screen frame has its origin at the centre of the image area, +u along increasing display x (to the right as
/// the viewer sees it), +v along increasing display y (down, as in Quartz) and +w = u × v pointing into the screen,
/// away from the viewer. The viewer is in front when `(eye - centre) · w < 0`. `rotation`'s columns are u, v, w.
public struct ScreenPlane: Codable, Equatable, Sendable {
    public var centre: Vec3
    public var rotation: Mat3
    public var widthMM: Double
    public var heightMM: Double

    public init(centre: Vec3, rotation: Mat3, widthMM: Double, heightMM: Double) {
        self.centre = centre; self.rotation = rotation; self.widthMM = widthMM; self.heightMM = heightMM
    }

    /// A plane from its right and down directions; they are orthonormalized.
    public init(centre: Vec3, right: Vec3, down: Vec3, widthMM: Double, heightMM: Double) {
        let u = right.normalized
        let v = (down - u * u.dot(down)).normalized
        self.init(centre: centre, rotation: Mat3(columns: u, v, u.cross(v)), widthMM: widthMM, heightMM: heightMM)
    }

    public var right: Vec3 { rotation.c0 }
    public var down: Vec3 { rotation.c1 }
    /// Into the screen, away from the viewer.
    public var inward: Vec3 { rotation.c2 }
    /// Out of the screen, toward the viewer.
    public var facing: Vec3 { -rotation.c2 }

    /// Camera-frame point of a normalized position (0...1 from the top-left corner of the image area).
    public func point(s: Double, t: Double) -> Vec3 {
        centre + right * ((s - 0.5) * widthMM) + down * ((t - 0.5) * heightMM)
    }

    /// Normalized position of a camera-frame point projected onto the plane.
    public func normalized(_ p: Vec3) -> (s: Double, t: Double) {
        let d = p - centre
        return (d.dot(right) / widthMM + 0.5, d.dot(down) / heightMM + 0.5)
    }

    public func isInFront(_ eye: Vec3) -> Bool { (eye - centre).dot(inward) < 0 }

    /// The angle in radians the screen's width subtends at `eye`, measured across its centre.
    public func angularWidth(from eye: Vec3) -> Double {
        (point(s: 0, t: 0.5) - eye).angle(to: point(s: 1, t: 0.5) - eye)
    }
}
