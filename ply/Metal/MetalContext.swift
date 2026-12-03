import Metal
import MetalKit
import CoreVideo

/// Shared Metal objects: device, command queue, pipeline states, and the
/// CoreVideo texture cache used to wrap ARKit's CVPixelBuffers as textures.
final class MetalContext {
    let device: MTLDevice
    let commandQueue: MTLCommandQueue
    let textureCache: CVMetalTextureCache

    let unprojectPipeline: MTLComputePipelineState
    let cameraPipeline: MTLRenderPipelineState
    let pointPipeline: MTLRenderPipelineState

    // Camera background: never writes depth, always passes.
    let backgroundDepthState: MTLDepthStencilState
    // Points: standard depth test so nearer dots win.
    let pointDepthState: MTLDepthStencilState

    let colorPixelFormat: MTLPixelFormat = .bgra8Unorm
    let depthPixelFormat: MTLPixelFormat = .depth32Float

    init?() {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue(),
              let library = device.makeDefaultLibrary() else {
            return nil
        }
        self.device = device
        self.commandQueue = queue

        var cache: CVMetalTextureCache?
        CVMetalTextureCacheCreate(nil, nil, device, nil, &cache)
        guard let textureCache = cache else { return nil }
        self.textureCache = textureCache

        // Compute pipeline.
        guard let unprojectFn = library.makeFunction(name: "unprojectKernel"),
              let unproject = try? device.makeComputePipelineState(function: unprojectFn) else {
            return nil
        }
        self.unprojectPipeline = unproject

        // Camera background pipeline.
        let bgDesc = MTLRenderPipelineDescriptor()
        bgDesc.vertexFunction = library.makeFunction(name: "cameraVertex")
        bgDesc.fragmentFunction = library.makeFunction(name: "cameraFragment")
        bgDesc.colorAttachments[0].pixelFormat = colorPixelFormat
        bgDesc.depthAttachmentPixelFormat = depthPixelFormat
        guard let cameraPipeline = try? device.makeRenderPipelineState(descriptor: bgDesc) else {
            return nil
        }
        self.cameraPipeline = cameraPipeline

        // Point-cloud pipeline.
        let ptDesc = MTLRenderPipelineDescriptor()
        ptDesc.vertexFunction = library.makeFunction(name: "pointVertex")
        ptDesc.fragmentFunction = library.makeFunction(name: "pointFragment")
        ptDesc.colorAttachments[0].pixelFormat = colorPixelFormat
        ptDesc.depthAttachmentPixelFormat = depthPixelFormat
        guard let pointPipeline = try? device.makeRenderPipelineState(descriptor: ptDesc) else {
            return nil
        }
        self.pointPipeline = pointPipeline

        let bgDepth = MTLDepthStencilDescriptor()
        bgDepth.depthCompareFunction = .always
        bgDepth.isDepthWriteEnabled = false
        self.backgroundDepthState = device.makeDepthStencilState(descriptor: bgDepth)!

        let ptDepth = MTLDepthStencilDescriptor()
        ptDepth.depthCompareFunction = .less
        ptDepth.isDepthWriteEnabled = true
        self.pointDepthState = device.makeDepthStencilState(descriptor: ptDepth)!
    }

    /// Wrap one plane of a CVPixelBuffer as a Metal texture. The returned
    /// CVMetalTexture must be held alive until the GPU finishes using it.
    func makeTexture(_ pixelBuffer: CVPixelBuffer,
                     plane: Int,
                     format: MTLPixelFormat) -> CVMetalTexture? {
        let width = CVPixelBufferGetWidthOfPlane(pixelBuffer, plane)
        let height = CVPixelBufferGetHeightOfPlane(pixelBuffer, plane)
        var texture: CVMetalTexture?
        let status = CVMetalTextureCacheCreateTextureFromImage(
            nil, textureCache, pixelBuffer, nil,
            format, width, height, plane, &texture)
        return status == kCVReturnSuccess ? texture : nil
    }
}
