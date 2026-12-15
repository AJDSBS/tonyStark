import XCTest
import AppCore
import Gestures
import Intent
import Perception
import Plugins
import Settings
import Simulation
import Spatial
import SpatialSimulation
@testable import Voice
import VoiceSimulation

/// Hand frames for a named pose, built the way `Tests/IntentTests/SyntheticHand.swift` builds them.
enum ChpHand {
    static func world(_ pose: Pose) -> [String: Point3D] {
        var joints = ["wrist": Point3D(0, 0, 0), "thumbTip": Point3D(-0.055, 0.035, 0.02)]
        let open: Set<String>
        switch pose {
        case .palm: open = ["index", "middle", "ring", "little"]
        case .point: open = ["index"]
        case .twoFingers: open = ["index", "middle"]
        default: open = []
        }
        for (i, finger) in ["index", "middle", "ring", "little"].enumerated() {
            let x = Double(i - 1) * 0.02
            joints[finger + "MCP"] = Point3D(x, 0.055, 0)
            if open.contains(finger) {
                joints[finger + "PIP"] = Point3D(x, 0.08, 0)
                joints[finger + "DIP"] = Point3D(x, 0.10, 0)
                joints[finger + "Tip"] = Point3D(x, 0.12, 0)
            } else {
                joints[finger + "PIP"] = Point3D(x, 0.07, -0.015)
                joints[finger + "DIP"] = Point3D(x, 0.045, -0.025)
                joints[finger + "Tip"] = Point3D(x, 0.035, -0.015)
            }
        }
        return joints
    }

    /// A hand centred on `center` whose palm is `size` long in the picture. With `intrinsics`, every joint also gets an image position
    /// that is the projection of its metric position, so a pointer that locates the fingertip in 3D finds a hand at a plausible depth;
    /// a pointing hand's fingertip is then exactly at `center`. Other poses keep the simple landmarks, whose centre is the palm.
    static func hand(_ pose: Pose, at center: Point, size: Double = 0.15, intrinsics: CameraIntrinsics? = nil) -> TrackedHand {
        let metric = world(pose)
        guard let intrinsics, pose == .point else {
            let image: [String: Point] = [
                "wrist": Point(center.x, center.y + size / 2),
                "middleMCP": Point(center.x, center.y - size / 2),
                "indexMCP": Point(center.x - 0.2 * size, center.y - 0.45 * size),
                "littleMCP": Point(center.x + 0.2 * size, center.y + 0.45 * size),
                "indexTip": center
            ]
            return TrackedHand(image: image, world: metric, handedness: .right)
        }
        let pixelsPerMetre = size * intrinsics.width / 0.055
        let tip = metric["indexTip"]!
        var image: [String: Point] = [:]
        for (name, joint) in metric {
            image[name] = Point(center.x - (joint.x - tip.x) * pixelsPerMetre / intrinsics.width, center.y + (joint.y - tip.y) * pixelsPerMetre / intrinsics.height)
        }
        return TrackedHand(image: image, world: metric, handedness: .right)
    }
}

/// The recording executor's view of what the app did, and the HUD's, for the assertions.
extension Rig {
    var performed: [Command] { recorder.commands.map(\.command) }
    var clickCount: Int { performed.filter { if case .click = $0 { return true } else { return false } }.count }
    var confirmationsAsked: Int { presenter.events.filter { if case .confirmationAsked = $0 { return true } else { return false } }.count }
    var confirmationEnds: [Bool?] { presenter.events.compactMap { if case .confirmationEnded(let confirmed) = $0 { return .some(confirmed) } else { return nil } } }
    var helpShown: [[String]] { presenter.events.compactMap { if case .helpShown(let lines) = $0 { return lines } else { return nil } } }

    /// Saves the identity four-point mapping for display 1 so a pointing hand arms the cursor on it.
    func installIdentityRoute() {
        let corners = [Point(0, 0), Point(1, 0), Point(1, 1), Point(0, 1)]
        let mapping = Calibration(camera: corners, desktop: corners)!
        CalibrationStore(store: store).save([SavedCalibration(cameraID: "sim", displayID: 1, desktopSignature: "test-desktop", mapping: mapping)])
    }
}

/// The app path of a risky voice command in one room: the camera frames of a scripted hand and the microphone's audio run on one
/// clock, so the hand sees the question the way it does in the app, and the voice pipeline sees the hand's answer.
final class ChpRoom {
    let rig = Rig()
    let confirmation = ManualConfirmation()
    let voice: VoiceRig
    /// The pose the scripted hand makes; nil lowers it.
    var pose: Pose?
    var center = Point(0.5, 0.5)
    var size = 0.15
    var extraHands: [TrackedHand] = []
    /// Set to give the hand image landmarks that agree with its metric ones, for a pointer that locates the fingertip in 3D.
    var intrinsics: CameraIntrinsics?
    private var nextFrame: Double

    init(start: Double = 1000, identityRoute: Bool = true) {
        voice = VoiceRig(confirmation: confirmation, start: start)
        nextFrame = start
        rig.session.voiceConfirmation = confirmation
        if identityRoute { rig.installIdentityRoute() }
    }

    var now: Double { voice.now }
    var performed: [Command] { voice.executor.performed }
    var pending: Bool { if case .confirming = voice.pipeline.state { return true } else { return false } }

    /// Feeds the camera frames due up to the voice clock.
    private func pump() {
        while nextFrame <= voice.now + 1e-9 {
            var hands = extraHands
            if let pose { hands.insert(ChpHand.hand(pose, at: center, size: size, intrinsics: intrinsics), at: 0) }
            rig.feed(HandFrame(source: "sim", time: nextFrame, aspectRatio: 1, hands: hands))
            if let cursor = rig.engine.cursor(at: voice.now) { voice.pointing.recordHand(cursor, at: voice.now) }
            nextFrame += 1.0 / 30
        }
    }

