import Diagnostics
import Foundation
#if canImport(MetricKit)
import MetricKit

/// Turns the crash reports macOS delivers through MetricKit into the same local records, keeping only
/// the signal, exception type and code. MetricKit's call stacks are not kept.
final class MetricKitCollector: NSObject, MXMetricManagerSubscriber {
    private let store: CrashReportStore

    init(store: CrashReportStore) { self.store = store }

    func start() { MXMetricManager.shared.add(self) }

    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        let info = Bundle.main.infoDictionary
        for payload in payloads {
            for crash in payload.crashDiagnostics ?? [] {
                let text = CrashRecordFormat.record(
                    kind: .metrickit, time: payload.timeStampEnd, signal: crash.signal?.intValue,
                    exceptionType: crash.exceptionType?.intValue, exceptionCode: crash.exceptionCode?.intValue,
                    version: crash.applicationVersion, build: info?["CFBundleVersion"] as? String)
                let name = "crash-\(Int(payload.timeStampEnd.timeIntervalSince1970))-metrickit.tscrash"
                try? FileManager.default.createDirectory(at: store.directory, withIntermediateDirectories: true)
                try? text.write(to: store.directory.appendingPathComponent(name), atomically: true, encoding: .utf8)
            }
        }
    }
}
#else
final class MetricKitCollector {
    init(store: CrashReportStore) {}
    func start() {}
}
#endif
