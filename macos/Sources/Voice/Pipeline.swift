import Diagnostics
import Foundation
import Intent
import Perception

/// Performs a command that passed every check. The app adapts the same `CommandExecutor` gestures use.
public protocol VoiceCommandExecutor: AnyObject {
    func perform(_ command: Command) -> CommandOutcome
}

/// Adapts the executor every input shares to the voice pipeline's narrow protocol. The app uses this so
/// a spoken plugin command takes exactly the same dispatch path as the radial menu, rather than falling
/// through to the desktop executor as an unknown command.
public final class VoiceCommandExecutorAdapter: VoiceCommandExecutor {
    private let base: CommandExecutor

    public init(_ base: CommandExecutor) { self.base = base }

    public func perform(_ command: Command) -> CommandOutcome { base.perform(command) }
}

public enum VoiceState: Equatable {
    case idle
    /// The wake word was heard; speech until `until` is taken as the command.
    case awake(until: Double)
    /// Command speech is in progress.
    case capturing
    /// Speech ended at `speechEnd`; waiting for the final transcript.
    case finalizing(speechEnd: Double)
    /// A risky command waits for the owner's confirm gesture until `until`.
    case confirming(Command, until: Double)
}

public struct VoiceTimeouts: Equatable, Sendable {
    /// After the wake word, how long to wait for the command to start.
    public var awake = 5.0
    /// Longest command; speech beyond it is cut and transcribed as is.
    public var maximumUtterance = 8.0
    /// How long the final transcript may take after speech ends.
    public var finalTranscript = 2.5
    /// How long a risky command waits for the confirm gesture.
    public var confirmation = 7.0
    /// A voice scoring this close under the owner's threshold, with the owner's face in view, is
    /// asked to repeat a non-risky command once instead of being ignored. The repeat is checked
    /// against the same threshold; nothing is lowered. Score units of the template (AS-norm: sd).
    public var repeatBand = 0.8
    /// Silence after which the recognizer is asked for its final transcript ahead of the endpoint.
    /// If speech resumes, that transcript is dropped and the utterance is transcribed again.
    public var speculativeSilence = 0.12
    /// Silence that ends a command no further words could change ("mute", "pause the music").
    public var terminalSilence = 0.15
    /// Silence that ends a complete command that more words could still modify ("scroll down" … "a bit").
    public var extendableSilence = 0.3
    /// Silence that ends anything else: a command still missing a slot, or words that are not a command.
    public var endpointSilence = 0.5

    func silence(for completion: CommandGrammar.Completion) -> Double {
        switch completion {
        case .terminal: return terminalSilence
        case .extendable: return extendableSilence
        case .incomplete: return endpointSilence
        }
    }

    public init() {}
}

/// Why a command did not run, for diagnostics and the spoken reply.
public enum VoiceRejection: Equatable, Sendable {
    case denied(DenialReason)
    case unrecognized
    case ambiguous([String])
    case unresolvedPointing
    /// The voice scored just under the owner's threshold; the speaker was asked to say it again.
    case askedToRepeat
    case cancelled
    case declined
    case confirmationTimedOut
    case noTranscript
}

/// A first-class control-surface request voice may make after the owner check: the hand channel,
/// not the computer itself. The app performs it; the pipeline only decides who may ask.
public enum VoiceControlAction: Equatable, Sendable {
    case pauseGestures
    case resumeGestures
    case showHelp
}

/// Everything the pipeline decides, in order, for logs, the HUD and the bench.
public enum VoiceEvent: Equatable {
    case wake(WakeDetection)
    case transcript(String, isFinal: Bool)
    case speaker(SpeakerDecision?)
    case presence(PresenceDecision)
    case routed(RouteResult)
    case confirmationRequested(Command)
    case executed(Command, CommandOutcome)
    case rejected(VoiceRejection)
    case guestSession(GuestSession?)
    case said(String)
    case state(VoiceState)
    /// What the replay detector and lip sync saw, and what they decided, before authorisation.
    case liveness(LivenessDecision, LivenessEvidence)
    /// The owner's voice print learned from an accepted command (`TemplateAdapter`).
    case templateAdapted(SpeakerTemplate)
    /// The voice print checked was the weighted mean of this many utterances (the "say that again?" retry and the first try).
    case speakerAveraged(utterances: Int)
    /// A control-surface request (pause/resume gestures, show help) and what the app did with it.
    case control(VoiceControlAction, CommandOutcome)
}


