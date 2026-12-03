import ARKit
import Metal
import simd
import Observation

/// Owns the ARKit session and the live point-cloud accumulation. The Renderer
/// pulls `session.currentFrame` each draw for the camera background and calls
/// `processCurrentFrame()` on a throttled cadence to unproject + dedup new
/// LiDAR points.
///
/// Scale: committed points live in a contiguous `PointBuffer` with a parallel
/// `keys` array and a `indexOfKey` map, so adding a point is O(1) and removing
/// one is an O(1) swap-remove — no per-frame rebuild. Carving only reprojects
/// points near the camera (a cheap distance gate), so per-frame cost stays
/// room-sized even when the whole-house cloud reaches millions of points.
/// All work runs on the main thread (the MTKView draw loop), keeping buffer
/// access lock-free.
@Observable
final class ScanEngine {
    let session = ARSession()
    let metal: MetalContext

    // Observable UI state.
    var isSupported: Bool
    var isScanning = false
    var isAccumulating = false
    var pointCount = 0
    var tracking: TrackingQuality = .unavailable
    var isContinuing = false        // resuming a saved scan
    var needsRelocalize = false     // waiting to match the saved world map

    // Capture settings for the active scan (set from the preset at `start`).
    private(set) var voxelSize: VoxelSize = .cm1
    private(set) var confidence: ConfidenceLevel = .medium
    private(set) var voteThreshold: UInt8 = 2
    private(set) var scanName: String = "Scan"
    private(set) var preset: ScanPreset = .detailed

    // Accumulation store: committed points in `points`, with a parallel key
    // array and key->index map for O(1) swap-remove. `pending` holds vote
    // counts for voxels not yet committed (unused when voteThreshold == 1).
    let points: PointBuffer
    private var keys = [Int64]()
    private var indexOfKey = [Int64: Int]()
    private var pending = [Int64: UInt8]()
    private var frameSeen = Set<Int64>()
    private var carveList = [Int64]()

    // Drift correction. Each point is bound to a periodic ARAnchor ("keyframe").
    // ARKit updates anchor transforms as it refines its map (loop closure), so
    // the delta between an anchor's bind transform and its current transform is
    // the drift correction to apply to that anchor's points at export — which
    // also voxel-merges duplicated geometry (e.g. a chair seen twice after a loop).
    private struct Keyframe { let id: UUID; let bindTransform: simd_float4x4 }
    private var keyframes = [Keyframe]()
    private var anchorIdxOfPoint = [Int32]()     // parallel to points; -1 = fixed (loaded)
    private var lastAnchorPos = SIMD3<Float>(repeating: .greatestFiniteMagnitude)
    private let anchorSpacing: Float = 1.5       // meters between keyframe anchors

    /// Per-point anchor index, parallel to the point buffer (read-only snapshot).
    var anchorIndices: [Int32] { anchorIdxOfPoint }

    // Compute scratch (sized to the max LiDAR depth resolution, 256x192).
    private let maxDepthPixels = 256 * 192
    private let candidateBuffer: MTLBuffer
    private let countBuffer: MTLBuffer

    private let minDepth: Float = 0.25
    private let maxDepth: Float = 4.0
    private let edgeThreshold: Float = 0.04   // reject neighbor depth jumps > 4% of distance
    private let carveMargin: Float = 0.06     // point must be >6cm in front of the surface to be carved
    private var carveCursor = 0               // rolling start index for windowed carving
    private let carveBudget = 160_000         // max points examined per carve tick (bounds CPU)
    private let orientation: UIInterfaceOrientation = .portrait
    private var lastProcess = CFTimeInterval(0)
    private let processInterval: CFTimeInterval = 1.0 / 12.0

    enum TrackingQuality: Equatable {
        case good
        case limited(String)
        case unavailable

        var label: String {
            switch self {
            case .good: return "Tracking OK"
            case .limited(let why): return why
            case .unavailable: return "No tracking"
            }
        }
        var isGood: Bool { if case .good = self { return true }; return false }
    }

