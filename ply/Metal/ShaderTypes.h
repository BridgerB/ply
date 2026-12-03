#ifndef ShaderTypes_h
#define ShaderTypes_h

#include <simd/simd.h>

// One accumulated point: world-space position (plain floats, no SIMD padding
// so the struct is a tight 16 bytes) + packed RGBA color in a uint
// (0xAABBGGRR little-endian: R in the low byte). Layout is identical in
// Metal, where the matching struct uses `float x,y,z; uint color;`.
typedef struct {
    float x;
    float y;
    float z;
    unsigned int color;
} Point;

// Uniforms handed to the unproject compute kernel each processed frame.
typedef struct {
    matrix_float4x4 localToWorld;       // camera-local metric point -> ARKit world
    matrix_float3x3 intrinsicsInverse;  // inverse camera intrinsics, at image resolution
    vector_float2 cameraResolution;     // capturedImage pixel size (e.g. 1920x1440)
    vector_float2 depthResolution;      // depthMap pixel size (256x192)
    unsigned int confidenceThreshold;   // minimum ARConfidenceLevel (0/1/2)
    float minDepth;                     // reject samples nearer than this (meters)
    float maxDepth;                     // reject samples farther than this (meters)
    float edgeThreshold;                // reject if neighbor depth jumps > depth*this (flying pixels)
} PointUniforms;

// Uniforms for the point-cloud render pass.
typedef struct {
    matrix_float4x4 viewProjection;     // world -> clip
    float pointSize;                    // rasterized point size in pixels
} RenderUniforms;

#endif /* ShaderTypes_h */
