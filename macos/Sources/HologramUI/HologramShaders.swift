import Metal

/// The hologram's shaders, as Metal Shading Language source compiled at run time so SwiftPM needs no Metal toolchain. The
/// vertex layout is `SceneGeometry`'s: 12 floats, read straight from the buffer by vertex id.
public enum HologramShaders {
    public static let source = """
    #include <metal_stdlib>
    using namespace metal;

    struct Vertex { float2 position; float2 uv; float4 color; float4 params; };
    struct Uniforms { float2 viewSize; float time; float reduceMotion; };
    struct Varying { float4 position [[position]]; float2 uv; float4 color; float4 params; };

    vertex Varying holo_vertex(uint id [[vertex_id]], constant Vertex* vertices [[buffer(0)]], constant Uniforms& u [[buffer(1)]]) {
        Vertex v = vertices[id];
        Varying out;
        out.position = float4(v.position.x / u.viewSize.x * 2.0 - 1.0, 1.0 - v.position.y / u.viewSize.y * 2.0, 0.0, 1.0);
        out.uv = v.uv;
        out.color = v.color;
        out.params = v.params;
        return out;
    }

    fragment float4 holo_fragment(Varying in [[stage_in]], constant Uniforms& u [[buffer(1)]]) {
        float mode = in.params.x;
        float4 c = in.color;
        if (mode > 2.5) {
            float2 g = in.uv / max(in.params.y, 1.0);
            float2 f = abs(fract(g - 0.5) - 0.5) / max(fwidth(g), float2(0.0001));
            float line = 1.0 - min(min(f.x, f.y), 1.0);
            float fade = saturate(1.0 - length(in.uv) / max(in.params.z, 1.0));
            float scan = u.reduceMotion > 0.5 ? 1.0 : 0.85 + 0.15 * sin(in.position.y * 1.5 - u.time * 6.0);
            c.a *= line * fade * fade * scan;
        } else if (mode > 1.5) {
            float a = saturate(1.0 - length(in.uv));
            c.a *= a * a;
        } else if (mode > 0.5) {
            c.a *= 0.8 + 0.2 * step(0.5, fract(in.position.y / 6.0));
        }
        return float4(c.rgb * c.a, c.a);
    }

    fragment float4 holo_textured_fragment(Varying in [[stage_in]], texture2d<float> image [[texture(0)]], sampler smp [[sampler(0)]]) {
        float4 t = image.sample(smp, in.uv);
        float scan = 0.9 + 0.1 * step(0.5, fract(in.position.y / 4.0));
        float3 rgb = (t.rgb * 0.8 + float3(0.1, 0.45, 0.5)) * scan;
        return float4(rgb * in.color.a, in.color.a);
    }
    """

    public struct Pipelines {
        /// Additive blending for everything drawn from geometry.
        public let additive: MTLRenderPipelineState
        /// Premultiplied alpha blending for window thumbnails.
        public let textured: MTLRenderPipelineState
    }

    public static func makeLibrary(device: MTLDevice) throws -> MTLLibrary {
        try device.makeLibrary(source: source, options: nil)
    }

    public static func makePipelines(device: MTLDevice, pixelFormat: MTLPixelFormat, sampleCount: Int) throws -> Pipelines {
        let library = try makeLibrary(device: device)
        func descriptor(fragment: String, blendSource: MTLBlendFactor, blendDestination: MTLBlendFactor) -> MTLRenderPipelineDescriptor {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = library.makeFunction(name: "holo_vertex")
            d.fragmentFunction = library.makeFunction(name: fragment)
            d.rasterSampleCount = sampleCount
            let attachment = d.colorAttachments[0]!
            attachment.pixelFormat = pixelFormat
            attachment.isBlendingEnabled = true
            attachment.rgbBlendOperation = .add; attachment.alphaBlendOperation = .add
            attachment.sourceRGBBlendFactor = blendSource; attachment.sourceAlphaBlendFactor = blendSource
            attachment.destinationRGBBlendFactor = blendDestination; attachment.destinationAlphaBlendFactor = blendDestination
            return d
        }
        return Pipelines(
            additive: try device.makeRenderPipelineState(descriptor: descriptor(fragment: "holo_fragment", blendSource: .one, blendDestination: .one)),
            textured: try device.makeRenderPipelineState(descriptor: descriptor(fragment: "holo_textured_fragment", blendSource: .one, blendDestination: .oneMinusSourceAlpha)))
    }
}
