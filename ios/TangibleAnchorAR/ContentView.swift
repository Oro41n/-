import SwiftUI
import ARKit
import WebKit
import AVFoundation
import Foundation

private let anchorWriteKey = "7f4c2a91d5e84b0ea6c3f19d2b74e850"
private let anchorSite = "default"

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
    @State private var note = ""
    @Environment(\.scenePhase) private var phase

    var body: some View {
        ZStack(alignment: .topTrailing) {
            if indoor {
                IndoorViewer(running: phase == .active).ignoresSafeArea()
                Button("退出") { indoor = false }
                    .padding(12).background(.regularMaterial, in: Capsule()).padding()
            } else if let target = active {
                Viewer(url: target.url, server: target.server, running: phase == .active)
                    .id(target.id).ignoresSafeArea()
                Button("退出") { active = nil }
                    .padding(12).background(.regularMaterial, in: Capsule()).padding()
            } else {
                VStack(spacing: 18) {
                    Image(systemName: "viewfinder").font(.largeTitle)
                    Text("具象锚点").font(.title.bold())
                    Text("从网站开启附近实景，对准地面点一下即可固定建筑；之后打开会自动复原到原位。").multilineTextAlignment(.center)
                    Button("室内私测 · 自动固定小楼") { indoor = true }
                        .buttonStyle(.borderedProminent)
                    if !origin.isEmpty {
                        Button("查看附近作品") {
                            var link = URLComponents(string: "tangibleanchor://watch")
                            link?.queryItems = [URLQueryItem(name: "server", value: origin)]
                            if let url = link?.url { active = Destination(url) }
                        }.buttonStyle(.borderedProminent)
                        Button("清除已保存的地面锚点") { clearAnchors() }
                        Button("忘记此服务器") { origin = ""; note = "" }
                    }
                    if !note.isEmpty { Text(note).font(.footnote).foregroundStyle(.secondary) }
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
            Text("该网站的页面将读取设备位置和姿态来显示附近作品，并可在你的服务器上保存地面锚点。仅允许你信任的服务器。\n\(pending?.server ?? "")")
        }
    }

    private func clearAnchors() {
        guard let u = URL(string: origin + "/api/v1/ar-anchor/" + anchorSite) else { return }
        var req = URLRequest(url: u)
        req.httpMethod = "DELETE"
        req.setValue(anchorWriteKey, forHTTPHeaderField: "X-Anchor-Key")
        req.timeoutInterval = 15
        URLSession.shared.dataTask(with: req) { _, resp, _ in
            DispatchQueue.main.async {
                if let h = resp as? HTTPURLResponse, h.statusCode == 200 {
                    note = "已清除保存的地面锚点，再进入即可重新放置。"
                } else {
                    note = "清除失败，请检查网络后重试。"
                }
            }
        }.resume()
    }
}

private struct Viewer: UIViewControllerRepresentable {
    let url: URL
    let server: String
    let running: Bool
    func makeUIViewController(context: Context) -> CameraController {
        let controller = CameraController()
        controller.url = url
        controller.server = server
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

private final class CameraController: UIViewController, WKNavigationDelegate {
    var url: URL!
    var server = ""
    var foreground = false
    private let ar = ARSCNView(frame: .zero)
    private let label = UILabel()
    private var link: CADisplayLink?
    private var ready = false
    private var busy = false
    private var reset = true
    private var justStarted = true
    private var previousTime: TimeInterval = -1
    private var lastFrameAt: TimeInterval = 0
    private var asked = false
    private var recordLoaded = false
    private var placementsLoaded = false
    private var placementId: String?
    private var savedWorldMap: Data?
    private var savedAnchors: [[String: Any]] = []
    private var currentAnchors: [[String: Any]] = []
    private var runtimeAnchors: [ARAnchor] = []
    private var waitingRelocalization = false
    private var mapActive = false
    private var sessionStartAt: TimeInterval = 0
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
        let tap = UITapGestureRecognizer(target: self, action: #selector(onTap(_:)))
        view.addGestureRecognizer(tap)
        loadPlacements()
        fetchAnchorRecord()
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
        label.text = "无法连接服务器，请检查网络与 HTTPS 证书。\n" + error.localizedDescription
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        label.text = error.localizedDescription
    }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        ready = false
        sync()
        webView.reload()
    }

    private func loadPlacements() {
        guard let u = URL(string: server + "/api/v1/placements") else { placementsLoaded = true; sync(); return }
        URLSession.shared.dataTask(with: u) { [weak self] data, _, _ in
            DispatchQueue.main.async {
                guard let self = self else { return }
                if let data = data,
                   let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let payload = obj["data"] as? [String: Any],
                   let list = payload["items"] as? [[String: Any]] {
                    let live = list.filter { ($0["status"] as? String) == "live" }
                    let site = URLComponents(url: self.url, resolvingAgainstBaseURL: false)?.fragment ?? ""
                    let matched = live.first(where: { ($0["id"] as? String) == site })
                    self.placementId = (matched?["id"] as? String) ?? (live.first?["id"] as? String)
                }
                self.placementsLoaded = true
                self.sync()
            }
        }.resume()
    }

    private func fetchAnchorRecord() {
        guard let u = URL(string: server + "/api/v1/ar-anchor/" + anchorSite) else { recordLoaded = true; sync(); return }
        URLSession.shared.dataTask(with: u) { [weak self] data, _, _ in
            DispatchQueue.main.async {
                guard let self = self else { return }
                if let data = data,
                   let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let payload = obj["data"] as? [String: Any] {
                    if let anchors = payload["anchors"] as? [[String: Any]], !anchors.isEmpty { self.savedAnchors = anchors }
                    if let b64 = payload["worldMap"] as? String, let wm = Data(base64Encoded: b64) { self.savedWorldMap = wm }
                }
                self.recordLoaded = true
                self.sync()
            }
        }.resume()
    }

    private func decodeWorldMap(_ data: Data) -> ARWorldMap? {
        guard let obj = try? NSKeyedUnarchiver.unarchivedObject(ofClass: ARWorldMap.self, from: data) else { return nil }
        return obj as? ARWorldMap
    }

    func sync() {
        guard isViewLoaded else { return }
        guard foreground && ready && recordLoaded && placementsLoaded else {
            link?.invalidate()
            link = nil
            ar.session.pause()
            web.isHidden = true
            reset = true
            return
        }
        guard ARWorldTrackingConfiguration.isSupported else {
            label.text = "设备不支持 ARKit 世界跟踪"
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
        if placementId == nil && savedAnchors.isEmpty {
            label.text = "服务器上暂无可放置的作品"
            return
        }
        guard link == nil else { return }
        startSession()
    }

    private func startSession() {
        let config = ARWorldTrackingConfiguration()
        config.worldAlignment = .gravity
        config.planeDetection = [.horizontal]
        var usingMap = false
        if let data = savedWorldMap, let map = decodeWorldMap(data) {
            config.initialWorldMap = map
            usingMap = true
        }
        mapActive = usingMap
        waitingRelocalization = usingMap
        currentAnchors = []
        runtimeAnchors = []
        if !usingMap { savedAnchors = [] }
        justStarted = true
        sessionStartAt = CACurrentMediaTime()
        label.text = usingMap ? "正在识别现场，请对准原位置缓慢扫动手机" : "把手机稍微朝下对准地面，轻点一下放置建筑"
        ar.session.run(config, options: [.resetTracking, .removeExistingAnchors])
        let timer = CADisplayLink(target: self, selector: #selector(tick))
        timer.preferredFramesPerSecond = 60
        timer.add(to: .main, forMode: .common)
        link = timer
    }

    private func restartFresh() {
        let config = ARWorldTrackingConfiguration()
        config.worldAlignment = .gravity
        config.planeDetection = [.horizontal]
        mapActive = false
        waitingRelocalization = false
        savedWorldMap = nil
        savedAnchors = []
        currentAnchors = []
        runtimeAnchors = []
        justStarted = true
        sessionStartAt = CACurrentMediaTime()
        label.text = "没认出原位置 · 把手机稍微朝下对准地面，轻点一下重新放置"
        ar.session.run(config, options: [.resetTracking, .removeExistingAnchors])
    }

    @objc private func onTap(_ gesture: UITapGestureRecognizer) {
        guard foreground, ready else { return }
        if !currentAnchors.isEmpty {
            label.text = "已固定 · 如需挪动，请到首页「清除已保存的地面锚点」后再放置"
            return
        }
        guard let pid = placementId else {
            label.text = "服务器上没有可放置的作品"
            return
        }
        guard let frame = ar.session.currentFrame, case .normal = frame.camera.trackingState else { return }
        let point = gesture.location(in: ar)
        var hits: [ARRaycastResult] = []
        if let q = ar.raycastQuery(from: point, allowing: .existingPlaneGeometry, alignment: .horizontal) {
            hits = ar.session.raycast(q)
        }
        if hits.isEmpty, let q = ar.raycastQuery(from: point, allowing: .estimatedPlane, alignment: .horizontal) {
            hits = ar.session.raycast(q)
        }
        guard let hit = hits.first else {
            label.text = "没对准地面 · 把手机稍微朝下，扫一下地面再点"
            return
        }
        let anchor = ARAnchor(name: pid, transform: hit.worldTransform)
        for a in runtimeAnchors { ar.session.remove(anchor: a) }
        runtimeAnchors = [anchor]
        ar.session.add(anchor: anchor)
        currentAnchors = [["name": pid, "world": array(hit.worldTransform)]]
        label.text = "已固定到点到的地面 · 正在保存位置…"
        saveWorldMap()
    }

    private func saveWorldMap() {
        let anchors = currentAnchors
        ar.session.getCurrentWorldMap { [weak self] map, error in
            guard let self = self else { return }
            guard let map = map, error == nil,
                  let data = try? NSKeyedArchiver.archivedData(withRootObject: map, requiringSecureCoding: true) else {
                DispatchQueue.main.async { self.label.text = "保存失败 · 请对着地面缓慢扫一下再试" }
                return
            }
            DispatchQueue.main.async {
                self.savedWorldMap = data
                self.saveRecord(data: data, anchors: anchors)
            }
        }
    }

    private func saveRecord(data: Data, anchors: [[String: Any]]) {
        guard let u = URL(string: server + "/api/v1/ar-anchor/" + anchorSite) else { return }
        var req = URLRequest(url: u)
        req.httpMethod = "PUT"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(anchorWriteKey, forHTTPHeaderField: "X-Anchor-Key")
        req.timeoutInterval = 30
        let body: [String: Any] = ["worldMap": data.base64EncodedString(), "anchors": anchors]
        guard let json = try? JSONSerialization.data(withJSONObject: body) else { return }
        req.httpBody = json
        URLSession.shared.dataTask(with: req) { [weak self] _, resp, _ in
            DispatchQueue.main.async {
                guard let self = self else { return }
                if let h = resp as? HTTPURLResponse, h.statusCode == 200 {
                    self.savedAnchors = anchors
                    self.mapActive = true
                    self.label.text = "已固定并保存 · 下次打开会自动出现在原位"
                    DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                        guard let self = self else { return }
                        if self.label.text == "已固定并保存 · 下次打开会自动出现在原位" { self.label.text = nil }
                    }
                } else {
                    self.label.text = "已固定，但保存到服务器失败，请检查网络"
                }
            }
        }.resume()
    }

    private func array(_ m: simd_float4x4) -> [Float] {
        (0..<4).flatMap { i in [m[i].x, m[i].y, m[i].z, m[i].w] }
    }

    @objc private func tick() {
        guard foreground, ready, !busy else { return }
        guard let frame = ar.session.currentFrame else { web.isHidden = true; return }
        if previousTime != frame.timestamp {
            previousTime = frame.timestamp
            lastFrameAt = CACurrentMediaTime()
        }
        var normal = false
        if case .normal = frame.camera.trackingState { normal = true }
        if waitingRelocalization && CACurrentMediaTime() - sessionStartAt > 18 {
            restartFresh()
            return
        }
        if waitingRelocalization {
            if normal {
                waitingRelocalization = false
                currentAnchors = savedAnchors
                label.text = nil
            } else {
                web.isHidden = true
                label.text = "正在识别现场，请对准原位置缓慢扫动手机"
                return
            }
        }
        guard normal, CACurrentMediaTime() - lastFrameAt < 0.5, view.bounds.width > 0 else {
            web.isHidden = true
            label.text = currentAnchors.isEmpty ? "把手机稍微朝下对准地面，轻点一下放置建筑" : "跟踪暂停，请对准有纹理且光线充足的区域"
            return
        }
        let orientation = view.window?.windowScene?.interfaceOrientation ?? .portrait
        let world = frame.camera.viewMatrix(for: orientation).inverse
        var projection = frame.camera.projectionMatrix(for: orientation, viewportSize: view.bounds.size, zNear: 0.1, zFar: 15000)
        // Three.js uses the OpenGL clip depth range.
        projection[2][2] = -15000.1 / 14999.9
        projection[3][2] = -3000 / 14999.9
        let payload: [String: Any] = ["world": array(world), "projection": array(projection), "anchors": currentAnchors, "reset": reset || justStarted]
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let json = String(data: data, encoding: .utf8) else { return }
        busy = true
        web.evaluateJavaScript("window.receiveAnchorFrame(" + json + ")") { [weak self] _, error in
            guard let self = self else { return }
            self.busy = false
            guard self.foreground, self.ready else { return }
            self.web.isHidden = error != nil
            if let error = error {
                self.label.text = error.localizedDescription
                return
            }
            self.reset = false
            self.justStarted = false
            if self.currentAnchors.isEmpty {
                self.label.text = self.placementId == nil ? "服务器上没有可放置的作品" : "把手机稍微朝下对准地面，轻点一下放置建筑"
            } else if self.label.text == "把手机稍微朝下对准地面，轻点一下放置建筑" || self.label.text == "跟踪暂停，请对准有纹理且光线充足的区域" {
                self.label.text = nil
            }
        }
    }
}
