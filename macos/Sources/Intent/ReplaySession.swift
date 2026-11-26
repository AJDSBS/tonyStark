import Foundation
import Gestures
import Perception

/// A display arrangement stored with a recording, in global desktop points.
public struct StaticDisplayLayout: DisplayLayout, Codable, Equatable {
    public struct Display: Codable, Equatable {
        public var id: DisplayID
        public var name: String
        public var x: Double, y: Double, width: Double, height: Double
        public init(id: DisplayID, name: String, frame: CGRect) {
            self.id = id; self.name = name
            x = frame.origin.x; y = frame.origin.y; width = frame.width; height = frame.height
        }
        public var frame: CGRect { CGRect(x: x, y: y, width: width, height: height) }
    }

    public var displays: [Display]
    public init(displays: [Display]) { self.displays = displays }
    public init(layout: DisplayLayout) {
        displays = layout.ids.compactMap { id in
            layout.bounds(of: id).map { Display(id: id, name: layout.displayName(id), frame: $0) }
        }
    }
    public var ids: [DisplayID] { displays.map(\.id) }
    public func bounds(of id: DisplayID) -> CGRect? { displays.first { $0.id == id }?.frame }
    public func displayName(_ id: DisplayID) -> String { displays.first { $0.id == id }?.name ?? "Display \(id)" }
}

/// What Intent needs besides the landmarks to reproduce a run: how the camera maps
/// to the screen, and the screen itself. The app stores it in a recording's context.
public struct ReplaySession: Codable, Equatable {
    public var layout: StaticDisplayLayout
    public var routes: [Route]
    public var selectedCameraID: String?
    public var pinchSensitivity: Double
    /// Replay with commands enabled, as live control would run them.
    public var live: Bool

    public init(layout: StaticDisplayLayout, routes: [Route], selectedCameraID: String?,
                pinchSensitivity: Double = 0.4, live: Bool = true) {
        self.layout = layout; self.routes = routes; self.selectedCameraID = selectedCameraID
        self.pinchSensitivity = pinchSensitivity; self.live = live
    }

    /// One display (1440 × 900 unless sized otherwise) and an aiming window covering
    /// the middle 80% of the camera image, for recordings that carry no session of their own.
    public static func standard(cameraID: String, display: CGSize = CGSize(width: 1440, height: 900)) -> ReplaySession {
        let corners = [Point(0.1, 0.1), Point(0.9, 0.1), Point(0.9, 0.9), Point(0.1, 0.9)]
        let desktop = [Point(0.12, 0.12), Point(0.88, 0.12), Point(0.88, 0.88), Point(0.12, 0.88)]
        let mapping = Calibration(camera: corners, desktop: desktop)!
        return ReplaySession(
            layout: StaticDisplayLayout(displays: [.init(id: 1, name: "Replay Display", frame: CGRect(origin: .zero, size: display))]),
            routes: [Route(cameraID: cameraID, displayID: 1, mapping: mapping)],
            selectedCameraID: cameraID)
    }

    public func encoded() throws -> Data { try JSONEncoder().encode(self) }
    public init(decoding data: Data) throws { self = try JSONDecoder().decode(ReplaySession.self, from: data) }
}
