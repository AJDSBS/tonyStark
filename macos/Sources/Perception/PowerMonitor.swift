#if canImport(AVFoundation)
import Foundation

/// Watches the Mac's thermal state and Low Power Mode and reports changes on the main queue.
public final class PowerMonitor {
    public var onChange: (() -> Void)?
    private var observers: [NSObjectProtocol] = []

    public init() {
        let center = NotificationCenter.default
        for name in [ProcessInfo.thermalStateDidChangeNotification, Notification.Name.NSProcessInfoPowerStateDidChange] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.onChange?() })
        }
    }

    deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    public var thermal: ThermalLevel {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: return .nominal
        case .fair: return .fair
        case .serious: return .serious
        case .critical: return .critical
        @unknown default: return .serious
        }
    }

    public var lowPowerMode: Bool { ProcessInfo.processInfo.isLowPowerModeEnabled }
}
#endif
