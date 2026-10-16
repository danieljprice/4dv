import CoreVideo
import Metal
import MetalKit

/// Draws mix(a, b, t) of two video frames into an MTKView, aspect-fitted.
///
/// The shader is compiled from source at runtime, so building needs no
/// offline Metal toolchain.
public final class BlendRenderer: NSObject, MTKViewDelegate {
    public let device: MTLDevice
    private let queue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    private var cache: CVMetalTextureCache?
    // Current frames; CVMetalTextures are kept alive while their MTLTextures are in use.
    private var frameA: CVMetalTexture?
    private var frameB: CVMetalTexture?
    private var weight: Float = 0
    private var linearBlend = false
    private var videoSize = CGSize(width: 16, height: 9)
    /// FOURDV_DEBUG=1 logs each draw; FOURDV_DEBUG=2 also reads back a drawable pixel.
    private let debugLevel = Int(ProcessInfo.processInfo.environment["FOURDV_DEBUG"] ?? "") ?? 0

    static let shaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct VOut { float4 pos [[position]]; float2 uv; };

    // Full-screen quad as a 4-vertex triangle strip, scaled for aspect fit.
    vertex VOut vmain(uint vid [[vertex_id]], constant float2 &scale [[buffer(0)]]) {
        float2 p = float2((vid & 1) ? 1.0 : -1.0, (vid & 2) ? 1.0 : -1.0);
        VOut o;
        o.pos = float4(p * scale, 0.0, 1.0);
        o.uv = float2(0.5 * (p.x + 1.0), 0.5 * (1.0 - p.y));
        return o;
    }

    struct Blend { float t; int linearLight; };

    // Approximate transfer function used when blending in linear light.
    float3 toLinear(float3 c) { return pow(c, 2.2); }
    float3 toDisplay(float3 c) { return pow(c, 1.0 / 2.2); }

