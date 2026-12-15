import Foundation
import CoreImage
import CoreVideo
import CoreGraphics
import Metal

public struct CompositorConfig: Sendable, Equatable {
    public var mode: StreamSourceMode = .screenOnly
    public var pipPosition: PiPPosition = .bottomRight
    public var pipSize: PiPSize = .medium
    public var pipShape: PiPShape = .rounded
    public var mirrorCamera: Bool = true
    public var width: Int = 1920
    public var height: Int = 1080
    public var fps: Int = 30
    public var isStreaming: Bool = false
    public var isPreviewPaused: Bool = false
    var performanceMode = false
    var fillScreen = false
    var slateBackground: SlateBackground = .midnight
    fileprivate var previewScale: CGFloat { min(1, (performanceMode ? 640 : 960) / CGFloat(max(width, height))) }

    fileprivate var renderFPS: Int? { isStreaming ? max(1, fps) : (isPreviewPaused ? nil : performanceMode ? 12 : 24) }

    public init() {}
}

/// Reusable raw byte buffer with thread-safe retain/release so streaming and local recording can share frames zero-copy.
public final class PooledFrameBuffer: @unchecked Sendable {
    public let pointer: UnsafeMutableRawPointer
    public let byteCount: Int
    private weak var pool: FrameBufferPool?
    private let refLock = NSLock()
    private var refCount: Int = 1

    init(byteCount: Int, pool: FrameBufferPool) {
        self.byteCount = byteCount
        self.pointer = UnsafeMutableRawPointer.allocate(byteCount: byteCount, alignment: 64)
        self.pool = pool
    }

    func resetRefCount() {
        refLock.lock()
        refCount = 1
        refLock.unlock()
    }

    /// Retains an additional consumer reference (e.g. simultaneous streaming + recording).
    public func retain() {
        refLock.lock()
        refCount += 1
        refLock.unlock()
    }

    /// Releases a consumer reference; recycles back to the pool once all consumers are done.
    public func recycle() {
        refLock.lock()
        refCount -= 1
        let shouldRecycle = refCount <= 0
        refLock.unlock()

        if shouldRecycle {
            pool?.release(self)
        }
    }

    deinit {
        pointer.deallocate()
    }
}

/// Thread-safe pool of reusable raw frame buffers.
public final class FrameBufferPool: @unchecked Sendable {
    private let lock = NSLock()
    private var available: [PooledFrameBuffer] = []
    private var currentByteCount: Int = 0
    private let maxPoolSize: Int

    public init(maxPoolSize: Int = 6) {
        self.maxPoolSize = max(2, maxPoolSize)
    }

    public func acquire(byteCount: Int) -> PooledFrameBuffer {
        lock.lock()
        if currentByteCount != byteCount {
            available.removeAll()
            currentByteCount = byteCount
        }
        if let reused = available.popLast() {
            lock.unlock()
            reused.resetRefCount()
            return reused
        }
        lock.unlock()
        return PooledFrameBuffer(byteCount: byteCount, pool: self)
    }

    func release(_ buffer: PooledFrameBuffer) {
        lock.lock()
        if buffer.byteCount == currentByteCount && available.count < maxPoolSize {
            available.append(buffer)
        }
        lock.unlock()
    }
}

/// Real-time Metal-backed CoreImage compositor for screen, camera, and Picture-in-Picture layouts.
public final class FrameCompositor: @unchecked Sendable {
    private let ciContext: CIContext?
    private let colorSpace = CGColorSpaceCreateDeviceRGB()
    private let lock = NSLock()
    private let bufferPool = FrameBufferPool(maxPoolSize: 10)

    private struct PiPMaskKey: Equatable {
        let width: Int
        let height: Int
        let position: PiPPosition
        let size: PiPSize
        let shape: PiPShape
    }
    private var cachedPiPMaskKey: PiPMaskKey?
    private var cachedPiPBorderImage: CIImage?
    private var cachedPiPMaskImage: CIImage?
    private var quartzContext: CGContext?
    private var quartzContextSize: (width: Int, height: Int) = (0, 0)

