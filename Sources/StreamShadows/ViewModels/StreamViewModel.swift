import Foundation
import SwiftUI
import AppKit
import CoreGraphics
import AVFoundation
import UniformTypeIdentifiers

@MainActor
public final class StreamViewModel: ObservableObject {
    // MARK: - Devices & Permissions
    @Published public var displays: [DisplayOption] = []
    @Published public var selectedDisplayID: CGDirectDisplayID?

    @Published public var windows: [WindowOption] = []
    @Published public private(set) var selectedWindow: WindowOption?
    public var selectedWindowID: CGWindowID? { selectedWindow?.id }
    @Published var captured = CaptureReadiness()
    private var canRestoreWindow = true
    private var missingWindow: WindowOption?
    private var windowRecoveryTask: Task<Void, Never>?

    @Published public var cameras: [CaptureDeviceOption] = []
    @Published public var selectedCameraID: String?

    @Published public var microphones: [CaptureDeviceOption] = []
    @Published public var selectedMicID: String?

    @Published public var hasScreenPermission: Bool = false
    @Published public var hasCameraPermission: Bool = false
    @Published public var hasMicPermission: Bool = false

    // MARK: - Source & Layout
    @Published public var sourceMode: StreamSourceMode = .screenOnly {
        didSet {
            savePreferences()
            updateCompositorConfig()
            Task { await reconfigureCaptureSources() }
        }
    }

    @Published public var screenTargetMode: ScreenCaptureTargetMode = .display {
        didSet {
            savePreferences()
            Task {
                if screenTargetMode == .window && hasScreenPermission && isBootstrapped {
                    await refreshScreenSources()
                } else {
                    await reconfigureScreenCapture()
                }
            }
        }
    }

    @Published public var pipPosition: PiPPosition = .bottomRight {
        didSet {
            savePreferences()
            updateCompositorConfig()
        }
    }

    @Published public var pipSize: PiPSize = .medium {
        didSet {
            savePreferences()
            updateCompositorConfig()
        }
    }

    @Published public var pipShape: PiPShape = .rounded {
        didSet {
            savePreferences()
            updateCompositorConfig()
        }
    }

    @Published public var mirrorCamera: Bool = true {
        didSet {
            savePreferences()
            updateCompositorConfig()
        }
    }

    @Published public var excludeSelfFromCapture: Bool = true {
        didSet {
            savePreferences()
            Task { await reconfigureScreenCapture() }
        }
    }

    // MARK: - Audio Mixer
    @Published public var systemAudioEnabled: Bool = true {
        didSet {
            savePreferences()
            pushAudioMixerSettings()
        }
    }
    @Published public var systemAudioMuted: Bool = false {
        didSet {
            savePreferences()
            pushAudioMixerSettings()
        }
    }
    @Published public var systemAudioVolume: Float = 1.0 {
        didSet {
            savePreferences()
            pushAudioMixerSettings()
        }
    }

    @Published public var micAudioEnabled: Bool = true {
        didSet {
            savePreferences()
            pushAudioMixerSettings()
            reconfigureMicCapture()
        }
    }
    @Published public var micAudioMuted: Bool = false {
        didSet {
            savePreferences()
            pushAudioMixerSettings()
        }
    }
    @Published public var micAudioVolume: Float = 1.0 {
        didSet {
            savePreferences()
            pushAudioMixerSettings()
        }
    }
    @Published public var micNoiseGateThreshold: Float = 0.0 {
        didSet {
            savePreferences()
            pushAudioMixerSettings()
        }
    }
    @Published public var micDelayMs: Int = 0 {
        didSet {
            savePreferences()
            pushAudioMixerSettings()
        }
    }
    @Published public var audioDuckingAmount: Float = 0.0 {
        didSet {
            savePreferences()
            pushAudioMixerSettings()
        }
    }
    @Published public var micMonitoringEnabled: Bool = false {
        didSet { pushAudioMixerSettings() }
    }

    // MARK: - Scene Presets
    @Published public var scenes: [ScenePreset] = ScenePreset.defaults
    @Published public var activeSceneID: String?

    @Published public var masterMuted: Bool = false {
        didSet {
            savePreferences()
            pushAudioMixerSettings()
        }
    }
    @Published public var masterVolume: Float = 1.0 {
        didSet {
            savePreferences()
            pushAudioMixerSettings()
        }
    }

    let meterDisplay = DisplayValue(AudioLevels())

    // MARK: - Destinations
    @Published public var destinations: [StreamDestinationConfig] = []

    // MARK: - Output & Engine
    @Published public var qualityPreset: VideoQualityPreset = .p1080_30 {
        didSet {
            savePreferences()
            updateCompositorConfig()
            Task { await reconfigureScreenCapture() }
        }
    }

    @Published public var encoderPreference: VideoEncoderPreference = .hardwareVideoToolbox {
        didSet { savePreferences() }
    }

    @Published public var autoReconnectEnabled: Bool = true {
        didSet {
            savePreferences()
            if !autoReconnectEnabled, case .reconnecting = streamState { stopStream() }
        }
    }

    @Published public var customFFmpegPath: String = "" {
        didSet {
            savePreferences()
            refreshFFmpegDetection()
        }
    }

    @Published public var detectedFFmpegPath: String?

    // MARK: - Recording Settings & State
    @Published public var recordingFormat: RecordingFormat = .mp4 {
        didSet { savePreferences() }
    }
    @Published public var highQualityRecording = false {
        didSet { savePreferences() }
    }
    @Published public var recordingDirectoryPath: String = LocalRecorder.defaultRecordingsDirectory().path {
        didSet { savePreferences() }
    }
    /// When enabled (default), clicking Record prompts with a native Save dialog to pick exact location & filename.
    @Published public var askRecordingLocationOnRecord: Bool = true {
        didSet { savePreferences() }
    }
    @Published public var recordingCountdownEnabled: Bool = false {
        didSet { savePreferences() }
    }
    @Published public var recordingState: RecordingState = .idle
    @Published public var recordingElapsedText: String = "00:00:00"
    @Published public var recordingFileSizeText: String = ""
    @Published public var lastRecordingURL: URL?

    // MARK: - Live State
    @Published public var streamState: StreamState = .idle
    let previewDisplay = DisplayValue<CGImage?>(nil)
    @Published public private(set) var failedDestinations: Set<StreamingPlatform> = []
    @Published public var telemetry = StreamTelemetry()
    @Published public var bitrateHistory: [Double] = []
    @Published public var elapsedTimeText: String = "00:00:00"

    private var progressWindow = EncoderProgressWindow()

    var publishingPreset: VideoQualityPreset {
        qualityPreset.publishingPreset(includesX: readyDestinations.contains { $0.platform == .x })
    }

    private var healthAssessment: (level: StreamHealthLevel, detail: String) {
        if streamState.isLive, failedDestinations.isEmpty, let issue = captureSetupIssue {
            return (.poor, issue)
        }
        if streamState.isLive, failedDestinations.isEmpty, let last = progressWindow.lastUpdate,
           ProcessInfo.processInfo.systemUptime - last > 5 {
            return (.poor, "No encoder progress for five seconds. Check the connection and the platform dashboard.")
        }
        return telemetry.assessment(targetBitrateKbps: publishingPreset.videoBitrateKbps,
                                    hasFailedDestination: !failedDestinations.isEmpty,
                                    recent: progressWindow.performance)
    }

    func updateEncoderProgress(_ stats: StreamTelemetry, at timestamp: TimeInterval) {
        progressWindow.update(stats, at: timestamp, targetFPS: publishingPreset.fps)
        telemetry = stats
        if let kbps = recentBitrateKbps {
            bitrateHistory.append(kbps)
            if bitrateHistory.count > 32 {
                bitrateHistory.removeFirst(bitrateHistory.count - 32)
            }
        } else if !bitrateHistory.isEmpty {
            bitrateHistory.removeAll(keepingCapacity: true)
        }
    }

