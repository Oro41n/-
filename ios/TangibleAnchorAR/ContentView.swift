import SwiftUI
import RealityKit
import ARKit

struct ContentView: View {
    @State private var reset = 0
    @State private var status = "缓慢扫过桌面，轻点放置建筑"
    var body: some View {
        ZStack(alignment: .bottom) {
            Room(reset: reset, status: $status).ignoresSafeArea()
            VStack(spacing: 12) {
                Text(status).font(.headline)
                Button("重新放置") {
                    reset += 1
                    status = "轻点桌面放置建筑"
                }.buttonStyle(.borderedProminent)
            }.padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20)).padding()
        }
    }
}

struct Room: UIViewRepresentable {
    let reset: Int
    @Binding var status: String
    func makeCoordinator() -> Placement { Placement($status) }
    func makeUIView(context: Context) -> ARView {
        let view = ARView(frame: .zero, cameraMode: .ar, automaticallyConfigureSession: false)
        guard ARWorldTrackingConfiguration.isSupported else {
            DispatchQueue.main.async { status = "设备不支持 ARKit 世界跟踪" }
            return view
        }
        let config = ARWorldTrackingConfiguration()
        config.planeDetection = [.horizontal]
        view.session.run(config)
        view.addGestureRecognizer(UITapGestureRecognizer(target: context.coordinator, action: #selector(Placement.place(_:))))
        return view
    }
    func updateUIView(_ view: ARView, context: Context) {
        let p = context.coordinator
        if p.version != reset {
            p.anchor?.removeFromParent()
            if let old = p.anchor { view.scene.removeAnchor(old) }
            p.anchor = nil
            p.version = reset
        }
    }
    static func dismantleUIView(_ view: ARView, coordinator: Placement) { view.session.pause() }
}

@MainActor final class Placement: NSObject {
    var version = 0
    var anchor: AnchorEntity?
    let status: Binding<String>
    init(_ value: Binding<String>) { status = value; super.init() }

    @objc func place(_ tap: UITapGestureRecognizer) {
        guard anchor == nil, let view = tap.view as? ARView else { return }
        guard let frame = view.session.currentFrame, case .normal = frame.camera.trackingState,
              let hit = view.raycast(from: tap.location(in: view), allowing: .existingPlaneGeometry, alignment: .horizontal).first else {
            status.wrappedValue = "请在光线充足处扫过有纹理的桌面，再点一下"
            return
        }
        let base = AnchorEntity(world: hit.worldTransform)
        func block(_ size: SIMD3<Float>, _ point: SIMD3<Float>, _ color: UIColor) {
            let piece = ModelEntity(mesh: .generateBox(size: size), materials: [SimpleMaterial(color: color, isMetallic: false)])
            piece.position = point
            base.addChild(piece)
        }
        block([0.22,0.008,0.16],[0,0.004,0],.darkGray)
        for floor in 0..<3 {
            let y = Float(floor)*0.047 + 0.028
            block([0.15,0.04,0.10],[0,y,0],UIColor(red:0.09,green:0.24,blue:0.36,alpha:1))
            block([0.18,0.007,0.13],[0,y+0.0235,0],.white)
            for i in -2...2 {
                block([0.006,0.04,0.108],[Float(i)*0.032,y,0],.systemOrange)
            }
        }
        view.scene.addAnchor(base)
        anchor = base
        status.wrappedValue = "已放置 · 可上下移动手机观察"
    }
}
