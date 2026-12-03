import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// The only way text gets into a diagnostics report. Every string field has a pattern it must
/// match in full; anything else becomes nil, so a new kind of input is rejected until someone
/// decides it is safe. The patterns are ASCII only: no spaces, no slashes, no line breaks and no
/// look-alike letters, which is what keeps paths, window titles, transcripts and names out.
public enum Redactor {
    public static let placeholder = "<redacted>"

    private static func scalars(_ text: String?, maxLength: Int) -> [UInt8]? {
        guard let text, !text.isEmpty, text.utf8.count <= maxLength else { return nil }
        let bytes = Array(text.utf8)
        return bytes.allSatisfy { $0 < 0x80 } ? bytes : nil
    }

    private static func isLetter(_ b: UInt8) -> Bool { (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A) }
    private static func isDigit(_ b: UInt8) -> Bool { b >= 0x30 && b <= 0x39 }

    /// Letters, digits, dot, underscore and hyphen, starting with a letter: a class or exception name,
    /// a bundle identifier. It cannot hold a path, a space or a sentence.
    public static func identifier(_ text: String?, maxLength: Int = 96) -> String? {
        guard let bytes = scalars(text, maxLength: maxLength), isLetter(bytes[0]) else { return nil }
        let allowed = bytes.allSatisfy { (b: UInt8) -> Bool in
            if isLetter(b) || isDigit(b) { return true }
            return b == 0x2E || b == 0x5F || b == 0x2D
        }
        return allowed ? text : nil
    }

    /// Dotted numbers such as 14.5 or 0.1.0, up to four parts.
    public static func version(_ text: String?) -> String? {
        guard let bytes = scalars(text, maxLength: 24) else { return nil }
        let parts = bytes.split(separator: 0x2E, omittingEmptySubsequences: false)
        guard (1...4).contains(parts.count), parts.allSatisfy({ !$0.isEmpty && $0.count <= 9 && $0.allSatisfy(isDigit) }) else { return nil }
        return text
    }

    /// A build revision: 7 to 40 lowercase hexadecimal digits.
    public static func revision(_ text: String?) -> String? {
        guard let bytes = scalars(text, maxLength: 40), bytes.count >= 7,
              bytes.allSatisfy({ (b: UInt8) -> Bool in isDigit(b) || (b >= 0x61 && b <= 0x66) }) else { return nil }
        return text
    }

    /// A Mac model identifier such as Mac14,2 or MacBookPro18,3.
    public static func hardwareModel(_ text: String?) -> String? {
        guard let bytes = scalars(text, maxLength: 24), isLetter(bytes[0]) else { return nil }
        let comma = bytes.filter { $0 == 0x2C }.count
        let allowed = bytes.allSatisfy { (b: UInt8) -> Bool in isLetter(b) || isDigit(b) || b == 0x2C }
        return comma == 1 && allowed && isDigit(bytes[bytes.count - 1]) ? text : nil
    }

    public static func architecture(_ text: String?) -> String? {
        guard let text, ["arm64", "x86_64"].contains(text) else { return nil }
        return text
    }

    /// Removes every occurrence of each sensitive literal (the account name, the home folder, the host
    /// name) that is long enough to be meaningful. Fields are already pattern checked, so this is a
    /// second lock on the finished report, not the first.
    public static func scrub(_ text: String, removing sensitive: [String]) -> String {
        var result = text
        for literal in sensitive where literal.count >= 3 {
            result = result.replacingOccurrences(of: literal, with: placeholder, options: .caseInsensitive)
        }
        return result
    }

    /// The kernel host name. `ProcessInfo.hostName` may try to resolve the host and can block for a long
    /// time on a Mac with a broken local network/DNS path; diagnostics must never hang on that lookup.
    public static var hostName: String {
        var bytes = [CChar](repeating: 0, count: 256)
        gethostname(&bytes, bytes.count)
        return String(cString: bytes)
    }

    /// The values worth scrubbing for on this machine.
    public static var machineSpecificLiterals: [String] {
        var values = [NSUserName(), NSFullUserName(), NSHomeDirectory(), hostName]
        values += hostName.split(separator: ".").map(String.init)
        return values.filter { $0.count >= 3 && $0 != "/" }
    }
}
