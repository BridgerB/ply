import ARKit
import AVFoundation
import CoreImage
import CoreVideo
import simd

/// Saves the raw data of one TrueDepth frame — depth map, color image, camera
/// intrinsics, and the camera→face-local transform — so multiple captures from
/// different angles can be fused into one complete face later.
enum FaceRawCapture {
    private static let ciContext = CIContext()

    /// Returns true if a usable frame (face tracked + depth present) was saved.
    @discardableResult
    static func save(_ frame: ARFrame, to folder: URL, index: Int) -> Bool {
        guard let raw = frame.capturedDepthData,
              let faceAnchor = frame.anchors.compactMap({ $0 as? ARFaceAnchor }).first else {
            return false
        }
        let depthData = raw.converting(toDepthDataType: kCVPixelFormatType_DepthFloat32)
        guard let calib = depthData.cameraCalibrationData else { return false }

        let dm = depthData.depthDataMap
        CVPixelBufferLockBaseAddress(dm, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(dm, .readOnly) }
        let w = CVPixelBufferGetWidth(dm), h = CVPixelBufferGetHeight(dm)
        guard let base = CVPixelBufferGetBaseAddress(dm) else { return false }
        let rowStride = CVPixelBufferGetBytesPerRow(dm) / MemoryLayout<Float32>.stride
        let dptr = base.assumingMemoryBound(to: Float32.self)

        // Tightly-packed float32 depth.
        var depthBytes = Data(count: w * h * MemoryLayout<Float32>.stride)
        depthBytes.withUnsafeMutableBytes { rawbuf in
            let o = rawbuf.bindMemory(to: Float32.self)
            for y in 0..<h { for x in 0..<w { o[y * w + x] = dptr[y * rowStride + x] } }
        }

        let prefix = String(format: "frame_%03d", index)
        let depthURL = folder.appendingPathComponent(prefix).appendingPathExtension("depth")
        let jpgURL = folder.appendingPathComponent(prefix).appendingPathExtension("jpg")
        let jsonURL = folder.appendingPathComponent(prefix).appendingPathExtension("json")

        try? depthBytes.write(to: depthURL)

        // Color (front camera image) as JPEG.
        let ci = CIImage(cvPixelBuffer: frame.capturedImage)
        if let jpg = ciContext.jpegRepresentation(of: ci, colorSpace: CGColorSpaceCreateDeviceRGB()) {
            try? jpg.write(to: jpgURL)
        }

        // Intrinsics scaled to the depth map.
        let K = calib.intrinsicMatrix
        let refW = Float(calib.intrinsicMatrixReferenceDimensions.width)
        let refH = Float(calib.intrinsicMatrixReferenceDimensions.height)
        let sx = Float(w) / refW, sy = Float(h) / refH

        // Camera → face-local (ARKit space): faceAnchor⁻¹ · camera.
        let M = simd_mul(faceAnchor.transform.inverse, frame.camera.transform)
        func flat(_ m: matrix_float4x4) -> [Float] {
            [m.columns.0.x, m.columns.0.y, m.columns.0.z, m.columns.0.w,
             m.columns.1.x, m.columns.1.y, m.columns.1.z, m.columns.1.w,
             m.columns.2.x, m.columns.2.y, m.columns.2.z, m.columns.2.w,
             m.columns.3.x, m.columns.3.y, m.columns.3.z, m.columns.3.w]
        }

        var meta = [String: Any]()
        meta["w"] = w
        meta["h"] = h
        meta["fx"] = K.columns.0.x * sx
        meta["fy"] = K.columns.1.y * sy
        meta["cx"] = K.columns.2.x * sx
        meta["cy"] = K.columns.2.y * sy
        meta["M"] = flat(M)
        if let data = try? JSONSerialization.data(withJSONObject: meta) {
            try? data.write(to: jsonURL)
        }
        return true
    }
}
