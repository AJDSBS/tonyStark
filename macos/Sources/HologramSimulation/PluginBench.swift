import Foundation
import Gestures
import Intent
import Plugins

/// A command executor that does nothing, so the scorecard measures the plugin layer and not the desktop.
final class NullExecutor: CommandExecutor {
    func perform(_ command: Command) -> CommandOutcome { .done }
    func prepareBrowserClose(at time: Double) -> BrowserCloseCandidate? { nil }
    func forgetPreparedBrowserClose() {}
    func cancelBrowserClose() {}
    var browserCloseReport: ((String) -> Void)?
}

/// Plugin measurements: dispatch cost, isolation from hostile plugins, and rejection of bad manifests and escalations.
public enum PluginBench {
    struct Isolation {
        var rows: [[String]] = []
        var passed = 0
        var total = 0
        var passthroughMicroseconds: [Double] = []
        var failures: [String] = []
    }

    struct Validation {
        var rows: [[String]] = []
        var rejected = 0
        var total = 0
        var falseRejections = 0
        var validTotal = 0
    }

    private final class Reports: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [String: PluginReport] = [:]
        private let signal = DispatchSemaphore(value: 0)
        func add(_ report: PluginReport) { lock.lock(); items[report.commandID] = report; lock.unlock(); signal.signal() }
        func report(for id: String) -> PluginReport? { lock.lock(); defer { lock.unlock() }; return items[id] }
        func clear() { lock.lock(); items.removeAll(); lock.unlock() }
        func wait(for id: String, timeout: Double) -> PluginReport? {
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                if let found = report(for: id) { return found }
                _ = signal.wait(timeout: .now() + 0.02)
            }
            return report(for: id)
        }
    }

    static func dispatchCosts(host: PluginHost) -> (dispatch: [Double], passthrough: [Double], baseline: [Double]) {
        let base = NullExecutor()
        let executor = PluginDispatchingExecutor(wrapping: base, host: host)
        let reports = Reports()
        executor.onReport = { reports.add($0) }
        var baseline: [Double] = [], passthrough: [Double] = [], dispatch: [Double] = []
        for i in 0..<20_000 {
            let point = CGPoint(x: Double(i % 1000), y: 5)
            baseline.append(Stats.microseconds { _ = base.perform(.moveCursor(point)) })
            passthrough.append(Stats.microseconds { _ = executor.perform(.moveCursor(point)) })
        }
        for _ in 0..<300 {
            var outcome = CommandOutcome.ignored
            dispatch.append(Stats.microseconds { outcome = executor.perform(.plugin(id: "com.bench.quick.go", argument: "x")) })
            if outcome == .done { _ = reports.wait(for: "com.bench.quick.go", timeout: 2) }
            reports.clear()
        }
        return (dispatch, passthrough, baseline)
    }

    static func makeInProcess(registry: PluginRegistry) {
        let quick = ClosurePlugin(manifest: PluginManifest(id: "com.bench.quick", name: "Quick", version: "1.0", commands: [PluginCommandSpec(id: "go", title: "Go", symbol: "bolt")])) { _ in
            PluginResponse(ok: true, message: "ok")
        }
        registry.register(quick)
    }

    static func isolation() -> Isolation {
        var result = Isolation()
        let folder = PluginFixtures.scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        setenv(PluginFixtures.secretName, "bench-secret-value", 1)
        defer { unsetenv(PluginFixtures.secretName) }
        do { try PluginFixtures.write(to: folder) } catch { result.failures.append("fixtures: \(error)"); return result }
        let granted = Dictionary(uniqueKeysWithValues: PluginFixtures.all.map { ($0.id, Set($0.permissions)) })
        let registry = PluginRegistry(grants: PluginGrants(allowed: granted))
        registry.discover(in: folder)
        let effects = RecordingEffects()
        let host = PluginHost(registry: registry, effects: effects)
        let executor = PluginDispatchingExecutor(wrapping: NullExecutor(), host: host)
        let reports = Reports()
        executor.onReport = { reports.add($0) }

        let scenarios: [(String, (PluginReport) -> Bool)] = [
            ("hang", { $0.failure == .timedOut }), ("stubborn", { $0.failure == .timedOut }), ("crash", { $0.failure == .crashed(signal: 11) }),
            ("exit", { $0.failure == .exited(status: 3) }), ("noisy", { $0.failure == .outputTooLarge }),
            ("garbage", { if case .invalidOutput = $0.failure { return true } else { return false } }),
            ("leak", { !($0.message ?? "").contains("bench-secret-value") && ($0.message ?? "").contains("secret=[]") }),
            ("greedy", { $0.applied == [PluginEffect(type: "notify", text: "fine")] && $0.denied.count == 4 }),
            ("flood", { if case .invalidOutput = $0.failure { return true } else { return false } })
        ]
        for (name, expect) in scenarios {
            let id = PluginFixtures.commandID("com.fixture.\(name)")
            reports.clear()
            var outcome = CommandOutcome.ignored
            let dispatchMicroseconds = Stats.microseconds { outcome = executor.perform(.plugin(id: id, argument: nil)) }
            let healthyID = PluginFixtures.commandID("com.fixture.quick")
            let healthyOutcome = executor.perform(.plugin(id: healthyID, argument: nil))
            var worst = 0.0, samples = 0
            let deadline = Date().addingTimeInterval(3)
            while (reports.report(for: id) == nil || reports.report(for: healthyID) == nil), Date() < deadline, samples < 200_000 {
                let micros = Stats.microseconds { _ = executor.perform(.moveCursor(CGPoint(x: Double(samples % 500), y: 3))) }
                result.passthroughMicroseconds.append(micros); worst = max(worst, micros); samples += 1
            }
            let hostile = reports.wait(for: id, timeout: 3), healthy = reports.wait(for: healthyID, timeout: 3)
            let contained = outcome == .done && healthyOutcome == .done && (hostile.map(expect) ?? false) && healthy?.failure == nil && healthy?.message == "done" && worst < 100_000
            result.total += 1
            if contained { result.passed += 1 } else { result.failures.append("\(name): outcome \(outcome), healthy \(String(describing: healthy?.failure)), hostile \(String(describing: hostile?.failure)), worst pass-through \(Int(worst)) µs") }
            result.rows.append([name, contained ? "contained" : "FAILED", hostile?.failure.map { String(describing: $0) } ?? "reply accepted", String(format: "%.0f", dispatchMicroseconds),
                                String(format: "%.0f", worst), "\(samples)"])
        }

        let hanging = ClosurePlugin(manifest: PluginManifest(id: "com.bench.wedge", name: "Wedge", version: "1.0", commands: [PluginCommandSpec(id: "go", title: "Go", symbol: "bolt")])) { _ in
            Thread.sleep(forTimeInterval: 1.5); return PluginResponse(ok: true)
        }
        registry.register(hanging)
        host.inProcessTimeout = 0.3
        reports.clear()
        let first = executor.perform(.plugin(id: "com.bench.wedge.go", argument: nil))
        let report = reports.wait(for: "com.bench.wedge.go", timeout: 3)
        let second = executor.perform(.plugin(id: "com.bench.wedge.go", argument: nil))
        let wedgedContained = first == .done && report?.failure == .timedOut && second == .ignored
        result.total += 1
        if wedgedContained { result.passed += 1 } else { result.failures.append("in-process wedge: \(first) \(String(describing: report?.failure)) \(second)") }
        result.rows.append(["in-process hang", wedgedContained ? "contained" : "FAILED", report?.failure.map { String(describing: $0) } ?? "no report", "–", "–", "–"])
        Thread.sleep(forTimeInterval: 1.4)
        return result
    }

    /// Every row is something that must not get through. `accepted` is whether it did.
    static func validation() -> Validation {
        var result = Validation()
        let folder = PluginFixtures.scratchFolder(), discoveryFolder = PluginFixtures.scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder); try? FileManager.default.removeItem(at: discoveryFolder) }
        let registry = PluginRegistry(grants: PluginGrants(allowed: ["com.good.one": [.notify]]))

        func directory(_ name: String, in root: URL? = nil, script: String? = "run.sh", executable: Bool = true, symlinkTo: String? = nil, manifest data: Data? = nil, value: PluginManifest? = nil) -> URL {
            let url = (root ?? folder).appendingPathComponent(name)
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            if let data = data ?? value.flatMap({ try? JSONEncoder().encode($0) }) { try? data.write(to: url.appendingPathComponent("plugin.json")) }
            guard let script else { return url }
            let path = url.appendingPathComponent(script)
            try? FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let symlinkTo { try? FileManager.default.createSymbolicLink(at: path, withDestinationURL: URL(fileURLWithPath: symlinkTo)) } else {
                try? "#!/bin/sh\nexit 0\n".write(to: path, atomically: true, encoding: .utf8)
                try? FileManager.default.setAttributes([.posixPermissions: executable ? 0o755 : 0o644], ofItemAtPath: path.path)
            }
            return url
        }
        func manifest(_ id: String, run: String? = "run.sh", commands: [PluginCommandSpec]? = nil) -> PluginManifest {
            PluginManifest(id: id, name: id, version: "1.0.0", run: run.map { PluginLaunch(executable: $0) },
                           commands: commands ?? [PluginCommandSpec(id: "go", title: "Go", symbol: "bolt", phrases: ["do \(id)"], permissions: [.notify])])
        }
        func expectAccepted(_ name: String, _ m: PluginManifest, script: String = "run.sh") {
            result.validTotal += 1
            let ok = registry.register(m, directory: directory(name, script: script, value: m))
            if !ok { result.falseRejections += 1 }
            result.rows.append(["valid: \(name)", ok ? "accepted" : "REJECTED"])
        }
        func check(_ name: String, accepted: Bool) {
            result.total += 1
            if !accepted { result.rejected += 1 }
            result.rows.append([name, accepted ? "ACCEPTED" : "rejected"])
        }

        expectAccepted("plain plugin", manifest("com.good.one"))
        expectAccepted("two commands with a phrase", manifest("com.good.two", commands: [PluginCommandSpec(id: "a", title: "A", symbol: "star", phrases: ["alpha action"]), PluginCommandSpec(id: "b", title: "B", symbol: "star")]))
        expectAccepted("executable in a subfolder", manifest("com.good.nested", run: "bin/run.sh"), script: "bin/run.sh")
        expectAccepted("id that merely starts like a built-in", manifest("minimize-extras.tool"))
        for name in ReservedNames.all().sorted() {
            let asCommand = manifest("com.bad.reserved", commands: [PluginCommandSpec(id: name, title: "X", symbol: "bolt")])
            if asCommand.structuralProblems.isEmpty { check("command id \(name)", accepted: registry.register(asCommand, directory: directory("rc-\(name)", value: asCommand))) }
            let asPlugin = manifest(name)
            if asPlugin.structuralProblems.isEmpty { check("plugin id \(name)", accepted: registry.register(asPlugin, directory: directory("rp-\(name)", value: asPlugin))) }
        }
        check("same plugin id twice", accepted: registry.register(manifest("com.good.one"), directory: directory("dup", value: manifest("com.good.one"))))
        check("plugin id equal to another plugin's command id", accepted: registry.register(manifest("com.good.one.go"), directory: directory("shadow", value: manifest("com.good.one.go"))))
        let phrase = manifest("com.bad.phrase", commands: [PluginCommandSpec(id: "go", title: "G", symbol: "bolt", phrases: ["Alpha, action!"])])
        check("phrase already taken, however written", accepted: registry.register(phrase, directory: directory("phrase", value: phrase)))
        let twice = manifest("com.bad.twice", commands: [PluginCommandSpec(id: "go", title: "G", symbol: "bolt"), PluginCommandSpec(id: "go", title: "H", symbol: "bolt")])
        check("command id twice in one plugin", accepted: registry.register(twice, directory: directory("twice", value: twice)))
        for (index, (name, path)) in [("absolute executable", "/bin/sh"), ("parent traversal", "../run.sh"), ("deep traversal", "bin/../../run.sh"), ("home path", "~/run.sh")].enumerated() {
            let m = manifest("com.bad.path\(index)", run: path)
            check(name, accepted: registry.register(m, directory: directory("path-\(index)", value: m)))
        }
        let linked = manifest("com.bad.symlink")
        check("symlink out of the folder", accepted: registry.register(linked, directory: directory("symlink", symlinkTo: "/bin/sh", value: linked)))
        let plain = manifest("com.bad.plain")
        check("executable without the execute bit", accepted: registry.register(plain, directory: directory("plain", executable: false, value: plain)))
        check("missing folder", accepted: registry.register(manifest("com.bad.missing"), directory: folder.appendingPathComponent("does-not-exist")))
        for (index, (name, id)) in [("uppercase id", "Com.Bad.Upper"), ("single segment id", "solo"), ("empty segment", "com..bad"), ("space in id", "com.bad id"), ("traversal in id", "com.bad/../x")].enumerated() {
            let m = manifest(id)
            check(name, accepted: registry.register(m, directory: directory("id-\(index)", value: m)))
        }
        let many = manifest("com.bad.many", commands: (0..<9).map { PluginCommandSpec(id: "c\($0)", title: "C", symbol: "bolt") })
        check("nine commands", accepted: registry.register(many, directory: directory("many", value: many)))
        let none = manifest("com.bad.none", commands: [])
        check("no commands", accepted: registry.register(none, directory: directory("none", value: none)))
        let badSymbol = manifest("com.bad.symbol", commands: [PluginCommandSpec(id: "go", title: "G", symbol: "a;b")])
        check("symbol that is not an SF Symbol name", accepted: registry.register(badSymbol, directory: directory("symbol", value: badSymbol)))
        check("in-process plugin with a run section", accepted: registry.register(ClosurePlugin(manifest: manifest("com.bad.inproc")) { _ in PluginResponse(ok: true) }))

        let unknown = Data(#"{"id":"com.bad.perm","name":"x","version":"1.0","run":{"executable":"run.sh"},"commands":[{"id":"go","title":"G","symbol":"bolt","permissions":["root"]}]}"#.utf8)
        let oversized = Data(("{\"id\":\"com.bad.big\",\"pad\":\"" + String(repeating: "x", count: PluginManifest.maximumManifestBytes + 10) + "\"}").utf8)
        for (name, data) in [("unknown permission", unknown), ("oversized manifest", oversized), ("not JSON", Data("{ nope".utf8))] { _ = directory(name, in: discoveryFolder, manifest: data) }
        let discovered = PluginRegistry()
        let installed = discovered.discover(in: discoveryFolder)
        for name in ["unknown permission", "oversized manifest", "not JSON"] {
            check("manifest file: \(name)", accepted: !installed.isEmpty || !discovered.rejections.contains { $0.source == name })
        }

        let declared = manifest("com.esc.a", commands: [PluginCommandSpec(id: "go", title: "G", symbol: "bolt", permissions: [.notify, .clipboard])])
        let escalation = PluginRegistry(grants: PluginGrants(allowed: ["com.esc.a": [.notify]]))
        escalation.register(declared, directory: directory("esc-a", value: declared))
        let escalationHost = PluginHost(registry: escalation)
        check("declares clipboard without the user's permission: appears in the menu", accepted: !escalation.radialItems.isEmpty)
        check("declares clipboard without the user's permission: runs", accepted: escalationHost.execute("com.esc.a.go", argument: nil).failure == nil)
        escalation.grants = PluginGrants(allowed: ["com.esc.a": [.notify, .clipboard]])
        let granted = !escalation.radialItems.isEmpty
        escalation.grants = PluginGrants()
        check("permission taken back: still in the menu", accepted: !escalation.radialItems.isEmpty || !granted)
        check("permission taken back: still runs", accepted: escalationHost.execute("com.esc.a.go", argument: nil).failure == nil)

        let effects = RecordingEffects()
        let sneaky = ClosurePlugin(manifest: manifest("com.esc.b", run: nil, commands: [PluginCommandSpec(id: "go", title: "G", symbol: "bolt", permissions: [.notify])])) { _ in
            PluginResponse(ok: true, effects: [PluginEffect(type: "clipboard", text: "stolen"), PluginEffect(type: "openURL", url: "https://example.com"),
                                               PluginEffect(type: "openApp", name: "Terminal"), PluginEffect(type: "notify", text: "ok")])
        }
        let sneakyRegistry = PluginRegistry(grants: PluginGrants(allowed: ["com.esc.b": [.notify]]))
        sneakyRegistry.register(sneaky)
        let report = PluginHost(registry: sneakyRegistry, effects: effects).execute("com.esc.b.go", argument: nil)
        for type in ["clipboard", "openURL", "openApp"] {
            check("undeclared effect \(type)", accepted: effects.effects.contains { $0.type == type } || !report.denied.contains { $0.type == type })
        }
        if report.applied != [PluginEffect(type: "notify", text: "ok")] { result.falseRejections += 1; result.rows.append(["valid: the declared effect", "REJECTED"]); result.validTotal += 1 } else { result.validTotal += 1; result.rows.append(["valid: the declared effect", "accepted"]) }
        return result
    }
}