    private func stream(_ samples: [Float], from origin: Double) {
        var index = 0
        while index < samples.count {
            let end = min(samples.count, index + 320)
            voice.now = origin + Double(end) / 16000
            voice.pointing.record(CGPoint(x: 400, y: 300), at: voice.now)
            voice.pipeline.process(AudioFrame(samples: Array(samples[index..<end]), start: origin + Double(index) / 16000))
            pump()
            index = end
        }
    }

    /// Speaks `words` (at `pitch`, the owner's by default), then stays silent for `after` seconds.
    func say(_ words: String, after: Double, pitch: Double? = nil) {
        let origin = voice.now
        let clip = RigClip(f0: pitch ?? voice.owner, words: words.split(separator: " ").map(String.init))
        let script = clip.words.map { TranscriptWord(text: $0.text, start: $0.start + origin, end: $0.end + origin) }
        voice.wakeTranscriber.script = script
        voice.commandTranscriber.script = script
        stream(clip.samples + SyntheticSpeech.silence(after), from: origin)
    }

    /// Lets `seconds` pass in silence with the hand doing what `pose` says.
    func idle(_ seconds: Double) { stream(SyntheticSpeech.silence(seconds), from: voice.now) }

    /// Holds the hand in `pose` for `seconds`.
    func hold(_ pose: Pose?, _ seconds: Double, at center: Point? = nil) {
        self.pose = pose
        if let center { self.center = center }
        idle(seconds)
    }
}

/// A plugin written as a shell script in a temporary folder, the way a user installs one, and an effect handler that notes what it
/// was asked to show.
final class ChpPlugin: PluginEffectHandler {
    static let pluginID = "com.test.lights"
    static let commandID = "com.test.lights.toggle"
    static let phrase = "toggle the lights"
    static let title = "Lights"

    let folder: URL
    private let lock = NSLock()
    private var recorded: [PluginEffect] = []
    private let arrived = DispatchSemaphore(value: 0)

    init() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("tonystark-chp-\(UUID().uuidString)")
        let directory = folder.appendingPathComponent(Self.pluginID)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let manifest = PluginManifest(id: Self.pluginID, name: "Test lights", version: "1.0.0", run: PluginLaunch(executable: "run.sh", timeoutSeconds: 5),
                                      commands: [PluginCommandSpec(id: "toggle", title: Self.title, symbol: "lightbulb", phrases: [Self.phrase], permissions: [.notify])])
        try JSONEncoder().encode(manifest).write(to: directory.appendingPathComponent(PluginRegistry.manifestName))
        let script = directory.appendingPathComponent("run.sh")
        try "#!/bin/sh\ncat >/dev/null\nprintf '{\"ok\":true,\"message\":\"toggled\",\"effects\":[{\"type\":\"notify\",\"text\":\"lights\"}]}'\n"
            .write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    func perform(_ effect: PluginEffect, from pluginID: String) -> Bool {
        lock.lock(); recorded.append(effect); lock.unlock()
        arrived.signal()
        return true
    }

    var effects: [PluginEffect] { lock.lock(); defer { lock.unlock() }; return recorded }

    /// Waits for the plugin process to ask for its effect.
    func waitForEffect(timeout: Double = 5) -> Bool { arrived.wait(timeout: .now() + timeout) == .success }

    /// Discovers the plugin in `composition`, allows what it declares, and sends its effects here.
    func install(into composition: AppComposition, allow: Bool = true) -> [String] {
        composition.pluginHost.effects = self
        let installed = composition.registry.discover(in: folder)
        if allow { composition.registry.grants = PluginGrants(allowed: [Self.pluginID: [.notify]]) }
        return installed
    }
}

extension ChpRoom {
    /// The summoned radial menu: a held point arms the cursor, then an open palm held a second opens the ring at the cursor.
    func openRadialMenu() {
        hold(.point, 2.4)
        hold(.palm, 1.3)
    }

    /// Moves the open palm toward the wedge at `index` of `count` and closes the fist to choose it. Wedge `i` is at `i * 360 / count`
    /// degrees clockwise from 12 o'clock.
    func chooseWedge(_ index: Int, of count: Int) {
        let radians = Double(index) * 2 * .pi / Double(count)
        let origin = center
        hold(.palm, 0.3, at: Point(origin.x + 0.2 * sin(radians), origin.y - 0.2 * cos(radians)))
        hold(.fist, 0.6)
    }
}

/// The spatial pointer as the app puts it on the engine's aim path, with the face never seen: it aims with its four-point fallback
/// mapping of the fingertip, which is the identity here, so the resolver answers for every frame of a pointing hand.
enum ChpSpatial {
    static var screen: TrueScreen { SceneLibrary.laptop13.screens[0] }

    static func makeResolver() -> SpatialAimResolver {
        let scene = SceneLibrary.laptop13, screen = scene.screens[0]
        let corners = [Point(0, 0), Point(1, 0), Point(1, 1), Point(0, 1)]
        let size = PhysicalSize(widthMM: screen.plane.widthMM, heightMM: screen.plane.heightMM, source: .reported)
        let calibrated = CalibratedScreen(displayID: screen.displayID, bounds: screen.bounds, plane: screen.plane, reportedSize: size, fallback: Calibration(camera: corners, desktop: corners))
        let model = SpatialModel(cameraID: "sim", intrinsics: .assumed(width: 640, height: 480), screens: [calibrated], user: .uncalibrated,
                                 calibrationEye: scene.seat.midpoint, interocularMM: nil, residualDegrees: 0)
        return SpatialAimResolver(model: model, desktop: [screen.displayID: screen.bounds])
    }
}
