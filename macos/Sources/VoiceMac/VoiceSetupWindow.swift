#if os(macOS)
import AppKit
import AVFoundation
import Voice

/// The window behind "Set up voice…" and "Re-enroll owner voice…": models, then microphone
/// access, then the sixteen enrollment phrases hosted from `EnrollmentViewModel`. Each step only
/// starts when the owner presses its button; the only network use is the Whisper download they
/// start here, and every file is checked against its pinned SHA-256.
public final class VoiceSetupWindow: NSObject, NSWindowDelegate {
    /// Called once the window closes, finished or not.
    public var onClose: (() -> Void)?
    private let voice: VoiceController
    private let window: NSWindow
    private let stepLabel = NSTextField(labelWithString: "")
    private let promptLabel = NSTextField(wrappingLabelWithString: "")
    private let adviceLabel = NSTextField(wrappingLabelWithString: "")
    private let meter = NSLevelIndicator()
    private let progress = NSProgressIndicator()
    private let primary = NSButton(title: "", target: nil, action: nil)
    private let secondary = NSButton(title: "", target: nil, action: nil)
    private let cancelButton = NSButton(title: "Cancel", target: nil, action: nil)
    private let readAloud = NSButton(checkboxWithTitle: "Read each phrase aloud", target: nil, action: nil)
    private let speech = SystemSpeechOutput()
    private let microphone = MicrophoneSource()
    private var session: EnrollmentViewModel?
    private var primaryAction: (() -> Void)?
    private var secondaryAction: (() -> Void)?
    private var recorder = PhraseRecorder()
    private var recording = false

    public init(voice: VoiceController) {
        self.voice = voice
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 420), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        super.init()
        window.title = "Voice setup"
        window.isReleasedWhenClosed = false
        window.delegate = self
        stepLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        stepLabel.textColor = .secondaryLabelColor
        promptLabel.font = .systemFont(ofSize: 30, weight: .medium)
        promptLabel.preferredMaxLayoutWidth = 580
        adviceLabel.font = .systemFont(ofSize: 18)
        adviceLabel.preferredMaxLayoutWidth = 580
        meter.levelIndicatorStyle = .continuousCapacity
        meter.minValue = 0; meter.maxValue = 60; meter.warningValue = 54; meter.criticalValue = 58
        meter.setAccessibilityLabel("Microphone level")
        progress.isIndeterminate = false; progress.minValue = 0; progress.maxValue = 1
        readAloud.state = .off
        for (button, selector) in [(primary, #selector(pressPrimary)), (secondary, #selector(pressSecondary)), (cancelButton, #selector(cancel)),
                                   (readAloud, #selector(toggleReadAloud))] {
            button.target = self; button.action = selector
        }
        primary.keyEquivalent = "\r"
        primary.controlSize = .large; secondary.controlSize = .large; cancelButton.controlSize = .large
        let buttons = NSStackView(views: [cancelButton, Self.spacer(), readAloud, secondary, primary])
        buttons.orientation = .horizontal
        buttons.distribution = .fill
        let stack = NSStackView(views: [stepLabel, promptLabel, meter, progress, adviceLabel, Self.spacer(), buttons])
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 16
        stack.edgeInsets = NSEdgeInsets(top: 24, left: 28, bottom: 20, right: 28)
        stack.translatesAutoresizingMaskIntoConstraints = false
        window.contentView = NSView()
        window.contentView?.addSubview(stack)
        if let content = window.contentView {
            NSLayoutConstraint.activate([
                stack.leadingAnchor.constraint(equalTo: content.leadingAnchor), stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
                stack.topAnchor.constraint(equalTo: content.topAnchor), stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
                meter.widthAnchor.constraint(equalToConstant: 584), progress.widthAnchor.constraint(equalToConstant: 584),
                buttons.widthAnchor.constraint(equalToConstant: 584)
            ])
        }
        microphone.onFrame = { [weak self] frame in self?.received(frame) }
    }

    /// Opens the window at the first step that is not done yet. Listening stops meanwhile.
    public func show() {
        voice.stop()
        window.center()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        checkModels()
    }

    // MARK: Step 1: models

    private func checkModels() {
        show(step: "Step 1 of 3 · Models", prompt: "Checking the voice models…", advice: "Each file is checked against its pinned SHA-256.",
             primary: nil, secondary: nil, meter: false, progress: nil)
        DispatchQueue.global(qos: .userInitiated).async {
            let whisper = VoiceModels.whisperProblem, speaker = VoiceModels.speakerModelProblem
            DispatchQueue.main.async { self.modelsChecked(whisper: whisper, speaker: speaker) }
        }
    }

    private func modelsChecked(whisper: String?, speaker: String?) {
        if whisper == nil, speaker == nil { return checkMicrophone() }
        if whisper != nil {
            show(step: "Step 1 of 3 · Models", prompt: "Download the speech recognizer",
                 advice: "Whisper small.en, about 490 MB from Hugging Face, pinned to one revision. This is the only time voice uses the network. Every file is checked against its SHA-256 and nothing unverified is loaded.",
                 primary: ("Download", self.downloadWhisper), secondary: nil, meter: false, progress: nil)
        } else {
            show(step: "Step 1 of 3 · Models", prompt: "Add the speaker model",
                 advice: "Choose the ECAPA.mlpackage made by scripts/voice/convert-ecapa.py (there is no hosted copy yet). Its weights must match the pinned SHA-256; then Core ML loads it once to check it.",
                 primary: ("Choose ECAPA.mlpackage…", self.chooseSpeakerModel), secondary: nil, meter: false, progress: nil)
        }
    }

    private func downloadWhisper() {
        show(step: "Step 1 of 3 · Models", prompt: "Downloading Whisper…", advice: "", primary: nil, secondary: nil, meter: false, progress: 0)
        VoiceModels.installWhisper(progress: { [weak self] text, fraction in
            self?.adviceLabel.stringValue = text
            self?.progress.doubleValue = fraction
        }, completion: { [weak self] result in
            guard let self else { return }
            if case .failure(let error) = result {
                return self.show(step: "Step 1 of 3 · Models", prompt: "The download stopped", advice: "\(error)",
                                 primary: ("Try again", self.downloadWhisper), secondary: nil, meter: false, progress: nil)
            }
            self.checkModels()
        })
    }

    private func chooseSpeakerModel() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.treatsFilePackagesAsDirectories = false
        panel.message = "Choose ECAPA.mlpackage"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        show(step: "Step 1 of 3 · Models", prompt: "Checking the speaker model…", advice: url.path, primary: nil, secondary: nil, meter: false, progress: nil)
        VoiceModels.installSpeakerModel(from: url) { [weak self] result in
            guard let self else { return }
            if case .failure(let error) = result {
                return self.show(step: "Step 1 of 3 · Models", prompt: "That speaker model was not installed", advice: "\(error)",
                                 primary: ("Choose again…", self.chooseSpeakerModel), secondary: nil, meter: false, progress: nil)
            }
            self.checkModels()
        }
    }

