import XCTest
import Security
@testable import StreamShadows

private final class TestKeys: StreamKeyStorage, @unchecked Sendable {
    private let lock = NSLock()
    private var keys: [StreamingPlatform: String] = [:]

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
    func testExplicitDeviceThenSystemDefaultThenConnectedFallback() {
        let devices = [CaptureDeviceOption(id: "wireless", name: "Phone"), CaptureDeviceOption(id: "usb", name: "USB")]
        XCTAssertEqual(StreamViewModel.availableDevice(devices, preferred: nil, systemDefault: "usb"), "usb")
        XCTAssertEqual(StreamViewModel.availableDevice(devices, preferred: "wireless", systemDefault: "usb"), "wireless")
        XCTAssertEqual(StreamViewModel.availableDevice(devices, preferred: "unplugged", systemDefault: "usb"), "usb")
        XCTAssertNil(StreamViewModel.availableDevice([], preferred: "usb", systemDefault: nil))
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
        vm.updateDestination(StreamDestinationConfig(platform: .youtube, isEnabled: true,
                             ingestURL: "rtmp://127.0.0.1/live", streamKey: "test"))
        vm.startStream()
        let deadline = ContinuousClock.now + .seconds(1)
        while vm.streamState == .starting && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(vm.streamState, .reconnecting(attempt: 1, maxAttempts: 5))
        vm.stopStream()
        XCTAssertEqual(vm.streamState, .idle)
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
        XCTAssertEqual(value("-framerate"), "60")
        XCTAssertEqual(RTMPStreamer.failedOutputIndex("[tee] Slave muxer #2 failed: Connection reset"), 2)
    }
}