    private var config = CompositorConfig()
    private var latestScreenBuffer: CVPixelBuffer?
    private var screenContentRect: CGRect?
    private var latestCameraBuffer: CVPixelBuffer?

    private var timer: DispatchSourceTimer?
    private var isRunning = false
    private let renderQueue = DispatchQueue(label: "com.shadowfetch.streamshadows.compositor", qos: .userInteractive)
    // Capture inputs update the revision under lock. Rendered revisions and cache live on renderQueue.
    private var sceneRevision: UInt64 = 0
    private var layers: [RenderLayer] = []
    private var previewRevision: UInt64?
    private var encodedRevision: UInt64?
    private var cachedEncodedFrame: PooledFrameBuffer?
    private var lastPreviewSlot: UInt64?

    // Wall-clock drift tracking for steady FPS over long streams
    private var streamStartUptimeNs: UInt64 = 0
    private var timings = RenderTimings()
    var renderTimings: RenderTimings { lock.withLock { timings } }
    private var emittedVideoFrames: UInt64 = 0
    private var lastEmittedVideoNs: UInt64 = 0
    private var immediateRenderPending = false
    // Only the output clock repeats. An offline edit schedules at most one
    // thumbnail, even if capture continues faster than the preview cadence.
    private var previewPending = false
    private var nextPreviewTime: UInt64 = 0

    private func requestPreview() {
        let deadline: DispatchTime? = lock.withLock {
            guard !config.isStreaming, !config.isPreviewPaused, !previewPending else { return nil }
            previewPending = true
            return DispatchTime(uptimeNanoseconds: max(DispatchTime.now().uptimeNanoseconds, nextPreviewTime))
        }
        guard let deadline else { return }
        renderQueue.asyncAfter(deadline: deadline) { [weak self] in
            guard let self else { return }
            let shouldRender = self.lock.withLock {
                self.previewPending = false
                guard self.isRunning, !self.config.isStreaming, let fps = self.config.renderFPS else { return false }
                self.nextPreviewTime = DispatchTime.now().uptimeNanoseconds + UInt64(1_000_000_000 / fps)
                return true
            }
            if shouldRender { self.renderTick() }
        }
    }

    public var hasScreenFrame: Bool { lock.withLock { latestScreenBuffer != nil } }
    public var hasCameraFrame: Bool { lock.withLock { latestCameraBuffer != nil } }
    public var onFrameAvailabilityChanged: (@Sendable () -> Void)?
    public var onPreviewFrame: (@Sendable (CGImage) -> Void)?
    public var onEncodedVideoFrame: (@Sendable (PooledFrameBuffer) -> Void)?

    public convenience init() { self.init(metalDevice: MTLCreateSystemDefaultDevice()) }

    init(metalDevice: MTLDevice?) {
        ciContext = metalDevice.map {
            CIContext(mtlDevice: $0, options: [.cacheIntermediates: false])
        }
    }

    func setLayers(_ layers: [RenderLayer]) {
        lock.withLock {
            self.layers = layers
            sceneRevision &+= 1
        }
        requestPreview()
    }

    public func updateConfig(_ newConfig: CompositorConfig) {
        let fpsChanged: Bool
        lock.lock()
        let wasStreaming = config.isStreaming
        guard config != newConfig else { lock.unlock(); return }
        fpsChanged = wasStreaming != newConfig.isStreaming || config.renderFPS != newConfig.renderFPS
        sceneRevision &+= 1
        config = newConfig
        if !wasStreaming && newConfig.isStreaming {
            timings = RenderTimings()
            streamStartUptimeNs = DispatchTime.now().uptimeNanoseconds
            emittedVideoFrames = 0
            lastEmittedVideoNs = 0
        } else if wasStreaming && !newConfig.isStreaming {
            streamStartUptimeNs = 0
            emittedVideoFrames = 0
            lastEmittedVideoNs = 0
        }
        lock.unlock()

        if fpsChanged {
            renderQueue.async { [weak self] in
                guard let self, self.isRunning else { return }
                self.configureTimer()
            }
        } else if !newConfig.isStreaming {
            requestPreview()
        }
    }

