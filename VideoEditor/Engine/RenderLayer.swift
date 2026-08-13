import CoreGraphics
import Foundation
import simd

/// One layer of one composited frame, fully resolved — no timeline lookups
/// remain by the time the compositor sees this.
struct RenderLayer {
    var clipID: UUID
    var mediaID: UUID
    /// Frame index in the source media's own rate.
    var sourceFrame: Int64
    var sourceRate: FrameRate
    /// Encoded size of the source, used to compute the fit-to-frame scale.
    var sourceSize: CGSize

    var opacity: Double
    var blendMode: BlendMode
    var transform: Transform2D
    var color: ColorGrade
}

/// A stretch of audio that should be sounding at a given moment.
struct AudioSegment {
    var clipID: UUID
    var mediaID: UUID
    /// Where the clip sits on the timeline.
    var timelineRange: Range<Int64>
    /// Seconds into the source file that `timelineRange.lowerBound` maps to.
    var sourceStartSeconds: Double
    var speed: Double
    var gain: Double
    var pan: Double
}

extension VELayerUniforms {

    /// Builds the GPU uniforms for a layer against a given output format.
    ///
    /// The model matrix maps the unit quad to clip space through, in order:
    /// fit-to-frame, user scale, anchor offset, rotation, then position.
    /// Rotation is composed in pixel space, not clip space, so a rotated layer
    /// on a non-square frame doesn't shear.
    static func make(layer: RenderLayer, outputSize: CGSize) -> VELayerUniforms {
        var u = VELayerUniforms()

        let outW = max(Double(outputSize.width), 1)
        let outH = max(Double(outputSize.height), 1)

        let t = layer.transform
        let cropW = max(1 - t.cropLeft - t.cropRight, 0.0001)
        let cropH = max(1 - t.cropTop - t.cropBottom, 0.0001)

        u.cropRect = SIMD4<Float>(Float(t.cropLeft), Float(t.cropTop),
                                  Float(cropW), Float(cropH))

        // Visible source dimensions after cropping.
        let srcW = max(Double(layer.sourceSize.width) * cropW, 1)
        let srcH = max(Double(layer.sourceSize.height) * cropH, 1)
        let srcAspect = srcW / srcH
        let outAspect = outW / outH

        // Fit inside the output frame, preserving the source's aspect ratio.
        var w: Double, h: Double
        if srcAspect > outAspect {
            w = outW
            h = outW / srcAspect
        } else {
            h = outH
            w = outH * srcAspect
        }
        w *= t.scaleX
        h *= t.scaleY

        // Pixel space, origin at frame centre, +Y up.
        let scale = simd_float4x4(diagonal: SIMD4<Float>(Float(w / 2), Float(h / 2), 1, 1))
        let anchor = translation(Float(-t.anchorX * w), Float(-t.anchorY * h))
        let radians = Float(-t.rotation * .pi / 180)  // model is clockwise-positive
        let rotate = rotationZ(radians)
        let position = translation(Float(t.positionX * outW), Float(t.positionY * outH))
        // Pixel space -> clip space.
        let toClip = simd_float4x4(diagonal: SIMD4<Float>(Float(2 / outW), Float(2 / outH), 1, 1))

        u.modelMatrix = toClip * position * rotate * anchor * scale

        u.opacity = Float(min(max(layer.opacity, 0), 1))
        u.blendMode = layer.blendMode.shaderValue

        let c = layer.color
        u.exposure = Float(c.exposure)
        u.contrast = Float(c.contrast)
        u.saturation = Float(c.saturation)
        u.temperature = Float(c.temperature)
        u.tint = Float(c.tint)
        u.highlights = Float(c.highlights)
        u.shadows = Float(c.shadows)
        u.liftRGB = SIMD4<Float>(Float(c.liftR), Float(c.liftG), Float(c.liftB), 0)
        u.gammaRGB = SIMD4<Float>(Float(c.gammaR), Float(c.gammaG), Float(c.gammaB), 1)
        u.gainRGB = SIMD4<Float>(Float(c.gainR), Float(c.gainG), Float(c.gainB), 1)

        return u
    }
}

extension VEPresentUniforms {
    /// Letterboxes `contentSize` inside `viewSize`, centred, never cropping.
    static func make(contentSize: CGSize, viewSize: CGSize) -> VEPresentUniforms {
        var u = VEPresentUniforms()
        let contentAspect = Double(contentSize.width) / max(Double(contentSize.height), 1)
        let viewAspect = Double(viewSize.width) / max(Double(viewSize.height), 1)

        var sx: Double = 1, sy: Double = 1
        if contentAspect > viewAspect {
            sy = viewAspect / contentAspect   // pillar the top and bottom
        } else {
            sx = contentAspect / viewAspect   // pillar the sides
        }
        u.modelMatrix = simd_float4x4(diagonal: SIMD4<Float>(Float(sx), Float(sy), 1, 1))
        return u
    }
}

// MARK: - Matrix helpers

private func translation(_ x: Float, _ y: Float) -> simd_float4x4 {
    var m = matrix_identity_float4x4
    m.columns.3 = SIMD4<Float>(x, y, 0, 1)
    return m
}

private func rotationZ(_ radians: Float) -> simd_float4x4 {
    let c = cos(radians), s = sin(radians)
    return simd_float4x4(columns: (
        SIMD4<Float>( c, s, 0, 0),
        SIMD4<Float>(-s, c, 0, 0),
        SIMD4<Float>( 0, 0, 1, 0),
        SIMD4<Float>( 0, 0, 0, 1)
    ))
}
