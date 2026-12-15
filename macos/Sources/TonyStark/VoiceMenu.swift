import AppKit
import Carbon.HIToolbox
import Diagnostics
import Intent
import Voice
import VoiceMac

/// The Voice menu, the voice lines on the HUD status label, and the keyboard alternative to the
/// confirm gesture. Voice stays off at launch unless an owner is enrolled and listening was left on;
/// nothing here asks for a permission or uses the network until the owner picks a menu item.
///
/// Confirm: while a risky command waits, an open palm confirms and a fist declines (the gesture engine
/// answers through `AppSession`). Return and Esc stay as the accessible alternative, from any app. The two
/// keys are taken as global hot keys only for that wait, so the key press never reaches the frontmost app.
final class VoiceMenu: NSObject, NSMenuDelegate {
    private let voice: VoiceController
    private let status: () -> NSTextField
    private let keys = ConfirmKeys()
    private var setupWindow: VoiceSetupWindow?
    private var heard = ""
    private var pending = false
    private static let listeningKey = "voiceListening"

    init(voice: VoiceController, status: @escaping () -> NSTextField) {
        self.voice = voice; self.status = status
        super.init()
        keys.onKey = { [weak self] confirmed in self?.respond(confirmed) }
    }

    private var wantsListening: Bool {
        get { UserDefaults.standard.object(forKey: Self.listeningKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: Self.listeningKey) }
    }

    /// Hooks the voice events to the HUD and starts listening if the owner set voice up before.
    func start() {
        voice.onEvent = { [weak self] event, _ in self?.show(event) }
        voice.onStatus = { [weak self] status in self?.show(status) }
        resume()
    }

    private func resume() {
        if voice.isEnrolled, wantsListening { voice.start() }
    }

    // MARK: Menu

