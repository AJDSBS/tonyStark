import Foundation
import Intent

/// Carries out the effects a plugin asked for. `HologramUI`'s app wiring implements it with the status line, the pasteboard
/// and `NSWorkspace`; tests record.
public protocol PluginEffectHandler: AnyObject {
    /// Performs the effect and returns whether it did.
    func perform(_ effect: PluginEffect, from pluginID: String) -> Bool
}

/// What happened to one plugin command.
public struct PluginReport: Equatable, Sendable {
    public var commandID: String
    public var failure: PluginFailure?
    public var message: String?
    public var applied: [PluginEffect]
    public var denied: [PluginEffect]
    public var seconds: Double

    public var summary: String {
        if let failure { return failure.message }
        return message ?? "Plugin command finished."
    }
}

/// Runs plugin commands: checks permissions, runs the plugin with a timeout, and applies only the effects the plugin declared
/// and the user allowed. An in-process plugin that hangs is marked busy until it returns, so it cannot stack up threads.
public final class PluginHost: @unchecked Sendable {
    public let registry: PluginRegistry
    public weak var effects: PluginEffectHandler?
    public var inProcessTimeout = 2.0

    private let lock = NSLock()
    private var running = Set<String>()

    public init(registry: PluginRegistry, effects: PluginEffectHandler? = nil) { self.registry = registry; self.effects = effects }

    /// Reserves the plugin's single running slot; false while it is still running.
    func begin(_ pluginID: String) -> Bool { lock.lock(); defer { lock.unlock() }; return running.insert(pluginID).inserted }

    func end(_ pluginID: String) { lock.lock(); running.remove(pluginID); lock.unlock() }

    public func isRunning(_ pluginID: String) -> Bool { lock.lock(); defer { lock.unlock() }; return running.contains(pluginID) }

    /// Runs a command to completion on the calling thread. The caller holds the plugin's slot.
    public func execute(_ id: String, argument: String?) -> PluginReport {
        let started = DispatchTime.now().uptimeNanoseconds
        func report(failure: PluginFailure? = nil, response: PluginResponse? = nil, applied: [PluginEffect] = [], denied: [PluginEffect] = []) -> PluginReport {
            PluginReport(commandID: id, failure: failure, message: response?.message.map { String($0.prefix(200)) }, applied: applied, denied: denied,
                         seconds: Double(DispatchTime.now().uptimeNanoseconds - started) / 1e9)
        }
        guard let command = registry.command(id) else { return report(failure: .unknownCommand) }
        let missing = registry.missingPermissions(for: id)
        guard missing.isEmpty else { return report(failure: .needsPermission(missing)) }
        let invocation = PluginInvocation(plugin: command.pluginID, command: command.spec.id, argument: argument.map { String($0.prefix(1000)) })

        let result: Result<PluginResponse, PluginFailure>
        if let plugin = command.inProcess {
            result = runInProcess(plugin, invocation)
        } else if let launch = command.manifest.run, let directory = command.directory {
            result = PluginProcess.run(launch, in: directory, invocation: invocation)
        } else {
            result = .failure(.launchFailed("nothing to run"))
        }
        switch result {
        case .failure(let failure): return report(failure: failure)
        case .success(let response):
            guard response.ok else { return report(failure: .threw(response.message ?? "the plugin reported an error"), response: response) }
            let allowed = command.permissions.intersection(registry.grants.permissions(for: command.pluginID))
            var applied: [PluginEffect] = [], denied: [PluginEffect] = []
            for effect in response.effects ?? [] {
                if let needed = effect.permission, allowed.contains(needed), effect.isWellFormed, effects?.perform(effect, from: command.pluginID) == true {
                    applied.append(effect)
                } else {
                    denied.append(effect)
                }
            }
            return report(response: response, applied: applied, denied: denied)
        }
    }

    private func runInProcess(_ plugin: any StarkPlugin, _ invocation: PluginInvocation) -> Result<PluginResponse, PluginFailure> {
        let box = ResultBox()
        let done = DispatchSemaphore(value: 0)
        let thread = Thread {
            do { box.set(.success(try plugin.run(invocation))) } catch { box.set(.failure(.threw(String(describing: error).prefix(200).description))) }
            done.signal()
        }
        thread.start()
        guard done.wait(timeout: .now() + inProcessTimeout) == .success else { return .failure(.timedOut) }
        return box.value ?? .failure(.threw("no result"))
    }

    private final class ResultBox: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: Result<PluginResponse, PluginFailure>?
        func set(_ value: Result<PluginResponse, PluginFailure>) { lock.lock(); stored = value; lock.unlock() }
        var value: Result<PluginResponse, PluginFailure>? { lock.lock(); defer { lock.unlock() }; return stored }
    }
}
