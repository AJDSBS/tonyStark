#if os(macOS)
import AppKit
import Diagnostics
import Foundation
import Intent
import Perception
import Voice

/// Voice control for the app: microphone → wake word → Whisper → owner check fused with face
/// presence → grammar → confirm gesture for risky commands → the same executor gestures use.
/// Everything runs on the main queue. It stays off until the owner has enrolled and the models
/// are installed, and it never starts the microphone on its own before that.
///
/// Integration seams for the rest of the app:
/// - `makeEnrollment()` returns the view model the setup flow hosts.
/// - `confirmation.respond(.confirmed / .declined, at:)` is called by the gesture engine through
///   `AppSession`; the Voice menu's Return/Esc fallback is the accessible alternative.
/// - `presence` and `camera` come from the face tracker. Both are read at every check, so cameras
///   started after listening still count.
/// - `pointing` is fed with the hand-driven cursor; the controller samples the mouse as its fallback.
public final class VoiceController {
    public enum Status: Equatable {
        case off
        case needsModels([String])
        case needsEnrollment
        case needsMicrophone
        case loading
        case listening
        case failed(String)
    }

    public private(set) var status: Status = .off { didSet { if status != oldValue { onStatus?(status) } } }
    public var onStatus: ((Status) -> Void)?
    public var onEvent: ((VoiceEvent, Double) -> Void)?
    public let confirmation = ManualConfirmation()
    public let pointing = PointingHistory()
    /// The extra grammar rules to add to the built-in ones (the app passes one per allowed plugin phrase), read when listening starts and by `refreshGrammar()`.
    public var grammarRules: () -> [GrammarRule] = { [] }
    /// The mouth openings from the face tracker, for the lip-sync check against what the microphone hears.
    public var lips: LipActivityProviding?
    /// Owner-only requests about the gesture control surface (pause/resume/help), wired by the app.
    public var controlSurface: ((VoiceControlAction) -> CommandOutcome)? { didSet { pipeline?.controlSurface = controlSurface } }
    /// Short voice statuses for the holographic HUD, wired by the app.
    public var onHologram: ((HologramEvent) -> Void)? { didSet { pipeline?.onHologram = onHologram } }
    public var presence: FacePresenceProviding
    public var camera: () -> FaceCameraStatus
    public var authorizer = CommandAuthorizer() { didSet { pipeline?.authorizer = authorizer } }
    /// How strictly a face is required, kept across launches.
    public var presenceMode: PresencePolicy.Mode {
        get { authorizer.presence.mode }
        set { authorizer.presence.mode = newValue; UserDefaults.standard.set(newValue.rawValue, forKey: Self.presenceModeKey) }
    }
    public var isListening: Bool { pipeline != nil }
    public var guestSession: GuestSession? { pipeline?.guestSession }
    private static let presenceModeKey = "voicePresenceMode"
    private let executor: VoiceCommandExecutor
    private let store: SpeakerTemplateStore
    private let engine = WhisperEngine()
    private let microphone = MicrophoneSource()
    private let speech = SystemSpeechOutput()
    private var embedder: CoreMLSpeakerEmbedder?
    private var pipeline: VoicePipeline?
    private var timer: Timer?

    public init(executor: VoiceCommandExecutor, presence: FacePresenceProviding = NoFacePresence(),
                camera: @escaping () -> FaceCameraStatus = { .unavailable }, store: SpeakerTemplateStore = KeychainTemplateStore()) {
        self.executor = executor; self.presence = presence; self.camera = camera; self.store = store
        if let mode = UserDefaults.standard.string(forKey: Self.presenceModeKey).flatMap(PresencePolicy.Mode.init(rawValue:)) {
            authorizer.presence.mode = mode
        }
    }

    /// Rebuilds the grammar after the rules changed, for example when the user allowed or revoked a plugin.
    public func refreshGrammar() { pipeline?.grammar = CommandGrammar(extraRules: grammarRules()) }

    public var isEnrolled: Bool { (try? store.load()) != nil }

    /// Starts listening when enrollment and models are in place; otherwise reports what is missing.
    public func start() {
        guard pipeline == nil else { return }
        DispatchQueue.global(qos: .utility).async {
            let problems = VoiceModels.problems()
            DispatchQueue.main.async { self.start(problems: problems) }
        }
    }

