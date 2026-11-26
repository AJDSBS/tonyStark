import Foundation

/// Runs an external plugin: an executable that reads one JSON request on stdin and writes one JSON response on stdout.
/// It has a hard timeout, an environment with nothing but the basics (no secrets), a cap on how much it may print, and a
/// crash comes back as a `PluginFailure` rather than anything that reaches the app.
public enum PluginProcess {
    public static let outputLimit = 256 * 1024

    /// Held from creating a plugin's pipes until its stdin is closed. A child started in that window can inherit the write end of
    /// another plugin's stdin (Foundation on Linux does not close descriptors in the child), and that plugin would then never see
    /// end of input for as long as the child lives. Starting one process at a time rules the leak out.
    private static let spawnLock = NSLock()

    /// The only variables a plugin sees. Everything else in the app's environment, tokens and keys included, is dropped.
    public static func scrubbedEnvironment(home: URL) -> [String: String] {
        ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": home.path, "TMPDIR": NSTemporaryDirectory(), "LANG": "en_US.UTF-8", "TONYSTARK_PLUGIN_PROTOCOL": "\(PluginInvocation.currentProtocol)"]
    }

    private final class Collector: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()
        private(set) var overflowed = false
        func append(_ chunk: Data) -> Bool {
            lock.lock(); defer { lock.unlock() }
            guard !overflowed else { return false }
            data.append(chunk)
            if data.count > PluginProcess.outputLimit { overflowed = true; data = Data() }
            return !overflowed
        }
        var collected: (data: Data, overflowed: Bool) { lock.lock(); defer { lock.unlock() }; return (data, overflowed) }
    }

    /// Runs `launch` from `directory` and decodes its reply.
    public static func run(_ launch: PluginLaunch, in directory: URL, invocation: PluginInvocation) -> Result<PluginResponse, PluginFailure> {
        signal(SIGPIPE, SIG_IGN)
        let root = directory.resolvingSymlinksInPath()
        let executable = root.appendingPathComponent(launch.executable).resolvingSymlinksInPath()
        guard executable.path.hasPrefix(root.path + "/") else { return .failure(.launchFailed("the executable is outside the plugin folder")) }
        guard FileManager.default.isExecutableFile(atPath: executable.path) else { return .failure(.launchFailed("the executable is missing or not executable")) }
        guard let request = try? JSONEncoder().encode(invocation) else { return .failure(.launchFailed("could not encode the request")) }

        spawnLock.lock()
        var spawnLocked = true
        func unlockSpawn() { if spawnLocked { spawnLocked = false; spawnLock.unlock() } }
        defer { unlockSpawn() }

        let process = Process()
        process.executableURL = executable
        process.arguments = launch.arguments ?? []
        process.currentDirectoryURL = root
        process.environment = scrubbedEnvironment(home: root)
        let input = Pipe(), output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let collector = Collector()
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        output.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty { handle.readabilityHandler = nil; return }
            if !collector.append(chunk), process.isRunning { process.terminate() }
        }
        do { try process.run() } catch {
            output.fileHandleForReading.readabilityHandler = nil
            return .failure(.launchFailed(error.localizedDescription))
        }
        try? input.fileHandleForWriting.write(contentsOf: request)
        try? input.fileHandleForWriting.close()
        unlockSpawn()

        var timedOut = false
        if finished.wait(timeout: .now() + launch.timeout) == .timedOut {
            timedOut = true
            process.terminate()
            if finished.wait(timeout: .now() + 0.1) == .timedOut { kill(process.processIdentifier, SIGKILL); _ = finished.wait(timeout: .now() + 0.05) }
        }
        Thread.sleep(forTimeInterval: 0.005)
        output.fileHandleForReading.readabilityHandler = nil
        if !timedOut, let rest = try? output.fileHandleForReading.readToEnd(), !rest.isEmpty { _ = collector.append(rest) }
        try? output.fileHandleForReading.close()

        let (data, overflowed) = collector.collected
        if overflowed { return .failure(.outputTooLarge) }
        if timedOut { return .failure(.timedOut) }
        if process.terminationReason == .uncaughtSignal { return .failure(.crashed(signal: process.terminationStatus)) }
        if process.terminationStatus != 0 { return .failure(.exited(status: process.terminationStatus)) }
        do {
            let response = try JSONDecoder().decode(PluginResponse.self, from: data)
            if (response.effects?.count ?? 0) > PluginResponse.maximumEffects { return .failure(.invalidOutput("more than \(PluginResponse.maximumEffects) effects")) }
            return .success(response)
        } catch {
            return .failure(.invalidOutput("not a JSON response"))
        }
    }
}