    // MARK: Step 2: microphone

    private func checkMicrophone() {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            startEnrollment()
        case .notDetermined:
            show(step: "Step 2 of 3 · Microphone", prompt: "Allow the microphone",
                 advice: "Voice listens on this Mac only. Audio is never recorded to disk or uploaded. Speech recognition runs in the app with Whisper, so macOS Speech Recognition access is not needed.",
                 primary: ("Allow microphone", { MicrophoneSource.requestAccess { [weak self] _ in self?.checkMicrophone() } }),
                 secondary: nil, meter: false, progress: nil)
        default:
            show(step: "Step 2 of 3 · Microphone", prompt: "Microphone access is off",
                 advice: "Turn on Tony Stark in System Settings → Privacy & Security → Microphone, then press Check again.",
                 primary: ("Check again", { [weak self] in self?.checkMicrophone() }),
                 secondary: ("Open Privacy settings", {
                     if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") { NSWorkspace.shared.open(url) }
                 }), meter: false, progress: nil)
        }
    }

    // MARK: Step 3: enrollment

    private func startEnrollment() {
        do {
            let session = try voice.makeEnrollment()
            session.onChange = { [weak self] in self?.render() }
            self.session = session
            render()
        } catch {
            show(step: "Step 3 of 3 · Your voice", prompt: "The speaker model did not load", advice: "\(error)",
                 primary: ("Check models", { [weak self] in self?.checkModels() }), secondary: nil, meter: false, progress: nil)
        }
    }

    private func render() {
        guard let session else { return }
        let step = "Step 3 of 3 · Your voice · phrase \(min(session.acceptedCount + 1, session.phraseCount)) of \(session.phraseCount)"
        switch session.state {
        case .prompting:
            let stop: (String, () -> Void) = ("Stop", { [weak self] in self?.stopRecording() })
            let record: (String, () -> Void) = ("Record", { [weak self] in self?.startRecording() })
            show(step: step, prompt: session.currentPrompt ?? "", advice: recording ? "Listening… stop when the phrase ends." : "Press Record (Return), then read the phrase in your normal voice from where you usually sit.",
                 primary: recording ? stop : record, secondary: nil, meter: true,
                 progress: Double(session.acceptedCount) / Double(session.phraseCount))
            if !recording, readAloud.state == .on, let prompt = session.currentPrompt { speech.speak(prompt) {} }
        case .reviewing(_, let review):
            let next: (String, () -> Void) = ("Next phrase", { session.acceptPhrase() })
            let again: (String, () -> Void) = ("Read it again", { session.redoPhrase() })
            show(step: step, prompt: session.currentPrompt ?? "", advice: (review.accepted ? "✓ " : "✗ ") + review.advice,
                 primary: review.accepted ? next : again, secondary: review.accepted ? again : nil, meter: true,
                 progress: Double(session.acceptedCount) / Double(session.phraseCount))
        case .finished:
            let template = (session as? EnrollmentSession)?.template
            let summary = template.map { t in
                "Threshold \(String(format: "%.2f", t.threshold)) (\(t.calibration.rule)), from \(t.embeddings.count) phrases against \(t.calibration.cohortCount) other voices. It would have turned away \(Int((t.calibration.enrollmentRejectRate * 100).rounded())) % of your own phrases."
            } ?? ""
            show(step: "Done", prompt: "Your voice print is saved",
                 advice: "It stays in this Mac's Keychain; no audio was kept. \(summary) Voice is listening now: try “Jarvis, mute” with your face in view.",
                 primary: ("Close", { [weak self] in self?.window.close() }), secondary: nil, meter: false, progress: 1)
        case .failed(let reason):
            show(step: "Step 3 of 3 · Your voice", prompt: "Enrollment did not finish", advice: reason,
                 primary: ("Start again", { [weak self] in self?.startEnrollment() }), secondary: nil, meter: false, progress: nil)
        }
    }

    private func startRecording() {
        speech.stop()
        recorder = PhraseRecorder(minimumSpoken: EnrollmentPrompts.isShort(session?.currentPrompt ?? "") ? 0.3 : 1.0)
        do {
            try microphone.start()
            recording = true
        } catch {
            adviceLabel.stringValue = "The microphone did not start: \(error)"
        }
        render()
    }

    private func stopRecording() {
        guard recording else { return }
        microphone.stop()
        recording = false
        meter.doubleValue = 0
        session?.submit(recording: recorder.samples, sampleRate: 16000)
        if case .prompting? = session?.state { render() }
    }

    private func received(_ frame: AudioFrame) {
        guard recording else { return }
        let level = recorder.append(frame.samples)
        meter.doubleValue = level + 60
        if recorder.isComplete { stopRecording() }
    }

    // MARK: Layout and buttons

    private func show(step: String, prompt: String, advice: String, primary: (String, () -> Void)?, secondary: (String, () -> Void)?,
                      meter showsMeter: Bool, progress fraction: Double?) {
        stepLabel.stringValue = step
        promptLabel.stringValue = prompt
        if adviceLabel.stringValue != advice, !advice.isEmpty {
            NSAccessibility.post(element: adviceLabel, notification: .announcementRequested,
                                 userInfo: [.announcement: advice, .priority: NSAccessibilityPriorityLevel.high.rawValue])
        }
        adviceLabel.stringValue = advice
        self.primary.isHidden = primary == nil
        self.primary.title = primary?.0 ?? ""
        primaryAction = primary?.1
        self.secondary.isHidden = secondary == nil
        self.secondary.title = secondary?.0 ?? ""
        secondaryAction = secondary?.1
        meter.isHidden = !showsMeter
        readAloud.isHidden = session == nil
        progress.isHidden = fraction == nil
        progress.doubleValue = fraction ?? 0
    }

    private static func spacer() -> NSView {
        let view = NSView()
        view.setContentHuggingPriority(.init(1), for: .horizontal)
        view.setContentHuggingPriority(.init(1), for: .vertical)
        return view
    }

    @objc private func pressPrimary() { primaryAction?() }
    @objc private func pressSecondary() { secondaryAction?() }
    @objc private func toggleReadAloud() { if readAloud.state == .off { speech.stop() } else { render() } }
    @objc private func cancel() { window.close() }

    public func windowWillClose(_ notification: Notification) {
        if recording { microphone.stop(); recording = false }
        speech.stop()
        if let session, session.state != .finished { session.cancel() }
        session = nil
        onClose?()
    }
}

