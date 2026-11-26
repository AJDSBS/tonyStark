import XCTest
import HologramSimulation
import Intent
import Plugins

private final class RecordingExecutor: CommandExecutor {
    var commands: [Command] = []
    func perform(_ command: Command) -> CommandOutcome { commands.append(command); return .done }
    func prepareBrowserClose(at time: Double) -> BrowserCloseCandidate? { nil }
    func forgetPreparedBrowserClose() {}
    func cancelBrowserClose() {}
    var browserCloseReport: ((String) -> Void)?
}

final class ExecutionTests: XCTestCase {
    private var folder: URL!
    private var registry: PluginRegistry!
    private var host: PluginHost!
    private let effects = RecordingEffects()

    override func setUpWithError() throws {
        folder = PluginFixtures.scratchFolder()
        try PluginFixtures.write(to: folder)
        setenv(PluginFixtures.secretName, "hunter2", 1)
        let granted = Dictionary(uniqueKeysWithValues: PluginFixtures.all.map { ($0.id, Set($0.permissions)) })
        registry = PluginRegistry(grants: PluginGrants(allowed: granted))
        registry.discover(in: folder)
        host = PluginHost(registry: registry, effects: effects)
    }

    override func tearDownWithError() throws {
        unsetenv(PluginFixtures.secretName)
        try? FileManager.default.removeItem(at: folder)
    }

    private func run(_ fixture: String) -> PluginReport { host.execute(PluginFixtures.commandID("com.fixture.\(fixture)"), argument: nil) }

    func testAllFixturesInstall() {
        XCTAssertEqual(registry.rejections, [])
        XCTAssertEqual(registry.installedPluginIDs.count, PluginFixtures.all.count)
    }

    func testAWellBehavedPluginRunsAndItsEffectIsApplied() {
        let report = run("ok")
        XCTAssertNil(report.failure); XCTAssertEqual(report.message, "hello")
        XCTAssertEqual(effects.effects, [PluginEffect(type: "notify", text: "hi")])
        XCTAssertTrue(report.denied.isEmpty)
    }

    func testAHungPluginIsStoppedAtItsTimeout() {
        let started = Date()
        XCTAssertEqual(run("hang").failure, .timedOut)
        XCTAssertLessThan(Date().timeIntervalSince(started), 1.5)
    }

    func testAPluginThatIgnoresTerminateIsKilled() {
        let started = Date()
        XCTAssertEqual(run("stubborn").failure, .timedOut)
        XCTAssertLessThan(Date().timeIntervalSince(started), 2.5)
    }

    func testACrashAndANonZeroExitAreReported() {
        XCTAssertEqual(run("crash").failure, .crashed(signal: 11))
        XCTAssertEqual(run("exit").failure, .exited(status: 3))
    }

    func testAFloodOfOutputIsCutOff() {
        let started = Date()
        XCTAssertEqual(run("noisy").failure, .outputTooLarge)
        XCTAssertLessThan(Date().timeIntervalSince(started), 1.5)
    }

    func testGarbageRepliesAreInvalidOutput() {
        guard case .invalidOutput = run("garbage").failure else { return XCTFail("\(String(describing: run("garbage").failure))") }
    }

    func testThePluginSeesNoSecretsFromTheAppsEnvironment() {
        let message = run("leak").message ?? ""
        XCTAssertTrue(message.contains("secret=[]"), message)
        XCTAssertFalse(message.contains("hunter2"))
        XCTAssertTrue(message.contains("home=[\(folder.appendingPathComponent("com.fixture.leak").resolvingSymlinksInPath().path)]"), message)
    }

    func testEffectsBeyondTheDeclaredPermissionsOrBadContentAreDenied() {
        let report = run("greedy")
        XCTAssertEqual(report.applied, [PluginEffect(type: "notify", text: "fine")])
        XCTAssertEqual(report.denied.map(\.type), ["clipboard", "openURL", "openApp", "rm"], "undeclared, file: URL, undeclared, unknown")
        XCTAssertEqual(effects.effects.count, 1)
    }

    func testTooManyEffectsInvalidateTheReply() {
        guard case .invalidOutput = run("flood").failure else { return XCTFail() }
    }

    func testARevokedGrantStopsTheCommandAtDispatchTime() {
        registry.grants = PluginGrants()
        XCTAssertEqual(run("ok").failure, .needsPermission([.notify]))
        XCTAssertTrue(effects.effects.isEmpty)
    }

    func testUnknownCommandsFailCleanly() {
        XCTAssertEqual(host.execute("com.nobody.run", argument: nil).failure, .unknownCommand)
    }

