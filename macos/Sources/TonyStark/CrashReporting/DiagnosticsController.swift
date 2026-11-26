import AppKit
import Diagnostics

/// The Diagnostics menu and the crash reporting lifecycle. Reports stay on this Mac. The user can read exactly
/// what a report contains, save it, and, only if they turn it on, have it sent to a server they name.
final class DiagnosticsController: NSObject, NSMenuItemValidation {
    private let store = CrashReportStore(directory: CrashReportStore.defaultDirectory)
    private let preferences = ReportingPreferences(storage: UserDefaultsConsentStorage())
    private let sender: ReportSender = URLSessionReportSender()
    private lazy var metricKit = MetricKitCollector(store: store)

    /// What the app knows about its running state; the controller never reaches into other modules.
    var latency: () -> LatencySnapshot? = { nil }
    var displayCount: () -> Int = { 0 }
    var cameraCount: () -> Int = { 0 }
    var updateChannel: () -> String? = { nil }
    var report: (String) -> Void = { _ in }

    func start() {
        store.adoptPending()
        CrashHandler.install(store: store)
        metricKit.start()
        uploadIfPermitted()
    }

    func makeMenu() -> NSMenu {
        let menu = NSMenu(title: "Diagnostics")
        menu.autoenablesItems = true
        let entries: [(String, Selector)] = [
            ("Show Diagnostics Report…", #selector(showReport)),
            ("Export Diagnostics Report…", #selector(exportReport)),
            ("Show Saved Crash Reports in Finder", #selector(revealCrashes)),
            ("Delete Saved Crash Reports", #selector(deleteCrashes)),
            ("Send Reports to My Server…", #selector(configureUpload)),
            ("Stop Sending and Revoke Consent", #selector(revokeUpload))
        ]
        for (index, entry) in entries.enumerated() {
            if index == 4 { menu.addItem(.separator()) }
            let item = NSMenuItem(title: entry.0, action: entry.1, keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        }
        return menu
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(deleteCrashes): return !store.reports().isEmpty
        case #selector(revokeUpload): return preferences.uploadAllowed
        case #selector(configureUpload):
            item.state = preferences.uploadAllowed ? .on : .off
            return true
        default: return true
        }
    }

    /// The one report builder; the preview, the export and the upload all use these exact bytes.
    func reportData() -> Data {
        let info = Bundle.main.infoDictionary
        let version = ProcessInfo.processInfo.operatingSystemVersion
        var model = [CChar](repeating: 0, count: 64)
        var size = model.count
        sysctlbyname("hw.model", &model, &size, nil, 0)
        #if arch(arm64)
        let architecture = "arm64"
        #else
        let architecture = "x86_64"
        #endif
        let timingText = (try? String(contentsOf: TimingLog.defaultFileURL, encoding: .utf8)).map { String($0.suffix(64 * 1024)) }
        let input = DiagnosticsInput(
            appVersion: info?["CFBundleShortVersionString"] as? String, appBuild: info?["CFBundleVersion"] as? String,
            appRevision: info?["TonyStarkBuildRevision"] as? String,
            osVersion: "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)", architecture: architecture,
            hardwareModel: String(cString: model), displays: displayCount(), cameras: cameraCount(),
            updateChannel: updateChannel(), latency: latency(), timingLogText: timingText, crashes: store.reports())
        return DiagnosticsReportBuilder.render(DiagnosticsReportBuilder.build(input))
    }

    private func uploadIfPermitted() {
        guard preferences.uploadAllowed, !store.reports().isEmpty else { return }
        DiagnosticsUploader.upload(reportData(), preferences: preferences, sender: sender) { [weak self] outcome in
            DispatchQueue.main.async {
                guard let self else { return }
                if outcome == .sent { self.store.deleteAll() }
            }
        }
    }

    @objc private func showReport() {
        let text = NSTextView(frame: NSRect(x: 0, y: 0, width: 560, height: 360))
        text.isEditable = false
        text.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        text.string = String(decoding: reportData(), as: UTF8.self)
        let scroll = NSScrollView(frame: text.frame)
        scroll.hasVerticalScroller = true
        scroll.documentView = text
        let alert = NSAlert()
        alert.messageText = "Diagnostics report"
        alert.informativeText = "This is everything a report contains: numbers and version names only. It never holds camera images, audio, hand or face landmarks, transcripts, window titles or file paths. Nothing is sent unless you turn sending on."
        alert.accessoryView = scroll
        alert.addButton(withTitle: "Done")
        alert.addButton(withTitle: "Copy")
        if alert.runModal() == .alertSecondButtonReturn {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text.string, forType: .string)
        }
    }

    @objc private func exportReport() {
        let panel = NSSavePanel()
        let day = ISO8601DateFormatter().string(from: Date()).prefix(10)
        panel.nameFieldStringValue = "TonyStark-diagnostics-\(day).json"
        panel.message = "Save the diagnostics report. You can read it before you share it."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try reportData().write(to: url, options: .atomic)
            report("Saved the diagnostics report to \(url.lastPathComponent).")
        } catch {
            report("Could not save the report: \(error.localizedDescription)")
        }
    }

    @objc private func revealCrashes() {
        try? FileManager.default.createDirectory(at: store.directory, withIntermediateDirectories: true)
        NSWorkspace.shared.open(store.directory)
    }

    @objc private func deleteCrashes() {
        store.deleteAll()
        report("Deleted the saved crash reports.")
    }

    @objc private func configureUpload() {
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 420, height: 24))
        field.placeholderString = "https://reports.example.com/ingest"
        field.stringValue = preferences.endpoint?.absoluteString ?? ""
        let alert = NSAlert()
        alert.messageText = "Send crash reports to a server you control?"
        alert.informativeText = "Off by default. If you agree, after a crash the next launch sends the report shown in Show Diagnostics Report, and nothing else, to the address below. It never holds camera images, audio, landmarks, transcripts, window titles or file paths. You can stop at any time."
        alert.accessoryView = field
        alert.addButton(withTitle: "Agree and send")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        do {
            try preferences.setEndpoint(field.stringValue)
            try preferences.grantConsent()
            report("Crash reports will be sent to \(field.stringValue) after a crash. Consent recorded.")
        } catch ReportingError.invalidEndpoint(let message) {
            report(message)
        } catch {
            report("Enter an https address first.")
        }
    }

    @objc private func revokeUpload() {
        preferences.revoke()
        report("Stopped sending reports. Consent revoked.")
    }
}
