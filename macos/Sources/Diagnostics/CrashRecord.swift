import Foundation

/// What a crash left behind, reduced to values that cannot carry personal content.
/// Frames are offsets into the app's own executable, which is what a symbol file needs.
/// Addresses elsewhere are dropped: they change every launch and say nothing useful.
public struct CrashSummary: Codable, Equatable {
    public enum Kind: String, Codable { case signal, exception, metrickit }

    public struct Frame: Codable, Equatable {
        /// "main" for the app's executable, "other" for anything else.
        public var module: String
        public var offset: UInt64?
    }

    public var kind: Kind
    public var occurredAt: Date
    public var signal: String?
    public var exceptionName: String?
    public var exceptionType: Int?
    public var exceptionCode: Int?
    public var appVersion: String?
    public var appBuild: String?
    public var revision: String?
    public var frames: [Frame]
}

/// Reads the small text file the crash handler writes. The handler runs when the process is already
/// damaged, so the file is plain key=value lines it can produce with write(2) alone. This reader is
/// strict: it knows an allow-list of keys, checks every value, and ignores everything else.
public enum CrashRecordParser {
    public static let header = "TSCRASH 1"
    public static let maximumBytes = 64 * 1024
    public static let maximumFrames = 64

    /// Signal numbers as macOS assigns them, since every record comes from a Mac.
    static let signalNames: [Int: String] = [4: "SIGILL", 5: "SIGTRAP", 6: "SIGABRT", 8: "SIGFPE", 10: "SIGBUS", 11: "SIGSEGV"]

    public static func parse(_ data: Data) -> CrashSummary? {
        guard data.count <= maximumBytes, let text = String(data: data, encoding: .utf8) else { return nil }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: true)
        guard lines.first.map(String.init) == header else { return nil }

        var values: [String: String] = [:]
        var frames: [UInt64] = []
        for line in lines.dropFirst() {
            guard let equals = line.firstIndex(of: "=") else { continue }
            let key = String(line[..<equals]), value = String(line[line.index(after: equals)...])
            if key == "frame" {
                if frames.count < maximumFrames, let address = hex(value) { frames.append(address) }
            } else {
                values[key] = value
            }
        }

        guard let kind = values["kind"].flatMap(CrashSummary.Kind.init(rawValue:)),
              let time = values["time"].flatMap(integer), (1_500_000_000...4_000_000_000).contains(time) else { return nil }
        let base = values["base"].flatMap(hex), end = values["end"].flatMap(hex)
        let mapped: [CrashSummary.Frame] = frames.map { address in
            if let base, let end, address >= base, address < end { return .init(module: "main", offset: address - base) }
            return .init(module: "other", offset: nil)
        }
        return CrashSummary(
            kind: kind, occurredAt: Date(timeIntervalSince1970: Double(time)),
            signal: values["signal"].flatMap(integer).flatMap { signalNames[$0] },
            exceptionName: Redactor.identifier(values["exception"]),
            exceptionType: values["exceptionType"].flatMap(integer).flatMap(small),
            exceptionCode: values["exceptionCode"].flatMap(integer).flatMap(small),
            appVersion: Redactor.version(values["version"]), appBuild: Redactor.version(values["build"]),
            revision: Redactor.revision(values["revision"]), frames: mapped)
    }

    private static func integer(_ text: String) -> Int? {
        guard text.utf8.count <= 12, text.utf8.allSatisfy({ ($0 >= 0x30 && $0 <= 0x39) || $0 == 0x2D }) else { return nil }
        return Int(text)
    }

    private static func small(_ value: Int) -> Int? { abs(value) <= 1_000_000 ? value : nil }

    private static func hex(_ text: String) -> UInt64? {
        guard text.hasPrefix("0x"), (3...18).contains(text.utf8.count) else { return nil }
        return UInt64(text.dropFirst(2), radix: 16)
    }
}

/// The folder where crash records wait for the user to look at them.
public struct CrashReportStore {
    public static let pendingName = "crash-pending.tscrash"
    public static let maximumReports = 10

    public let directory: URL

    public init(directory: URL) { self.directory = directory }

    public static var defaultDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("TonyStark/Crashes", isDirectory: true)
    }

    public var pendingFile: URL { directory.appendingPathComponent(Self.pendingName) }

    /// The handler writes a fixed file name. Called at the next launch, this gives it a name from its own
    /// timestamp and keeps only the newest few, so the folder cannot grow without bound.
    public func adoptPending() {
        let fileManager = FileManager.default
        if let data = try? Data(contentsOf: pendingFile), let summary = CrashRecordParser.parse(data) {
            let name = "crash-\(Int(summary.occurredAt.timeIntervalSince1970)).tscrash"
            try? fileManager.moveItem(at: pendingFile, to: directory.appendingPathComponent(name))
        }
        try? fileManager.removeItem(at: pendingFile)
        let files = recordFiles()
        for stale in files.dropFirst(Self.maximumReports) { try? fileManager.removeItem(at: stale) }
    }

    /// Newest first.
    public func reports() -> [CrashSummary] {
        recordFiles().compactMap { url in
            guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= CrashRecordParser.maximumBytes,
                  let data = try? Data(contentsOf: url) else { return nil }
            return CrashRecordParser.parse(data)
        }
    }

    public func deleteAll() {
        for url in recordFiles() { try? FileManager.default.removeItem(at: url) }
        try? FileManager.default.removeItem(at: pendingFile)
    }

    private func recordFiles() -> [URL] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return urls.filter { $0.lastPathComponent.hasPrefix("crash-") && $0.pathExtension == "tscrash" && $0.lastPathComponent != Self.pendingName }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
    }
}
