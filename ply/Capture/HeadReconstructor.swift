import RealityKit
import Foundation

/// Runs Apple's on-device photogrammetry (PhotogrammetrySession) over a folder
/// of depth-embedded photos to produce a USDZ model. Depth in the photos gives
/// the model real-world scale, which a helmet fit depends on.
enum HeadReconstructor {
    static var isSupported: Bool { PhotogrammetrySession.isSupported }

    enum ReconError: LocalizedError {
        case notSupported
        case tooFewImages(Int)
        var errorDescription: String? {
            switch self {
            case .notSupported: return "On-device photogrammetry isn't supported on this device."
            case .tooFewImages(let n): return "Only \(n) photos — capture more of a full rotation."
            }
        }
    }

    /// Reconstruct `imageFolder` into `outputUSDZ`. Reports 0...1 progress.
    static func reconstruct(imageFolder: URL,
                            outputUSDZ: URL,
                            progress: @escaping (Double) -> Void) async throws {
        guard isSupported else { throw ReconError.notSupported }

        let images = (try? FileManager.default.contentsOfDirectory(at: imageFolder, includingPropertiesForKeys: nil)) ?? []
        let count = images.filter { $0.pathExtension.lowercased() == "heic" }.count
        guard count >= 10 else { throw ReconError.tooFewImages(count) }

        var config = PhotogrammetrySession.Configuration()
        config.sampleOrdering = .sequential   // photos captured in rotation order
        config.featureSensitivity = .high     // faces/hair are low-texture

        let session = try PhotogrammetrySession(input: imageFolder, configuration: config)
        try session.process(requests: [.modelFile(url: outputUSDZ, detail: .reduced)])

        for try await output in session.outputs {
            switch output {
            case .requestProgress(_, let fraction):
                progress(fraction)
            case .processingComplete:
                return
            case .requestError(_, let error):
                throw error
            case .processingCancelled:
                throw CancellationError()
            default:
                break
            }
        }
    }
}
