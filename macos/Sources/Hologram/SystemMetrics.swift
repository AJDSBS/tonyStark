import Foundation

public enum ThermalLevel: Int, Equatable, Sendable { case nominal = 0, fair, serious, critical }

/// One reading of the Mac's vital signs. Fractions run 0...1; a Mac with no battery reports nil for it.
public struct SystemMetricsSample: Equatable, Sendable {
    public var cpu: Double
    public var memory: Double
    public var battery: Double?
    public var isCharging: Bool
    /// Bytes per second over all interfaces.
    public var networkDown: Double
    public var networkUp: Double
    public var thermal: ThermalLevel

    public init(cpu: Double, memory: Double, battery: Double? = nil, isCharging: Bool = false,
                networkDown: Double = 0, networkUp: Double = 0, thermal: ThermalLevel = .nominal) {
        self.cpu = cpu; self.memory = memory; self.battery = battery; self.isCharging = isCharging
        self.networkDown = networkDown; self.networkUp = networkUp; self.thermal = thermal
    }
}

/// Where readings come from. `HologramUI` has the macOS one; tests use a fixed or scripted provider.
public protocol SystemMetricsProvider: AnyObject {
    func read() -> SystemMetricsSample
}

/// A fixed-capacity history that overwrites its oldest value.
public struct RingBuffer: Equatable, Sendable {
    public let capacity: Int
    private var storage: [Double]
    private var next = 0
    public private(set) var count = 0

    public init(capacity: Int) {
        self.capacity = max(1, capacity); storage = [Double](repeating: 0, count: max(1, capacity))
    }

    public mutating func append(_ value: Double) {
        storage[next] = value
        next = (next + 1) % capacity
        count = min(capacity, count + 1)
    }

    /// Oldest first.
    public var values: [Double] {
        guard count == capacity else { return Array(storage[0..<count]) }
        return Array(storage[next...] + storage[..<next])
    }

    public var last: Double? { count == 0 ? nil : storage[(next + capacity - 1) % capacity] }

    public var bytes: Int { capacity * MemoryLayout<Double>.stride }
}

/// Reads a provider at most twice a second into ring buffers that feed the panels' sparklines.
public struct SystemMetricsSampler {
    public static let maximumRateHz = 2.0

    public private(set) var cpu: RingBuffer
    public private(set) var memory: RingBuffer
    public private(set) var battery: RingBuffer
    public private(set) var networkDown: RingBuffer
    public private(set) var networkUp: RingBuffer
    public private(set) var latest: SystemMetricsSample?
    public private(set) var samples = 0
    private var lastSampleTime: Double?
    private let minimumInterval: Double

    /// The default history is two minutes at the maximum rate.
    public init(capacity: Int = 240, minimumInterval: Double = 1 / SystemMetricsSampler.maximumRateHz) {
        cpu = RingBuffer(capacity: capacity); memory = RingBuffer(capacity: capacity); battery = RingBuffer(capacity: capacity)
        networkDown = RingBuffer(capacity: capacity); networkUp = RingBuffer(capacity: capacity)
        self.minimumInterval = max(1 / Self.maximumRateHz, minimumInterval)
    }

    /// Reads the provider if at least the minimum interval has passed; returns whether it did.
    @discardableResult
    public mutating func sample(_ provider: SystemMetricsProvider, at time: Double) -> Bool {
        if let last = lastSampleTime, time - last < minimumInterval { return false }
        lastSampleTime = time
        let reading = provider.read()
        latest = reading; samples += 1
        cpu.append(reading.cpu); memory.append(reading.memory)
        if let level = reading.battery { battery.append(level) }
        networkDown.append(reading.networkDown); networkUp.append(reading.networkUp)
        return true
    }

    public var historyBytes: Int { cpu.bytes + memory.bytes + battery.bytes + networkDown.bytes + networkUp.bytes }

    public mutating func reset() { self = SystemMetricsSampler(capacity: cpu.capacity, minimumInterval: minimumInterval) }
}

/// One panel of the system readout: a title, a value, and the history behind its sparkline, scaled to 0...1.
public struct PanelModel: Equatable, Sendable {
    public var title: String
    public var value: String
    public var sparkline: [Double]
    public var warning: Bool

    public init(title: String, value: String, sparkline: [Double], warning: Bool) {
        self.title = title; self.value = value; self.sparkline = sparkline; self.warning = warning
    }
}

public enum SystemPanels {
    /// The panels for a sampler's state, in display order. Empty until a first sample exists.
    public static func models(for sampler: SystemMetricsSampler, points: Int = 48) -> [PanelModel] {
        guard let now = sampler.latest else { return [] }
        func tail(_ buffer: RingBuffer, scale: Double = 1) -> [Double] {
            Array(buffer.values.suffix(points)).map { max(0, min(1, $0 / scale)) }
        }
        func rate(_ bytes: Double) -> String {
            bytes >= 1_000_000 ? String(format: "%.1f MB/s", bytes / 1_000_000) : String(format: "%.0f KB/s", bytes / 1000)
        }
        let peakNetwork = max(1_000_000, (sampler.networkDown.values + sampler.networkUp.values).max() ?? 0)
        var panels = [
            PanelModel(title: "CPU", value: String(format: "%.0f%%", now.cpu * 100), sparkline: tail(sampler.cpu), warning: now.cpu > 0.9),
            PanelModel(title: "MEMORY", value: String(format: "%.0f%%", now.memory * 100), sparkline: tail(sampler.memory), warning: now.memory > 0.9)
        ]
        if let level = now.battery {
            panels.append(PanelModel(title: now.isCharging ? "BATTERY · CHARGING" : "BATTERY", value: String(format: "%.0f%%", level * 100),
                                     sparkline: tail(sampler.battery), warning: level < 0.15 && !now.isCharging))
        }
        panels.append(PanelModel(title: "NETWORK", value: "↓ \(rate(now.networkDown))  ↑ \(rate(now.networkUp))",
                                 sparkline: tail(sampler.networkDown, scale: peakNetwork), warning: false))
        let thermal = ["NOMINAL", "FAIR", "SERIOUS", "CRITICAL"][now.thermal.rawValue]
        panels.append(PanelModel(title: "THERMAL", value: thermal, sparkline: [], warning: now.thermal.rawValue >= ThermalLevel.serious.rawValue))
        return panels
    }
}
