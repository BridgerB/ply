import ARKit
import AVFoundation
import CoreVideo
import simd

/// Builds a dense, real-scale face mesh from a single TrueDepth frame — the
/// actual measured surface (asymmetric, detailed), not ARKit's smoothed
/// morphable template. Depth pixels become vertices; neighboring pixels are
/// connected into triangles (skipping depth discontinuities), with per-vertex
/// color sampled from the front camera image.
enum FaceDepthMesher {
    struct Mesh {
        var vertices: [SIMD3<Float>]   // millimeters, centered
        var colors: [SIMD3<UInt8>]
        var indices: [Int32]
    }

    /// Keep depth samples in this metric range (meters) — isolates the face
    /// from the background and from the chest/shoulders.
    static let minDepth: Float = 0.12
    static let maxDepth: Float = 0.42
    /// Max depth jump between neighbors to connect them (meters). Generous
    /// enough to bridge the nose/nostrils instead of leaving a hole.
    static let edgeJump: Float = 0.03

    static func make(from frame: ARFrame) -> Mesh? {
        guard let raw = frame.capturedDepthData else { return nil }
        let depthData = raw.converting(toDepthDataType: kCVPixelFormatType_DepthFloat32)
        guard let calib = depthData.cameraCalibrationData else { return nil }

        let depthMap = depthData.depthDataMap
        CVPixelBufferLockBaseAddress(depthMap, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(depthMap, .readOnly) }
        let w = CVPixelBufferGetWidth(depthMap)
        let h = CVPixelBufferGetHeight(depthMap)
        guard let base = CVPixelBufferGetBaseAddress(depthMap) else { return nil }
        let rowStride = CVPixelBufferGetBytesPerRow(depthMap) / MemoryLayout<Float32>.stride
        let depth = base.assumingMemoryBound(to: Float32.self)

        // Intrinsics scaled from their reference dimensions to the depth map.
        let K = calib.intrinsicMatrix
        let refW = Float(calib.intrinsicMatrixReferenceDimensions.width)
        let refH = Float(calib.intrinsicMatrixReferenceDimensions.height)
        let sx = Float(w) / refW, sy = Float(h) / refH
        let fx = K.columns.0.x * sx, fy = K.columns.1.y * sy
        let cx = K.columns.2.x * sx, cy = K.columns.2.y * sy

        // Color source (front camera YCbCr).
        let image = frame.capturedImage
        CVPixelBufferLockBaseAddress(image, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
        let iw = CVPixelBufferGetWidth(image)
        let ih = CVPixelBufferGetHeight(image)
        let yBase = CVPixelBufferGetBaseAddressOfPlane(image, 0)
        let cbcrBase = CVPixelBufferGetBaseAddressOfPlane(image, 1)
        let yStride = CVPixelBufferGetBytesPerRowOfPlane(image, 0)
        let cbcrStride = CVPixelBufferGetBytesPerRowOfPlane(image, 1)

        func colorAt(_ px: Int, _ py: Int) -> SIMD3<UInt8> {
            guard let yBase, let cbcrBase, iw > 0, ih > 0 else { return SIMD3(180, 180, 180) }
            let ix = min(max(px * iw / w, 0), iw - 1)
            let iy = min(max(py * ih / h, 0), ih - 1)
            let y = Float((yBase + iy * yStride).load(fromByteOffset: ix, as: UInt8.self))
            let cbcrPtr = (cbcrBase + (iy / 2) * cbcrStride).advanced(by: (ix / 2) * 2)
            let cb = Float(cbcrPtr.load(fromByteOffset: 0, as: UInt8.self)) - 128
            let cr = Float(cbcrPtr.load(fromByteOffset: 1, as: UInt8.self)) - 128
            let r = y + 1.402 * cr
            let g = y - 0.344 * cb - 0.714 * cr
            let b = y + 1.772 * cb
            func c(_ v: Float) -> UInt8 { UInt8(min(255, max(0, v))) }
            return SIMD3(c(r), c(g), c(b))
        }

        // Build vertices + a pixel->vertex index grid.
        var verts = [SIMD3<Float>]()
        var cols = [SIMD3<UInt8>]()
        var grid = [Int32](repeating: -1, count: w * h)
        var pdepth = [Float](repeating: 0, count: w * h)

        for y in 0..<h {
            for x in 0..<w {
                let d = depth[y * rowStride + x]
                guard d >= minDepth && d <= maxDepth else { continue }
                let X = (Float(x) - cx) * d / fx
                let Y = (Float(y) - cy) * d / fy
                grid[y * w + x] = Int32(verts.count)
                pdepth[y * w + x] = d
                // Rotate 90° so the face is upright in portrait (sensor is native
                // landscape): (X, Y) -> (Y, -X).
                verts.append(SIMD3(Y, -X, d))
                cols.append(colorAt(x, y))
            }
        }
        guard verts.count > 500 else { return nil }

        // Connect neighbors into triangles, skipping depth discontinuities.
        var indices = [Int32]()
        for y in 0..<(h - 1) {
            for x in 0..<(w - 1) {
                let i00 = grid[y * w + x], i10 = grid[y * w + x + 1]
                let i01 = grid[(y + 1) * w + x], i11 = grid[(y + 1) * w + x + 1]
                if i00 < 0 || i10 < 0 || i01 < 0 || i11 < 0 { continue }
                let d00 = pdepth[y * w + x], d10 = pdepth[y * w + x + 1]
                let d01 = pdepth[(y + 1) * w + x], d11 = pdepth[(y + 1) * w + x + 1]
                let dmax = max(max(d00, d10), max(d01, d11))
                let dmin = min(min(d00, d10), min(d01, d11))
                if dmax - dmin > edgeJump { continue }
                indices.append(contentsOf: [i00, i10, i11])
                indices.append(contentsOf: [i00, i11, i01])
            }
        }

        // Center and scale meters -> millimeters.
        var centroid = SIMD3<Float>(repeating: 0)
        for v in verts { centroid += v }
        centroid /= Float(verts.count)
        for i in verts.indices { verts[i] = (verts[i] - centroid) * 1000 }

        return Mesh(vertices: verts, colors: cols, indices: indices)
    }
}