/// Latency samples, in seconds: wake word to final transcript, and end of speech to the
/// command being handed to the executor (the number the 400 ms target is about).
public struct VoiceTimings: Equatable, Sendable {
    public var wakeToFinal: [Double] = []
    public var endOfSpeechToExecute: [Double] = []
    /// Where each measured end-of-speech-to-execute went, in the same order.
    public var stages: [LatencyStages] = []
    public init() {}
}

/// One command's latency after the end of speech, split by what it waited for.
public struct LatencyStages: Equatable, Sendable {
    /// Until the transcript the decision used was available.
    public var transcript: Double
    /// Further wait for enough silence to be sure the command was over.
    public var silence: Double
    /// From the decision starting to the executor being called: speaker check, presence, routing.
    public var decision: Double
}

/// The voice control state machine: idle → wake → capture → transcribe → verify → fuse →
/// route → confirm? → execute → speak. It is single-threaded: call it from one serial queue
/// and hop transcriber and gesture callbacks onto that queue. Times come from `clock`, the
/// same monotonic clock the audio frames are stamped with.
///
/// Rules:
/// - A command is only taken after the wake word, at the start of an utterance. After the
///   wake word alone, the next utterance within `timeouts.awake` is the command.
/// - The speaker is verified on the whole utterance (wake word and command). Presence and the
///   risk table are applied by `CommandAuthorizer`; nothing reaches the executor without it.
/// - Risky commands wait for the confirm gesture. During that wait "cancel", "no" or "never
///   mind" from any voice cancels; "Jarvis, …" replaces the pending command; a spoken "yes"
///   never confirms, so a recording or another person cannot.
/// - While the app speaks, and briefly after, microphone audio is ignored (`EchoSuppressor`).
public final class VoicePipeline {
    public var onEvent: ((VoiceEvent, Double) -> Void)?
    public private(set) var state: VoiceState = .idle { didSet { if state != oldValue { emit(.state(state)) } } }
    public private(set) var guestSession: GuestSession?
    public private(set) var timings = VoiceTimings()
    public var timeouts = VoiceTimeouts()
    public var authorizer: CommandAuthorizer
    public var template: SpeakerTemplate?
    public var grammar: CommandGrammar
    public var resolver = DeicticResolver()
    /// Spoken acknowledgements after commands that ran; failures and prompts are always spoken.
    public var acknowledgesCommands = false
    /// Act on a complete, confident partial transcript once the speaker pauses (see `commitEarlyIfComplete`).
    public var commitsOnStablePartial = true
    public var llm: LLMToolCaller?
    /// Scores each command's audio for loudspeaker playback; nil (the default) leaves the audio
    /// check off. The app sets `.standard`.
    public var replayDetector: ReplayDetector?
    /// Mouth movement from the face tracker, for the lip-sync check; nil when there is none.
    public var lips: LipActivityProviding?
    /// Lets the owner's voice print learn from confidently accepted commands; nil (the default)
    /// keeps it fixed. The app sets `.standard` and saves what `onTemplateAdapted` hands it.
    public var adaptation: TemplateAdaptationPolicy?
    /// Called with the adapted template so the app can save it (`SpeakerTemplateStore`).
    public var onTemplateAdapted: ((SpeakerTemplate) -> Void)?
    /// Wall-clock time, for adaptation's daily limit.
    public var date: () -> Date = Date.init
    /// How long after "say that again?" the first try still counts towards the retry's voice print.
    public var averagingWindow = 12.0
    /// Performs owner-only requests about the control surface. The app wires this to pause/resume
    /// hand control and show unified help; nil means this pipeline cannot do those things.
    public var controlSurface: ((VoiceControlAction) -> CommandOutcome)?
    /// Receives short voice statuses for the holographic HUD, the same surface gesture feedback uses.
    public var onHologram: ((HologramEvent) -> Void)?

    private let wake: WakeWordDetector
    private let transcriber: SpeechTranscriber
    private let embedder: SpeakerEmbedder?
    private let cohort: [[Float]]
    private let presence: FacePresenceProviding?
    private let camera: () -> FaceCameraStatus
    private let pointing: PointingContext?
    private let confirmation: ConfirmationSource
    private let speech: SpeechOutput
    private let executor: VoiceCommandExecutor
    private let clock: () -> Double
    private var vad: VoiceActivityDetector
    private var history = AudioHistory(capacity: 12)
    private var echo = EchoSuppressor()
    private var inbox: [Input] = []
    private var draining = false
    private var generation = 0
    private var utterance: Utterance?
    private var lastSpeechEnd: Double?

    private var isHearingReply: Bool {
        guard case .confirming = state, let u = utterance else { return false }
        return u.replyOnly && u.speechEnd == nil
    }

