import simd
import UIKit

extension Float {
    static let degreesToRadians = Float.pi / 180
}

/// Rotation applied to bridge ARKit's native camera axes to the current
/// interface orientation, plus a Y/Z flip into ARKit world conventions.
/// Ported from Apple's "Displaying a Point Cloud Using Scene Depth" sample.
func makeRotateToARCamera(_ orientation: UIInterfaceOrientation) -> matrix_float4x4 {
    let flipYZ = matrix_float4x4(
        SIMD4<Float>(1, 0, 0, 0),
        SIMD4<Float>(0, -1, 0, 0),
        SIMD4<Float>(0, 0, -1, 0),
        SIMD4<Float>(0, 0, 0, 1))

    let degrees: Float
    switch orientation {
    case .landscapeLeft:      degrees = 180
    case .portrait:           degrees = 90
    case .portraitUpsideDown: degrees = -90
    default:                  degrees = 0   // landscapeRight
    }
    let angle = degrees * .degreesToRadians
    let rotation = matrix_float4x4(simd_quatf(angle: angle, axis: SIMD3<Float>(0, 0, 1)))
    return flipYZ * rotation
}