/// Collects one phrase and decides when it is over: after at least `minimumSpoken` seconds of speech
/// (a second, or 0.3 s for the short phrases) followed by a second of quiet, or at 11.5 s. Speech is
/// anything 10 dB over the quietest early level.
struct PhraseRecorder {
    let minimumSpoken: Double
    private(set) var samples: [Float] = []
    private var floorDB = 0.0
    private var spoken = 0.0
    private var quietSince: Double?

    init(minimumSpoken: Double = 1.0) { self.minimumSpoken = minimumSpoken }

    var duration: Double { Double(samples.count) / 16000 }
    var isComplete: Bool { duration >= 11.5 || (spoken >= minimumSpoken && duration - (quietSince ?? duration) >= 1.0) }

    /// Adds a frame and returns its level in dBFS.
    mutating func append(_ frame: [Float]) -> Double {
        guard !frame.isEmpty else { return -60 }
        samples += frame
        let power = frame.reduce(0) { $0 + Double($1) * Double($1) } / Double(frame.count)
        let level = max(-60, 10 * log10(max(power, 1e-12)))
        if duration <= 0.4 || level < floorDB { floorDB = min(floorDB, level) }
        if level > max(floorDB + 10, -50) {
            spoken += Double(frame.count) / 16000
            quietSince = nil
        } else if quietSince == nil {
            quietSince = duration
        }
        return level
    }
}
#endif
