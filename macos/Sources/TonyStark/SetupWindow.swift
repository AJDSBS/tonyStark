import AppKit
import AVFoundation
import HUD
import Perception
import Gestures

private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// Everything the setup window needs to describe where the user is in setup.
struct GuideState {
    var now: Double
    var poseSeen: Pose?
    var poseSeenAt: Double
    var previewHandCount: Int
    var partialHand: Bool
    var calibrating: Bool
    var capturedTargets: Int
    var captureDeadline: Double?
    var captureNote: String
    var noCameras: Bool
    var noCalibrations: Bool
    var hasSelectedCalibration: Bool
    var trusted: Bool
    var liveEnabled: Bool
    var live: Bool
    var running: Bool
    var cameraReady: Bool
    var previewConfirmed: Bool
    var cameraProblem: String
    var voiceStatus: String
}

/// The controller window: camera and display pickers, the setup guide card, preview,
/// and the live-control toggles. Buttons send their actions to the app delegate.
final class SetupWindow {
    private unowned let actions: AppDelegate
    private let hud: HUDPresenter
    let window: NSWindow
    let preview = CameraPreview()
    let cameraPicker = NSPopUpButton()
    let displayPicker = NSPopUpButton()
    let startButton = NSButton(title: "Start camera", target: nil, action: nil)
    let liveToggle = NSButton(checkboxWithTitle: "Enable live Mac control", target: nil, action: nil)
    let calibrateButton = NSButton(title: "Calibrate aiming", target: nil, action: nil)
    let captureButton = NSButton(title: "Capture target (3 seconds)", target: nil, action: nil)
    let voiceSetupButton = NSButton(title: "Set up owner voice…", target: nil, action: nil)
    let permissionLabel = NSTextField(labelWithString: "")
    let calibrationLabel = NSTextField(wrappingLabelWithString: "")
    let sensitivity = NSSlider(value: 0.4, minValue: 0.25, maxValue: 0.65, target: nil, action: nil)
    private let guideTitle = NSTextField(wrappingLabelWithString: "")
    private let guideDetail = NSTextField(wrappingLabelWithString: "")
    private let guideFeedback = NSTextField(wrappingLabelWithString: "")
    private let guideProgress = NSProgressIndicator()
    private let voiceLabel = NSTextField(wrappingLabelWithString: "")
    private let backButton = NSButton(title: "Previous target", target: nil, action: nil)
    private let cancelButton = NSButton(title: "Cancel setup", target: nil, action: nil)
    private var statusLabel: NSTextField { hud.statusLabel }
    private var gestureLabel: NSTextField { hud.gestureLabel }
    private var closeTabStatus: NSTextField { hud.closeTabStatus }
    var voiceSetupTitle: String { voiceSetupButton.title }
    var voiceStatusText: String { voiceLabel.stringValue }

