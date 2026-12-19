import SwiftUI
import ARKit
import RealityKit
import AVFoundation

struct IndoorViewer: UIViewControllerRepresentable {
    let running: Bool
    func makeUIViewController(context: Context) -> IndoorController { IndoorController() }
    func updateUIViewController(_ controller: IndoorController, context: Context) {
        controller.running = running
        controller.sync()
    }
    static func dismantleUIViewController(_ controller: IndoorController, coordinator: ()) {
        controller.running = false
        controller.sync()
    }
}

final class IndoorController: UIViewController {
    var running = false
    private let camera = ARView(frame: .zero, cameraMode: .ar, automaticallyConfigureSession: false)
    private let hint = UILabel()
    private var timer: CADisplayLink?
    private var asked = false
    private var anchor: AnchorEntity?
    private var candidate: (id: UUID, point: SIMD3<Float>, start: TimeInterval)?
    private var lastFrame: TimeInterval = -1
    private var lastUpdate: TimeInterval = 0
    private var stableSince: TimeInterval?
    private var hasRun = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        camera.frame = view.bounds
        camera.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(camera)
        hint.textColor = .white
        hint.textAlignment = .center
        hint.numberOfLines = 0
        hint.font = .preferredFont(forTextStyle: .subheadline)
        hint.backgroundColor = UIColor.black.withAlphaComponent(0.65)
        hint.layer.cornerRadius = 14
        hint.clipsToBounds = true
        hint.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(hint)
        NSLayoutConstraint.activate([
            hint.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 18),
            hint.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -18),
            hint.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -24),
            hint.heightAnchor.constraint(greaterThanOrEqualToConstant: 58)
        ])
        hint.text = "室内私测 · 请缓慢扫过桌面或地面"
        sync()
    }

    func sync() {
        guard isViewLoaded else { return }
        guard running else {
            timer?.invalidate()
            timer = nil
            camera.session.pause()
            suspend()
            return
        }
        guard ARWorldTrackingConfiguration.isSupported else {
            hint.text = "设备不支持 ARKit 世界跟踪"
            return
        }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: break
        case .notDetermined:
            if !asked {
                asked = true
                AVCaptureDevice.requestAccess(for: .video) { [weak self] _ in
                    DispatchQueue.main.async { self?.sync() }
                }
            }
            return
        default:
            hint.text = "请在系统设置中允许相机访问"
            return
        }
        guard timer == nil else { return }
        let config = ARWorldTrackingConfiguration()
        config.worldAlignment = .gravity
        config.planeDetection = [.horizontal]
        camera.session.run(config, options: hasRun ? [] : [.resetTracking, .removeExistingAnchors])
        hasRun = true
        let link = CADisplayLink(target: self, selector: #selector(sample))
        link.preferredFramesPerSecond = 20
        link.add(to: .main, forMode: .common)
        timer = link
    }

    private func suspend() {
        anchor?.isEnabled = false
        candidate = nil
        stableSince = nil
        hint.text = anchor == nil ? "缓慢扫过光线充足、有纹理的桌面或地面" : "跟踪暂停 · 请回到刚才的视角"
    }

    @objc private func sample() {
        guard let frame = camera.session.currentFrame, case .normal = frame.camera.trackingState else {
            suspend()
            return
        }
        if frame.timestamp == lastFrame {
            if CACurrentMediaTime() - lastUpdate > 0.35 { suspend() }
            return
        }
        lastFrame = frame.timestamp
        lastUpdate = CACurrentMediaTime()
        if stableSince == nil { stableSince = frame.timestamp }
        guard frame.timestamp - (stableSince ?? frame.timestamp) > 0.45 else { return }
        if let fixed = anchor {
            fixed.isEnabled = true
            hint.text = "室内私测 · 已固定，可绕行查看"
            return
        }
        let center = CGPoint(x: camera.bounds.midX, y: camera.bounds.midY)
        guard let hit = camera.raycast(from: center, allowing: .existingPlaneGeometry, alignment: .horizontal).first,
              let plane = hit.anchor as? ARPlaneAnchor else {
            candidate = nil
            hint.text = "请斜向下对准桌面或地面，缓慢扫过表面"
            return
        }
        let p = hit.worldTransform.columns.3
        let q = frame.camera.transform.columns.3
        let point = SIMD3<Float>(p.x, p.y, p.z)
        let distance = simd_distance(point, SIMD3<Float>(q.x, q.y, q.z))
        guard distance > 0.32, distance < 3, q.y - p.y > 0.12 else {
            candidate = nil
            hint.text = "请对准 0.3 至 3 米内的水平表面"
            return
        }
        guard let first = candidate, first.id == plane.identifier,
              simd_distance(first.point, point) < 0.09, abs(first.point.y - point.y) < 0.012 else {
            candidate = (plane.identifier, point, frame.timestamp)
            hint.text = "已识别平面 · 保持片刻，无需点击"
            return
        }
        guard frame.timestamp - first.start >= 0.55 else { return }
        // One world-space transform. Subsequent plane and camera updates never rewrite it.
        let fixed = AnchorEntity(world: SIMD3<Float>(first.point.x, point.y, first.point.z))
        fixed.addChild(Self.pavilion())
        camera.scene.addAnchor(fixed)
        anchor = fixed
        candidate = nil
    }

    private static func pavilion() -> Entity {
        let root = Entity()
        func block(_ size: SIMD3<Float>, _ position: SIMD3<Float>, _ color: UIColor) {
            let part = ModelEntity(mesh: .generateBox(size: size), materials: [SimpleMaterial(color: color, isMetallic: false)])
            part.position = position
            root.addChild(part)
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
        return root
    }
}