    init?(metal: MetalContext) {
        self.metal = metal
        self.isSupported = ARWorldTrackingConfiguration.supportsFrameSemantics(.smoothedSceneDepth)
        self.points = PointBuffer(device: metal.device)
        guard let candidate = metal.device.makeBuffer(
                length: maxDepthPixels * MemoryLayout<Point>.stride,
                options: .storageModeShared),
              let count = metal.device.makeBuffer(
                length: MemoryLayout<UInt32>.stride,
                options: .storageModeShared) else {
            return nil
        }
        self.candidateBuffer = candidate
        self.countBuffer = count
    }

    // MARK: - Session lifecycle

    private func makeConfig() -> ARWorldTrackingConfiguration {
        let config = ARWorldTrackingConfiguration()
        if ARWorldTrackingConfiguration.supportsFrameSemantics(.smoothedSceneDepth) {
            config.frameSemantics.insert(.smoothedSceneDepth)
        }
        config.worldAlignment = .gravity
        return config
    }

    /// Run the session for live camera framing before the user taps Start.
    func prepareSession() {
        session.run(makeConfig())
        isScanning = false
        isAccumulating = false
    }

    /// Begin a fresh scan with the given preset. Resets accumulation and world
    /// tracking so the origin is at the user's current position.
    func start(preset: ScanPreset, name: String) {
        self.preset = preset
        self.voxelSize = preset.voxel
        self.confidence = preset.confidence
        self.voteThreshold = preset.voteThreshold
        self.scanName = name.trimmingCharacters(in: .whitespaces).isEmpty ? preset.defaultName : name

        resetStore()

        session.run(makeConfig(), options: [.resetTracking, .removeExistingAnchors, .resetSceneReconstruction])
        isScanning = true
        isAccumulating = true
        isContinuing = false
        needsRelocalize = false
        lastProcess = 0
    }

    private func resetStore() {
        keys.removeAll(keepingCapacity: true)
        indexOfKey.removeAll(keepingCapacity: true)
        pending.removeAll(keepingCapacity: true)
        anchorIdxOfPoint.removeAll(keepingCapacity: true)
        keyframes.removeAll(keepingCapacity: true)
        lastAnchorPos = SIMD3<Float>(repeating: .greatestFiniteMagnitude)
        carveCursor = 0
        points.reset()
        pointCount = 0
    }

    /// Resume a saved scan: reload its points into the store and relocalize
    /// against its world map so newly added points align with the existing cloud.
    func startContinue(name: String, preset: ScanPreset, existingPoints: [Point], worldMap: ARWorldMap?) {
        self.preset = preset
        self.voxelSize = preset.voxel
        self.confidence = preset.confidence
        self.voteThreshold = preset.voteThreshold
        self.scanName = name

        resetStore()

        let inv = 1.0 / voxelSize.rawValue
        for p in existingPoints {
            let key = voxelKey(p.x * inv, p.y * inv, p.z * inv)
            if indexOfKey[key] != nil { continue }
            commit(key: key, point: p, anchor: -1)   // loaded points are fixed
        }
        pointCount = points.count

        let config = makeConfig()
        config.initialWorldMap = worldMap
        session.run(config, options: [.removeExistingAnchors])
        isScanning = true
        isContinuing = true
        needsRelocalize = (worldMap != nil)
        isAccumulating = (worldMap == nil)   // if no map to match, add immediately
        lastProcess = 0
    }

    /// Archive the current session's world map for later continuation.
    func captureWorldMap(_ completion: @escaping (Data?) -> Void) {
        session.getCurrentWorldMap { map, _ in
            guard let map = map,
                  let data = try? NSKeyedArchiver.archivedData(withRootObject: map, requiringSecureCoding: true) else {
                completion(nil); return
            }
            completion(data)
        }
    }

