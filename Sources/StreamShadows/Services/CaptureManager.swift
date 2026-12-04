import Foundation
import ScreenCaptureKit
@preconcurrency import AVFoundation
import CoreMedia
import CoreVideo
import CoreGraphics
import AppKit

/// Coordinates macOS ScreenCaptureKit (display video + system audio) and AVFoundation (camera + microphone).
public final class CaptureManager: NSObject, @unchecked Sendable {
    private let stateLock = NSLock()

    private var scStream: SCStream?
    private var availableDisplays: [SCDisplay] = []
    private var availableWindows: [SCWindow] = []
    private var availableApplications: [SCRunningApplication] = []
    private var activeDisplayID: CGDirectDisplayID?
    private var activeWindow: WindowOption?
    private var activeDisplayWidth: Int = 0
    private var activeDisplayHeight: Int = 0
    private var activeDisplayFPS: Int = 0
    private var activeExcludeSelf: Bool = true

    private var cameraSession: AVCaptureSession?
    private var activeCameraID: String?
    private var cameraDeliveredFrame = false
    private var cameraOutput: AVCaptureVideoDataOutput?
    private var micSession: AVCaptureSession?
    private var activeMicID: String?
    private var micOutput: AVCaptureAudioDataOutput?

    private let screenVideoQueue = DispatchQueue(label: "com.shadowfetch.streamshadows.screen.video", qos: .userInteractive)
    private let screenAudioQueue = DispatchQueue(label: "com.shadowfetch.streamshadows.screen.audio", qos: .userInteractive)
    private let cameraQueue = DispatchQueue(label: "com.shadowfetch.streamshadows.camera.video", qos: .userInteractive)
    private let micQueue = DispatchQueue(label: "com.shadowfetch.streamshadows.mic.audio", qos: .userInteractive)

    public var onScreenVideoFrame: (@Sendable (CVPixelBuffer?, CGRect?) -> Void)?
    public var onScreenAudioBuffer: (@Sendable (CMSampleBuffer) -> Void)?
    public var onCameraVideoFrame: (@Sendable (CVPixelBuffer?) -> Void)?
    public var onMicAudioBuffer: (@Sendable (CMSampleBuffer) -> Void)?
    var onMicAudioEnded: (@Sendable () -> Void)?
    var onScreenAudioEnded: (@Sendable () -> Void)?
    public var onCaptureError: (@Sendable (String) -> Void)?

    public override init() {
        super.init()
        for notification in [AVCaptureSession.didStopRunningNotification, AVCaptureSession.runtimeErrorNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(deviceSessionStopped(_:)),
                                                   name: notification, object: nil)
        }
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    @objc private func deviceSessionStopped(_ notification: Notification) {
        guard let session = notification.object as? AVCaptureSession else { return }
        // A deliberate stop has already detached the session. Late notifications from an old
        // device must never invalidate the replacement, even when both use the same device ID.
        let source: String?
        if detachCameraSession(matching: session) {
            source = "Camera"
        } else if detachMicrophoneSession(matching: session) {
            source = "Microphone"
        } else {
            source = nil
        }
        if let source {
            let detail = (notification.userInfo?[AVCaptureSessionErrorKey] as? NSError)?.localizedDescription
            onCaptureError?("\(source) capture stopped. \(detail ?? "Reselect the device to retry.")")
        }
    }

    // MARK: - Permissions

    public static func hasScreenCapturePermission() -> Bool {
        CGPreflightScreenCaptureAccess()
    }

    @discardableResult
    public static func requestScreenCapturePermission() -> Bool {
        CGRequestScreenCaptureAccess()
    }

    public static func cameraAuthorizationStatus() -> AVAuthorizationStatus {
        AVCaptureDevice.authorizationStatus(for: .video)
    }

    public static func microphoneAuthorizationStatus() -> AVAuthorizationStatus {
        AVCaptureDevice.authorizationStatus(for: .audio)
    }

    public static func requestCameraAccess() async -> Bool {
        await AVCaptureDevice.requestAccess(for: .video)
    }

    public static func requestMicrophoneAccess() async -> Bool {
        await AVCaptureDevice.requestAccess(for: .audio)
    }

    // MARK: - Device Discovery

    private static func displayUUID(_ id: CGDirectDisplayID) -> String? {
        guard let uuid = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue() else { return nil }
        return CFUUIDCreateString(nil, uuid) as String
    }

