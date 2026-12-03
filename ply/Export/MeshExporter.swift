import ModelIO
import simd
import Foundation

/// Exports an ARKit face mesh (vertices + triangle indices) to OBJ and STL via
/// Model I/O. Vertices are scaled from ARKit meters to millimeters so the model
/// imports at real-world size in a slicer.
enum MeshExporter {
    /// Write `<baseURL>.obj` and `<baseURL>.stl`. Returns the files written.
    @discardableResult
    static func export(vertices: [simd_float3],
                       indices: [Int16],
                       baseURL: URL) -> [URL] {
        guard !vertices.isEmpty, !indices.isEmpty else { return [] }

        // Packed float3 positions in millimeters.
        var positions = [Float]()
        positions.reserveCapacity(vertices.count * 3)
        for v in vertices {
            positions.append(v.x * 1000)
            positions.append(v.y * 1000)
            positions.append(v.z * 1000)
        }
        let idx = indices.map { UInt16(bitPattern: $0) }

        let allocator = MDLMeshBufferDataAllocator()
        let vertexBuffer = allocator.newBuffer(
            with: positions.withUnsafeBytes { Data($0) }, type: .vertex)
        let indexBuffer = allocator.newBuffer(
            with: idx.withUnsafeBytes { Data($0) }, type: .index)

        let submesh = MDLSubmesh(indexBuffer: indexBuffer,
                                 indexCount: idx.count,
                                 indexType: .uInt16,
                                 geometryType: .triangles,
                                 material: nil)

        let descriptor = MDLVertexDescriptor()
        descriptor.attributes[0] = MDLVertexAttribute(
            name: MDLVertexAttributePosition, format: .float3, offset: 0, bufferIndex: 0)
        descriptor.layouts[0] = MDLVertexBufferLayout(stride: MemoryLayout<Float>.size * 3)

        let mesh = MDLMesh(vertexBuffer: vertexBuffer,
                           vertexCount: vertices.count,
                           descriptor: descriptor,
                           submeshes: [submesh])
        mesh.addNormals(withAttributeNamed: MDLVertexAttributeNormal, creaseThreshold: 0.5)

        let asset = MDLAsset()
        asset.add(mesh)

        var written = [URL]()
        for ext in ["obj", "stl"] where MDLAsset.canExportFileExtension(ext) {
            let url = baseURL.appendingPathExtension(ext)
            do {
                try asset.export(to: url)
                written.append(url)
            } catch {
                // skip formats that fail; the other may still succeed
            }
        }
        return written
    }

    /// Export an STL from an already-millimeter mesh with Int32 indices
    /// (for the dense TrueDepth face mesh).
    @discardableResult
    static func exportSTL(verticesMM: [SIMD3<Float>], indices: [Int32], to url: URL) -> Bool {
        guard !verticesMM.isEmpty, !indices.isEmpty, MDLAsset.canExportFileExtension("stl") else { return false }
        var positions = [Float]()
        positions.reserveCapacity(verticesMM.count * 3)
        for v in verticesMM { positions.append(v.x); positions.append(v.y); positions.append(v.z) }
        let idx = indices.map { UInt32(bitPattern: $0) }

        let allocator = MDLMeshBufferDataAllocator()
        let vb = allocator.newBuffer(with: positions.withUnsafeBytes { Data($0) }, type: .vertex)
        let ib = allocator.newBuffer(with: idx.withUnsafeBytes { Data($0) }, type: .index)
        let submesh = MDLSubmesh(indexBuffer: ib, indexCount: idx.count, indexType: .uInt32,
                                 geometryType: .triangles, material: nil)
        let desc = MDLVertexDescriptor()
        desc.attributes[0] = MDLVertexAttribute(name: MDLVertexAttributePosition, format: .float3, offset: 0, bufferIndex: 0)
        desc.layouts[0] = MDLVertexBufferLayout(stride: MemoryLayout<Float>.size * 3)
        let mesh = MDLMesh(vertexBuffer: vb, vertexCount: verticesMM.count, descriptor: desc, submeshes: [submesh])
        mesh.addNormals(withAttributeNamed: MDLVertexAttributeNormal, creaseThreshold: 0.5)
        let asset = MDLAsset(); asset.add(mesh)
        do { try asset.export(to: url); return true } catch { return false }
    }

    /// Write a binary little-endian PLY mesh with per-vertex color (for viewing).
    static func writeColoredPLY(verticesMM: [SIMD3<Float>], colors: [SIMD3<UInt8>],
                                indices: [Int32], to url: URL) {
        let n = verticesMM.count
        let faceCount = indices.count / 3
        var header = "ply\nformat binary_little_endian 1.0\n"
        header += "comment ply dense TrueDepth face mesh; millimeters\n"
        header += "element vertex \(n)\n"
        header += "property float x\nproperty float y\nproperty float z\n"
        header += "property uchar red\nproperty uchar green\nproperty uchar blue\n"
        header += "element face \(faceCount)\n"
        header += "property list uchar int vertex_indices\nend_header\n"

        FileManager.default.createFile(atPath: url.path, contents: nil)
        guard let handle = try? FileHandle(forWritingTo: url) else { return }
        defer { try? handle.close() }
        try? handle.write(contentsOf: Data(header.utf8))

        var vdata = Data(capacity: n * 15)
        for i in 0..<n {
            var x = verticesMM[i].x, y = verticesMM[i].y, z = verticesMM[i].z
            withUnsafeBytes(of: &x) { vdata.append(contentsOf: $0) }
            withUnsafeBytes(of: &y) { vdata.append(contentsOf: $0) }
            withUnsafeBytes(of: &z) { vdata.append(contentsOf: $0) }
            vdata.append(colors[i].x); vdata.append(colors[i].y); vdata.append(colors[i].z)
        }
        try? handle.write(contentsOf: vdata)

        var fdata = Data(capacity: faceCount * 13)
        for f in 0..<faceCount {
            fdata.append(3)
            for k in 0..<3 {
                var vi = indices[f * 3 + k]
                withUnsafeBytes(of: &vi) { fdata.append(contentsOf: $0) }
            }
        }
        try? handle.write(contentsOf: fdata)
    }
}