    static func loadWorldMap(_ url: URL) -> ARWorldMap? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? NSKeyedUnarchiver.unarchivedObject(ofClass: ARWorldMap.self, from: data)
    }

    func pause() { isAccumulating = false }
    func resume() { isAccumulating = true }

    func stopAccumulating() {
        isAccumulating = false
        isScanning = false
    }

    func endSession() {
        isScanning = false
        isAccumulating = false
        session.pause()
    }

    /// Called every draw to surface tracking quality to the HUD.
    func updateTracking(_ state: ARCamera.TrackingState) {
        let q: TrackingQuality
        switch state {
        case .normal:
            q = .good
        case .notAvailable:
            q = .unavailable
        case .limited(let reason):
            switch reason {
            case .excessiveMotion:      q = .limited("Slow down")
            case .insufficientFeatures: q = .limited("Needs more light / texture")
            case .initializing:         q = .limited("Starting up…")
            case .relocalizing:         q = .limited("Recovering tracking…")
            @unknown default:           q = .limited("Limited tracking")
            }
        @unknown default:
            q = .unavailable
        }
        if q != tracking { tracking = q }

        // Once relocalized against the saved map, begin adding points.
        if isContinuing && needsRelocalize, case .normal = state {
            needsRelocalize = false
            isAccumulating = true
        }
    }

    // MARK: - Per-frame processing (called from the render loop)

    func processCurrentFrame() {
        guard isAccumulating, let frame = session.currentFrame else { return }
        let now = CACurrentMediaTime()
        guard now - lastProcess >= processInterval else { return }
        lastProcess = now
        guard let depth = frame.smoothedSceneDepth ?? frame.sceneDepth else { return }
        unprojectAndAccumulate(frame: frame, depth: depth)
    }

    private func unprojectAndAccumulate(frame: ARFrame, depth: ARDepthData) {
        let depthMap = depth.depthMap
        guard let confidenceMap = depth.confidenceMap else { return }
        let captured = frame.capturedImage

        guard let depthTex = metal.makeTexture(depthMap, plane: 0, format: .r32Float),
              let confTex = metal.makeTexture(confidenceMap, plane: 0, format: .r8Uint),
              let yTex = metal.makeTexture(captured, plane: 0, format: .r8Unorm),
              let cbcrTex = metal.makeTexture(captured, plane: 1, format: .rg8Unorm) else {
            return
        }

        let depthW = CVPixelBufferGetWidth(depthMap)
        let depthH = CVPixelBufferGetHeight(depthMap)
        let imageRes = frame.camera.imageResolution
        let intrinsics = frame.camera.intrinsics
        let cameraTransform = frame.camera.transform
        let localToWorld = frame.camera.viewMatrix(for: orientation).inverse
            * makeRotateToARCamera(orientation)

        var uniforms = PointUniforms(
            localToWorld: localToWorld,
            intrinsicsInverse: intrinsics.inverse,
            cameraResolution: vector_float2(Float(imageRes.width), Float(imageRes.height)),
            depthResolution: vector_float2(Float(depthW), Float(depthH)),
            confidenceThreshold: UInt32(confidence.rawValue),
            minDepth: minDepth,
            maxDepth: maxDepth,
            edgeThreshold: edgeThreshold)

        countBuffer.contents().assumingMemoryBound(to: UInt32.self).pointee = 0

        guard let cmd = metal.commandQueue.makeCommandBuffer(),
              let enc = cmd.makeComputeCommandEncoder() else { return }
        enc.setComputePipelineState(metal.unprojectPipeline)
        enc.setBytes(&uniforms, length: MemoryLayout<PointUniforms>.stride, index: 0)
        enc.setBuffer(candidateBuffer, offset: 0, index: 1)
        enc.setBuffer(countBuffer, offset: 0, index: 2)
        enc.setTexture(CVMetalTextureGetTexture(depthTex), index: 0)
        enc.setTexture(CVMetalTextureGetTexture(confTex), index: 1)
        enc.setTexture(CVMetalTextureGetTexture(yTex), index: 2)
        enc.setTexture(CVMetalTextureGetTexture(cbcrTex), index: 3)
        let threads = MTLSize(width: depthW, height: depthH, depth: 1)
        let tgroup = MTLSize(width: 16, height: 16, depth: 1)
        enc.dispatchThreads(threads, threadsPerThreadgroup: tgroup)
        enc.endEncoding()
        cmd.commit()
        cmd.waitUntilCompleted()
        _ = (depthTex, confTex, yTex, cbcrTex)

        let produced = Int(countBuffer.contents().assumingMemoryBound(to: UInt32.self).pointee)

        // Ensure a current keyframe anchor near the camera (for drift correction).
        let camPos = SIMD3<Float>(cameraTransform.columns.3.x, cameraTransform.columns.3.y, cameraTransform.columns.3.z)
        if keyframes.isEmpty || simd_distance(camPos, lastAnchorPos) > anchorSpacing {
            let anchor = ARAnchor(transform: cameraTransform)
            session.add(anchor: anchor)
            keyframes.append(Keyframe(id: anchor.identifier, bindTransform: cameraTransform))
            lastAnchorPos = camPos
        }
        let currentAnchor = Int32(keyframes.count - 1)

        // (1) Add this frame's observations with temporal voting.
        let candidates = candidateBuffer.contents().assumingMemoryBound(to: Point.self)
        let inv = 1.0 / voxelSize.rawValue
        let cap = min(produced, maxDepthPixels)
        frameSeen.removeAll(keepingCapacity: true)
        for i in 0..<cap {
            let p = candidates[i]
            let key = voxelKey(p.x * inv, p.y * inv, p.z * inv)
            guard frameSeen.insert(key).inserted else { continue }
            if indexOfKey[key] != nil { continue }               // already committed
            let votes = (pending[key] ?? 0) + 1
            if votes >= voteThreshold {
                pending[key] = nil
                commit(key: key, point: p, anchor: currentAnchor)
            } else {
                pending[key] = votes
            }
        }

        // (2) Free-space carving of nearby committed points.
        carve(depthMap: depthMap, confidenceMap: confidenceMap,
              cameraTransform: cameraTransform, localToWorld: localToWorld,
              intrinsics: intrinsics, imageRes: imageRes, depthW: depthW, depthH: depthH)

        pointCount = points.count
    }

    private func commit(key: Int64, point p: Point, anchor: Int32) {
        let idx = points.append(p)
        keys.append(key)                 // keys[idx] == key
        anchorIdxOfPoint.append(anchor)  // anchorIdxOfPoint[idx] == anchor
        indexOfKey[key] = idx
    }

    /// O(1) swap-remove of a committed voxel.
    private func removeVoxel(key: Int64) {
        guard let idx = indexOfKey[key] else { return }
        let last = points.count - 1
        if idx != last {
            let moved = points.point(at: last)
            points.overwrite(index: idx, with: moved)
            let movedKey = keys[last]
            keys[idx] = movedKey
            anchorIdxOfPoint[idx] = anchorIdxOfPoint[last]
            indexOfKey[movedKey] = idx
        }
        points.removeLast()
        keys.removeLast()
        anchorIdxOfPoint.removeLast()
        indexOfKey[key] = nil
    }

    /// Reproject nearby committed points into the current depth image and
    /// remove any that lie in free space (in front of a confident surface).
    private func carve(depthMap: CVPixelBuffer, confidenceMap: CVPixelBuffer,
                       cameraTransform: matrix_float4x4, localToWorld: matrix_float4x4,
                       intrinsics: matrix_float3x3, imageRes: CGSize,
                       depthW: Int, depthH: Int) {
        guard CVPixelBufferLockBaseAddress(depthMap, .readOnly) == kCVReturnSuccess else { return }
        guard CVPixelBufferLockBaseAddress(confidenceMap, .readOnly) == kCVReturnSuccess else {
            CVPixelBufferUnlockBaseAddress(depthMap, .readOnly); return
        }
        defer {
            CVPixelBufferUnlockBaseAddress(confidenceMap, .readOnly)
            CVPixelBufferUnlockBaseAddress(depthMap, .readOnly)
        }
        guard let depthBase = CVPixelBufferGetBaseAddress(depthMap),
              let confBase = CVPixelBufferGetBaseAddress(confidenceMap) else { return }
        let depthRowStride = CVPixelBufferGetBytesPerRow(depthMap) / MemoryLayout<Float32>.stride
        let confRowStride = CVPixelBufferGetBytesPerRow(confidenceMap)
        let depthPtr = depthBase.assumingMemoryBound(to: Float32.self)
        let confPtr = confBase.assumingMemoryBound(to: UInt8.self)

        let worldToLocal = localToWorld.inverse
        let sx = Float(depthW) / Float(imageRes.width)
        let sy = Float(depthH) / Float(imageRes.height)
        let minConf = UInt8(confidence.rawValue)

        // Only points within depth range of the camera can be judged; skip the
        // rest with a cheap distance gate so cost stays local as the house grows.
        let cam = SIMD3<Float>(cameraTransform.columns.3.x, cameraTransform.columns.3.y, cameraTransform.columns.3.z)
        let gate = (maxDepth + 0.5) * (maxDepth + 0.5)

        // Windowed sweep: examine at most `carveBudget` points per tick, rolling
        // a cursor through the array. This bounds per-frame CPU regardless of how
        // large the whole-house cloud grows (the O(N) full sweep was the main lag).
        carveList.removeAll(keepingCapacity: true)
        let ptr = points.pointer
        let n = points.count
        guard n > 0 else { return }
        let budget = min(carveBudget, n)
        var i = carveCursor >= n ? 0 : carveCursor
        for _ in 0..<budget {
            let pt = ptr[i]
            let ddx = pt.x - cam.x, ddy = pt.y - cam.y, ddz = pt.z - cam.z
            if ddx*ddx + ddy*ddy + ddz*ddz <= gate {
                let local = worldToLocal * SIMD4<Float>(pt.x, pt.y, pt.z, 1)
                let pz = local.z
                if pz >= minDepth && pz <= maxDepth {
                    let proj = intrinsics * SIMD3<Float>(local.x, local.y, local.z)
                    let dx = Int((proj.x / proj.z) * sx)
                    let dy = Int((proj.y / proj.z) * sy)
                    if dx >= 0 && dx < depthW && dy >= 0 && dy < depthH,
                       confPtr[dy * confRowStride + dx] >= minConf {
                        let measured = depthPtr[dy * depthRowStride + dx]
                        if measured > 0 && pz < measured - carveMargin {
                            carveList.append(keys[i])
                        }
                    }
                }
            }
            i += 1
            if i >= n { i = 0 }
        }
        carveCursor = i
        for key in carveList { removeVoxel(key: key) }
    }

    /// Per-keyframe drift correction: `currentAnchorTransform * bindTransform⁻¹`.
    /// Applied to that keyframe's points at export so loop-closure adjustments
    /// ARKit made to the anchors also move the points, aligning/merging drifted
    /// duplicates. Keyframes ARKit hasn't refined get identity (no change).
    func keyframeCorrections() -> [simd_float4x4] {
        var byId = [UUID: simd_float4x4]()
        for anchor in session.currentFrame?.anchors ?? [] { byId[anchor.identifier] = anchor.transform }
        return keyframes.map { kf in
            if let current = byId[kf.id] { return current * kf.bindTransform.inverse }
            return matrix_identity_float4x4
        }
    }

    /// Pack per-axis voxel indices into a single Int64 (21 bits/axis, signed).
    private func voxelKey(_ fx: Float, _ fy: Float, _ fz: Float) -> Int64 {
        let x = Int64(fx.rounded(.down)) & 0x1FFFFF
        let y = Int64(fy.rounded(.down)) & 0x1FFFFF
        let z = Int64(fz.rounded(.down)) & 0x1FFFFF
        return (x << 42) | (y << 21) | z
    }
}
