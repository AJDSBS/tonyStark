import Foundation

/// Where the hand model runs.
public enum TrackerDelegate: String, Equatable {
    case cpu, gpu
}

/// What the app asks for. `automatic` tries the GPU and falls back to the CPU.
public enum DelegatePreference: String, Equatable {
    case automatic, cpu, gpu

    /// `TONYSTARK_TRACKER_DELEGATE` (auto, cpu or gpu) overrides the default, for diagnosing a machine.
    public static func fromEnvironment(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> DelegatePreference {
        switch environment["TONYSTARK_TRACKER_DELEGATE"]?.lowercased() {
        case "cpu": return .cpu
        case "gpu": return .gpu
        default: return .automatic
        }
    }
}

public struct DelegateOutcome: Equatable {
    public let active: TrackerDelegate
    /// Why the GPU was not used, when it was asked for and the tracker is on the CPU.
    public let fallbackReason: String?

    public var summary: String {
        fallbackReason.map { "\(active.rawValue.uppercased()) (GPU unavailable: \($0))" } ?? active.rawValue.uppercased()
    }
}

public enum DelegateSelection {
    /// Builds a tracker for the preferred delegate. `make` must throw if the delegate cannot
    /// create a working tracker, including failing a first detection.
    public static func create<T>(_ preference: DelegatePreference, make: (TrackerDelegate) throws -> T) throws -> (tracker: T, outcome: DelegateOutcome) {
        switch preference {
        case .cpu:
            return (try make(.cpu), DelegateOutcome(active: .cpu, fallbackReason: nil))
        case .gpu:
            return (try make(.gpu), DelegateOutcome(active: .gpu, fallbackReason: nil))
        case .automatic:
            do {
                return (try make(.gpu), DelegateOutcome(active: .gpu, fallbackReason: nil))
            } catch {
                let reason = (error as NSError).localizedDescription
                return (try make(.cpu), DelegateOutcome(active: .cpu, fallbackReason: reason))
            }
        }
    }
}
