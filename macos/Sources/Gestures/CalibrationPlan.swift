import Foundation
import Perception

/// The physical and pixel size of a display, which decides how it should be calibrated.
public struct DisplayGeometry: Codable, Equatable {
    public enum SizeClass: String, Codable {
        /// A 10 to 12 inch notebook.
        case compact
        /// A 13 to 17 inch laptop.
        case laptop
        /// A desktop monitor up to about 34 inches, ultrawides included.
        case desktop
        /// A television or a projected image.
        case large
    }

    public var widthPoints: Double
    public var heightPoints: Double
    /// Physical size in millimetres when the system reports it; projectors and some TVs report nothing.
    public var widthMM: Double?
    public var heightMM: Double?
    /// The user said this is a TV or projector, which the system cannot tell.
    public var declaredLarge: Bool

    public init(widthPoints: Double, heightPoints: Double, widthMM: Double? = nil, heightMM: Double? = nil, declaredLarge: Bool = false) {
        self.widthPoints = widthPoints; self.heightPoints = heightPoints
        self.widthMM = widthMM; self.heightMM = heightMM; self.declaredLarge = declaredLarge
    }

    public var aspect: Double { widthPoints / max(1, heightPoints) }

    public var diagonalInches: Double? {
        guard let widthMM, let heightMM, widthMM > 50, heightMM > 50 else { return nil }
        return hypot(widthMM, heightMM) / 25.4
    }

    public var sizeClass: SizeClass {
        if declaredLarge { return .large }
        if let inches = diagonalInches {
            if inches <= 12.9 { return .compact }
            if inches <= 17.5 { return .laptop }
            return inches <= 34 ? .desktop : .large
        }
        // Without a physical size, pixels are the best guess: they are not the same as size, but a display of
        // more than 2.6 thousand points across is rarely a notebook.
        if widthPoints <= 1500 { return .laptop }
        return widthPoints <= 2700 ? .desktop : .large
    }
}

public struct CalibrationTarget: Equatable {
    /// Where the target is drawn, as fractions of the display.
    public let position: Point
    public let name: String
}

/// How to calibrate one display: which targets to show, in what order, and how well the result must agree with
/// the captures to be trusted. Every screen needs the four corners, and a fifth in the middle to average out noise and show whether the mapping bends; a big screen or a wide one has more room for the
/// hand's arc to bend the mapping, so it gets more.
public struct CalibrationPlan {
    public let targets: [CalibrationTarget]
    /// How far a capture may be from what the others predict, in display fractions, before it is asked for again.
    public let tolerance: Double

    public static func make(for display: DisplayGeometry) -> CalibrationPlan {
        func target(_ x: Double, _ y: Double, _ name: String) -> CalibrationTarget { CalibrationTarget(position: Point(x, y), name: name) }
        let class_ = display.sizeClass
        let inset = class_ == .large ? 0.1 : 0.12
        let near = inset, far = 1 - inset
        let corners = [target(near, near, "upper left"), target(far, near, "upper right"),
                       target(far, far, "lower right"), target(near, far, "lower left")]
        switch class_ {
        case .compact, .laptop, .desktop where display.aspect < 2:
            return CalibrationPlan(targets: corners + [target(0.5, 0.5, "center")], tolerance: 0.12)
        case .desktop:
            // Ultrawide: the hand sweeps a long arc, so add the middle of both edges and the center.
            return CalibrationPlan(targets: corners + [target(0.5, near, "top middle"), target(0.5, far, "bottom middle"),
                                                       target(0.5, 0.5, "center")], tolerance: 0.12)
        case .large:
            // Serpentine, so the hand never has to cross the whole screen between captures.
            return CalibrationPlan(targets: [target(near, near, "upper left"), target(0.5, near, "top middle"), target(far, near, "upper right"),
                                             target(far, 0.5, "middle right"), target(0.5, 0.5, "center"), target(near, 0.5, "middle left"),
                                             target(near, far, "lower left"), target(0.5, far, "bottom middle"), target(far, far, "lower right")],
                                   tolerance: 0.12)
        }
    }

    /// Fits the captures, one per target in order. Nil when they cannot make a mapping (a row of points, a fold).
    public func fit(_ captures: [Point]) -> CalibrationFit? {
        guard captures.count == targets.count else { return nil }
        return Calibration.fit(camera: captures, desktop: targets.map(\.position))
    }

    /// The first capture that disagrees with the others by more than the tolerance, for a repeat.
    public func recapture(_ fit: CalibrationFit) -> Int? {
        let worst = fit.worst
        return worst.residual > tolerance ? worst.index : nil
    }
}