    public func updateScreenFrame(_ pixelBuffer: CVPixelBuffer?, contentRect: CGRect? = nil) {
        updateFrame(pixelBuffer, source: .screen, contentRect: contentRect)
    }

    public func updateCameraFrame(_ pixelBuffer: CVPixelBuffer?) {
        updateFrame(pixelBuffer, source: .camera, contentRect: nil)
    }

    private enum FrameSource { case screen, camera }

    private func updateFrame(_ pixelBuffer: CVPixelBuffer?, source: FrameSource, contentRect: CGRect?) {
        let nowNs = DispatchTime.now().uptimeNanoseconds
        lock.lock()
        let wasAvailable: Bool
        let visible: Bool
        let drivesCadence: Bool
        switch source {
        case .screen:
            wasAvailable = latestScreenBuffer != nil
            latestScreenBuffer = pixelBuffer
            screenContentRect = contentRect
            visible = config.mode.usesScreen
            drivesCadence = visible
        case .camera:
            wasAvailable = latestCameraBuffer != nil
            latestCameraBuffer = pixelBuffer
            visible = config.mode.usesCamera
            // Keep the main screen in charge of timing when a camera overlays it.
            drivesCadence = config.mode == .cameraOnly
        }
        let available = pixelBuffer != nil
        let changed = visible && (available || wasAvailable)
        if changed { sceneRevision &+= 1 }
        let preview = changed && !config.isStreaming && !config.isPreviewPaused && !previewPending
        // An arriving primary-source frame can claim the next output slot early.
        // Keep at most one render queued when capture outruns composition.
        let frameIntervalNs = UInt64(1_000_000_000 / max(1, config.fps))
        let shouldWake = available && drivesCadence && config.isStreaming && !immediateRenderPending
            && (lastEmittedVideoNs == 0 || nowNs >= lastEmittedVideoNs + frameIntervalNs / 4)
        if shouldWake { immediateRenderPending = true }
        lock.unlock()
        if available != wasAvailable { onFrameAvailabilityChanged?() }
        if preview { requestPreview() }
        if shouldWake {
            renderQueue.async { [weak self] in
                guard let self else { return }
                self.lock.withLock { self.immediateRenderPending = false }
                guard self.isRunning else { return }
                self.renderTick(fromFreshCapture: true)
            }
        }
    }

    public func clearFrames() {
        lock.lock()
        let availabilityChanged = latestScreenBuffer != nil || latestCameraBuffer != nil
        sceneRevision &+= 1
        latestScreenBuffer = nil
        screenContentRect = nil
        latestCameraBuffer = nil
        lock.unlock()
        if availabilityChanged { onFrameAvailabilityChanged?() }
        requestPreview()
    }

    public func start() {
        renderQueue.async { [weak self] in
            guard let self else { return }
            self.isRunning = true
            self.configureTimer()
        }
    }

    private func configureTimer() {
        timer?.cancel()
        timer = nil
        guard let targetFPS = lock.withLock({ config.isStreaming ? config.renderFPS : nil }) else {
            cachedEncodedFrame?.recycle()
            cachedEncodedFrame = nil
            encodedRevision = nil
            requestPreview()
            return
        }

        let intervalNs = UInt64(1_000_000_000 / max(1, targetFPS))
        let timer = DispatchSource.makeTimerSource(queue: self.renderQueue)
        timer.schedule(
            deadline: .now(),
            repeating: .nanoseconds(Int(intervalNs)),
            leeway: .milliseconds(1)
        )
        timer.setEventHandler { [weak self] in
            self?.renderTick()
        }
        self.timer = timer
        timer.resume()
    }

