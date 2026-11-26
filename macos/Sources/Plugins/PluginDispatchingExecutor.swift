import Foundation
import Intent

/// Wraps the real `CommandExecutor`. `Command.plugin` goes to the plugin queue and returns at once; every other command goes
/// straight through on the caller's thread, so a hung or crashing plugin cannot delay the command stream. A plugin runs one
/// command at a time: asking again while it is still busy is ignored.
public final class PluginDispatchingExecutor: CommandExecutor {
    public let base: CommandExecutor
    public let host: PluginHost
    /// Called on the plugin queue when a command finishes, whatever happened.
    public var onReport: ((PluginReport) -> Void)?
    public var maximumConcurrentPlugins = 4

    private let lock = NSLock()
    private var inFlight = 0

    public init(wrapping base: CommandExecutor, host: PluginHost) { self.base = base; self.host = host }

    public func perform(_ command: Command) -> CommandOutcome {
        guard case .plugin(let id, let argument) = command else { return base.perform(command) }
        guard let registered = host.registry.command(id) else { return .failed(PluginFailure.unknownCommand.message) }
        let missing = host.registry.missingPermissions(for: id)
        guard missing.isEmpty else { return .failed(PluginFailure.needsPermission(missing).message) }
        guard host.begin(registered.pluginID) else { return .ignored }
        lock.lock()
        let full = inFlight >= maximumConcurrentPlugins
        if !full { inFlight += 1 }
        lock.unlock()
        guard !full else { host.end(registered.pluginID); return .ignored }
        let thread = Thread { [self] in
            let report = host.execute(id, argument: argument)
            host.end(registered.pluginID)
            lock.lock(); inFlight -= 1; lock.unlock()
            onReport?(report)
        }
        thread.name = "tech.studyd.tonystark.plugin"
        thread.qualityOfService = .utility
        thread.start()
        return .done
    }

    public func prepareBrowserClose(at time: Double) -> BrowserCloseCandidate? { base.prepareBrowserClose(at: time) }
    public func forgetPreparedBrowserClose() { base.forgetPreparedBrowserClose() }
    public func cancelBrowserClose() { base.cancelBrowserClose() }
    public var browserCloseReport: ((String) -> Void)? {
        get { base.browserCloseReport }
        set { base.browserCloseReport = newValue }
    }
    public func windowPreview(at point: CGPoint) -> WindowPreview? { base.windowPreview(at: point) }
}
