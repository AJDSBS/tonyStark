import AVFoundation
import os
import Hologram
import Intent

/// Plays the synthesized cues. The scheduler decides on the main thread; an `AVAudioSourceNode` mixes the accepted voices on the
/// audio thread. The engine runs only while cues are sounding, and stops a few seconds after the last one.
public final class HologramSound {
    public var isEnabled = true
    public var desktop: CGRect { get { design.desktop } set { design.desktop = newValue } }
    public var displays: [DisplayID: CGRect] { get { design.displays } set { design.displays = newValue } }

    private var design = SoundDesign()
    private var scheduler = CueScheduler(sampleRate: 48_000)
    private let mixer = OSAllocatedUnfairLock(initialState: CueMixer())
    private var engine: AVAudioEngine?
    private var stopper: DispatchWorkItem?
    private var warmed = false

    public init() {}

    public func play(_ event: HologramEvent, at time: Double) {
        guard isEnabled else { return }
        let requests = design.requests(for: event)
        guard !requests.isEmpty, startEngine() else { return }
        for request in requests {
            if case .play(let voice) = scheduler.schedule(request, at: time) { mixer.withLock { $0.add(voice) } }
        }
        stopper?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.engine?.stop(); self?.engine = nil }
        stopper = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: work)
    }

    private func startEngine() -> Bool {
        if engine != nil { return true }
        if !warmed { scheduler.warm(); warmed = true }
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 2, interleaved: false) else { return false }
        let engine = AVAudioEngine()
        let mixer = self.mixer
        let source = AVAudioSourceNode(format: format) { _, _, frames, audio in
            let buffers = UnsafeMutableAudioBufferListPointer(audio)
            guard buffers.count >= 2, let left = buffers[0].mData?.assumingMemoryBound(to: Float.self),
                  let right = buffers[1].mData?.assumingMemoryBound(to: Float.self) else { return noErr }
            let rendered: Bool? = mixer.withLockIfAvailable { $0.render(into: left, right, frames: Int(frames)); return true }
            if rendered == nil { for i in 0..<Int(frames) { left[i] = 0; right[i] = 0 } }
            return noErr
        }
        engine.attach(source)
        engine.connect(source, to: engine.mainMixerNode, format: format)
        do { try engine.start() } catch { return false }
        self.engine = engine
        return true
    }
}
