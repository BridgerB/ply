import SwiftUI

/// Full head capture via turntable photogrammetry: burst depth-embedded photos
/// while the user rotates on a swivel chair, then reconstruct on-device to USDZ.
struct HeadScanView: View {
    @Environment(ScanLibrary.self) private var library
    @Environment(\.dismiss) private var dismiss

    @State private var controller = HeadCaptureController()
    @State private var name = "Head"
    @State private var isReconstructing = false
    @State private var progress = 0.0
    @State private var errorText: String?

    private var isCapturing: Bool {
        if case .capturing = controller.state { return true }
        return false
    }

    var body: some View {
        ZStack {
            if HeadReconstructor.isSupported {
                CameraPreview(session: controller.session)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture { toggleCapture() }
                framingGuide
                overlay
                if isCapturing {
                    RoundedRectangle(cornerRadius: 0)
                        .strokeBorder(.red, lineWidth: 8)
                        .ignoresSafeArea()
                        .allowsHitTesting(false)
                }
            } else {
                unsupportedView
            }
        }
        .statusBarHidden()
        .onAppear {
            controller.configure()
            UIApplication.shared.isIdleTimerDisabled = true
        }
        .onDisappear {
            controller.teardown()
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }

    private var overlay: some View {
        VStack {
            HStack {
                Button { dismiss() } label: {
                    Image(systemName: "xmark.circle.fill").font(.title2)
                }
                Spacer()
                HStack(spacing: 5) {
                    Image(systemName: "photo.stack")
                    Text("\(controller.photoCount)").monospacedDigit()
                }
                .font(.subheadline.bold())
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(.ultraThinMaterial, in: Capsule())
            }
            .padding(.horizontal).padding(.top, 8)

            Spacer()

            VStack(spacing: 12) {
                Text(coachText)
                    .font(.callout.bold()).foregroundStyle(.white).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)

                if isCapturing {
                    ProgressView(value: min(Double(controller.photoCount) / Double(targetPhotos), 1))
                        .tint(.green)
                    Text("\(controller.photoCount) / \(targetPhotos) photos")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                } else {
                    Text("Blank wall · even light · no shadows. Tap anywhere to start.")
                        .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    HStack {
                        Image(systemName: "textformat").foregroundStyle(.secondary)
                        TextField("Scan name", text: $name).textFieldStyle(.plain)
                    }
                    .padding(10)
                    .background(.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                }

                Button(action: reconstruct) {
                    Label("Build Model", systemImage: "cube.fill")
                        .font(.title3.bold()).frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(isCapturing || controller.photoCount < 20)
            }
            .padding()
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20))
        }
        .padding()
        .foregroundStyle(.white)
        .overlay { if isReconstructing { reconstructingOverlay } }
        .alert("Couldn’t build model", isPresented: .constant(errorText != nil)) {
            Button("OK") { errorText = nil }
        } message: { Text(errorText ?? "") }
    }

    private var isReady: Bool {
        if case .ready = controller.state { return true }
        return false
    }

    private func toggleCapture() {
        if isCapturing { controller.stopCapturing() }
        else if isReady { controller.startCapturing() }
    }

    private let targetPhotos = 90

    /// Two-pass rigid-capture coaching — the single biggest driver of quality.
    private var coachText: String {
        if !isCapturing {
            return "Spin your WHOLE body — do NOT turn your head.\nFill the circle with your head."
        }
        if controller.photoCount < targetPhotos / 2 {
            return "PASS 1 · eyes forward, head still — spin one slow full turn."
        }
        return "PASS 2 · tilt your whole torso forward (chin down) and spin again for the top of your head."
    }

    /// A head-shaped guide so the person frames at the right distance/size.
    private var framingGuide: some View {
        Ellipse()
            .strokeBorder(.white.opacity(0.55), style: StrokeStyle(lineWidth: 3, dash: [9, 7]))
            .frame(width: 230, height: 300)
            .offset(y: -50)
            .allowsHitTesting(false)
            .shadow(radius: 4)
    }

    private var reconstructingOverlay: some View {
        ZStack {
            Color.black.opacity(0.7).ignoresSafeArea()
            VStack(spacing: 14) {
                ProgressView(value: progress).tint(.white).frame(width: 220)
                Text("Building 3D model… \(Int(progress * 100))%").foregroundStyle(.white)
                Text("This runs on-device and can take a few minutes.")
                    .font(.caption).foregroundStyle(.white.opacity(0.7))
            }
        }
    }

    private var unsupportedView: some View {
        VStack(spacing: 16) {
            Image(systemName: "cube.transparent").font(.system(size: 48))
            Text("On-device photogrammetry isn’t available on this device.")
                .multilineTextAlignment(.center)
            Button("Close") { dismiss() }.buttonStyle(.borderedProminent)
        }
        .padding()
    }

    private func reconstruct() {
        guard let folder = controller.imageFolder else { return }
        controller.stopCapturing()
        isReconstructing = true
        progress = 0

        let created = Date()
        let base = uniqueBase(for: name)
        let outputURL = library.documentsURL.appendingPathComponent(base).appendingPathExtension("usdz")
        let photoCount = controller.photoCount

        // Persist the source photos into Documents FIRST, so they survive even
        // if reconstruction fails — they can be re-reconstructed (masked, higher
        // detail) on a Mac. The folder lives alongside the model.
        let photosDir = library.documentsURL.appendingPathComponent("\(base) Photos", isDirectory: true)
        try? FileManager.default.moveItem(at: folder, to: photosDir)

        Task {
            let sidecar = outputURL.deletingPathExtension().appendingPathExtension("json")
            let meta = ScanMetadata(name: base, createdAt: created, pointCount: photoCount,
                                    voxelSize: 0, confidence: 0, kind: "head")
            if let data = try? JSONEncoder().encode(meta) { try? data.write(to: sidecar) }
            do {
                try await HeadReconstructor.reconstruct(imageFolder: photosDir, outputUSDZ: outputURL) { f in
                    Task { @MainActor in progress = f }
                }
                await MainActor.run {
                    library.reload()
                    isReconstructing = false
                    dismiss()
                }
            } catch {
                // Photos are kept regardless; surface the error but don't lose data.
                await MainActor.run {
                    library.reload()
                    isReconstructing = false
                    errorText = "\(error.localizedDescription)\n\nYour photos were saved — they can still be reconstructed."
                }
            }
        }
    }

    private func uniqueBase(for rawName: String) -> String {
        let fm = FileManager.default
        var base = rawName.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "/", with: "-")
        if base.isEmpty { base = "Head" }
        var candidate = base
        var n = 2
        while fm.fileExists(atPath: library.documentsURL.appendingPathComponent(candidate).appendingPathExtension("usdz").path) {
            candidate = "\(base) \(n)"; n += 1
        }
        return candidate
    }
}
