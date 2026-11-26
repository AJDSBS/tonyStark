import Foundation

/// A compact little-endian recording of tracker output, with no camera pixels.
///
///     "TSLM" | version u16 | context length u32 | context bytes
///     then one record per frame until end of file:
///     source length u8 | source UTF-8 | time f64 | aspect ratio f32 | hand count u8
///     then per hand: handedness u8 | 21 × (x f32, y f32) image | 21 × (x f32, y f32, z f32) world
///
/// A joint the tracker did not report is stored as NaN. Landmarks round-trip at
/// Float32 precision, which is what MediaPipe produces. A hand costs 421 bytes,
/// so a minute of one-hand tracking at 24 fps is about 0.6 MB.
public struct LandmarkRecording: Equatable {
    public static let version: UInt16 = 1
    private static let magic = Array("TSLM".utf8)
    private static let jointCount = TrackedHand.jointNames.count

    public enum Failure: Error, Equatable {
        case notARecording, unsupportedVersion(UInt16), truncated
    }

    /// Opaque bytes the recorder's owner stored with the file, such as the
    /// calibration and display layout that Intent needs to replay it.
    public var context: Data
    public var frames: [HandFrame]

    public init(context: Data = Data(), frames: [HandFrame] = []) {
        self.context = context; self.frames = frames
    }

    public func encoded() -> Data {
        var data = Self.header(context: context)
        for frame in frames { data.append(Self.record(frame)) }
        return data
    }

    public static func header(context: Data) -> Data {
        var data = Data(magic)
        data.append(le: version)
        data.append(le: UInt32(context.count))
        data.append(context)
        return data
    }

    public static func record(_ frame: HandFrame) -> Data {
        var data = Data()
        let source = Array(frame.source.utf8.prefix(255))
        data.append(UInt8(source.count)); data.append(contentsOf: source)
        data.append(le: frame.time.bitPattern)
        data.append(le: Float(frame.aspectRatio).bitPattern)
        let hands = frame.hands.prefix(255)
        data.append(UInt8(hands.count))
        for hand in hands {
            data.append(hand.handedness.rawValue)
            for name in TrackedHand.jointNames {
                let p = hand.image[name]
                data.append(le: Float(p?.x ?? .nan).bitPattern); data.append(le: Float(p?.y ?? .nan).bitPattern)
            }
            for name in TrackedHand.jointNames {
                let p = hand.world[name]
                data.append(le: Float(p?.x ?? .nan).bitPattern)
                data.append(le: Float(p?.y ?? .nan).bitPattern)
                data.append(le: Float(p?.z ?? .nan).bitPattern)
            }
        }
        return data
    }

    public init(decoding data: Data) throws {
        var reader = Reader(data: data)
        guard try reader.bytes(4) == Data(Self.magic) else { throw Failure.notARecording }
        let version: UInt16 = try reader.int()
        guard version == Self.version else { throw Failure.unsupportedVersion(version) }
        let contextLength: UInt32 = try reader.int()
        context = try reader.bytes(Int(contextLength))
        frames = []
        while !reader.atEnd {
            let sourceLength: UInt8 = try reader.int()
            let source = String(decoding: try reader.bytes(Int(sourceLength)), as: UTF8.self)
            let time = Double(bitPattern: try reader.int())
            let aspect = Float(bitPattern: try reader.int())
            let handCount: UInt8 = try reader.int()
            var hands: [TrackedHand] = []
            for _ in 0..<handCount {
                let handedness = Handedness(rawValue: try reader.int()) ?? .unknown
                var image: [String: Point] = [:], world: [String: Point3D] = [:]
                for name in TrackedHand.jointNames {
                    let x = Float(bitPattern: try reader.int()), y = Float(bitPattern: try reader.int())
                    if x.isFinite, y.isFinite { image[name] = Point(Double(x), Double(y)) }
                }
                for name in TrackedHand.jointNames {
                    let x = Float(bitPattern: try reader.int()), y = Float(bitPattern: try reader.int()), z = Float(bitPattern: try reader.int())
                    if x.isFinite, y.isFinite, z.isFinite { world[name] = Point3D(Double(x), Double(y), Double(z)) }
                }
                hands.append(TrackedHand(image: image, world: world, handedness: handedness))
            }
            frames.append(HandFrame(source: source, time: time, aspectRatio: Double(aspect), hands: hands))
        }
    }

    public init(contentsOf url: URL) throws { try self.init(decoding: try Data(contentsOf: url)) }

    public func write(to url: URL) throws { try encoded().write(to: url, options: .atomic) }

    private struct Reader {
        let data: Data
        var offset: Int
        init(data: Data) { self.data = Data(data); offset = 0 }
        var atEnd: Bool { offset >= data.count }
        mutating func bytes(_ count: Int) throws -> Data {
            guard count >= 0, offset + count <= data.count else { throw Failure.truncated }
            defer { offset += count }
            return data.subdata(in: offset..<offset + count)
        }
        mutating func int<T: FixedWidthInteger>() throws -> T {
            let size = MemoryLayout<T>.size
            guard offset + size <= data.count else { throw Failure.truncated }
            var value: T = 0
            for i in 0..<size { value |= T(truncatingIfNeeded: data[data.startIndex + offset + i]) << (8 * i) }
            offset += size
            return value
        }
    }
}

/// Appends frames to a recording file as they arrive, so a crash keeps what was captured.
public final class LandmarkRecorder: @unchecked Sendable {
    public let url: URL
    public private(set) var frameCount = 0
    private let lock = NSLock()
    private var handle: FileHandle?

    public init(url: URL, context: Data = Data()) throws {
        self.url = url
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try LandmarkRecording.header(context: context).write(to: url, options: .atomic)
        handle = try FileHandle(forWritingTo: url)
        handle?.seekToEndOfFile()
    }

    public func append(_ frame: HandFrame) {
        lock.lock(); defer { lock.unlock() }
        guard let handle else { return }
        handle.write(LandmarkRecording.record(frame))
        frameCount += 1
    }

    public func close() {
        lock.lock(); defer { lock.unlock() }
        try? handle?.close()
        handle = nil
    }

    deinit { close() }
}

private extension Data {
    mutating func append<T: FixedWidthInteger>(le value: T) {
        var little = value.littleEndian
        Swift.withUnsafeBytes(of: &little) { append(contentsOf: $0) }
    }
}
