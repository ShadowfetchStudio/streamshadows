import AppKit
import CoreText
import WebKit

struct StudioLayer: Codable, Identifiable, Equatable, Sendable {
    enum Kind: String, Codable { case text, image, browser }
    var id = UUID()
    var kind: Kind
    // Browser addresses live only in Keychain under the layer ID.
    var content: String
    var width: Double = 0.32
    var x: Double = 0.05
    var y: Double = 0.92
    var opacity: Double = 1
    var visible = true
    var textStyle: TitleStyle?

    enum TitleStyle: String, Codable, CaseIterable, Identifiable, Sendable {
        case classic, title, paper, blue
        var id: Self { self }
    }

    var title: String {
        switch kind {
        case .text: content
        case .image: URL(fileURLWithPath: content).lastPathComponent
        case .browser: "Browser"
        }
    }

    func rect(in canvas: CGRect, image: CGImage) -> CGRect {
        let top = previewRect(in: canvas, imageSize: CGSize(width: image.width, height: image.height))
        return CGRect(x: top.minX, y: canvas.maxY - (top.maxY - canvas.minY), width: top.width, height: top.height)
    }

    /// One source of truth for top-left editor geometry and bottom-left compositor coordinates.
    func previewRect(in canvas: CGRect, imageSize: CGSize) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0, !canvas.isEmpty else { return .zero }
        let ratio = imageSize.height / imageSize.width
        let w = min(canvas.width * min(max(width, 0.01), 1), canvas.height / ratio)
        let h = w * ratio
        return CGRect(x: canvas.minX + (canvas.width - w) * min(1, max(0, x)),
                      y: canvas.minY + (canvas.height - h) * min(1, max(0, y)), width: w, height: h)
    }

    mutating func move(from origin: CGPoint, by delta: CGSize, in canvas: CGSize, rendered: CGSize) {
        func moved(_ initial: CGFloat, _ translation: CGFloat, _ range: CGFloat) -> Double {
            guard range > 0.001 else { return initial }
            return min(1, max(0, initial + translation / range))
        }
        x = moved(origin.x, delta.width, canvas.width - rendered.width)
        y = moved(origin.y, delta.height, canvas.height - rendered.height)
    }

    func staticImage() -> CGImage? {
        switch kind {
        case .browser: return nil
        case .image:
            guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: content) as CFURL, nil) else { return nil }
            return CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 2560
            ] as CFDictionary)
        case .text:
            guard !content.isEmpty else { return nil }
            let text = NSAttributedString(string: String(content.prefix(120)), attributes: [
                .font: NSFont.systemFont(ofSize: 92, weight: .bold),
                .foregroundColor: textStyle == .paper ? NSColor.black : NSColor.white
            ])
            let line = CTLineCreateWithAttributedString(text)
            let w = Int(ceil(CTLineGetTypographicBounds(line, nil, nil, nil))) + 88
            guard let ctx = CGContext(data: nil, width: w, height: 158, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return nil }
            switch textStyle ?? .classic {
            case .classic: ctx.setFillColor(red: 0.04, green: 0.06, blue: 0.1, alpha: 0.84)
            case .blue: ctx.setFillColor(red: 0.02, green: 0.30, blue: 0.78, alpha: 0.97)
            case .paper: ctx.setFillColor(gray: 1, alpha: 0.94)
            case .title:
                ctx.setShadow(offset: CGSize(width: 0, height: -3), blur: 12,
                              color: CGColor(gray: 0, alpha: 0.75))
            }
            if textStyle != .title {
                ctx.addPath(CGPath(roundedRect: CGRect(x: 0, y: 0, width: w, height: 158),
                                   cornerWidth: 24, cornerHeight: 24, transform: nil))
                ctx.fillPath()
            }
            ctx.textPosition = CGPoint(x: 44, y: 46)
            CTLineDraw(line, ctx)
            return ctx.makeImage()
        }
    }
}

struct RenderLayer: Sendable {
    let settings: StudioLayer
    let image: CGImage
}

/// Static graphics are decoded once. WebKit snapshots replace only their own layer.
@MainActor
final class LayerRenderer {
    let store: any WidgetAddressStorage
    init(store: any WidgetAddressStorage) { self.store = store }
    private var layers: [StudioLayer] = []
    private var images: [UUID: CGImage] = [:]
    private var browsers: [UUID: BrowserSource] = [:]
    private var imports: [UUID: Task<Void, Never>] = [:]
    var output: (([RenderLayer]) -> Void)?
    var onError: ((String) -> Void)?

    func imageSize(for id: UUID) -> CGSize? {
        images[id].map { CGSize(width: $0.width, height: $0.height) }
    }

