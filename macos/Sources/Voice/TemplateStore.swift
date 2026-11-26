import Foundation

/// Where the owner's speaker template lives. The macOS implementation keeps it in the
/// Keychain (this device only, never synced); tests use files or memory. Templates never
/// leave the device: no implementation may send them anywhere.
public protocol SpeakerTemplateStore: AnyObject {
    func load() throws -> SpeakerTemplate?
    func save(_ template: SpeakerTemplate) throws
    func delete() throws
}

public enum TemplateCoding {
    public static func encode(_ template: SpeakerTemplate) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(template)
    }

    public static func decode(_ data: Data) throws -> SpeakerTemplate {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(SpeakerTemplate.self, from: data)
    }
}

/// A template in a file readable only by the user, for tests and development.
public final class FileTemplateStore: SpeakerTemplateStore {
    public let url: URL

    public init(url: URL) { self.url = url }

    public func load() throws -> SpeakerTemplate? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try TemplateCoding.decode(Data(contentsOf: url))
    }

    public func save(_ template: SpeakerTemplate) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try TemplateCoding.encode(template).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    public func delete() throws {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        try FileManager.default.removeItem(at: url)
    }
}

public final class MemoryTemplateStore: SpeakerTemplateStore {
    public private(set) var template: SpeakerTemplate?
    public init(_ template: SpeakerTemplate? = nil) { self.template = template }
    public func load() throws -> SpeakerTemplate? { template }
    public func save(_ template: SpeakerTemplate) throws { self.template = template }
    public func delete() throws { template = nil }
}