    private static let systemChromeBundleIDs: Set<String> = [
        "com.apple.dock",
        "com.apple.controlcenter",
        "com.apple.notificationcenterui",
        "com.apple.WindowManager",
        "com.apple.Spotlight",
        "com.apple.wallpaper.agent",
        "com.apple.loginwindow",
        "com.apple.screencaptureui",
        "com.apple.systemuiserver"
    ]

    static func isSystemChromeBundle(_ bundleID: String?) -> Bool {
        guard let bundleID, !bundleID.isEmpty else { return false }
        return systemChromeBundleIDs.contains(bundleID)
    }

    static func spatialPositionLabel(for frame: CGRect, among allFrames: [CGRect]) -> String? {
        guard allFrames.count > 1 else { return nil }
        let minX = allFrames.map(\.midX).min() ?? frame.midX
        let maxX = allFrames.map(\.midX).max() ?? frame.midX
        let minY = allFrames.map(\.midY).min() ?? frame.midY
        let maxY = allFrames.map(\.midY).max() ?? frame.midY

        let horizontalSpread = maxX - minX
        let verticalSpread = maxY - minY

        if horizontalSpread >= verticalSpread && horizontalSpread > 100 {
            if abs(frame.midX - minX) < 1 { return "Left" }
            if abs(frame.midX - maxX) < 1 { return "Right" }
            return "Center"
        } else if verticalSpread > 100 {
            // AppKit screen coordinates have Y increasing upward.
            if abs(frame.midY - maxY) < 1 { return "Top" }
            if abs(frame.midY - minY) < 1 { return "Bottom" }
            return "Middle"
        }
        return nil
    }

