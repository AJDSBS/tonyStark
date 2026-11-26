import Foundation

/// Where the reporting choice is kept. UserDefaults in the app, memory in tests.
public protocol ConsentStorage: AnyObject {
    func load() -> Data?
    func save(_ data: Data?)
}

public final class UserDefaultsConsentStorage: ConsentStorage {
    private let defaults: UserDefaults
    private let key: String

    public init(defaults: UserDefaults = .standard, key: String = "diagnosticsReporting") {
        self.defaults = defaults
        self.key = key
    }

    public func load() -> Data? { defaults.data(forKey: key) }
    public func save(_ data: Data?) { defaults.set(data, forKey: key) }
}

public final class MemoryConsentStorage: ConsentStorage {
    private var data: Data?
    public init() {}
    public func load() -> Data? { data }
    public func save(_ data: Data?) { self.data = data }
}

public enum ReportingError: Error, Equatable {
    case invalidEndpoint(String)
    case noEndpoint
}

/// Whether the user has allowed diagnostics to be sent, and where. Nothing is sent by default and
/// there is no built-in endpoint. Consent belongs to one endpoint: pointing the app somewhere else
/// cancels it until the user agrees again.
public final class ReportingPreferences {
    struct State: Codable, Equatable {
        var endpoint: String?
        var consentedEndpoint: String?
        var consentedAt: Date?
        var revokedAt: Date?
    }

    private let storage: ConsentStorage
    private var state: State

    public init(storage: ConsentStorage) {
        self.storage = storage
        state = storage.load().flatMap { try? JSONDecoder.iso.decode(State.self, from: $0) } ?? State()
    }

    public var endpoint: URL? { state.endpoint.flatMap { Self.validate($0) } }
    public var consentedAt: Date? { uploadAllowed ? state.consentedAt : nil }
    public var revokedAt: Date? { state.revokedAt }

    public var uploadAllowed: Bool {
        guard let endpoint, state.consentedAt != nil else { return false }
        return state.consentedEndpoint == endpoint.absoluteString
    }

    /// An https URL with a host and no embedded credentials.
    public static func validate(_ text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count <= 2048, let url = URL(string: trimmed), url.scheme?.lowercased() == "https",
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil else { return nil }
        return url
    }

    public func setEndpoint(_ text: String?) throws {
        guard let text, !text.isEmpty else {
            state.endpoint = nil
            return persist()
        }
        guard let url = Self.validate(text) else { throw ReportingError.invalidEndpoint("The address must be an https URL without a user name or password.") }
        state.endpoint = url.absoluteString
        persist()
    }

    public func grantConsent(at date: Date = Date()) throws {
        guard let endpoint else { throw ReportingError.noEndpoint }
        state.consentedEndpoint = endpoint.absoluteString
        state.consentedAt = date
        state.revokedAt = nil
        persist()
    }

    public func revoke(at date: Date = Date()) {
        state.consentedEndpoint = nil
        state.consentedAt = nil
        state.revokedAt = date
        persist()
    }

    private func persist() { storage.save(try? JSONEncoder.iso.encode(state)) }
}

private extension JSONEncoder {
    static var iso: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }
}

private extension JSONDecoder {
    static var iso: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}

/// Sends bytes to a URL. The app supplies a URLSession implementation; tests supply a recorder.
public protocol ReportSender: AnyObject {
    func send(_ body: Data, to url: URL, completion: @escaping (Result<Void, Error>) -> Void)
}

public enum UploadOutcome: Equatable {
    case sent
    case notPermitted
    case failed(String)
}

/// The one place a report can leave the Mac. It sends only when the user has consented to the
/// current endpoint, and it sends the exact bytes the preview shows.
public enum DiagnosticsUploader {
    public static func upload(_ body: Data, preferences: ReportingPreferences, sender: ReportSender,
                              completion: @escaping (UploadOutcome) -> Void) {
        guard preferences.uploadAllowed, let endpoint = preferences.endpoint else { return completion(.notPermitted) }
        sender.send(body, to: endpoint) { result in
            switch result {
            case .success: completion(.sent)
            case .failure(let error): completion(.failed(String(describing: type(of: error))))
            }
        }
    }
}
