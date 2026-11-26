import XCTest
@testable import Voice
import VoiceSimulation

final class SignalTests: XCTestCase {
    func testWAVRoundTripKeepsSamplesAndRate() throws {
        let samples: [Float] = (0..<1600).map { Float(sin(Double($0) * 0.05)) * 0.5 }
        let decoded = try WAVFile.decode(WAVFile.encode(samples, sampleRate: 16000))
        XCTAssertEqual(decoded.sampleRate, 16000)
        XCTAssertEqual(decoded.samples.count, samples.count)
        for (a, b) in zip(decoded.samples, samples) { XCTAssertEqual(a, b, accuracy: 1.0 / 16000) }
        XCTAssertThrowsError(try WAVFile.decode(Data("not a wave file at all".utf8)))
    }

    func testFFTPeaksAtTheToneFrequency() {
        let fft = FFT(size: 512)
        let tone = (0..<512).map { Float(sin(2 * Double.pi * 1000 * Double($0) / 16000)) }
        let power = fft.powerSpectrum(tone)
        XCTAssertEqual(power.indices.max { power[$0] < power[$1] }, 32)
    }

    func testSHA256MatchesPublishedVectors() {
        XCTAssertEqual(SHA256.hex(Data()), "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        XCTAssertEqual(SHA256.hex(Data("abc".utf8)), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        XCTAssertEqual(SHA256.hex(Data("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq".utf8)),
                       "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1")
    }

    func testManifestFlagsMissingAndAlteredFiles() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("manifest-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("m"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let good = Data("weights".utf8)
        try good.write(to: folder.appendingPathComponent("m/a.bin"))
        try Data("tampered".utf8).write(to: folder.appendingPathComponent("m/b.bin"))
        let manifest = ModelManifest(name: "m", repository: "org/repo", revision: String(repeating: "a", count: 40), files: [
            ModelFile(path: "m/a.bin", size: good.count, sha256: SHA256.hex(good)),
            ModelFile(path: "m/b.bin", size: 8, sha256: SHA256.hex(Data("original".utf8))),
            ModelFile(path: "m/c.bin", size: 1, sha256: "00")
        ])
        XCTAssertEqual(manifest.invalidFiles(in: folder).map(\.path), ["m/b.bin", "m/c.bin"])
        XCTAssertEqual(manifest.url(for: manifest.files[0])?.absoluteString, "https://huggingface.co/org/repo/resolve/\(String(repeating: "a", count: 40))/m/a.bin")
    }
}

final class VoiceActivityTests: XCTestCase {
    private func run(_ samples: [Float], silence: Double = 0.45) -> [VoiceActivityEvent] {
        var config = VoiceActivityConfig()
        config.endpointSilence = silence
        var vad = VoiceActivityDetector(config: config)
        var events: [VoiceActivityEvent] = []
        var i = 0
        while i < samples.count {
            let end = min(samples.count, i + 320)
            events += vad.process(AudioFrame(samples: Array(samples[i..<end]), start: Double(i) / 16000))
            i = end
        }
        return events
    }

    func testFindsTheStartAndEndOfSpeech() {
        let audio = SyntheticSpeech.silence(0.5) + SyntheticSpeech.voice(f0: 140, duration: 1.0) + SyntheticSpeech.silence(1.0)
        let events = run(audio)
        guard events.count == 2, case .speechStarted(let start) = events[0], case .speechEnded(_, let end, let decided) = events[1] else {
            return XCTFail("\(events)")
        }
        XCTAssertEqual(start, 0.5, accuracy: 0.06)
        XCTAssertEqual(end, 1.5, accuracy: 0.08)
        XCTAssertGreaterThanOrEqual(decided - end, 0.45 - 0.011)
    }

    func testSteadyNoiseAndClicksAreNotSpeech() {
        var noise = SyntheticSpeech.silence(3, noise: 0.01)
        XCTAssertEqual(run(noise), [])
        noise.replaceSubrange(16000..<16480, with: SyntheticSpeech.voice(f0: 300, duration: 0.03, level: 0.3))
        XCTAssertFalse(run(noise).contains { if case .speechEnded = $0 { return true } else { return false } },
                       "a 30 ms bump may open the gate but is never reported as an utterance")
        let louder = SyntheticSpeech.silence(1.5, noise: 0.003) + SyntheticSpeech.silence(3, noise: 0.006, seed: 7)
        XCTAssertTrue(run(louder).filter { if case .speechEnded = $0 { return true } else { return false } }.isEmpty,
                      "a 6 dB rise in steady noise must be learned, not taken for speech")
    }

    func testShortPausesStayInsideOneUtterance() {
        let audio = SyntheticSpeech.silence(0.4) + SyntheticSpeech.voice(f0: 150, duration: 0.5) + SyntheticSpeech.silence(0.2)
            + SyntheticSpeech.voice(f0: 150, duration: 0.5) + SyntheticSpeech.silence(1)
        XCTAssertEqual(run(audio).count, 2)
        XCTAssertEqual(run(audio, silence: 0.15).count, 4, "a shorter endpoint splits at the pause")
    }

    func testSignalQualityMeasuresSNRClippingAndDuration() {
        let clean = SyntheticSpeech.silence(0.5, noise: 0.0005) + SyntheticSpeech.voice(f0: 150, duration: 1.5, level: 0.1) + SyntheticSpeech.silence(0.5, noise: 0.0005)
        let q = SignalQuality.analyze(clean)
        XCTAssertGreaterThan(q.snrDB, 25)
        XCTAssertEqual(q.voicedDuration, 1.4, accuracy: 0.3)
        XCTAssertEqual(q.clippedFraction, 0)
        let clipped = clean.map { max(-1, min(1, $0 * 40)) }
        XCTAssertGreaterThan(SignalQuality.analyze(clipped).clippedFraction, 0.001)
    }
}