    /// Lists all connected physical displays immediately via NSScreen (does not require Screen Recording permission).
    @MainActor
    public static func listConnectedDisplays() -> [DisplayOption] {
        let screens = NSScreen.screens
        let frames = screens.map(\.frame)

        // Count duplicate base names so identical monitors get numbered cleanly.
        var nameCounts: [String: Int] = [:]
        let baseNames: [String] = screens.enumerated().map { idx, screen in
            let rawName = screen.localizedName.trimmingCharacters(in: .whitespacesAndNewlines)
            let base = rawName.isEmpty ? "Display \(idx + 1)" : rawName
            nameCounts[base, default: 0] += 1
            return base
        }
        var seenCounts: [String: Int] = [:]

        return screens.enumerated().compactMap { idx, screen in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
                return nil
            }
            let displayID = CGDirectDisplayID(number.uint32Value)
            let isMain = CGDisplayIsMain(displayID) != 0
            let baseName = baseNames[idx]
            let disambiguated: String
            if (nameCounts[baseName] ?? 0) > 1 {
                let occurrence = (seenCounts[baseName] ?? 0) + 1
                seenCounts[baseName] = occurrence
                disambiguated = "\(baseName) #\(occurrence)"
            } else {
                disambiguated = baseName
            }
            let label = isMain ? "\(disambiguated) (Main)" : disambiguated
            let scale = screen.backingScaleFactor
            let pixelWidth = Int((screen.frame.width * scale).rounded())
            let pixelHeight = Int((screen.frame.height * scale).rounded())
            let position = Self.spatialPositionLabel(for: screen.frame, among: frames)
            return DisplayOption(
                persistentID: Self.displayUUID(displayID),
                id: displayID,
                name: label,
                width: pixelWidth,
                height: pixelHeight,
                isMain: isMain,
                positionLabel: position
            )
        }
    }

    static func reconcileDisplays(screenDisplays: [DisplayOption], captureableIDs: Set<CGDirectDisplayID>, fallbackDisplays: [DisplayOption]) -> [DisplayOption] {
        guard !captureableIDs.isEmpty else {
            return screenDisplays.isEmpty ? fallbackDisplays : screenDisplays
        }
        var result = screenDisplays.filter { captureableIDs.contains($0.id) }
        let includedIDs = Set(result.map(\.id))
        for fallback in fallbackDisplays where !includedIDs.contains(fallback.id) {
            result.append(fallback)
        }
        return result.isEmpty ? screenDisplays : result
    }

    public func refreshDisplays() async throws -> [DisplayOption] {
        let screenDisplays = await MainActor.run { Self.listConnectedDisplays() }

        let content = try await Self.shareableWindowContent()
        stateLock.withLock {
            self.availableDisplays = content.displays
            self.availableWindows = content.windows
            self.availableApplications = content.applications
        }

        let fallbackDisplays = content.displays.enumerated().map { idx, display in
            let isMain = CGDisplayIsMain(display.displayID) != 0
            let name = isMain ? "Main Display (\(idx + 1))" : "Display \(idx + 1)"
            return DisplayOption(
                persistentID: Self.displayUUID(display.displayID),
                id: display.displayID,
                name: name,
                width: display.width,
                height: display.height,
                isMain: isMain
            )
        }

        return Self.reconcileDisplays(
            screenDisplays: screenDisplays,
            captureableIDs: Set(content.displays.map(\.displayID)),
            fallbackDisplays: fallbackDisplays
        )
    }

    // Switching back to Sources can put a fullscreen game on another Space.
    private static func shareableWindowContent() async throws -> SCShareableContent {
        try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
    }

    static func eligibleWindow(layer: Int, size: CGSize, regularApp: Bool) -> Bool {
        size.width >= 200 && size.height >= 120 && (layer == 0 || (layer > 0 && regularApp))
    }

    public func listShareableWindows() -> [WindowOption] {
        let myPID = ProcessInfo.processInfo.processIdentifier
        let windows = stateLock.withLock { availableWindows }
        return windows.compactMap { win in
            guard let app = win.owningApplication, app.processID != myPID else { return nil }
            guard !Self.isSystemChromeBundle(app.bundleIdentifier) else { return nil }
            let owner = NSRunningApplication(processIdentifier: app.processID)
            guard Self.eligibleWindow(layer: win.windowLayer, size: win.frame.size,
                                      regularApp: owner?.activationPolicy == .regular) else { return nil }
            let reported = app.applicationName.trimmingCharacters(in: .whitespacesAndNewlines)
            let appName = reported.isEmpty ? (owner?.localizedName ?? app.bundleIdentifier) : reported
            guard !appName.isEmpty else { return nil }
            let title = (win.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return WindowOption(
                id: win.windowID,
                bundleIdentifier: app.bundleIdentifier,
                processID: app.processID,
                appName: appName,
                title: title,
                width: Int(win.frame.width),
                height: Int(win.frame.height),
                isOnScreen: win.isOnScreen
            )
        }
    }

    public func listCameras() -> [CaptureDeviceOption] {
        let deviceTypes: [AVCaptureDevice.DeviceType] = [
            .builtInWideAngleCamera,
            .external,
            .continuityCamera
        ]
        let session = AVCaptureDevice.DiscoverySession(
            deviceTypes: deviceTypes,
            mediaType: .video,
            position: .unspecified
        )
        return session.devices.map {
            CaptureDeviceOption(id: $0.uniqueID, name: $0.localizedName)
        }
    }

    public func listMicrophones() -> [CaptureDeviceOption] {
        let session = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.microphone, .external],
            mediaType: .audio,
            position: .unspecified
        )
        return session.devices.map {
            CaptureDeviceOption(id: $0.uniqueID, name: $0.localizedName)
        }
    }

    // MARK: - Screen Capture

    /// Always captures system audio alongside screen video so enabling/muting Desktop Sound in AudioMixer never glitches video.
    public func startScreenCapture(displayID: CGDirectDisplayID, width: Int, height: Int, fps: Int, excludeSelf: Bool, forceRestart: Bool = false) async throws {
        let alreadyMatching = stateLock.withLock {
            !forceRestart
                && scStream != nil
                && activeWindow == nil
                && activeDisplayID == displayID
                && activeDisplayWidth == width
                && activeDisplayHeight == height
                && activeDisplayFPS == fps
                && activeExcludeSelf == excludeSelf
        }

        if alreadyMatching {
            return
        }

        await stopScreenCapture()

        let needsRefresh = forceRestart || stateLock.withLock {
            availableDisplays.isEmpty
                || !availableDisplays.contains(where: { $0.displayID == displayID })
                || (excludeSelf && availableApplications.isEmpty)
        }

        if needsRefresh {
            let content = try await Self.shareableWindowContent()
            stateLock.withLock {
                self.availableDisplays = content.displays
                self.availableWindows = content.windows
                self.availableApplications = content.applications
            }
        }

        let (targetDisplay, apps) = stateLock.withLock {
            (
                availableDisplays.first(where: { $0.displayID == displayID }),
                availableApplications
            )
        }

        guard let targetDisplay else {
            throw NSError(domain: "StreamShadows", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "The selected display is unavailable. Select a connected display in Sources."
            ])
        }

        let filter: SCContentFilter
        if excludeSelf {
            let myPID = ProcessInfo.processInfo.processIdentifier
            let excludedApps = apps.filter { $0.processID == myPID }
            filter = SCContentFilter(display: targetDisplay, excludingApplications: excludedApps, exceptingWindows: [])
        } else {
            filter = SCContentFilter(display: targetDisplay, excludingWindows: [])
        }

        let config = SCStreamConfiguration()
        config.width = width
        config.height = height
        config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(max(1, fps)))
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.showsCursor = true
        config.queueDepth = 5
        config.capturesAudio = true
        config.excludesCurrentProcessAudio = true
        config.sampleRate = 48_000
        config.channelCount = 2

        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        try await startCapture(stream, displayID: displayID, window: nil, width: width, height: height,
                               fps: fps, excludeSelf: excludeSelf)
    }

    /// Captures a single application window via ScreenCaptureKit.
    public func startWindowCapture(window: WindowOption, width: Int, height: Int, fps: Int, forceRestart: Bool = false) async throws {
        let alreadyMatching = stateLock.withLock {
            !forceRestart
                && scStream != nil
                && window.identifies(activeWindow)
                && activeDisplayWidth == width
                && activeDisplayHeight == height
                && activeDisplayFPS == fps
        }
        if alreadyMatching { return }

        await stopScreenCapture()

        // IDs can be reused after a window closes. Validate the user's selection against
        // fresh system data immediately before creating the filter.
        let content = try await Self.shareableWindowContent()
        stateLock.withLock {
            availableDisplays = content.displays
            availableWindows = content.windows
            availableApplications = content.applications
        }
        guard let targetWindow = content.windows.first(where: { $0.windowID == window.id }),
              let app = targetWindow.owningApplication,
              app.processID == window.processID,
              app.bundleIdentifier == window.bundleIdentifier else {
            throw NSError(domain: "StreamShadows", code: 8, userInfo: [
                NSLocalizedDescriptionKey: "The selected window changed or closed. Select it again in Sources."
            ])
        }

        let filter = SCContentFilter(desktopIndependentWindow: targetWindow)
        let config = SCStreamConfiguration()
        config.scalesToFit = true
        config.preservesAspectRatio = true
        config.ignoreShadowsSingleWindow = true
        config.width = width
        config.height = height
        config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(max(1, fps)))
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.showsCursor = true
        config.queueDepth = 5
        config.capturesAudio = true
        config.excludesCurrentProcessAudio = true
        config.sampleRate = 48_000
        config.channelCount = 2

        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        try await startCapture(stream, displayID: nil, window: window, width: width, height: height,
                               fps: fps, excludeSelf: false)
    }

    private func startCapture(_ stream: SCStream, displayID: CGDirectDisplayID?, window: WindowOption?,
                              width: Int, height: Int, fps: Int, excludeSelf: Bool) async throws {
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: screenVideoQueue)
        try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: screenAudioQueue)
        // A static window may only produce one complete frame, before startCapture returns.
        stateLock.withLock {
            scStream = stream
            activeDisplayID = displayID
            activeWindow = window
            activeDisplayWidth = width
            activeDisplayHeight = height
            activeDisplayFPS = fps
            activeExcludeSelf = excludeSelf
        }
        do {
            try await stream.startCapture()
        } catch {
            _ = detachScreenStream(matching: stream)
            throw error
        }
        guard stateLock.withLock({ scStream === stream }) else {
            try? await stream.stopCapture()
            throw CancellationError()
        }
    }

    private func detachScreenStream(matching expected: SCStream? = nil) -> SCStream? {
        stateLock.withLock {
            guard let current = scStream, expected == nil || expected === current else { return nil }
            scStream = nil
            activeDisplayID = nil
            activeWindow = nil
            // Queue the clear after in-flight video callbacks and before the next stream is installed.
            screenVideoQueue.async { [weak self] in self?.onScreenVideoFrame?(nil, nil) }
            screenAudioQueue.async { [weak self] in self?.onScreenAudioEnded?() }
            return current
        }
    }

    public func stopScreenCapture() async {
        if let stream = detachScreenStream() {
            try? await stream.stopCapture()
        }
    }

    // MARK: - Camera Capture

    func hasCameraFrame(for deviceID: String?) -> Bool {
        stateLock.withLock { cameraDeliveredFrame && activeCameraID == deviceID }
    }

    public func startCameraCapture(deviceID: String, forceRestart: Bool = false) throws {
        stateLock.lock()
        let alreadyMatching = cameraSession != nil && activeCameraID == deviceID
        stateLock.unlock()
        if alreadyMatching && !forceRestart {
            return
        }
        stopCameraCapture()

        guard let device = AVCaptureDevice(uniqueID: deviceID) else {
            throw NSError(domain: "StreamShadows", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "Selected camera is no longer available."
            ])
        }

        let session = AVCaptureSession()
        session.beginConfiguration()
        if session.canSetSessionPreset(.hd1920x1080) {
            session.sessionPreset = .hd1920x1080
        } else if session.canSetSessionPreset(.hd1280x720) {
            session.sessionPreset = .hd1280x720
        }

        let input = try AVCaptureDeviceInput(device: device)
        guard session.canAddInput(input) else {
            throw NSError(domain: "StreamShadows", code: 3, userInfo: [
                NSLocalizedDescriptionKey: "Could not attach camera input."
            ])
        }
        session.addInput(input)

        let output = AVCaptureVideoDataOutput()
        output.videoSettings = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ]
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: cameraQueue)

        guard session.canAddOutput(output) else {
            throw NSError(domain: "StreamShadows", code: 4, userInfo: [
                NSLocalizedDescriptionKey: "Could not attach camera video output."
            ])
        }
        session.addOutput(output)
        session.commitConfiguration()

        attachCameraSession(session, deviceID: deviceID, output: output)
        cameraQueue.async { [weak self] in
            guard let self, self.stateLock.withLock({ self.cameraSession === session }) else { return }
            session.startRunning()
        }
    }

    func attachCameraSession(_ session: AVCaptureSession, deviceID: String, output: AVCaptureVideoDataOutput) {
        stateLock.withLock {
            cameraSession = session
            cameraOutput = output
            cameraDeliveredFrame = false
            activeCameraID = deviceID
        }
    }

    public func stopCameraCapture() {
        _ = detachCameraSession(matching: nil)
    }

    private func detachCameraSession(matching expected: AVCaptureSession?) -> Bool {
        stateLock.withLock {
            guard let session = cameraSession, expected == nil || expected === session else { return false }
            cameraSession = nil
            cameraOutput = nil
            cameraDeliveredFrame = false
            activeCameraID = nil
            // Queue the clear before a replacement can attach and deliver its first frame.
            cameraQueue.async { [weak self] in
                self?.onCameraVideoFrame?(nil)
                if session.isRunning { session.stopRunning() }
            }
            return true
        }
    }

    // MARK: - Microphone Capture

    public func startMicrophoneCapture(deviceID: String, forceRestart: Bool = false) throws {
        stateLock.lock()
        let alreadyMatching = micSession != nil && activeMicID == deviceID
        stateLock.unlock()
        if alreadyMatching && !forceRestart {
            return
        }
        stopMicrophoneCapture()

        guard let device = AVCaptureDevice(uniqueID: deviceID) else {
            throw NSError(domain: "StreamShadows", code: 5, userInfo: [
                NSLocalizedDescriptionKey: "Selected microphone is no longer available."
            ])
        }

        let session = AVCaptureSession()
        session.beginConfiguration()

        let input = try AVCaptureDeviceInput(device: device)
        guard session.canAddInput(input) else {
            throw NSError(domain: "StreamShadows", code: 6, userInfo: [
                NSLocalizedDescriptionKey: "Could not attach microphone input."
            ])
        }
        session.addInput(input)

        let output = AVCaptureAudioDataOutput()
        // Request canonical 48kHz stereo Float32 PCM so 24-bit/32-bit USB & XLR interfaces convert cleanly in CoreAudio
        output.audioSettings = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsNonInterleaved: false
        ]
        output.setSampleBufferDelegate(self, queue: micQueue)

        guard session.canAddOutput(output) else {
            throw NSError(domain: "StreamShadows", code: 7, userInfo: [
                NSLocalizedDescriptionKey: "Could not attach microphone audio output."
            ])
        }
        session.addOutput(output)
        session.commitConfiguration()

        attachMicrophoneSession(session, deviceID: deviceID, output: output)
        micQueue.async { [weak self] in
            guard let self, self.stateLock.withLock({ self.micSession === session }) else { return }
            session.startRunning()
        }
    }

    func attachMicrophoneSession(_ session: AVCaptureSession, deviceID: String, output: AVCaptureAudioDataOutput) {
        stateLock.withLock {
            micSession = session
            micOutput = output
            activeMicID = deviceID
        }
    }

    public func stopMicrophoneCapture() {
        _ = detachMicrophoneSession(matching: nil)
    }

    private func detachMicrophoneSession(matching expected: AVCaptureSession?) -> Bool {
        stateLock.withLock {
            guard let session = micSession, expected == nil || expected === session else { return false }
            micSession = nil
            micOutput = nil
            activeMicID = nil
            micQueue.async { [weak self] in
                self?.onMicAudioEnded?()
                if session.isRunning { session.stopRunning() }
            }
            return true
        }
    }

    public func stopAll() async {
        await stopScreenCapture()
        stopCameraCapture()
        stopMicrophoneCapture()
    }
}

