import Foundation
import Gestures
import Perception

/// The hand's answer to a question the Mac asked, such as the confirm step of a risky spoken command: an open palm held
/// confirms, a fist held declines, the same grammar as everywhere else. While a question waits, the engine takes the hand
/// for the answer and does nothing else with it, so the palm that confirms cannot also click and the two hands that
/// clap cannot open Mission Control in the middle of the question.
extension IntentEngine {
    public var isAwaitingConfirmation: Bool { confirm.isWaiting }

    /// Starts watching for the answer. `since` is when the question was asked, in the camera's clock; a palm or fist already
    /// being held at that moment has to be let go of first. `answer` is called at most once, with the time of the frame
    /// that completed the gesture. The wait ends by itself after `timeout` seconds without an answer.
    public func beginConfirmation(since time: Double, timeout: Double = 10, answer: @escaping (ConfirmAnswer, Double) -> Void) {
        if confirm.isWaiting { endConfirmation() }
        confirm.timeScale = profile.gestureOptions.timeScale
        confirm.begin(currentPose: lastPose)
        confirmHandler = answer
        confirmDeadline = time + timeout
        resetInteraction(); resetTwoHandGestures()
        presenter.setGesture("CONFIRM? · OPEN PALM = YES · FIST = NO")
        presenter.setStatus("Waiting for you to confirm: hold an open palm to say yes, or a fist to say no.")
        presenter.hologram(.confirmationAsked(prompt: "OPEN PALM TO CONFIRM · FIST TO CANCEL"))
    }

    /// Stops watching without an answer, because the question was answered another way or is no longer open.
    public func endConfirmation() {
        guard confirm.isWaiting else { return }
        confirm.end(); confirmHandler = nil
        presenter.hologram(.confirmationEnded(confirmed: nil))
    }

    /// Called with every frame of the selected camera. True while the frame belongs to the question and nothing else may use it.
    func confirmation(pose: Pose?, at time: Double) -> Bool {
        guard confirm.isWaiting else { return false }
        if time > confirmDeadline { endConfirmation(); return false }
        guard let answer = confirm.update(pose: pose, at: time) else {
            let progress = confirm.progress(at: time)
            if progress > 0 { presenter.setGesture("CONFIRM? · \(pose == .fist ? "FIST" : "OPEN PALM") \(Int(progress * 100))%") }
            return true
        }
        let handler = confirmHandler
        confirmHandler = nil
        presenter.hologram(.confirmationEnded(confirmed: answer == .confirmed))
        presenter.setGesture(answer == .confirmed ? "CONFIRMED · \(live ? "LIVE" : "PREVIEW")" : "CANCELLED · \(live ? "LIVE" : "PREVIEW")")
        resetInteraction(); resetTwoHandGestures()
        handler?(answer, time)
        return true
    }
}
