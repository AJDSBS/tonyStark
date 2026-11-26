import Foundation
import Gestures

/// The recognizers the engine runs on top of the single-hand state machine, with the settings they share.
struct StarkGestures {
    var transform: TransformGesture
    var push: PalmPushGesture
    var swipe: SpaceSwipeGesture
    var radial: RadialMenuGesture
    var release: ReleaseTrack
    /// Which wedge item the radial menu opened with, so a confirmed index still means the item the user saw.
    var items: [RadialMenuItem] = []
    var radialCenter = CGPoint.zero
    /// Whether the current transform has already been announced as a zoom, and as a rotation.
    var announcedZoom = false
    var announcedRotation = false

    init(timeScale: Double = 1) {
        transform = TransformGesture(timeScale: timeScale)
        push = PalmPushGesture(timeScale: timeScale)
        swipe = SpaceSwipeGesture(timeScale: timeScale)
        radial = RadialMenuGesture(timeScale: timeScale)
        release = ReleaseTrack(timeScale: timeScale)
    }
}
