import Foundation

/// Which hand-tracking backend was running.
public enum TrackerBackend: String, Codable { case cpu, gpu }

/// A diagnostics report. Every field is a number, a flag, a short name from a fixed list, or a string
/// that passed a strict pattern. There is no field that could hold a camera frame, audio, hand or face
/// landmarks, a transcript, a window title, a file path or a user name, and the builder has no way to
/// accept one.
public struct DiagnosticsReport: Codable, Equatable {
    public struct App: Codable, Equatable {
        public var version: String?
        public var build: String?
        public var revision: String?
    }

    public struct System: Codable, Equatable {
        public var osVersion: String?
        public var architecture: String?
        public var hardwareModel: String?
    }

    public struct Setup: Codable, Equatable {
        public var displays: Int?
        public var cameras: Int?
        public var trackerBackend: TrackerBackend?
        public var updateChannel: String?
    }

    /// The latest rolling window, in milliseconds.
    public struct Timing: Codable, Equatable {
        public var fps: Double
        public var frames: Int
        public var motionToActionP50Ms: Double?
        public var motionToActionP95Ms: Double?
        public var inferenceP50Ms: Double?
        public var inferenceP95Ms: Double?
        public var queueP50Ms: Double?
        public var queueP95Ms: Double?
        public var gestureP50Ms: Double?
        public var gestureP95Ms: Double?
    }

    public var schemaVersion = 1
    public var generatedAt: Date
    public var app: App
    public var system: System
    public var setup: Setup
    public var timing: Timing?
    public var timingHistory: [TimingLogEntry]
    public var crashes: [CrashSummary]
}

/// What the app hands the builder. The strings here are untrusted: the builder checks each one.
public struct DiagnosticsInput {
    public var appVersion: String?
    public var appBuild: String?
    public var appRevision: String?
    public var osVersion: String?
    public var architecture: String?
    public var hardwareModel: String?
    public var displays: Int?
    public var cameras: Int?
    public var trackerBackend: TrackerBackend?
    public var updateChannel: String?
    public var latency: LatencySnapshot?
    public var timingLogText: String?
    public var crashes: [CrashSummary]

    public init(appVersion: String? = nil, appBuild: String? = nil, appRevision: String? = nil, osVersion: String? = nil,
                architecture: String? = nil, hardwareModel: String? = nil, displays: Int? = nil, cameras: Int? = nil,
                trackerBackend: TrackerBackend? = nil, updateChannel: String? = nil, latency: LatencySnapshot? = nil,
                timingLogText: String? = nil, crashes: [CrashSummary] = []) {
        self.appVersion = appVersion; self.appBuild = appBuild; self.appRevision = appRevision
        self.osVersion = osVersion; self.architecture = architecture; self.hardwareModel = hardwareModel
        self.displays = displays; self.cameras = cameras; self.trackerBackend = trackerBackend
        self.updateChannel = updateChannel; self.latency = latency; self.timingLogText = timingLogText; self.crashes = crashes
    }
}

public enum DiagnosticsReportBuilder {
    public static let maximumCrashes = 10

    public static func build(_ input: DiagnosticsInput, at now: Date = Date()) -> DiagnosticsReport {
        func count(_ value: Int?) -> Int? { value.map { min(max($0, 0), 64) } }
        var timing: DiagnosticsReport.Timing?
        if let latency = input.latency, latency.frames > 0 {
            func ms(_ p: Percentiles?) -> (Double?, Double?) { (p.map { $0.p50 * 1000 }, p.map { $0.p95 * 1000 }) }
            let action = ms(latency.motionToAction), inference = ms(latency.inference)
            let queue = ms(latency.queueing), gesture = ms(latency.gesture)
            timing = .init(fps: latency.fps, frames: latency.frames,
                           motionToActionP50Ms: action.0, motionToActionP95Ms: action.1,
                           inferenceP50Ms: inference.0, inferenceP95Ms: inference.1,
                           queueP50Ms: queue.0, queueP95Ms: queue.1, gestureP50Ms: gesture.0, gestureP95Ms: gesture.1)
        }
        return DiagnosticsReport(
            generatedAt: now,
            app: .init(version: Redactor.version(input.appVersion), build: Redactor.version(input.appBuild),
                       revision: Redactor.revision(input.appRevision)),
            system: .init(osVersion: Redactor.version(input.osVersion), architecture: Redactor.architecture(input.architecture),
                          hardwareModel: Redactor.hardwareModel(input.hardwareModel)),
            setup: .init(displays: count(input.displays), cameras: count(input.cameras), trackerBackend: input.trackerBackend,
                         updateChannel: input.updateChannel.flatMap { ["stable", "beta"].contains($0) ? $0 : nil }),
            timing: timing,
            timingHistory: input.timingLogText.map { TimingLogParser.parse($0) } ?? [],
            crashes: Array(input.crashes.prefix(maximumCrashes)))
    }

    /// The exact bytes the user can read, save, or send. One function produces both the preview and
    /// the upload body, so what they see is what leaves.
    public static func render(_ report: DiagnosticsReport, scrubbing sensitive: [String] = Redactor.machineSpecificLiterals) -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = (try? encoder.encode(report)) ?? Data("{}".utf8)
        let text = String(decoding: data, as: UTF8.self)
        return Data(Redactor.scrub(text, removing: sensitive).utf8)
    }
}
