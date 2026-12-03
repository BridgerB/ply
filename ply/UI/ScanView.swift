import SwiftUI
import UIKit

/// Full-screen capture screen. Before Start: pick a preset and name. During:
/// live camera + point overlay with a glanceable HUD (point count, size,
/// tracking quality) and pause/resume/finish.
struct ScanView: View {
    @Environment(ScanLibrary.self) private var library
    @Environment(\.dismiss) private var dismiss

    /// When set, resume/add to this saved scan instead of starting a new one.
    var continueScan: ScanFile? = nil

    @State private var engine: ScanEngine?
    @State private var phase: Phase = .setup
    @State private var isExporting = false
    @State private var isLoading = false

    @State private var preset: ScanPreset = .quick
    @State private var name: String = ScanPreset.quick.defaultName
    @State private var nameEdited = false
    @State private var showDiscardConfirm = false

    enum Phase { case setup, scanning, paused }

    var body: some View {
        ZStack {
            if let engine {
                MetalPointCloudView(engine: engine)
                    .ignoresSafeArea()
                overlay(engine)
            } else {
                unsupportedView
            }
        }
        .statusBarHidden()
        .onAppear(perform: setup)
        .onDisappear {
            engine?.endSession()
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }

    // MARK: - Setup

    private func setup() {
        guard engine == nil else { return }
        guard let metal = MetalContext(), let e = ScanEngine(metal: metal), e.isSupported else {
            engine = nil
            return
        }
        engine = e

        guard let scan = continueScan else {
            e.prepareSession()
            return
        }

        // Continue an existing scan: load its points + world map, then relocalize.
        isLoading = true
        let url = scan.url
        let mapURL = scan.worldMapURL
        let kindRaw = scan.metadata?.kind ?? "detailed"
        let scanName = scan.name
        Task.detached(priority: .userInitiated) {
            let pts = PLYReader.read(url) ?? []
            let map = ScanEngine.loadWorldMap(mapURL)
            await MainActor.run {
                let preset = ScanPreset(rawValue: kindRaw) ?? .detailed
                e.startContinue(name: scanName, preset: preset, existingPoints: pts, worldMap: map)
                UIApplication.shared.isIdleTimerDisabled = true
                isLoading = false
                phase = .scanning
            }
        }
    }

    private var unsupportedView: some View {
        VStack(spacing: 16) {
            Image(systemName: "exclamationmark.triangle").font(.system(size: 48))
            Text("LiDAR scene depth isn't available on this device.")
                .multilineTextAlignment(.center)
            Button("Close") { dismiss() }.buttonStyle(.borderedProminent)
        }
        .padding()
    }

    // MARK: - Overlay

    @ViewBuilder
    private func overlay(_ engine: ScanEngine) -> some View {
        VStack {
            topBar(engine)
            Spacer()
            if engine.needsRelocalize { relocalizeBanner }
            if isLoading {
                EmptyView()
            } else if phase == .setup && continueScan == nil {
                setupControls(engine)
            } else {
                scanControls(engine)
            }
        }
        .padding()
        .foregroundStyle(.white)
        .overlay { if isLoading { loadingOverlay } else if isExporting { exportingOverlay } }
        .confirmationDialog("Discard this scan?", isPresented: $showDiscardConfirm, titleVisibility: .visible) {
            Button("Discard", role: .destructive) { dismiss() }
            Button("Keep Scanning", role: .cancel) {}
        }
    }

    private var relocalizeBanner: some View {
        VStack(spacing: 6) {
            Image(systemName: "viewfinder.circle").font(.title)
            Text("Point at an area you already scanned to line up").font(.subheadline.bold())
            Text("New points are paused until it matches").font(.caption).opacity(0.85)
        }
        .padding(14)
        .frame(maxWidth: .infinity)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
        .padding(.bottom, 8)
    }

    private var loadingOverlay: some View {
        ZStack {
            Color.black.opacity(0.6).ignoresSafeArea()
            VStack(spacing: 12) {
                ProgressView().tint(.white)
                Text("Loading scan…").foregroundStyle(.white)
            }
        }
    }

    private func topBar(_ engine: ScanEngine) -> some View {
        HStack(alignment: .top) {
            Button {
                if phase != .setup && engine.pointCount > 0 { showDiscardConfirm = true } else { dismiss() }
            } label: {
                Image(systemName: "xmark.circle.fill").font(.title2)
            }
            Spacer()
            if phase != .setup {
                VStack(alignment: .trailing, spacing: 2) {
                    Text("\(engine.pointCount.formatted()) pts").font(.title3.bold().monospacedDigit())
                    Text(estimatedSize(engine.pointCount)).font(.caption.monospacedDigit()).opacity(0.85)
                    trackingBadge(engine.tracking)
                }
            }
        }
        .padding(.horizontal)
        .padding(.top, 8)
        .shadow(radius: 4)
    }

    private func trackingBadge(_ q: ScanEngine.TrackingQuality) -> some View {
        HStack(spacing: 5) {
            Circle().fill(q.isGood ? .green : .orange).frame(width: 8, height: 8)
            Text(q.label).font(.caption2.bold())
        }
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(.ultraThinMaterial, in: Capsule())
    }

    @ViewBuilder
    private func setupControls(_ engine: ScanEngine) -> some View {
        VStack(spacing: 18) {
            Picker("Preset", selection: $preset) {
                ForEach(ScanPreset.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            .onChange(of: preset) { _, newValue in
                if !nameEdited { name = newValue.defaultName }
            }
            Text(preset.subtitle).font(.caption).foregroundStyle(.secondary)

            HStack {
                Image(systemName: "textformat").foregroundStyle(.secondary)
                TextField("Scan name", text: $name)
                    .textFieldStyle(.plain)
                    .onChange(of: name) { _, _ in nameEdited = true }
            }
            .padding(10)
            .background(.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))

            Button {
                engine.start(preset: preset, name: name)
                UIApplication.shared.isIdleTimerDisabled = true
                phase = .scanning
            } label: {
                Label("Start Scan", systemImage: "record.circle").font(.title3.bold()).frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent).controlSize(.large)
        }
        .padding()
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20))
    }

