import XCTest
import Security
import Combine
@testable import StreamShadows

final class TestKeys: StreamKeyStorage, @unchecked Sendable {
    private let lock = NSLock()
    let writeStatus: OSStatus

    init(writeStatus: OSStatus = errSecSuccess) { self.writeStatus = writeStatus }

    private var keys: [StreamingPlatform: String] = [:]

    func loadStreamKey(for platform: StreamingPlatform) -> String {
        lock.withLock { keys[platform] ?? "" }
    }

    func saveStreamKey(_ key: String, for platform: StreamingPlatform) -> OSStatus {
        guard writeStatus == errSecSuccess else { return writeStatus }
        lock.withLock { keys[platform] = key }
        return errSecSuccess
    }
}

final class TestWidgetStore: WidgetAddressStorage, @unchecked Sendable {
    private let lock = NSLock()
    private var addresses: [String: String] = [:]
    func load(account: String) -> String { lock.withLock { addresses[account] ?? "" } }
    func save(_ key: String, account: String) -> OSStatus {
        lock.withLock { addresses[account] = key }
        return errSecSuccess
    }
    func delete(account: String) -> OSStatus {
        lock.withLock { addresses[account] = nil }
        return errSecSuccess
    }
}

final class WorkflowTests: XCTestCase {
    @MainActor
    func testWidgetAddressSurvivesSceneCopyAndLeavesKeychainAfterLastUse() throws {
        let suite = "StreamShadowsWidgets-\(UUID())"
        let defaults = TestStorage.makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let widgets = TestWidgetStore()
        let model = StreamViewModel(defaults: defaults, keychain: TestKeys(), serverKeychain: TestKeys(), browserKeychain: widgets)
        let layer = StudioLayer(kind: .browser, content: "", visible: false)
        let id = layer.id.uuidString, address = "https://widget.invalid/secret"
        XCTAssertEqual(widgets.save(address, account: id), errSecSuccess)
        model.layers = [layer]
        model.saveCurrentLayoutToScene("gameplay")
        model.addScene("Copy")
        let data = try XCTUnwrap(defaults.data(forKey: "scenePresets"))
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("widget.invalid"))
        model.layers = []
        model.saveCurrentLayoutToScene("gameplay")
        XCTAssertEqual(widgets.load(account: id), address)
        model.scenes.removeAll { $0.name == "Copy" }
        model.persistScenes()
        XCTAssertEqual(widgets.load(account: id), "")
    }

    @MainActor
    func testLibraryHidesReplayUntilTheSaveFinishes() async throws {
        let folder = TestStorage.root.appendingPathComponent(UUID().uuidString)
        let suite = "StreamShadowsActiveSave-\(UUID())"
        let defaults = TestStorage.makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let model = StreamViewModel(defaults: defaults, keychain: TestKeys(), serverKeychain: TestKeys(), browserKeychain: TestWidgetStore())
        let alias = folder.appendingPathComponent("same-folder")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: folder)
        model.recordingDirectoryPath = folder.path
        let stage = ReplayBuffer.Clip.stagingURL(in: alias, id: UUID())
        model.replaySaveURL = stage
        try Data([1, 2, 3]).write(to: stage)
        let whileSaving = try await model.libraryItems()
        XCTAssertTrue(whileSaving.isEmpty)
        model.replaySaveURL = nil
        let afterInterruption = try await model.libraryItems()
        XCTAssertEqual(afterInterruption.map { $0.url.lastPathComponent }, [stage.lastPathComponent])
    }

    func testConnectionHistoryRetainsBriefQueueSpikesAndExpiresOldBars() {
        var history = UplinkHistory()
        var stats = StreamTelemetry(fps: "30", bitrate: "6000kbits/s", speed: "1x", framesSent: 300)
        history.record(stats, second: 100)
        XCTAssertTrue(history.samples.isEmpty)
        XCTAssertNil(history.peakPace)
        stats.sendPace = 1.49
        XCTAssertEqual(stats.healthLevel(targetBitrateKbps: 6000, hasFailedDestination: false), .poor)
        stats.socketBacklogMs = 4
        stats.peakBacklogMs = 220
        history.record(stats, second: 101)
        stats.sendPace = 1.01
        XCTAssertEqual(stats.healthLevel(targetBitrateKbps: 6000, hasFailedDestination: false), .fair)
        stats.peakBacklogMs = 8
        history.record(stats, second: 101)
        XCTAssertEqual(history.samples.map(\.backlogMs), [220])
        XCTAssertEqual(stats.healthLevel(targetBitrateKbps: 6000, hasFailedDestination: false), .excellent)
        for second in 102...161 { history.record(stats, second: second) }
        XCTAssertEqual(history.samples.count, 60)
        XCTAssertEqual(history.samples.first?.second, 102)
        XCTAssertEqual(history.peakBacklogMs, 220)
        XCTAssertEqual(history.peakPace, 1.49)
        history.record(StreamTelemetry(), second: 250)
        XCTAssertTrue(history.samples.isEmpty)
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
    func testMutesSurviveRelaunchAndSlateRestartsSilent() throws {
        let suite = "StreamShadowsMutes-\(UUID())"
        let defaults = TestStorage.makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = StreamViewModel(defaults: defaults, keychain: TestKeys(), serverKeychain: TestKeys(), browserKeychain: TestWidgetStore())
        XCTAssertFalse(first.masterMuted || first.micAudioMuted || first.systemAudioMuted)
        first.systemAudioMuted = true
        first.micAudioMuted = true
        first.masterMuted = true
        let second = StreamViewModel(defaults: defaults, keychain: TestKeys(), serverKeychain: TestKeys(), browserKeychain: TestWidgetStore())
        XCTAssertTrue(second.systemAudioMuted && second.micAudioMuted && second.masterMuted)
        XCTAssertFalse(second.mixMonitoringEnabled || second.micMonitoringEnabled)
        second.masterMuted = false
        second.applyScene(at: 3)
        second.micAudioMuted = false
        let slate = StreamViewModel(defaults: defaults, keychain: TestKeys(), serverKeychain: TestKeys(), browserKeychain: TestWidgetStore())
        XCTAssertEqual(slate.sourceMode, .slate)
        XCTAssertFalse(slate.masterMuted)
        XCTAssertTrue(slate.micAudioMuted && slate.systemAudioMuted)
        XCTAssertFalse(slate.shouldCaptureMicrophone, "A muted title card needs no microphone session")
        slate.micAudioMuted = false
        XCTAssertTrue(slate.shouldCaptureMicrophone, "Live narration on a slate remains available")
        slate.micAudioMuted = true
        XCTAssertFalse(slate.shouldCaptureMicrophone)
        slate.sourceMode = .screenOnly
        XCTAssertTrue(slate.shouldCaptureMicrophone, "A regular production scene keeps its input warm")
        slate.micAudioEnabled = false
        slate.micAudioMuted = false
        XCTAssertFalse(slate.shouldCaptureMicrophone)
    }

    @MainActor
    func testMigrationKeepsLegacySceneEditsAndOnlyAddsSlatesOnce() throws {
        let suite = "StreamShadowsScenes-\(UUID())"
        let defaults = TestStorage.makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let legacy = """
        [{"id":"gameplay","name":"Tournament","symbolName":"gamecontroller.fill",
          "sourceMode":"screen_only","screenTargetMode":"window","pipPosition":"top_left",
          "pipSize":"small","pipShape":"circle","mirrorCamera":false,
          "systemAudioMuted":false,"micAudioMuted":true}]
        """
        defaults.set(Data(legacy.utf8), forKey: "scenePresets")
        let model = StreamViewModel(defaults: defaults, keychain: TestKeys(), serverKeychain: TestKeys(), browserKeychain: TestWidgetStore())
        XCTAssertEqual(model.scenes.map(\.id), ["gameplay", "starting", "break"])
        XCTAssertEqual(model.scenes.first?.name, "Tournament")
        model.applyScene(at: 0)
        XCTAssertEqual(model.pipShape, .circle)
        XCTAssertEqual(model.screenTargetMode, .window)
        XCTAssertTrue(model.micAudioMuted)
        model.scenes.removeLast()
        model.persistScenes()
        let reopened = StreamViewModel(defaults: defaults, keychain: TestKeys(), serverKeychain: TestKeys(), browserKeychain: TestWidgetStore())
        XCTAssertEqual(reopened.scenes.map(\.id), ["gameplay", "starting"])
        XCTAssertEqual(reopened.activeSceneID, "gameplay")
        XCTAssertTrue(reopened.micAudioMuted)
        XCTAssertFalse(reopened.systemAudioMuted)
    }

    @MainActor
    func testFaderDragOnlyPersistsTheChangedGain() throws {
        let suite = "StreamShadowsTests-\(UUID())"
        let defaults = TestStorage.makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let vm = StreamViewModel(defaults: defaults, keychain: TestKeys(), serverKeychain: TestKeys(), browserKeychain: TestWidgetStore())
        let start = ContinuousClock.now
        for tick in 0..<600 {
            vm.masterVolume = Float(tick % 150) / 100
        }
        print("FADER 600 updates in \(start.duration(to: .now))")
        XCTAssertEqual(defaults.float(forKey: "masterVolume"), 1.49, accuracy: 0.0001)
        XCTAssertNil(defaults.object(forKey: "dest_url_youtube"))
        XCTAssertNil(defaults.object(forKey: "micAudioVolume"))
    }

    @MainActor
    func testLegacyPrivateServerMigrationAndRemoval() throws {
        let suite = "StreamShadowsTests-\(UUID())"
        let defaults = TestStorage.makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let server = "rtmps://fixture:example@localhost/live?token=sample%2Ftoken"
        defaults.set(server, forKey: "dest_url_custom")
        let keys = TestKeys()
        let locked = TestKeys(writeStatus: errSecInteractionNotAllowed)
        let failedMigration = StreamViewModel(defaults: defaults, keychain: keys, serverKeychain: locked, browserKeychain: TestWidgetStore())
        XCTAssertEqual(defaults.string(forKey: "dest_url_custom"), server, "Retain legacy data until the protected write succeeds")
        XCTAssertNotNil(failedMigration.statusBanner)

        let servers = TestKeys()
        let vm = StreamViewModel(defaults: defaults, keychain: keys, serverKeychain: servers, browserKeychain: TestWidgetStore())
        XCTAssertEqual(servers.loadStreamKey(for: .custom), server)
        XCTAssertFalse(defaults.string(forKey: "dest_url_custom")?.contains("token") == true)
        let reopened = StreamViewModel(defaults: defaults, keychain: keys, serverKeychain: servers, browserKeychain: TestWidgetStore())
        let dest = try XCTUnwrap(reopened.destinations.first { $0.platform == .custom })
        XCTAssertEqual(dest.ingestURL, server)
        let message = RTMPStreamer.redactSecrets(in: "example sample/token sample%2Ftoken", secrets: dest.urlSecretsToRedact)
        XCTAssertFalse(message.contains("example"))
        XCTAssertFalse(message.contains("sample"))
        var draft = dest
        draft.ingestURL = "rtmps://fixture:partial-password"
        vm.updateDestination(draft)
        vm.flushPendingDestinationSaves()
        XCTAssertEqual(servers.loadStreamKey(for: .custom), draft.ingestURL)
        XCTAssertFalse(defaults.string(forKey: "dest_url_custom")?.contains("partial") == true)
        vm.removeDestination(.custom)
        XCTAssertEqual(servers.loadStreamKey(for: .custom), "")
        XCTAssertNil(defaults.object(forKey: "dest_url_custom"))
    }

    /// Services such as YouTube reuse one persistent key, and some paste it into the server
    /// address. Any custom address can carry it, so none may stay in the preferences file.
    @MainActor
    func testServerAddressWithEmbeddedKeyLeavesPreferences() throws {
        let suite = "StreamShadowsTests-\(UUID())"
        let defaults = TestStorage.makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let server = "rtmp://a.rtmp.example.com/live2/abcd-efgh-ijkl-mnop"
        defaults.set(server, forKey: "dest_url_youtube")
        let keys = TestKeys()
        let servers = TestKeys()
        _ = StreamViewModel(defaults: defaults, keychain: keys, serverKeychain: servers, browserKeychain: TestWidgetStore())
        XCTAssertEqual(servers.loadStreamKey(for: .youtube), server)
        XCTAssertFalse(defaults.string(forKey: "dest_url_youtube")?.contains("abcd") == true)

        let reopened = StreamViewModel(defaults: defaults, keychain: keys, serverKeychain: servers, browserKeychain: TestWidgetStore())
        var dest = try XCTUnwrap(reopened.destinations.first { $0.platform == .youtube })
        XCTAssertEqual(dest.ingestURL, server)
        reopened.appendLog("Connecting to \(server)/extra")
        XCTAssertFalse(reopened.logs.joined().contains("abcd-efgh"))

        dest.ingestURL = "rtmp://b.example.net/app/qrst-uvwx"
        reopened.updateDestination(dest)
        reopened.flushPendingDestinationSaves()
        XCTAssertEqual(servers.loadStreamKey(for: .youtube), dest.ingestURL)
        XCTAssertFalse(defaults.string(forKey: "dest_url_youtube")?.contains("qrst") == true)

        reopened.resetIngestURL(for: .youtube)
        reopened.flushPendingDestinationSaves()
        XCTAssertEqual(defaults.string(forKey: "dest_url_youtube"), StreamingPlatform.youtube.defaultIngestURL)
        XCTAssertEqual(servers.loadStreamKey(for: .youtube), "")
    }

    @MainActor
    func testResetAfterInterruptedServerSaveClearsUnmarkedKeychainEntry() throws {
        let suite = "ResetServer-\(UUID())"
        let defaults = TestStorage.makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "dest_pending_server_youtube")
        let servers = TestKeys()
        _ = servers.saveStreamKey("rtmps://fixture.invalid/live", for: .youtube)
        let vm = StreamViewModel(defaults: defaults, keychain: TestKeys(), serverKeychain: servers, browserKeychain: TestWidgetStore())
        XCTAssertEqual(vm.destinations.first { $0.platform == .youtube }?.ingestURL, "")
        vm.resetIngestURL(for: .youtube)
        vm.flushPendingDestinationSaves()
        XCTAssertEqual(servers.loadStreamKey(for: .youtube), "")
        XCTAssertFalse(defaults.bool(forKey: "dest_pending_server_youtube"))
    }

    @MainActor
    func testInterruptedDestinationEditNeverRestoresAMixedPair() throws {
        for failServer in [true, false] {
            let suite = "DestinationEdit-\(UUID())"
            let defaults = TestStorage.makeDefaults()
            defer { defaults.removePersistentDomain(forName: suite) }
            let keys = TestKeys(), servers = TestKeys()
            let old = StreamDestinationConfig(platform: .custom, isEnabled: true,
                                              ingestURL: "rtmps://old.invalid/live", streamKey: "old-fixture")
            let new = StreamDestinationConfig(platform: .custom, isEnabled: true,
                                              ingestURL: "rtmps://new.invalid/live", streamKey: "new-fixture")
            let seed = StreamViewModel(defaults: defaults, keychain: keys, serverKeychain: servers, browserKeychain: TestWidgetStore())
            seed.updateDestination(old)
            seed.flushPendingDestinationSaves()
            let locked = TestKeys(writeStatus: errSecInteractionNotAllowed)
            let editing = StreamViewModel(defaults: defaults, keychain: failServer ? keys : locked,
                                          serverKeychain: failServer ? locked : servers, browserKeychain: TestWidgetStore())
            editing.updateDestination(new)
            func restored() -> StreamViewModel {
                StreamViewModel(defaults: defaults, keychain: keys, serverKeychain: servers, browserKeychain: TestWidgetStore())
            }
            XCTAssertTrue(restored().readyDestinations.isEmpty, "Interrupted during debounce")
            editing.flushPendingDestinationSaves()
            let reopened = restored()
            XCTAssertTrue(reopened.readyDestinations.isEmpty)
            XCTAssertNotNil(reopened.statusBanner)
            let item = try XCTUnwrap(reopened.destinations.first { $0.platform == .custom })
            XCTAssertEqual(item.ingestURL, failServer ? "" : new.ingestURL)
            XCTAssertEqual(item.streamKey, failServer ? new.streamKey : "")
            reopened.updateDestination(new)
            reopened.flushPendingDestinationSaves()
            XCTAssertEqual(restored().readyDestinations, [new])
            let prefs = String(describing: defaults.persistentDomain(forName: suite))
            XCTAssertFalse(prefs.contains("new.invalid") || prefs.contains("new-fixture"))
        }
    }

    @MainActor
    func testFailedDestinationRemovalKeepsDisabledCardForRetry() throws {
        let suite = "StreamShadowsTests-\(UUID())"
        let defaults = TestStorage.makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "dest_enabled_youtube")
        let vm = StreamViewModel(defaults: defaults, keychain: TestKeys(writeStatus: errSecInteractionNotAllowed), serverKeychain: TestKeys(), browserKeychain: TestWidgetStore())
        vm.removeDestination(.youtube)
        XCTAssertTrue(vm.visiblePlatforms.contains(.youtube))
        XCTAssertFalse(defaults.bool(forKey: "dest_enabled_youtube"))
        XCTAssertNotNil(vm.statusBanner)
    }

    @MainActor
    func testMixerRestoresFiniteValuesWithinControlRanges() throws {
        let suite = "StreamShadowsTests-\(UUID())"
        let defaults = TestStorage.makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(3, forKey: "systemAudioVolume")
        defaults.set(-2, forKey: "micAudioVolume")
        defaults.set("nan", forKey: "masterVolume")
        defaults.set(0.7, forKey: "micNoiseGateThreshold")
        defaults.set(Double.greatestFiniteMagnitude, forKey: "micDelayMs")
        let vm = StreamViewModel(defaults: defaults, keychain: TestKeys(), serverKeychain: TestKeys(), browserKeychain: TestWidgetStore())
        XCTAssertEqual(vm.systemAudioVolume, 1.5)
        XCTAssertEqual(vm.micAudioVolume, 0)
        XCTAssertEqual(vm.masterVolume, 1)
        XCTAssertEqual(vm.micNoiseGateThreshold, 0.15)
        XCTAssertEqual(vm.micDelayMs, 300)

        defaults.set("1.25", forKey: "micAudioVolume")
        defaults.set("inf", forKey: "micDelayMs")
        let legacy = StreamViewModel(defaults: defaults, keychain: TestKeys(), serverKeychain: TestKeys(), browserKeychain: TestWidgetStore())
        XCTAssertEqual(legacy.micAudioVolume, 1.25)
        XCTAssertEqual(legacy.micDelayMs, 0)
    }

    @MainActor
    func testRestoreSettingsAndSaveKeyWhileEditingAnotherField() async throws {
        let suite = "StreamShadowsTests-\(UUID())"
        let defaults = TestStorage.makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("camera_only", forKey: "sourceMode")
        defaults.set(false, forKey: "micAudioEnabled")
        defaults.set("1080p60", forKey: "qualityPreset")
        defaults.set("mkv", forKey: "recordingFormat")
        defaults.set(180, forKey: "micDelayMs")
        defaults.set(false, forKey: "autoReconnectEnabled")
        let keys = TestKeys()
        let vm = StreamViewModel(defaults: defaults, keychain: keys, serverKeychain: TestKeys(), browserKeychain: TestWidgetStore())
        XCTAssertEqual(vm.sourceMode, .cameraOnly)
        XCTAssertFalse(vm.micAudioEnabled)
        XCTAssertEqual(vm.qualityPreset, .p1080_60)
        XCTAssertEqual(vm.recordingFormat, .mkv)
        XCTAssertFalse(vm.highQualityRecording)
        vm.highQualityRecording = true
        XCTAssertTrue(StreamViewModel(defaults: defaults, keychain: keys, serverKeychain: TestKeys(), browserKeychain: TestWidgetStore()).highQualityRecording)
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
        let defaults = TestStorage.makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let folder = TestStorage.root.appendingPathComponent(suite)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let executable = folder.appendingPathComponent("fail")
        try Data("#!/bin/sh\necho 'Connection refused' >&2\nexit 1\n".utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        defaults.set(executable.path, forKey: "customFFmpegPath")
        defaults.set(false, forKey: "askRecordingLocationOnRecord")
        defaults.set(true, forKey: "recordingCountdownEnabled")
        defaults.set(folder.path, forKey: "recordingDirectoryPath")
        let servers = TestKeys()
        let vm = StreamViewModel(defaults: defaults, keychain: TestKeys(), serverKeychain: servers, browserKeychain: TestWidgetStore())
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
        XCTAssertEqual(servers.loadStreamKey(for: .youtube), "rtmp://127.0.0.1/live")
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            if case .reconnecting(let attempt, _) = vm.streamState, attempt == 2 { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        guard case .reconnecting(2, let deadline) = vm.streamState else {
            return XCTFail("Expected a second reconnect attempt, got \(vm.streamState)")
        }
        let window = try XCTUnwrap(deadline).timeIntervalSinceNow
        XCTAssertGreaterThan(window, 280, "The default window is five minutes, not five attempts")
        XCTAssertLessThanOrEqual(window, 300)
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
        let defaults = TestStorage.makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("/usr/bin/true", forKey: "customFFmpegPath")
        let vm = StreamViewModel(defaults: defaults, keychain: TestKeys(), serverKeychain: TestKeys(), browserKeychain: TestWidgetStore())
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
        guard case .reconnecting(1, _) = vm.streamState else {
            return XCTFail("Expected a reconnect, got \(vm.streamState)")
        }
        vm.stopStream()
        XCTAssertEqual(vm.streamState, .idle)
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
        let defaults = TestStorage.makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("window", forKey: "screenTargetMode")
        let keys = TestKeys()
        let vm = StreamViewModel(defaults: defaults, keychain: keys, serverKeychain: TestKeys(), browserKeychain: TestWidgetStore())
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

        let restored = StreamViewModel(defaults: defaults, keychain: keys, serverKeychain: TestKeys(), browserKeychain: TestWidgetStore())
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
        let defaults = TestStorage.makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let main = DisplayOption(persistentID: "main", id: 1, name: "Monitor", width: 1920, height: 1080)
        var game = DisplayOption(persistentID: "game", id: 2, name: "Monitor", width: 1920, height: 1080)
        let vm = StreamViewModel(defaults: defaults, keychain: TestKeys(), serverKeychain: TestKeys(), browserKeychain: TestWidgetStore())
        vm.updateDiscoveredDisplays([main, game])
        vm.selectDisplay(game.id)
        let reopened = StreamViewModel(defaults: defaults, keychain: TestKeys(), serverKeychain: TestKeys(), browserKeychain: TestWidgetStore())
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
        let defaults = TestStorage.makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("/usr/bin/true", forKey: "customFFmpegPath")
        let vm = StreamViewModel(defaults: defaults, keychain: TestKeys(), serverKeychain: TestKeys(), browserKeychain: TestWidgetStore())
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
        vm.selectedCameraID = "replacement"
        XCTAssertFalse(vm.canStartStream, "The previous device's frame cannot ready a new selection")
    }

    @MainActor
    func testReselectingFrozenDisplayOrWindowRequiresAFreshFrame() throws {
        let suite = "StreamShadowsTests-\(UUID())"
        let defaults = TestStorage.makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let vm = StreamViewModel(defaults: defaults, keychain: TestKeys(), serverKeychain: TestKeys(), browserKeychain: TestWidgetStore())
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
        let defaults = TestStorage.makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let vm = StreamViewModel(defaults: defaults, keychain: TestKeys(), serverKeychain: TestKeys(), browserKeychain: TestWidgetStore())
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
        let defaults = TestStorage.makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let vm = StreamViewModel(defaults: defaults, keychain: TestKeys(), serverKeychain: TestKeys(), browserKeychain: TestWidgetStore())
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
                                                     encoder: .hardwareVideoToolbox, destinationURLs: ["rtmp://127.0.0.1/live/test"],
                                                     platforms: [.x], useNativeVideoToolbox: false)
        func value(_ flag: String) -> String? { args.firstIndex(of: flag).map { args[$0 + 1] } }
        XCTAssertNil(value("-r"))
        XCTAssertEqual(value("-fps_mode"), "vfr")
        XCTAssertEqual(value("-b:a"), "128k")
        XCTAssertEqual(value("-g"), "90")
        XCTAssertEqual(value("-framerate"), "30")

        let nativeArgs = RTMPStreamer.buildFFmpegArguments(videoPipePath: "v", audioPipePath: "a", preset: .p1080_60,
                                                           encoder: .hardwareVideoToolbox, destinationURLs: ["rtmp://127.0.0.1/live/test"],
                                                           platforms: [.x])
        XCTAssertEqual(nativeArgs.firstIndex(of: "-b:a").map { nativeArgs[$0 + 1] }, "128k")
        XCTAssertEqual(PublishingProfile(preset: .p1080_60, platforms: [.x], latencyMode: .ultraLow).keyframeSeconds, 3)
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
        let defaults = TestStorage.makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let vm = StreamViewModel(defaults: defaults, keychain: TestKeys(), serverKeychain: TestKeys(), browserKeychain: TestWidgetStore())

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
        let defaults = TestStorage.makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("missing-uuid", forKey: "preferredDisplayUUID")

        let secondary = DisplayOption(persistentID: "sec", id: 2, name: "Side Monitor", width: 1920, height: 1080, isMain: false, positionLabel: "Left")
        let main = DisplayOption(persistentID: "main", id: 1, name: "Built-in (Main)", width: 2560, height: 1600, isMain: true, positionLabel: "Right")

        let vm = StreamViewModel(defaults: defaults, keychain: TestKeys(), serverKeychain: TestKeys(), browserKeychain: TestWidgetStore())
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
        let defaults = TestStorage.makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let vm = StreamViewModel(defaults: defaults, keychain: TestKeys(), serverKeychain: TestKeys(), browserKeychain: TestWidgetStore())
        let missing = TestStorage.root.appendingPathComponent("missing-\(UUID()).mp4")
        vm.lastRecordingURL = missing
        vm.revealLastRecordingInFinder()
        XCTAssertNil(vm.lastRecordingURL)
        XCTAssertTrue(vm.statusBanner?.contains("could not be found") == true)
    }

    @MainActor
    func testResetMicProcessingAndClearCustomFFmpegPath() throws {
        let suite = "StreamShadowsTests-\(UUID())"
        let defaults = TestStorage.makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let vm = StreamViewModel(defaults: defaults, keychain: TestKeys(), serverKeychain: TestKeys(), browserKeychain: TestWidgetStore())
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
    func testScheduledVerticalRecordingAndReplayTogetherOnMutedSlates() async throws {
        let suite = "StreamShadowsScheduled-\(UUID())"
        let defaults = TestStorage.makeDefaults()
        let folder = TestStorage.root.appendingPathComponent(suite, isDirectory: true)
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: folder) }
        let model = StreamViewModel(defaults: defaults, keychain: TestKeys(), serverKeychain: TestKeys(), browserKeychain: TestWidgetStore())
        guard let binary = model.detectedFFmpegPath else { throw XCTSkip("FFmpeg required") }
        model.sourceMode = .slate
        XCTAssertTrue(model.micAudioMuted && model.systemAudioMuted)
        model.applyScene(at: 3)
        XCTAssertNil(model.captureSetupIssue)
        model.qualityPreset = .vertical720
        model.encoderPreference = .softwareX264
        model.recordingFormat = .mov
        model.separateAudio = true
        model.askRecordingLocationOnRecord = true
        model.recordingCountdownEnabled = true
        model.recordingDirectoryPath = folder.path
        model.startMediaPipeline()
        do {
            model.toggleReplay()
            XCTAssertTrue(model.replayActive)
            let now = Date()
            model.armSchedule(start: now.addingTimeInterval(0.5), end: now.addingTimeInterval(5.2))
            let deadline = now.addingTimeInterval(14)
            while !model.recordingState.isRecording && model.schedule != nil && Date() < deadline {
                try await Task.sleep(for: .milliseconds(50))
            }
            XCTAssertTrue(model.recordingState.isRecording, model.statusBanner ?? "Schedule failed")
            XCTAssertEqual(model.schedule?.running, true)
            try await Task.sleep(for: .milliseconds(1400))
            model.togglePauseRecording()
            XCTAssertTrue(model.recordingState.isPaused)
            model.applyScene(at: 4)
            XCTAssertTrue(model.micAudioMuted && model.systemAudioMuted)
            try await Task.sleep(for: .milliseconds(300))
            model.togglePauseRecording()
            model.saveReplay()
            await model.replaySaveTask?.value
            XCTAssertTrue(model.replayActive)
            while (model.recordingState.isActive || model.schedule != nil) && Date() < deadline {
                try await Task.sleep(for: .milliseconds(50))
            }
            XCTAssertNil(model.schedule)
            XCTAssertEqual(model.recordingState, .idle)
            let items = try await model.libraryItems()
            XCTAssertEqual(items.count, 2, model.statusBanner ?? "Expected recording and replay")
            XCTAssertFalse(items.contains(where: \.partial))
            XCTAssertEqual(Set(items.map { $0.url.pathExtension }), ["mov", "mp4"])
            for item in items {
                let args = ["-v", "error", "-abort_on", "empty_output+empty_output_stream",
                            "-i", item.url.path, "-map", "0:v:0", "-map", "0:a:0"]
                    + (item.url.pathExtension == "mov" ? ["-map", "0:a:1", "-map", "0:a:2"] : [])
                    + ["-t", "1", "-f", "null", "-"]
                try await Task.detached { try MediaCommand.run(binary, args) }.value
            }
        } catch {
            await model.shutdown()
            throw error
        }
        await model.shutdown()
        XCTAssertTrue(model.shuttingDown)
    }

    @MainActor
    func testProfileAppliesOnlyWhileIdleAndDoesNotDuplicateKeychainMaterial() throws {
        let suite = "StreamShadowsTests-\(UUID())"
        let defaults = TestStorage.makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let keys = TestKeys()
        let model = StreamViewModel(defaults: defaults, keychain: keys, serverKeychain: TestKeys(), browserKeychain: TestWidgetStore())
        model.updateDestination(.init(platform: .youtube, isEnabled: true, ingestURL: "rtmps://example.invalid/xyz",
                                      streamKey: "fixture-secret"))
        model.applyScene(at: 3)
        model.qualityPreset = .vertical1080
        model.separateAudio = true
        model.saveProfile(named: "Mobile")
        let data = try XCTUnwrap(defaults.data(forKey: "profiles"))
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("fixture-secret"))
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("example.invalid"))
        let restored = StreamViewModel(defaults: defaults, keychain: keys, serverKeychain: TestKeys(), browserKeychain: TestWidgetStore())
        let profile = try XCTUnwrap(restored.profiles.first)
        restored.qualityPreset = .p720_30
        restored.replayActive = true
        restored.applyProfile(profile)
        XCTAssertEqual(restored.qualityPreset, .p720_30)
        restored.replayActive = false
        restored.applyProfile(profile)
        XCTAssertEqual(restored.qualityPreset, .vertical1080)
        XCTAssertTrue(restored.separateAudio)
        XCTAssertEqual(restored.sourceMode, .slate)
        XCTAssertTrue(restored.preflight.contains { $0.label == "Destinations" && $0.result == .blocked })
    }

    @MainActor
    func testScenePresetsCustomRTMPAnd1440pPresets() throws {
        let suite = "StreamShadowsTests-\(UUID())"
        let defaults = TestStorage.makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let vm = StreamViewModel(defaults: defaults, keychain: TestKeys(), serverKeychain: TestKeys(), browserKeychain: TestWidgetStore())

        XCTAssertTrue(vm.destinations.contains { $0.platform == .custom })
        XCTAssertEqual(VideoQualityPreset.p1440_60.width, 2560)
        XCTAssertEqual(VideoQualityPreset.p1440_60.height, 1440)
        XCTAssertEqual(VideoQualityPreset.p1440_60.videoBitrateKbps, 12000)

        vm.applyScene(at: 1) // Game + Cam
        XCTAssertEqual(vm.sourceMode, .screenWithCameraPiP)
        vm.pipPosition = .topLeft
        vm.pipShape = .circle
        vm.saveCurrentLayoutToScene("gameplay_cam")

        let reloaded = StreamViewModel(defaults: defaults, keychain: TestKeys(), serverKeychain: TestKeys(), browserKeychain: TestWidgetStore())
        reloaded.applyScene(at: 1)
        XCTAssertEqual(reloaded.pipPosition, .topLeft)
        XCTAssertEqual(reloaded.pipShape, .circle)
    }
}

final class FramePressureTests: XCTestCase {
    func testGuidanceSeparatesEncoderAndSendPressure() {
        XCTAssertNil(FramePressure((0, 0, 0)).guidance)
        XCTAssertNil(FramePressure((7, 0, 0)).guidance)
        XCTAssertEqual(FramePressure((1, 2, 3)).total, 6)
        XCTAssertTrue(FramePressure((0, 3, 0)).guidance?.contains("frame rate") == true)
        XCTAssertTrue(FramePressure((0, 0, 3)).guidance?.contains("upload") == true)
        let both = FramePressure((0, 2, 3)).guidance
        XCTAssertTrue(both?.contains("frame rate") == true && both?.contains("upload") == true)
    }
}