    var recentBitrateKbps: Double? { progressWindow.performance?.bitrateKbps }
    public var streamHealth: StreamHealthLevel { healthAssessment.level }
    public var streamHealthDetail: String { healthAssessment.detail }
    @Published public var logs: [String] = []
    @Published public var statusBanner: String?
    private var screenCaptureNotice: String?

    // MARK: - Services
    private let captureManager = CaptureManager()
    private let compositor = FrameCompositor()
    private let audioMixer = AudioMixer()
    private let streamer = RTMPStreamer()
    private let recorder = LocalRecorder()
    private let keychain: any StreamKeyStorage
    private let sleepPreventer = SleepPreventer()
    private let defaults: UserDefaults

    private var uptimeTimer: Timer?
    private var recordingTimer: Timer?
    private var readingRecordingFileSize = false
    private var recordingAccumulatedSeconds: TimeInterval = 0
    private var recordingSegmentStartDate: Date?
    private var countdownTask: Task<Void, Never>?

    private var reconnectTask: Task<Void, Never>?
    private var reconnectAttempt: Int = 0
    private let maxReconnectAttempts: Int = 5
    private var userRequestedStreamStop: Bool = false
    private var appIconCache: [pid_t: NSImage] = [:]

    private var restoringPreferences = true
    private var pendingURLWrites: Set<StreamingPlatform> = []
    private var pendingKeyWrites: Set<StreamingPlatform> = []
    private var isBootstrapped = false
    private var isPreviewWindowHidden = true
    private var isRequestingMicPermission = false
    private var hasAutoPromptedMic = false
    private var isRequestingCameraPermission = false
    private var hasAutoPromptedCamera = false
    private var spaceObserver: NSObjectProtocol?
    private var spaceRefreshTask: Task<Void, Never>?
    private var notificationObservers: [NSObjectProtocol] = []
    private var destinationSaveTasks: [StreamingPlatform: Task<Void, Never>] = [:]

    public convenience init() {
        self.init(defaults: .standard, keychain: KeychainStore())
    }

    init(defaults: UserDefaults, keychain: any StreamKeyStorage) {
        self.defaults = defaults
        self.keychain = keychain
        loadPreferences()
        restoringPreferences = false
        refreshFFmpegDetection()
        wireCallbacks()
    }

    // MARK: - Computed Helpers

    public var readyDestinations: [StreamDestinationConfig] {
        destinations.filter { $0.isReadyToStream }
    }

    public var captureSetupIssue: String? {
        if sourceMode == .cameraOnly {
            guard hasCameraPermission else { return "Grant Camera access in Sources to use Camera Only." }
            guard let selectedCameraID else { return "Connect a camera and select it in Sources." }
            guard captured.cameraID == selectedCameraID, captured.hasCameraFrame else {
                return "Waiting for video from the selected camera."
            }
        } else {
            // The screen is the primary image in Screen + Cam. An unavailable
            // overlay should not interrupt an otherwise usable screen broadcast.
            guard hasScreenPermission else { return "Grant Screen Recording access in Sources to capture your screen." }
            switch screenTargetMode {
            case .display:
                guard let selectedDisplayID else { return "Choose a connected display in Sources to capture." }
                guard captured.displayID == selectedDisplayID, captured.hasScreenFrame else {
                    return "Waiting for video from the selected display."
                }
            case .window:
                guard let selectedWindow else { return "Choose a window in Sources to capture." }
                guard selectedWindow.identifies(captured.window), captured.hasScreenFrame else {
                    return "Waiting for the selected window. If it closed, refresh Sources and select it again."
                }
            }
        }
        return nil
    }

    public var streamSetupIssue: String? {
        if detectedFFmpegPath == nil { return RTMPStreamerError.ffmpegNotFound.localizedDescription }
        return captureSetupIssue ?? StreamDestinationConfig.setupIssue(in: destinations)
    }

    public var canStartStream: Bool {
        !streamState.isActive && streamSetupIssue == nil
    }

    public var canStartRecording: Bool {
        !recordingState.isActive && detectedFFmpegPath != nil && captureSetupIssue == nil
    }

    public var isEncodingActive: Bool {
        streamState.isActive || recordingState.isActive
    }

    private var isPipelineProducingFrames: Bool {
        streamState == .starting || streamState.isLive || recordingState.isRecording
    }

    // MARK: - Lifecycle

