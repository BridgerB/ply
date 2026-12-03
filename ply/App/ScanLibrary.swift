import Foundation
import Observation

/// The saved-scan library. Enumerates `*.ply` files (and their `.json` sidecars)
/// in the app's Documents directory and exposes them to the UI.
@Observable
final class ScanLibrary {
    private(set) var scans: [ScanFile] = []

    var documentsURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    init() {
        reload()
    }

    func reload() {
        let fm = FileManager.default
        let urls = (try? fm.contentsOfDirectory(
            at: documentsURL,
            includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey],
            options: [.skipsHiddenFiles])) ?? []

        // List point clouds (.ply), face meshes (.stl), and head models (.usdz),
        // one row per scan. When a base name has several (e.g. a face export
        // writes both .ply and .stl), show the most viewable: ply > usdz > stl.
        let candidates = urls.filter { ["ply", "stl", "usdz"].contains($0.pathExtension.lowercased()) }
        let priority = ["ply": 0, "usdz": 1, "stl": 2]
        var byBase: [String: URL] = [:]
        for url in candidates {
            let base = url.deletingPathExtension().lastPathComponent
            if let existing = byBase[base] {
                let a = priority[url.pathExtension.lowercased()] ?? 9
                let b = priority[existing.pathExtension.lowercased()] ?? 9
                if a < b { byBase[base] = url }
            } else {
                byBase[base] = url
            }
        }
        scans = byBase.values
            .map { ScanFile(url: $0) }
            .sorted { $0.date > $1.date }
    }

    /// Called after a scan finishes writing, so the new file appears immediately.
    func add(_ url: URL) {
        reload()
    }

    func rename(_ scan: ScanFile, to newName: String) {
        let fm = FileManager.default
        let base = newName.replacingOccurrences(of: "/", with: "-")
        let dst = documentsURL.appendingPathComponent(base)

        // Move the main file plus every existing companion, keeping extensions.
        let mainExt = scan.url.pathExtension
        try? fm.moveItem(at: scan.url, to: dst.appendingPathExtension(mainExt))
        for companion in scan.companionURLs where fm.fileExists(atPath: companion.path) {
            try? fm.moveItem(at: companion, to: dst.appendingPathExtension(companion.pathExtension))
        }
        reload()
    }

    func delete(_ scan: ScanFile) {
        let fm = FileManager.default
        try? fm.removeItem(at: scan.url)
        for companion in scan.companionURLs { try? fm.removeItem(at: companion) }
        reload()
    }
}
