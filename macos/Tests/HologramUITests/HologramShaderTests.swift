import XCTest
import Metal
import MetalKit
@testable import HologramUI

final class HologramShaderTests: XCTestCase {
    func testTheShadersCompileAndEveryPipelineBuilds() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("No Metal device on this machine") }
        let library = try HologramShaders.makeLibrary(device: device)
        for name in ["holo_vertex", "holo_fragment", "holo_textured_fragment"] {
            XCTAssertNotNil(library.makeFunction(name: name), name)
        }
        let samples = device.supportsTextureSampleCount(4) ? 4 : 1
        _ = try HologramShaders.makePipelines(device: device, pixelFormat: .bgra8Unorm, sampleCount: samples)
    }

    func testTheRendererBuildsWhenThereIsADevice() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("No Metal device on this machine") }
        guard device.supportsTextureSampleCount(HologramRenderer.sampleCount) else { throw XCTSkip("No 4x multisampling on this device") }
        XCTAssertNotNil(HologramRenderer(device: device))
    }

    func testTheSystemMetricsReaderReturnsValuesInRange() {
        let reader = MacSystemMetrics()
        _ = reader.read()
        let sample = reader.read()
        XCTAssertTrue((0...1).contains(sample.cpu)); XCTAssertTrue((0...1).contains(sample.memory))
        XCTAssertGreaterThan(sample.memory, 0)
        XCTAssertGreaterThanOrEqual(sample.networkDown, 0)
    }
}