    private struct Utterance {
        var wake: WakeDetection
        var start: Double
        var commandStart: Double
        var speechEnd: Double?
        var words: [TranscriptWord] = []
        var replyOnly = false
        /// The end of voiced audio when the final transcript was requested ahead of the endpoint.
        var speculatedAt: Double?
        /// A final transcript that arrived before enough silence had passed.
        var final: [TranscriptWord]?
        var transcriptAt: Double?
    }

    private var decisionStartedAt: Double?
    /// Set after "say that again?" until the next wake word, so a voice is asked at most once.
    private var repeatAsked = false
    private var pendingStages: (transcript: Double, silence: Double)?
    private var embeddingCache: (end: Double, embedding: [Float]?)?
    /// The first try's voice print while a "say that again?" retry is awaited.
    private var previousAttempt: SpeakerEvidence?
    /// The voice print and score the last decision used.
    private var lastPrint: (embedding: [Float], score: Double)?

    private enum Input {
        case transcript(TranscriptUpdate, Int)
        case confirmation(ConfirmationAnswer, Double, Int)
        case finishedSpeaking
        case proposal(ToolCall?, Utterance, Int)
    }

    public init(wake: WakeWordDetector, transcriber: SpeechTranscriber, embedder: SpeakerEmbedder?, template: SpeakerTemplate?,
                cohort: [[Float]], grammar: CommandGrammar = CommandGrammar(), authorizer: CommandAuthorizer = CommandAuthorizer(),
                presence: FacePresenceProviding?, camera: @escaping () -> FaceCameraStatus, pointing: PointingContext?,
                confirmation: ConfirmationSource, speech: SpeechOutput, executor: VoiceCommandExecutor,
                clock: @escaping () -> Double = MonotonicClock.now) {
        self.wake = wake; self.transcriber = transcriber; self.embedder = embedder; self.template = template; self.cohort = cohort
        self.grammar = grammar; self.authorizer = authorizer; self.presence = presence; self.camera = camera; self.pointing = pointing
        self.confirmation = confirmation; self.speech = speech; self.executor = executor; self.clock = clock
        var config = VoiceActivityConfig()
        config.endpointSilence = timeouts.endpointSilence
        vad = VoiceActivityDetector(config: config)
        transcriber.onUpdate = { [weak self] update in
            guard let self else { return }
            self.enqueue(.transcript(update, self.generation))
        }
    }

    public var isSpeaking: Bool { echo.speakingSince != nil }

    // MARK: Inputs

    public func process(_ frame: AudioFrame) {
        let now = clock()
        if echo.isMuted(start: frame.start, end: frame.end) {
            tick(at: now)
            return
        }
        history.append(frame)
        let events = vad.process(frame)
        for case .speechEnded(_, let end, _) in events { lastSpeechEnd = end }
        switch state {
        case .idle, .confirming:
            for detection in wake.process(frame) { heardWake(detection, frameEnd: frame.end) }
            if case .confirming = state, utterance == nil { listenForReply(events) }
        case .awake, .capturing, .finalizing:
            break
        }
        if case .awake = state, utterance != nil {
            for case .speechStarted(let at) in events {
                generation += 1
                utterance?.commandStart = at - 0.1
                transcriber.begin(at: at - 0.1)
                feed(from: at - 0.1, to: frame.end)
                state = .capturing
            }
        } else if state == .capturing || isHearingReply {
            feed(from: frame.start, to: frame.end)
        }
        speculate()
        for case .speechEnded(_, let end, _) in events where state == .capturing || isHearingReply { endpoint(at: end) }
        commitHeldFinal()
        commitEarlyIfComplete()
        if case .capturing = state, let u = utterance, frame.end - u.start > timeouts.maximumUtterance { endpoint(at: frame.end) }
        (transcriber as? ScriptedTranscriber)?.advance(to: frame.end)
        drain()
        tick(at: now)
    }

    /// Applies timeouts; call it regularly when no audio flows.
    public func tick(at now: Double) {
        drain()
        switch state {
        case .awake(let until) where now > until:
            reset()
        case .finalizing(let end) where now - end > timeouts.finalTranscript:
            reject(.noTranscript, say: "Sorry, I didn't catch that.", at: now)
        case .confirming(_, let until) where now > until:
            reject(.confirmationTimedOut, say: "Cancelled. I didn't see a confirmation.", at: now)
        default:
            break
        }
    }

    /// Opens a guest session the owner granted outside speech, such as from the menu bar.
    @discardableResult
    public func startGuestSession(duration: Double) -> GuestSession {
        let session = GuestSession(started: clock(), duration: duration, policy: authorizer.guest)
        guestSession = session
        emit(.guestSession(session))
        return session
    }

