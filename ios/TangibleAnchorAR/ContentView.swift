import SwiftUI
import ARKit
import WebKit
import CoreLocation
import AVFoundation

private struct Destination: Identifiable {
    let id = UUID()
    let server: String
    let url: URL

    init?(_ link: URL) {
        guard link.scheme == "tangibleanchor", link.host == "watch",
              let args = URLComponents(url: link, resolvingAgainstBaseURL: false)?.queryItems,
              let address = args.first(where: { $0.name == "server" })?.value,
              var parts = URLComponents(string: address),
              parts.scheme == "https", let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.path.isEmpty,
              parts.query == nil, parts.fragment == nil else { return nil }
        let site = args.first(where: { $0.name == "site" })?.value ?? ""
        guard site != "test", site.range(of: "^[a-zA-Z0-9_-]{0,100}$", options: .regularExpression) != nil else { return nil }
        server = address
        parts.path = "/watch.html"
        parts.query = "mode=arkit"
        parts.fragment = site.isEmpty ? nil : site
        guard let result = parts.url else { return nil }
        url = result
    }
}

struct ContentView: View {
    @AppStorage("viewerOrigin") private var origin = ""
    @State private var active: Destination?
    @State private var pending: Destination?
    @State private var prompt = false
    @State private var indoor = false
    @Environment(\.scenePhase) private var phase

