#include <metal_stdlib>
#include "ShaderTypes.h"

using namespace metal;

// Full-range BT.601 YCbCr -> RGB (ARKit capturedImage is full-range biplanar).
static inline float3 ycbcrToRGB(float y, float2 cbcr) {
    float cb = cbcr.x - 0.5;
    float cr = cbcr.y - 0.5;
    float r = y + 1.402 * cr;
    float g = y - 0.344136 * cb - 0.714136 * cr;
    float b = y + 1.772 * cb;
    return clamp(float3(r, g, b), 0.0, 1.0);
}

// ---------------------------------------------------------------------------
// Camera background: draws the live camera image behind the point cloud.
// A single full-screen triangle; the [0,1] view UV is mapped into image
// texture space by `uvTransform` (the inverted ARKit displayTransform).
// ---------------------------------------------------------------------------
struct BGVertexOut {
    float4 position [[position]];
    float2 uv;
};

vertex BGVertexOut cameraVertex(uint vid [[vertex_id]],
                                constant float3x3 &uvTransform [[buffer(0)]]) {
    // Oversized triangle covering the whole clip space.
    float2 pos[3] = { float2(-1.0, -3.0), float2(-1.0, 1.0), float2(3.0, 1.0) };
    float2 viewUV[3] = { float2(0.0, 2.0), float2(0.0, 0.0), float2(2.0, 0.0) };

    BGVertexOut out;
    out.position = float4(pos[vid], 0.0, 1.0);
    float3 t = uvTransform * float3(viewUV[vid], 1.0);
    out.uv = t.xy;
    return out;
}

fragment float4 cameraFragment(BGVertexOut in [[stage_in]],
                               texture2d<float> yTex [[texture(0)]],
                               texture2d<float> cbcrTex [[texture(1)]]) {
    constexpr sampler s(coord::normalized, filter::linear, address::clamp_to_edge);
    float y = yTex.sample(s, in.uv).r;
    float2 cbcr = cbcrTex.sample(s, in.uv).rg;
    return float4(ycbcrToRGB(y, cbcr), 1.0);
}

// ---------------------------------------------------------------------------
// Unproject compute kernel: one thread per LiDAR depth pixel. Gates on
// confidence and depth range, unprojects to ARKit world space, samples the
// camera color, and appends surviving points to a compacted output buffer.
// ---------------------------------------------------------------------------
kernel void unprojectKernel(uint2 gid [[thread_position_in_grid]],
                            constant PointUniforms &u [[buffer(0)]],
                            device Point *outPoints [[buffer(1)]],
                            device atomic_uint *outCount [[buffer(2)]],
                            texture2d<float, access::read> depthTex [[texture(0)]],
                            texture2d<uint, access::read> confTex [[texture(1)]],
                            texture2d<float> yTex [[texture(2)]],
                            texture2d<float> cbcrTex [[texture(3)]]) {
    uint dw = uint(u.depthResolution.x);
    uint dh = uint(u.depthResolution.y);
    if (gid.x >= dw || gid.y >= dh) { return; }

    uint conf = confTex.read(gid).r;              // 0 = low, 1 = medium, 2 = high
    if (conf < u.confidenceThreshold) { return; }

    float depth = depthTex.read(gid).r;           // meters
    if (depth < u.minDepth || depth > u.maxDepth) { return; }

    // Flying-pixel rejection: samples that sit on a depth discontinuity
    // (an object silhouette against a far wall) get interpolated into empty
    // space and show up as "snow". Reject any pixel whose 4-neighbors jump by
    // more than a fraction of the distance.
    uint xm = gid.x > 0 ? gid.x - 1 : gid.x;
    uint xp = gid.x < dw - 1 ? gid.x + 1 : gid.x;
    uint ym = gid.y > 0 ? gid.y - 1 : gid.y;
    uint yp = gid.y < dh - 1 ? gid.y + 1 : gid.y;
    float dl = depthTex.read(uint2(xm, gid.y)).r;
    float dr = depthTex.read(uint2(xp, gid.y)).r;
    float du = depthTex.read(uint2(gid.x, ym)).r;
    float dd = depthTex.read(uint2(gid.x, yp)).r;
    float maxDiff = max(max(abs(depth - dl), abs(depth - dr)),
                        max(abs(depth - du), abs(depth - dd)));
    if (maxDiff > depth * u.edgeThreshold) { return; }

    // Depth pixel center -> camera-image pixel (intrinsics live at image res).
    float2 imgPx = (float2(gid) + 0.5) * (u.cameraResolution / u.depthResolution);

    float3 local = (u.intrinsicsInverse * float3(imgPx, 1.0)) * depth;
    float4 world = u.localToWorld * float4(local, 1.0);
    world /= world.w;

    // Per-point color, sampled from the camera image at the same location.
    float2 uv = imgPx / u.cameraResolution;
    constexpr sampler s(coord::normalized, filter::linear, address::clamp_to_edge);
    float yv = yTex.sample(s, uv).r;
    float2 cbcr = cbcrTex.sample(s, uv).rg;
    float3 rgb = ycbcrToRGB(yv, cbcr);
    uint3 c = uint3(saturate(rgb) * 255.0);
    uint packed = c.x | (c.y << 8) | (c.z << 16) | (0xFFu << 24);

    uint idx = atomic_fetch_add_explicit(outCount, 1u, memory_order_relaxed);
    outPoints[idx].x = world.x;
    outPoints[idx].y = world.y;
    outPoints[idx].z = world.z;
    outPoints[idx].color = packed;
}

// ---------------------------------------------------------------------------
// Point-cloud render: draw the accumulated world-space points as round dots.
// ---------------------------------------------------------------------------
struct PointVertexOut {
    float4 position [[position]];
    float pointSize [[point_size]];
    float4 color;
};

vertex PointVertexOut pointVertex(uint vid [[vertex_id]],
                                  constant Point *points [[buffer(0)]],
                                  constant RenderUniforms &u [[buffer(1)]]) {
    Point p = points[vid];
    PointVertexOut out;
    out.position = u.viewProjection * float4(p.x, p.y, p.z, 1.0);
    out.pointSize = u.pointSize;
    uint col = p.color;
    out.color = float4(float(col & 0xFF),
                       float((col >> 8) & 0xFF),
                       float((col >> 16) & 0xFF),
                       255.0) / 255.0;
    return out;
}

fragment float4 pointFragment(PointVertexOut in [[stage_in]],
                              float2 pc [[point_coord]]) {
    if (length(pc - float2(0.5)) > 0.5) { discard_fragment(); }
    return in.color;
}
