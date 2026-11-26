import Darwin
import Foundation
import IOKit.ps
import Hologram

/// The Mac's vital signs for the hologram's panels: CPU load and memory from Mach, the battery from IOKit, network rate from the
/// interface counters, and the thermal state from `ProcessInfo`.
public final class MacSystemMetrics: SystemMetricsProvider {
    private var lastTicks: (busy: UInt64, total: UInt64)?
    private var lastBytes: (down: UInt32, up: UInt32, time: Double)?

    public init() {}

    public func read() -> SystemMetricsSample {
        let battery = self.battery()
        let network = self.network()
        let thermal: ThermalLevel
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: thermal = .nominal
        case .fair: thermal = .fair
        case .serious: thermal = .serious
        case .critical: thermal = .critical
        @unknown default: thermal = .nominal
        }
        return SystemMetricsSample(cpu: cpu(), memory: memory(), battery: battery?.level, isCharging: battery?.charging ?? false,
                                   networkDown: network.down, networkUp: network.up, thermal: thermal)
    }

    private func cpu() -> Double {
        var processors: natural_t = 0
        var info: processor_info_array_t?
        var count: mach_msg_type_number_t = 0
        guard host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &processors, &info, &count) == KERN_SUCCESS, let info else { return 0 }
        defer { vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), vm_size_t(count) * vm_size_t(MemoryLayout<integer_t>.stride)) }
        var busy: UInt64 = 0, total: UInt64 = 0
        for processor in 0..<Int(processors) {
            let base = Int(CPU_STATE_MAX) * processor
            let user = UInt64(info[base + Int(CPU_STATE_USER)]), system = UInt64(info[base + Int(CPU_STATE_SYSTEM)])
            let nice = UInt64(info[base + Int(CPU_STATE_NICE)]), idle = UInt64(info[base + Int(CPU_STATE_IDLE)])
            busy += user + system + nice; total += user + system + nice + idle
        }
        defer { lastTicks = (busy, total) }
        guard let last = lastTicks, total > last.total else { return 0 }
        return Double(busy - last.busy) / Double(total - last.total)
    }

    private func memory() -> Double {
        var statistics = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.stride / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &statistics) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count) }
        }
        guard result == KERN_SUCCESS else { return 0 }
        let pages = UInt64(statistics.active_count) + UInt64(statistics.wire_count) + UInt64(statistics.compressor_page_count)
        return min(1, Double(pages) * Double(getpagesize()) / Double(ProcessInfo.processInfo.physicalMemory))
    }

    private func battery() -> (level: Double, charging: Bool)? {
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(), let list = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for source in list {
            guard let description = IOPSGetPowerSourceDescription(snapshot, source)?.takeUnretainedValue() as? [String: Any],
                  let current = description[kIOPSCurrentCapacityKey] as? Int, let maximum = description[kIOPSMaxCapacityKey] as? Int, maximum > 0 else { continue }
            return (Double(current) / Double(maximum), (description[kIOPSIsChargingKey] as? Bool) ?? false)
        }
        return nil
    }

    private func network() -> (down: Double, up: Double) {
        var pointer: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&pointer) == 0, let first = pointer else { return (0, 0) }
        defer { freeifaddrs(pointer) }
        var down: UInt32 = 0, up: UInt32 = 0
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let entry = cursor {
            let interface = entry.pointee
            if let address = interface.ifa_addr, address.pointee.sa_family == UInt8(AF_LINK), let data = interface.ifa_data, interface.ifa_flags & UInt32(IFF_LOOPBACK) == 0 {
                let counters = data.assumingMemoryBound(to: if_data.self).pointee
                down = down &+ counters.ifi_ibytes; up = up &+ counters.ifi_obytes
            }
            cursor = interface.ifa_next
        }
        let now = ProcessInfo.processInfo.systemUptime
        defer { lastBytes = (down, up, now) }
        guard let last = lastBytes, now > last.time else { return (0, 0) }
        return (Double(down &- last.down) / (now - last.time), Double(up &- last.up) / (now - last.time))
    }
}