    var body: some View {
        ZStack(alignment: .topTrailing) {
            if indoor {
                IndoorViewer(running: phase == .active).ignoresSafeArea()
                Button("退出") { indoor = false }
                    .padding(12).background(.regularMaterial, in: Capsule()).padding()
            } else if let target = active {
                Viewer(url: target.url, running: phase == .active)
                    .id(target.id).ignoresSafeArea()
                Button("退出") { active = nil }
                    .padding(12).background(.regularMaterial, in: Capsule()).padding()
            } else {
                VStack(spacing: 18) {
                    Image(systemName: "viewfinder").font(.largeTitle)
                    Text("具象锚点").font(.title.bold())
                    Text("从网站开启附近实景，自动查看已发布作品。").multilineTextAlignment(.center)
                    Button("室内私测 · 自动固定小楼") { indoor = true }
                        .buttonStyle(.borderedProminent)
                    if !origin.isEmpty {
                        Button("查看附近作品") {
                            var link = URLComponents(string: "tangibleanchor://watch")
                            link?.queryItems = [URLQueryItem(name: "server", value: origin)]
                            if let url = link?.url { active = Destination(url) }
                        }.buttonStyle(.borderedProminent)
                        Button("忘记此服务器") { origin = "" }
                    }
                }.padding().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onOpenURL { url in
            if url.scheme == "tangibleanchor", url.host == "indoor" {
                active = nil
                pending = nil
                prompt = false
                indoor = true
                return
            }
            guard let target = Destination(url) else { return }
            indoor = false
            if target.server == origin { active = target }
            else { pending = target; prompt = true }
        }
        .alert("信任此网站？", isPresented: $prompt) {
            Button("取消", role: .cancel) { pending = nil }
            Button("允许查看") {
                if let next = pending { origin = next.server; active = next }
                pending = nil
            }
        } message: {
            Text("该网站的页面将读取设备位置和姿态来显示附近作品。仅允许你信任的服务器。\n\(pending?.server ?? "")")
        }
    }
}

private struct Viewer: UIViewControllerRepresentable {
    let url: URL
    let running: Bool
    func makeUIViewController(context: Context) -> CameraController {
        let controller = CameraController()
        controller.url = url
        return controller
    }
    func updateUIViewController(_ controller: CameraController, context: Context) {
        controller.foreground = running
        controller.sync()
    }
    static func dismantleUIViewController(_ controller: CameraController, coordinator: ()) {
        controller.foreground = false
        controller.sync()
        controller.web.stopLoading()
        controller.web.navigationDelegate = nil
    }
}

private final class Marker: NSObject, WKScriptMessageHandler {
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {}
}

private final class CameraController: UIViewController, CLLocationManagerDelegate, WKNavigationDelegate {
    var url: URL!
    var foreground = false
    private let ar = ARSCNView(frame: .zero)
    private let gps = CLLocationManager()
    private let label = UILabel()
    private var link: CADisplayLink?
    private var ready = false
    private var busy = false
    private var reset = true
    private var fix: CLLocation?
    private var previousTime: TimeInterval = -1
    private var lastFrameAt: TimeInterval = 0
    private var asked = false
    let web: WKWebView = {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.userContentController.add(Marker(), name: "anchorViewer")
        return WKWebView(frame: .zero, configuration: config)
    }()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        web.isOpaque = false
        web.backgroundColor = .clear
        web.scrollView.backgroundColor = .clear
        web.scrollView.contentInsetAdjustmentBehavior = .never
        web.isUserInteractionEnabled = false
        ar.automaticallyUpdatesLighting = false
        web.navigationDelegate = self
        for child in [ar as UIView, web as UIView] {
            child.frame = view.bounds
            child.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            view.addSubview(child)
        }
        label.textColor = .white
        label.backgroundColor = UIColor.black.withAlphaComponent(0.65)
        label.numberOfLines = 0
        label.textAlignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(label)
        NSLayoutConstraint.activate([
            label.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            label.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            label.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24)
        ])
        label.text = "正在连接作品服务器…"
        gps.delegate = self
        gps.desiredAccuracy = kCLLocationAccuracyBest
        web.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData))
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        decisionHandler(action.request.url?.absoluteString.split(separator: "#").first == url.absoluteString.split(separator: "#").first && action.targetFrame?.isMainFrame == true ? .allow : .cancel)
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        web.evaluateJavaScript("typeof window.receiveAnchorFrame === 'function'") { [weak self] result, _ in
            guard let self = self else { return }
            self.ready = result as? Bool == true
            if self.ready { self.sync() }
            else { self.label.text = "请更新网站的 iPhone AR 查看页面" }
        }
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        label.text = "无法连接服务器，请检查局域网和 HTTPS 证书。\n" + error.localizedDescription
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        label.text = error.localizedDescription
    }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        ready = false
        sync()
        webView.reload()
    }
    func sync() {
        guard isViewLoaded else { return }
        guard foreground && ready else {
            link?.invalidate()
            link = nil
            gps.stopUpdatingLocation()
            ar.session.pause()
            web.isHidden = true
            fix = nil
            reset = true
            return
        }
        guard ARWorldTrackingConfiguration.isSupported, CLLocationManager.headingAvailable() else {
            label.text = "设备不支持 ARKit 或指南针"
            return
        }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .notDetermined:
            if !asked {
                asked = true
                AVCaptureDevice.requestAccess(for: .video) { [weak self] _ in
                    DispatchQueue.main.async { self?.sync() }
                }
            }
            return
        case .authorized: break
        default: label.text = "请在设置中允许相机访问"; return
        }
        switch gps.authorizationStatus {
        case .notDetermined: gps.requestWhenInUseAuthorization(); return
        case .authorizedAlways, .authorizedWhenInUse: break
        default:
            label.text = "请在设置中允许使用期间定位"
            fix = nil
            web.isHidden = true
            return
        }
        guard link == nil else { return }
        label.text = "等待定位，请缓慢移动手机"
        gps.startUpdatingLocation()
        let config = ARWorldTrackingConfiguration()
        config.worldAlignment = .gravityAndHeading
        ar.session.run(config, options: [.resetTracking, .removeExistingAnchors])
        let timer = CADisplayLink(target: self, selector: #selector(tick))
        timer.preferredFramesPerSecond = 30
        timer.add(to: .main, forMode: .common)
        link = timer
    }
    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) { sync() }
    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) { fix = locations.last }
    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) { fix = nil }

    private func array(_ m: simd_float4x4) -> [Float] {
        (0..<4).flatMap { i in [m[i].x, m[i].y, m[i].z, m[i].w] }
    }
    @objc private func tick() {
        guard foreground, ready, !busy else { return }
        guard let loc = fix, loc.horizontalAccuracy >= 0, loc.horizontalAccuracy <= 50,
              abs(loc.timestamp.timeIntervalSinceNow) < 25 else {
            label.text = "等待更准确的位置，请开启精确定位"
            web.isHidden = true
            return
        }
        if let frame = ar.session.currentFrame, previousTime != frame.timestamp {
            previousTime = frame.timestamp
            lastFrameAt = CACurrentMediaTime()
        }
        guard let frame = ar.session.currentFrame, case .normal = frame.camera.trackingState,
              CACurrentMediaTime() - lastFrameAt < 0.5, view.bounds.width > 0 else {
            web.isHidden = true
            label.text = "跟踪暂停，请对准有纹理且光线充足的区域"
            return
        }
        let orientation = view.window?.windowScene?.interfaceOrientation ?? .portrait
        let world = frame.camera.viewMatrix(for: orientation).inverse
        var projection = frame.camera.projectionMatrix(for: orientation, viewportSize: view.bounds.size, zNear: 0.1, zFar: 15000)
        // Three.js uses the OpenGL clip depth range.
        projection[2][2] = -15000.1 / 14999.9
        projection[3][2] = -3000 / 14999.9
        let position: [String: Double] = ["latitude": loc.coordinate.latitude, "longitude": loc.coordinate.longitude,
            "accuracy": loc.horizontalAccuracy, "time": loc.timestamp.timeIntervalSince1970 * 1000]
        let payload: [String: Any] = ["world": array(world), "projection": array(projection), "fix": position, "reset": reset]
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let json = String(data: data, encoding: .utf8) else { return }
        busy = true
        web.evaluateJavaScript("window.receiveAnchorFrame(" + json + ")") { [weak self] _, error in
            guard let self = self else { return }
            self.busy = false
            guard self.foreground, self.ready else { return }
            self.web.isHidden = error != nil
            self.label.text = error?.localizedDescription
            if error == nil { self.reset = false }
        }
    }
}