    init(actions: AppDelegate, hud: HUDPresenter) {
        self.actions = actions
        self.hud = hud
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 790, height: 780),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        buildWindow()
    }

    func show() {
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private static func cornerName(_ captured: Int) -> String {
        ["upper left ↖", "upper right ↗", "lower right ↘", "lower left ↙"][min(3, captured)]
    }

    private func text(_ string: String, size: CGFloat = 13, bold: Bool = false) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: string)
        label.font = .systemFont(ofSize: size, weight: bold ? .semibold : .regular)
        return label
    }
    private func button(_ title: String, _ action: Selector) -> NSButton {
        NSButton(title: title, target: actions, action: action)
    }
    private func buildWindow() {
        window.title = "Tony Stark · Mac Control"
        window.minSize = NSSize(width: 730, height: 600)
        window.isReleasedWhenClosed = false
        window.center()
        let scroll = NSScrollView(frame: window.contentView!.bounds)
        scroll.autoresizingMask = [.width, .height]; scroll.hasVerticalScroller = true
        window.contentView!.addSubview(scroll)
        let document = FlippedView()
        document.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = document
        let stack = NSStackView()
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(stack)
        NSLayoutConstraint.activate([
            document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            stack.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: document.trailingAnchor, constant: -24),
            stack.topAnchor.constraint(equalTo: document.topAnchor, constant: 22),
            stack.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -24)
        ])
        stack.addArrangedSubview(text("Let’s set up your hands and voice", size: 24, bold: true))
        stack.addArrangedSubview(text("Camera → four targets → practice → Mac control, with owner voice as a second native control surface. Start with your laptop screen."))
        cameraPicker.target = actions; cameraPicker.action = #selector(AppDelegate.cameraChanged)
        displayPicker.target = actions; displayPicker.action = #selector(AppDelegate.displayChanged)
        startButton.target = actions; startButton.action = #selector(AppDelegate.toggleCamera)
        stack.addArrangedSubview(NSStackView(views: [text("Camera"), cameraPicker, startButton]))
        stack.addArrangedSubview(NSStackView(views: [text("Screen"), displayPicker, button("Forget this pair", #selector(AppDelegate.forgetPair))]))
        buildGuide(in: stack)
        preview.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(preview)
        NSLayoutConstraint.activate([preview.widthAnchor.constraint(equalTo: stack.widthAnchor), preview.heightAnchor.constraint(equalToConstant: 200)])
        stack.addArrangedSubview(gestureLabel)
        stack.addArrangedSubview(closeTabStatus)
        liveToggle.target = actions; liveToggle.action = #selector(AppDelegate.changeLive)
        stack.addArrangedSubview(NSStackView(views: [liveToggle, button("Pause / Esc", #selector(AppDelegate.pause))]))
        voiceLabel.widthAnchor.constraint(equalToConstant: 520).isActive = true
        voiceSetupButton.target = actions; voiceSetupButton.action = #selector(AppDelegate.showVoiceSetup)
        stack.addArrangedSubview(NSStackView(views: [voiceSetupButton, voiceLabel]))
        stack.addArrangedSubview(NSStackView(views: [button("Open Accessibility settings…", #selector(AppDelegate.requestAccessibility)),
                                                   button("Show this app in Finder", #selector(AppDelegate.revealApp))]))
        stack.addArrangedSubview(permissionLabel)
        calibrateButton.target = actions; calibrateButton.action = #selector(AppDelegate.beginCalibration)
        stack.addArrangedSubview(calibrateButton)
        stack.addArrangedSubview(calibrationLabel)
        stack.addArrangedSubview(text("Three-finger pinch: thumb + index + middle. Pinch sensitivity (higher is easier):"))
        sensitivity.widthAnchor.constraint(equalToConstant: 340).isActive = true
        stack.addArrangedSubview(sensitivity)
        let instructions = text("Point toward a calibrated screen to arm the pointer.\nClick: Aim at a window, then open your palm. Close that palm into a fist to minimize the selected window.\nScroll: Aim inside a page. Hold up your index and middle fingers, then move your hand up or down.\nClose tab: Select your browser window, show both open palms until CLOSE BOTH HANDS appears, then make two fists. Repeat palms → fists within three seconds to close that same window. The controller remembers the browser window you last selected.\nMission Control: Clap twice quickly with both hands visible to the camera. Separate your hands between claps; after the first, the status says CLAP ONCE MORE. You can also make two fists, then open both hands, or make one fist and hold your palm open for about a second.\nDrag: Aim at a window, pinch thumb + index + middle, then move your hand. Release to drop.\nVoice: after owner enrollment, say “Jarvis, …”. Point with your hand and say “close this” or “put that there”; the voice target is the hand-driven cursor. Risky commands are confirmed with an open palm or cancelled with a fist. “Hands off” pauses gesture control and “hands on” resumes it while voice keeps listening.\nEsc or Pause stops live control. Losing the hand disarms. A second camera can be assigned to the monitor.")
        stack.addArrangedSubview(instructions)
        stack.addArrangedSubview(statusLabel)
        // Explicit widths let wrapping labels lay out consistently in AppKit stack views.
        for label in [calibrationLabel, instructions, statusLabel, closeTabStatus] {
            label.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
    }
    private func buildGuide(in stack: NSStackView) {
        let card = NSView()
        card.wantsLayer = true
        card.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.1).cgColor
        card.layer?.cornerRadius = 12
        card.translatesAutoresizingMaskIntoConstraints = false
        let content = NSStackView()
        content.orientation = .vertical; content.alignment = .leading; content.spacing = 9
        content.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(content); stack.addArrangedSubview(card)
        NSLayoutConstraint.activate([
            card.widthAnchor.constraint(equalTo: stack.widthAnchor),
            content.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
            content.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -16),
            content.topAnchor.constraint(equalTo: card.topAnchor, constant: 16),
            content.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -16)
        ])
        guideTitle.font = .systemFont(ofSize: 20, weight: .semibold)
        guideDetail.font = .systemFont(ofSize: 14)
        guideFeedback.font = .systemFont(ofSize: 13, weight: .medium)
        for label in [guideTitle, guideDetail, guideFeedback] {
            content.addArrangedSubview(label)
            label.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true
        }
        guideProgress.isIndeterminate = false; guideProgress.minValue = 0; guideProgress.maxValue = 4
        content.addArrangedSubview(guideProgress)
        guideProgress.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true
        captureButton.target = actions; captureButton.action = #selector(AppDelegate.advanceSetup)
        captureButton.bezelStyle = .rounded; captureButton.controlSize = .large
        backButton.target = actions; backButton.action = #selector(AppDelegate.previousTarget)
        cancelButton.target = actions; cancelButton.action = #selector(AppDelegate.cancelCalibration)
        content.addArrangedSubview(NSStackView(views: [captureButton, backButton, cancelButton]))
    }


    func update(_ state: GuideState) {
        voiceLabel.stringValue = state.voiceStatus
        let now = ProcessInfo.processInfo.systemUptime
        let seen = now - state.poseSeenAt < 0.3 ? state.poseSeen : nil
        backButton.isHidden = !state.calibrating; cancelButton.isHidden = !state.calibrating
        backButton.isEnabled = state.calibrating && state.capturedTargets > 0 && state.captureDeadline == nil
        guideProgress.isHidden = !state.calibrating
        guideProgress.doubleValue = Double(state.capturedTargets)
        captureButton.isEnabled = !state.noCameras
        let trusted = state.trusted
        liveToggle.state = state.liveEnabled ? .on : .off
        liveToggle.isEnabled = state.cameraReady && state.previewConfirmed && !state.noCalibrations && !state.calibrating && trusted
        liveToggle.toolTip = trusted ? "Enable gestures after checking the pointing preview." : "macOS has not granted this running copy Accessibility access. Use the permission recovery instructions in the setup card."
        let poseFeedback: String
        if state.previewHandCount == 2 && now - state.poseSeenAt < 0.3 {
            poseFeedback = state.calibrating ? "Use one hand to capture this target." : "Two hands detected. Clap twice for Mission Control, or open both palms then make two fists to close a browser tab."
        } else {
            switch seen {
            case .point: poseFeedback = "✓ Point detected. Keep your whole hand inside the camera preview."
            case .palm: poseFeedback = "Camera sees an open palm. Fold your middle, ring and little fingers; leave your index finger out."
            case .fist: poseFeedback = "Camera sees a fist. Extend just your index finger."
            case .pinch: poseFeedback = "Camera sees a pinch. Extend your index finger and fold the other fingers."
            case .twoFingers: poseFeedback = "Two fingers detected. To scroll, aim first, then hold both fingers up and move your hand vertically."
            case .other: poseFeedback = "Hand visible. Extend only your index finger; angle your hand so the camera can see it."
            case nil:
                poseFeedback = state.partialHand && now - state.poseSeenAt < 0.3
                    ? "Fingertip tracked, but the hand pose is uncertain. Show your wrist and knuckles too; turn your hand slightly so the camera can resolve the fingers."
                    : "No reliable hand pose yet. Keep your wrist and knuckles in view. If pointing straight hides the hand, tilt it slightly; a hidden finger cannot be tracked reliably."
            }
        }
        guideFeedback.textColor = seen == .point ? .systemGreen : .secondaryLabelColor
        if state.calibrating {
            guideTitle.stringValue = "Target \(state.capturedTargets + 1) of 4 · \(Self.cornerName(state.capturedTargets))"
            guideDetail.stringValue = "Point toward the cyan circle on your screen. Keep your index finger extended and your other fingers folded. Press Space, then hold that pose through the countdown."
            captureButton.title = "Capture this target · Space"
            captureButton.isEnabled = state.captureDeadline == nil
            if let deadline = state.captureDeadline {
                let seconds = max(1, Int(ceil(deadline - now)))
                guideTitle.stringValue = "\(seconds)… hold your point steady"
                guideFeedback.stringValue = poseFeedback
                guideProgress.doubleValue = Double(state.capturedTargets) + max(0, min(1, 1 - (deadline - now) / 3))
                captureButton.title = "Capturing…"
            } else {
                guideFeedback.stringValue = state.captureNote.isEmpty ? poseFeedback : state.captureNote + "\n" + poseFeedback
                if !state.captureNote.isEmpty { guideFeedback.textColor = state.captureNote.hasPrefix("✓") ? .systemGreen : .systemOrange }
            }
        } else if !state.running {
            guideTitle.stringValue = "Step 1 of 4 · Turn on your camera"
            guideDetail.stringValue = "Choose your camera above, then start it. If macOS asks to use the camera, choose Allow. Your windows stay still while you set up."
            guideFeedback.stringValue = state.cameraProblem.isEmpty ? "Next: we’ll check your pointing hand, then capture four screen targets." : state.cameraProblem
            let blocked = [.denied, .restricted].contains(AVCaptureDevice.authorizationStatus(for: .video))
            captureButton.title = blocked ? "Open Camera settings" : "Start camera"
        } else if !state.cameraReady {
            guideTitle.stringValue = "Step 1 of 4 · Waiting for the camera"
            guideDetail.stringValue = "If a camera permission dialog is open, click Allow. The preview will appear below when the camera is ready."
            guideFeedback.stringValue = "Camera starting…"; captureButton.title = "Waiting for camera…"
            captureButton.isEnabled = false
        } else if !state.hasSelectedCalibration {
            guideTitle.stringValue = "Step 2 of 4 · Make a pointing hand"
            guideDetail.stringValue = "Hold up one hand, extend your index finger, and fold the other fingers. Keep your wrist and knuckles in the preview. The yellow INDEX ring marks your fingertip; the message below confirms the full 3D pose. Next, we’ll capture four targets."
            guideFeedback.stringValue = poseFeedback
            captureButton.title = "I’m ready — show the first target"
        } else if !state.previewConfirmed {
            guideTitle.stringValue = "Step 3 of 4 · Try your aim in preview"
            guideDetail.stringValue = "Calibration saved. Hold your pointing gesture for about a second, then aim around this screen. The cyan circle should follow. If it feels wrong, choose Calibrate aiming again below."
            guideFeedback.stringValue = poseFeedback
            captureButton.title = "The circle follows my finger — continue"
        } else if !trusted {
            guideTitle.stringValue = "Step 4 of 4 · Refresh window-control permission"
            guideDetail.stringValue = "macOS hasn’t authorized this running copy yet. Open Privacy & Security → Accessibility. If Tony Stark is already on, select its row, remove it with −, then add this app again with + and turn it on. Use Show this app in Finder below to find the current copy."
            guideFeedback.stringValue = "Your calibration is saved. After replacing the old entry, return here; this card will update when macOS recognizes access."
            captureButton.title = "Open Accessibility settings…"
        } else if !state.live {
            guideTitle.stringValue = "Step 4 of 4 · Ready to test on your Mac"
            guideDetail.stringValue = "Enable control, then hold a point to arm. Aim inside a normal window; pinch thumb + index + middle together and move your hand. Open the pinch to drop. Press Esc at any time to pause. When you are ready, use Set up owner voice below so voice becomes a second native control surface."
            guideFeedback.stringValue = "Hold your aim steady for two seconds to keep the target in place. Open your palm to click; close it to minimize. Return to a clear pointing pose for a moment to aim again."
            captureButton.title = "Enable live Mac control"
        } else {
            guideTitle.stringValue = "You’re ready · Live Mac control"
            guideDetail.stringValue = "Point → palm clicks. Close that palm to minimize. Raise two fingers and move your hand vertically to scroll. Two palms → two fists closes the active browser tab; repeat within three seconds to close the same window. Clap twice quickly, separating your hands between claps, to open Mission Control. Two fists → two palms also works. Pinch three fingers to drag. Say “Jarvis, …” after voice setup; point and say “close this”, answer risky commands with palm or fist, and use “hands off/on” to pause or resume gestures. Esc pauses control."
            guideFeedback.stringValue = poseFeedback
            captureButton.title = "Pause control"
        }
    }
}