// MARK: - SCStreamOutput & SCStreamDelegate

extension CaptureManager: SCStreamOutput, SCStreamDelegate {
    public func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard CMSampleBufferIsValid(sampleBuffer) else { return }
        let source = stateLock.withLock { (current: scStream === stream, window: activeWindow != nil) }
        guard source.current else { return }
        switch type {
        case .screen:
            guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
                    as? [[SCStreamFrameInfo: Any]],
                  let frameInfo = attachments.first,
                  let rawStatus = frameInfo[.status] as? Int,
                  let status = SCFrameStatus(rawValue: rawStatus) else { return }
            switch status {
            case .complete, .started:
                if let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) {
                    let contentRect = source.window ? Self.windowContentRect(frameInfo, pixelBuffer: pixelBuffer) : nil
                    onScreenVideoFrame?(pixelBuffer, contentRect)
                }
            case .blank, .suspended, .stopped:
                onScreenVideoFrame?(nil, nil)
            case .idle:
                break
            @unknown default:
                break
            }
        case .audio:
            onScreenAudioBuffer?(sampleBuffer)
        case .microphone:
            onMicAudioBuffer?(sampleBuffer)
        @unknown default:
            break
        }
    }

    /// ScreenCaptureKit puts aspect-fitted window pixels at the top left of its surface.
    /// The content size and display scale can change on each frame as the window moves or resizes.
    static func windowContentRect(_ info: [SCStreamFrameInfo: Any], pixelBuffer: CVPixelBuffer) -> CGRect {
        // Preserve window semantics on a startup frame without geometry. Its alpha can
        // still require compositing even when the whole capture surface is used.
        let surface = CGRect(x: 0, y: 0, width: CVPixelBufferGetWidth(pixelBuffer), height: CVPixelBufferGetHeight(pixelBuffer))
        guard let dict = info[.contentRect] as? NSDictionary,
              let points = CGRect(dictionaryRepresentation: dict),
              let scale = info[.scaleFactor] as? CGFloat, scale.isFinite, scale > 0 else { return surface }
        let rect = points.applying(CGAffineTransform(scaleX: scale, y: scale))
        // Convert the surface's top-down coordinates to Core Image's bottom-up coordinates.
        let imageRect = CGRect(x: rect.minX.rounded(), y: (surface.height - rect.maxY).rounded(),
                               width: rect.width.rounded(), height: rect.height.rounded()).intersection(surface)
        return imageRect.isEmpty ? surface : imageRect
    }

    public func stream(_ stream: SCStream, didStopWithError error: Error) {
        guard detachScreenStream(matching: stream) != nil else { return }
        onCaptureError?("Screen capture stopped: \(error.localizedDescription)")
    }
}

// MARK: - AVCaptureVideoDataOutputSampleBufferDelegate & AVCaptureAudioDataOutputSampleBufferDelegate

extension CaptureManager: AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {
    public func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard CMSampleBufferIsValid(sampleBuffer) else { return }
        if output is AVCaptureVideoDataOutput {
            guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
            let current = stateLock.withLock {
                guard cameraOutput === output else { return false }
                cameraDeliveredFrame = true
                return true
            }
            if current { onCameraVideoFrame?(pixelBuffer) }
        } else if output is AVCaptureAudioDataOutput {
            guard stateLock.withLock({ micOutput === output }) else { return }
            onMicAudioBuffer?(sampleBuffer)
        }
    }
}
