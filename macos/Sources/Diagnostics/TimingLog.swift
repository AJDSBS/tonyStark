import Foundation
#if canImport(os)
import os
#endif

/// Writes timing summaries to the unified log (subsystem tech.studyd.tonystark,
/// category timing) and, when a file URL is set, appends them to that file.
public final class TimingLog: @unchecked Sendable {
    public static let defaultFileURL: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/TonyStark/timing.log")

    private let lock = NSLock()
    private var file: URL?
    private var lastWrite = 0.0
    private let interval: Double
    #if canImport(os)
    private let logger = Logger(subsystem: "tech.studyd.tonystark", category: "timing")
    #endif

    public init(interval: Double = 5) { self.interval = interval }

    public func setFile(_ url: URL?) {
        lock.lock(); defer { lock.unlock() }
        file = url
        guard let url else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    }

    /// Logs `snapshot` at most once per interval; returns whether it wrote.
    @discardableResult
    public func report(_ snapshot: LatencySnapshot, at now: Double = MonotonicClock.now()) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard snapshot.frames > 0, now - lastWrite >= interval else { return false }
        lastWrite = now
        let line = snapshot.summary
        #if canImport(os)
        logger.info("\(line, privacy: .public)")
        #else
        FileHandle.standardError.write(Data(("[timing] " + line + "\n").utf8))
        #endif
        if let file, let data = ("\(ISO8601DateFormatter().string(from: Date())) \(line)\n").data(using: .utf8) {
            if let handle = try? FileHandle(forWritingTo: file) {
                handle.seekToEndOfFile(); handle.write(data); try? handle.close()
            } else {
                try? data.write(to: file)
            }
        }
        return true
    }
}
