#!/bin/bash
set -euo pipefail
umask 077
scratch="$(mktemp -d "${TMPDIR:-/tmp}/tonystark-voice.XXXXXXXX")"
trap 'rm -rf "$scratch"' EXIT

cat > "$scratch/Capture.swift" <<'SWIFT'
import Foundation
#if os(macOS)
import AVFoundation
import CoreAudio
import Darwin
#else
import Glibc
#endif

let enrollment = [
    "Jarvis, show me the weather for this weekend.",
    "The quick brown fox jumps over the lazy dog.",
    "Please call Stella and ask her to bring these things from the store.",
    "Six thick thistle sticks sat beside the zoo gate.",
    "Jarvis, open my calendar and move the meeting to Thursday.",
    "Bright vixens jump while dozy fowl quack.",
    "A shy cowboy measured the huge orange pumpkin.",
    "Jarvis, turn the music down and pause the video.",
    "We watched yellow ships pull away from the harbor at noon.",
    "Judge Rachel put the beige treasure in a wooden box."
]
let commands = [
    "close the window", "close this window", "close this tab", "open a new tab", "open safari",
    "open the mail app", "switch to finder", "switch to music", "quit spotify", "minimize this window",
    "turn the volume up", "turn it down a bit", "volume down three", "mute", "pause the music",
    "play", "next song", "skip this track", "go to the previous track", "scroll down",
    "scroll up a little", "scroll down five times", "show mission control", "show the desktop",
    "undo that", "copy this", "paste it", "select all", "save the file", "delete it",
    "send the message", "make it full screen", "hide this app", "open notes", "put that there",
    "move this here", "click here", "open a new window", "redo", "go to full screen"
]
let conditions = [
    ("quiet", "Sit at your usual desk distance. Keep the room quiet."),
    ("background", "Keep your usual distance. Turn on a fan or wordless music at a normal level. No TV or bystanders."),
    ("far", "Turn off the added noise. Put the mic about 2 m / 6 ft away; speak normally.")
]
let rate = 16000
let fs = FileManager.default
let clock = ISO8601DateFormatter()

struct Failure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
struct Prompt: Codable {
    let id: String
    let prompt: String
    let command: String?
    let condition: String
    let session: Int
    let speaker: String
    let role: String
}
struct Consent: Codable {
    let speaker: String
    let session: Int
    let timestamp: String
}
struct Take: Codable {
    let item: Prompt
    let file: String
    let timestamp: String
    let mic: String
    let duration: Double
    let rmsDBFS: Double
    let snrDB: Double
    let speechStart: Double
    let speechEnd: Double
    let flags: [String]
}
struct Manifest: Codable {
    var schemaVersion = 1
    let simulated: Bool
    var consents: [Consent] = []
    var takes: [Take] = []
}

func ask(_ prompt: String) -> String {
    print(prompt)
    FileHandle.standardOutput.synchronizeFile()
    return readLine()?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? "q"
}

func plan(session: Int, speaker: String) -> [Prompt] {
    let prefix = "s\(session)-\(speaker)"
    var items = speaker == "owner" ? enrollment.enumerated().map { i, text in
        Prompt(id: "\(prefix)-enroll-\(i+1)", prompt: text, command: nil, condition: "quiet",
               session: session, speaker: speaker, role: "enroll")
    } : []
    let count = speaker == "owner" ? 20 : 6
    for (block, condition) in conditions.enumerated() {
        for i in 0..<count {
            let text = commands[(i * 7 + block * 13 + (session-1) * 19) % commands.count]
            items.append(Prompt(id: "\(prefix)-\(condition.0)-\(i+1)", prompt: "Jarvis, \(text).", command: text,
                                condition: condition.0, session: session, speaker: speaker,
                                role: speaker == "owner" ? "owner" : "impostor"))
        }
    }
    return items
}

func db(_ samples: ArraySlice<Float>) -> Double {
    let power = samples.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(max(1, samples.count))
    return 10 * log10(power + 1e-12)
}

