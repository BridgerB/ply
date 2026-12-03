import SwiftUI
import ARKit
import SceneKit
import simd

/// Holds the latest ARKit face-mesh snapshot so the SwiftUI layer can grab it
/// on capture, independent of SwiftUI invalidation.
final class FaceCaptureController {
    private(set) var vertices: [simd_float3] = []
    private(set) var indices: [Int16] = []
    weak var session: ARSession?
    /// Most recent frame that actually carried a TrueDepth depth map AND a
    /// tracked face — captures use this, not the (often depth-less) live frame.
    var lastDepthFrame: ARFrame?

    func update(vertices: [simd_float3], indices: [Int16]) {
        self.vertices = vertices
        self.indices = indices
    }
}

/// ARSCNView running `ARFaceTrackingConfiguration` (front TrueDepth camera),
/// drawing the detected face mesh as a wireframe and feeding the live geometry
/// to the controller.
struct ARFaceView: UIViewRepresentable {
    let controller: FaceCaptureController
    @Binding var faceFound: Bool
    @Binding var depthReady: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(controller: controller,
                    faceState: { found in DispatchQueue.main.async { self.faceFound = found } },
                    depthState: { ready in DispatchQueue.main.async { self.depthReady = ready } })
    }

    func makeUIView(context: Context) -> ARSCNView {
        let view = ARSCNView(frame: .zero)
        view.delegate = context.coordinator
        view.automaticallyUpdatesLighting = true
        context.coordinator.sceneView = view
        controller.session = view.session

        let config = ARFaceTrackingConfiguration()
        config.maximumNumberOfTrackedFaces = 1
        if ARFaceTrackingConfiguration.isSupported {
            view.session.run(config, options: [.resetTracking, .removeExistingAnchors])
        }
        return view
    }

    func updateUIView(_ uiView: ARSCNView, context: Context) {}

    static func dismantleUIView(_ uiView: ARSCNView, coordinator: Coordinator) {
        uiView.session.pause()
    }

    final class Coordinator: NSObject, ARSCNViewDelegate {
        weak var sceneView: ARSCNView?
        let controller: FaceCaptureController
        let faceState: (Bool) -> Void
        let depthState: (Bool) -> Void

        init(controller: FaceCaptureController,
             faceState: @escaping (Bool) -> Void,
             depthState: @escaping (Bool) -> Void) {
            self.controller = controller
            self.faceState = faceState
            self.depthState = depthState
        }

        func renderer(_ renderer: SCNSceneRenderer, nodeFor anchor: ARAnchor) -> SCNNode? {
            guard anchor is ARFaceAnchor,
                  let device = sceneView?.device,
                  let geometry = ARSCNFaceGeometry(device: device) else { return nil }
            geometry.firstMaterial?.fillMode = .lines
            geometry.firstMaterial?.diffuse.contents = UIColor.cyan
            return SCNNode(geometry: geometry)
        }

        func renderer(_ renderer: SCNSceneRenderer, didUpdate node: SCNNode, for anchor: ARAnchor) {
            guard let faceAnchor = anchor as? ARFaceAnchor,
                  let faceGeometry = node.geometry as? ARSCNFaceGeometry else { return }
            faceGeometry.update(from: faceAnchor.geometry)
            controller.update(vertices: faceAnchor.geometry.vertices,
                              indices: faceAnchor.geometry.triangleIndices)
            faceState(faceAnchor.isTracked)

            // Buffer the latest frame that actually carries depth, so a capture
            // never lands on a depth-less frame.
            if faceAnchor.isTracked,
               let frame = sceneView?.session.currentFrame,
               frame.capturedDepthData != nil {
                controller.lastDepthFrame = frame
                depthState(true)
            }
        }

        func renderer(_ renderer: SCNSceneRenderer, didRemove node: SCNNode, for anchor: ARAnchor) {
            faceState(false)
            depthState(false)
        }
    }
}