    public func stop() {
        renderQueue.async { [weak self] in
            self?.isRunning = false
            self?.timer?.cancel()
            self?.timer = nil
            self?.cachedEncodedFrame?.recycle()
            self?.cachedEncodedFrame = nil
            self?.encodedRevision = nil
            self?.previewRevision = nil
            self?.lastPreviewSlot = nil
            self?.cachedPiPMaskKey = nil
            self?.cachedPiPBorderImage = nil
            self?.cachedPiPMaskImage = nil
            self?.quartzContext = nil
            self?.quartzContextSize = (0, 0)
        }
    }

    private func renderTick(fromFreshCapture: Bool = false) {
        let nowNs = DispatchTime.now().uptimeNanoseconds

        lock.lock()
        let cfg = config
        let revision = sceneRevision
        let layers = self.layers
        let screenBuf = latestScreenBuffer
        let contentRect = screenContentRect
        let cameraBuf = latestCameraBuffer

        var shouldEmitStreamFrame = cfg.isStreaming
        if cfg.isStreaming {
            if streamStartUptimeNs == 0 {
                streamStartUptimeNs = nowNs
                emittedVideoFrames = 0
            }
            let frameIntervalNs = UInt64(1_000_000_000 / max(1, cfg.fps))
            let elapsedNs = nowNs >= streamStartUptimeNs ? (nowNs - streamStartUptimeNs) : 0
            // Allow a fresh capture frame to advance by up to 3/4 of a frame slot so ScreenCaptureKit
            // phase misalignment never stalls live frames behind the periodic timer, while keeping
            // long-term average cadence locked to exact wall-clock FPS.
            let phaseAllowanceNs: UInt64 = fromFreshCapture ? ((frameIntervalNs * 3) / 4) : 0
            let expectedFrames = ((elapsedNs + phaseAllowanceNs) * UInt64(max(1, cfg.fps))) / 1_000_000_000 + 1
            if expectedFrames > emittedVideoFrames {
                // A delayed render represents the current slot. Missed slots have no captured media to send.
                timings.missed += expectedFrames - emittedVideoFrames - 1
                emittedVideoFrames = expectedFrames
                lastEmittedVideoNs = nowNs
            } else {
                shouldEmitStreamFrame = false
            }
        }
        lock.unlock()

        let measure = shouldEmitStreamFrame
        defer {
            if measure {
                let elapsed = DispatchTime.now().uptimeNanoseconds - nowNs
                lock.withLock { timings.record(elapsedNs: elapsed) }
            }
        }

        // Capture callbacks and timer ticks can both wake this queue. Limit thumbnail
        // work by elapsed time even when fresh frames consistently arrive between ticks.
        let previewSlot = nowNs / (cfg.performanceMode ? 83_333_333 : 33_333_333)
        let needsPreview = !cfg.isPreviewPaused && previewRevision != revision && onPreviewFrame != nil
            && (!cfg.isStreaming || lastPreviewSlot != previewSlot)
        if needsPreview { lastPreviewSlot = previewSlot }

        if !cfg.isStreaming || encodedRevision != revision {
            cachedEncodedFrame?.recycle()
            cachedEncodedFrame = nil
            encodedRevision = nil
        }
        if shouldEmitStreamFrame, let cachedEncodedFrame, let onEncodedVideoFrame {
            cachedEncodedFrame.retain()
            onEncodedVideoFrame(cachedEncodedFrame)
            shouldEmitStreamFrame = false
        }
        guard needsPreview || (shouldEmitStreamFrame && onEncodedVideoFrame != nil) else { return }

        let previewOnly = !shouldEmitStreamFrame && needsPreview
        let previewScale = cfg.previewScale
        let canvasWidth = previewOnly ? Int((CGFloat(cfg.width) * previewScale).rounded()) : cfg.width
        let canvasHeight = previewOnly ? Int((CGFloat(cfg.height) * previewScale).rounded()) : cfg.height
        let canvasRect = CGRect(x: 0, y: 0, width: canvasWidth, height: canvasHeight)

        // Direct BGRA fast path: when capturing a 1:1 full-screen BGRA frame with no PiP or crop,
        // copy straight from the ScreenCaptureKit surface to avoid Metal GPU contention during gameplay.
        if shouldEmitStreamFrame,
           let onEncodedVideoFrame,
           cfg.mode == .screenOnly, layers.isEmpty,
           contentRect == nil,
           let screenBuf,
           let directBuffer = copyDirectBGRA(screenBuf, width: canvasWidth, height: canvasHeight) {
            emitEncodedFrame(directBuffer, revision: revision, handler: onEncodedVideoFrame)
            shouldEmitStreamFrame = false
            if !needsPreview {
                return
            }
        }

        guard let ciContext else {
            renderWithQuartz(config: cfg, layers: layers, screen: screenBuf, contentRect: contentRect, camera: cameraBuf,
                             revision: revision, encode: shouldEmitStreamFrame, preview: needsPreview)
            return
        }
        let screenImage = screenBuf.map { buffer in
            let image = CIImage(cvPixelBuffer: buffer)
            return contentRect.map { image.cropped(to: $0) } ?? image
        }

        var composite = CIImage(color: CIColor(red: 0.05, green: 0.06, blue: 0.09, alpha: 1.0))
            .cropped(to: canvasRect)

        switch cfg.mode {
        case .slate:
            if let image = cfg.slateBackground.image {
                composite = CIImage(cgImage: image).transformed(by: CGAffineTransform(
                    scaleX: canvasRect.width / CGFloat(image.width), y: canvasRect.height / CGFloat(image.height)
                )).cropped(to: canvasRect)
            }
        case .screenOnly:
            if let screenImage {
                composite = Self.fittedImage(screenImage, into: canvasRect, fill: cfg.fillScreen).composited(over: composite)
            }

        case .cameraOnly:
            if let cameraBuf {
                var camImg = CIImage(cvPixelBuffer: cameraBuf)
                if cfg.mirrorCamera { camImg = Self.mirrorHorizontally(camImg) }
                composite = Self.fittedImage(camImg, into: canvasRect, fill: true).composited(over: composite)
            }

        case .screenWithCameraPiP:
            if let screenImage {
                composite = Self.fittedImage(screenImage, into: canvasRect, fill: cfg.fillScreen).composited(over: composite)
            }
            if let cameraBuf {
                var camImg = CIImage(cvPixelBuffer: cameraBuf)
                if cfg.mirrorCamera { camImg = Self.mirrorHorizontally(camImg) }
                let pipRect = Self.pipFrame(
                    canvasWidth: CGFloat(canvasWidth),
                    canvasHeight: CGFloat(canvasHeight),
                    position: cfg.pipPosition,
                    size: cfg.pipSize,
                    shape: cfg.pipShape
                )
                let pipImg = Self.fittedImage(camImg, into: pipRect, fill: true)
                let key = PiPMaskKey(width: canvasWidth, height: canvasHeight,
                                     position: cfg.pipPosition, size: cfg.pipSize, shape: cfg.pipShape)
                composite = compositePiP(pipImg, in: pipRect, shape: cfg.pipShape, key: key, over: composite)
            }
        }

        for layer in layers {
            let rect = layer.settings.rect(in: canvasRect, image: layer.image)
            var image = Self.fittedImage(CIImage(cgImage: layer.image), into: rect, fill: false)
            if layer.settings.opacity < 1 {
                image = image.applyingFilter("CIColorMatrix", parameters: [
                    "inputAVector": CIVector(x: 0, y: 0, z: 0, w: layer.settings.opacity)
                ])
            }
            composite = image.composited(over: composite)
        }
        let finalImage = composite.cropped(to: canvasRect)

        // Emit pooled BGRA bytes to FFmpeg when streaming (zero per-frame heap allocation)
        if shouldEmitStreamFrame, let onEncodedVideoFrame {
            let bytesPerRow = canvasWidth * 4
            let totalBytes = bytesPerRow * canvasHeight
            let buffer = bufferPool.acquire(byteCount: totalBytes)
            ciContext.render(
                finalImage,
                toBitmap: buffer.pointer,
                rowBytes: bytesPerRow,
                bounds: canvasRect,
                format: .BGRA8,
                colorSpace: colorSpace
            )
            emitEncodedFrame(buffer, revision: revision, handler: onEncodedVideoFrame)
        }

        if needsPreview, let onPreviewFrame {
            let previewImage = (!previewOnly && previewScale < 1.0)
                ? finalImage.transformed(by: CGAffineTransform(scaleX: previewScale, y: previewScale))
                : finalImage
            if let cgImage = ciContext.createCGImage(previewImage, from: previewImage.extent) {
                previewRevision = revision
                onPreviewFrame(cgImage)
            }
        }
    }

