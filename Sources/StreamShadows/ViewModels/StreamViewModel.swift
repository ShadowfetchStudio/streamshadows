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
            if sourceMode == .slate && oldValue != .slate {
                micAudioMuted = true
                systemAudioMuted = true
            }
            storePreference(sourceMode.rawValue, forKey: "sourceMode")
            updateSleepAssertion()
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
    @Published public var systemAudioMuted: Bool = false { didSet { storePreference(systemAudioMuted, forKey: "systemAudioMuted"); pushAudioMixerSettings() } }
    @Published public var systemAudioVolume: Float = 1.0 { didSet { storePreference(systemAudioVolume, forKey: "systemAudioVolume"); pushAudioMixerSettings() } }
    @Published public var micAudioEnabled: Bool = true { didSet { storePreference(micAudioEnabled, forKey: "micAudioEnabled"); pushAudioMixerSettings(); reconfigureMicCapture() } }
    @Published public var micAudioMuted: Bool = false {
        didSet {
            storePreference(micAudioMuted, forKey: "micAudioMuted")
            pushAudioMixerSettings()
            if sourceMode == .slate && oldValue != micAudioMuted {
                reconfigureMicCapture()
            }
        }
    }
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
    let layerRenderer: LayerRenderer
    @Published var layers: [StudioLayer] = [] {
        didSet {
            layerRenderer.update(layers)
            removeUnusedWidgetAddresses(from: oldValue)
        }
    }
    @Published var slateBackground: SlateBackground = .midnight {
        didSet { updateCompositorConfig() }
    }
    @Published var fillScreen = false { didSet { storePreference(fillScreen, forKey: "fillScreen"); updateCompositorConfig() } }
    @Published var performanceMode = false { didSet { storePreference(performanceMode, forKey: "performanceMode"); updateCompositorConfig() } }
    @Published public var scenes: [ScenePreset] = ScenePreset.defaults
    @Published var previousSceneID: String?
    @Published public var activeSceneID: String? {
        didSet {
            if let activeSceneID { defaults.set(activeSceneID, forKey: "activeSceneID") }
            else { defaults.removeObject(forKey: "activeSceneID") }
        }
    }
    @Published public var masterMuted: Bool = false { didSet { storePreference(masterMuted, forKey: "masterMuted"); pushAudioMixerSettings() } }
    @Published public var masterVolume: Float = 1.0 { didSet { storePreference(masterVolume, forKey: "masterVolume"); pushAudioMixerSettings() } }
    let meterDisplay = DisplayValue(AudioLevels())

    // MARK: - Destinations & Output
    @Published public var destinations: [StreamDestinationConfig] = []
    /// Destinations shown in the inspector, in the user's order. Hidden services keep no key.
    @Published public internal(set) var visiblePlatforms: [StreamingPlatform] = StreamingPlatform.defaultVisible
    @Published public var qualityPreset: VideoQualityPreset = .p1080_30 {
        didSet {
            if !restoringPreferences && oldValue.portrait != qualityPreset.portrait { lastOtherOrientation = oldValue }
            storePreference(qualityPreset.rawValue, forKey: "qualityPreset")
            updateCompositorConfig()
            Task { await reconfigureScreenCapture() }
        }
    }
    private var lastOtherOrientation: VideoQualityPreset?

    func selectOrientation(portrait: Bool) {
        guard !isEncodingActive, !shuttingDown, portrait != qualityPreset.portrait else { return }
        if let lastOtherOrientation, lastOtherOrientation.portrait == portrait {
            qualityPreset = lastOtherOrientation
        } else if portrait {
            qualityPreset = qualityPreset.height == 720 ? .vertical720 : qualityPreset.fps == 60 ? .vertical1080_60 : .vertical1080
        } else {
            qualityPreset = qualityPreset.width == 720 ? .p720_30 : qualityPreset.fps == 60 ? .p1080_60 : .p1080_30
        }
    }
    @Published var studioAppearance: StudioAppearance = .system { didSet { storePreference(studioAppearance.rawValue, forKey: "studioAppearance") } }
    @Published public var encoderPreference: VideoEncoderPreference = .hardwareVideoToolbox { didSet { storePreference(encoderPreference.rawValue, forKey: "encoderPreference") } }
    @Published public var latencyMode: StreamLatencyMode = .ultraLow { didSet { storePreference(latencyMode.rawValue, forKey: "streamLatencyMode") } }
    @Published public var isFocusPreview = false
    @Published var inspectorHidden = false { didSet { storePreference(inspectorHidden, forKey: "inspectorHidden") } }
    @Published var mixerCollapsed = false { didSet { storePreference(mixerCollapsed, forKey: "mixerCollapsed") } }
    @Published var inspectorTab: InspectorTab = .sources
    @Published var outputRequest = 0
    @Published var destinationRequest: StreamingPlatform?
    var outputSection: OutputSection = .top
    @Published var showsCommands = false
    @Published var reviewBeforeLive = false { didSet { storePreference(reviewBeforeLive, forKey: "reviewBeforeLive") } }
    var revealStudio: (() -> Void)?
    @Published var savingPreview = false
    @Published var guidesVisible = false { didSet { storePreference(guidesVisible, forKey: "guidesVisible") } }
    @Published var selectedGuides: Set<PreviewGuide> = [.thirds] {
        didSet { storePreference(selectedGuides.map(\.rawValue).sorted(), forKey: "previewGuides") }
    }
    @Published public var autoReconnectEnabled: Bool = true { didSet { storePreference(autoReconnectEnabled, forKey: "autoReconnectEnabled") } }
    /// How long the stream and each destination keep retrying after a drop.
    @Published var reconnectWindow: ReconnectWindow = .fiveMinutes { didSet { storePreference(reconnectWindow.rawValue, forKey: "reconnectWindow") } }
    /// Play a sound with problem alerts. Off by default.
    @Published var alertSoundEnabled = false { didSet { storePreference(alertSoundEnabled, forKey: "alertSoundEnabled") } }
    @Published public var customFFmpegPath: String = "" { didSet { storePreference(customFFmpegPath, forKey: "customFFmpegPath"); refreshFFmpegDetection() } }
    @Published public var detectedFFmpegPath: String?

    // MARK: - Recording Settings & State
    @Published public var recordingFormat: RecordingFormat = .mp4 { didSet { storePreference(recordingFormat.rawValue, forKey: "recordingFormat") } }
    @Published public var highQualityRecording = false { didSet { storePreference(highQualityRecording, forKey: "highQualityRecording") } }
    @Published public var recordingDirectoryPath: String = LocalRecorder.defaultRecordingsDirectory().path { didSet { storePreference(recordingDirectoryPath, forKey: "recordingDirectoryPath") } }
    /// When enabled (default), clicking Record prompts with a native Save dialog to pick exact location & filename.
    @Published public var askRecordingLocationOnRecord: Bool = true { didSet { storePreference(askRecordingLocationOnRecord, forKey: "askRecordingLocationOnRecord") } }
    @Published public var recordingCountdownEnabled: Bool = false { didSet { storePreference(recordingCountdownEnabled, forKey: "recordingCountdownEnabled") } }
    @Published public var recordingState: RecordingState = .idle {
        didSet { if recordingDropped, !Self.isError(recordingState) { recordingDropped = false } }
    }
    /// The current recording error came from a take that stopped on its own.
    @Published var recordingDropped = false
    @Published public var recordingElapsedText: String = "00:00:00"
    @Published public var recordingFileSizeText: String = ""
    @Published public var lastRecordingURL: URL?
    @Published var studioTool: StudioTool? {
        didSet {
            if studioTool != nil && showsCommands { showsCommands = false }
            // Settings-type tools open the Settings window when the app has one.
            if let tool = studioTool, let tab = SettingsTab(tool: tool), let openSettingsHandler {
                studioTool = nil
                settingsTab = tab
                openSettingsHandler()
            }
        }
    }
    @Published var settingsTab: SettingsTab = .general
    /// Set by the studio window; opens the Settings scene.
    var openSettingsHandler: (() -> Void)?

    func showSettings(_ tab: SettingsTab) {
        settingsTab = tab
        openSettingsHandler?()
    }
    @Published var lowStorageGB = 5 { didSet { storePreference(lowStorageGB, forKey: "lowStorageGB") } }
    @Published var recordingCapacity = ""
    @Published var schedule: RecordingSchedule?
    @Published var recovering = false
    @Published var shuttingDown = false
    var scheduleTask: Task<Void, Never>?
    var recoveryTask: Task<Void, Never>?
    var recoveryCancellation: CommandCancellation?
    /// Ask before ending a broadcast that has been live for a while.
    @Published var confirmBeforeStopping = true { didSet { storePreference(confirmBeforeStopping, forKey: "confirmBeforeStopping") } }
    @Published var pendingStopStart: Date?
    var confirmingStreamStop: Bool { pendingStopStart != nil }
    var pausedForSleep = false
    var sleepObservers: [NSObjectProtocol] = []
    var wakeRecoveryTask: Task<Void, Never>?
    /// Set when the user chooses to quit without waiting for a slow save.
    @Published var skipFinalizationWait = false
    /// Quitting never waits longer than this for a recording to finish saving.
    var finalizationLimit: TimeInterval = 120

    // MARK: - Live State
    @Published public var streamState: StreamState = .idle {
        didSet {
            if let start = pendingStopStart, streamState != .live(startedAt: start) {
                pendingStopStart = nil
            }
            if streamDropped, !Self.isError(streamState) { streamDropped = false }
            broadcastStateChanged()
        }
    }
    // Publishing an unchanged flag would still invalidate every menu and view.
    private static func isError(_ state: StreamState) -> Bool { if case .error = state { return true }; return false }
    private static func isError(_ state: RecordingState) -> Bool { if case .error = state { return true }; return false }
    /// The current stream error ended a broadcast the person did not stop.
    @Published var streamDropped = false
    /// Advances every second while reconnecting so the countdown stays current.
    @Published var reconnectClock = Date()
    /// Destinations in background retry that already raised an alert.
    var droppedRoutes: Set<StreamingPlatform> = []
    /// Notifications, VoiceOver announcements and the optional sound. Replaced in tests.
    var alerts: any StudioAlertPosting = SystemStudioAlerts()
    @Published public var isPreviewManuallyPaused = false {
        didSet { updateCompositorConfig() }
    }
    let previewDisplay = DisplayValue<CGImage?>(nil)
    @Published var routes: [StreamingPlatform: RouteState] = [:]
    var isWaitingForRoutes: Bool {
        !routes.isEmpty && !routes.values.contains(.sending)
    }

    var hasNoLiveOutput: Bool {
        guard isWaitingForRoutes else { return false }
        if streamState.isLive { return true }
        return streamState == .starting && routes.values.allSatisfy { $0 == .disconnected || $0 == .stopped }
    }

    func clearRoutes() {
        if let statusBanner, failedDestinations.contains(where: {
            statusBanner == "\($0.displayName) disconnected. Retry it in Destinations."
        }) { self.statusBanner = nil }
        failedDestinations.removeAll()
        droppedRoutes.removeAll()
        routes.removeAll()
    }

    func routeChanged(_ platform: StreamingPlatform, state: RouteState) {
        guard streamState == .starting || streamState.isLive else { return }
        let previous = routes[platform]
        routes[platform] = state
        defer { alertForRoute(platform, state: state) }
        if state == .disconnected {
            failedDestinations.insert(platform)
            statusBanner = "\(platform.displayName) disconnected. Retry it in Destinations."
        } else {
            failedDestinations.remove(platform)
            if statusBanner == "\(platform.displayName) disconnected. Retry it in Destinations." { statusBanner = nil }
        }
        // A background retry cycles through Connecting every 15 seconds. Log the outcome, not each cycle.
        if state == .connecting && previous?.isWaiting == true { return }
        appendLog("\(platform.displayName) · \(state.title)")
    }

    func setRoute(_ platform: StreamingPlatform, enabled: Bool) {
        guard streamState.isLive || streamState == .starting, routes[platform] != nil else { return }
        streamer.setDestination(platform, enabled: enabled)
    }

    @Published public internal(set) var failedDestinations: Set<StreamingPlatform> = []
    @Published public var telemetry = StreamTelemetry()
    // Updated alongside telemetry, which already publishes one UI refresh.
    var uplinkHistory = UplinkHistory()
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
    let streamer = RTMPStreamer()
    let broadcast = PublishingSession()
    let take = RecordingSession()
    let credentials = DestinationChanges()
    let recorder = LocalRecorder()
    let replayEncoder = RTMPStreamer()
    var replayBuffer: ReplayBuffer?
    var replaySaveTask: Task<Void, Never>?
    var replaySaveURL: URL?
    @Published var replayActive = false
    @Published var replayStopping = false
    @Published var replaySaving = false
    @Published var replaySeconds = 60 { didSet { storePreference(replaySeconds, forKey: "replaySeconds") } }
    let keychain: any StreamKeyStorage
    private let sleepPreventer = SleepPreventer()
    let defaults: UserDefaults
    let updater: ReleaseUpdater

    private var appIconCache: [pid_t: NSImage] = [:]

    private var restoringPreferences = true
    private var isBootstrapped = false
    private var isPreviewWindowHidden = false
    static let protectedServerMarker = "keychain:ingest"
    let serverKeychain: any StreamKeyStorage
    private var isRequestingMicPermission = false
    private var isRequestingCameraPermission = false
    private var spaceObserver: NSObjectProtocol?
    private var spaceRefreshTask: Task<Void, Never>?
    private var notificationObservers: [NSObjectProtocol] = []

    public convenience init() {
        self.init(defaults: .standard, keychain: KeychainStore(),
                  serverKeychain: KeychainStore(service: KeychainStore.appService + ".ingest"),
                  browserKeychain: KeychainStore(service: KeychainStore.appService + ".browser"))
    }

    init(defaults: UserDefaults, keychain: any StreamKeyStorage,
         serverKeychain: any StreamKeyStorage,
         browserKeychain: any WidgetAddressStorage) {
        layerRenderer = LayerRenderer(store: browserKeychain)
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
        if let id = defaults.string(forKey: "activeSceneID"), let scene = scenes.first(where: { $0.id == id }) {
            activeSceneID = id
            layers = scene.layers ?? []
            slateBackground = scene.slateBackground ?? .midnight
        }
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
            guard hasCameraPermission else { return "Grant Camera access to preview video." }
            guard let selectedCameraID else { return "Connect a camera and select it in Sources." }
            guard captured.cameraID == selectedCameraID, captured.hasCameraFrame else {
                return "Waiting for video from the selected camera."
            }
        } else {
            // The screen is the primary image in Screen + Cam. An unavailable
            // overlay should not interrupt an otherwise usable screen broadcast.
            guard hasScreenPermission else { return "Allow Screen Recording to capture a display or window." }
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

    /// Keep the repair target paired with the exact validation failure.
    var setupBlocker: PreflightCheck? {
        if detectedFFmpegPath == nil {
            return .init("FFmpeg", .blocked, RTMPStreamerError.ffmpegNotFound.localizedDescription, .engine)
        }
        if let issue = captureSetupIssue { return .init("Capture", .blocked, issue, .sources) }
        if let issue = StreamDestinationConfig.setupIssue(in: destinations) {
            let first = destinations.first { $0.isEnabled && !$0.isReadyToStream }
            return .init("Destinations", .blocked, issue, .destinations, platform: first?.platform)
        }
        for dest in readyDestinations {
            do { _ = try PublishingEndpoint(dest) }
            catch {
                return .init(dest.platform.displayName, .blocked, error.localizedDescription, .destinations, platform: dest.platform)
            }
        }
        return nil
    }

    public var streamSetupIssue: String? { setupBlocker?.detail }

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
        observeSystemSleep()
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
                    let previous = (self.hasScreenPermission, self.hasCameraPermission, self.hasMicPermission)
                    self.refreshPermissionStatus()
                    if previous != (self.hasScreenPermission, self.hasCameraPermission, self.hasMicPermission) {
                        await self.refreshAllDevices()
                        self.reconfigureCameraCapture()
                        self.reconfigureMicCapture()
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

        startMediaPipeline()
        await reconfigureCaptureSources()
    }

    /// Can also run on a title slate with no device discovery or capture session.
    func startMediaPipeline() {
        updateCompositorConfig()
        pushAudioMixerSettings()
        compositor.start()
        audioMixer.start()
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
        removeUnusedWidgetAddresses(from: layers, includeLive: false)
        cancelSchedule()
        prepareBroadcastShutdown()
        prepareRecordingShutdown()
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
        removeSleepObservers()
        wakeRecoveryTask?.cancel()
        recorder.stop()
        streamer.stop()
        compositor.stop()
        audioMixer.stop()
        let replay = replayEncoder
        let replayStopped = Task.detached { replay.stopAndWait(timeout: 4) }
        let stream = streamer
        let stopped = Task.detached { stream.stopAndWait(timeout: 4) }
        await finishPendingMedia()
        await stopped.value
        await replayStopped.value
        await captureManager.stopAll()
        await updater.finishOnQuit()
        sleepPreventer.endPreventingSleep()
    }

    func finishPendingMedia() async {
        recoveryCancellation?.cancel()
        if await waitForRecordingToFinish() { return }

        recorder.forceStop()
        take.replaySaveCancellation?.forceStop()
        recoveryCancellation?.forceStop()
        appendLog("Quit before all media tasks finished. Check Library for interrupted takes.")
        // Allow process termination and staging cleanup to run. A blocked volume
        // may never return, so do not await the filesystem tasks without a bound.
        _ = await waitForMedia(until: .now + .seconds(1), allowSkip: false)
    }

    /// One monotonic budget covers the recorder, replay export and recovery.
    func waitForRecordingToFinish() async -> Bool {
        await waitForMedia(until: .now + .seconds(finalizationLimit), allowSkip: true)
    }

    private func waitForMedia(until deadline: ContinuousClock.Instant, allowSkip: Bool) async -> Bool {
        var recorderFinished = false
        while ContinuousClock.now < deadline {
            if allowSkip && skipFinalizationWait { return false }
            if !recorderFinished { recorderFinished = await recorder.finish(timeout: 0.25) }
            if recorderFinished {
                if replaySaveTask == nil && recoveryTask == nil { return true }
                // Both task bodies clear their handles on the main actor in defer.
                do { try await Task.sleep(for: .milliseconds(50)) }
                catch { return false }
            }
        }
        return false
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
        Task {
            defer { isRequestingCameraPermission = false }
            let granted = await CaptureManager.requestCameraAccess()
            hasCameraPermission = granted
            if granted {
                cameras = await Task.detached(priority: .userInitiated) { [captureManager] in captureManager.listCameras() }.value
                chooseAvailableCamera()
                reconfigureCameraCapture()
            } else {
                openSystemSettingsPrivacy("Privacy_Camera")
            }
        }
    }

    public func requestMicPermission() {
        guard !isRequestingMicPermission else { return }
        isRequestingMicPermission = true
        Task {
            defer { isRequestingMicPermission = false }
            let granted = await CaptureManager.requestMicrophoneAccess()
            hasMicPermission = granted
            if granted {
                microphones = await Task.detached(priority: .userInitiated) { [captureManager] in captureManager.listMicrophones() }.value
                chooseAvailableMicrophone()
                reconfigureMicCapture()
            } else {
                openSystemSettingsPrivacy("Privacy_Microphone")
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
        // Enumerating SCShareableContent can itself open a permission prompt.
        // Keep first launch and muted slates quiet until the user chooses Allow.
        guard hasScreenPermission else {
            updateDiscoveredDisplays(physicalDisplays)
            windows = []
            await reconfigureScreenCapture()
            return
        }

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
        if sourceMode.usesScreen && hasScreenPermission {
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
            guard hasCameraPermission && CaptureManager.cameraAuthorizationStatus() == .authorized else {
                captured.cameraID = nil
                captured.hasCameraFrame = false
                captureManager.stopCameraCapture()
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

    // Keep live inputs warm between cues, but release the microphone on a silent slate.
    var shouldCaptureMicrophone: Bool {
        micAudioEnabled && (sourceMode != .slate || !micAudioMuted)
    }

    private func reconfigureMicCapture(forceRestart: Bool = false) {
        guard isBootstrapped else { return }
        if shouldCaptureMicrophone, let micID = selectedMicID {
            guard hasMicPermission && CaptureManager.microphoneAuthorizationStatus() == .authorized else {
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
        if isEncodingActive || schedule != nil || recovering {
            sleepPreventer.beginPreventingSleep(keepDisplayAwake: isPipelineProducingFrames && sourceMode.usesScreen)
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
            if let streamer {
                frameBuffer.retain()
                streamer.writeVideoFrame(frameBuffer)
            }
            if let recorder {
                recorder.writeVideoFrame(frameBuffer)
            } else {
                frameBuffer.recycle()
            }
        }

        audioMixer.onTimestampedPCMFrame = { [weak streamer, weak replayEncoder] pcmData, captureTimeNs in
            replayEncoder?.writeAudioFrame(pcmData, captureTimeNs: captureTimeNs)
            streamer?.writeAudioFrame(pcmData, captureTimeNs: captureTimeNs)
        }
        audioMixer.onRecordingFrame = { [weak recorder] data, time, stems in
            recorder?.writeAudioFrame(data, captureTimeNs: time, stems: stems)
        }
        audioMixer.onMonitorUnavailable = { [weak self] in
            Task { @MainActor in
                guard let self, !self.shuttingDown, self.mixMonitoringEnabled || self.micMonitoringEnabled else { return }
                self.mixMonitoringEnabled = false
                self.micMonitoringEnabled = false
                self.statusBanner = "Audio monitoring stopped. Check your headphone output and enable Monitor again."
            }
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

        wirePublisher()
        wireRecorder()
    }

    func updateCompositorConfig() {
        var cfg = CompositorConfig()
        cfg.mode = sourceMode
        cfg.performanceMode = performanceMode
        cfg.fillScreen = fillScreen
        cfg.slateBackground = slateBackground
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
        s.micMonitoringEnabled = micMonitoringEnabled && !shuttingDown
        s.mixMonitoringEnabled = mixMonitoringEnabled && !shuttingDown
        s.separateAudio = separateAudio && recordingState.isRecording
        s.masterMuted = masterMuted
        s.masterVolume = masterVolume
        s.isStreaming = isPipelineProducingFrames
        audioMixer.updateSettings(s)
    }

    static func formatDuration(_ seconds: Int) -> String {
        let hrs = seconds / 3600
        let mins = (seconds % 3600) / 60
        let secs = seconds % 60
        return String(format: "%02d:%02d:%02d", hrs, mins, secs)
    }

    func appendLog(_ message: String) {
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
        loadBool("systemAudioMuted", into: &systemAudioMuted)
        loadBool("micAudioMuted", into: &micAudioMuted)
        loadBool("masterMuted", into: &masterMuted)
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
            if !defaults.bool(forKey: "studio3SceneMigration") {
                scenes += ScenePreset.defaults.filter { item in item.sourceMode == .slate && !decoded.contains { $0.id == item.id } }
                persistScenes()
            }
        }
        loadRaw("qualityPreset", into: &qualityPreset)
        loadRaw("studioAppearance", into: &studioAppearance)
        loadBool("inspectorHidden", into: &inspectorHidden)
        loadBool("reviewBeforeLive", into: &reviewBeforeLive)
        loadBool("confirmBeforeStopping", into: &confirmBeforeStopping)
        loadBool("mixerCollapsed", into: &mixerCollapsed)
        if let names = defaults.stringArray(forKey: "previewGuides") {
            let guides = Set(names.compactMap(PreviewGuide.init))
            if !guides.isEmpty { selectedGuides = guides }
        }
        loadBool("guidesVisible", into: &guidesVisible)
        loadRaw("encoderPreference", into: &encoderPreference)
        loadRaw("streamLatencyMode", into: &latencyMode)
        loadBool("autoReconnectEnabled", into: &autoReconnectEnabled)
        loadRaw("reconnectWindow", into: &reconnectWindow)
        loadBool("alertSoundEnabled", into: &alertSoundEnabled)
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

        loadDestinations()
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