    private func scanControls(_ engine: ScanEngine) -> some View {
        HStack(spacing: 24) {
            if phase == .scanning {
                controlButton("Pause", "pause.circle.fill") { engine.pause(); phase = .paused }
            } else {
                controlButton("Resume", "play.circle.fill") { engine.resume(); phase = .scanning }
            }
            Button(action: finish) {
                Label("Finish", systemImage: "checkmark.circle.fill").font(.title3.bold())
            }
            .buttonStyle(.borderedProminent).controlSize(.large)
            .disabled(engine.pointCount == 0)
        }
        .padding()
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20))
    }

    private func controlButton(_ title: String, _ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack { Image(systemName: icon).font(.largeTitle); Text(title).font(.caption) }
        }
        .tint(.white)
    }

    private var exportingOverlay: some View {
        ZStack {
            Color.black.opacity(0.6).ignoresSafeArea()
            VStack(spacing: 12) {
                ProgressView().tint(.white)
                Text("Saving PLY…").foregroundStyle(.white)
            }
        }
    }

    // MARK: - Finish / export

    private func finish() {
        guard let engine else { return }
        engine.stopAccumulating()
        UIApplication.shared.isIdleTimerDisabled = false
        isExporting = true

        let created = Date()
        // Continuing overwrites the source file; a new scan gets a fresh name.
        let url = continueScan?.url ?? uniqueURL(for: engine.scanName)
        let sidecarURL = url.deletingPathExtension().appendingPathExtension("json")
        let mapURL = url.deletingPathExtension().appendingPathExtension("worldmap")

        let count = engine.points.count
        let pointer = engine.points.pointer
        let displayName = url.deletingPathExtension().lastPathComponent
        let kind = engine.preset.rawValue
        let voxel = engine.voxelSize.rawValue
        let confidence = engine.confidence.rawValue
        // Drift correction snapshot (reads the session, must be on the main actor).
        let corrections = engine.keyframeCorrections()
        let anchorIdx = engine.anchorIndices

        // Grab the world map (async) before the session ends, then write files.
        engine.captureWorldMap { mapData in
            Task.detached(priority: .userInitiated) {
                let corrected = DriftCorrect.correctedDeduped(
                    points: pointer, count: count, anchorIdx: anchorIdx,
                    corrections: corrections, voxel: voxel)
                corrected.withUnsafeBufferPointer { buf in
                    if let base = buf.baseAddress {
                        try? PLYWriter.write(points: base, count: corrected.count, to: url,
                                             name: displayName, kind: kind,
                                             voxelSize: voxel, confidence: confidence, createdAt: created)
                    }
                }
                if let mapData { try? mapData.write(to: mapURL) }
                let meta = ScanMetadata(name: displayName, createdAt: created, pointCount: corrected.count,
                                        voxelSize: voxel, confidence: confidence, kind: kind)
                if let data = try? JSONEncoder().encode(meta) { try? data.write(to: sidecarURL) }
                await MainActor.run {
                    library.add(url)
                    isExporting = false
                    dismiss()
                }
            }
        }
    }

    /// Sanitize the name into a filename, appending a counter on collision.
    private func uniqueURL(for rawName: String) -> URL {
        let fm = FileManager.default
        var base = rawName.trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: "/", with: "-")
        if base.isEmpty { base = "Scan" }
        var candidate = library.documentsURL.appendingPathComponent(base).appendingPathExtension("ply")
        var n = 2
        while fm.fileExists(atPath: candidate.path) {
            candidate = library.documentsURL.appendingPathComponent("\(base) \(n)").appendingPathExtension("ply")
            n += 1
        }
        return candidate
    }

    private func estimatedSize(_ count: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(300 + count * 15), countStyle: .file)
    }
}
