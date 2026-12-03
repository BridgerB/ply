import Foundation

/// A one-tap capture preset. `quick` is tuned for a fast whole-house pass to
/// capture layout; `detailed` for a clean single-room scan meant for stitching.
enum ScanPreset: String, CaseIterable, Identifiable {
    case quick
    case detailed

    var id: String { rawValue }

    var label: String {
        switch self {
        case .quick: return "Quick"
        case .detailed: return "Detailed"
        }
    }

    var subtitle: String {
        switch self {
        case .quick: return "Fast whole-house layout · 2 cm"
        case .detailed: return "Clean single room · 1 cm"
        }
    }

    var voxel: VoxelSize {
        switch self {
        case .quick: return .cm2
        case .detailed: return .cm1
        }
    }

    var confidence: ConfidenceLevel { .medium }

    /// Frames a voxel must be seen in before it's committed. Quick uses 1 (grab
    /// everything while moving fast); detailed uses 2 (suppress transient noise).
    var voteThreshold: UInt8 {
        switch self {
        case .quick: return 1
        case .detailed: return 2
        }
    }

    var defaultName: String {
        switch self {
        case .quick: return "Whole House"
        case .detailed: return "Room"
        }
    }
}

/// Voxel edge length used for live dedup. Smaller = denser cloud, more memory.
enum VoxelSize: Float, CaseIterable, Identifiable {
    case mm5 = 0.005
    case cm1 = 0.01
    case cm2 = 0.02

    var id: Float { rawValue }

    var label: String {
        switch self {
        case .mm5: return "5 mm"
        case .cm1: return "1 cm"
        case .cm2: return "2 cm"
        }
    }
}

/// Minimum ARKit depth-confidence a sample must meet to be kept.
/// Raw values match `ARConfidenceLevel` (0 = low, 1 = medium, 2 = high).
/// Default is `.medium`: on iPhone 15 Pro `.high` is rare, so requiring it
/// would produce a sparse cloud.
enum ConfidenceLevel: Int, CaseIterable, Identifiable {
    case low = 0
    case medium = 1
    case high = 2

    var id: Int { rawValue }

    var label: String {
        switch self {
        case .low: return "Low"
        case .medium: return "Medium"
        case .high: return "High"
        }
    }
}
