import XCTest
import Security
import Combine
@testable import StreamShadows

private final class TestKeys: StreamKeyStorage, @unchecked Sendable {
    private let lock = NSLock()
    private var keys: [StreamingPlatform: String] = [:]

    private var urls: [StreamingPlatform: String] = [:]
    var urlWriteStatus = errSecSuccess
    func loadIngestURL(for platform: StreamingPlatform) -> String {
        lock.withLock { urls[platform] ?? "" }
    }
    func saveIngestURL(_ url: String, for platform: StreamingPlatform) -> OSStatus {
        if urlWriteStatus == errSecSuccess { lock.withLock { urls[platform] = url } }
        return urlWriteStatus
    }

    func loadStreamKey(for platform: StreamingPlatform) -> String {
        lock.withLock { keys[platform] ?? "" }
    }

    func saveStreamKey(_ key: String, for platform: StreamingPlatform) -> OSStatus {
        lock.withLock { keys[platform] = key }
        return errSecSuccess
    }
}

final class WorkflowTests: XCTestCase {
    @MainActor
    func testCustomServerMigrationSurvivesKeychainFailureAndReset() throws {
        let suite = "StreamShadowsTests-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let keys = TestKeys()
        let address = "rtmps://studio:fixture-password@example.invalid/live?ticket=fixture-token"
        defaults.set(address, forKey: "dest_url_youtube")
        keys.urlWriteStatus = errSecInteractionNotAllowed
        let first = StreamViewModel(defaults: defaults, keychain: keys)
        XCTAssertEqual(first.destinations.first { $0.platform == .youtube }?.ingestURL, address)
        XCTAssertEqual(defaults.string(forKey: "dest_url_youtube"), address, "Retain the original until the protected copy succeeds")
        XCTAssertTrue(first.statusBanner?.contains("Keychain") == true)
        keys.urlWriteStatus = errSecSuccess
        first.shutdownSynchronously()
        XCTAssertEqual(defaults.object(forKey: "dest_url_youtube") as? Bool, true)
        XCTAssertEqual(keys.loadIngestURL(for: .youtube), address)
        let reopened = StreamViewModel(defaults: defaults, keychain: keys)
        XCTAssertEqual(reopened.destinations.first { $0.platform == .youtube }?.ingestURL, address)
        reopened.resetIngestURL(for: .youtube)
        reopened.shutdownSynchronously()
        XCTAssertEqual(keys.loadIngestURL(for: .youtube), "")
        XCTAssertEqual(StreamViewModel(defaults: defaults, keychain: keys).destinations.first?.ingestURL, StreamingPlatform.youtube.defaultIngestURL)
    }