    private func start(problems: [String]) {
        guard problems.isEmpty else { status = .needsModels(problems); return }
        do {
            guard let template = try store.load() else { status = .needsEnrollment; return }
            let embedder = try loadEmbedder()
            guard template.modelID == embedder.modelID else { status = .needsEnrollment; return }
            MicrophoneSource.requestAccess { granted in
                guard granted else { self.status = .needsMicrophone; return }
                self.run(template: template, embedder: embedder)
            }
        } catch {
            status = .failed("\(error)")
        }
    }

    private func run(template: SpeakerTemplate, embedder: CoreMLSpeakerEmbedder) {
        guard pipeline == nil else { return }
        status = .loading
        engine.onLoad = { [weak self] ok in
            guard let self else { return }
            self.status = ok ? .listening : .failed(self.engine.loadError ?? "Whisper did not load")
        }
        if !engine.isLoaded { engine.load(model: WhisperManifest.model, folder: VoiceModels.whisperModelFolder) }
        let pipeline = VoicePipeline(wake: KeywordSpotter(transcriber: WhisperTranscriber(engine: engine)),
                                     transcriber: WhisperTranscriber(engine: engine), embedder: embedder, template: template,
                                     cohort: ShippedCohort.embeddings, authorizer: authorizer,
                                     presence: CurrentPresence { [weak self] in self?.presence },
                                     camera: { [weak self] in self?.camera() ?? .unavailable }, pointing: pointing,
                                     confirmation: confirmation, speech: speech, executor: executor)
        pipeline.grammar = CommandGrammar(extraRules: grammarRules())
        pipeline.replayDetector = .standard
        pipeline.lips = lips
        pipeline.controlSurface = controlSurface
        pipeline.onHologram = onHologram
        pipeline.onEvent = { [weak self] event, time in self?.onEvent?(event, time) }
        microphone.onFrame = { [weak pipeline] frame in pipeline?.process(frame) }
        do {
            try microphone.start()
        } catch {
            status = .failed("Microphone: \(error)")
            return
        }
        self.pipeline = pipeline
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            guard let self else { return }
            let now = MonotonicClock.now()
            let mouse = NSEvent.mouseLocation
            let height = NSScreen.screens.first?.frame.height ?? 0
            self.pointing.record(CGPoint(x: mouse.x, y: height - mouse.y), at: now)
            self.pipeline?.tick(at: now)
        }
        if engine.isLoaded { status = .listening }
    }

    public func stop() {
        microphone.stop()
        microphone.onFrame = nil
        timer?.invalidate(); timer = nil
        speech.stop()
        confirmation.end()
        pipeline = nil
        status = .off
    }

    /// A guest session granted by the owner from the menu; guests get safe commands only.
    public func startGuestSession(minutes: Double) { pipeline?.startGuestSession(duration: minutes * 60) }

    public func endGuestSession() { pipeline?.endGuestSession() }

    /// The enrollment flow for the setup screen. Saving the template restarts listening.
    public func makeEnrollment() throws -> EnrollmentViewModel {
        let saving = SavingStore(base: store) { [weak self] in self?.stop(); self?.start() }
        return EnrollmentSession(embedder: try loadEmbedder(), cohort: ShippedCohort.embeddings, store: saving, replayDetector: .standard)
    }

    /// Removes the owner's template; voice stops until they enroll again.
    public func forgetOwner() throws {
        stop()
        try store.delete()
        status = .needsEnrollment
    }

    private func loadEmbedder() throws -> CoreMLSpeakerEmbedder {
        if let embedder { return embedder }
        let compiled = VoiceModels.ecapaPackage.deletingPathExtension().appendingPathExtension("mlmodelc")
        let made = try CoreMLSpeakerEmbedder(url: FileManager.default.fileExists(atPath: compiled.path) ? compiled : VoiceModels.ecapaPackage)
        embedder = made
        return made
    }
}

private final class CurrentPresence: FacePresenceProviding {
    let current: () -> FacePresenceProviding?

    init(_ current: @escaping () -> FacePresenceProviding?) { self.current = current }

    func presence(at time: Double) -> FacePresence { current()?.presence(at: time) ?? .absent(at: time) }
}

private final class SavingStore: SpeakerTemplateStore {
    let base: SpeakerTemplateStore
    let saved: () -> Void

    init(base: SpeakerTemplateStore, saved: @escaping () -> Void) { self.base = base; self.saved = saved }

    func load() throws -> SpeakerTemplate? { try base.load() }
    func save(_ template: SpeakerTemplate) throws { try base.save(template); DispatchQueue.main.async(execute: saved) }
    func delete() throws { try base.delete() }
}
#endif
