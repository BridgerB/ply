import simd

/// Applies per-keyframe drift corrections to the captured points and voxel-dedups
/// the result, so geometry that ARKit's loop-closure moved back into place merges
/// instead of appearing twice (e.g. a chair scanned before and after a loop).
enum DriftCorrect {
    static func correctedDeduped(points: UnsafePointer<Point>,
                                 count: Int,
                                 anchorIdx: [Int32],
                                 corrections: [simd_float4x4],
                                 voxel: Float) -> [Point] {
        var seen = Set<Int64>()
        seen.reserveCapacity(count)
        var out = [Point]()
        out.reserveCapacity(count)
        let inv = 1.0 / voxel

        for i in 0..<count {
            let p = points[i]
            var x = p.x, y = p.y, z = p.z

            let a = i < anchorIdx.count ? Int(anchorIdx[i]) : -1
            if a >= 0 && a < corrections.count {
                let w = corrections[a] * SIMD4<Float>(p.x, p.y, p.z, 1)
                x = w.x; y = w.y; z = w.z
            }

            let kx = Int64((x * inv).rounded(.down)) & 0x1FFFFF
            let ky = Int64((y * inv).rounded(.down)) & 0x1FFFFF
            let kz = Int64((z * inv).rounded(.down)) & 0x1FFFFF
            let key = (kx << 42) | (ky << 21) | kz
            if seen.insert(key).inserted {
                out.append(Point(x: x, y: y, z: z, color: p.color))
            }
        }
        return out
    }
}
