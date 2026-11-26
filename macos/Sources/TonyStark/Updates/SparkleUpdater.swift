import AppKit
import Sparkle
import Updates

/// The updater backed by Sparkle. Only this file imports it, so everything else sees AppUpdater.
final class SparkleUpdater: NSObject, AppUpdater, SPUUpdaterDelegate {
    let availability: UpdateAvailability
    private let defaults: UserDefaults
    private var controller: SPUStandardUpdaterController!

    var channel: UpdateChannel {
        didSet { UpdateChannelStore(defaults: defaults).channel = channel }
    }

    init(feed: URL, defaults: UserDefaults = .standard) {
        availability = .ready(feed: feed)
        self.defaults = defaults
        channel = UpdateChannelStore(defaults: defaults).channel
        super.init()
        controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: self, userDriverDelegate: nil)
    }

    var automaticChecks: AutomaticCheckChoice { AutomaticCheckChoice(defaults: defaults) }

    func setAutomaticChecks(_ enabled: Bool) {
        controller.updater.automaticallyChecksForUpdates = enabled
    }

    func checkForUpdates() {
        controller.checkForUpdates(nil)
    }

    func allowedChannels(for updater: SPUUpdater) -> Set<String> {
        channel.allowedSparkleChannels
    }
}

enum UpdaterFactory {
    /// Sparkle when the build carries a valid feed and signing key; otherwise an updater that does nothing
    /// and says why. A raw `swift run` binary has neither, so it never contacts anything.
    static func make() -> AppUpdater {
        switch UpdateConfiguration.evaluate(infoDictionary: Bundle.main.infoDictionary) {
        case .ready(let feed): return SparkleUpdater(feed: feed)
        case .unavailable(let reason): return UnavailableUpdater(reason: reason)
        }
    }
}
