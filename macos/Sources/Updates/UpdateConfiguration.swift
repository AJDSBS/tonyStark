import Foundation

/// Whether this build can check for updates at all.
public enum UpdateAvailability: Equatable {
    case ready(feed: URL)
    case unavailable(reason: String)

    public var isReady: Bool {
        if case .ready = self { return true }
        return false
    }
}

/// Reads the two Info.plist values an update check depends on and says whether they are
/// usable. Development builds ship without them, and the build script refuses to ship a
/// release without them, so both sides use the same rule.
public enum UpdateConfiguration {
    /// An Ed25519 public key is 32 bytes. An all-zero key is what a placeholder looks like.
    public static let publicKeyLength = 32

    public static func evaluate(feedURL: String?, publicKey: String?) -> UpdateAvailability {
        guard let feedURL = feedURL?.trimmingCharacters(in: .whitespaces), !feedURL.isEmpty else {
            return .unavailable(reason: "This build has no update feed (SUFeedURL).")
        }
        guard let feed = URL(string: feedURL), feed.scheme?.lowercased() == "https",
              let host = feed.host, !host.isEmpty, feed.user == nil, feed.password == nil else {
            return .unavailable(reason: "The update feed must be an https URL without credentials.")
        }
        guard let publicKey = publicKey?.trimmingCharacters(in: .whitespaces), !publicKey.isEmpty else {
            return .unavailable(reason: "This build has no update signing key (SUPublicEDKey).")
        }
        guard let key = Data(base64Encoded: publicKey), key.count == publicKeyLength, key.contains(where: { $0 != 0 }) else {
            return .unavailable(reason: "The update signing key is not a valid Ed25519 public key.")
        }
        return .ready(feed: feed)
    }

    public static func evaluate(infoDictionary: [String: Any]?) -> UpdateAvailability {
        evaluate(feedURL: infoDictionary?["SUFeedURL"] as? String, publicKey: infoDictionary?["SUPublicEDKey"] as? String)
    }
}

/// What the user has said about automatic checks. Sparkle keeps this in the app's
/// defaults under SUEnableAutomaticChecks, and asks on the second launch while it is unset.
public enum AutomaticCheckChoice: Equatable {
    case unanswered
    case enabled
    case disabled

    public static let key = "SUEnableAutomaticChecks"

    public init(defaults: UserDefaults = .standard) {
        guard defaults.object(forKey: Self.key) != nil else { self = .unanswered; return }
        self = defaults.bool(forKey: Self.key) ? .enabled : .disabled
    }

    public var title: String {
        switch self {
        case .unanswered: return "Ask me on the second launch"
        case .enabled: return "On"
        case .disabled: return "Off"
        }
    }
}

/// The updater as the app sees it, so the app builds and runs without Sparkle.
public protocol AppUpdater: AnyObject {
    var availability: UpdateAvailability { get }
    var channel: UpdateChannel { get set }
    var automaticChecks: AutomaticCheckChoice { get }
    func setAutomaticChecks(_ enabled: Bool)
    func checkForUpdates()
}

/// Used when this build has no usable feed or key. It never touches the network.
public final class UnavailableUpdater: AppUpdater {
    public let availability: UpdateAvailability
    public var channel: UpdateChannel
    private let defaults: UserDefaults

    public init(reason: String, defaults: UserDefaults = .standard) {
        availability = .unavailable(reason: reason)
        self.defaults = defaults
        channel = UpdateChannelStore(defaults: defaults).channel
    }

    public var automaticChecks: AutomaticCheckChoice { AutomaticCheckChoice(defaults: defaults) }
    public func setAutomaticChecks(_ enabled: Bool) {}
    public func checkForUpdates() {}
}
