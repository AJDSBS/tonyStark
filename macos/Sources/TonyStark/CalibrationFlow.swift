import AppKit
import Diagnostics
import Foundation
import Gestures
import Perception
import Settings

/// The four-target aiming calibration: show a target, capture a held point, then
/// fit and save the camera-to-display mapping.
extension AppDelegate {
    private var cornerNames: [String] { ["upper left", "upper right", "lower right", "lower left"] }

    @objc func previousTarget() {
        guard calibrating, captureDeadline == nil, !calibrationCamera.isEmpty else { return }
        calibrationCamera.removeLast(); captureNote = "Previous capture removed. Let’s try this target again."
        showCalibrationTarget(); updateGuide()
    }

    @objc func beginCalibration() {
        guard running, cameraReady else { statusLabel.stringValue = "Start the camera before calibrating."; return }
        pause(); calibrating = true; calibrationCamera = []; previewConfirmed = false; captureNote = ""
        setup.calibrateButton.isEnabled = false; setup.captureButton.isEnabled = true
        showCalibrationTarget()
        updateGuide()
    }

    func showCalibrationTarget() {
        guard let display = selectedDisplayID else { return }
        let index = calibrationCamera.count
        let corner = cornerNames[index]
        calibrationLabel.stringValue = "\(desktop.displayName(display)) · target \(index + 1)/4 · \(corner). Press Space to capture."
        overlay.show(at: desktop.calibrationTargets(for: display)[index], message: "\(index + 1)/4 · POINT HERE\n\(corner.uppercased())", live: false)
    }

    @objc func captureTarget() {
        guard calibrating, captureDeadline == nil else { return }
        captureDeadline = MonotonicClock.now() + 3
        captureNote = ""
        setup.captureButton.isEnabled = false
        updateGuide()
    }

    @objc func cancelCalibration() {
        calibrating = false; captureDeadline = nil; calibrationCamera = []
        setup.calibrateButton.isEnabled = true; setup.captureButton.isEnabled = false
        overlay.hide(); restoreCalibration()
        updateGuide()
    }

    /// Advances the capture countdown. Called from the app's timer.
    func tickCalibration(at now: Double) {
        guard let deadline = captureDeadline else { return }
        if now >= deadline { finishCapture(at: now); return }
        let count = Int(ceil(deadline - now))
        statusLabel.stringValue = "Capturing in \(count)… keep pointing at the target."
        if let display = selectedDisplayID {
            overlay.show(at: desktop.calibrationTargets(for: display)[calibrationCamera.count], message: "\(count)… HOLD STILL\n\(calibrationCamera.count + 1)/4", live: false)
        }
    }

    private func finishCapture(at now: Double) {
        captureDeadline = nil
        let median: Point
        switch CalibrationCapture.assess(frames, at: now) {
        case .success(let point): median = point
        case .failure(let problem):
            switch problem {
            case .handMissing: captureNote = "Let’s retry this target: keep your whole hand visible during the countdown."
            case .pointRequired: captureNote = "Let’s retry: extend only your index finger for the full countdown."
            case .keepStill: captureNote = "Let’s retry: your hand moved. Rest your elbow and hold the point steady."
            }
            statusLabel.stringValue = captureNote; showCalibrationTarget(); updateGuide(); return
        }
        calibrationCamera.append(median)
        if calibrationCamera.count < 4 {
            captureNote = "✓ Target \(calibrationCamera.count) saved. Move your point to the next cyan circle, then press Space."
            showCalibrationTarget(); updateGuide(); return
        }
        let destinations = [Point(0.12, 0.12), Point(0.88, 0.12), Point(0.88, 0.88), Point(0.12, 0.88)]
        guard let mapping = Calibration(camera: calibrationCamera, desktop: destinations), let cameraID = selectedCameraID, let displayID = selectedDisplayID else {
            calibrationCamera = []
            captureNote = "The four positions were too similar or crossed. Start again and move your hand farther toward each corner."
            showCalibrationTarget(); updateGuide()
            statusLabel.stringValue = captureNote; return
        }
        saved.removeAll { $0.cameraID == cameraID && $0.displayID == displayID }
        saved.append(SavedCalibration(cameraID: cameraID, displayID: displayID, desktopSignature: desktop.signature, mapping: mapping))
        saveCalibrations()
        cancelCalibration()
        statusLabel.stringValue = "Calibration saved. Test the cyan target in preview, then enable live Mac control."
    }
}
