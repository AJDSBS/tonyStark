import Metal
import MetalKit
import QuartzCore
import Hologram

/// Draws a `HologramScene` into one display's `MTKView`: the whole scene's geometry in a single draw call, plus one for each
/// window thumbnail. The view is paused; the coordinator calls `draw` once per frame and only while there is something to show.
final class HologramRenderer: NSObject, MTKViewDelegate {
    static let sampleCount = 4

    let view: MTKView
    var scene = HologramScene()
    var origin = CGPoint.zero
    var reduceMotion = false
    private var gpuMilliseconds = 0.0
    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private let pipelines: HologramShaders.Pipelines
    private let sampler: MTLSamplerState
    private let loader: MTKTextureLoader
    private var textures: [UInt32: MTLTexture] = [:]
    private let lock = NSLock()

    /// Nil when the machine has no Metal device or the shaders fail to build; the HUD then draws no effects but its text still shows.
    init?(device: MTLDevice?) {
        guard let device, let queue = device.makeCommandQueue(),
              let pipelines = try? HologramShaders.makePipelines(device: device, pixelFormat: .bgra8Unorm, sampleCount: Self.sampleCount) else { return nil }
        let samplerDescriptor = MTLSamplerDescriptor()
        samplerDescriptor.minFilter = .linear; samplerDescriptor.magFilter = .linear
        guard let sampler = device.makeSamplerState(descriptor: samplerDescriptor) else { return nil }
        self.device = device; self.queue = queue; self.pipelines = pipelines; self.sampler = sampler
        loader = MTKTextureLoader(device: device)
        view = MTKView(frame: .zero, device: device)
        super.init()
        view.colorPixelFormat = .bgra8Unorm
        view.sampleCount = Self.sampleCount
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        view.isPaused = true
        view.enableSetNeedsDisplay = false
        view.framebufferOnly = true
        view.layer?.isOpaque = false
        view.delegate = self
    }

    func setThumbnail(_ data: Data, windowID: UInt32) {
        guard let texture = try? loader.newTexture(data: data, options: [.SRGB: false]) else { return }
        textures[windowID] = texture
    }

    func draw(in view: MTKView) {
        guard let drawable = view.currentDrawable, let pass = view.currentRenderPassDescriptor, let buffer = queue.makeCommandBuffer(),
              let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        let geometry = SceneTessellator.build(scene, origin: origin, backingScale: Double(view.window?.backingScaleFactor ?? 2))
        var uniforms: [Float] = [Float(view.bounds.width), Float(view.bounds.height), Float(CACurrentMediaTime().truncatingRemainder(dividingBy: 1000)), reduceMotion ? 1 : 0]
        encoder.setVertexBytes(&uniforms, length: uniforms.count * MemoryLayout<Float>.stride, index: 1)
        encoder.setFragmentBytes(&uniforms, length: uniforms.count * MemoryLayout<Float>.stride, index: 1)
        if !geometry.vertices.isEmpty, let vertices = device.makeBuffer(bytes: geometry.vertices, length: geometry.vertices.count * MemoryLayout<Float>.stride, options: .storageModeShared) {
            encoder.setRenderPipelineState(pipelines.additive)
            encoder.setVertexBuffer(vertices, offset: 0, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: geometry.vertices.count / SceneGeometry.floatsPerVertex)
        }
        for (id, floats) in geometry.textured {
            guard let texture = textures[id], let vertices = device.makeBuffer(bytes: floats, length: floats.count * MemoryLayout<Float>.stride, options: .storageModeShared) else { continue }
            encoder.setRenderPipelineState(pipelines.textured)
            encoder.setVertexBuffer(vertices, offset: 0, index: 0)
            encoder.setFragmentTexture(texture, index: 0)
            encoder.setFragmentSamplerState(sampler, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: floats.count / SceneGeometry.floatsPerVertex)
        }
        encoder.endEncoding()
        buffer.present(drawable)
        buffer.addCompletedHandler { [weak self] finished in
            guard let self else { return }
            self.lock.lock(); self.gpuMilliseconds = max(0, finished.gpuEndTime - finished.gpuStartTime) * 1000; self.lock.unlock()
        }
        buffer.commit()
    }

    var lastGPUMilliseconds: Double { lock.lock(); defer { lock.unlock() }; return gpuMilliseconds }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}
}
