import Foundation

/// A saved scan: the `.ply` file plus lightweight metadata read from its `.json`
/// sidecar (falling back to filesystem attributes when the sidecar is missing).
struct ScanFile: Identifiable, Hashable {
    let url: URL

    var id: URL { url }

    var sidecarURL: URL {
        url.deletingPathExtension().appendingPathExtension("json")
    }

    /// Saved ARKit world map for relocalizing to continue this scan.
    var worldMapURL: URL {
        url.deletingPathExtension().appendingPathExtension("worldmap")
    }

    var hasWorldMap: Bool {
        FileManager.default.fileExists(atPath: worldMapURL.path)
    }

    /// True for a mesh/model (.stl/.obj/.usdz) vs a point cloud (.ply).
    var isMesh: Bool {
        ["stl", "obj", "usdz"].contains(url.pathExtension.lowercased())
    }

    /// Unit for the count shown in the list/detail.
    var countUnit: String {
        switch url.pathExtension.lowercased() {
        case "ply": return "points"
        case "usdz": return "photos"
        default: return "verts"
        }
    }

    /// Companion files that travel with this scan (move/delete together).
    var companionURLs: [URL] {
        let base = url.deletingPathExtension()
        return [
            sidecarURL,
            worldMapURL,
            base.appendingPathExtension("obj"),
            base.appendingPathExtension("stl"),
            base.appendingPathExtension("usdz"),
        ].filter { $0 != url }
    }

    var name: String {
        url.deletingPathExtension().lastPathComponent
    }

    var metadata: ScanMetadata? {
        guard let data = try? Data(contentsOf: sidecarURL) else { return nil }
        return try? JSONDecoder().decode(ScanMetadata.self, from: data)
    }

    var date: Date {
        if let created = metadata?.createdAt { return created }
        let values = try? url.resourceValues(forKeys: [.contentModificationDateKey])
        return values?.contentModificationDate ?? .distantPast
    }

    var pointCount: Int {
        metadata?.pointCount ?? 0
    }

    var fileSize: Int {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey])
        return values?.fileSize ?? 0
    }

    var fileSizeString: String {
        ByteCountFormatter.string(fromByteCount: Int64(fileSize), countStyle: .file)
    }
}