    func makeMenu() -> NSMenu {
        let menu = NSMenu(title: "Voice")
        menu.delegate = self
        menu.autoenablesItems = false
        menuNeedsUpdate(menu)
        return menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let line = NSMenuItem(title: statusLine, action: nil, keyEquivalent: "")
        line.isEnabled = false
        menu.addItem(line)
        menu.addItem(.separator())
        let enrolled = voice.isEnrolled
        add(enrolled ? "Re-enroll owner voice…" : "Set up voice…", #selector(openSetup), to: menu)
        add("Delete my voice print", #selector(deleteVoicePrint), to: menu, enabled: enrolled)
        add(voice.isListening ? "Stop listening" : "Start listening", #selector(toggleListening), to: menu, enabled: enrolled)
        menu.addItem(.separator())
        let guest = NSMenuItem(title: "Guest session", action: nil, keyEquivalent: "")
        guest.isEnabled = voice.isListening
        let guests = NSMenu(title: "Guest session")
        guests.autoenablesItems = false
        for minutes in [10, 30, 60] {
            let item = add("Allow guests for \(minutes) minutes (safe commands only)", #selector(startGuests(_:)), to: guests)
            item.representedObject = minutes
        }
        add("End guest session", #selector(endGuests), to: guests, enabled: voice.guestSession?.isActive(at: MonotonicClock.now()) == true)
        guest.submenu = guests
        menu.addItem(guest)
        let strictness = NSMenuItem(title: "Strictness", action: nil, keyEquivalent: "")
        let modes = NSMenu(title: "Strictness")
        modes.autoenablesItems = false
        let choices: [(String, PresencePolicy.Mode)] = [("Face required (default)", .strict),
                                                        ("Face required; safe commands when the camera is off", .voiceOnlyWhenCameraOff),
                                                        ("Voice only, no face check", .voiceOnly)]
        for (title, mode) in choices {
            let item = add(title, #selector(chooseStrictness(_:)), to: modes)
            item.representedObject = mode.rawValue
            item.state = voice.presenceMode == mode ? .on : .off
        }
        strictness.submenu = modes
        menu.addItem(strictness)
        menu.addItem(.separator())
        add("Confirm pending command (Return)", #selector(confirmPending), to: menu, enabled: pending)
        add("Decline pending command (Esc)", #selector(declinePending), to: menu, enabled: pending)
    }

    @discardableResult
    private func add(_ title: String, _ action: Selector, to menu: NSMenu, enabled: Bool = true) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.isEnabled = enabled
        menu.addItem(item)
        return item
    }

    /// One line: needs models, needs enrollment, listening, paused for no face, microphone denied.
    var statusLine: String {
        switch voice.status {
        case .off: return voice.isEnrolled ? "Voice: off" : "Voice: not set up"
        case .needsModels: return "Voice: needs models (Set up voice…)"
        case .needsEnrollment: return "Voice: needs enrollment"
        case .needsMicrophone: return "Voice: microphone denied (System Settings → Privacy → Microphone)"
        case .loading: return "Voice: loading Whisper…"
        case .failed(let reason): return "Voice: failed: \(reason)"
        case .listening:
            guard voice.presenceMode != .voiceOnly else { return "Voice: listening (no face check)" }
            if voice.camera() != .running { return "Voice: listening, paused: camera off" }
            let now = MonotonicClock.now()
            let face = voice.presence.presence(at: now)
            return face.present && now - face.timestamp < 1 ? "Voice: listening" : "Voice: listening, paused: face not seen"
        }
    }

    @objc private func openSetup() { showSetup() }

    /// Opens owner-voice enrollment or re-enrollment; the setup window and the Voice menu share this entry point.
    func showSetup() {
        let window = setupWindow ?? VoiceSetupWindow(voice: voice)
        window.onClose = { [weak self] in self?.resume() }
        setupWindow = window
        window.show()
    }

    @objc private func deleteVoicePrint() {
        let alert = NSAlert()
        alert.messageText = "Delete your voice print?"
        alert.informativeText = "Voice stops until you set it up again. The voice print is removed from this Mac's Keychain."
        alert.addButton(withTitle: "Delete")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        do {
            try voice.forgetOwner()
            status().stringValue = "Voice · voice print deleted."
        } catch {
            status().stringValue = "Voice · could not delete the voice print: \(error)"
        }
    }

    @objc private func toggleListening() {
        if voice.isListening {
            wantsListening = false
            voice.stop()
            status().stringValue = "Voice · stopped listening."
        } else {
            wantsListening = true
            voice.start()
        }
    }

    @objc private func startGuests(_ sender: NSMenuItem) {
        guard let minutes = sender.representedObject as? Int else { return }
        voice.startGuestSession(minutes: Double(minutes))
    }

    @objc private func endGuests() { voice.endGuestSession() }

    @objc private func chooseStrictness(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let mode = PresencePolicy.Mode(rawValue: raw) else { return }
        voice.presenceMode = mode
    }

    @objc private func confirmPending() { respond(true) }
    @objc private func declinePending() { respond(false) }

    /// The hot keys go first, so a confirmed "send" can press Return in the app.
    private func respond(_ confirmed: Bool) {
        guard pending else { return }
        pending = false
        keys.disable()
        voice.confirmation.respond(confirmed ? .confirmed : .declined, at: MonotonicClock.now())
    }

    // MARK: HUD

    private func show(_ status: VoiceController.Status) {
        guard status != .off else {
            if pending { pending = false; keys.disable() }
            return
        }
        self.status().stringValue = "Voice · " + String(statusLine.dropFirst("Voice: ".count))
    }

    private func show(_ event: VoiceEvent) {
        let text: String
        switch event {
        case .transcript(let words, isFinal: true):
            heard = words
            text = "Heard: “\(words)”"
        case .confirmationRequested:
            pending = true
            keys.enable()
            text = "Needs confirm: “\(heard)”. Open palm confirms, fist declines (or Return / Esc)."
        case .state(let state):
            if case .confirming = state { return }
            if pending { pending = false; keys.disable() }
            return
        case .executed(_, .done): text = "Done: “\(heard)”"
        case .executed(_, .failed(let reason)): text = "Could not do “\(heard)”: \(reason)"
        case .control(let action, let outcome):
            if case .failed(let reason) = outcome {
                text = reason
            } else {
                switch action {
                case .pauseGestures: text = "Gesture control is paused. Voice is still listening."
                case .resumeGestures: text = "Gesture control is back on."
                case .showHelp: text = "Gesture and voice help is on screen."
                }
            }
        case .rejected(let reason): text = describe(reason)
        case .said(let reply):
            let label = status()
            label.stringValue += label.stringValue.hasPrefix("Voice · ") ? " Jarvis: “\(reply)”" : ""
            return
        case .guestSession(let session):
            text = session.map { "Guest session on for \(Int(($0.expires - $0.started) / 60)) minutes, safe commands only." } ?? "Guest session ended."
        default: return
        }
        status().stringValue = "Voice · " + text
    }

    private func describe(_ reason: VoiceRejection) -> String {
        switch reason {
        case .denied(.notOwner), .denied(.ownerOnly): return "Not the owner's voice."
        case .denied(.noFace): return "Face not seen. Look at the screen and say it again."
        case .denied(.cameraUnavailable): return "Camera is off, so voice commands are blocked (Voice → Strictness)."
        case .denied(.guestNotPermitted): return "Guests can't do that."
        case .denied(.noOwnerEnrolled): return "No owner voice yet: Voice → Set up voice…"
        case .unrecognized: return "“\(heard)” is not a command I know."
        case .ambiguous(let options): return "Which one: \(options.joined(separator: " or "))?"
        case .unresolvedPointing: return "Could not tell where you pointed."
        case .askedToRepeat: return "Voice just under the owner's threshold: asked to say it again."
        case .cancelled: return "Cancelled."
        case .declined: return "Declined."
        case .confirmationTimedOut: return "No confirmation within 7 seconds, so it was cancelled."
        case .noTranscript: return "Didn't catch that."
        }
    }
}

/// Voice control of the rest of the control surface. These stay owner-only in `VoicePipeline`; this is only
/// the action after authorization. Pausing affects the hand channel, never voice itself, so the owner can
/// always turn control back on by speaking.
extension AppDelegate {
    func performVoiceControl(_ action: VoiceControlAction) -> CommandOutcome {
        switch action {
        case .pauseGestures:
            pause()
            return .done
        case .resumeGestures:
            guard !live else { return .done }
            setup.liveToggle.state = .on
            changeLive()
            guard live else {
                let reason = statusLabel.stringValue
                return .failed(reason.isEmpty ? "Gesture control is not ready yet." : reason)
            }
            return .done
        case .showHelp:
            if holo.isEnabled { composition.presenter.hologram(.helpShown(helpLines)) }
            else { showHelp() }
            return .done
        }
    }
}

/// Return and Esc as global hot keys, registered only while a confirmation is pending.
final class ConfirmKeys {
    /// true for Return (confirm), false for Esc (decline). Called on the main thread.
    var onKey: ((Bool) -> Void)?
    private var handler: EventHandlerRef?
    private var registered: [EventHotKeyRef] = []
    private static let signature: OSType = 0x5453_564B

    func enable() {
        guard registered.isEmpty else { return }
        if handler == nil {
            var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
                guard let event, let context else { return OSStatus(eventNotHandledErr) }
                var id = EventHotKeyID()
                GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                                  MemoryLayout<EventHotKeyID>.size, nil, &id)
                Unmanaged<ConfirmKeys>.fromOpaque(context).takeUnretainedValue().onKey?(id.id == 1)
                return OSStatus(noErr)
            }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &handler)
        }
        for (id, code) in [(UInt32(1), kVK_Return), (UInt32(2), kVK_Escape)] {
            var ref: EventHotKeyRef?
            let status = RegisterEventHotKey(UInt32(code), 0, EventHotKeyID(signature: Self.signature, id: id), GetApplicationEventTarget(), 0, &ref)
            if status == OSStatus(noErr), let ref { registered.append(ref) }
        }
    }

    func disable() {
        for ref in registered { UnregisterEventHotKey(ref) }
        registered.removeAll()
    }

    deinit {
        disable()
        if let handler { RemoveEventHandler(handler) }
    }
}
