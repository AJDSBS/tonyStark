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

/// A file that records whether the GPU delegate has been tried. A GPU runtime that fails by aborting the
/// process cannot be caught and the next launch would abort the same way, so the attempt is written down
/// first. If the next launch finds it unfinished, or finished badly, the app stays on the CPU.
public struct GPUProbeMarker {
    public enum State: String { case attempting, ok, failed }
    public let url: URL
    public init(url: URL) { self.url = url }

    public var state: State? {
        (try? String(contentsOf: url, encoding: .utf8)).flatMap { State(rawValue: $0.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }

    public func record(_ state: State) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? state.rawValue.write(to: url, atomically: true, encoding: .utf8)
    }

    /// Why the GPU should not be tried this launch, or nil when it may be.
    public var blockReason: String? {
        switch state {
        case .attempting: return "the GPU delegate did not finish starting on an earlier launch"
        case .failed: return "the GPU delegate failed on an earlier launch"
        case .ok, nil: return nil
        }
    }
}

public enum DelegateSelection {
    /// Builds a tracker for the preferred delegate. `make` must throw if the delegate cannot
    /// create a working tracker, including failing a first detection. With `.automatic` and a
    /// `marker`, the GPU is skipped when an earlier attempt did not end well, and the result of this
    /// attempt is written to the marker. `.gpu` ignores the marker, to retry on purpose.
    public static func create<T>(_ preference: DelegatePreference, marker: GPUProbeMarker? = nil,
                                 make: (TrackerDelegate) throws -> T) throws -> (tracker: T, outcome: DelegateOutcome) {
        switch preference {
        case .cpu:
            return (try make(.cpu), DelegateOutcome(active: .cpu, fallbackReason: nil))
        case .gpu:
            return (try make(.gpu), DelegateOutcome(active: .gpu, fallbackReason: nil))
        case .automatic:
            if let reason = marker?.blockReason {
                return (try make(.cpu), DelegateOutcome(active: .cpu, fallbackReason: reason))
            }
            marker?.record(.attempting)
            do {
                let tracker = try make(.gpu)
                marker?.record(.ok)
                return (tracker, DelegateOutcome(active: .gpu, fallbackReason: nil))
            } catch {
                marker?.record(.failed)
                let reason = (error as NSError).localizedDescription
                return (try make(.cpu), DelegateOutcome(active: .cpu, fallbackReason: reason))
            }
        }
    }
}
