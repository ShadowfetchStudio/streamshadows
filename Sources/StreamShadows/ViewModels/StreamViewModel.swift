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
            storePreference(sourceMode.rawValue, forKey: "sourceMode")
            updateCompositorConfig()
            pushAudioMixerSettings()
            Task { await reconfigureCaptureSources() }
        }
    }

    @Published public var screenTargetMode: ScreenCaptureTargetMode = .display {
        didSet {
            storePreference(screenTargetMode.rawValue, forKey: "screenTargetMode")
            Task {
                if screenTargetMode == .window && hasScreenPermission && isBootstrapped {
                    await refreshScreenSources()
                } else {
                    await reconfigureScreenCapture()
                }
            }
        }
    }

    @Published public var pipPosition: PiPPosition = .bottomRight { didSet { storePreference(pipPosition.rawValue, forKey: "pipPosition"); updateCompositorConfig() } }
    @Published public var pipSize: PiPSize = .medium { didSet { storePreference(pipSize.rawValue, forKey: "pipSize"); updateCompositorConfig() } }
    @Published public var pipShape: PiPShape = .rounded { didSet { storePreference(pipShape.rawValue, forKey: "pipShape"); updateCompositorConfig() } }
    @Published public var mirrorCamera: Bool = true { didSet { storePreference(mirrorCamera, forKey: "mirrorCamera"); updateCompositorConfig() } }
    @Published public var excludeSelfFromCapture: Bool = true { didSet { storePreference(excludeSelfFromCapture, forKey: "excludeSelfFromCapture"); Task { await reconfigureScreenCapture() } } }

    // MARK: - Audio Mixer
    @Published public var systemAudioEnabled: Bool = true { didSet { storePreference(systemAudioEnabled, forKey: "systemAudioEnabled"); pushAudioMixerSettings() } }
    @Published public var systemAudioMuted: Bool = false { didSet { pushAudioMixerSettings() } }
    @Published public var systemAudioVolume: Float = 1.0 { didSet { storePreference(systemAudioVolume, forKey: "systemAudioVolume"); pushAudioMixerSettings() } }
    @Published public var micAudioEnabled: Bool = true { didSet { storePreference(micAudioEnabled, forKey: "micAudioEnabled"); pushAudioMixerSettings(); reconfigureMicCapture() } }
    @Published public var micAudioMuted: Bool = false { didSet { pushAudioMixerSettings() } }
    @Published public var micAudioVolume: Float = 1.0 { didSet { storePreference(micAudioVolume, forKey: "micAudioVolume"); pushAudioMixerSettings() } }
    @Published public var micNoiseGateThreshold: Float = 0.0 { didSet { storePreference(micNoiseGateThreshold, forKey: "micNoiseGateThreshold"); pushAudioMixerSettings() } }
    @Published public var micDelayMs: Int = 0 { didSet { storePreference(micDelayMs, forKey: "micDelayMs"); pushAudioMixerSettings() } }
    @Published public var audioDuckingAmount: Float = 0.0 { didSet { storePreference(audioDuckingAmount, forKey: "audioDuckingAmount"); pushAudioMixerSettings() } }
    @Published var mixMonitoringEnabled = false { didSet { pushAudioMixerSettings() } }
    @Published var separateAudio = false { didSet { storePreference(separateAudio, forKey: "separateAudio") } }
    @Published public var micMonitoringEnabled: Bool = false { didSet { pushAudioMixerSettings() } }

    // MARK: - Scene Presets
    @Published var profiles: [StudioProfile] = [] {
        didSet { if let data = try? JSONEncoder().encode(profiles) { storePreference(data, forKey: "profiles") } }
    }
    @Published var shortcutConflicts: [String] = []
    @Published var shortcutsEnabled = false {
        didSet {
            storePreference(shortcutsEnabled, forKey: "shortcutsEnabled")
            if isBootstrapped { shortcutConflicts = GlobalShortcuts.shared.configure(self, enabled: shortcutsEnabled) }
        }
    }
    let layerRenderer = LayerRenderer()
    @Published var layers: [StudioLayer] = [] { didSet { layerRenderer.update(layers) } }
    @Published var fillScreen = false { didSet { storePreference(fillScreen, forKey: "fillScreen"); updateCompositorConfig() } }
    @Published var performanceMode = false { didSet { storePreference(performanceMode, forKey: "performanceMode"); updateCompositorConfig() } }
    @Published public var scenes: [ScenePreset] = ScenePreset.defaults
    @Published public var activeSceneID: String?
    @Published public var masterMuted: Bool = false { didSet { pushAudioMixerSettings() } }
    @Published public var masterVolume: Float = 1.0 { didSet { storePreference(masterVolume, forKey: "masterVolume"); pushAudioMixerSettings() } }
    let meterDisplay = DisplayValue(AudioLevels())

    // MARK: - Destinations & Output
    @Published public var destinations: [StreamDestinationConfig] = []
    /// Destinations shown in the inspector, in the user's order. Hidden services keep no key.
    @Published public private(set) var visiblePlatforms: [StreamingPlatform] = StreamingPlatform.defaultVisible
    @Published public var qualityPreset: VideoQualityPreset = .p1080_30 { didSet { storePreference(qualityPreset.rawValue, forKey: "qualityPreset"); updateCompositorConfig(); Task { await reconfigureScreenCapture() } } }
    @Published var studioAppearance: StudioAppearance = .system { didSet { storePreference(studioAppearance.rawValue, forKey: "studioAppearance") } }
    @Published public var encoderPreference: VideoEncoderPreference = .hardwareVideoToolbox { didSet { storePreference(encoderPreference.rawValue, forKey: "encoderPreference") } }
    @Published public var latencyMode: StreamLatencyMode = .ultraLow { didSet { storePreference(latencyMode.rawValue, forKey: "streamLatencyMode") } }
    @Published public var isFocusPreview: Bool = false
    @Published public var autoReconnectEnabled: Bool = true { didSet { storePreference(autoReconnectEnabled, forKey: "autoReconnectEnabled") } }
    @Published public var customFFmpegPath: String = "" { didSet { storePreference(customFFmpegPath, forKey: "customFFmpegPath"); refreshFFmpegDetection() } }
    @Published public var detectedFFmpegPath: String?

    // MARK: - Recording Settings & State
    @Published public var recordingFormat: RecordingFormat = .mp4 { didSet { storePreference(recordingFormat.rawValue, forKey: "recordingFormat") } }
    @Published public var highQualityRecording = false { didSet { storePreference(highQualityRecording, forKey: "highQualityRecording") } }
    @Published public var recordingDirectoryPath: String = LocalRecorder.defaultRecordingsDirectory().path { didSet { storePreference(recordingDirectoryPath, forKey: "recordingDirectoryPath") } }
    /// When enabled (default), clicking Record prompts with a native Save dialog to pick exact location & filename.
    @Published public var askRecordingLocationOnRecord: Bool = true { didSet { storePreference(askRecordingLocationOnRecord, forKey: "askRecordingLocationOnRecord") } }
    @Published public var recordingCountdownEnabled: Bool = false { didSet { storePreference(recordingCountdownEnabled, forKey: "recordingCountdownEnabled") } }
    @Published public var recordingState: RecordingState = .idle
    @Published public var recordingElapsedText: String = "00:00:00"
    @Published public var recordingFileSizeText: String = ""
    @Published public var lastRecordingURL: URL?
    @Published var studioTool: StudioTool?
    @Published var lowStorageGB = 5 { didSet { storePreference(lowStorageGB, forKey: "lowStorageGB") } }
    @Published var recordingCapacity = ""
    @Published var schedule: RecordingSchedule?
    @Published var recovering = false
    @Published var shuttingDown = false
    var scheduleTask: Task<Void, Never>?
    var recoveryTask: Task<Void, Never>?
    private var warnedAboutSpace = false

    // MARK: - Live State
    @Published public var streamState: StreamState = .idle
    @Published public var isPreviewManuallyPaused = false {
        didSet { updateCompositorConfig() }
    }
    let previewDisplay = DisplayValue<CGImage?>(nil)
    @Published private(set) var routes: [StreamingPlatform: RouteState] = [:]
    var isWaitingForRoutes: Bool {
        !routes.isEmpty && !routes.values.contains(.sending)
    }

    func routeChanged(_ platform: StreamingPlatform, state: RouteState) {
        guard streamState == .starting || streamState.isLive else { return }
        routes[platform] = state
        if state == .disconnected {
            failedDestinations.insert(platform)
            statusBanner = "\(platform.displayName) disconnected. Retry it in Destinations."
        } else {
            failedDestinations.remove(platform)
            if statusBanner == "\(platform.displayName) disconnected. Retry it in Destinations." { statusBanner = nil }
        }
        appendLog("\(platform.displayName) · \(state.title)")
    }

    func setRoute(_ platform: StreamingPlatform, enabled: Bool) {
        guard streamState.isLive || streamState == .starting, routes[platform] != nil else { return }
        streamer.setDestination(platform, enabled: enabled)
    }

    @Published public private(set) var failedDestinations: Set<StreamingPlatform> = []
    @Published public var telemetry = StreamTelemetry()
    // Updated alongside telemetry, which already publishes one UI refresh.
    private(set) var uplinkHistory = UplinkHistory()
    @Published public var bitrateHistory: [Double] = []
    @Published public var elapsedTimeText: String = "00:00:00"

    public var streamHealth: StreamHealthLevel {
        telemetry.healthLevel(
            targetBitrateKbps: publishingProfile.videoKbps,
            hasFailedDestination: !failedDestinations.isEmpty || (streamState.isActive && isWaitingForRoutes)
        )
    }
    @Published public var logs: [String] = []
    @Published public var statusBanner: String?
    private var screenCaptureNotice: String?

    // MARK: - Services
    private let captureManager = CaptureManager()
    private let compositor = FrameCompositor()
    var renderTimings: RenderTimings { compositor.renderTimings }
    private let audioMixer = AudioMixer()
    private let streamer = RTMPStreamer()
    let recorder = LocalRecorder()
    let replayEncoder = RTMPStreamer()
    var replayBuffer: ReplayBuffer?
    var replaySaveTask: Task<Void, Never>?
    @Published var replayActive = false
    @Published var replayStopping = false
    @Published var replaySaving = false
    @Published var replaySeconds = 60 { didSet { storePreference(replaySeconds, forKey: "replaySeconds") } }
    private let keychain: any StreamKeyStorage
    private let sleepPreventer = SleepPreventer()
    let defaults: UserDefaults
    let updater: ReleaseUpdater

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
    private var pendingKeyWrites: Set<StreamingPlatform> = []
    private var isBootstrapped = false
    private var isPreviewWindowHidden = false
    private static let protectedServerMarker = "keychain:ingest"
    private let serverKeychain: any StreamKeyStorage
    private var pendingServers: Set<StreamingPlatform> = []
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

    init(defaults: UserDefaults, keychain: any StreamKeyStorage,
         serverKeychain: any StreamKeyStorage = KeychainStore(service: "com.shadowfetch.streamshadows.ingest")) {
        self.serverKeychain = serverKeychain
        self.defaults = defaults
        updater = ReleaseUpdater(defaults: defaults)
        self.keychain = keychain
        loadPreferences()
        restoringPreferences = false
        refreshFFmpegDetection()
        wireCallbacks()
        layerRenderer.output = { [weak compositor] in compositor?.setLayers($0) }
        layerRenderer.onError = { [weak self] in self?.statusBanner = $0 }
        if sourceMode == .slate { micAudioMuted = true; systemAudioMuted = true }
    }

    // MARK: - Computed Helpers

    public var readyDestinations: [StreamDestinationConfig] {
        destinations.filter { $0.isReadyToStream }
    }

    /// The stream every enabled destination will receive with the current preset.
    public var publishingProfile: PublishingProfile {
        PublishingProfile(preset: qualityPreset, platforms: destinations.filter(\.isEnabled).map(\.platform),
                          latencyMode: latencyMode)
    }

    public var visibleDestinations: [StreamDestinationConfig] {
        visiblePlatforms.compactMap { platform in destinations.first { $0.platform == platform } }
    }

    public var addablePlatforms: [StreamingPlatform] {
        StreamingPlatform.allCases.filter { !visiblePlatforms.contains($0) }
    }

    public var captureSetupIssue: String? {
        if sourceMode == .slate { return nil }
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
        if let issue = captureSetupIssue ?? StreamDestinationConfig.setupIssue(in: destinations) { return issue }
        do {
            for destination in readyDestinations { _ = try PublishingEndpoint(destination) }
        } catch { return error.localizedDescription }
        return nil
    }

    public var canStartStream: Bool {
        !streamState.isActive && streamSetupIssue == nil
    }

    public var canStartRecording: Bool {
        !recordingState.isActive && detectedFFmpegPath != nil && captureSetupIssue == nil
    }

    public var isEncodingActive: Bool {
        streamState.isActive || recordingState.isActive || replayActive || replayStopping || replaySaving
    }

    private var isPipelineProducingFrames: Bool {
        streamState == .starting || streamState.isLive || recordingState.isRecording || replayActive
    }

    // MARK: - Lifecycle

    public func bootstrap() async {
        guard !isBootstrapped else { return }
        isBootstrapped = true
        if shortcutsEnabled { shortcutConflicts = GlobalShortcuts.shared.configure(self, enabled: true) }

        updateDiscoveredDisplays(CaptureManager.listConnectedDisplays())
        Task { await findInterruptedRecordings() }
        Task { await updater.check(onLaunch: true) }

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

    public var activeSourceSummary: String {
        if sourceMode == .slate { return scenes.first(where: { $0.id == activeSceneID })?.name ?? "Slate" }
        if sourceMode == .cameraOnly {
            return cameras.first(where: { $0.id == selectedCameraID })?.name ?? "Camera"
        }
        if screenTargetMode == .window {
            return selectedWindow?.pickerLabel ?? "Window"
        }
        return displays.first(where: { $0.id == selectedDisplayID })?.name ?? "Display"
    }

    public func togglePreviewPaused() {
        isPreviewManuallyPaused.toggle()
    }

    func setPreviewWindowVisible(_ visible: Bool) {
        let hidden = !visible
        guard isPreviewWindowHidden != hidden else { return }
        isPreviewWindowHidden = hidden
        updateCompositorConfig()
    }

    func shutdown() async {
        shuttingDown = true
        if shortcutsEnabled { _ = GlobalShortcuts.shared.configure(self, enabled: false) }
        layerRenderer.update([])
        cancelSchedule()
        userRequestedStreamStop = true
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
        recorder.stop()
        streamer.stop()
        compositor.stop()
        audioMixer.stop()
        let replay = replayEncoder
        let replayStopped = Task.detached { replay.stopAndWait(timeout: 4) }
        let stream = streamer
        let stopped = Task.detached { stream.stopAndWait(timeout: 4) }
        await recorder.finish()
        await stopped.value
        await replayStopped.value
        await replaySaveTask?.value
        await recoveryTask?.value
        await captureManager.stopAll()
        await updater.finishOnQuit()
        sleepPreventer.endPreventingSleep()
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
        hasCameraPermission = CaptureManager.cameraAuthorizationStatus() == .authorized
        hasMicPermission = CaptureManager.microphoneAuthorizationStatus() == .authorized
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
        previewDisplay.value = nil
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

    private var captureSize: (width: Int, height: Int) {
        let display = displays.first { $0.id == selectedDisplayID }
        let vertical = screenTargetMode == .display
            ? (display?.width ?? 1) < (display?.height ?? 1)
            : (selectedWindow?.width ?? 1) < (selectedWindow?.height ?? 1)
        return vertical == qualityPreset.portrait ? (qualityPreset.width, qualityPreset.height)
                                                   : (qualityPreset.height, qualityPreset.width)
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
                        width: captureSize.width,
                        height: captureSize.height,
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
                        width: captureSize.width,
                        height: captureSize.height,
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
            guard status == .authorized else { return }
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
        guard !streamState.isActive,
              let idx = destinations.firstIndex(where: { $0.platform == updated.platform }) else { return }
        let platform = updated.platform
        let previous = destinations[idx]
        guard previous != updated else { return }
        destinations[idx] = updated
        if previous.isEnabled != updated.isEnabled {
            defaults.set(updated.isEnabled, forKey: "dest_enabled_\(platform.rawValue)")
        }
        if previous.ingestURL != updated.ingestURL { pendingServers.insert(platform) }
        if previous.streamKey != updated.streamKey { pendingKeyWrites.insert(platform) }

        destinationSaveTasks[platform]?.cancel()
        destinationSaveTasks[platform] = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, let self else { return }
            self.savePendingKey(for: platform)
            self.savePendingServer(for: platform)
            self.destinationSaveTasks.removeValue(forKey: platform)
        }
    }

    /// Show a destination card. Adding never enables streaming on its own.
    public func addDestination(_ platform: StreamingPlatform) {
        guard !streamState.isActive, !visiblePlatforms.contains(platform) else { return }
        visiblePlatforms.append(platform)
        defaults.set(visiblePlatforms.map(\.rawValue), forKey: "visibleDestinations")
    }

    /// Hide a destination, turn it off and delete its stream key from Keychain.
    public func removeDestination(_ platform: StreamingPlatform) {
        guard !streamState.isActive, visiblePlatforms.contains(platform),
              let idx = destinations.firstIndex(where: { $0.platform == platform }) else { return }
        destinationSaveTasks[platform]?.cancel()
        destinationSaveTasks.removeValue(forKey: platform)
        // Keep the card available for retry if the Keychain is locked.
        destinations[idx].isEnabled = false
        defaults.set(false, forKey: "dest_enabled_\(platform.rawValue)")
        let status = keychain.saveStreamKey("", for: platform)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            statusBanner = "Could not remove the \(platform.displayName) stream key. Unlock Keychain and try again."
            return
        }
        pendingKeyWrites.remove(platform)
        destinations[idx].streamKey = ""
        if defaults.string(forKey: "dest_url_\(platform.rawValue)") == Self.protectedServerMarker {
            let status = serverKeychain.saveStreamKey("", for: platform)
            guard status == errSecSuccess || status == errSecItemNotFound else {
                statusBanner = "Could not remove the \(platform.displayName) server from Keychain. Unlock Keychain and try again."
                return
            }
        }
        pendingServers.remove(platform)
        destinations[idx] = StreamDestinationConfig(platform: platform)
        visiblePlatforms.removeAll { $0 == platform }
        failedDestinations.remove(platform)
        defaults.removeObject(forKey: "dest_url_\(platform.rawValue)")
        defaults.removeObject(forKey: "dest_enabled_\(platform.rawValue)")
        defaults.set(visiblePlatforms.map(\.rawValue), forKey: "visibleDestinations")
        appendLog("Removed \(platform.displayName) from Destinations.")
    }

    public func resetIngestURL(for platform: StreamingPlatform) {
        guard var destination = destinations.first(where: { $0.platform == platform }) else { return }
        destination.ingestURL = platform.defaultIngestURL
        updateDestination(destination)
    }

    private func savePendingServer(for platform: StreamingPlatform) {
        guard pendingServers.contains(platform),
              let destination = destinations.first(where: { $0.platform == platform }) else { return }
        let key = "dest_url_\(platform.rawValue)"
        let protect = destination.needsProtectedServerStorage
        if protect || defaults.string(forKey: key) == Self.protectedServerMarker {
            let status = serverKeychain.saveStreamKey(protect ? destination.ingestURL : "", for: platform)
            guard status == errSecSuccess || (!protect && status == errSecItemNotFound) else {
                statusBanner = "Could not update the \(platform.displayName) server in Keychain. Unlock Keychain and try again."
                return
            }
        }
        defaults.set(protect ? Self.protectedServerMarker : destination.ingestURL, forKey: key)
        pendingServers.remove(platform)
    }

    private func savePendingKey(for platform: StreamingPlatform) {
        guard pendingKeyWrites.contains(platform),
              let destination = destinations.first(where: { $0.platform == platform }) else { return }
        let status = keychain.saveStreamKey(destination.streamKey, for: platform)
        if status == errSecSuccess || (destination.streamKey.isEmpty && status == errSecItemNotFound) {
            pendingKeyWrites.remove(platform)
        } else {
            statusBanner = destination.streamKey.isEmpty
                ? "Could not remove the \(platform.displayName) stream key from Keychain."
                : "Could not save the \(platform.displayName) stream key to Keychain."
            appendLog("Keychain save warning for \(platform.displayName): OSStatus \(status)")
        }
    }

    func flushPendingDestinationSaves() {
        for task in destinationSaveTasks.values { task.cancel() }
        destinationSaveTasks.removeAll()
        for platform in Array(pendingKeyWrites) { savePendingKey(for: platform) }
        for platform in Array(pendingServers) { savePendingServer(for: platform) }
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
        guard !shuttingDown, !streamState.isActive else { return }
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
        uplinkHistory = UplinkHistory()
        reconnectTask?.cancel()
        reconnectTask = nil
        launchStreamerProcess()
    }

    func recordTelemetry(_ stats: StreamTelemetry, second: Int = Int(ProcessInfo.processInfo.systemUptime)) {
        uplinkHistory.record(stats, second: second)
        telemetry = stats
        if let kbps = stats.bitrateKbps {
            bitrateHistory.append(kbps)
            if bitrateHistory.count > 32 {
                bitrateHistory.removeFirst(bitrateHistory.count - 32)
            }
        }
    }

    private func launchStreamerProcess() {
        uplinkHistory.beginConnection()
        failedDestinations.removeAll()
        routes = readyDestinations.count > 1 ? Dictionary(uniqueKeysWithValues: readyDestinations.map { ($0.platform, .connecting) }) : [:]
        streamState = .starting
        telemetry = StreamTelemetry()
        bitrateHistory.removeAll()
        elapsedTimeText = "00:00:00"

        do {
            try streamer.start(
                destinations: destinations,
                preset: qualityPreset,
                encoder: encoderPreference,
                customFFmpegPath: customFFmpegPath,
                autoReconnect: autoReconnectEnabled,
                latencyMode: latencyMode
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
        guard streamState.isActive else { return }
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
        guard !shuttingDown, !recordingState.isActive else { return }

        guard detectedFFmpegPath != nil else {
            recordingState = .error(LocalRecorderError.ffmpegNotFound.localizedDescription)
            return
        }

        if let issue = captureSetupIssue {
            recordingState = .error(issue)
            return
        }

        let destination: RecordingDestination
        if askRecordingLocationOnRecord {
            guard let picked = promptForRecordingSaveLocation() else {
                // User cancelled Save dialog
                return
            }
            do {
                destination = try RecordingDestination.selected(picked, format: recordingFormat)
            } catch {
                recordingState = .error(error.localizedDescription)
                return
            }
            recordingDirectoryPath = picked.deletingLastPathComponent().path
        } else {
            let folderURL = URL(fileURLWithPath: recordingDirectoryPath, isDirectory: true)
            destination = .automatic(in: folderURL, format: recordingFormat)
        }

        if recordingCountdownEnabled {
            beginRecordingCountdown(to: destination)
        } else {
            beginRecordingImmediately(to: destination)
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

    private func beginRecordingCountdown(to destination: RecordingDestination) {
        countdownTask?.cancel()
        recordingState = .countdown(remaining: 3, fileURL: destination.url)
        countdownTask = Task { [weak self] in
            for remaining in stride(from: 3, through: 1, by: -1) {
                guard !Task.isCancelled, let self else { return }
                self.recordingState = .countdown(remaining: remaining, fileURL: destination.url)
                try? await Task.sleep(for: .seconds(1))
            }
            guard !Task.isCancelled, let self else { return }
            self.beginRecordingImmediately(to: destination)
        }
    }

    func beginRecordingImmediately(to destination: RecordingDestination) {
        if let issue = captureSetupIssue {
            recordingState = .error(issue)
            return
        }
        recordingElapsedText = "00:00:00"
        warnedAboutSpace = false
        recordingCapacity = ""
        recordingFileSizeText = "0 MB"
        recordingAccumulatedSeconds = 0

        do {
            let savedURL = try recorder.start(
                destination: destination,
                format: recordingFormat,
                preset: qualityPreset,
                encoder: encoderPreference,
                customFFmpegPath: customFFmpegPath,
                highQuality: highQualityRecording, separateAudio: separateAudio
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
        guard recordingState.isActive else { return }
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
        layers = scene.layers ?? []
        fillScreen = scene.fillScreen ?? false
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
        scenes[idx].layers = layers
        scenes[idx].fillScreen = fillScreen
        scenes[idx].sourceMode = sourceMode
        scenes[idx].screenTargetMode = screenTargetMode
        scenes[idx].pipPosition = pipPosition
        scenes[idx].pipSize = pipSize
        scenes[idx].pipShape = pipShape
        scenes[idx].mirrorCamera = mirrorCamera
        scenes[idx].systemAudioMuted = systemAudioMuted
        scenes[idx].micAudioMuted = micAudioMuted
        activeSceneID = sceneID
        persistScenes()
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

    func updateSleepAssertion() {
        if isEncodingActive || schedule != nil {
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
        compositor.onEncodedVideoFrame = { [weak streamer, weak recorder, weak replayEncoder] frameBuffer in
            if let replayEncoder {
                frameBuffer.retain()
                replayEncoder.writeVideoFrame(frameBuffer)
            }
            frameBuffer.retain()
            streamer?.writeVideoFrame(frameBuffer)
            recorder?.writeVideoFrame(frameBuffer)
        }

        audioMixer.onTimestampedPCMFrame = { [weak streamer, weak replayEncoder] pcmData, captureTimeNs in
            replayEncoder?.writeAudioFrame(pcmData, captureTimeNs: captureTimeNs)
            streamer?.writeAudioFrame(pcmData, captureTimeNs: captureTimeNs)
        }
        audioMixer.onRecordingFrame = { [weak recorder] data, time, stems in
            recorder?.writeAudioFrame(data, captureTimeNs: time, stems: stems)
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
            Task { @MainActor in
                guard let self, self.streamState == .starting || self.streamState.isLive else { return }
                if case .live(let start) = self.streamState, Date().timeIntervalSince(start) >= 30 { self.reconnectAttempt = 0 }
                self.recordTelemetry(stats)
                if self.streamState == .starting && stats.framesSent > 0 && !self.isWaitingForRoutes {
                    let startTime = Date()
                    self.streamState = .live(startedAt: startTime)
                    self.startUptimeTimer(from: startTime)
                    self.appendLog("Encoder is sending frames. Confirm the public broadcast in the platform dashboard.")
                }
            }
        }
        streamer.onRouteChange = { [weak self] platform, state in
            Task { @MainActor in self?.routeChanged(platform, state: state) }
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
                self.recordingCapacity = ""
                if self.schedule?.running == true { self.cancelSchedule() }

                if let errorMessage {
                    self.recordingState = .error(errorMessage)
                    self.appendLog(errorMessage)
                } else {
                    self.recordingState = .idle
                    if let savedURL {
                        self.lastRecordingURL = savedURL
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

    func updateCompositorConfig() {
        var cfg = CompositorConfig()
        cfg.mode = sourceMode
        cfg.performanceMode = performanceMode
        cfg.fillScreen = fillScreen
        cfg.pipPosition = pipPosition
        cfg.pipSize = pipSize
        cfg.pipShape = pipShape
        cfg.mirrorCamera = mirrorCamera
        cfg.width = qualityPreset.width
        cfg.height = qualityPreset.height
        cfg.fps = qualityPreset.fps
        cfg.isStreaming = isPipelineProducingFrames
        cfg.isPreviewPaused = isPreviewWindowHidden || isPreviewManuallyPaused
        compositor.updateConfig(cfg)
    }

    func pushAudioMixerSettings() {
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
        s.mixMonitoringEnabled = mixMonitoringEnabled
        s.separateAudio = separateAudio && recordingState.isRecording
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
                let (size, free) = await Task.detached(priority: .utility) {
                    (try? LocalRecorder.recordingFileSize(at: url),
                     LocalRecorder.availableDiskSpaceBytes(for: url.deletingLastPathComponent()))
                }.value
                self.readingRecordingFileSize = false
                guard self.recorder.inProgressURL == url,
                      self.recordingState.isRecording || self.recordingState.isPaused else { return }
                if let size { self.recordingFileSizeText = LocalRecorder.formatByteCount(size) }
                guard let free else { self.recordingCapacity = "Capacity unavailable"; return }
                let kbps = self.qualityPreset.recordingVideoBitrateKbps(highQuality: self.highQualityRecording) + 320
                let estimate = StorageEstimate(free: free, written: size ?? 0, elapsed: total,
                                               nominalKbps: kbps, warningGB: self.lowStorageGB)
                self.recordingCapacity = "\(LocalRecorder.formatByteCount(free)) free · ~\(Self.formatDuration(estimate.remainingSeconds)) left"
                if estimate.level == .stop {
                    self.stopRecording()
                    self.statusBanner = "Recording stopped to reserve space for saving the file. Check the recording volume."
                } else if estimate.level == .warning && !self.warnedAboutSpace {
                    self.warnedAboutSpace = true
                    self.statusBanner = "Low recording space. \(self.recordingCapacity)"
                } else if estimate.level == .normal {
                    self.warnedAboutSpace = false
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
        let secrets = destinations.flatMap { dest -> [String] in
            var list = dest.urlSecretsToRedact
            let key = dest.streamKey.trimmingCharacters(in: .whitespacesAndNewlines)
            if !key.isEmpty { list.append(key) }
            return list
        }
        let sanitized = RTMPStreamer.redactSecrets(in: message, secrets: Set(secrets).sorted { $0.count > $1.count })
        let timestamp = Self.timeFormatter.string(from: Date())
        logs.append("[\(timestamp)] \(sanitized)")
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

    private func loadRaw<T: RawRepresentable>(_ key: String, into target: inout T) where T.RawValue == String {
        if let raw = defaults.string(forKey: key), let value = T(rawValue: raw) { target = value }
    }

    private func loadBool(_ key: String, into target: inout Bool) {
        if defaults.object(forKey: key) != nil { target = defaults.bool(forKey: key) }
    }

    private func loadPreferences() {
        loadRaw("sourceMode", into: &sourceMode)
        loadRaw("screenTargetMode", into: &screenTargetMode)
        loadRaw("pipPosition", into: &pipPosition)
        loadRaw("pipSize", into: &pipSize)
        loadRaw("pipShape", into: &pipShape)
        loadBool("mirrorCamera", into: &mirrorCamera)
        loadBool("excludeSelfFromCapture", into: &excludeSelfFromCapture)
        loadBool("systemAudioEnabled", into: &systemAudioEnabled)
        systemAudioVolume = Float(mixerPreference("systemAudioVolume", maximum: 1.5, fallback: 1))
        loadBool("micAudioEnabled", into: &micAudioEnabled)
        micAudioVolume = Float(mixerPreference("micAudioVolume", maximum: 2, fallback: 1))
        micNoiseGateThreshold = Float(mixerPreference("micNoiseGateThreshold", maximum: 0.15, fallback: 0))
        micDelayMs = Int(mixerPreference("micDelayMs", maximum: 300, fallback: 0))
        audioDuckingAmount = Float(mixerPreference("audioDuckingAmount", maximum: 0.70, fallback: 0))
        masterVolume = Float(mixerPreference("masterVolume", maximum: 1.5, fallback: 1))
        if let sceneData = defaults.data(forKey: "scenePresets"),
           let decoded = try? JSONDecoder().decode([ScenePreset].self, from: sceneData), !decoded.isEmpty {
            scenes = decoded
        }
        loadRaw("qualityPreset", into: &qualityPreset)
        loadRaw("studioAppearance", into: &studioAppearance)
        loadRaw("encoderPreference", into: &encoderPreference)
        loadRaw("streamLatencyMode", into: &latencyMode)
        loadBool("autoReconnectEnabled", into: &autoReconnectEnabled)
        customFFmpegPath = defaults.string(forKey: "customFFmpegPath") ?? ""
        if let warning = defaults.object(forKey: "lowStorageGB") as? Int { lowStorageGB = min(100, max(1, warning)) }
        shortcutsEnabled = defaults.bool(forKey: "shortcutsEnabled")
        if let data = defaults.data(forKey: "profiles"),
           let decoded = try? JSONDecoder().decode([StudioProfile].self, from: data) { profiles = decoded }
        let replay = defaults.integer(forKey: "replaySeconds")
        if [30, 60, 90, 120].contains(replay) { replaySeconds = replay }
        performanceMode = defaults.bool(forKey: "performanceMode")
        fillScreen = defaults.bool(forKey: "fillScreen")
        separateAudio = defaults.bool(forKey: "separateAudio")
        highQualityRecording = defaults.bool(forKey: "highQualityRecording")
        loadRaw("recordingFormat", into: &recordingFormat)
        if let savedDir = defaults.string(forKey: "recordingDirectoryPath"), !savedDir.isEmpty {
            recordingDirectoryPath = savedDir
        }
        loadBool("askRecordingLocationOnRecord", into: &askRecordingLocationOnRecord)
        loadBool("recordingCountdownEnabled", into: &recordingCountdownEnabled)

        let keys = keychain.loadStreamKeys(for: StreamingPlatform.allCases)
        destinations = StreamingPlatform.allCases.map { platform in
            let storedURL = defaults.string(forKey: "dest_url_\(platform.rawValue)")
            let serverURL = storedURL == Self.protectedServerMarker ? serverKeychain.loadStreamKey(for: platform) : storedURL
            if storedURL == Self.protectedServerMarker, serverURL?.isEmpty != false {
                statusBanner = "Could not read the \(platform.displayName) server. Unlock Keychain and reopen StreamShadows."
            }
            return StreamDestinationConfig(
                platform: platform,
                isEnabled: defaults.bool(forKey: "dest_enabled_\(platform.rawValue)"),
                ingestURL: serverURL,
                streamKey: keys[platform] ?? ""
            )
        }
        for destination in destinations where destination.needsProtectedServerStorage {
            let platform = destination.platform
            if defaults.string(forKey: "dest_url_\(platform.rawValue)") != Self.protectedServerMarker {
                pendingServers.insert(platform)
                savePendingServer(for: platform)
            }
        }
        visiblePlatforms = Self.restoredVisiblePlatforms(
            stored: defaults.stringArray(forKey: "visibleDestinations"), destinations: destinations)
    }

    /// Saved order first, then anything that is enabled or holds a key, so configured destinations never disappear.
    static func restoredVisiblePlatforms(stored: [String]?, destinations: [StreamDestinationConfig]) -> [StreamingPlatform] {
        var visible = (stored?.compactMap(StreamingPlatform.init(rawValue:))) ?? StreamingPlatform.defaultVisible
        for dest in destinations where !visible.contains(dest.platform)
            && (dest.isEnabled || !dest.streamKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) {
            visible.append(dest.platform)
        }
        return visible.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }

    private func storePreference(_ value: Any, forKey key: String) {
        guard !restoringPreferences else { return }
        defaults.set(value, forKey: key)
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
