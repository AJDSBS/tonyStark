import Foundation
import Gestures
import Intent

/// A camera's learned mapping onto one display, valid for the desktop arrangement it was captured under.
public struct SavedCalibration: Codable, Equatable {
    public let cameraID: String
    public let displayID: DisplayID
    public let desktopSignature: String
    public let mapping: Calibration

    public init(cameraID: String, displayID: DisplayID, desktopSignature: String, mapping: Calibration) {
        self.cameraID = cameraID; self.displayID = displayID
        self.desktopSignature = desktopSignature; self.mapping = mapping
    }

    public var id: String { route.id }
    public var route: Route { Route(cameraID: cameraID, displayID: displayID, mapping: mapping) }
}