func inspect(_ pcm: [Float], item: Prompt, timestamp: String, mic: String) -> Take {
    let hop = rate / 50
    let levels = (0..<(pcm.count / hop)).map { db(pcm[($0*hop)..<(($0+1)*hop)]) }
    let noise = levels.prefix(15).sorted()
    let floor = noise.isEmpty ? -120 : noise[noise.count / 2]
    let active = levels.indices.dropFirst(15).filter { levels[$0] > max(-54, floor + 6) }
    let start = active.first.map { Double($0) / 50 } ?? 0
    let end = active.last.map { Double($0+1) / 50 } ?? 0
    let snr = active.isEmpty ? 0 : db(pcm[Int((active.first ?? 0)*hop)..<((1+(active.last ?? 0))*hop)]) - floor
    var flags: [String] = []
    if active.count < 12 { flags.append("silent_or_too_noisy") }
    if active.last == levels.count - 1 { flags.append("speech_at_end") }
    if Double(pcm.filter { abs($0) >= 0.999 }.count) / Double(max(pcm.count, 1)) > 0.001 { flags.append("clipped") }
    return Take(item: item, file: "audio/\(item.id).wav", timestamp: timestamp, mic: mic,
                duration: Double(pcm.count) / Double(rate), rmsDBFS: db(pcm[...]), snrDB: snr,
                speechStart: start, speechEnd: end, flags: flags)
}

func wave(_ pcm: [Float]) -> Data {
    var out = Data()
    func ascii(_ x: String) { out.append(contentsOf: x.utf8) }
    func put<T: FixedWidthInteger>(_ x: T) {
        var little = x.littleEndian
        withUnsafeBytes(of: &little) { out.append(contentsOf: $0) }
    }
    ascii("RIFF"); put(UInt32(36 + pcm.count*2)); ascii("WAVEfmt ")
    put(UInt32(16)); put(UInt16(1)); put(UInt16(1)); put(UInt32(rate)); put(UInt32(rate*2))
    put(UInt16(2)); put(UInt16(16)); ascii("data"); put(UInt32(pcm.count*2))
    for x in pcm { put(Int16(max(-32768, min(32767, Double(x)*32768)).rounded(.towardZero))) }
    return out
}

#if os(macOS)
final class SampleSink: @unchecked Sendable {
    private let lock = NSLock()
    private var samples: [Float] = []
    func add(_ buffer: AVAudioPCMBuffer) {
        guard let data = buffer.floatChannelData else { return }
        let channels = Int(buffer.format.channelCount)
        let stride = buffer.format.isInterleaved ? channels : 1
        lock.lock()
        defer { lock.unlock() }
        for i in 0..<Int(buffer.frameLength) {
            var sum: Float = 0
            for ch in 0..<channels { sum += stride == 1 ? data[ch][i] : data[0][i*stride+ch] }
            samples.append(sum / Float(channels))
        }
    }
    func result() -> [Float] {
        lock.lock()
        defer { lock.unlock() }
        return samples
    }
}

func microphonePermission() throws {
    if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
        AVCaptureDevice.requestAccess(for: .audio) { _ in }
        let deadline = Date().addingTimeInterval(90)
        while AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined && Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
    }
    guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
        throw Failure("Microphone access is off. In System Settings > Privacy & Security > Microphone, allow Terminal (or the recorder if shown), then run the same command again.")
    }
}

func microphoneName() -> String {
    var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice,
                                             mScope: kAudioObjectPropertyScopeGlobal,
                                             mElement: kAudioObjectPropertyElementMain)
    var device = AudioDeviceID(0)
    var bytes = UInt32(MemoryLayout<AudioDeviceID>.size)
    guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &bytes, &device) == noErr,
          device != 0 else { return "Default input (name unavailable)" }
    address.mSelector = kAudioObjectPropertyName
    var name: CFString?
    bytes = UInt32(MemoryLayout<CFString?>.size)
    if AudioObjectGetPropertyData(device, &address, 0, nil, &bytes, &name) == noErr, let name {
        return name as String
    }
    return "Default input (Core Audio device \(device))"
}

