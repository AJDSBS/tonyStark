import Foundation

/// A run of mono PCM samples in -1...1 and when its first sample was captured.
public struct AudioFrame: Equatable, Sendable {
    public var samples: [Float]
    public var sampleRate: Double
    /// Seconds on the pipeline's monotonic clock (`MonotonicClock` in the app).
    public var start: Double

    public init(samples: [Float], sampleRate: Double = 16000, start: Double) {
        self.samples = samples; self.sampleRate = sampleRate; self.start = start
    }

    public var duration: Double { Double(samples.count) / sampleRate }
    public var end: Double { start + duration }
}

/// Microphone or recorded audio, delivered as mono frames at 16 kHz. The macOS
/// implementation wraps AVAudioEngine; tests and the bench play samples.
public protocol AudioSource: AnyObject {
    var onFrame: ((AudioFrame) -> Void)? { get set }
    func start() throws
    func stop()
}

/// Plays samples through `onFrame` in fixed-size frames, synchronously, as a microphone would deliver them.
public final class SampleAudioSource: AudioSource {
    public var onFrame: ((AudioFrame) -> Void)?
    private let samples: [Float]
    private let sampleRate: Double
    private let frameSamples: Int
    private let startTime: Double
    private var stopped = false

    public init(samples: [Float], sampleRate: Double = 16000, frameDuration: Double = 0.02, startTime: Double = 0) {
        self.samples = samples; self.sampleRate = sampleRate; self.startTime = startTime
        frameSamples = max(1, Int(frameDuration * sampleRate))
    }

    public func start() throws {
        stopped = false
        var index = 0
        while index < samples.count, !stopped {
            let end = min(samples.count, index + frameSamples)
            onFrame?(AudioFrame(samples: Array(samples[index..<end]), sampleRate: sampleRate, start: startTime + Double(index) / sampleRate))
            index = end
        }
    }

    public func stop() { stopped = true }
}

/// The last few seconds of audio, so a later stage can look back to where an utterance began.
public struct AudioHistory {
    public let capacity: Double
    public private(set) var sampleRate: Double = 16000
    private var buffer: [Float] = []
    private var bufferStart = 0.0

    public init(capacity: Double = 12) { self.capacity = capacity }

    public var start: Double { bufferStart }
    public var end: Double { bufferStart + Double(buffer.count) / sampleRate }

    public mutating func append(_ frame: AudioFrame) {
        if buffer.isEmpty || abs(frame.start - end) > 0.5 / frame.sampleRate * 8 || frame.sampleRate != sampleRate {
            buffer.removeAll(keepingCapacity: true)
            bufferStart = frame.start
            sampleRate = frame.sampleRate
        }
        buffer.append(contentsOf: frame.samples)
        let excess = buffer.count - Int(capacity * sampleRate)
        if excess > Int(sampleRate) {
            buffer.removeFirst(excess)
            bufferStart += Double(excess) / sampleRate
        }
    }

    public mutating func removeAll() { buffer.removeAll(keepingCapacity: true) }

    /// Samples between two times, clipped to what is still held.
    public func samples(from: Double, to: Double) -> [Float] {
        let a = max(0, min(buffer.count, Int(((from - bufferStart) * sampleRate).rounded())))
        let b = max(a, min(buffer.count, Int(((to - bufferStart) * sampleRate).rounded())))
        return Array(buffer[a..<b])
    }

    public func frame(from: Double, to: Double) -> AudioFrame {
        let first = max(from, bufferStart)
        return AudioFrame(samples: samples(from: first, to: to), sampleRate: sampleRate, start: first)
    }
}

public enum WAVError: Error, Equatable {
    case notWAV
    case unsupported(String)
}

/// Reads and writes RIFF WAVE files: 16-bit integer or 32-bit float PCM, any channel count (mixed to mono on read).
public enum WAVFile {
    public static func read(_ url: URL) throws -> (samples: [Float], sampleRate: Double) {
        try decode(Data(contentsOf: url))
    }

    public static func decode(_ data: Data) throws -> (samples: [Float], sampleRate: Double) {
        let bytes = [UInt8](data)
        func u32(_ i: Int) -> Int { Int(bytes[i]) | Int(bytes[i + 1]) << 8 | Int(bytes[i + 2]) << 16 | Int(bytes[i + 3]) << 24 }
        func u16(_ i: Int) -> Int { Int(bytes[i]) | Int(bytes[i + 1]) << 8 }
        guard bytes.count >= 12, String(bytes: bytes[0..<4], encoding: .ascii) == "RIFF",
              String(bytes: bytes[8..<12], encoding: .ascii) == "WAVE" else { throw WAVError.notWAV }
        var offset = 12
        var format = 0, channels = 0, rate = 0, bits = 0
        while offset + 8 <= bytes.count {
            let id = String(bytes: bytes[offset..<offset + 4], encoding: .ascii) ?? ""
            let size = u32(offset + 4)
            let body = offset + 8
            if id == "fmt " {
                format = u16(body); channels = u16(body + 2); rate = u32(body + 4); bits = u16(body + 14)
                if format == 0xFFFE, size >= 26 { format = u16(body + 24) }
            } else if id == "data" {
                guard channels > 0 else { throw WAVError.notWAV }
                let end = min(bytes.count, body + size)
                let stride = bits / 8 * channels
                let count = (end - body) / max(1, stride)
                var out = [Float](repeating: 0, count: count)
                for i in 0..<count {
                    var sum: Float = 0
                    for c in 0..<channels {
                        let p = body + i * stride + c * bits / 8
                        switch (format, bits) {
                        case (1, 16): sum += Float(Int16(bitPattern: UInt16(u16(p)))) / 32768
                        case (3, 32): sum += Float(bitPattern: UInt32(u32(p)))
                        default: throw WAVError.unsupported("format \(format), \(bits) bits")
                        }
                    }
                    out[i] = sum / Float(channels)
                }
                return (out, Double(rate))
            }
            offset = body + size + (size & 1)
        }
        throw WAVError.notWAV
    }

    /// 16-bit mono PCM.
    public static func encode(_ samples: [Float], sampleRate: Double) -> Data {
        var data = Data()
        func put32(_ v: Int) { withUnsafeBytes(of: UInt32(v).littleEndian) { data.append(contentsOf: $0) } }
        func put16(_ v: Int) { withUnsafeBytes(of: UInt16(v).littleEndian) { data.append(contentsOf: $0) } }
        data.append(contentsOf: Array("RIFF".utf8)); put32(36 + samples.count * 2); data.append(contentsOf: Array("WAVE".utf8))
        data.append(contentsOf: Array("fmt ".utf8)); put32(16); put16(1); put16(1); put32(Int(sampleRate)); put32(Int(sampleRate) * 2); put16(2); put16(16)
        data.append(contentsOf: Array("data".utf8)); put32(samples.count * 2)
        for s in samples { put16(Int(UInt16(bitPattern: Int16(max(-32768, min(32767, (s * 32767).rounded())))))) }
        return data
    }
}
