import Foundation

/// Streams the accumulated points to a binary little-endian PLY file. ARM64 is
/// little-endian, so raw float/uchar bytes are already in the right order.
/// The header's vertex count is known up front (points are all in memory), so
/// no rewind is needed. Body is flushed in chunks to bound peak memory.
enum PLYWriter {
    /// Write `count` points from `points` to `url`. Returns after the file is
    /// fully written. Runs synchronously; call off the main thread.
    static func write(points: UnsafePointer<Point>,
                      count: Int,
                      to url: URL,
                      name: String,
                      kind: String,
                      voxelSize: Float,
                      confidence: Int,
                      createdAt: Date) throws {
        let iso = ISO8601DateFormatter().string(from: createdAt)
        let header = """
        ply
        format binary_little_endian 1.0
        comment ARKit world space: meters, right-handed, +Y up, gravity-aligned, origin at session start
        comment app ply LiDAR scanner; name \(name); kind \(kind); voxel \(voxelSize)m; confidence >= \(confidence)
        comment created \(iso)
        element vertex \(count)
        property float x
        property float y
        property float z
        property uchar red
        property uchar green
        property uchar blue
        end_header

        """

        FileManager.default.createFile(atPath: url.path, contents: nil)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }

        try handle.write(contentsOf: Data(header.utf8))

        // 15 bytes/point on disk: 3 float (12) + 3 uchar (3).
        let flushEvery = 65_536
        var chunk = Data(capacity: flushEvery * 15)
        for i in 0..<count {
            let p = points[i]
            var x = p.x, y = p.y, z = p.z
            withUnsafeBytes(of: &x) { chunk.append(contentsOf: $0) }
            withUnsafeBytes(of: &y) { chunk.append(contentsOf: $0) }
            withUnsafeBytes(of: &z) { chunk.append(contentsOf: $0) }
            let c = p.color
            chunk.append(UInt8(c & 0xFF))
            chunk.append(UInt8((c >> 8) & 0xFF))
            chunk.append(UInt8((c >> 16) & 0xFF))
            if chunk.count >= flushEvery * 15 {
                try handle.write(contentsOf: chunk)
                chunk.removeAll(keepingCapacity: true)
            }
        }
        if !chunk.isEmpty {
            try handle.write(contentsOf: chunk)
        }
    }
}