    fragment float4 fmain(VOut in [[stage_in]],
                          texture2d<float> a [[texture(0)]],
                          texture2d<float> b [[texture(1)]],
                          constant Blend &bl [[buffer(0)]]) {
        constexpr sampler s(filter::linear, address::clamp_to_edge);
        float3 ca = a.sample(s, in.uv).rgb, cb = b.sample(s, in.uv).rgb;
        if (bl.linearLight != 0) {
            return float4(toDisplay(mix(toLinear(ca), toLinear(cb), bl.t)), 1.0);
        }
        return float4(mix(ca, cb, bl.t), 1.0);
    }
    """

    public init?(device: MTLDevice? = MTLCreateSystemDefaultDevice(),
                 pixelFormat: MTLPixelFormat = .bgra8Unorm) {
        guard let device, let queue = device.makeCommandQueue() else { return nil }
        do {
            let lib = try device.makeLibrary(source: Self.shaderSource, options: nil)
            let desc = MTLRenderPipelineDescriptor()
            desc.vertexFunction = lib.makeFunction(name: "vmain")
            desc.fragmentFunction = lib.makeFunction(name: "fmain")
            desc.colorAttachments[0].pixelFormat = pixelFormat
            pipeline = try device.makeRenderPipelineState(descriptor: desc)
        } catch {
            NSLog("4DV: Metal pipeline creation failed: \(error)")
            return nil
        }
        self.device = device
        self.queue = queue
        super.init()
        CVMetalTextureCacheCreate(nil, nil, device, nil, &cache)
    }

    /// Configure an MTKView to be driven by this renderer (redraws on demand).
    public func attach(to view: MTKView) {
        view.device = device
        view.colorPixelFormat = .bgra8Unorm
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        view.isPaused = true
        view.enableSetNeedsDisplay = true
        view.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        view.delegate = self
    }

    /// Set the frames to show; draw happens on the view's next display.
    public func show(_ a: CVPixelBuffer?, _ b: CVPixelBuffer?, t: Double, linearLight: Bool) {
        frameA = a.flatMap(texture)
        frameB = b.flatMap(texture) ?? frameA
        weight = Float(t)
        linearBlend = linearLight
        if let a { videoSize = CGSize(width: CVPixelBufferGetWidth(a), height: CVPixelBufferGetHeight(a)) }
    }

    private func texture(_ buf: CVPixelBuffer) -> CVMetalTexture? {
        guard let cache else { return nil }
        var tex: CVMetalTexture?
        CVMetalTextureCacheCreateTextureFromImage(nil, cache, buf, nil, .bgra8Unorm,
                                                  CVPixelBufferGetWidth(buf),
                                                  CVPixelBufferGetHeight(buf), 0, &tex)
        return tex
    }

    public func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        view.setNeedsDisplay(view.bounds)
    }

    public func draw(in view: MTKView) {
        if debugLevel >= 1 {
            NSLog("4DV draw: drawable %.0fx%.0f, frameA %@, pass %@, drawable %@",
                  view.drawableSize.width, view.drawableSize.height, frameA == nil ? "nil" : "set",
                  view.currentRenderPassDescriptor == nil ? "nil" : "ok",
                  view.currentDrawable == nil ? "nil" : "ok")
        }
        guard let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
              let cmd = queue.makeCommandBuffer() else { return }
        encode(cmd, pass: pass, size: view.drawableSize)
        cmd.present(drawable)
        cmd.commit()
        if debugLevel >= 2 {
            view.framebufferOnly = false
            cmd.waitUntilCompleted()
            let tex = drawable.texture
            var px = [UInt8](repeating: 0, count: 4)
            if !tex.isFramebufferOnly {
                tex.getBytes(&px, bytesPerRow: tex.width * 4,
                             from: MTLRegionMake2D(tex.width / 2, tex.height / 4, 1, 1), mipmapLevel: 0)
            }
            NSLog("4DV drawable %dx%d fmt %d storage %d fbOnly %d pixel %@", tex.width, tex.height,
                  tex.pixelFormat.rawValue, tex.storageMode.rawValue, tex.isFramebufferOnly ? 1 : 0, px.description)
        }
    }

    /// Render the current frames into a new BGRA texture (for export and tests).
    public func renderOffscreen(width: Int, height: Int) -> MTLTexture? {
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width,
                                                            height: height, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]
        desc.storageMode = .shared
        guard let tex = device.makeTexture(descriptor: desc),
              let cmd = queue.makeCommandBuffer() else { return nil }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = tex
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        pass.colorAttachments[0].storeAction = .store
        encode(cmd, pass: pass, size: CGSize(width: width, height: height))
        cmd.commit()
        cmd.waitUntilCompleted()
        return tex
    }

    /// Encode the blend of the current frames into a render pass of the given size.
    private func encode(_ cmd: MTLCommandBuffer, pass: MTLRenderPassDescriptor, size: CGSize) {
        guard let enc = cmd.makeRenderCommandEncoder(descriptor: pass) else { return }
        if let a = frameA.flatMap(CVMetalTextureGetTexture),
           let b = (frameB ?? frameA).flatMap(CVMetalTextureGetTexture) {
            var scale = fitScale(size)
            var blend = (weight, Int32(linearBlend ? 1 : 0))
            enc.setRenderPipelineState(pipeline)
            enc.setVertexBytes(&scale, length: MemoryLayout<SIMD2<Float>>.size, index: 0)
            enc.setFragmentBytes(&blend, length: MemoryLayout<(Float, Int32)>.size, index: 0)
            enc.setFragmentTexture(a, index: 0)
            enc.setFragmentTexture(b, index: 1)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
        enc.endEncoding()
    }

    /// Quad scale in clip space that letterboxes the video into the drawable.
    private func fitScale(_ drawable: CGSize) -> SIMD2<Float> {
        guard drawable.width > 0, drawable.height > 0 else { return SIMD2(1, 1) }
        let view = drawable.width / drawable.height, video = videoSize.width / videoSize.height
        return view > video ? SIMD2(Float(video / view), 1) : SIMD2(1, Float(view / video))
    }
}
