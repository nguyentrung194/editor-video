//
//  Shaders.metal
//  The compositor's per-layer draw and the final present blit.
//

#include <metal_stdlib>
#include <simd/simd.h>
#import "ShaderTypes.h"

using namespace metal;

struct RasterizerData {
    float4 position [[position]];
    float2 uv;
};

// A unit quad as a triangle strip: BL, BR, TL, TR in clip space.
constant float2 kQuad[4] = {
    float2(-1.0, -1.0),
    float2( 1.0, -1.0),
    float2(-1.0,  1.0),
    float2( 1.0,  1.0)
};

// Rec.709 luma weights — the sequence working space is linear-ish Rec.709.
constant float3 kLumaWeights = float3(0.2126, 0.7152, 0.0722);

// MARK: - Layer pass

vertex RasterizerData layerVertex(uint vertexID [[vertex_id]],
                                  constant VELayerUniforms &u [[buffer(VEBufferIndexUniforms)]])
{
    float2 corner = kQuad[vertexID];

    RasterizerData out;
    out.position = u.modelMatrix * float4(corner, 0.0, 1.0);

    // Clip space has +Y up, texture space has +V down, hence the Y flip.
    float2 unitUV = corner * float2(0.5, -0.5) + 0.5;
    out.uv = u.cropRect.xy + unitUV * u.cropRect.zw;
    return out;
}

static float3 applyGrade(float3 rgb, constant VELayerUniforms &u)
{
    // Exposure, in stops.
    rgb *= exp2(u.exposure);

    // Temperature/tint as a cheap channel rebalance. Good enough for a scrub
    // preview; a proper chromatic-adaptation matrix belongs in the grade panel.
    rgb.r *= 1.0 + u.temperature * 0.3;
    rgb.b *= 1.0 - u.temperature * 0.3;
    rgb.g *= 1.0 + u.tint * 0.3;

    // Lift / gamma / gain, in that order — lift raises the floor, gain scales
    // the ceiling, gamma bends what's between.
    rgb = rgb * u.gainRGB.rgb + u.liftRGB.rgb * (1.0 - rgb);
    rgb = pow(max(rgb, 0.0), 1.0 / max(u.gammaRGB.rgb, float3(0.001)));

    // Tonal-range pushes, masked by luminance so they stay in their lane.
    float luma = dot(rgb, kLumaWeights);
    float highlightMask = smoothstep(0.5, 1.0, luma);
    float shadowMask = 1.0 - smoothstep(0.0, 0.5, luma);
    rgb += u.highlights * highlightMask * 0.5;
    rgb += u.shadows * shadowMask * 0.5;

    // Contrast pivots on mid-grey.
    rgb = (rgb - 0.5) * (1.0 + u.contrast) + 0.5;

    // Saturation against the graded luma, so it doesn't shift brightness.
    float gradedLuma = dot(rgb, kLumaWeights);
    rgb = mix(float3(gradedLuma), rgb, 1.0 + u.saturation);

    return clamp(rgb, 0.0, 1.0);
}

fragment float4 layerFragment(RasterizerData in [[stage_in]],
                              constant VELayerUniforms &u [[buffer(VEBufferIndexUniforms)]],
                              texture2d<float> source [[texture(VETextureIndexSource)]])
{
    constexpr sampler bilinear(mag_filter::linear,
                               min_filter::linear,
                               mip_filter::linear,
                               address::clamp_to_edge);

    // Crop is applied by shrinking the sampled rect; anything the transform
    // pushes outside it must not bleed in from the clamped edge.
    if (any(in.uv < u.cropRect.xy) || any(in.uv > u.cropRect.xy + u.cropRect.zw)) {
        return float4(0.0);
    }

    float4 texel = source.sample(bilinear, in.uv);
    float3 graded = applyGrade(texel.rgb, u);
    float alpha = texel.a * u.opacity;

    // Premultiplied output — the blend states downstream assume it.
    return float4(graded * alpha, alpha);
}

// MARK: - Present pass

vertex RasterizerData presentVertex(uint vertexID [[vertex_id]],
                                    constant VEPresentUniforms &u [[buffer(VEBufferIndexUniforms)]])
{
    float2 corner = kQuad[vertexID];

    RasterizerData out;
    out.position = u.modelMatrix * float4(corner, 0.0, 1.0);
    out.uv = corner * float2(0.5, -0.5) + 0.5;
    return out;
}

fragment float4 presentFragment(RasterizerData in [[stage_in]],
                                texture2d<float> source [[texture(VETextureIndexSource)]])
{
    constexpr sampler bilinear(mag_filter::linear,
                               min_filter::linear,
                               address::clamp_to_edge);
    return source.sample(bilinear, in.uv);
}
