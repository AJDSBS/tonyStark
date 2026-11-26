import Foundation

/// Which releases the updater offers. Stable is the default; beta also accepts
/// releases published to the appcast's beta channel.
public enum UpdateChannel: String, CaseIterable, Codable {
    case stable
    case beta

    /// The non-default Sparkle channels this choice accepts. The default channel,
    /// which every stable release is on, is always accepted.
    public var allowedSparkleChannels: Set<String> {
        self == .beta ? ["beta"] : []
    }

    public var title: String {
        switch self {
        case .stable: return "Stable"
        case .beta: return "Beta"
        }
    }
}

/// Remembers the chosen channel. Anything unreadable falls back to stable, so a
/// damaged preference can never opt a user in to pre-releases.
public struct UpdateChannelStore {
    public static let key = "updateChannel"
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    public var channel: UpdateChannel {
        get { defaults.string(forKey: Self.key).flatMap(UpdateChannel.init(rawValue:)) ?? .stable }
        nonmutating set { defaults.set(newValue.rawValue, forKey: Self.key) }
    }
}
