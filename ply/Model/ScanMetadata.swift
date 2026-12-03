import Foundation

/// Sidecar JSON written next to each `.ply` so the library list can render
/// point count / date without parsing the (potentially huge) point cloud.
struct ScanMetadata: Codable {
    var name: String
    var createdAt: Date
    var pointCount: Int
    var voxelSize: Float
    var confidence: Int
    var kind: String?   // ScanPreset raw value ("quick" / "detailed")
}