func record(seconds: Double) throws -> ([Float], String) {
    let name = microphoneName()
    let engine = AVAudioEngine()
    let input = engine.inputNode
    let format = input.outputFormat(forBus: 0)
    guard format.channelCount > 0, format.sampleRate > 0, format.commonFormat == .pcmFormatFloat32 else {
        throw Failure("No compatible default input. Check System Settings > Sound > Input.")
    }
    let sink = SampleSink()
    input.installTap(onBus: 0, bufferSize: 512, format: format) { buffer, _ in sink.add(buffer) }
    defer { input.removeTap(onBus: 0); engine.stop() }
    engine.prepare()
    try engine.start()
    Thread.sleep(forTimeInterval: 0.65)
    print("Speak now")
    FileHandle.standardOutput.synchronizeFile()
    Thread.sleep(forTimeInterval: seconds)
    engine.stop()
    print("Stop")
    let samples = sink.result()
    guard !samples.isEmpty,
          let source = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: format.sampleRate, channels: 1, interleaved: false),
          let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(rate), channels: 1, interleaved: false),
          let converter = AVAudioConverter(from: source, to: target),
          let inputBuffer = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: AVAudioFrameCount(samples.count)),
          let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: AVAudioFrameCount(Double(samples.count) * Double(rate) / format.sampleRate) + 1024) else {
        throw Failure("Could not read or convert microphone samples.")
    }
    inputBuffer.frameLength = inputBuffer.frameCapacity
    samples.withUnsafeBufferPointer { inputBuffer.floatChannelData![0].update(from: $0.baseAddress!, count: $0.count) }
    var supplied = false
    var error: NSError?
    let status = converter.convert(to: output, error: &error) { _, flag in
        flag.pointee = supplied ? .endOfStream : .haveData
        if supplied { return nil }
        supplied = true
        return inputBuffer
    }
    guard status != .error, output.frameLength > 0, let floats = output.floatChannelData?[0] else {
        if let error { throw error }
        throw Failure("Microphone conversion failed.")
    }
    return (Array(UnsafeBufferPointer(start: floats, count: Int(output.frameLength))), name)
}
#endif

func capture(fake: Bool, seconds: Double) throws -> ([Float], String) {
    if fake {
        var tone = [Float](repeating: 0, count: 2 * rate)
        let phase = 2.0 * Double.pi * 180.0 / Double(rate)
        for i in (rate / 2)..<(rate * 3 / 2) {
            tone[i] = Float(0.2 * sin(phase * Double(i)))
        }
        return (tone, "SIMULATED")
    }
    #if os(macOS)
    return try record(seconds: seconds)
    #else
    throw Failure("A real microphone capture requires macOS.")
    #endif
}

func save(_ manifest: Manifest, at root: URL) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try encoder.encode(manifest).write(to: root.appendingPathComponent("manifest.json"), options: .atomic)
}

func archive(_ manifest: Manifest, root: URL, home: URL) throws {
    guard !manifest.takes.isEmpty else { print("No accepted recordings; nothing to zip."); return }
    let desktop = home.appendingPathComponent("Desktop", isDirectory: true)
    try fs.createDirectory(at: desktop, withIntermediateDirectories: true)
    let date = DateFormatter()
    date.locale = Locale(identifier: "en_US_POSIX")
    date.dateFormat = "yyyy-MM-dd"
    let output = desktop.appendingPathComponent("tonystark-voice-\(date.string(from: Date())).zip")
    let staged = desktop.appendingPathComponent(".tonystark-\(UUID()).zip")
    defer { try? fs.removeItem(at: staged) }
    let files = ["manifest.json"] + manifest.takes.map(\.file)
    let process = Process()
    process.currentDirectoryURL = root
    #if os(macOS)
    process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
    process.arguments = ["-q", staged.path] + files
    #else
    process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
    process.arguments = ["-c", """
        import sys, zipfile
        with zipfile.ZipFile(sys.argv[1], "w", compression=zipfile.ZIP_DEFLATED) as z:
            for name in sys.argv[2:]:
                z.write(name)
        """, staged.path] + files
    #endif
    try process.run()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { throw Failure("Could not zip your recordings. The original takes are still saved in \(root.path).") }
    guard rename(staged.path, output.path) == 0 else {
        throw Failure("Could not write \(output.path). The original takes are still saved in \(root.path).")
    }
    print("Saved \(manifest.takes.count) recordings: \(output.path)")
    print("Nothing has been sent. Attach that ZIP in the Devin chat only if everyone recorded agrees. Keep it private.")
}

