import Foundation

public enum CaptureResolution: String, Codable, CaseIterable, Equatable {
    case vga, hd720

    public var width: Int { self == .vga ? 640 : 1280 }
    public var height: Int { self == .vga ? 480 : 720 }
}

public enum ThermalLevel: Int, Comparable, Equatable {
    case nominal, fair, serious, critical
    public static func < (a: ThermalLevel, b: ThermalLevel) -> Bool { a.rawValue < b.rawValue }
}

/// What the camera should be doing right now.
public struct CaptureQuality: Equatable {
    public var resolution: CaptureResolution
    /// Frames per second the pipeline will process at most.
    public var maxFPS: Double
    /// 0 is full quality; each step trades smoothness for heat and battery.
    public var level: Int
}

/// Steps capture down when the Mac runs hot or in Low Power Mode, and back up when it recovers,
/// so the cursor slows down gracefully instead of the whole pipeline stuttering. It steps down at
/// once, because heat does not wait, and up one level at a time after conditions have stayed
/// better for `recoveryDelay` seconds, so it does not flap around a threshold.
public struct QualityGovernor {
    public static let fullFPS = 60.0
    public let requested: CaptureResolution
    public let recoveryDelay: Double
    public private(set) var level = 0
    private var betterSince: Double?

    public init(requested: CaptureResolution, recoveryDelay: Double = 20) {
        self.requested = requested; self.recoveryDelay = recoveryDelay
    }

    /// The level that conditions call for.
    public static func targetLevel(thermal: ThermalLevel, lowPowerMode: Bool) -> Int {
        let fromHeat = thermal.rawValue
        return lowPowerMode ? max(fromHeat, 2) : fromHeat
    }

    public var quality: CaptureQuality {
        switch level {
        case 0: return CaptureQuality(resolution: requested, maxFPS: Self.fullFPS, level: 0)
        case 1: return CaptureQuality(resolution: requested, maxFPS: 30, level: 1)
        case 2: return CaptureQuality(resolution: .vga, maxFPS: 24, level: 2)
        default: return CaptureQuality(resolution: .vga, maxFPS: 15, level: 3)
        }
    }

    @discardableResult
    public mutating func update(thermal: ThermalLevel, lowPowerMode: Bool, at time: Double) -> CaptureQuality {
        let target = Self.targetLevel(thermal: thermal, lowPowerMode: lowPowerMode)
        if target > level {
            level = target; betterSince = nil
        } else if target < level {
            if betterSince == nil { betterSince = time }
            if time - (betterSince ?? time) >= recoveryDelay {
                level -= 1
                betterSince = level > target ? time : nil
            }
        } else {
            betterSince = nil
        }
        return quality
    }
}