    /// Ends any guest session at once.
    public func endGuestSession() {
        guestSession = nil
        emit(.guestSession(nil))
    }

    // MARK: Flow

    private func heardWake(_ detection: WakeDetection, frameEnd: Double) {
        if case .confirming = state {
            confirmation.end()
            emit(.rejected(.cancelled))
        }
        emit(.wake(detection))
        hologram("JARVIS · LISTENING")
        repeatAsked = false
        previousAttempt = nil
        generation += 1
        utterance = Utterance(wake: detection, start: detection.utteranceStart, commandStart: detection.keywordEnd)
        transcriber.begin(at: detection.keywordEnd)
        feed(from: detection.keywordEnd, to: frameEnd)
        vad.config.endpointSilence = timeouts.endpointSilence
        if vad.isSpeaking {
            state = .capturing
        } else if let end = lastSpeechEnd, end > detection.keywordEnd + 0.15 {
            state = .capturing
            endpoint(at: end)
        } else {
            state = .awake(until: clock() + timeouts.awake)
        }
    }

    private func listenForReply(_ events: [VoiceActivityEvent]) {
        for case .speechStarted(let at) in events {
            generation += 1
            let marker = WakeDetection(utteranceStart: at, keywordStart: at, keywordEnd: at, confidence: 0, heard: "")
            utterance = Utterance(wake: marker, start: at, commandStart: at - 0.1, replyOnly: true)
            transcriber.begin(at: at - 0.1)
            feed(from: at - 0.1, to: history.end)
        }
    }

    private func feed(from: Double, to: Double) {
        guard to > from else { return }
        transcriber.append(history.frame(from: from, to: to))
    }

    private func endpoint(at end: Double) {
        guard let u = utterance else { return }
        utterance?.speechEnd = end
        if u.speculatedAt == nil { transcriber.finish() }
        if !u.replyOnly { state = .finalizing(speechEnd: end) }
    }

    /// Asks for the final transcript after a short pause, and precomputes the voice print, so
    /// both are ready when the endpoint comes. Speech that resumes restarts the transcription.
    private func speculate() {
        guard case .capturing = state, var u = utterance, !u.replyOnly else { return }
        let voicedEnd = vad.lastVoicedEnd
        guard voicedEnd > u.commandStart else { return }
        if let at = u.speculatedAt {
            guard voicedEnd > at + 0.005 else { return }
            u.speculatedAt = nil; u.final = nil; u.transcriptAt = nil
            utterance = u
            transcriber.begin(at: u.commandStart)
            feed(from: u.commandStart, to: history.end)
            return
        }
        guard history.end - voicedEnd >= timeouts.speculativeSilence else { return }
        u.speculatedAt = voicedEnd
        utterance = u
        transcriber.finish()
        embeddingCache = (voicedEnd, embedding(for: u, end: voicedEnd))
    }

    /// Acts on a final transcript that came in during the pause once the pause is long enough
    /// for what it says: `terminalSilence` for "mute", `extendableSilence` for "scroll down".
    private func commitHeldFinal() {
        guard var u = utterance, !u.replyOnly, let final = u.final, let at = u.speculatedAt, vad.lastVoicedEnd <= at + 0.005 else { return }
        let text = final.map(\.text).joined(separator: " ")
        switch state {
        case .capturing:
            guard history.end - at >= timeouts.silence(for: grammar.completion(text)) else { return }
        case .finalizing:
            break
        default:
            return
        }
        u.words = final
        u.speechEnd = at
        u.final = nil
        utterance = u
        timings.wakeToFinal.append(max(0, clock() - u.wake.keywordEnd))
        guard !final.isEmpty else {
            state = .awake(until: clock() + timeouts.awake)
            return
        }
        let ready = max(0, (u.transcriptAt ?? clock()) - at)
        pendingStages = (ready, max(0, clock() - at - ready))
        decide(u)
    }

    private func enqueue(_ input: Input) {
        inbox.append(input)
        drain()
    }

    private func drain() {
        guard !draining else { return }
        draining = true
        defer { draining = false }
        while !inbox.isEmpty {
            let input = inbox.removeFirst()
            switch input {
            case .transcript(let update, let g) where g == generation:
                transcriptArrived(update)
            case .confirmation(let answer, let time, let g) where g == generation:
                confirmationArrived(answer, at: time)
            case .finishedSpeaking:
                echo.stoppedSpeaking(at: clock())
            case .proposal(let call, let u, let g) where g == generation:
                proposalArrived(call, utterance: u)
            default:
                break
            }
        }
    }

