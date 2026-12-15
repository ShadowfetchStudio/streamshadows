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

    var title: String {
        switch kind {
        case .text: content
        case .image: URL(fileURLWithPath: content).lastPathComponent
        case .browser: "Browser"
        }
    }

    func rect(in canvas: CGRect, image: CGImage) -> CGRect {
        let ratio = CGFloat(image.height) / CGFloat(image.width)
        let w = min(canvas.width * min(max(width, 0.01), 1), canvas.height / ratio)
        let h = w * ratio
        return CGRect(x: (canvas.width - w) * min(1, max(0, x)),
                      y: (canvas.height - h) * (1 - min(1, max(0, y))), width: w, height: h)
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
                .font: NSFont.systemFont(ofSize: 92, weight: .bold), .foregroundColor: NSColor.white
            ])
            let line = CTLineCreateWithAttributedString(text)
            let w = Int(ceil(CTLineGetTypographicBounds(line, nil, nil, nil))) + 88
            guard let ctx = CGContext(data: nil, width: w, height: 158, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return nil }
            ctx.setFillColor(red: 0.04, green: 0.06, blue: 0.1, alpha: 0.84)
            ctx.addPath(CGPath(roundedRect: CGRect(x: 0, y: 0, width: w, height: 158),
                               cornerWidth: 24, cornerHeight: 24, transform: nil))
            ctx.fillPath()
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

    func update(_ newLayers: [StudioLayer]) {
        let previous = layers
        layers = newLayers.filter(\.visible)
        for old in previous where !layers.contains(where: { $0.id == old.id && $0.content == old.content }) {
            browsers.removeValue(forKey: old.id)?.stop()
            images[old.id] = nil
            imports.removeValue(forKey: old.id)?.cancel()
        }
        for layer in layers where images[layer.id] == nil && browsers[layer.id] == nil && imports[layer.id] == nil {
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
        load(view, URLRequest(url: url))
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

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        ready = false
        failure?()
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if (error as NSError).code != NSURLErrorCancelled { failure?() }
    }

    func stop() {
        ready = false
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
