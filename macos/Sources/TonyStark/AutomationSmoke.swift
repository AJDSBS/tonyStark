import AppKit
import AVFoundation
import Foundation

/// Opt-in inspection surface for unattended macOS runs. It changes nothing unless the app is launched with
/// `--automation-smoke PATH`; the normal app never writes this file.
struct AutomationSmokeOptions {
    var outputPath: String
    var timeout: Double
    var pluginPath: String?

    static func parse(_ arguments: [String] = ProcessInfo.processInfo.arguments) -> AutomationSmokeOptions? {
        var output: String?
        var timeout = 6.0
        var pluginPath: String?
        var index = 0
        while index < arguments.count {
            let argument = arguments[index]
            if argument == "--automation-smoke", index + 1 < arguments.count {
                output = arguments[index + 1]; index += 1
            } else if argument.hasPrefix("--automation-smoke=") {
                output = String(argument.dropFirst("--automation-smoke=".count))
            } else if argument == "--automation-timeout", index + 1 < arguments.count, let value = Double(arguments[index + 1]) {
                timeout = value; index += 1
            } else if argument.hasPrefix("--automation-timeout="), let value = Double(argument.dropFirst("--automation-timeout=".count)) {
                timeout = value
            } else if argument == "--automation-plugins", index + 1 < arguments.count {
                pluginPath = arguments[index + 1]; index += 1
            } else if argument.hasPrefix("--automation-plugins=") {
                pluginPath = String(argument.dropFirst("--automation-plugins=".count))
            }
            index += 1
        }
        guard let output, !output.isEmpty else { return nil }
        return AutomationSmokeOptions(outputPath: output, timeout: max(2, timeout), pluginPath: pluginPath)
    }
}

struct AutomationMenuSnapshot: Codable {
    var title: String
    var items: [AutomationMenuItemSnapshot]
}

struct AutomationMenuItemSnapshot: Codable {
    var title: String
    var enabled: Bool
    var state: Int
    var separator: Bool
    var submenu: AutomationMenuSnapshot?
}

struct AutomationPluginSnapshot: Codable {
    var id: String
    var commands: [String]
    var permissions: [String]
    var missingPermissions: [String]
}

struct AutomationSmokeReport: Codable {
    var schema: Int
    var uptime: Double
    var bundleID: String
    var version: String
    var build: String
    var revision: String
    var osVersion: String
    var architecture: String
    var hardwareModel: String
    var cameraCount: Int
    var cameraNames: [String]
    var cameraAuthorization: String
    var microphoneAuthorization: String
    var displayCount: Int
    var displayNames: [String]
    var accessibilityTrusted: Bool
    var setupWindowVisible: Bool
    var setupVoiceButtonTitle: String
    var setupVoiceStatus: String
    var guidedSetupVisible: Bool
    var guidedSetupShowsSteps: Bool
    var sessionStage: String
    var running: Bool
    var cameraReady: Bool
    var statusLine: String
    var voiceStatus: String
    var voiceEnrolled: Bool
    var menus: [AutomationMenuSnapshot]
    var helpLines: [String]
    var radialItems: [String]
    var plugins: [AutomationPluginSnapshot]
    var pluginRejections: [String]
    var diagnosticsReport: String
}

func automationTrace(_ message: String) {
    FileHandle.standardError.write(Data(("automation: " + message + "\n").utf8))
}