    private func transcriptArrived(_ update: TranscriptUpdate) {
        guard var u = utterance else { return }
        let words = update.words.filter { $0.start >= u.commandStart - 0.05 }
        u.words = words
        utterance = u
        emit(.transcript(words.map(\.text).joined(separator: " "), isFinal: update.isFinal))
        guard update.isFinal else {
            vad.config.endpointSilence = max(timeouts.silence(for: grammar.completion(words.map(\.text).joined(separator: " "))),
                                             timeouts.speculativeSilence + 0.01)
            commitEarlyIfComplete()
            return
        }
        vad.config.endpointSilence = timeouts.endpointSilence
        if !u.replyOnly, u.speculatedAt != nil {
            u.final = words
            u.transcriptAt = clock()
            utterance = u
            commitHeldFinal()
            return
        }
        if u.replyOnly {
            utterance = nil
            if case .meta(.cancel, _) = grammar.route(u.words.map(\.text).joined(separator: " ")) {
                reject(.cancelled, say: "Cancelled.", at: clock())
            }
            return
        }
        timings.wakeToFinal.append(max(0, clock() - u.wake.keywordEnd))
        guard !words.isEmpty else {
            state = .awake(until: clock() + timeouts.awake)
            return
        }
        if let end = u.speechEnd { pendingStages = (max(0, clock() - end), 0) }
        decide(u)
    }

    /// Acts on a partial transcript without waiting for the final one when it is already a
    /// confident command that reaches the end of the speech, and the silence its completion
    /// class needs (`VoiceTimeouts.silence(for:)`) has followed. The final transcript is then
    /// dropped. This saves the recognizer's final pass; every check after routing is unchanged.
    private func commitEarlyIfComplete() {
        guard commitsOnStablePartial, let u = utterance, !u.replyOnly, let last = u.words.last else { return }
        switch state {
        case .capturing, .finalizing: break
        default: return
        }
        let silence = history.end - vad.lastVoicedEnd
        guard last.end >= vad.lastVoicedEnd - 0.15, last.end > u.commandStart else { return }
        let text = u.words.map(\.text).joined(separator: " ")
        guard case .command(_, let confidence, _) = grammar.route(text), confidence >= 0.8,
              silence >= timeouts.silence(for: grammar.completion(text)) else { return }
        transcriber.cancel()
        generation += 1
        var committed = u
        committed.speechEnd = u.speechEnd ?? vad.lastVoicedEnd
        committed.final = nil
        utterance = committed
        timings.wakeToFinal.append(max(0, clock() - u.wake.keywordEnd))
        let end = committed.speechEnd ?? vad.lastVoicedEnd
        let ready = max(0, (u.transcriptAt ?? clock()) - end)
        pendingStages = (ready, max(0, clock() - end - ready))
        decide(committed)
    }

    private func identify(_ u: Utterance) -> Speaker {
        guard let template, let embedder, template.modelID == embedder.modelID,
              let end = u.speechEnd ?? u.words.last?.end else {
            emit(.speaker(nil))
            return .unknown(score: nil)
        }
        let cached = embeddingCache.flatMap { abs($0.end - end) < 0.005 ? $0.embedding : nil }
        guard let current = cached ?? self.embedding(for: u, end: end) else {
            emit(.speaker(nil))
            return .unknown(score: nil)
        }
        var embedding = current
        if let previous = previousAttempt, clock() - previous.time <= averagingWindow {
            let mine = SpeakerEvidence(embedding: current, weight: SpeakerEvidence.weight(of: SignalQuality.analyze(utteranceAudio(u, end: end))), time: end)
            embedding = SpeakerEvidence.average([previous, mine]) ?? current
            emit(.speakerAveraged(utterances: 2))
        }
        previousAttempt = nil
        let decision = SpeakerVerifier(template: template, cohort: cohort).verify(embedding)
        lastPrint = (embedding, decision.score)
        emit(.speaker(decision))
        if decision.accepted { return .owner(score: decision.score) }
        if let session = guestSession, session.isActive(at: clock()) { return .guest(score: decision.score) }
        return .unknown(score: decision.score)
    }

    /// The voice print of the whole utterance, wake word included: more speech, a steadier score.
    private func embedding(for u: Utterance, end: Double) -> [Float]? {
        guard let embedder else { return nil }
        return embedder.embed(utteranceAudio(u, end: end), sampleRate: history.sampleRate)
    }

    /// The audio the speaker and liveness checks look at.
    private func utteranceAudio(_ u: Utterance, end: Double) -> [Float] {
        history.samples(from: u.start - 0.1, to: min(end + 0.12, u.start + timeouts.maximumUtterance + 1))
    }

