import Diagnostics
import Foundation

/// Sends a report to the endpoint the user chose. Ephemeral session: no cookies, no cache, no credentials.
final class URLSessionReportSender: ReportSender {
    private let session = URLSession(configuration: {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.waitsForConnectivity = false
        return configuration
    }())

    private struct BadStatus: Error {}

    func send(_ body: Data, to url: URL, completion: @escaping (Result<Void, Error>) -> Void) {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        session.dataTask(with: request) { _, response, error in
            if let error { return completion(.failure(error)) }
            guard let status = (response as? HTTPURLResponse)?.statusCode, (200..<300).contains(status) else {
                return completion(.failure(BadStatus()))
            }
            completion(.success(()))
        }.resume()
    }
}