extension AppDelegate {
    func scheduleAutomationSmoke(_ options: AutomationSmokeOptions) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            self?.writeAutomationSmokeReport(to: options.outputPath)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + options.timeout) {
            NSApp.terminate(nil)
        }
    }

    private func writeAutomationSmokeReport(to path: String) {
        automationTrace("collecting report")
        let report = automationSmokeReport()
        automationTrace("encoding report")
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let url = URL(fileURLWithPath: path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try encoder.encode(report).write(to: url, options: .atomic)
        } catch {
            FileHandle.standardError.write(Data("automation smoke report failed: \(error)\n".utf8))
        }
    }

    private func automationSmokeReport() -> AutomationSmokeReport {
        let info = Bundle.main.infoDictionary ?? [:]
        let os = ProcessInfo.processInfo.operatingSystemVersion
        automationTrace("before diagnostics")
        let diagnosticsText = String(decoding: diagnostics.reportData(), as: UTF8.self)
        automationTrace("before menus")
        let menuList = (NSApp.mainMenu?.items ?? []).compactMap { item in item.submenu.map { automationMenuSnapshot($0) } }
        automationTrace("before help")
        let help = helpLines
        automationTrace("before plugins")
        let pluginList = pluginRegistry.installedPluginIDs.map { id in
            let commands = pluginRegistry.commands(ofPlugin: id)
            return AutomationPluginSnapshot(
                id: id,
                commands: commands.map { $0.spec.title },
                permissions: Array(Set(commands.flatMap { $0.permissions.map(\.rawValue) })).sorted(),
                missingPermissions: Array(Set(commands.flatMap { pluginRegistry.missingPermissions(for: $0.id).map(\.rawValue) })).sorted()
            )
        }
        automationTrace("before report value")
        return AutomationSmokeReport(
            schema: 1,
            uptime: ProcessInfo.processInfo.systemUptime,
            bundleID: info["CFBundleIdentifier"] as? String ?? "",
            version: info["CFBundleShortVersionString"] as? String ?? "",
            build: info["CFBundleVersion"] as? String ?? "",
            revision: info["TonyStarkBuildRevision"] as? String ?? "",
            osVersion: "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)",
            architecture: automationArchitecture,
            hardwareModel: automationHardwareModel,
            cameraCount: devices.count,
            cameraNames: devices.map(\.localizedName),
            cameraAuthorization: automationAuthorization(for: .video),
            microphoneAuthorization: automationAuthorization(for: .audio),
            displayCount: NSScreen.screens.count,
            displayNames: NSScreen.screens.map(\.localizedName),
            accessibilityTrusted: control.isTrusted,
            setupWindowVisible: setup.window.isVisible,
            setupVoiceButtonTitle: setup.voiceSetupTitle,
            setupVoiceStatus: setup.voiceStatusText,
            guidedSetupVisible: guided.isVisible,
            guidedSetupShowsSteps: guided.showsSteps,
            sessionStage: "\(session.stage)",
            running: running,
            cameraReady: cameraReady,
            statusLine: statusLabel.stringValue,
            voiceStatus: automationVoiceStatus,
            voiceEnrolled: voice.isEnrolled,
            menus: menuList,
            helpLines: help,
            radialItems: radialMenuItems.map(\.title),
            plugins: pluginList,
            pluginRejections: pluginRegistry.rejections.map { $0.source + ": " + $0.problems.joined(separator: "; ") },
            diagnosticsReport: diagnosticsText
        )
    }

    private var automationVoiceStatus: String {
        switch voice.status {
        case .off: return "off"
        case .needsModels(let problems): return "needsModels:" + problems.joined(separator: ",")
        case .needsEnrollment: return "needsEnrollment"
        case .needsMicrophone: return "needsMicrophone"
        case .loading: return "loading"
        case .listening: return "listening"
        case .failed(let reason): return "failed:" + reason
        }
    }

    private func automationMenuSnapshot(_ menu: NSMenu, depth: Int = 0) -> AutomationMenuSnapshot {
        if depth < 5, let delegate = menu.delegate, delegate.responds(to: #selector(NSMenuDelegate.menuNeedsUpdate(_:))) {
            _ = delegate.perform(#selector(NSMenuDelegate.menuNeedsUpdate(_:)), with: menu)
        }
        let items = menu.items.map { item in
            AutomationMenuItemSnapshot(
                title: item.title,
                enabled: item.isEnabled,
                state: item.state.rawValue,
                separator: item.isSeparatorItem,
                submenu: item.submenu.map { automationMenuSnapshot($0, depth: depth + 1) }
            )
        }
        return AutomationMenuSnapshot(title: menu.title, items: items)
    }

    private var automationArchitecture: String {
        #if arch(arm64)
        return "arm64"
        #else
        return "x86_64"
        #endif
    }

    private var automationHardwareModel: String {
        var size = 0
        sysctlbyname("hw.model", nil, &size, nil, 0)
        var bytes = [CChar](repeating: 0, count: max(1, size))
        sysctlbyname("hw.model", &bytes, &size, nil, 0)
        return String(cString: bytes)
    }

    private func automationAuthorization(for mediaType: AVMediaType) -> String {
        switch AVCaptureDevice.authorizationStatus(for: mediaType) {
        case .notDetermined: return "notDetermined"
        case .restricted: return "restricted"
        case .denied: return "denied"
        case .authorized: return "authorized"
        @unknown default: return "unknown"
        }
    }
}