    public func bootstrap() async {
        guard !isBootstrapped else { return }
        isBootstrapped = true

        updateDiscoveredDisplays(CaptureManager.listConnectedDisplays())

        spaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.spaceRefreshTask?.cancel()
                self.spaceRefreshTask = Task {
                    // Wait until macOS finishes animating the transition and publishes the new window.
                    try? await Task.sleep(for: .milliseconds(650))
                    guard !Task.isCancelled, self.sourceMode.usesScreen,
                          self.screenTargetMode == .window, self.hasScreenPermission else { return }
                    await self.refreshScreenSources()
                }
            }
        }
        let nc = NotificationCenter.default
        notificationObservers.append(
            nc.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    await self?.refreshScreenSources()
                }
            }
        )

        notificationObservers.append(
            nc.addObserver(
                forName: NSApplication.didBecomeActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    let hadScreen = self.hasScreenPermission
                    self.refreshPermissionStatus()
                    if !hadScreen && self.hasScreenPermission {
                        await self.refreshAllDevices()
                    } else if self.hasScreenPermission && self.sourceMode.usesScreen {
                        await self.refreshScreenSources()
                    }
                }
            }
        )

        // Hot-plug camera & microphone detection
        for name in [AVCaptureDevice.wasConnectedNotification, AVCaptureDevice.wasDisconnectedNotification] {
            notificationObservers.append(
                nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    Task { @MainActor in
                        guard let self else { return }
                        await self.refreshAllDevices()
                        self.reconfigureCameraCapture()
                        self.reconfigureMicCapture()
                    }
                }
            )
        }

        refreshPermissionStatus()
        await refreshAllDevices()

        if detectedFFmpegPath == nil {
            statusBanner = "FFmpeg not found. Install via `brew install ffmpeg` or set its path in the Output tab to enable streaming and recording."
        }

        updateCompositorConfig()
        pushAudioMixerSettings()

        compositor.start()
        audioMixer.start()
        await reconfigureCaptureSources()
    }

    func setPreviewWindowVisible(_ visible: Bool) {
        let hidden = !visible
        guard isPreviewWindowHidden != hidden else { return }
        isPreviewWindowHidden = hidden
        updateCompositorConfig()
    }

    /// Synchronously flushes pending Keychain saves and gracefully finalizes active recordings before app termination.
    public func shutdownSynchronously() {
        countdownTask?.cancel()
        reconnectTask?.cancel()
        flushPendingDestinationSaves()
        spaceRefreshTask?.cancel()
        windowRecoveryTask?.cancel()
        if let spaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(spaceObserver)
            self.spaceObserver = nil
        }
        for observer in notificationObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        notificationObservers.removeAll()
        uptimeTimer?.invalidate()
        uptimeTimer = nil
        recordingTimer?.invalidate()
        recordingTimer = nil
        sleepPreventer.endPreventingSleep()
        streamer.stopAndWait(timeout: 2)
        if recordingState.isActive {
            recorder.stopAndWait(timeout: 3.0)
        } else {
            recorder.stop()
        }
        compositor.stop()
        audioMixer.stop()
        Task {
            await captureManager.stopAll()
        }
    }

    // MARK: - Banner Dismissal

    public func dismissStatusBanner() {
        statusBanner = nil
    }

    public func dismissStreamError() {
        if case .error = streamState {
            streamState = .idle
        }
    }

    public func dismissRecordingError() {
        if case .error = recordingState {
            recordingState = .idle
        }
    }

    // MARK: - Permissions & Device Discovery

    public func refreshPermissionStatus() {
        hasScreenPermission = CaptureManager.hasScreenCapturePermission()
        let cameraAllowed = CaptureManager.cameraAuthorizationStatus() == .authorized
        let micAllowed = CaptureManager.microphoneAuthorizationStatus() == .authorized
        if hasCameraPermission != cameraAllowed {
            hasCameraPermission = cameraAllowed
            reconfigureCameraCapture()
        }
        if hasMicPermission != micAllowed {
            hasMicPermission = micAllowed
            reconfigureMicCapture()
        }
    }

    public func requestScreenPermission() {
        let granted = CaptureManager.requestScreenCapturePermission()
        refreshPermissionStatus()
        if !granted && !hasScreenPermission {
            openSystemSettingsPrivacy("Privacy_ScreenCapture")
            statusBanner = "Enable StreamShadows in System Settings → Privacy & Security → Screen & System Audio Recording, then quit and reopen StreamShadows."
        }
        Task {
            try? await Task.sleep(for: .milliseconds(500))
            await refreshAllDevices()
        }
    }

    public func requestCameraPermission() {
        guard !isRequestingCameraPermission else { return }
        isRequestingCameraPermission = true
        hasAutoPromptedCamera = true
        Task {
            defer { isRequestingCameraPermission = false }
            let granted = await CaptureManager.requestCameraAccess()
            hasCameraPermission = granted
            if granted {
                cameras = await Task.detached(priority: .userInitiated) { [captureManager] in captureManager.listCameras() }.value
                chooseAvailableCamera()
                reconfigureCameraCapture()
            }
        }
    }

    public func requestMicPermission() {
        guard !isRequestingMicPermission else { return }
        isRequestingMicPermission = true
        hasAutoPromptedMic = true
        Task {
            defer { isRequestingMicPermission = false }
            let granted = await CaptureManager.requestMicrophoneAccess()
            hasMicPermission = granted
            if granted {
                microphones = await Task.detached(priority: .userInitiated) { [captureManager] in captureManager.listMicrophones() }.value
                chooseAvailableMicrophone()
                reconfigureMicCapture()
            }
        }
    }

    public func openSystemSettingsPrivacy(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
            NSWorkspace.shared.open(url)
        }
    }

    private var refreshingDevices = false
    private var refreshRequested = false

    public func refreshAllDevices() async {
        refreshRequested = true
        guard !refreshingDevices else { return }
        refreshingDevices = true
        defer { refreshingDevices = false }
        while refreshRequested {
            refreshRequested = false
            await refreshDeviceList()
        }
    }

    private func refreshDeviceList() async {
        refreshPermissionStatus()
        cameras = await Task.detached(priority: .userInitiated) { [captureManager] in captureManager.listCameras() }.value
        chooseAvailableCamera()

        microphones = await Task.detached(priority: .userInitiated) { [captureManager] in captureManager.listMicrophones() }.value
        chooseAvailableMicrophone()

        await refreshScreenSources()
    }

    @Published public private(set) var refreshingScreenSources = false
    private var screenRefreshRequested = false
    public func refreshScreenSources() async {
        screenRefreshRequested = true
        guard !refreshingScreenSources else { return }
        refreshingScreenSources = true
        defer { refreshingScreenSources = false }
        while screenRefreshRequested {
            screenRefreshRequested = false
            await discoverScreenSources()
        }
    }

    private func discoverScreenSources() async {
        let physicalDisplays = CaptureManager.listConnectedDisplays()

        do {
            let foundDisplays = try await captureManager.refreshDisplays()
            updateDiscoveredDisplays(foundDisplays.isEmpty ? physicalDisplays : foundDisplays)
            updateDiscoveredWindows(captureManager.listShareableWindows())
            hasScreenPermission = CaptureManager.hasScreenCapturePermission()
        } catch {
            updateDiscoveredDisplays(physicalDisplays)
            let message = "Could not refresh capture sources: \(error.localizedDescription)"
            appendLog(message)
            showScreenCaptureNotice(message)
            return
        }

        await reconfigureScreenCapture()
    }

    func updateDiscoveredDisplays(_ discovered: [DisplayOption]) {
        displays = discovered
        let preferred = defaults.string(forKey: "preferredDisplayUUID")
        if let current = discovered.first(where: { $0.id == selectedDisplayID }),
           preferred == nil || preferred == current.persistentID { return }
        if isEncodingActive {
            if selectedDisplayID != nil, sourceMode.usesScreen, screenTargetMode == .display {
                showScreenCaptureNotice("The selected display disconnected. Choose a display in Sources to resume capture.")
            }
            selectedDisplayID = nil
        } else if let preferred {
            let matches = discovered.filter { $0.persistentID == preferred }
            selectedDisplayID = matches.count == 1 ? matches[0].id : nil
        } else {
            selectedDisplayID = discovered.first?.id
        }
    }

    func updateDiscoveredWindows(_ discovered: [WindowOption]) {
        windows = discovered.sorted {
            if $0.isOnScreen != $1.isOnScreen {
                return $0.isOnScreen && !$1.isOnScreen
            }
            let order = $0.pickerLabel.localizedStandardCompare($1.pickerLabel)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
        if let previous = selectedWindow ?? missingWindow {
            let wasAttached = selectedWindow != nil
            selectedWindow = discovered.first { previous.identifies($0) }
            if selectedWindow == nil, !previous.title.isEmpty {
                // Fullscreen transitions can replace the window within the same running game.
                let replacements = discovered.filter {
                    $0.processID == previous.processID && $0.bundleIdentifier == previous.bundleIdentifier &&
                    $0.title == previous.title
                }
                if replacements.count == 1 {
                    selectedWindow = replacements[0]
                    appendLog("Reconnected to \(replacements[0].displayLabel) after its window changed.")
                }
            }
            if selectedWindow != nil {
                missingWindow = nil
                windowRecoveryTask?.cancel()
            } else {
                missingWindow = previous
                if wasAttached, sourceMode.usesScreen, screenTargetMode == .window {
                    showScreenCaptureNotice("Waiting for the selected window to return. You can choose another window in Sources.")
                    if isBootstrapped { scheduleWindowRediscovery() }
                }
            }
            return
        }

        guard canRestoreWindow, !isEncodingActive,
              let bundle = defaults.string(forKey: "preferredWindowBundle"),
              let title = defaults.string(forKey: "preferredWindowTitle") else { return }
        let matches = discovered.filter { $0.bundleIdentifier == bundle && $0.title == title }
        if matches.count == 1 {
            selectedWindow = matches[0]
            canRestoreWindow = false
        }
    }

    private func scheduleWindowRediscovery() {
        windowRecoveryTask?.cancel()
        windowRecoveryTask = Task { [weak self] in
            // A full-screen transition can briefly leave the game with no shareable window.
            for delay in [500, 1_000, 2_000, 4_000] {
                do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
                guard let self, missingWindow != nil, sourceMode.usesScreen, screenTargetMode == .window else { return }
                await refreshScreenSources()
            }
        }
    }

    func selectScreenTargetMode(_ mode: ScreenCaptureTargetMode) {
        // The segmented picker may call its setter during an AppKit update.
        // Commit selections in order after that transaction completes.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.screenTargetMode != mode else { return }
            self.screenTargetMode = mode
        }
    }

    public func selectDisplay(_ id: CGDirectDisplayID?) {
        defaults.set(displays.first(where: { $0.id == id })?.persistentID, forKey: "preferredDisplayUUID")
        if selectedDisplayID == id {
            if id != nil {
                retryScreenCapture()
            }
            return
        }
        selectedDisplayID = id
        Task { await reconfigureScreenCapture() }
    }

    public func selectPrimaryDisplay() {
        guard let target = displays.first(where: \.isMain) ?? displays.first else { return }
        if screenTargetMode != .display {
            screenTargetMode = .display
        }
        selectDisplay(target.id)
    }

    public func cycleDisplay() {
        guard displays.count > 1 else {
            selectPrimaryDisplay()
            return
        }
        if screenTargetMode != .display {
            screenTargetMode = .display
        }
        if let currentID = selectedDisplayID,
           let idx = displays.firstIndex(where: { $0.id == currentID }) {
            let next = displays[(idx + 1) % displays.count]
            selectDisplay(next.id)
        } else {
            selectPrimaryDisplay()
        }
    }

    public func toggleScreenTargetMode() {
        guard sourceMode.usesScreen else { return }
        selectScreenTargetMode(screenTargetMode == .display ? .window : .display)
    }

    public func retryActiveCapture() {
        if sourceMode == .cameraOnly {
            reconfigureCameraCapture(forceRestart: true)
        } else {
            retryScreenCapture()
        }
    }

    private func retryScreenCapture() {
        captured.hasScreenFrame = false
        captured.window = nil
        captured.displayID = nil
        Task { await reconfigureScreenCapture(forceRestart: true) }
    }

    public func selectWindow(_ id: CGWindowID?) {
        if let id, selectedWindowID == id {
            retryScreenCapture()
            return
        }
        windowRecoveryTask?.cancel()
        missingWindow = nil
        let chosen = windows.first { $0.id == id }
        selectedWindow = chosen
        canRestoreWindow = false
        if let chosen, let bundle = chosen.bundleIdentifier, !bundle.isEmpty, !chosen.title.isEmpty {
            defaults.set(bundle, forKey: "preferredWindowBundle")
            defaults.set(chosen.title, forKey: "preferredWindowTitle")
        } else {
            defaults.removeObject(forKey: "preferredWindowBundle")
            defaults.removeObject(forKey: "preferredWindowTitle")
        }
        Task { await reconfigureScreenCapture() }
    }

    static func availableDevice(_ devices: [CaptureDeviceOption], preferred: String?, systemDefault: String?) -> String? {
        for candidate in [preferred, systemDefault].compactMap({ $0 }) {
            if devices.contains(where: { $0.id == candidate }) { return candidate }
        }
        return devices.first?.id
    }

    private func chooseAvailableCamera() {
        selectedCameraID = Self.availableDevice(cameras, preferred: defaults.string(forKey: "preferredCameraID"),
                                                systemDefault: AVCaptureDevice.default(for: .video)?.uniqueID)
    }

    private func chooseAvailableMicrophone() {
        selectedMicID = Self.availableDevice(microphones, preferred: defaults.string(forKey: "preferredMicID"),
                                             systemDefault: AVCaptureDevice.default(for: .audio)?.uniqueID)
    }

    public func selectCamera(_ id: String?) {
        let retry = id != nil && id == selectedCameraID
        defaults.set(id, forKey: "preferredCameraID")
        selectedCameraID = id
        reconfigureCameraCapture(forceRestart: retry)
    }

    public func selectMicrophone(_ id: String?) {
        let retry = id != nil && id == selectedMicID
        defaults.set(id, forKey: "preferredMicID")
        selectedMicID = id
        reconfigureMicCapture(forceRestart: retry)
    }

    // MARK: - Capture Control

    private func reconfigureCaptureSources() async {
        await reconfigureScreenCapture()
        reconfigureCameraCapture()
        reconfigureMicCapture()
    }

    private var updatingScreenCapture = false
    private var screenCaptureNeedsUpdate = false
    private var screenCaptureForceRestart = false

    private func reconfigureScreenCapture(forceRestart: Bool = false) async {
        guard isBootstrapped else { return }
        screenCaptureNeedsUpdate = true
        if forceRestart { screenCaptureForceRestart = true }
        guard !updatingScreenCapture else { return }
        updatingScreenCapture = true
        while screenCaptureNeedsUpdate {
            screenCaptureNeedsUpdate = false
            let shouldForce = screenCaptureForceRestart
            screenCaptureForceRestart = false
            await applyScreenSelection(forceRestart: shouldForce)
        }
        updatingScreenCapture = false
    }

    private func applyScreenSelection(forceRestart: Bool = false) async {
        if sourceMode.usesScreen {
            do {
                switch screenTargetMode {
                case .display:
                    captured.window = nil
                    guard let displayID = selectedDisplayID else {
                        captured.displayID = nil
                        await captureManager.stopScreenCapture()
                        return
                    }
                    if forceRestart || captured.displayID != displayID { captured.hasScreenFrame = false }
                    try await captureManager.startScreenCapture(
                        displayID: displayID,
                        width: qualityPreset.width,
                        height: qualityPreset.height,
                        fps: qualityPreset.fps,
                        excludeSelf: excludeSelfFromCapture,
                        forceRestart: forceRestart
                    )
                    captured.displayID = displayID
                    captured.hasScreenFrame = compositor.hasScreenFrame
                case .window:
                    captured.displayID = nil
                    guard let window = selectedWindow else {
                        captured.window = nil
                        await captureManager.stopScreenCapture()
                        return
                    }
                    if forceRestart || !window.identifies(captured.window) { captured.hasScreenFrame = false }
                    try await captureManager.startWindowCapture(
                        window: window,
                        width: qualityPreset.width,
                        height: qualityPreset.height,
                        fps: qualityPreset.fps,
                        forceRestart: forceRestart
                    )
                    captured.window = window
                    captured.hasScreenFrame = compositor.hasScreenFrame
                }
                hasScreenPermission = true
                if let screenCaptureNotice, statusBanner == screenCaptureNotice { statusBanner = nil }
                screenCaptureNotice = nil
            } catch {
                captured.displayID = nil
                captured.window = nil
                appendLog("Screen capture error: \(error.localizedDescription)")
                showScreenCaptureNotice(CaptureManager.hasScreenCapturePermission()
                    ? "Screen capture failed: \(error.localizedDescription)"
                    : "Grant Screen Recording permission in System Settings to capture your screen.")
            }
        } else {
            captured.displayID = nil
            captured.window = nil
            await captureManager.stopScreenCapture()
        }
    }

    private func showScreenCaptureNotice(_ message: String) {
        screenCaptureNotice = message
        statusBanner = message
    }

    private func reconfigureCameraCapture(forceRestart: Bool = false) {
        guard isBootstrapped else { return }
        if sourceMode.usesCamera, let camID = selectedCameraID {
            let status = CaptureManager.cameraAuthorizationStatus()
            if status == .notDetermined {
                captured.cameraID = nil
                captureManager.stopCameraCapture()
                if !hasAutoPromptedCamera {
                    requestCameraPermission()
                }
                return
            }
            guard status == .authorized else {
                captured.cameraID = nil
                captureManager.stopCameraCapture()
                statusBanner = "Grant Camera permission to use your webcam."
                return
            }
            do {
                if forceRestart || captured.cameraID != camID { captured.hasCameraFrame = false }
                try captureManager.startCameraCapture(deviceID: camID, forceRestart: forceRestart)
                captured.cameraID = camID
                captured.hasCameraFrame = captureManager.hasCameraFrame(for: camID)
            } catch {
                captured.cameraID = nil
                statusBanner = "Camera capture failed: \(error.localizedDescription)"
                appendLog("Camera error: \(error.localizedDescription)")
            }
        } else {
            if sourceMode.usesCamera, captured.cameraID != nil {
                statusBanner = "The selected camera disconnected. Choose a camera in Sources."
            }
            captured.cameraID = nil
            captureManager.stopCameraCapture()
        }
    }

    private func reconfigureMicCapture(forceRestart: Bool = false) {
        guard isBootstrapped else { return }
        if micAudioEnabled, let micID = selectedMicID {
            let status = CaptureManager.microphoneAuthorizationStatus()
            if status == .notDetermined {
                if !hasAutoPromptedMic {
                    requestMicPermission()
                }
                return
            }
            guard status == .authorized else {
                captureManager.stopMicrophoneCapture()
                return
            }
            do {
                try captureManager.startMicrophoneCapture(deviceID: micID, forceRestart: forceRestart)
            } catch {
                appendLog("Microphone error: \(error.localizedDescription)")
            }
        } else {
            captureManager.stopMicrophoneCapture()
        }
    }

    // MARK: - Destination Management (Debounced Keychain + UserDefaults)

    public func updateDestination(_ updated: StreamDestinationConfig) {
        if let idx = destinations.firstIndex(where: { $0.platform == updated.platform }) {
            let platform = updated.platform
            if destinations[idx].streamKey != updated.streamKey { pendingKeyWrites.insert(platform) }
            if destinations[idx].ingestURL != updated.ingestURL { pendingURLWrites.insert(platform) }
            let enabledChanged = destinations[idx].isEnabled != updated.isEnabled
            destinations[idx] = updated

            if enabledChanged {
                savePreferences()
            }

            destinationSaveTasks[platform]?.cancel()
            destinationSaveTasks[platform] = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(400))
                guard !Task.isCancelled, let self else { return }
                self.savePreferences()
                self.savePendingURL(for: platform)
                self.savePendingKey(for: platform)
                self.destinationSaveTasks.removeValue(forKey: platform)
            }
        }
    }

    public func resetIngestURL(for platform: StreamingPlatform) {
        if let idx = destinations.firstIndex(where: { $0.platform == platform }) {
            var destination = destinations[idx]
            destination.ingestURL = platform.defaultIngestURL
            updateDestination(destination)
        }
    }

    // An ingest address can contain credentials in userinfo, path or query.
    // Keep only the built-in address or an explicitly empty field in preferences.
    private func savePendingURL(for platform: StreamingPlatform) {
        guard pendingURLWrites.contains(platform),
              let destination = destinations.first(where: { $0.platform == platform }) else { return }
        let url = destination.ingestURL
        let protected = !url.isEmpty && url != platform.defaultIngestURL
        let preference = "dest_url_\(platform.rawValue)"
        if protected || defaults.object(forKey: preference) is NSNumber {
            let status = keychain.saveIngestURL(protected ? url : "", for: platform)
            guard status == errSecSuccess || (!protected && status == errSecItemNotFound) else {
                statusBanner = "Could not save the \(platform.displayName) server address to Keychain."
                appendLog("Keychain address save warning for \(platform.displayName): OSStatus \(status)")
                return
            }
        }
        if protected {
            // One preference replacement both removes the plaintext and selects the protected item.
            defaults.set(true, forKey: preference)
        } else {
            defaults.set(url, forKey: preference)
        }
        pendingURLWrites.remove(platform)
    }

    private func savePendingKey(for platform: StreamingPlatform) {
        guard pendingKeyWrites.contains(platform),
              let destination = destinations.first(where: { $0.platform == platform }) else { return }
        let status = keychain.saveStreamKey(destination.streamKey, for: platform)
        if status == errSecSuccess || (destination.streamKey.isEmpty && status == errSecItemNotFound) {
            pendingKeyWrites.remove(platform)
        } else {
            statusBanner = "Could not save the \(platform.displayName) stream key to Keychain."
            appendLog("Keychain save warning for \(platform.displayName): OSStatus \(status)")
        }
    }

    private func flushPendingDestinationSaves() {
        guard !destinationSaveTasks.isEmpty || !pendingKeyWrites.isEmpty || !pendingURLWrites.isEmpty else { return }
        for task in destinationSaveTasks.values { task.cancel() }
        destinationSaveTasks.removeAll()
        for platform in Array(pendingURLWrites) { savePendingURL(for: platform) }
        for platform in Array(pendingKeyWrites) { savePendingKey(for: platform) }
        savePreferences()
    }

    // MARK: - Streaming Control (with Auto-Reconnect)

    public func toggleStream() {
        if streamState.isActive {
            stopStream()
        } else {
            startStream()
        }
    }

    public func startStream() {
        guard !streamState.isActive else { return }
        flushPendingDestinationSaves()

        guard detectedFFmpegPath != nil else {
            streamState = .error(RTMPStreamerError.ffmpegNotFound.localizedDescription)
            return
        }

        if let issue = streamSetupIssue {
            streamState = .error(issue)
            return
        }

        userRequestedStreamStop = false
        reconnectAttempt = 0
        reconnectTask?.cancel()
        reconnectTask = nil
        launchStreamerProcess()
    }

    private func launchStreamerProcess() {
        failedDestinations.removeAll()
        streamState = .starting
        progressWindow = EncoderProgressWindow()
        telemetry = StreamTelemetry()
        bitrateHistory.removeAll()
        elapsedTimeText = "00:00:00"

        do {
            try streamer.start(
                destinations: destinations,
                preset: qualityPreset,
                encoder: encoderPreference,
                customFFmpegPath: customFFmpegPath,
                autoReconnect: autoReconnectEnabled
            )
            updateSleepAssertion()
            updateCompositorConfig()
            pushAudioMixerSettings()
        } catch {
            streamState = .error(error.localizedDescription)
            updateSleepAssertion()
            updateCompositorConfig()
            pushAudioMixerSettings()
            appendLog("Start failed: \(error.localizedDescription)")
        }
    }

    public func stopStream() {
        guard streamState.isActive, streamState != .stopping else { return }
        userRequestedStreamStop = true
        reconnectTask?.cancel()
        reconnectTask = nil

        if case .reconnecting = streamState {
            streamState = .idle
            updateSleepAssertion()
            updateCompositorConfig()
            pushAudioMixerSettings()
            appendLog("Cancelled auto-reconnect.")
            return
        }

        streamState = .stopping
        uptimeTimer?.invalidate()
        uptimeTimer = nil
        updateSleepAssertion()
        updateCompositorConfig()
        pushAudioMixerSettings()
        streamer.stop()
        appendLog("Stopping stream…")
    }

    private func scheduleReconnect(lastError: String) {
        reconnectAttempt += 1
        guard reconnectAttempt <= maxReconnectAttempts else {
            streamState = .error("\(lastError) (Auto-reconnect exhausted after \(maxReconnectAttempts) attempts.)")
            updateSleepAssertion()
            updateCompositorConfig()
            pushAudioMixerSettings()
            return
        }

        let delaySeconds = min(15, Int(pow(2.0, Double(reconnectAttempt - 1))) * 2)
        streamState = .reconnecting(attempt: reconnectAttempt, maxAttempts: maxReconnectAttempts)
        appendLog("Connection lost (\(lastError)). Reconnecting in \(delaySeconds)s (attempt \(reconnectAttempt)/\(maxReconnectAttempts))…")
        updateCompositorConfig()
        pushAudioMixerSettings()

        reconnectTask?.cancel()
        reconnectTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delaySeconds))
            guard !Task.isCancelled, let self, !self.userRequestedStreamStop else { return }
            if let issue = self.captureSetupIssue {
                self.scheduleReconnect(lastError: issue)
            } else {
                self.launchStreamerProcess()
            }
        }
    }

    // MARK: - Recording Control (On-Click Save Panel + Countdown + Pause/Resume)

    public func toggleRecording() {
        if recordingState.isActive {
            stopRecording()
        } else {
            startRecording()
        }
    }

    public func startRecording() {
        guard !recordingState.isActive else { return }

        guard detectedFFmpegPath != nil else {
            recordingState = .error(LocalRecorderError.ffmpegNotFound.localizedDescription)
            return
        }

        if let issue = captureSetupIssue {
            recordingState = .error(issue)
            return
        }

        let chosenURL: URL
        if askRecordingLocationOnRecord {
            guard let picked = promptForRecordingSaveLocation() else {
                // User cancelled Save dialog
                return
            }
            chosenURL = picked
            recordingDirectoryPath = picked.deletingLastPathComponent().path
        } else {
            let folderURL = URL(fileURLWithPath: recordingDirectoryPath, isDirectory: true)
            chosenURL = LocalRecorder.makeRecordingURL(in: folderURL, format: recordingFormat)
        }

        if recordingCountdownEnabled {
            beginRecordingCountdown(to: chosenURL)
        } else {
            beginRecordingImmediately(to: chosenURL)
        }
    }

    private func promptForRecordingSaveLocation() -> URL? {
        let panel = NSSavePanel()
        panel.title = "Save Recording As"
        panel.prompt = "Start Recording"
        panel.canCreateDirectories = true

        let defaultDir = URL(fileURLWithPath: recordingDirectoryPath, isDirectory: true)
        try? FileManager.default.createDirectory(at: defaultDir, withIntermediateDirectories: true)
        panel.directoryURL = defaultDir

        let suggested = LocalRecorder.makeRecordingURL(in: defaultDir, format: recordingFormat)
        panel.nameFieldStringValue = suggested.lastPathComponent
        if let utType = UTType(filenameExtension: recordingFormat.fileExtension) {
            panel.allowedContentTypes = [utType]
        }

        NSApp.activate(ignoringOtherApps: true)
        return panel.runModal() == .OK ? panel.url : nil
    }

    private func beginRecordingCountdown(to fileURL: URL) {
        countdownTask?.cancel()
        recordingState = .countdown(remaining: 3, fileURL: fileURL)
        countdownTask = Task { [weak self] in
            for remaining in stride(from: 3, through: 1, by: -1) {
                guard !Task.isCancelled, let self else { return }
                self.recordingState = .countdown(remaining: remaining, fileURL: fileURL)
                try? await Task.sleep(for: .seconds(1))
            }
            guard !Task.isCancelled, let self else { return }
            self.beginRecordingImmediately(to: fileURL)
        }
    }

    private func beginRecordingImmediately(to fileURL: URL) {
        if let issue = captureSetupIssue {
            recordingState = .error(issue)
            return
        }
        recordingElapsedText = "00:00:00"
        recordingFileSizeText = "0 MB"
        recordingAccumulatedSeconds = 0

        do {
            let savedURL = try recorder.start(
                outputURL: fileURL,
                format: recordingFormat,
                preset: qualityPreset,
                encoder: encoderPreference,
                customFFmpegPath: customFFmpegPath,
                highQuality: highQualityRecording
            )
            let now = Date()
            recordingSegmentStartDate = now
            recordingState = .recording(startedAt: now, fileURL: savedURL)
            startRecordingTimer()
            updateSleepAssertion()
            updateCompositorConfig()
            pushAudioMixerSettings()
        } catch {
            recordingState = .error(error.localizedDescription)
            updateSleepAssertion()
            updateCompositorConfig()
            pushAudioMixerSettings()
            appendLog("Recording failed to start: \(error.localizedDescription)")
        }
    }

    public func togglePauseRecording() {
        switch recordingState {
        case .recording(let startedAt, let fileURL):
            recordingAccumulatedSeconds += max(0, Date().timeIntervalSince(startedAt))
            recordingSegmentStartDate = nil
            recorder.setPaused(true)
            recordingState = .paused(accumulated: recordingAccumulatedSeconds, fileURL: fileURL)
            updateCompositorConfig()
            pushAudioMixerSettings()
            appendLog("Recording paused.")
        case .paused(_, let fileURL):
            let resumedAt = Date()
            recordingSegmentStartDate = resumedAt
            recorder.setPaused(false)
            recordingState = .recording(startedAt: resumedAt, fileURL: fileURL)
            updateCompositorConfig()
            pushAudioMixerSettings()
            appendLog("Recording resumed.")
        default:
            break
        }
    }

    public func stopRecording() {
        guard recordingState.isActive, recordingState != .stopping else { return }
        if recordingState.isCountdown {
            countdownTask?.cancel()
            countdownTask = nil
            recordingState = .idle
            return
        }

        recordingState = .stopping
        recordingTimer?.invalidate()
        recordingTimer = nil
        recordingSegmentStartDate = nil
        updateSleepAssertion()
        updateCompositorConfig()
        pushAudioMixerSettings()
        recorder.stop()
        appendLog("Finalizing recording…")
    }

    public func chooseRecordingFolder() {
        let panel = NSOpenPanel()
        panel.title = "Choose Default Recordings Folder"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: recordingDirectoryPath, isDirectory: true)
        panel.prompt = "Choose Folder"
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let url = panel.url {
            recordingDirectoryPath = url.path
        }
    }

    public func openRecordingsFolder() {
        let url = URL(fileURLWithPath: recordingDirectoryPath, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        NSWorkspace.shared.open(url)
    }

    public func revealLastRecordingInFinder() {
        guard let url = lastRecordingURL else { return }
        guard FileManager.default.fileExists(atPath: url.path) else {
            lastRecordingURL = nil
            statusBanner = "The last recording could not be found at \(url.lastPathComponent). It may have been moved or deleted."
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    public func chooseCustomFFmpegPath() {
        let panel = NSOpenPanel()
        panel.title = "Select FFmpeg Executable"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Select FFmpeg"
        let current = customFFmpegPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if !current.isEmpty {
            panel.directoryURL = URL(fileURLWithPath: current).deletingLastPathComponent()
        } else if let detected = detectedFFmpegPath {
            panel.directoryURL = URL(fileURLWithPath: detected).deletingLastPathComponent()
        }
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let url = panel.url {
            customFFmpegPath = url.path
        }
    }

    public func clearCustomFFmpegPath() {
        customFFmpegPath = ""
    }

    public func resetMicProcessing() {
        micNoiseGateThreshold = 0.0
        micDelayMs = 0
        audioDuckingAmount = 0.0
    }

    // MARK: - Scene Presets

    public func applyScene(_ scene: ScenePreset) {
        activeSceneID = scene.id
        sourceMode = scene.sourceMode
        if scene.sourceMode.usesScreen && screenTargetMode != scene.screenTargetMode {
            screenTargetMode = scene.screenTargetMode
        }
        pipPosition = scene.pipPosition
        pipSize = scene.pipSize
        pipShape = scene.pipShape
        mirrorCamera = scene.mirrorCamera
        systemAudioMuted = scene.systemAudioMuted
        micAudioMuted = scene.micAudioMuted
        appendLog("Switched to scene “\(scene.name)”.")
    }

    public func applyScene(at index: Int) {
        guard scenes.indices.contains(index) else { return }
        applyScene(scenes[index])
    }

    public func saveCurrentLayoutToScene(_ sceneID: String) {
        guard let idx = scenes.firstIndex(where: { $0.id == sceneID }) else { return }
        scenes[idx].sourceMode = sourceMode
        scenes[idx].screenTargetMode = screenTargetMode
        scenes[idx].pipPosition = pipPosition
        scenes[idx].pipSize = pipSize
        scenes[idx].pipShape = pipShape
        scenes[idx].mirrorCamera = mirrorCamera
        scenes[idx].systemAudioMuted = systemAudioMuted
        scenes[idx].micAudioMuted = micAudioMuted
        activeSceneID = sceneID
        savePreferences()
        statusBanner = "Saved current layout to “\(scenes[idx].name)”."
    }

    func cachedAppIcon(for processID: pid_t) -> NSImage? {
        if let cached = appIconCache[processID] {
            return cached
        }
        if let icon = NSRunningApplication(processIdentifier: processID)?.icon {
            if appIconCache.count > 64 {
                appIconCache.removeAll(keepingCapacity: true)
            }
            appIconCache[processID] = icon
            return icon
        }
        return nil
    }

    private func updateSleepAssertion() {
        if streamState.isActive || recordingState.isActive {
            sleepPreventer.beginPreventingSleep()
        } else {
            sleepPreventer.endPreventingSleep()
        }
    }

    public func clearLogs() {
        logs.removeAll()
    }

    public func copyLogsToClipboard() {
        guard !logs.isEmpty else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(logs.joined(separator: "\n"), forType: .string)
        statusBanner = "Copied \(logs.count) log lines to clipboard."
    }

    public func refreshFFmpegDetection() {
        detectedFFmpegPath = RTMPStreamer.detectFFmpegPath(customPath: customFFmpegPath)
    }

    // MARK: - Private Wiring

    private func wireCallbacks() {
        compositor.onFrameAvailabilityChanged = { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.captured.hasScreenFrame = self.compositor.hasScreenFrame
                self.captured.hasCameraFrame = self.captureManager.hasCameraFrame(for: self.captured.cameraID)
            }
        }
        captureManager.onScreenVideoFrame = { [weak compositor] pixelBuffer, contentRect in
            compositor?.updateScreenFrame(pixelBuffer, contentRect: contentRect)
        }
        captureManager.onCameraVideoFrame = { [weak compositor] pixelBuffer in
            compositor?.updateCameraFrame(pixelBuffer)
        }
        captureManager.onScreenAudioBuffer = { [weak audioMixer] sampleBuffer in
            audioMixer?.appendSystemAudio(sampleBuffer)
        }
        captureManager.onMicAudioBuffer = { [weak audioMixer] sampleBuffer in
            audioMixer?.appendMicAudio(sampleBuffer)
        }
        captureManager.onMicAudioEnded = { [weak audioMixer] in audioMixer?.clearMicInput() }
        captureManager.onScreenAudioEnded = { [weak audioMixer] in audioMixer?.clearSystemInput() }
        captureManager.onCaptureError = { [weak self] message in
            Task { @MainActor in
                self?.appendLog(message)
                self?.statusBanner = message
            }
        }

        let preview = PendingDisplayUpdate<CGImage>()
        compositor.onPreviewFrame = { [weak self] cgImage in
            guard preview.offer(cgImage) else { return }
            Task { @MainActor in
                self?.previewDisplay.value = preview.take()
            }
        }
        compositor.onEncodedVideoFrame = { [weak streamer, weak recorder] frameBuffer in
            frameBuffer.retain()
            streamer?.writeVideoFrame(frameBuffer)
            recorder?.writeVideoFrame(frameBuffer)
        }

        audioMixer.onMixedPCMFrame = { [weak streamer, weak recorder] pcmData in
            streamer?.writeAudioFrame(pcmData)
            recorder?.writeAudioFrame(pcmData)
        }
        let meters = PendingDisplayUpdate<AudioLevels>()
        audioMixer.onLevelsUpdated = { [weak self] levels in
            guard meters.offer(levels) else { return }
            Task { @MainActor in
                if let latest = meters.take(), let self, self.meterDisplay.value != latest {
                    self.meterDisplay.value = latest
                }
            }
        }

        streamer.onTelemetry = { [weak self] stats in
            let timestamp = ProcessInfo.processInfo.systemUptime
            Task { @MainActor in
                guard let self, self.streamState == .starting || self.streamState.isLive else { return }
                if case .live(let start) = self.streamState, Date().timeIntervalSince(start) >= 30 { self.reconnectAttempt = 0 }
                self.updateEncoderProgress(stats, at: timestamp)
                if self.streamState == .starting && stats.framesSent > 0 {
                    let startTime = Date()
                    self.streamState = .live(startedAt: startTime)
                    self.startUptimeTimer(from: startTime)
                    self.appendLog("Encoder is sending frames. Confirm the public broadcast in the platform dashboard.")
                }
            }
        }
        streamer.onDestinationFailure = { [weak self] platform in
            Task { @MainActor in
                guard let self, self.streamState == .starting || self.streamState.isLive else { return }
                self.failedDestinations.insert(platform)
                self.statusBanner = "\(platform.displayName) disconnected. Check its server and key before restarting the stream."
            }
        }
        streamer.onLogLine = { [weak self] line in
            Task { @MainActor in
                self?.appendLog(line)
            }
        }
        streamer.onTerminated = { [weak self] code, errorMessage in
            Task { @MainActor in
                guard let self else { return }
                self.uptimeTimer?.invalidate()
                self.uptimeTimer = nil

                if let errorMessage, !self.userRequestedStreamStop, self.autoReconnectEnabled {
                    self.scheduleReconnect(lastError: errorMessage)
                    return
                }

                if let errorMessage {
                    self.streamState = .error(errorMessage)
                    self.appendLog(errorMessage)
                } else {
                    self.streamState = .idle
                    self.appendLog("Stream stopped cleanly (exit \(code)).")
                }
                self.updateSleepAssertion()
                self.updateCompositorConfig()
                self.pushAudioMixerSettings()
            }
        }

        recorder.onLogLine = { [weak self] line in
            Task { @MainActor in
                self?.appendLog(line)
            }
        }
        recorder.onFinished = { [weak self] savedURL, code, errorMessage in
            Task { @MainActor in
                guard let self else { return }
                self.recordingTimer?.invalidate()
                self.recordingTimer = nil
                self.recordingFileSizeText = ""
                if let savedURL { self.lastRecordingURL = savedURL }

                if let errorMessage {
                    self.recordingState = .error(errorMessage)
                    self.appendLog(errorMessage)
                } else {
                    self.recordingState = .idle
                    if let savedURL {
                        self.appendLog("Recording saved: \(savedURL.path)")
                    } else {
                        self.appendLog("Recording stopped (exit \(code)).")
                    }
                }
                self.updateSleepAssertion()
                self.updateCompositorConfig()
                self.pushAudioMixerSettings()
            }
        }
    }

    private func updateCompositorConfig() {
        var cfg = CompositorConfig()
        cfg.mode = sourceMode
        cfg.pipPosition = pipPosition
        cfg.pipSize = pipSize
        cfg.pipShape = pipShape
        cfg.mirrorCamera = mirrorCamera
        cfg.width = qualityPreset.width
        cfg.height = qualityPreset.height
        cfg.fps = qualityPreset.fps
        cfg.isStreaming = isPipelineProducingFrames
        cfg.isPreviewPaused = isPreviewWindowHidden
        compositor.updateConfig(cfg)
    }

    private func pushAudioMixerSettings() {
        var s = AudioMixerSettings()
        s.systemAudioEnabled = systemAudioEnabled && sourceMode.usesScreen
        s.systemAudioMuted = systemAudioMuted
        s.systemAudioVolume = systemAudioVolume
        s.micAudioEnabled = micAudioEnabled
        s.micAudioMuted = micAudioMuted
        s.micAudioVolume = micAudioVolume
        s.micNoiseGateThreshold = micNoiseGateThreshold
        s.micDelayMs = micDelayMs
        s.audioDuckingAmount = audioDuckingAmount
        s.micMonitoringEnabled = micMonitoringEnabled
        s.masterMuted = masterMuted
        s.masterVolume = masterVolume
        s.isStreaming = isPipelineProducingFrames
        audioMixer.updateSettings(s)
    }

    private func startUptimeTimer(from startDate: Date) {
        uptimeTimer?.invalidate()
        uptimeTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                let elapsed = max(0, Int(Date().timeIntervalSince(startDate)))
                self.elapsedTimeText = Self.formatDuration(elapsed)
            }
        }
    }

    private func startRecordingTimer() {
        recordingTimer?.invalidate()
        recordingTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                let segment = self.recordingSegmentStartDate.map { max(0, Date().timeIntervalSince($0)) } ?? 0
                let total = Int(self.recordingAccumulatedSeconds + segment)
                self.recordingElapsedText = Self.formatDuration(total)

                // A removable or network recording volume can stall a metadata read.
                // Leave the UI responsive and allow at most one outstanding query.
                guard !self.readingRecordingFileSize, let url = self.recorder.inProgressURL else { return }
                self.readingRecordingFileSize = true
                let size = await Task.detached(priority: .utility) {
                    try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize
                }.value
                self.readingRecordingFileSize = false
                if let size, self.recorder.inProgressURL == url,
                   self.recordingState.isRecording || self.recordingState.isPaused {
                    self.recordingFileSizeText = LocalRecorder.formatByteCount(Int64(size))
                }
            }
        }
    }

    private static func formatDuration(_ seconds: Int) -> String {
        let hrs = seconds / 3600
        let mins = (seconds % 3600) / 60
        let secs = seconds % 60
        return String(format: "%02d:%02d:%02d", hrs, mins, secs)
    }

    private func appendLog(_ message: String) {
        let timestamp = Self.timeFormatter.string(from: Date())
        logs.append("[\(timestamp)] \(message)")
        if logs.count > 250 {
            logs.removeFirst(logs.count - 250)
        }
    }

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    // MARK: - Persistence

    private func mixerPreference(_ key: String, maximum: Double, fallback: Double) -> Double {
        let stored = defaults.object(forKey: key)
        let value = (stored as? NSNumber)?.doubleValue ?? (stored as? String).flatMap(Double.init)
        guard let value, value.isFinite else { return fallback }
        return min(maximum, max(0, value))
    }

    private func loadPreferences() {
        if let raw = defaults.string(forKey: "sourceMode"), let mode = StreamSourceMode(rawValue: raw) {
            sourceMode = mode
        }
        if let raw = defaults.string(forKey: "screenTargetMode"), let target = ScreenCaptureTargetMode(rawValue: raw) {
            screenTargetMode = target
        }
        if let raw = defaults.string(forKey: "pipPosition"), let pos = PiPPosition(rawValue: raw) {
            pipPosition = pos
        }
        if let raw = defaults.string(forKey: "pipSize"), let sz = PiPSize(rawValue: raw) {
            pipSize = sz
        }
        if let raw = defaults.string(forKey: "pipShape"), let shape = PiPShape(rawValue: raw) {
            pipShape = shape
        }
        if defaults.object(forKey: "mirrorCamera") != nil {
            mirrorCamera = defaults.bool(forKey: "mirrorCamera")
        }
        if defaults.object(forKey: "excludeSelfFromCapture") != nil {
            excludeSelfFromCapture = defaults.bool(forKey: "excludeSelfFromCapture")
        }
        if defaults.object(forKey: "systemAudioEnabled") != nil {
            systemAudioEnabled = defaults.bool(forKey: "systemAudioEnabled")
        }
        systemAudioMuted = defaults.bool(forKey: "systemAudioMuted")
        micAudioMuted = defaults.bool(forKey: "micAudioMuted")
        masterMuted = defaults.bool(forKey: "masterMuted")
        systemAudioVolume = Float(mixerPreference("systemAudioVolume", maximum: 1.5, fallback: 1))
        if defaults.object(forKey: "micAudioEnabled") != nil {
            micAudioEnabled = defaults.bool(forKey: "micAudioEnabled")
        }
        micAudioVolume = Float(mixerPreference("micAudioVolume", maximum: 2, fallback: 1))
        micNoiseGateThreshold = Float(mixerPreference("micNoiseGateThreshold", maximum: 0.15, fallback: 0))
        micDelayMs = Int(mixerPreference("micDelayMs", maximum: 300, fallback: 0))
        audioDuckingAmount = Float(mixerPreference("audioDuckingAmount", maximum: 0.70, fallback: 0))
        masterVolume = Float(mixerPreference("masterVolume", maximum: 1.5, fallback: 1))
        if let sceneData = defaults.data(forKey: "scenePresets"),
           let decoded = try? JSONDecoder().decode([ScenePreset].self, from: sceneData),
           !decoded.isEmpty {
            scenes = decoded
        }
        if let raw = defaults.string(forKey: "qualityPreset"), let preset = VideoQualityPreset(rawValue: raw) {
            qualityPreset = preset
        }
        if let raw = defaults.string(forKey: "encoderPreference"), let enc = VideoEncoderPreference(rawValue: raw) {
            encoderPreference = enc
        }
        if defaults.object(forKey: "autoReconnectEnabled") != nil {
            autoReconnectEnabled = defaults.bool(forKey: "autoReconnectEnabled")
        }
        customFFmpegPath = defaults.string(forKey: "customFFmpegPath") ?? ""
        highQualityRecording = defaults.bool(forKey: "highQualityRecording")
        if let raw = defaults.string(forKey: "recordingFormat"), let fmt = RecordingFormat(rawValue: raw) {
            recordingFormat = fmt
        }
        if let savedDir = defaults.string(forKey: "recordingDirectoryPath"), !savedDir.isEmpty {
            recordingDirectoryPath = savedDir
        }
        if defaults.object(forKey: "askRecordingLocationOnRecord") != nil {
            askRecordingLocationOnRecord = defaults.bool(forKey: "askRecordingLocationOnRecord")
        }
        if defaults.object(forKey: "recordingCountdownEnabled") != nil {
            recordingCountdownEnabled = defaults.bool(forKey: "recordingCountdownEnabled")
        }

        destinations = StreamingPlatform.allCases.map { platform in
            let enabled = defaults.bool(forKey: "dest_enabled_\(platform.rawValue)")
            let url: String
            let preference = "dest_url_\(platform.rawValue)"
            if defaults.object(forKey: preference) is NSNumber {
                url = keychain.loadIngestURL(for: platform)
                if url.isEmpty {
                    statusBanner = "Could not read the \(platform.displayName) server address. Unlock Keychain and reopen StreamShadows, or enter the address in Destinations."
                }
            } else {
                url = defaults.string(forKey: preference) ?? platform.defaultIngestURL
                if !url.isEmpty && url != platform.defaultIngestURL { pendingURLWrites.insert(platform) }
            }
            let key = keychain.loadStreamKey(for: platform)
            return StreamDestinationConfig(
                platform: platform,
                isEnabled: enabled,
                ingestURL: url,
                streamKey: key
            )
        }
        for platform in Array(pendingURLWrites) { savePendingURL(for: platform) }
    }

    private func savePreferences() {
        guard !restoringPreferences else { return }
        defaults.set(sourceMode.rawValue, forKey: "sourceMode")
        defaults.set(screenTargetMode.rawValue, forKey: "screenTargetMode")
        defaults.set(pipPosition.rawValue, forKey: "pipPosition")
        defaults.set(pipSize.rawValue, forKey: "pipSize")
        defaults.set(pipShape.rawValue, forKey: "pipShape")
        defaults.set(mirrorCamera, forKey: "mirrorCamera")
        defaults.set(excludeSelfFromCapture, forKey: "excludeSelfFromCapture")
        defaults.set(systemAudioMuted, forKey: "systemAudioMuted")
        defaults.set(micAudioMuted, forKey: "micAudioMuted")
        defaults.set(masterMuted, forKey: "masterMuted")
        defaults.set(systemAudioEnabled, forKey: "systemAudioEnabled")
        defaults.set(systemAudioVolume, forKey: "systemAudioVolume")
        defaults.set(micAudioEnabled, forKey: "micAudioEnabled")
        defaults.set(micAudioVolume, forKey: "micAudioVolume")
        defaults.set(micNoiseGateThreshold, forKey: "micNoiseGateThreshold")
        defaults.set(micDelayMs, forKey: "micDelayMs")
        defaults.set(audioDuckingAmount, forKey: "audioDuckingAmount")
        defaults.set(masterVolume, forKey: "masterVolume")
        if let sceneData = try? JSONEncoder().encode(scenes) {
            defaults.set(sceneData, forKey: "scenePresets")
        }
        defaults.set(qualityPreset.rawValue, forKey: "qualityPreset")
        defaults.set(encoderPreference.rawValue, forKey: "encoderPreference")
        defaults.set(autoReconnectEnabled, forKey: "autoReconnectEnabled")
        defaults.set(customFFmpegPath, forKey: "customFFmpegPath")
        defaults.set(highQualityRecording, forKey: "highQualityRecording")
        defaults.set(recordingFormat.rawValue, forKey: "recordingFormat")
        defaults.set(recordingDirectoryPath, forKey: "recordingDirectoryPath")
        defaults.set(askRecordingLocationOnRecord, forKey: "askRecordingLocationOnRecord")
        defaults.set(recordingCountdownEnabled, forKey: "recordingCountdownEnabled")

        for dest in destinations {
            defaults.set(dest.isEnabled, forKey: "dest_enabled_\(dest.platform.rawValue)")
        }
    }
}


/// A configured session may not yet have delivered its first usable frame.
struct CaptureReadiness {
    var displayID: CGDirectDisplayID?
    var window: WindowOption?
    var cameraID: String?
    var hasScreenFrame = false
    var hasCameraFrame = false
}

/// Limit preview and meter redraws to the views that display those values.
@MainActor
final class DisplayValue<Value>: ObservableObject {
    @Published var value: Value
    init(_ value: Value) { self.value = value }
}

/// Coalesce a realtime producer's display updates while the main actor is busy.
/// The first offer schedules delivery. Subsequent offers replace the pending value.
final class PendingDisplayUpdate<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: Value?

    func offer(_ value: Value) -> Bool {
        lock.withLock {
            let needsDelivery = pending == nil
            pending = value
            return needsDelivery
        }
    }

    func take() -> Value? {
        lock.withLock {
            defer { pending = nil }
            return pending
        }
    }
}
