import SwiftUI
import RealityKit
import ARKit

struct ContentView: View {
    var body: some View { ARViewContainer().ignoresSafeArea() }
}

struct ARViewContainer: UIViewRepresentable {
    func makeUIView(context: Context) -> ARView {
        let view = ARView(frame: .zero)
        let config = ARWorldTrackingConfiguration()
        config.planeDetection = [.horizontal, .vertical]
        config.worldAlignment = .gravity
        if ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh) { config.sceneReconstruction = .mesh }
        view.session.run(config)
        let anchor = AnchorEntity(world: SIMD3<Float>(0, 0, -3))
        let box = ModelEntity(mesh: .generateBox(size: 0.8), materials: [SimpleMaterial(color: .systemBlue, isMetallic: false)])
        box.position.y = 0.4
        anchor.addChild(box)
        view.scene.addAnchor(anchor)
        return view
    }
    func updateUIView(_ uiView: ARView, context: Context) {}
}