    /// Replay detector and lip sync over the utterance, combined by the authorizer's liveness policy.
    private func checkLiveness(_ u: Utterance, end: Double) -> (LivenessDecision, LivenessEvidence) {
        let from = u.start - 0.1, to = min(end + 0.12, u.start + timeouts.maximumUtterance + 1)
        let audio = history.samples(from: from, to: to)
        let start = to - Double(audio.count) / history.sampleRate
        let lipSync = lips?.mouthOpening(from: start, to: to).map {
            LipSync.score(audio: audio, sampleRate: history.sampleRate, start: start, mouth: $0, policy: authorizer.liveness.lipSync)
        }
        let evidence = LivenessEvidence(replayProbability: replayDetector?.replayProbability(audio, sampleRate: history.sampleRate), lipSync: lipSync)
        let decision = authorizer.liveness.evaluate(evidence, mode: authorizer.presence.mode)
        emit(.liveness(decision, evidence))
        return (decision, evidence)
    }

    /// Lets the template learn from a command the owner was accepted for, within `adaptation`'s bounds.
    private func adapt(presence: PresenceDecision, liveness: (LivenessDecision, LivenessEvidence)) {
        guard let policy = adaptation, let template, let print = lastPrint else { return }
        let evidence = AdaptationEvidence(facePresent: presence == .present, liveness: liveness.0, replayProbability: liveness.1.replayProbability)
        guard case .updated(let updated) = TemplateAdapter.update(template, with: print.embedding, evidence: evidence, cohort: cohort,
                                                                  policy: policy, now: date()) else { return }
        self.template = updated
        emit(.templateAdapted(updated))
        onTemplateAdapted?(updated)
    }

    private func decide(_ u: Utterance) {
        decisionStartedAt = clock()
        let text = u.words.map(\.text).joined(separator: " ")
        if !text.isEmpty { hologram("HEARD · " + Self.shortened(text)) }
        let route = grammar.route(text)
        emit(.routed(route))
        let speaker = identify(u)
        let end = u.speechEnd ?? u.words.last?.end ?? clock()
        switch route {
        case .meta(let meta, _):
            handleMeta(meta, speaker: speaker, utterance: u, end: end)
        case .ambiguous(let choices):
            guard case .owner = speaker else { return reject(.ambiguous(choices), say: nil, at: clock()) }
            emit(.rejected(.ambiguous(choices)))
            say("Did you mean \(choices.joined(separator: " or "))?")
            utterance = Utterance(wake: u.wake, start: clock(), commandStart: clock())
            state = .awake(until: clock() + timeouts.awake)
        case .unrecognized:
            if let llm, case .owner = speaker {
                let g = generation
                state = .finalizing(speechEnd: end)
                llm.propose(transcript: text, tools: ToolSchema.tools) { [weak self] call in self?.enqueue(.proposal(call, u, g)) }
                return
            }
            reject(.unrecognized, say: speaker.isOwner ? "Sorry, I can't do that yet." : nil, at: clock())
        case .command(let template, _, _):
            guard let command = resolver.resolve(template, words: u.words, context: pointing, end: end) else {
                return reject(.unresolvedPointing, say: speaker.isOwner ? "Point at what you mean, then say it again." : nil, at: clock())
            }
            authorizeAndRun(command, speaker: speaker, utterance: u, end: end)
        }
    }

    private func proposalArrived(_ call: ToolCall?, utterance u: Utterance) {
        guard let call, let command = ToolSchema.command(for: call, appNames: grammar.appNames) else {
            return reject(.unrecognized, say: "Sorry, I can't do that yet.", at: clock())
        }
        let end = u.speechEnd ?? clock()
        authorizeAndRun(command, speaker: identify(u), utterance: u, end: end, measured: false)
    }

