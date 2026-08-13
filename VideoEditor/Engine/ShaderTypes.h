//
//  ShaderTypes.h
//  Types shared between Swift and the Metal shading language.
//
//  Field order is chosen so every member lands on its natural alignment with
//  no implicit padding: the 16-byte-aligned vectors come first, then scalars.
//  Keep it that way — a silent layout drift here shows up as garbled color.
//

#ifndef ShaderTypes_h
#define ShaderTypes_h

#include <simd/simd.h>

typedef enum VEBufferIndex {
    VEBufferIndexUniforms = 0
} VEBufferIndex;

typedef enum VETextureIndex {
    VETextureIndexSource = 0
} VETextureIndex;

typedef enum VEBlendMode {
    VEBlendModeNormal   = 0,
    VEBlendModeAdd      = 1,
    VEBlendModeMultiply = 2,
    VEBlendModeScreen   = 3
} VEBlendMode;

/// Everything the compositor needs to draw one layer of one frame.
typedef struct {
    matrix_float4x4 modelMatrix;  ///< unit quad -> clip space
    vector_float4   cropRect;     ///< x, y, w, h in source UV space
    vector_float4   liftRGB;      ///< .xyz used
    vector_float4   gammaRGB;     ///< .xyz used
    vector_float4   gainRGB;      ///< .xyz used

    float opacity;
    float exposure;     ///< stops
    float contrast;     ///< -1 ... 1, pivots on 0.5
    float saturation;   ///< -1 ... 1
    float temperature;  ///< -1 (cool) ... 1 (warm)
    float tint;         ///< -1 (magenta) ... 1 (green)
    float highlights;   ///< -1 ... 1
    float shadows;      ///< -1 ... 1

    int   blendMode;
    float _pad0;
    float _pad1;
    float _pad2;
} VELayerUniforms;

/// Uniforms for the final letterboxed blit of the program texture to a drawable.
typedef struct {
    matrix_float4x4 modelMatrix;
} VEPresentUniforms;

#endif /* ShaderTypes_h */
