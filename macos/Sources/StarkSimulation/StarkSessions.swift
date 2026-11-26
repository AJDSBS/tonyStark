import Foundation
import Gestures
import Intent
import Simulation

/// The display arrangements the Stark scenarios run on.
enum StarkSessions {
    /// The one 2560 × 1440 display the rest of the scorecards use.
    static func single() -> ReplaySession { BenchRunner.session() }

    /// Two 2560 × 1440 displays side by side. The camera aims at the left one (a flick to the right has a neighbour and a
    /// flick to the left has none) or at the right one (the other way round).
    static func pair(aimingAt side: DisplaySide) -> ReplaySession {
        let size = BenchRunner.display
        let left = StaticDisplayLayout.Display(id: 1, name: "Left display", frame: CGRect(x: 0, y: 0, width: size.width, height: size.height))
        let right = StaticDisplayLayout.Display(id: 2, name: "Right display", frame: CGRect(x: size.width, y: 0, width: size.width, height: size.height))
        var session = single()
        session.layout = StaticDisplayLayout(displays: [left, right])
        let route = session.routes[0]
        session.routes = [Route(cameraID: route.cameraID, displayID: side == .left ? 1 : 2, mapping: route.mapping)]
        return session
    }
}