    private func authorizeAndRun(_ command: Command, speaker: Speaker, utterance u: Utterance, end: Double, measured: Bool = true) {
        let tier = RiskTable.tier(of: command)
        let decision = PresenceCheck.evaluate(authorizer.presence, provider: presence, camera: camera(), start: u.start, end: end,
                                              now: clock(), tier: tier)
        emit(.presence(decision))
        if template == nil, !(guestSession?.isActive(at: clock()) ?? false) {
            return reject(.denied(.noOwnerEnrolled), say: "Set up your voice first, so I know it's you.", at: clock())
        }
        let liveness = checkLiveness(u, end: end)
        let authorization = authorizer.authorize(tier: tier, speaker: speaker, guestSession: guestSession, presence: decision,
                                                 liveness: liveness.0, now: clock())
        switch authorization {
        case .denied(.notOwner) where !liveness.0.isSuspectedReplay && shouldAskToRepeat(speaker, tier: tier, presence: decision, utterance: u):
            let first = lastPrint.map { SpeakerEvidence(embedding: $0.embedding, weight: SpeakerEvidence.weight(of: SignalQuality.analyze(utteranceAudio(u, end: end))), time: end) }
            emit(.rejected(.askedToRepeat))
            reset()
            repeatAsked = true
            previousAttempt = first
            say("Sorry, say that again?")
            utterance = Utterance(wake: u.wake, start: clock(), commandStart: clock())
            state = .awake(until: clock() + timeouts.awake)
        case .denied(let reason):
            reject(.denied(reason), say: Self.explanation(reason, speaker: speaker), at: clock())
        case .allowed(let needsConfirmation):
            guard needsConfirmation else {
                run(command, speechEnd: measured ? end : nil)
                if speaker.isOwner { adapt(presence: decision, liveness: liveness) }
                return
            }
            generation += 1
            let g = generation
            utterance = nil
            state = .confirming(command, until: clock() + timeouts.confirmation)
            emit(.confirmationRequested(command))
            say("\(Self.describe(command))? Confirm with a gesture.")
            confirmation.begin(since: clock()) { [weak self] answer, time in self?.enqueue(.confirmation(answer, time, g)) }
            if speaker.isOwner { adapt(presence: decision, liveness: liveness) }
        }
    }

    private func shouldAskToRepeat(_ speaker: Speaker, tier: RiskTier, presence: PresenceDecision, utterance u: Utterance) -> Bool {
        guard !repeatAsked, !u.replyOnly, tier != .risky, presence == .present, let template,
              case .unknown(let score?) = speaker else { return false }
        return score >= template.threshold - timeouts.repeatBand
    }

    private func confirmationArrived(_ answer: ConfirmationAnswer, at time: Double) {
        guard case .confirming(let command, let until) = state, time <= until else { return }
        confirmation.end()
        switch answer {
        case .confirmed: run(command, speechEnd: nil, acknowledge: true)
        case .declined: reject(.declined, say: "Okay, I won't.", at: time)
        }
    }

    private func handleMeta(_ meta: MetaIntent, speaker: Speaker, utterance u: Utterance, end: Double) {
        if meta == .cancel { return reject(.cancelled, say: "Cancelled.", at: clock()) }
        // Control-surface help and pausing are not computer commands. In the camera-off compatibility
        // mode they follow safe commands; resuming a control input and guest sessions stay standard owner decisions.
        let tier: RiskTier = meta == .pauseGestures || meta == .showHelp ? .safe : .standard
        let decision = PresenceCheck.evaluate(authorizer.presence, provider: presence, camera: camera(), start: u.start, end: end,
                                              now: clock(), tier: tier)
        emit(.presence(decision))
        switch authorizer.authorizeMeta(speaker: speaker, presence: decision, liveness: checkLiveness(u, end: end).0) {
        case .allowed:
            break
        case .denied(let reason):
            return reject(.denied(reason), say: nil, at: clock())
        }
        switch meta {
        case .startGuestSession(let seconds):
            let session = startGuestSession(duration: seconds)
            say("Guest mode is on for \(Int(((session.expires - session.started) / 60).rounded())) minutes.")
        case .endGuestSession:
            endGuestSession()
            say("Guest mode is off.")
        case .pauseGestures:
            performControl(.pauseGestures, success: "Gesture control is paused. Voice is still listening.")
        case .resumeGestures:
            performControl(.resumeGestures, success: "Gesture control is back on.")
        case .showHelp:
            performControl(.showHelp, success: "Gesture and voice help is on screen.")
        case .cancel:
            break
        }
        reset()
    }

    /// Runs a control-surface request and reports the result as the command's answer. These are meta
    /// requests rather than ordinary commands because even pausing the hand channel is owner-only:
    /// a guest must not be able to silence or re-arm the owner's other input.
    private func performControl(_ action: VoiceControlAction, success: String) {
        let outcome = controlSurface?(action) ?? .failed("The gesture control surface is not connected.")
        emit(.control(action, outcome))
        switch outcome {
        case .done, .ignored:
            hologram(success)
            say(success)
        case .failed(let reason):
            hologram("CONTROL · " + reason)
            say(reason)
        }
    }

