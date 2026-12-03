import Foundation

/// Reads a binary little-endian PLY written by `PLYWriter` back into `Point`s,
/// so an existing scan can be reloaded and continued.
enum PLYReader {
    /// Parse the vertex list (x,y,z float + r,g,b uchar = 15 bytes each).
    /// Returns nil if the header isn't the expected format.
    static func read(_ url: URL) -> [Point]? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> [Point]? in
            let bytes = raw.bindMemory(to: UInt8.self)
            let n = bytes.count

            // Locate "end_header\n".
            let needle = Array("end_header\n".utf8)
            var headerEnd = -1
            let limit = min(n, 8192)
            var i = 0
            while i <= limit - needle.count {
                var match = true
                for j in 0..<needle.count where bytes[i + j] != needle[j] { match = false; break }
                if match { headerEnd = i + needle.count; break }
                i += 1
            }
            guard headerEnd > 0 else { return nil }

            // Parse "element vertex N" from the header text.
            let headerText = String(decoding: raw[0..<headerEnd], as: UTF8.self)
            guard let range = headerText.range(of: "element vertex "),
                  let count = Int(headerText[range.upperBound...]
                    .prefix(while: { $0.isNumber })) else { return nil }

            let stride = 15
            guard headerEnd + count * stride <= n else { return nil }

            var points = [Point]()
            points.reserveCapacity(count)
            let base = raw.baseAddress!.advanced(by: headerEnd)
            for k in 0..<count {
                let o = base.advanced(by: k * stride)
                let x = o.loadUnaligned(fromByteOffset: 0, as: Float32.self)
                let y = o.loadUnaligned(fromByteOffset: 4, as: Float32.self)
                let z = o.loadUnaligned(fromByteOffset: 8, as: Float32.self)
                let r = o.load(fromByteOffset: 12, as: UInt8.self)
                let g = o.load(fromByteOffset: 13, as: UInt8.self)
                let b = o.load(fromByteOffset: 14, as: UInt8.self)
                let color = UInt32(r) | (UInt32(g) << 8) | (UInt32(b) << 16) | (0xFF << 24)
                points.append(Point(x: x, y: y, z: z, color: color))
            }
            return points
        }
    }
}