    func testInProcessPluginsRunAndTheirFailuresAreContained() throws {
        struct Boom: Error {}
        let manifest = PluginManifest(id: "com.inproc.demo", name: "Demo", version: "1.0", commands: [PluginCommandSpec(id: "go", title: "Go", symbol: "bolt")])
        var mode = 0
        let plugin = ClosurePlugin(manifest: manifest) { invocation in
            if mode == 1 { throw Boom() }
            if mode == 2 { Thread.sleep(forTimeInterval: 1) }
            return PluginResponse(ok: true, message: "arg=\(invocation.argument ?? "-")")
        }
        XCTAssertTrue(registry.register(plugin))
        XCTAssertEqual(host.execute("com.inproc.demo.go", argument: "x").message, "arg=x")
        mode = 1
        guard case .threw = host.execute("com.inproc.demo.go", argument: nil).failure else { return XCTFail() }
        mode = 2
        host.inProcessTimeout = 0.2
        XCTAssertEqual(host.execute("com.inproc.demo.go", argument: nil).failure, .timedOut)
        let external = PluginManifest(id: "com.inproc.external", name: "x", version: "1.0", run: PluginLaunch(executable: "run.sh"), commands: [PluginCommandSpec(id: "go", title: "Go", symbol: "bolt")])
        XCTAssertFalse(registry.register(ClosurePlugin(manifest: external) { _ in PluginResponse(ok: true) }), "an in-process plugin has no run section")
    }

    func testTheDispatchingExecutorPassesOtherCommandsStraightThrough() {
        let base = RecordingExecutor()
        let executor = PluginDispatchingExecutor(wrapping: base, host: host)
        XCTAssertEqual(executor.perform(.moveCursor(CGPoint(x: 1, y: 2))), .done)
        XCTAssertEqual(executor.perform(.missionControl), .done)
        XCTAssertEqual(base.commands, [.moveCursor(CGPoint(x: 1, y: 2)), .missionControl])
        XCTAssertNil(executor.prepareBrowserClose(at: 0))
    }

    func testAPluginCommandReturnsAtOnceAndReportsLater() {
        let executor = PluginDispatchingExecutor(wrapping: RecordingExecutor(), host: host)
        let reported = expectation(description: "report")
        var report: PluginReport?
        executor.onReport = { report = $0; reported.fulfill() }
        let started = Date()
        XCTAssertEqual(executor.perform(.plugin(id: PluginFixtures.commandID("com.fixture.hang"), argument: nil)), .done)
        XCTAssertLessThan(Date().timeIntervalSince(started), 0.05, "the stream does not wait for the plugin")
        wait(for: [reported], timeout: 5)
        XCTAssertEqual(report?.failure, .timedOut)
    }

    func testAHungPluginDoesNotDelayOtherCommandsOrOtherPlugins() {
        let base = RecordingExecutor()
        let executor = PluginDispatchingExecutor(wrapping: base, host: host)
        let done = expectation(description: "quick finished")
        executor.onReport = { if $0.commandID.hasSuffix("quick.run") { done.fulfill() } }
        _ = executor.perform(.plugin(id: PluginFixtures.commandID("com.fixture.hang"), argument: nil))
        XCTAssertEqual(executor.perform(.plugin(id: PluginFixtures.commandID("com.fixture.hang"), argument: nil)), .ignored, "still running")
        var slowest = 0.0
        for _ in 0..<2000 {
            let start = DispatchTime.now().uptimeNanoseconds
            _ = executor.perform(.moveCursor(.zero))
            slowest = max(slowest, Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
        }
        XCTAssertLessThan(slowest, 50, "worst pass-through in ms with a plugin hung")
        XCTAssertEqual(executor.perform(.plugin(id: PluginFixtures.commandID("com.fixture.quick"), argument: nil)), .done)
        wait(for: [done], timeout: 5)
        XCTAssertEqual(base.commands.count, 2000)
    }

    func testUnknownAndUnpermittedCommandsFailBeforeAnyQueueing() {
        let executor = PluginDispatchingExecutor(wrapping: RecordingExecutor(), host: host)
        guard case .failed = executor.perform(.plugin(id: "com.nobody.run", argument: nil)) else { return XCTFail() }
        registry.grants = PluginGrants()
        guard case .failed(let message) = executor.perform(.plugin(id: PluginFixtures.commandID("com.fixture.ok"), argument: nil)) else { return XCTFail() }
        XCTAssertTrue(message.contains("notify"))
    }
}