    func update(_ newLayers: [StudioLayer]) {
        let previous = layers
        layers = newLayers.filter(\.visible)
        var refresh = Set<UUID>()
        for old in previous {
            let replacement = layers.first(where: { $0.id == old.id })
            if let replacement, replacement.content == old.content, replacement.kind == old.kind,
               replacement.textStyle == old.textStyle { continue }
            browsers.removeValue(forKey: old.id)?.stop()
            imports.removeValue(forKey: old.id)?.cancel()
            if replacement?.kind == .text, old.kind == .text {
                // Keep the previous title visible until the new glyphs are ready.
                refresh.insert(old.id)
            } else {
                images[old.id] = nil
            }
        }
        for layer in layers where (images[layer.id] == nil || refresh.contains(layer.id)) &&
            browsers[layer.id] == nil && imports[layer.id] == nil {
            let id = layer.id
            if layer.kind == .browser {
                guard let url = BrowserSource.address(store.load(account: id.uuidString)) else {
                    onError?("Unlock Keychain to load the browser layer.")
                    continue
                }
                let source = BrowserSource()
                browsers[id] = source
                source.start(url: url, onFailure: { [weak self] in
                    self?.onError?("A browser layer failed to load. Check its address or connection.")
                }) { [weak self] image in
                    self?.images[id] = image
                    self?.publish()
                }
            } else {
                imports[id] = Task { [weak self] in
                    let image = await Task.detached(priority: .userInitiated) { layer.staticImage() }.value
                    guard let self, !Task.isCancelled else { return }
                    imports[id] = nil
                    images[id] = image
                    if image == nil { onError?("Could not load \(layer.title). Check the file and add the layer again.") }
                    publish()
                }
            }
        }
        publish()
    }

    private func publish() {
        output?(layers.compactMap { layer in
            images[layer.id].map { RenderLayer(settings: layer, image: $0) }
        })
    }
}

@MainActor
final class BrowserSource: NSObject, WKNavigationDelegate, WKUIDelegate {
    private var web: WKWebView?
    private var task: Task<Void, Never>?
    private var failure: (() -> Void)?
    private var ready = false
    private var request: URLRequest?
    /// When the page was last reloaded after its web content process died.
    private var lastCrashReload: Date?
    static let crashReloadInterval: TimeInterval = 60
    private let load: (WKWebView, URLRequest) -> Void

    init(load: @escaping (WKWebView, URLRequest) -> Void = { view, request in view.load(request) }) {
        self.load = load
    }

    static func address(_ value: String) -> URL? {
        guard let url = URL(string: value.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.scheme?.lowercased() == "https", url.host?.isEmpty == false, url.user == nil, url.password == nil
        else { return nil }
        return url
    }

    func start(url: URL, onFailure: @escaping () -> Void, image: @escaping (CGImage) -> Void) {
        stop()
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.mediaTypesRequiringUserActionForPlayback = .all
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 960, height: 540), configuration: config)
        view.underPageBackgroundColor = .clear
        view.navigationDelegate = self
        view.uiDelegate = self
        web = view
        failure = onFailure
        let request = URLRequest(url: url)
        self.request = request
        lastCrashReload = nil
        load(view, request)
        task = Task { [weak self, weak view] in
            // A slow snapshot must never queue another snapshot behind it.
            while !Task.isCancelled, let view {
                try? await Task.sleep(for: .milliseconds(125))
                guard !Task.isCancelled, self?.ready == true, !view.isLoading else { continue }
                let config = WKSnapshotConfiguration()
                config.snapshotWidth = 960
                if let snapshot = try? await view.takeSnapshot(configuration: config),
                   let cg = snapshot.cgImage(forProposedRect: nil, context: nil, hints: nil), !Task.isCancelled { image(cg) }
            }
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = navigationAction.request.url, Self.address(url.absoluteString) != nil else { return .cancel }
        return .allow
    }

    func webView(_ webView: WKWebView, decideMediaCapturePermissionsFor origin: WKSecurityOrigin,
                 initiatedBy frame: WKFrameInfo, type: WKMediaCaptureType) async -> WKPermissionDecision { .deny }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        ready = true
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if (error as NSError).code != NSURLErrorCancelled { ready = false; failure?() }
    }

    /// Reload once when the page's web content process dies (memory pressure,
    /// a crash in the page). A page that keeps crashing reports a failure instead.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        ready = false
        let now = Date()
        if webView === web, let request,
           lastCrashReload.map({ now.timeIntervalSince($0) > Self.crashReloadInterval }) ?? true {
            lastCrashReload = now
            load(webView, request)
        } else {
            failure?()
        }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if (error as NSError).code != NSURLErrorCancelled { failure?() }
    }

    func stop() {
        ready = false
        request = nil
        failure = nil
        task?.cancel()
        task = nil
        web?.navigationDelegate = nil
        web?.uiDelegate = nil
        web?.stopLoading()
        web = nil
    }

    deinit { task?.cancel() }
}