    private func run(_ command: Command, speechEnd: Double?, acknowledge: Bool = false) {
        let outcome = executor.perform(command)
        let now = clock()
        if let speechEnd {
            timings.endOfSpeechToExecute.append(max(0, now - speechEnd))
            let waited = pendingStages ?? (max(0, (decisionStartedAt ?? now) - speechEnd), 0)
            timings.stages.append(LatencyStages(transcript: waited.transcript, silence: waited.silence,
                                                decision: max(0, now - (decisionStartedAt ?? now))))
        }
        emit(.executed(command, outcome))
        commandHologramFeedback(for: command, outcome: outcome)
        reset()
        if case .failed(let reason) = outcome {
            hologram("FAILED · " + Self.shortened(reason))
            say(reason)
        } else {
            hologram("DONE")
            if acknowledge || acknowledgesCommands { say("Done.") }
        }
    }

    private func reject(_ reason: VoiceRejection, say text: String?, at time: Double) {
        if case .confirming = state { confirmation.end() }
        emit(.rejected(reason))
        hologram(Self.hologramText(for: reason))
        reset()
        if let text { say(text) }
    }

    /// Gesture-originated commands emit their visual feedback inside `IntentEngine`; voice-originated
    /// commands reach the executor directly, so the same surface events are emitted here. Dismiss is
    /// unconditional because it also closes Tony Stark's own transient help/panels even when the desktop
    /// Escape cannot be injected.
    private func commandHologramFeedback(for command: Command, outcome: CommandOutcome) {
        if case .dismiss = command {
            onHologram?(.dismissed)
            return
        }
        if case .failed = outcome { return }
        if case .switchSpace(let direction) = command { onHologram?(.spaceSwiped(direction)) }
    }

    private func hologram(_ text: String) {
        onHologram?(.voiceStatus(text.uppercased()))
    }

    private static func shortened(_ text: String, limit: Int = 56) -> String {
        text.count <= limit ? text : String(text.prefix(limit - 1)) + "…"
    }

    private static func hologramText(for reason: VoiceRejection) -> String {
        switch reason {
        case .denied(.notOwner), .denied(.ownerOnly): return "NOT THE OWNER'S VOICE"
        case .denied(.noOwnerEnrolled): return "OWNER VOICE NOT SET UP"
        case .denied(.guestNotPermitted): return "GUESTS CAN'T DO THAT"
        case .denied(.noFace): return "FACE NOT SEEN"
        case .denied(.cameraUnavailable): return "CAMERA OFF"
        case .unrecognized: return "NOT A COMMAND I KNOW"
        case .ambiguous: return "WHICH ONE?"
        case .unresolvedPointing: return "POINT AT WHAT YOU MEAN"
        case .askedToRepeat: return "SAY THAT AGAIN"
        case .cancelled: return "CANCELLED"
        case .declined: return "DECLINED"
        case .confirmationTimedOut: return "NO CONFIRMATION"
        case .noTranscript: return "DIDN'T CATCH THAT"
        }
    }

    private func reset() {
        if utterance != nil { transcriber.cancel() }
        let wakeWasListening: Bool
        switch state {
        case .idle, .confirming: wakeWasListening = true
        case .awake, .capturing, .finalizing: wakeWasListening = false
        }
        generation += 1
        utterance = nil
        state = .idle
        pendingStages = nil
        embeddingCache = nil
        vad.config.endpointSilence = timeouts.endpointSilence
        if !wakeWasListening { wake.reset() }
    }

    private func say(_ text: String) {
        echo.startedSpeaking(at: clock())
        emit(.said(text))
        speech.speak(text) { [weak self] in self?.enqueue(.finishedSpeaking) }
    }

    private func emit(_ event: VoiceEvent) { onEvent?(event, clock()) }

    static func explanation(_ reason: DenialReason, speaker: Speaker) -> String? {
        switch reason {
        case .notOwner, .ownerOnly: return nil
        case .noOwnerEnrolled: return "Set up your voice first, so I know it's you."
        case .guestNotPermitted: return "Guests can't do that. Ask the owner."
        case .noFace: return speaker.isOwner ? "I can't see you. Look at the screen and try again." : nil
        case .cameraUnavailable: return speaker.isOwner ? "Turn on the camera so I can see it's you." : nil
        }
    }

    static func describe(_ command: Command) -> String {
        guard case .spoken(let spoken) = command else { return "Close the browser tab" }
        switch spoken {
        case .closeWindow: return "Close the window"
        case .closeTab: return "Close the tab"
        case .quitApp(let name): return "Quit \(name ?? "the app")"
        case .delete: return "Delete the selection"
        case .send: return "Send it"
        default: return "Do that"
        }
    }
}

extension Speaker {
    var isOwner: Bool { if case .owner = self { return true } else { return false } }
}
