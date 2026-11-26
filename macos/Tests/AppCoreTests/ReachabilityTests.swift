import XCTest

/// A feature that is built but never called from the running app is not a feature. This reads the sources, so it also covers the
/// macOS-only app target, which does not compile on every machine that runs the tests: for each feature, the symbol that starts it
/// must be mentioned in the module that wires it into the app.
final class ReachabilityTests: XCTestCase {
    private let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Sources")

    private func text(of module: String) -> String {
        let root = sources.appendingPathComponent(module)
        guard let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else { return "" }
        return files.compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
            .compactMap { try? String(contentsOf: $0, encoding: .utf8) }.joined(separator: "\n")
    }

    private func requireSymbols(_ module: String, _ symbols: [String], feature: String, file: StaticString = #filePath, line: UInt = #line) {
        let body = text(of: module)
        XCTAssertFalse(body.isEmpty, "no sources found for \(module)", file: file, line: line)
        for symbol in symbols {
            XCTAssertTrue(body.contains(symbol), "\(feature): \(module) never uses \(symbol), so the feature is not reachable", file: file, line: line)
        }
    }

    func testEveryBuiltFeatureIsWiredIntoTheComposition() {
        requireSymbols("AppCore", ["OnboardingController", "beginOnboarding"], feature: "guided onboarding")
        requireSymbols("AppCore", ["ScreenCalibrationSession", "beginScreenCalibration", "SpatialModelStore"], feature: "screen calibration")
        requireSymbols("AppCore", ["SpatialPointer", "RecalibrationMonitor", "beginSpotCheck", "aimResolver"], feature: "spatial pointing and recalibration")
        requireSymbols("AppCore", ["PluginRegistry", "PluginHost", "PluginDispatchingExecutor", "radialItems", "voicePhrases"], feature: "plugins")
        requireSymbols("AppCore", ["beginConfirmation", "endConfirmation", "ManualConfirmation"], feature: "confirm gesture")
        requireSymbols("AppCore", ["HelpCatalog", "helpLines"], feature: "help")
        requireSymbols("Intent", ["ConfirmGesture", "aimResolver", "stark.radial", "helpShown"], feature: "engine hooks")
        requireSymbols("Spatial", ["AirTrackpad", "PointingMode"], feature: "air trackpad")
    }

    func testTheMacAppHostsTheComposition() {
        requireSymbols("TonyStark", ["AppComposition(", "session.receive(", "session.receive(face:", "session.tick(", "connectSession"], feature: "composition")
        requireSymbols("TonyStark", ["beginGuidedSetup", "GuidedSetupWindow", "sessionChanged"], feature: "onboarding window")
        requireSymbols("TonyStark", ["chooseScreenCalibration", "checkAim", "choosePointing", "restoreSpatialPointing", "QuartzDisplaySizes"], feature: "screen calibration and pointing")
        requireSymbols("TonyStark", ["voiceConfirmation", "grammarRules", "pluginGrammarRules", "refreshGrammar"], feature: "voice confirm and plugin phrases")
        requireSymbols("TonyStark", ["helpLines", "HelpWindow", "makeHelpMenu", "radialMenuItems"], feature: "help and radial menu")
        requireSymbols("TonyStark", ["beginCalibration"], feature: "four-point calibration kept as the fallback")
        requireSymbols("TonyStark", ["voice.lips", "session.mouth"], feature: "lip sync")
    }

    func testTheVoiceHardeningIsSwitchedOnInTheMacController() {
        requireSymbols("VoiceMac", ["replayDetector = .standard", "pipeline.lips", "replayDetector: .standard"], feature: "replay detector and lip sync")
        requireSymbols("AppCore", ["MouthActivityRecorder", "mouthOpening"], feature: "mouth readings from the face tracker")
        requireSymbols("Perception", ["mouthOpening", "upperLipInner"], feature: "mouth opening from face landmarks")
    }

    func testThePackageLinksTheAppToTheComposition() throws {
        let package = try String(contentsOf: sources.deletingLastPathComponent().appendingPathComponent("Package.swift"), encoding: .utf8)
        let app = try XCTUnwrap(package.components(separatedBy: "name: \"TonyStark\", dependencies:").last)
        XCTAssertTrue(app.prefix(400).contains("\"AppCore\""), "the app target must depend on AppCore")
    }

    func testNoFeatureModuleIsLeftOutOfTheComposition() {
        for module in ["Onboarding", "Spatial", "Plugins", "Settings", "Voice", "Intent", "Gestures"] {
            XCTAssertTrue(text(of: "AppCore").contains("import \(module)"), "AppCore does not import \(module)")
        }
    }
}
