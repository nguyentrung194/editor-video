import CoreGraphics
import CoreVideo
import Metal
import MetalKit
import simd

/// Draws a resolved frame.
///
/// Composites into an off-screen "program" texture at the sequence's own
/// resolution, then blits that to wherever it needs to go — a view's drawable
/// for preview, or a `CVPixelBuffer` for export. Both paths share the composite,
/// so what you see is what you render.
final class MetalCompositor {

    /// Buffer indices and texture slots — mirrors ShaderTypes.h.
    private enum Slot {
        static let uniforms = 0   // VEBufferIndexUniforms
        static let source = 0     // VETextureIndexSource
    }

    let context: MetalContext

    private(set) var programTexture: MTLTexture?
    private var programSize: CGSize = .zero

    init(context: MetalContext) {
        self.context = context
    }

    // MARK: - Composite

    /// Composites `layers` bottom-first into the program texture.
    ///
    /// `pixelBufferForLayer` is expected to return immediately — during playback
    /// it reads the decoder's cache and returns nil on a miss rather than
    /// blocking the render loop. A nil simply means that layer is skipped this frame.
    @discardableResult
    func composite(layers: [RenderLayer],
                   outputSize: CGSize,
                   in commandBuffer: MTLCommandBuffer,
                   pixelBufferForLayer: (RenderLayer) -> CVPixelBuffer?) -> MTLTexture? {
        guard let target = programTarget(size: outputSize) else { return nil }

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 1)
        pass.colorAttachments[0].storeAction = .store

        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else {
            return nil
        }
        encoder.label = "Composite"

        // CVMetalTexture wrappers must stay alive until the GPU is done reading.
        var retained: [CVMetalTexture] = []

        for layer in layers {
            guard let pixelBuffer = pixelBufferForLayer(layer) else { continue }
            guard let (cvTexture, texture) = context.makeTexture(from: pixelBuffer) else { continue }
            guard let pipeline = context.layerPipeline(for: layer.blendMode) else { continue }
            retained.append(cvTexture)

            // The encoded buffer can differ from the metadata size (rotation,
            // padded 4K), so trust the texture the decoder actually produced.
            var resolved = layer
            resolved.sourceSize = CGSize(width: texture.width, height: texture.height)
            var uniforms = VELayerUniforms.make(layer: resolved, outputSize: outputSize)

            encoder.setRenderPipelineState(pipeline)
            encoder.setVertexBytes(&uniforms,
                                   length: MemoryLayout<VELayerUniforms>.stride,
                                   index: Slot.uniforms)
            encoder.setFragmentBytes(&uniforms,
                                     length: MemoryLayout<VELayerUniforms>.stride,
                                     index: Slot.uniforms)
            encoder.setFragmentTexture(texture, index: Slot.source)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }

        encoder.endEncoding()

        if !retained.isEmpty {
            let hold = retained
            commandBuffer.addCompletedHandler { _ in
                // Capture only — holding the wrappers until the GPU signals
                // completion is the entire point.
                _ = hold
            }
        }

        return target
    }

    // MARK: - Present

    /// Draws the program texture into a view drawable, letterboxed and centred.
    func present(_ source: MTLTexture,
                 to descriptor: MTLRenderPassDescriptor,
                 viewSize: CGSize,
                 in commandBuffer: MTLCommandBuffer) {
        descriptor.colorAttachments[0].loadAction = .clear
        descriptor.colorAttachments[0].clearColor = MTLClearColorMake(0.06, 0.06, 0.07, 1)
        descriptor.colorAttachments[0].storeAction = .store

        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) else {
            return
        }
        encoder.label = "Present"

        var uniforms = VEPresentUniforms.make(
            contentSize: CGSize(width: source.width, height: source.height),
            viewSize: viewSize
        )
        encoder.setRenderPipelineState(context.presentPipeline)
        encoder.setVertexBytes(&uniforms,
                               length: MemoryLayout<VEPresentUniforms>.stride,
                               index: Slot.uniforms)
        encoder.setFragmentTexture(source, index: Slot.source)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        encoder.endEncoding()
    }

    /// Blits the program texture 1:1 into an 8-bit BGRA texture — the export path,
    /// where the destination is backed by a `CVPixelBuffer` from the writer's pool.
    func blit(_ source: MTLTexture,
              into destination: MTLTexture,
              in commandBuffer: MTLCommandBuffer) {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = destination
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 1)
        pass.colorAttachments[0].storeAction = .store

        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        encoder.label = "Export blit"

        // 1:1 — the composite is already at the output resolution.
        var uniforms = VEPresentUniforms()
        uniforms.modelMatrix = matrix_identity_float4x4

        encoder.setRenderPipelineState(context.presentPipeline)
        encoder.setVertexBytes(&uniforms,
                               length: MemoryLayout<VEPresentUniforms>.stride,
                               index: Slot.uniforms)
        encoder.setFragmentTexture(source, index: Slot.source)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        encoder.endEncoding()
    }

    // MARK: - Target management

    /// Reuses the program texture until the sequence resolution changes.
    private func programTarget(size: CGSize) -> MTLTexture? {
        let width = max(Int(size.width.rounded()), 1)
        let height = max(Int(size.height.rounded()), 1)

        if let existing = programTexture, existing.width == width, existing.height == height {
            return existing
        }
        programTexture = context.makeRenderTarget(width: width, height: height, label: "Program")
        programSize = CGSize(width: width, height: height)
        return programTexture
    }
}