    private func copyDirectBGRA(_ pixelBuffer: CVPixelBuffer, width: Int, height: Int) -> PooledFrameBuffer? {
        guard CVPixelBufferGetPixelFormatType(pixelBuffer) == kCVPixelFormatType_32BGRA,
              CVPixelBufferGetWidth(pixelBuffer) == width,
              CVPixelBufferGetHeight(pixelBuffer) == height,
              CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly) == kCVReturnSuccess else {
            return nil
        }
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        guard let srcBase = CVPixelBufferGetBaseAddress(pixelBuffer) else { return nil }
        let srcRowBytes = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let dstRowBytes = width * 4
        guard srcRowBytes >= dstRowBytes else { return nil }

        let buffer = bufferPool.acquire(byteCount: dstRowBytes * height)
        if srcRowBytes == dstRowBytes {
            buffer.pointer.copyMemory(from: srcBase, byteCount: dstRowBytes * height)
        } else {
            for row in 0..<height {
                buffer.pointer.advanced(by: row * dstRowBytes)
                    .copyMemory(from: srcBase.advanced(by: row * srcRowBytes), byteCount: dstRowBytes)
            }
        }
        return buffer
    }

    private func emitEncodedFrame(_ buffer: PooledFrameBuffer, revision: UInt64,
                                  handler: @Sendable (PooledFrameBuffer) -> Void) {
        cachedEncodedFrame = buffer
        encodedRevision = revision
        buffer.retain()
        handler(buffer)
    }

    // Core Image can return no image and leave the destination untouched when Metal is unavailable.
    // Quartz supports the same BGRA capture surfaces without requiring a graphics session.
    private func renderWithQuartz(config: CompositorConfig, layers: [RenderLayer], screen: CVPixelBuffer?, contentRect: CGRect?,
                                  camera: CVPixelBuffer?, revision: UInt64, encode: Bool, preview: Bool) {
        let previewScale = config.previewScale
        let scale = encode ? 1 : previewScale
        let width = Int((CGFloat(config.width) * scale).rounded())
        let height = Int((CGFloat(config.height) * scale).rounded())
        guard let context = reusableQuartzContext(width: width, height: height) else { return }
        context.saveGState()
        defer { context.restoreGState() }
        let canvas = CGRect(x: 0, y: 0, width: config.width, height: config.height)
        context.scaleBy(x: CGFloat(width) / canvas.width, y: CGFloat(height) / canvas.height)
        context.setFillColor(red: 0.05, green: 0.06, blue: 0.09, alpha: 1)
        context.fill(canvas)
        if config.mode == .slate, let image = config.slateBackground.image {
            context.draw(image, in: canvas)
        }
        if config.mode.usesScreen, let screen {
            drawBGRA(screen, contentRect: contentRect, in: canvas, fill: config.fillScreen, mirror: false, context: context)
        }
        if config.mode.usesCamera, let camera {
            context.saveGState()
            var target = canvas
            if config.mode == .screenWithCameraPiP {
                target = Self.pipFrame(canvasWidth: canvas.width, canvasHeight: canvas.height,
                                       position: config.pipPosition, size: config.pipSize, shape: config.pipShape)
                let radius: CGFloat
                switch config.pipShape {
                case .circle: radius = target.width / 2
                case .rounded: radius = min(22, target.height * 0.14)
                case .rectangle: radius = 0
                }
                let outerRadius = radius == 0 ? 0 : radius + 3
                context.addPath(CGPath(roundedRect: target.insetBy(dx: -3, dy: -3),
                                       cornerWidth: outerRadius, cornerHeight: outerRadius, transform: nil))
                context.setFillColor(gray: 1, alpha: 0.3)
                context.fillPath()
                context.addPath(CGPath(roundedRect: target, cornerWidth: radius, cornerHeight: radius, transform: nil))
                context.clip()
            }
            drawBGRA(camera, contentRect: nil, in: target, fill: true, mirror: config.mirrorCamera, context: context)
            context.restoreGState()
        }
        for layer in layers {
            context.setAlpha(layer.settings.opacity)
            context.draw(layer.image, in: layer.settings.rect(in: canvas, image: layer.image))
        }
        if encode, let onEncodedVideoFrame, let data = context.data {
            let buffer = bufferPool.acquire(byteCount: context.bytesPerRow * height)
            buffer.pointer.copyMemory(from: data, byteCount: buffer.byteCount)
            emitEncodedFrame(buffer, revision: revision, handler: onEncodedVideoFrame)
        }
        if preview, let onPreviewFrame, var image = context.makeImage() {
            if encode && previewScale < 1 {
                let w = Int((canvas.width * previewScale).rounded()), h = Int((canvas.height * previewScale).rounded())
                guard let thumbnail = bitmapContext(width: w, height: h) else { return }
                thumbnail.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
                guard let scaled = thumbnail.makeImage() else { return }
                image = scaled
            }
            previewRevision = revision
            onPreviewFrame(image)
        }
    }

    private func reusableQuartzContext(width: Int, height: Int) -> CGContext? {
        if let existing = quartzContext, quartzContextSize.width == width, quartzContextSize.height == height {
            return existing
        }
        let created = bitmapContext(width: width, height: height)
        quartzContext = created
        quartzContextSize = created == nil ? (0, 0) : (width, height)
        return created
    }

    private func bitmapContext(width: Int, height: Int) -> CGContext? {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                  space: colorSpace, bitmapInfo: Self.bgraBitmapInfo)
    }

    private static let bgraBitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue

    private func drawBGRA(_ buffer: CVPixelBuffer, contentRect: CGRect?, in target: CGRect, fill: Bool,
                          mirror: Bool, context: CGContext) {
        guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA,
              CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
        guard let data = CVPixelBufferGetBaseAddress(buffer),
              let source = CGContext(data: data, width: width, height: height, bitsPerComponent: 8,
                                     bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: colorSpace,
                                     bitmapInfo: Self.bgraBitmapInfo), var image = source.makeImage() else { return }
        if let rect = contentRect {
            // CGImage crop coordinates start at the top of the source buffer.
            let crop = CGRect(x: rect.minX, y: CGFloat(height) - rect.maxY, width: rect.width, height: rect.height)
            guard let cropped = image.cropping(to: crop) else { return }
            image = cropped
        }
        let sx = target.width / CGFloat(image.width), sy = target.height / CGFloat(image.height)
        let scale = fill ? max(sx, sy) : min(sx, sy)
        let w = CGFloat(image.width) * scale, h = CGFloat(image.height) * scale
        context.saveGState()
        context.clip(to: target)
        if mirror {
            context.translateBy(x: 2 * target.midX, y: 0)
            context.scaleBy(x: -1, y: 1)
        }
        context.draw(image, in: CGRect(x: target.midX - w / 2, y: target.midY - h / 2, width: w, height: h))
        context.restoreGState()
    }

    private static func mirrorHorizontally(_ image: CIImage) -> CIImage {
        let extent = image.extent
        let transform = CGAffineTransform(scaleX: -1, y: 1)
            .translatedBy(x: -extent.width - 2 * extent.origin.x, y: 0)
        return image.transformed(by: transform)
    }

    private static func fittedImage(_ image: CIImage, into target: CGRect, fill: Bool) -> CIImage {
        let src = image.extent
        guard src.width > 0, src.height > 0 else { return image }
        let sx = target.width / src.width, sy = target.height / src.height
        let scale = fill ? max(sx, sy) : min(sx, sy)
        let tx = target.origin.x + (target.width - src.width * scale) / 2.0 - src.origin.x * scale
        let ty = target.origin.y + (target.height - src.height * scale) / 2.0 - src.origin.y * scale
        return image
            .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            .transformed(by: CGAffineTransform(translationX: tx, y: ty))
            .cropped(to: target)
    }

    static func pipFrame(
        canvasWidth: CGFloat,
        canvasHeight: CGFloat,
        position: PiPPosition,
        size: PiPSize,
        shape: PiPShape
    ) -> CGRect {
        let width = (canvasWidth * size.widthFraction).rounded()
        let height = shape == .circle ? width : (width * 9.0 / 16.0).rounded()
        let margin = (canvasWidth * 0.025).rounded()

        // CoreImage origin is bottom-left
        let x: CGFloat
        let y: CGFloat
        switch position {
        case .bottomLeft:
            x = margin
            y = margin
        case .bottomRight:
            x = canvasWidth - width - margin
            y = margin
        case .topLeft:
            x = margin
            y = canvasHeight - height - margin
        case .topRight:
            x = canvasWidth - width - margin
            y = canvasHeight - height - margin
        }
        return CGRect(x: x, y: y, width: width, height: height)
    }

    private func compositePiP(_ pipImg: CIImage, in pipRect: CGRect, shape: PiPShape, key: PiPMaskKey, over background: CIImage) -> CIImage {
        let borderInset: CGFloat = -3
        let borderRect = pipRect.insetBy(dx: borderInset, dy: borderInset)

        switch shape {
        case .rectangle:
            let border = CIImage(color: CIColor(red: 1, green: 1, blue: 1, alpha: 0.28)).cropped(to: borderRect)
            return pipImg.composited(over: border.composited(over: background))

        case .rounded, .circle:
            if cachedPiPMaskKey != key {
                let radius: CGFloat = (shape == .circle) ? (pipRect.width / 2.0) : min(22, pipRect.height * 0.14)
                let borderRadius = radius + abs(borderInset)

                if let maskFilter = CIFilter(name: "CIRoundedRectangleGenerator"),
                   let borderFilter = CIFilter(name: "CIRoundedRectangleGenerator") {
                    borderFilter.setValue(CIVector(cgRect: borderRect), forKey: "inputExtent")
                    borderFilter.setValue(borderRadius, forKey: "inputRadius")
                    borderFilter.setValue(CIColor(red: 1, green: 1, blue: 1, alpha: 0.30), forKey: "inputColor")

                    maskFilter.setValue(CIVector(cgRect: pipRect), forKey: "inputExtent")
                    maskFilter.setValue(radius, forKey: "inputRadius")
                    maskFilter.setValue(CIColor.white, forKey: "inputColor")

                    cachedPiPBorderImage = borderFilter.outputImage
                    cachedPiPMaskImage = maskFilter.outputImage
                    cachedPiPMaskKey = key
                } else {
                    cachedPiPBorderImage = nil
                    cachedPiPMaskImage = nil
                    cachedPiPMaskKey = nil
                }
            }

            guard let maskImg = cachedPiPMaskImage,
                  let blendFilter = CIFilter(name: "CIBlendWithAlphaMask") else {
                let border = CIImage(color: CIColor(red: 1, green: 1, blue: 1, alpha: 0.28)).cropped(to: borderRect)
                return pipImg.composited(over: border.composited(over: background))
            }

            let bgWithBorder = cachedPiPBorderImage?.composited(over: background) ?? background
            blendFilter.setValue(pipImg, forKey: kCIInputImageKey)
            blendFilter.setValue(bgWithBorder, forKey: kCIInputBackgroundImageKey)
            blendFilter.setValue(maskImg, forKey: kCIInputMaskImageKey)
            return blendFilter.outputImage ?? pipImg.composited(over: bgWithBorder)
        }
    }
}