    func testNumericStreamKeyCannotCorruptEncoderProgress() throws {
        let helper = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: helper) }
        let script = "#!/bin/sh\nprintf '%s\\n' 'frame= 120 fps= 30 bitrate=3080.0kbits/s speed=1.00x' >&2\n"
        try Data(script.utf8).write(to: helper)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)
        let publisher = RTMPStreamer()
        let progress = expectation(description: "Numeric progress survives diagnostic masking")
        publisher.onTelemetry = { stats in
            XCTAssertEqual(stats.framesSent, 120)
            XCTAssertEqual(stats.speed, "1.00x")
            progress.fulfill()
        }
        try publisher.start(destinations: [.init(platform: .custom, isEnabled: true, ingestURL: "rtmp://127.0.0.1/local", streamKey: "1")],
                            preset: .p720_30, encoder: .softwareX264, customFFmpegPath: helper.path)
        defer { publisher.stopAndWait() }
        wait(for: [progress], timeout: 3)
        XCTAssertNil(RTMPStreamer.parseProgressLine("frame= 120 fps=private"))
        XCTAssertNil(RTMPStreamer.parseProgressLine("Server said frame=123 fps=30"))
    }

    func testSignedServerAndStreamKeyQueriesReachTheSelectedResource() throws {
        let destination = StreamDestinationConfig(platform: .custom, isEnabled: true,
            ingestURL: "rtmps://studio:p%2Bword@example.invalid/app/path%2Btoken?token=first%2Bvalue",
            streamKey: "key?signature=second%2Bvalue")
        XCTAssertEqual(destination.fullRTMPURL,
            "rtmps://studio:p%2Bword@example.invalid/app/path%2Btoken/key?token=first%2Bvalue&signature=second%2Bvalue")
        let diagnostics = "credentials p+word p%2Bword first+value first%2Bvalue second+value second%2Bvalue path+token path%2Btoken"
        let redacted = RTMPStreamer.redactSecrets(in: diagnostics, secrets: destination.urlSecretsToRedact)
        for privateText in ["word", "first", "second", "path"] {
            XCTAssertFalse(redacted.contains(privateText), "A fixture field remained after redaction: \(privateText)")
        }
    }

    func testRecentMuxerBitrateUsesMeasuredSizeAndHandlesMissingOrResetCounters() throws {
        var window = EncoderProgressWindow()
        func update(_ time: Int, _ size: String) throws {
            let line = "frame= \(600 + 30 * time) fps=30 size= \(size) bitrate=6000kbits/s speed=1x"
            let progress = try XCTUnwrap(RTMPStreamer.parseProgressLine(line))
            window.update(progress, at: Double(time), targetFPS: 30)
        }
        try update(0, "20000KiB")
        try update(2, "20250KiB")
        XCTAssertEqual(try XCTUnwrap(window.performance?.bitrateKbps), 1024, accuracy: 0.1)
        try update(3, "N/A")
        XCTAssertNil(window.performance?.bitrateKbps)
        try update(5, "21000kB")
        try update(10, "21000kB")
        XCTAssertEqual(window.performance?.bitrateKbps, 0, "A stopped muxer can still have a healthy lifetime average")
        try update(11, "1KiB")
        XCTAssertNil(window.performance)
        try update(13, "251KiB")
        XCTAssertEqual(try XCTUnwrap(window.performance?.bitrateKbps), 1024, accuracy: 0.1)
    }

    func testHealthReactsToRecentPressureAndRecoversDuringLongBroadcast() throws {
        var window = EncoderProgressWindow()
        var stats = StreamTelemetry(fps: "30", bitrate: "3000kbits/s", speed: "1.0x", framesSent: 108_000)
        for second in 0...5 {
            stats.framesSent = 108_000 + 30 * second
            window.update(stats, at: Double(second), targetFPS: 30)
        }
        func level() -> StreamHealthLevel {
            stats.assessment(targetBitrateKbps: 3000, hasFailedDestination: false, recent: window.performance).level
        }
        XCTAssertEqual(level(), .excellent)
        for second in 6...10 {
            stats.framesSent += 15
            stats.droppedFrames += 15
            window.update(stats, at: Double(second), targetFPS: 30)
        }
        XCTAssertEqual(stats.healthLevel(targetBitrateKbps: 3000, hasFailedDestination: false), .excellent,
                       "Whole-session averages cannot detect the late-session slowdown")
        XCTAssertEqual(level(), .poor)
        for second in 11...15 {
            stats.framesSent += 30
            window.update(stats, at: Double(second), targetFPS: 30)
        }
        XCTAssertEqual(level(), .excellent)
        stats.speed = "0.94x"
        stats.bitrate = "900kbits/s"
        XCTAssertEqual(stats.healthLevel(targetBitrateKbps: 3000, hasFailedDestination: false), .poor)
    }

    @MainActor
    func testExplicitDeviceThenSystemDefaultThenConnectedFallback() {
        let devices = [CaptureDeviceOption(id: "wireless", name: "Phone"), CaptureDeviceOption(id: "usb", name: "USB")]
        XCTAssertEqual(StreamViewModel.availableDevice(devices, preferred: nil, systemDefault: "usb"), "usb")
        XCTAssertEqual(StreamViewModel.availableDevice(devices, preferred: "wireless", systemDefault: "usb"), "wireless")
        XCTAssertEqual(StreamViewModel.availableDevice(devices, preferred: "unplugged", systemDefault: "usb"), "usb")
        XCTAssertNil(StreamViewModel.availableDevice([], preferred: "usb", systemDefault: nil))
    }

    @MainActor
    func testMixerRestoresFiniteValuesWithinControlRanges() throws {
        let suite = "StreamShadowsTests-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(3, forKey: "systemAudioVolume")
        defaults.set(-2, forKey: "micAudioVolume")
        defaults.set("nan", forKey: "masterVolume")
        defaults.set(0.7, forKey: "micNoiseGateThreshold")
        defaults.set(Double.greatestFiniteMagnitude, forKey: "micDelayMs")
        let vm = StreamViewModel(defaults: defaults, keychain: TestKeys())
        XCTAssertEqual(vm.systemAudioVolume, 1.5)
        XCTAssertEqual(vm.micAudioVolume, 0)
        XCTAssertEqual(vm.masterVolume, 1)
        XCTAssertEqual(vm.micNoiseGateThreshold, 0.15)
        XCTAssertEqual(vm.micDelayMs, 300)
        vm.systemAudioMuted = true
        vm.micAudioMuted = true
        vm.masterMuted = true

        defaults.set("1.25", forKey: "micAudioVolume")
        defaults.set("inf", forKey: "micDelayMs")
        let legacy = StreamViewModel(defaults: defaults, keychain: TestKeys())
        XCTAssertEqual(legacy.micAudioVolume, 1.25)
        XCTAssertEqual(legacy.micDelayMs, 0)
        XCTAssertTrue(legacy.systemAudioMuted && legacy.micAudioMuted && legacy.masterMuted)
    }

    @MainActor
    func testRestoreSettingsAndSaveKeyWhileEditingAnotherField() async throws {
        let suite = "StreamShadowsTests-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("camera_only", forKey: "sourceMode")
        defaults.set(false, forKey: "micAudioEnabled")
        defaults.set("1080p60", forKey: "qualityPreset")
        defaults.set("mkv", forKey: "recordingFormat")
        defaults.set(180, forKey: "micDelayMs")
        defaults.set(false, forKey: "autoReconnectEnabled")
        let keys = TestKeys()
        let vm = StreamViewModel(defaults: defaults, keychain: keys)
        XCTAssertEqual(vm.sourceMode, .cameraOnly)
        XCTAssertFalse(vm.micAudioEnabled)
        XCTAssertEqual(vm.qualityPreset, .p1080_60)
        XCTAssertEqual(vm.recordingFormat, .mkv)
        XCTAssertFalse(vm.highQualityRecording)
        vm.highQualityRecording = true
        XCTAssertTrue(StreamViewModel(defaults: defaults, keychain: keys).highQualityRecording)
        XCTAssertEqual(vm.micDelayMs, 180)
        XCTAssertFalse(vm.autoReconnectEnabled)
        var destination = StreamDestinationConfig(platform: .x, isEnabled: true)
        vm.updateDestination(destination)
        XCTAssertFalse(vm.canStartStream)
        destination.streamKey = "test-key"
        vm.updateDestination(destination)
        destination.ingestURL = "rtmp://127.0.0.1/live"
        vm.updateDestination(destination)
        try await Task.sleep(for: .milliseconds(650))
        XCTAssertEqual(keys.loadStreamKey(for: .x), "test-key")
        XCTAssertNil(StreamDestinationConfig.setupIssue(in: vm.destinations))
        vm.hasCameraPermission = true
        vm.selectedCameraID = "fixture"
        vm.captured = CaptureReadiness(cameraID: "fixture", hasCameraFrame: true)
        vm.updateDestination(StreamDestinationConfig(platform: .twitch, isEnabled: true))
        XCTAssertTrue(vm.streamSetupIssue?.contains("Twitch") == true)
    }

    @MainActor
    func testReconnectCancellationAndPendingCountdown() async throws {
        let suite = "StreamShadowsTests-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let executable = folder.appendingPathComponent("fail")
        try Data("#!/bin/sh\necho 'Connection refused' >&2\nexit 1\n".utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        defaults.set(executable.path, forKey: "customFFmpegPath")
        defaults.set(false, forKey: "askRecordingLocationOnRecord")
        defaults.set(true, forKey: "recordingCountdownEnabled")
        defaults.set(folder.path, forKey: "recordingDirectoryPath")
        let vm = StreamViewModel(defaults: defaults, keychain: TestKeys())
        vm.hasScreenPermission = true
        vm.selectedDisplayID = 1
        vm.captured = CaptureReadiness(displayID: 1, hasScreenFrame: true)
        vm.updateDestination(StreamDestinationConfig(platform: .youtube, isEnabled: true,
                             ingestURL: "rtmp://127.0.0.1/live", streamKey: "local-test"))
        vm.startRecording()
        XCTAssertTrue(vm.recordingState.isCountdown)
        vm.stopRecording()
        XCTAssertEqual(vm.recordingState, .idle)
        vm.startStream()
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            if case .reconnecting(let attempt, _) = vm.streamState, attempt == 2 { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(vm.streamState, .reconnecting(attempt: 2, maxAttempts: 5))
        vm.stopStream()
        XCTAssertEqual(vm.streamState, .idle)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(vm.recordingState, .idle)
        XCTAssertEqual(vm.streamState, .idle)
    }

    func testBusyDisplayCoalescesUpdatesAndResumesDelivery() {
        let pending = PendingDisplayUpdate<Int>()
        for burst in 0..<3 {
            for i in 0..<1000 {
                XCTAssertEqual(pending.offer(burst * 1000 + i), i == 0)
            }
            XCTAssertEqual(pending.take(), burst * 1000 + 999)
        }
    }

    @MainActor
    func testUnexpectedSuccessfulEncoderExitTriggersReconnect() async throws {
        let suite = "StreamShadowsTests-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("/usr/bin/true", forKey: "customFFmpegPath")
        let vm = StreamViewModel(defaults: defaults, keychain: TestKeys())
        vm.hasScreenPermission = true
        vm.selectedDisplayID = 1
        vm.captured = CaptureReadiness(displayID: 1, hasScreenFrame: true)
        vm.updateDestination(StreamDestinationConfig(platform: .youtube, isEnabled: true,
                             ingestURL: "rtmp://127.0.0.1/live", streamKey: "test"))
        vm.startStream()
        let deadline = ContinuousClock.now + .seconds(1)
        while vm.streamState == .starting && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(vm.streamState, .reconnecting(attempt: 1, maxAttempts: 5))
        vm.autoReconnectEnabled = false
        XCTAssertEqual(vm.streamState, .idle, "Disabling retry must cancel the pending encoder launch")
    }

    func testFullscreenGameWindowEligibility() {
        let game = CGSize(width: 1920, height: 1080)
        XCTAssertTrue(CaptureManager.eligibleWindow(layer: 0, size: game, regularApp: false))
        XCTAssertTrue(CaptureManager.eligibleWindow(layer: 25, size: game, regularApp: true))
        XCTAssertFalse(CaptureManager.eligibleWindow(layer: 25, size: game, regularApp: false))
        XCTAssertFalse(CaptureManager.eligibleWindow(layer: -1, size: game, regularApp: true))
        XCTAssertFalse(CaptureManager.eligibleWindow(layer: 25, size: CGSize(width: 100, height: 50), regularApp: true))
    }

    @MainActor
    func testSingleWindowCaptureRequiresAnUnambiguousSelectedWindow() throws {
        let suite = "StreamShadowsTests-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("window", forKey: "screenTargetMode")
        let keys = TestKeys()
        let vm = StreamViewModel(defaults: defaults, keychain: keys)
        func window(_ id: CGWindowID, _ pid: pid_t, _ bundle: String, _ title: String) -> WindowOption {
            WindowOption(id: id, bundleIdentifier: bundle, processID: pid, appName: bundle,
                         title: title, width: 1280, height: 720)
        }
        vm.hasScreenPermission = true
        let game = window(7, 101, "test.game", "Battle")
        let chat = window(8, 102, "test.chat", "Battle")
        vm.updateDiscoveredWindows([chat, game])
        XCTAssertNil(vm.selectedWindow)
        XCTAssertNotNil(vm.captureSetupIssue)
        XCTAssertFalse(vm.canStartRecording)
        vm.selectWindow(game.id)
        XCTAssertEqual(vm.selectedWindow, game)

        let renamed = window(7, 101, "test.game", "Fullscreen")
        vm.updateDiscoveredWindows([renamed, chat])
        XCTAssertEqual(vm.selectedWindow, renamed)
        vm.streamState = .starting
        vm.updateDiscoveredWindows([])
        vm.updateDiscoveredWindows([window(7, 500, "test.game", "Fullscreen")])
        XCTAssertNil(vm.selectedWindow, "A reused window ID cannot redirect a live capture")
        vm.updateDiscoveredWindows([window(10, 101, "test.game", "Fullscreen"), window(11, 101, "test.game", "Fullscreen")])
        XCTAssertNil(vm.selectedWindow, "Multiple returning windows must stay unselected")
        let replacement = window(9, 101, "test.game", "Fullscreen")
        vm.updateDiscoveredWindows([replacement, chat])
        XCTAssertEqual(vm.selectedWindow, replacement)
        vm.updateDiscoveredWindows([renamed, window(10, 101, "test.game", "Fullscreen")])
        XCTAssertNil(vm.selectedWindow)
        vm.selectWindow(nil)
        vm.updateDiscoveredWindows([replacement, chat])
        XCTAssertNil(vm.selectedWindow, "Clearing an unavailable selection cancels its recovery")
        vm.updateDiscoveredWindows([game, chat])
        vm.selectWindow(game.id)

        let reusedID = window(7, 102, "test.chat", "Battle")
        vm.updateDiscoveredWindows([chat, reusedID])
        vm.updateDiscoveredWindows([chat, reusedID])
        XCTAssertNil(vm.selectedWindow)
        XCTAssertNotNil(vm.captureSetupIssue)

        let restored = StreamViewModel(defaults: defaults, keychain: keys)
        restored.hasScreenPermission = true
        let relaunchedGame = window(11, 103, "test.game", "Battle")
        let duplicate = window(12, 103, "test.game", "Battle")
        restored.updateDiscoveredWindows([chat, relaunchedGame, duplicate])
        XCTAssertNil(restored.selectedWindow)
        restored.updateDiscoveredWindows([chat, relaunchedGame])
        XCTAssertEqual(restored.selectedWindow, relaunchedGame)
        XCTAssertNotNil(restored.captureSetupIssue, "Capture is unavailable until the selected window is attached")
        restored.updateDiscoveredWindows([window(11, 104, "test.game", "Battle")])
        XCTAssertNil(restored.selectedWindow, "A new process cannot inherit a live selection")
    }

    @MainActor
    func testExplicitDisplaySurvivesRestartReorderingAndReusedDisplayNumber() throws {
        let suite = "StreamShadowsTests-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let main = DisplayOption(persistentID: "main", id: 1, name: "Monitor", width: 1920, height: 1080)
        var game = DisplayOption(persistentID: "game", id: 2, name: "Monitor", width: 1920, height: 1080)
        let vm = StreamViewModel(defaults: defaults, keychain: TestKeys())
        vm.updateDiscoveredDisplays([main, game])
        vm.selectDisplay(game.id)
        let reopened = StreamViewModel(defaults: defaults, keychain: TestKeys())
        reopened.updateDiscoveredDisplays([main, game])
        XCTAssertEqual(reopened.selectedDisplayID, 2)
        game.persistentID = "different"
        reopened.updateDiscoveredDisplays([game, main])
        XCTAssertNil(reopened.selectedDisplayID)
        let reconnected = DisplayOption(persistentID: "game", id: 3, name: "Monitor", width: 1920, height: 1080)
        reopened.updateDiscoveredDisplays([main, reconnected])
        XCTAssertEqual(reopened.selectedDisplayID, 3)
    }

    @MainActor
    func testOutputWaitsForUsablePrimarySourceAndDoesNotSwitchLiveDisplays() throws {
        let suite = "StreamShadowsTests-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("/usr/bin/true", forKey: "customFFmpegPath")
        let vm = StreamViewModel(defaults: defaults, keychain: TestKeys())
        vm.updateDestination(StreamDestinationConfig(platform: .youtube, isEnabled: true,
                             ingestURL: "rtmp://127.0.0.1/live", streamKey: "local-test"))
        XCTAssertFalse(vm.canStartStream)
        XCTAssertFalse(vm.canStartRecording)
        vm.hasScreenPermission = true
        let primary = DisplayOption(id: 1, name: "Game", width: 1920, height: 1080)
        let secondary = DisplayOption(id: 2, name: "Other", width: 1920, height: 1080)
        vm.updateDiscoveredDisplays([primary, secondary])
        vm.captured.displayID = primary.id
        XCTAssertFalse(vm.canStartStream, "A configured display can still be waiting for frames")
        vm.captured.hasScreenFrame = true
        XCTAssertTrue(vm.canStartStream)
        vm.sourceMode = .screenWithCameraPiP
        XCTAssertTrue(vm.canStartRecording, "The screen can continue without its camera overlay")
        vm.streamState = .starting
        vm.updateDiscoveredDisplays([secondary])
        vm.updateDiscoveredDisplays([secondary])
        XCTAssertNil(vm.selectedDisplayID)
        XCTAssertFalse(vm.canStartRecording)
        vm.streamState = .idle
        vm.sourceMode = .cameraOnly
        XCTAssertTrue(vm.captureSetupIssue?.contains("Grant Camera") == true)
        vm.startRecording()
        guard case .error = vm.recordingState else { return XCTFail("Denied camera permission should explain the recording failure") }
        vm.hasCameraPermission = true
        XCTAssertTrue(vm.captureSetupIssue?.contains("Connect a camera") == true)
        vm.selectedCameraID = "camera"
        vm.captured.cameraID = "camera"
        XCTAssertFalse(vm.canStartStream)
        vm.captured.hasCameraFrame = true
        XCTAssertTrue(vm.canStartRecording)
        vm.streamState = .live(startedAt: Date())
        XCTAssertEqual(vm.streamHealth, .excellent)
        vm.captured.hasCameraFrame = false
        XCTAssertEqual(vm.streamHealth, .poor)
        XCTAssertTrue(vm.streamHealthDetail.contains("camera"))
        vm.streamState = .idle
        vm.selectedCameraID = "replacement"
        XCTAssertFalse(vm.canStartStream, "The previous device's frame cannot ready a new selection")
    }

    @MainActor
    func testReselectingFrozenDisplayOrWindowRequiresAFreshFrame() throws {
        let suite = "StreamShadowsTests-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let vm = StreamViewModel(defaults: defaults, keychain: TestKeys())
        vm.hasScreenPermission = true
        let display = DisplayOption(id: 1, name: "Game", width: 1920, height: 1080)
        vm.updateDiscoveredDisplays([display])
        vm.captured.displayID = display.id
        vm.captured.hasScreenFrame = true
        vm.selectDisplay(display.id)
        XCTAssertFalse(vm.captured.hasScreenFrame)
        XCTAssertFalse(vm.canStartRecording)

        let window = WindowOption(id: 10, bundleIdentifier: "test.game", processID: 20,
                                  appName: "Game", title: "Arena", width: 1280, height: 720)
        vm.screenTargetMode = .window
        vm.updateDiscoveredWindows([window])
        vm.selectWindow(window.id)
        vm.captured.window = window
        vm.captured.hasScreenFrame = true
        vm.selectWindow(window.id)
        XCTAssertFalse(vm.captured.hasScreenFrame)
        XCTAssertFalse(vm.canStartRecording)
    }

    @MainActor
    func testScreenTargetPickerPublishesAfterViewUpdateAndSkipsDuplicates() async throws {
        let suite = "StreamShadowsTests-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let vm = StreamViewModel(defaults: defaults, keychain: TestKeys())
        var values: [ScreenCaptureTargetMode] = []
        let subscription = vm.$screenTargetMode.dropFirst().sink { values.append($0) }
        vm.selectScreenTargetMode(.window)
        vm.selectScreenTargetMode(.window)
        vm.selectScreenTargetMode(.display)
        XCTAssertTrue(values.isEmpty)
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        withExtendedLifetime(subscription) { XCTAssertEqual(values, [.window, .display]) }
    }

    @MainActor
    func testRealtimeDisplayDoesNotInvalidateBroadcastMenus() throws {
        let suite = "StreamShadowsTests-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let vm = StreamViewModel(defaults: defaults, keychain: TestKeys())
        var changes = 0
        let subscription = vm.objectWillChange.sink { changes += 1 }
        withExtendedLifetime(subscription) {
            for _ in 0..<120 {
                vm.previewDisplay.value = nil
                vm.meterDisplay.value = AudioLevels(micPeak: 0.5)
            }
            XCTAssertEqual(changes, 0)
            vm.streamState = .starting
            XCTAssertEqual(changes, 1, "Commands still update when broadcast state changes")
        }
    }

    func testMultistreamRecoveryCanBeDisabled() {
        let args = RTMPStreamer.buildFFmpegArguments(videoPipePath: "v", audioPipePath: "a",
                       preset: .p720_30, encoder: .hardwareVideoToolbox, destinationURLs: ["one", "two"],
                       autoReconnect: false)
        XCTAssertFalse(args.contains(where: { $0.contains("attempt_recovery") }))
    }

    func testXDefaultsAndStreamCompatibility() {
        XCTAssertEqual(StreamingPlatform.x.defaultIngestURL, "")
        let args = RTMPStreamer.buildFFmpegArguments(videoPipePath: "v", audioPipePath: "a", preset: .p1080_60,
                                                     encoder: .hardwareVideoToolbox, destinationURLs: ["rtmp://127.0.0.1/live/test"], includesX: true)
        func value(_ flag: String) -> String? { args.firstIndex(of: flag).map { args[$0 + 1] } }
        XCTAssertEqual(value("-r"), "30")
        XCTAssertEqual(value("-b:a"), "128k")
        XCTAssertEqual(value("-g"), "90")
        XCTAssertEqual(value("-framerate"), "30")
        XCTAssertEqual(RTMPStreamer.failedOutputIndex("[tee] Slave muxer #2 failed: Connection reset"), 2)
    }

    func testDisplaySpatialLabelsAndReconciliation() {
        let leftFrame = CGRect(x: -1920, y: 0, width: 1920, height: 1080)
        let mainFrame = CGRect(x: 0, y: 0, width: 2560, height: 1440)
        let rightFrame = CGRect(x: 2560, y: 0, width: 1920, height: 1080)
        let all = [leftFrame, mainFrame, rightFrame]
        XCTAssertEqual(CaptureManager.spatialPositionLabel(for: leftFrame, among: all), "Left")
        XCTAssertEqual(CaptureManager.spatialPositionLabel(for: mainFrame, among: all), "Center")
        XCTAssertEqual(CaptureManager.spatialPositionLabel(for: rightFrame, among: all), "Right")
        XCTAssertNil(CaptureManager.spatialPositionLabel(for: mainFrame, among: [mainFrame]))

        let d1 = DisplayOption(persistentID: "a", id: 1, name: "Studio Display (Main)", width: 5120, height: 2880, isMain: true, positionLabel: "Left")
        let d2 = DisplayOption(persistentID: "b", id: 2, name: "Mirrored Virtual", width: 1920, height: 1080, isMain: false, positionLabel: "Right")
        let fallback3 = DisplayOption(persistentID: "c", id: 3, name: "Display 3", width: 1920, height: 1080, isMain: false)
        let reconciled = CaptureManager.reconcileDisplays(
            screenDisplays: [d1, d2],
            captureableIDs: [1, 3],
            fallbackDisplays: [fallback3]
        )
        XCTAssertEqual(reconciled.map(\.id), [1, 3])
        XCTAssertEqual(d1.subtitleLabel, "5120 × 2880 · Left")
    }

    @MainActor
    func testWindowFilteringSystemChromeSearchAndSorting() throws {
        XCTAssertTrue(CaptureManager.isSystemChromeBundle("com.apple.dock"))
        XCTAssertTrue(CaptureManager.isSystemChromeBundle("com.apple.controlcenter"))
        XCTAssertFalse(CaptureManager.isSystemChromeBundle("com.apple.Safari"))
        XCTAssertFalse(CaptureManager.isSystemChromeBundle(nil))

        let suite = "StreamShadowsTests-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let vm = StreamViewModel(defaults: defaults, keychain: TestKeys())

        let otherSpace = WindowOption(id: 1, bundleIdentifier: "com.valvesoftware.game", processID: 10, appName: "Alpha Game", title: "Fullscreen", width: 2560, height: 1440, isOnScreen: false)
        let onScreenB = WindowOption(id: 2, bundleIdentifier: "com.apple.Safari", processID: 11, appName: "Safari", title: "YouTube Studio", width: 1440, height: 900, isOnScreen: true)
        let onScreenA = WindowOption(id: 3, bundleIdentifier: "com.apple.dt.Xcode", processID: 12, appName: "Xcode", title: "StreamShadows", width: 1600, height: 1000, isOnScreen: true)

        vm.updateDiscoveredWindows([otherSpace, onScreenA, onScreenB])
        // On-screen windows sort before Other Space windows
        XCTAssertEqual(vm.windows.map(\.id), [2, 3, 1])
        XCTAssertTrue(onScreenB.matchesSearch("youtube"))
        XCTAssertTrue(onScreenB.matchesSearch("safari"))
        XCTAssertFalse(onScreenB.matchesSearch("xcode"))
        XCTAssertTrue(onScreenB.matchesSearch("   "))
    }

    @MainActor
    func testSelectPrimaryDisplayRecoveryAndCycleDisplay() throws {
        let suite = "StreamShadowsTests-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("missing-uuid", forKey: "preferredDisplayUUID")

        let secondary = DisplayOption(persistentID: "sec", id: 2, name: "Side Monitor", width: 1920, height: 1080, isMain: false, positionLabel: "Left")
        let main = DisplayOption(persistentID: "main", id: 1, name: "Built-in (Main)", width: 2560, height: 1600, isMain: true, positionLabel: "Right")

        let vm = StreamViewModel(defaults: defaults, keychain: TestKeys())
        vm.updateDiscoveredDisplays([secondary, main])
        // Preferred display is unplugged -> selectedDisplayID is nil until user confirms recovery
        XCTAssertNil(vm.selectedDisplayID)

        // One-click recovery picks the Main display
        vm.selectPrimaryDisplay()
        XCTAssertEqual(vm.selectedDisplayID, 1)

        // Cycling moves to the other display and wraps cleanly
        vm.cycleDisplay()
        XCTAssertEqual(vm.selectedDisplayID, 2)
        vm.cycleDisplay()
        XCTAssertEqual(vm.selectedDisplayID, 1)
    }

    @MainActor
    func testRevealMissingRecordingClearsURLAndNotifiesUser() throws {
        let suite = "StreamShadowsTests-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let vm = StreamViewModel(defaults: defaults, keychain: TestKeys())
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("missing-\(UUID()).mp4")
        vm.lastRecordingURL = missing
        vm.revealLastRecordingInFinder()
        XCTAssertNil(vm.lastRecordingURL)
        XCTAssertTrue(vm.statusBanner?.contains("could not be found") == true)
    }

    @MainActor
    func testResetMicProcessingAndClearCustomFFmpegPath() throws {
        let suite = "StreamShadowsTests-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let vm = StreamViewModel(defaults: defaults, keychain: TestKeys())
        vm.micNoiseGateThreshold = 0.08
        vm.micDelayMs = 150
        vm.resetMicProcessing()
        XCTAssertEqual(vm.micNoiseGateThreshold, 0)
        XCTAssertEqual(vm.micDelayMs, 0)

        vm.customFFmpegPath = "/nonexistent/ffmpeg"
        XCTAssertNil(vm.detectedFFmpegPath)
        vm.clearCustomFFmpegPath()
        XCTAssertEqual(vm.customFFmpegPath, "")
    }

    @MainActor
    func testScenePresetsCustomRTMPAnd1440pPresets() throws {
        let suite = "StreamShadowsTests-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let vm = StreamViewModel(defaults: defaults, keychain: TestKeys())

        XCTAssertTrue(vm.destinations.contains { $0.platform == .custom })
        XCTAssertEqual(VideoQualityPreset.p1440_60.width, 2560)
        XCTAssertEqual(VideoQualityPreset.p1440_60.height, 1440)
        XCTAssertEqual(VideoQualityPreset.p1440_60.videoBitrateKbps, 12000)

        vm.applyScene(at: 1) // Game + Cam
        XCTAssertEqual(vm.sourceMode, .screenWithCameraPiP)
        vm.pipPosition = .topLeft
        vm.pipShape = .circle
        vm.saveCurrentLayoutToScene("gameplay_cam")

        let reloaded = StreamViewModel(defaults: defaults, keychain: TestKeys())
        reloaded.applyScene(at: 1)
        XCTAssertEqual(reloaded.pipPosition, .topLeft)
        XCTAssertEqual(reloaded.pipShape, .circle)
    }
}