func run() throws {
    var session = 1, speaker = "owner", fake = false
    var args = CommandLine.arguments.dropFirst().makeIterator()
    while let arg = args.next() {
        switch arg {
        case "--session":
            guard let value = args.next().flatMap(Int.init), (1...2).contains(value) else { throw Failure("Use --session 1 or --session 2.") }
            session = value
        case "--speaker":
            guard let value = args.next(), ["owner", "other"].contains(value) else { throw Failure("Use --speaker owner or --speaker other.") }
            speaker = value
        case "--fake": fake = true
        default: throw Failure("Unknown argument: \(arg). Use --session 1 or 2, optionally --speaker other.")
        }
    }
    let home = fake
        ? URL(fileURLWithPath: ProcessInfo.processInfo.environment["HOME"] ?? fs.homeDirectoryForCurrentUser.path)
        : fs.homeDirectoryForCurrentUser
    let root = home.appendingPathComponent(fake ? "tonystark-voice-capture-test" : "tonystark-voice-capture", isDirectory: true)
    let manifestURL = root.appendingPathComponent("manifest.json")
    var manifest = fs.fileExists(atPath: manifestURL.path)
        ? try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: manifestURL))
        : Manifest(simulated: fake)
    guard manifest.schemaVersion == 1, manifest.simulated == fake else { throw Failure("Unknown recording manifest format.") }
    print("Tony Stark offline voice recording • session \(session) • \(speaker == "owner" ? "owner" : "optional second speaker")")
    print("Quit Tony Stark and any other voice assistant first. These prompts are only recordings; this tool does not execute commands.")
    print("Your voice is identifiable. It stays on this Mac until you choose to share the ZIP for Tony Stark voice-verification evaluation.")
    print("Do not record anyone else without their consent. You can stop, skip prompts, or delete the local files without sharing them.")
    let consent = ask("The person speaking must type YES to consent to recording their voice and its use for this evaluation:")
    guard consent == "yes" else { print("No consent; nothing recorded or changed."); return }
    try fs.createDirectory(at: root.appendingPathComponent("audio"), withIntermediateDirectories: true)
    manifest.consents.append(Consent(speaker: speaker, session: session, timestamp: clock.string(from: Date())))
    try save(manifest, at: root)

    let items = plan(session: session, speaker: speaker)
    let saved = Set(manifest.takes.filter { $0.flags.isEmpty }.map { $0.item.id })
    var condition = ""
    #if os(macOS)
    var permissionChecked = false
    #endif
    for (index, item) in items.enumerated() where !saved.contains(item.id) {
        if condition != item.condition {
            condition = item.condition
            print("\n\(conditions.first { $0.0 == condition }!.1)")
        }
        print("\n[\(index+1)/\(items.count)]  \(item.prompt)")
        take: while true {
            switch ask("Enter = record • s = skip until next run • q = save ZIP and quit") {
            case "s": break take
            case "q": return try archive(manifest, root: root, home: home)
            case "": break
            default: continue
            }
            #if os(macOS)
            if !fake && !permissionChecked { try microphonePermission(); permissionChecked = true }
            #endif
            print("Wait in silence for “Speak now”, then read the prompt once and stop speaking.")
            FileHandle.standardOutput.synchronizeFile()
            let timestamp = clock.string(from: Date())
            let (pcm, mic) = try capture(fake: fake, seconds: item.role == "enroll" ? 7 : 4.5)
            let measured = inspect(pcm, item: item, timestamp: timestamp, mic: mic)
            print(String(format: "%@ • %.1f s • RMS %.1f dBFS • estimated SNR %.1f dB",
                         measured.mic, measured.duration, measured.rmsDBFS, measured.snrDB))
            if !measured.flags.isEmpty { print("Flagged: \(measured.flags.joined(separator: ", ")). Try again or skip; flagged takes are excluded from scoring.") }
            review: while true {
                switch ask("Enter = keep • r = re-record • s = skip • q = discard this take and save ZIP") {
                case "":
                    try wave(pcm).write(to: root.appendingPathComponent(measured.file), options: .atomic)
                    manifest.takes.removeAll { $0.item.id == item.id }
                    manifest.takes.append(measured)
                    try save(manifest, at: root)
                    break take
                case "r": break review
                case "s": break take
                case "q": return try archive(manifest, root: root, home: home)
                default: continue
                }
            }
        }
    }
    try archive(manifest, root: root, home: home)
}

do {
    try run()
} catch {
    FileHandle.standardError.write(Data("Recording kit: \(error.localizedDescription)\nSaved takes, if any, can be resumed with the same command.\n".utf8))
    exit(1)
}
SWIFT

if [ "$(uname -s)" = Darwin ]; then
    cat > "$scratch/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
    <key>CFBundleIdentifier</key><string>org.tonystark.voice-capture</string>
    <key>CFBundleName</key><string>Tony Stark Voice Capture</string>
    <key>NSMicrophoneUsageDescription</key><string>Record the enrollment and command prompts you consent to share for voice-verification evaluation.</string>
</dict></plist>
PLIST
    /usr/bin/swiftc "$scratch/Capture.swift" -o "$scratch/voice-capture" \
        -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker "$scratch/Info.plist"
else
    swiftc "$scratch/Capture.swift" -o "$scratch/voice-capture"
fi
"$scratch/voice-capture" "$@"
