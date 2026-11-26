import Foundation

/// Spoken replies. The macOS implementation is AVSpeechSynthesizer; tests record the text.
public protocol SpeechOutput: AnyObject {
    /// Starts speaking; `finished` is called when it ends or is stopped.
    func speak(_ text: String, finished: @escaping () -> Void)
    func stop()
}

/// Keeps the app from hearing itself. While the app speaks, and for `tail` seconds after
/// (room echo and the audio buffer still carry it), microphone audio is not passed to the wake
/// detector, the transcriber, or the speaker verifier. Without acoustic echo cancellation
/// this mute is the only reliable rule; the cost is that the user cannot interrupt a spoken
/// prompt by voice. They can still confirm or decline it with a gesture, or press Esc.
public struct EchoSuppressor: Sendable {
    public var tail = 0.35
    public private(set) var speakingSince: Double?
    public private(set) var mutedUntil = -Double.infinity

    public init() {}

    public mutating func startedSpeaking(at time: Double) { speakingSince = time }

    public mutating func stoppedSpeaking(at time: Double) {
        speakingSince = nil
        mutedUntil = max(mutedUntil, time + tail)
    }

    /// True when a frame spanning `start`...`end` may contain the app's own voice.
    public func isMuted(start: Double, end: Double) -> Bool {
        if let since = speakingSince, end > since { return true }
        return start < mutedUntil
    }
}

/// Records what would have been said and finishes after a fixed duration (or at once).
public final class RecordingSpeechOutput: SpeechOutput {
    public private(set) var spoken: [String] = []
    public private(set) var pending: (() -> Void)?
    public var finishImmediately: Bool

    public init(finishImmediately: Bool = true) { self.finishImmediately = finishImmediately }

    public func speak(_ text: String, finished: @escaping () -> Void) {
        spoken.append(text)
        if finishImmediately { finished() } else { pending = finished }
    }

    /// Ends the current utterance, as the synthesizer would when it reaches the end.
    public func finishSpeaking() { let done = pending; pending = nil; done?() }

    public func stop() { finishSpeaking() }
}

public enum ConfirmationAnswer: Equatable, Sendable {
    case confirmed
    case declined
}

/// The confirm gesture for risky commands. The gesture side (Phase 2's gesture grammar) owns
/// which gesture that is; Voice only asks and listens for the answer.
public protocol ConfirmationSource: AnyObject {
    /// Starts watching for a confirm or decline gesture made after `since`; answers at most once.
    func begin(since: Double, answer: @escaping (ConfirmationAnswer, Double) -> Void)
    func end()
}

/// A confirmation source driven by tests and the bench.
public final class ManualConfirmation: ConfirmationSource {
    private var answer: ((ConfirmationAnswer, Double) -> Void)?
    public private(set) var requests = 0

    public init() {}

    public var isWaiting: Bool { answer != nil }

    public func begin(since: Double, answer: @escaping (ConfirmationAnswer, Double) -> Void) { requests += 1; self.answer = answer }
    public func end() { answer = nil }

    public func respond(_ value: ConfirmationAnswer, at time: Double) {
        let callback = answer
        answer = nil
        callback?(value, time)
    }
}
