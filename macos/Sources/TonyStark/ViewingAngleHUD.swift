import CoreGraphics
import HUD
import HologramUI
import Perception
import Spatial

/// Sizes the HUD ring by the visual angle it subtends, from the face tracker's eye distance and the main display's
/// physical size. With a camera on or beside the main display, the eye's distance from the camera is close to its
/// distance from the screen; a full spatial calibration (`Spatial.SpatialModel`) would give the exact one.
final class ViewingAngleHUD {
    private let hud: HUDPresenter
    private let hologram: HologramHUD
    private let displays = QuartzDisplaySizes()
    private var sizing = ViewingAngleSizing()

    init(hud: HUDPresenter, hologram: HologramHUD) { self.hud = hud; self.hologram = hologram }

    /// Call on the main thread with each face result from the selected camera.
    func update(_ face: FaceEstimate?) {
        let id = CGMainDisplayID()
        guard let face, let bounds = displays.bounds(of: id), let size = displays.physicalSize(of: id) else { return }
        let distance = ((Vec3(face.leftEye) + Vec3(face.rightEye)) / 2).length
        let millimetresPerPoint = size.millimetresPerPoint(widthPoints: bounds.width)
        hud.setViewingScale(sizing.update(distanceMM: distance, millimetresPerPoint: millimetresPerPoint, at: face.time))
        hologram.updateViewing(distanceMM: distance, millimetresPerPoint: millimetresPerPoint)
    }
}
