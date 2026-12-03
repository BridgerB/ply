import SwiftUI
import ARKit

/// Front-camera face scan: capture several TrueDepth frames from different
/// angles (front, right, left, up, down). Each saves raw depth + color + pose
/// into a "<name> Face" folder so the views can be fused into one complete,
/// high-detail face afterward.
struct FaceScanView: View {
    @Environment(ScanLibrary.self) private var library
    @Environment(\.dismiss) private var dismiss

    @State private var controller = FaceCaptureController()
    @State private var faceFound = false
    @State private var depthReady = false
    @State private var name = "Face"
    @State private var captureCount = 0
    @State private var sessionFolder: URL?
    @State private var errorText: String?

    private let steps = ["Face forward, chin slightly DOWN", "Tilt head UP a little", "Tilt head DOWN a little"]

    var body: some View {
        ZStack {
            if ARFaceTrackingConfiguration.isSupported {
                ARFaceView(controller: controller, faceFound: $faceFound, depthReady: $depthReady)
                    .ignoresSafeArea()
                overlay
            } else {
                unsupportedView
            }
        }
        .statusBarHidden()
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
        .alert("Couldn’t capture", isPresented: .constant(errorText != nil)) {
            Button("OK") { errorText = nil }
        } message: { Text(errorText ?? "") }
    }

    private var overlay: some View {
        VStack {
            HStack {
                Button { dismiss() } label: {
                    Image(systemName: "xmark.circle.fill").font(.title2)
                }
                Spacer()
                HStack(spacing: 8) {
                    statusBadge
                    HStack(spacing: 5) {
                        Image(systemName: "square.stack.3d.up")
                        Text("\(captureCount)").monospacedDigit()
                    }
                    .font(.caption.bold())
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(.ultraThinMaterial, in: Capsule())
                }
            }
            .padding(.horizontal).padding(.top, 8)

            Spacer()

            VStack(spacing: 14) {
                if captureCount == 0 {
                    HStack {
                        Image(systemName: "textformat").foregroundStyle(.secondary)
                        TextField("Scan name", text: $name).textFieldStyle(.plain)
                    }
                    .padding(10)
                    .background(.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                }

                Text(guidanceText)
                    .font(.callout.bold()).multilineTextAlignment(.center)

                Text("Hold ~35–40 cm · chin slightly down so the camera sees your nose · bright even light · wait for Depth ✓ before each shot")
                    .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)

                HStack(spacing: 16) {
                    Button(action: captureFrame) {
                        Label("Capture", systemImage: "camera.aperture")
                            .font(.title3.bold()).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent).controlSize(.large)
                    .disabled(!ready)

                    Button(action: done) {
                        Label("Done", systemImage: "checkmark.circle.fill").font(.title3.bold())
                    }
                    .controlSize(.large)
                    .disabled(captureCount < 2)
                }
            }
            .padding()
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20))
        }
        .padding()
        .foregroundStyle(.white)
    }

    private var guidanceText: String {
        if captureCount < steps.count {
            return "Shot \(captureCount + 1): \(steps[captureCount]) — then Capture"
        }
        return "Got \(captureCount). Add more angles, or tap Done."
    }

    private var ready: Bool { faceFound && depthReady }

    private var statusBadge: some View {
        let label = !faceFound ? "No face" : (depthReady ? "Depth ✓ ready" : "Getting depth…")
        return HStack(spacing: 5) {
            Circle().fill(ready ? .green : .orange).frame(width: 8, height: 8)
            Text(label).font(.caption2.bold())
        }
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(.ultraThinMaterial, in: Capsule())
    }

    private var unsupportedView: some View {
        VStack(spacing: 16) {
            Image(systemName: "faceid").font(.system(size: 48))
            Text("Face tracking needs the TrueDepth front camera.")
                .multilineTextAlignment(.center)
            Button("Close") { dismiss() }.buttonStyle(.borderedProminent)
        }
        .padding()
    }

    private func captureFrame() {
        // Use the buffered depth frame, not the live one (which usually has no depth).
        guard let frame = controller.lastDepthFrame ?? controller.session?.currentFrame else {
            errorText = "No camera frame yet — wait a moment."
            return
        }
        if sessionFolder == nil {
            let base = uniqueBase(for: name)
            let folder = library.documentsURL.appendingPathComponent("\(base) Face", isDirectory: true)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            sessionFolder = folder
        }
        guard let folder = sessionFolder else { return }
        if FaceRawCapture.save(frame, to: folder, index: captureCount) {
            captureCount += 1
        } else {
            errorText = "No depth/face in view — hold your whole face ~30 cm away in good light."
        }
    }

    private func done() {
        // Raw frames are already persisted in Documents; nothing else to write.
        dismiss()
    }

    private func uniqueBase(for rawName: String) -> String {
        let fm = FileManager.default
        var base = rawName.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "/", with: "-")
        if base.isEmpty { base = "Face" }
        var candidate = base
        var n = 2
        while fm.fileExists(atPath: library.documentsURL.appendingPathComponent("\(candidate) Face").path) {
            candidate = "\(base) \(n)"; n += 1
        }
        return candidate
    }
}
