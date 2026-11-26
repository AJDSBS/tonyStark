#if os(macOS)
import AVFoundation
import Diagnostics
import Voice

public enum MicrophoneError: Error, Equatable {
    case noInput
    case denied
}

/// The default input device through AVAudioEngine, converted to 16 kHz mono and stamped on
/// `MonotonicClock` (the capture host time, so frames line up with camera frames). Frames are
/// delivered on the main queue, where the voice pipeline runs.
public final class MicrophoneSource: AudioSource {
    public var onFrame: ((AudioFrame) -> Void)?
    private let engine = AVAudioEngine()
    private let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false)!
    private var converter: AVAudioConverter?
    private var nextStart: Double?

    public init() {}

    public static func requestAccess(_ completion: @escaping (Bool) -> Void) {
        AVCaptureDevice.requestAccess(for: .audio) { granted in DispatchQueue.main.async { completion(granted) } }
    }

    public func start() throws {
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else { throw MicrophoneError.denied }
        let input = engine.inputNode
        let inputFormat = input.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0,
              let converter = AVAudioConverter(from: inputFormat, to: format) else { throw MicrophoneError.noInput }
        self.converter = converter
        input.installTap(onBus: 0, bufferSize: 1600, format: inputFormat) { [weak self] buffer, when in
            self?.convert(buffer, at: when)
        }
        engine.prepare()
        try engine.start()
    }

    public func stop() {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        nextStart = nil
    }

    private func convert(_ buffer: AVAudioPCMBuffer, at when: AVAudioTime) {
        guard let converter else { return }
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * format.sampleRate / buffer.format.sampleRate) + 64
        guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return }
        var supplied = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if supplied { status.pointee = .noDataNow; return nil }
            supplied = true
            status.pointee = .haveData
            return buffer
        }
        guard error == nil, out.frameLength > 0, let channel = out.floatChannelData?[0] else { return }
        let samples = Array(UnsafeBufferPointer(start: channel, count: Int(out.frameLength)))
        let captured = when.isHostTimeValid
            ? AVAudioTime.seconds(forHostTime: when.hostTime)
            : MonotonicClock.now() - Double(buffer.frameLength) / buffer.format.sampleRate
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let start = self.nextStart.flatMap { abs($0 - captured) < 0.05 ? $0 : nil } ?? captured
            self.nextStart = start + Double(samples.count) / 16000
            self.onFrame?(AudioFrame(samples: samples, start: start))
        }
    }
}
#endif
