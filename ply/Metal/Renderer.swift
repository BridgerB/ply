import MetalKit
import ARKit
import simd

/// MTKViewDelegate that composites the live camera image and the accumulated
/// point cloud each frame, and asks the engine to process new depth on a
/// throttled cadence.
final class Renderer: NSObject, MTKViewDelegate {
    private let engine: ScanEngine
    private let metal: MetalContext
    private var viewportSize = CGSize(width: 1, height: 1)
    private let orientation: UIInterfaceOrientation = .portrait

    init(engine: ScanEngine) {
        self.engine = engine
        self.metal = engine.metal
        super.init()
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        viewportSize = size
    }

    func draw(in view: MTKView) {
        // Feed new LiDAR points first (throttled inside the engine).
        engine.processCurrentFrame()

        guard let frame = engine.session.currentFrame,
              let drawable = view.currentDrawable,
              let rpd = view.currentRenderPassDescriptor,
              let cmd = metal.commandQueue.makeCommandBuffer() else {
            return
        }
        engine.updateTracking(frame.camera.trackingState)

        let captured = frame.capturedImage
        guard let yTex = metal.makeTexture(captured, plane: 0, format: .r8Unorm),
              let cbcrTex = metal.makeTexture(captured, plane: 1, format: .rg8Unorm),
              let enc = cmd.makeRenderCommandEncoder(descriptor: rpd) else {
            return
        }

        // --- Camera background ---
        var uvTransform = displayToImageTransform(frame: frame)
        enc.setRenderPipelineState(metal.cameraPipeline)
        enc.setDepthStencilState(metal.backgroundDepthState)
        enc.setVertexBytes(&uvTransform, length: MemoryLayout<matrix_float3x3>.stride, index: 0)
        enc.setFragmentTexture(CVMetalTextureGetTexture(yTex), index: 0)
        enc.setFragmentTexture(CVMetalTextureGetTexture(cbcrTex), index: 1)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)

        // --- Point cloud overlay ---
        let count = engine.points.count
        if count > 0 {
            let viewMatrix = frame.camera.viewMatrix(for: orientation)
            let projection = frame.camera.projectionMatrix(
                for: orientation, viewportSize: viewportSize, zNear: 0.001, zFar: 1000)
            // Smaller points as the cloud grows: fewer overdraw fragments keeps
            // the camera preview smooth at multi-million-point scale.
            let pointSize: Float = count > 1_500_000 ? 2.0 : (count > 400_000 ? 3.0 : 5.0)
            var uniforms = RenderUniforms(
                viewProjection: projection * viewMatrix,
                pointSize: pointSize)
            enc.setRenderPipelineState(metal.pointPipeline)
            enc.setDepthStencilState(metal.pointDepthState)
            enc.setVertexBuffer(engine.points.buffer, offset: 0, index: 0)
            enc.setVertexBytes(&uniforms, length: MemoryLayout<RenderUniforms>.stride, index: 1)
            enc.drawPrimitives(type: .point, vertexStart: 0, vertexCount: count)
        }

        enc.endEncoding()
        cmd.present(drawable)
        // Hold the per-frame textures alive until the GPU is done with them.
        cmd.addCompletedHandler { _ in
            _ = (yTex, cbcrTex)
        }
        cmd.commit()
    }

    /// View-UV -> image-UV transform, from ARKit's displayTransform inverted.
    private func displayToImageTransform(frame: ARFrame) -> matrix_float3x3 {
        let display = frame.displayTransform(for: orientation, viewportSize: viewportSize)
        let t = display.inverted()
        return matrix_float3x3(
            SIMD3<Float>(Float(t.a), Float(t.b), 0),
            SIMD3<Float>(Float(t.c), Float(t.d), 0),
            SIMD3<Float>(Float(t.tx), Float(t.ty), 1))
    }
}
