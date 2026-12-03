import SwiftUI
import MetalKit

/// Hosts the MTKView driven by `Renderer`, showing the live camera + point cloud.
struct MetalPointCloudView: UIViewRepresentable {
    let engine: ScanEngine

    func makeCoordinator() -> Renderer {
        Renderer(engine: engine)
    }

    func makeUIView(context: Context) -> MTKView {
        let view = MTKView(frame: .zero, device: engine.metal.device)
        view.colorPixelFormat = engine.metal.colorPixelFormat
        view.depthStencilPixelFormat = engine.metal.depthPixelFormat
        view.preferredFramesPerSecond = 60
        view.isOpaque = true
        view.delegate = context.coordinator
        return view
    }

    func updateUIView(_ uiView: MTKView, context: Context) {}
}
