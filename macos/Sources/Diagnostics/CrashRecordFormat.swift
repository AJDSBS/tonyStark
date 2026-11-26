import Foundation

/// Writes the crash record text that CrashRecordParser reads. The signal handler cannot run this code,
/// because it must not allocate, so the app builds the fixed part of the record here at launch and the
/// handler appends only the signal number, the time and the frame addresses.
public enum CrashRecordFormat {
    /// The lines that are known at launch. Every value is checked first, so a record can never be
    /// made to carry a line break or anything else the parser would not accept.
    public static func preamble(kind: CrashSummary.Kind, base: UInt64?, end: UInt64?,
                                version: String?, build: String?, revision: String?) -> String {
        var lines = [CrashRecordParser.header, "kind=\(kind.rawValue)"]
        if let base { lines.append("base=0x" + String(base, radix: 16)) }
        if let end { lines.append("end=0x" + String(end, radix: 16)) }
        if let version = Redactor.version(version) { lines.append("version=" + version) }
        if let build = Redactor.version(build) { lines.append("build=" + build) }
        if let revision = Redactor.revision(revision) { lines.append("revision=" + revision) }
        return lines.joined(separator: "\n") + "\n"
    }

    /// A complete record, for crashes that happen in a state where allocating is fine
    /// (an uncaught exception, a MetricKit report).
    public static func record(kind: CrashSummary.Kind, time: Date, signal: Int? = nil, exception: String? = nil,
                              exceptionType: Int? = nil, exceptionCode: Int? = nil, frames: [UInt64] = [],
                              base: UInt64? = nil, end: UInt64? = nil,
                              version: String? = nil, build: String? = nil, revision: String? = nil) -> String {
        var text = preamble(kind: kind, base: base, end: end, version: version, build: build, revision: revision)
        text += "time=\(Int(time.timeIntervalSince1970))\n"
        if let signal { text += "signal=\(signal)\n" }
        if let name = Redactor.identifier(exception) { text += "exception=\(name)\n" }
        if let exceptionType { text += "exceptionType=\(exceptionType)\n" }
        if let exceptionCode { text += "exceptionCode=\(exceptionCode)\n" }
        for address in frames.prefix(CrashRecordParser.maximumFrames) { text += "frame=0x" + String(address, radix: 16) + "\n" }
        return text
    }
}
