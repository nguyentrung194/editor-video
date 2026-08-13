import CoreVideo
import Metal
import MetalKit

/// Process-wide Metal objects: device, queue, library, pipeline states, and the
/// CoreVideo texture cache that turns decoded `CVPixelBuffer`s into textures
/// without a copy.
///
/// One instance is shared by the preview and the exporter so a graded frame on
/// screen and the same frame in a file go through identical pipeline state.
final class MetalContext {
    let device: MTLDevice
    let commandQueue: MTLCommandQueue
    let library: MTLLibrary
    let textureCache: CVMetalTextureCache

    /// One pipeline per blend mode — the mode is fixed function, not a branch
    /// in the fragment shader.
    private var layerPipelines: [BlendMode: MTLRenderPipelineState] = [:]
    private(set) var presentPipeline: MTLRenderPipelineState!

    /// The compositor's working format. 16-bit float keeps headroom for grades
    /// that push above 1.0 before the final clamp.
    static let workingPixelFormat: MTLPixelFormat = .rgba16Float

    enum SetupError: LocalizedError {
        case noDevice
        case noQueue
        case noLibrary(Error?)
        case noTextureCache(CVReturn)
        case pipeline(Error)

        var errorDescription: String? {
            switch self {
            case .noDevice:            return "No Metal device is available on this Mac."
            case .noQueue:             return "Could not create a Metal command queue."
            case .noLibrary(let e):    return "Could not load the shader library. \(e?.localizedDescription ?? "")"
            case .noTextureCache(let s): return "Could not create the CoreVideo texture cache (status \(s))."
            case .pipeline(let e):     return "Could not build a render pipeline: \(e.localizedDescription)"
            }
        }
    }

    static let shared: MetalContext? = {
        do { return try MetalContext() }
        catch {
            NSLog("[VideoEditor] Metal setup failed: \(error.localizedDescription)")
            return nil
        }
    }()

    init() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw SetupError.noDevice }
        self.device = device

        guard let queue = device.makeCommandQueue() else { throw SetupError.noQueue }
        queue.label = "com.trung.videoeditor.render"
        self.commandQueue = queue

        do {
            self.library = try device.makeDefaultLibrary(bundle: .main)
        } catch {
            throw SetupError.noLibrary(error)
        }

        var cache: CVMetalTextureCache?
        let status = CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &cache)
        guard status == kCVReturnSuccess, let cache else {
            throw SetupError.noTextureCache(status)
        }
        self.textureCache = cache

        try buildPipelines()
    }

    // MARK: - Pipelines

    private func buildPipelines() throws {
        guard let layerVertex = library.makeFunction(name: "layerVertex"),
              let layerFragment = library.makeFunction(name: "layerFragment"),
              let presentVertex = library.makeFunction(name: "presentVertex"),
              let presentFragment = library.makeFunction(name: "presentFragment") else {
            throw SetupError.noLibrary(nil)
        }

        for mode in BlendMode.allCases {
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.label = "Layer (\(mode.displayName))"
            descriptor.vertexFunction = layerVertex
            descriptor.fragmentFunction = layerFragment

            let attachment = descriptor.colorAttachments[0]!
            attachment.pixelFormat = MetalContext.workingPixelFormat
            attachment.isBlendingEnabled = true
            attachment.rgbBlendOperation = .add
            attachment.alphaBlendOperation = .add
            configureBlend(attachment, for: mode)

            do {
                layerPipelines[mode] = try device.makeRenderPipelineState(descriptor: descriptor)
            } catch {
                throw SetupError.pipeline(error)
            }
        }

        let present = MTLRenderPipelineDescriptor()
        present.label = "Present"
        present.vertexFunction = presentVertex
        present.fragmentFunction = presentFragment
        present.colorAttachments[0].pixelFormat = .bgra8Unorm
        do {
            presentPipeline = try device.makeRenderPipelineState(descriptor: present)
        } catch {
            throw SetupError.pipeline(error)
        }
    }

    /// Fragment output is premultiplied, so "normal" is `one / oneMinusSourceAlpha`
    /// rather than the `sourceAlpha`-weighted form used for straight alpha.
    private func configureBlend(_ attachment: MTLRenderPipelineColorAttachmentDescriptor,
                                for mode: BlendMode) {
        switch mode {
        case .normal:
            attachment.sourceRGBBlendFactor = .one
            attachment.destinationRGBBlendFactor = .oneMinusSourceAlpha
        case .add:
            attachment.sourceRGBBlendFactor = .one
            attachment.destinationRGBBlendFactor = .one
        case .multiply:
            attachment.sourceRGBBlendFactor = .destinationColor
            attachment.destinationRGBBlendFactor = .oneMinusSourceAlpha
        case .screen:
            attachment.sourceRGBBlendFactor = .one
            attachment.destinationRGBBlendFactor = .oneMinusSourceColor
        }
        attachment.sourceAlphaBlendFactor = .one
        attachment.destinationAlphaBlendFactor = .oneMinusSourceAlpha
    }

    func layerPipeline(for mode: BlendMode) -> MTLRenderPipelineState? {
        layerPipelines[mode]
    }

    // MARK: - Textures

    /// Wraps a decoded pixel buffer as a Metal texture. No copy — the texture
    /// aliases the IOSurface the decoder wrote into.
    ///
    /// The returned `CVMetalTexture` must outlive the command buffer that reads
    /// it, so callers hold it until the GPU signals completion.
    func makeTexture(from pixelBuffer: CVPixelBuffer) -> (CVMetalTexture, MTLTexture)? {
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)

        var cvTexture: CVMetalTexture?
        let status = CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault,
            textureCache,
            pixelBuffer,
            nil,
            .bgra8Unorm,
            width,
            height,
            0,
            &cvTexture
        )

        guard status == kCVReturnSuccess,
              let cvTexture,
              let texture = CVMetalTextureGetTexture(cvTexture) else { return nil }
        return (cvTexture, texture)
    }

    func makeRenderTarget(width: Int, height: Int, label: String) -> MTLTexture? {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: MetalContext.workingPixelFormat,
            width: max(width, 1),
            height: max(height, 1),
            mipmapped: false
        )
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .private
        let texture = device.makeTexture(descriptor: descriptor)
        texture?.label = label
        return texture
    }

    /// Flushes cached textures whose backing buffers have been recycled.
    /// Cheap, and called once per rendered frame.
    func flushTextureCache() {
        CVMetalTextureCacheFlush(textureCache, 0)
    }
}
