import Foundation
import Security
import WebKit
import XCTest
import os
@testable import StreamShadows

/// Regression tests for the 3.2.0 lifecycle work: bounded quit, cancellable
/// recovery, update-folder cleanup, browser-layer reloads, off-main stream
/// start, stop confirmation and sleep/wake.
final class LifecycleSafetyTests: XCTestCase {
    private final class Keys: StreamKeyStorage, @unchecked Sendable {
        func loadStreamKey(for platform: StreamingPlatform) -> String { "" }
        func saveStreamKey(_ key: String, for platform: StreamingPlatform) -> OSStatus { errSecSuccess }
    }

    private func folder(_ name: String) throws -> URL {
        let url = TestStorage.root.appendingPathComponent("ss-\(name)-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    /// A stand-in muxer that never exits on its own, like FFmpeg blocked on a stalled volume.
    private func stalledEncoder(in directory: URL) throws -> URL {
        let script = directory.appendingPathComponent("stalled-encoder")
        try Data("#!/bin/sh\nexec sleep 30\n".utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        return script
    }

    @MainActor
    private func model() throws -> (StreamViewModel, UserDefaults) {
        let suite = "StreamShadowsLifecycle-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: suite) }
        return (StreamViewModel(defaults: defaults, keychain: Keys(), serverKeychain: Keys(), browserKeychain: MemoryAddresses()), defaults)
    }

    private final class MemoryAddresses: WidgetAddressStorage, @unchecked Sendable {
        func save(_ key: String, account: String) -> OSStatus { errSecSuccess }
        func load(account: String) -> String { "" }
        func delete(account: String) -> OSStatus { errSecSuccess }
    }

    // MARK: - Quit never waits without a bound

    func testRecorderFinishReturnsWhenTheMuxerStalls() async throws {
        let dir = try folder("stall")
        let recorder = LocalRecorder()
        try recorder.start(outputURL: dir.appendingPathComponent("take.mkv"), format: .mkv, preset: .p720_30,
                           encoder: .softwareX264, customFFmpegPath: stalledEncoder(in: dir).path)
        let started = Date()
        let finished = await recorder.finish(timeout: 0.5)
        XCTAssertFalse(finished, "A stalled muxer must not hold the caller")
        XCTAssertLessThan(Date().timeIntervalSince(started), 3)
        recorder.forceStop()
        let stopped = await recorder.finish(timeout: 5)
        XCTAssertTrue(stopped)
        // The unfinished take stays as a recoverable staging file or was cleaned up as empty.
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasPrefix(".streamshadows-") }
        XCTAssertLessThanOrEqual(leftovers.count, 1)
    }

    @MainActor
    func testQuitWaitHonorsQuitWithoutWaitingAndTheLimit() async throws {
        let dir = try folder("quit")
        let (vm, _) = try model()
        try vm.recorder.start(outputURL: dir.appendingPathComponent("take.mkv"), format: .mkv, preset: .p720_30,
                              encoder: .softwareX264, customFFmpegPath: stalledEncoder(in: dir).path)
        vm.finalizationLimit = 60
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(400))
            vm.skipFinalizationWait = true
        }
        var started = Date()
        let skipped = await vm.waitForRecordingToFinish()
        XCTAssertFalse(skipped)
        XCTAssertLessThan(Date().timeIntervalSince(started), 3, "Quit Without Waiting must end the wait promptly")

        vm.skipFinalizationWait = false
        vm.finalizationLimit = 0.6
        started = Date()
        let limited = await vm.waitForRecordingToFinish()
        XCTAssertFalse(limited)
        XCTAssertLessThan(Date().timeIntervalSince(started), 3, "The overall limit must end the wait")
        vm.recorder.forceStop()
        let stopped = await vm.recorder.finish(timeout: 5)
        XCTAssertTrue(stopped)
    }

    func testRecoveryCanBeCanceledAndLeavesTheOriginalUnchanged() async throws {
        let dir = try folder("recover-cancel")
        let partial = dir.appendingPathComponent(".streamshadows-\(UUID()).mkv")
        let original = Data(repeating: 7, count: 4096)
        try original.write(to: partial)
        let item = try XCTUnwrap(RecordingLibrary.scan(dir).first(where: \.partial))
        let encoder = try stalledEncoder(in: dir)
        let cancellation = CommandCancellation()
        let started = Date()
        let task = Task.detached { try RecordingLibrary.recover(item, ffmpeg: encoder.path, cancel: cancellation) }
        try await Task.sleep(for: .milliseconds(300))
        cancellation.cancel()
        do {
            _ = try await task.value
            XCTFail("A canceled recovery must not report a copy")
        } catch {
            XCTAssertTrue(error is CancellationError, "Unexpected error \(error)")
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
        XCTAssertEqual(try Data(contentsOf: partial), original)
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        XCTAssertFalse(names.contains { $0.hasPrefix(".repair-") || $0.hasPrefix("Recovered-") })
    }

    func testCanceledCommandNeverStarts() throws {
        let cancellation = CommandCancellation()
        cancellation.cancel()
        XCTAssertThrowsError(try MediaCommand.run("/bin/sleep", ["30"], cancel: cancellation)) { error in
            XCTAssertTrue(error is CancellationError)
        }
    }

    // MARK: - Updates

    func testOrphanedUpdateFoldersAreRemovedAndEverythingElseIsKept() throws {
        let dir = try folder("orphans")
        let manager = FileManager.default
        let app = dir.appendingPathComponent("StreamShadows.app")
        try manager.createDirectory(at: app.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        func staging(_ name: String, files: [String]) throws -> URL {
            let url = dir.appendingPathComponent(name)
            try manager.createDirectory(at: url, withIntermediateDirectories: true)
            for file in files {
                if file.hasSuffix(".app") {
                    try manager.createDirectory(at: url.appendingPathComponent(file), withIntermediateDirectories: true)
                } else {
                    try Data("x".utf8).write(to: url.appendingPathComponent(file))
                }
            }
            return url
        }
        let orphan = try staging(StagedUpdate.folderPrefix + UUID().uuidString, files: ["update.zip", "StreamShadows.app"])
        let empty = try staging(StagedUpdate.folderPrefix + UUID().uuidString, files: [])
        let foreign = try staging(StagedUpdate.folderPrefix + UUID().uuidString, files: ["update.zip", "notes.txt"])
        let misnamed = try staging(StagedUpdate.folderPrefix + "not-a-uuid", files: ["update.zip"])
        let active = try staging(StagedUpdate.folderPrefix + UUID().uuidString, files: ["update.zip"])
        let backup = try staging(".StreamShadows-3.1.1-\(UUID().uuidString).app", files: [])
        let linkTarget = try staging("elsewhere", files: ["update.zip"])
        let link = dir.appendingPathComponent(StagedUpdate.folderPrefix + UUID().uuidString)
        try manager.createSymbolicLink(at: link, withDestinationURL: linkTarget)

        let removed = StagedUpdate.removeOrphans(besides: app, keeping: active)
        XCTAssertEqual(Set(removed.map(\.lastPathComponent)), [orphan.lastPathComponent, empty.lastPathComponent])
        for kept in [foreign, misnamed, active, backup, linkTarget, app] {
            XCTAssertTrue(manager.fileExists(atPath: kept.path), "\(kept.lastPathComponent) must be kept")
        }
        XCTAssertNotNil(try? manager.destinationOfSymbolicLink(atPath: link.path))
        XCTAssertTrue(manager.fileExists(atPath: linkTarget.appendingPathComponent("update.zip").path))
    }

    func testDownloadCollectsInChunksAndEnforcesTheLimit() async throws {
        let payload = (0..<200_000).map { UInt8($0 % 251) }
        func stream() -> AsyncStream<UInt8> {
            AsyncStream { continuation in
                for byte in payload { continuation.yield(byte) }
                continuation.finish()
            }
        }
        let exact = try await AppRelease.collect(stream(), limit: payload.count)
        XCTAssertEqual(exact, Data(payload))
        do {
            _ = try await AppRelease.collect(stream(), limit: payload.count - 1)
            XCTFail("A body over the limit must be rejected")
        } catch {
            XCTAssertEqual(error as? UpdateIssue, .download)
        }
        let empty = try await AppRelease.collect(AsyncStream<UInt8> { $0.finish() }, limit: 10)
        XCTAssertTrue(empty.isEmpty)
    }

    // MARK: - Browser layers

    @MainActor
    func testBrowserLayerReloadsOnceAfterItsContentProcessDies() throws {
        var loads: [(WKWebView, URL?)] = []
        let source = BrowserSource { view, request in loads.append((view, request.url)) }
        var failures = 0
        let url = try XCTUnwrap(URL(string: "https://example.invalid/overlay"))
        source.start(url: url, onFailure: { failures += 1 }, image: { _ in })
        defer { source.stop() }
        let view = try XCTUnwrap(loads.first?.0)
        XCTAssertEqual(loads.count, 1)

        source.webViewWebContentProcessDidTerminate(view)
        XCTAssertEqual(loads.count, 2, "The first crash reloads the page")
        XCTAssertEqual(loads.last?.1, url)
        XCTAssertEqual(failures, 0)

        source.webViewWebContentProcessDidTerminate(view)
        XCTAssertEqual(loads.count, 2, "A second crash within a minute does not loop")
        XCTAssertEqual(failures, 1)

        // A view that is no longer current never reloads.
        source.webViewWebContentProcessDidTerminate(WKWebView())
        XCTAssertEqual(loads.count, 2)
    }

    // MARK: - A take stopped before its first frame

    /// Like FFmpeg with `-abort_on empty_output_stream`: writes a header, reads until its input closes, then fails.
    private func abortingEncoder(in directory: URL) throws -> URL {
        let script = directory.appendingPathComponent("aborting-encoder")
        try Data("#!/bin/sh\nfor destination do :; done\nprintf header > \"$destination\"\ncat > /dev/null\nexit 1\n".utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        return script
    }

    @MainActor
    private final class Alerts: StudioAlertPosting {
        var posted: [StudioAlert] = []
        func prepare() {}
        func post(_ alert: StudioAlert, sound: Bool) { posted.append(alert) }
    }

    func testStopBeforeAnyPictureDiscardsTheTakeButKeepsOneWithSound() throws {
        let dir = try folder("empty-take")
        let encoder = try abortingEncoder(in: dir)
        func staged() throws -> [URL] {
            try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
                .filter { $0.lastPathComponent.hasPrefix(".streamshadows-") }
        }
        func record(audioSeconds: Double) throws -> String? {
            let recorder = LocalRecorder()
            let finished = expectation(description: "take finished")
            let message = OSAllocatedUnfairLock<String?>(initialState: nil)
            recorder.onFinished = { url, _, error in
                XCTAssertNil(url)
                message.withLock { $0 = error }
                finished.fulfill()
            }
            try recorder.start(outputURL: dir.appendingPathComponent("take.mp4"), format: .mp4, preset: .p720_30,
                               encoder: .softwareX264, customFFmpegPath: encoder.path)
            let chunk = Data(count: Int(LiveAudioClock.chunkMs) * 48 * 2 * MemoryLayout<Int16>.size)
            // Faster than real time, but slow enough that the pending-audio limit never drops a chunk.
            for _ in 0..<Int(audioSeconds * 1000 / Double(LiveAudioClock.chunkMs)) {
                recorder.writeAudioFrame(chunk)
                Thread.sleep(forTimeInterval: 0.002)
            }
            recorder.stop()
            wait(for: [finished], timeout: 10)
            return message.withLock { $0 }
        }

        // Record, then Stop before the first picture: nothing to recover, so nothing stays behind.
        XCTAssertEqual(try record(audioSeconds: 0.1), LocalRecorder.nothingRecordedMessage)
        XCTAssertEqual(try staged(), [], "An empty take must not be listed as Interrupted")

        // Two seconds of sound are worth recovering even without a picture.
        let kept = try XCTUnwrap(try record(audioSeconds: 2.5))
        XCTAssertTrue(kept.contains("Partial file at"), kept)
        XCTAssertEqual(try staged().count, 1)
    }

    @MainActor
    func testRecordThenImmediateStopReturnsQuietlyToIdle() async throws {
        let dir = try folder("record-stop")
        let (vm, _) = try model()
        let alerts = Alerts()
        vm.alerts = alerts
        vm.sourceMode = .slate
        vm.customFFmpegPath = try abortingEncoder(in: dir).path
        vm.recordingDirectoryPath = dir.path
        vm.askRecordingLocationOnRecord = false
        vm.recordingCountdownEnabled = false
        vm.startRecording()
        XCTAssertTrue(vm.recordingState.isRecording, "\(vm.recordingState)")
        vm.stopRecording()
        let deadline = Date().addingTimeInterval(10)
        while vm.recordingState.isActive && Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(vm.recordingState, .idle, "Stopping before the first frame is not a failure")
        XCTAssertTrue(vm.statusBanner?.contains("Nothing was recorded") == true, vm.statusBanner ?? "no banner")
        XCTAssertFalse(alerts.posted.contains { if case .recordingStopped = $0 { return true }; return false },
                       "No 'stopped because of an error' notification: \(alerts.posted)")
        XCTAssertNil(vm.lastRecordingURL)
        let left = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasPrefix(".streamshadows-") }
        XCTAssertEqual(left, [])
        await vm.shutdown()
    }

    // MARK: - Stream start and stop

    @MainActor
    func testStreamStartDoesNotBlockAndCancelDuringLaunchEndsIdle() async throws {
        let dir = try folder("launch")
        let (vm, defaults) = try model()
        defaults.set(false, forKey: "autoReconnectEnabled")
        vm.autoReconnectEnabled = false
        vm.customFFmpegPath = try stalledEncoder(in: dir).path
        vm.hasScreenPermission = true
        vm.selectedDisplayID = 1
        vm.captured = CaptureReadiness(displayID: 1, hasScreenFrame: true)
        vm.updateDestination(StreamDestinationConfig(platform: .youtube, isEnabled: true,
                                                     ingestURL: "rtmp://127.0.0.1/live", streamKey: "local-test"))
        let started = Date()
        vm.startStream()
        XCTAssertLessThan(Date().timeIntervalSince(started), 0.25, "startStream must return before FFmpeg is running")
        XCTAssertEqual(vm.streamState, .starting)
        vm.stopStream()
        XCTAssertEqual(vm.streamState, .stopping)
        await vm.waitForStreamLaunch()
        let deadline = Date().addingTimeInterval(8)
        while vm.streamState != .idle && Date() < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(vm.streamState, .idle)
        await vm.shutdown()
    }

    @MainActor
    func testStopAsksOnlyForABroadcastThatHasBeenLiveForAWhile() throws {
        let (vm, defaults) = try model()
        let now = Date()
        XCTAssertFalse(vm.stopStreamNeedsConfirmation(now: now))
        vm.streamState = .starting
        XCTAssertFalse(vm.stopStreamNeedsConfirmation(now: now))
        vm.streamState = .reconnecting(attempt: 1, givesUpAt: nil)
        XCTAssertFalse(vm.stopStreamNeedsConfirmation(now: now))
        vm.streamState = .live(startedAt: now.addingTimeInterval(-3))
        XCTAssertFalse(vm.stopStreamNeedsConfirmation(now: now), "A broadcast that just started stops at once")
        vm.streamState = .live(startedAt: now.addingTimeInterval(-60))
        XCTAssertTrue(vm.stopStreamNeedsConfirmation(now: now))
        XCTAssertTrue(vm.requestStreamToggle(now: now))
        XCTAssertTrue(vm.confirmingStreamStop)
        XCTAssertTrue(vm.streamState.isLive, "Asking must not stop the stream")

        vm.confirmBeforeStopping = false
        XCTAssertFalse(vm.stopStreamNeedsConfirmation(now: now))
        XCTAssertEqual(defaults.object(forKey: "confirmBeforeStopping") as? Bool, false)
        let reloaded = StreamViewModel(defaults: defaults, keychain: Keys(), serverKeychain: Keys(), browserKeychain: MemoryAddresses())
        XCTAssertFalse(reloaded.confirmBeforeStopping)
    }

    // MARK: - Sleep and wake

    @MainActor
    func testSleepPausesARecordingAndWakeExplainsIt() throws {
        let (vm, _) = try model()
        let file = URL(fileURLWithPath: "/tmp/sample.mp4")
        vm.recordingState = .recording(startedAt: Date().addingTimeInterval(-5), fileURL: file)
        vm.handleSystemWillSleep()
        XCTAssertTrue(vm.recordingState.isPaused)
        XCTAssertNil(vm.statusBanner)
        vm.handleSystemDidWake()
        XCTAssertTrue(vm.recordingState.isPaused, "Waking must not resume recording on its own")
        XCTAssertTrue(vm.statusBanner?.contains("asleep") == true)

        // A recording the user had already paused is left alone.
        vm.statusBanner = nil
        vm.handleSystemWillSleep()
        vm.handleSystemDidWake()
        XCTAssertNil(vm.statusBanner)
    }

    @MainActor
    func testWakeGivesAReconnectingStreamItsFullBudget() throws {
        let (vm, _) = try model()
        // ReconnectWindowTests covers the restarted deadline with a controlled clock.
        vm.streamState = .reconnecting(attempt: 4, givesUpAt: nil)
        vm.handleSystemDidWake()
        XCTAssertEqual(vm.streamState, .reconnecting(attempt: 4, givesUpAt: nil))
        XCTAssertTrue(vm.statusBanner?.contains("Reconnecting") == true)
        vm.streamState = .idle
    }
}

extension LifecycleSafetyTests {
    func testMoveToTrashRefusesAChangedFileAndNeverDeletes() throws {
        let dir = TestStorage.root.appendingPathComponent("ss-trash-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("Take.mp4")
        try Data(repeating: 1, count: 2048).write(to: file)
        let item = try XCTUnwrap(RecordingLibrary.scan(dir).first)
        try Data(repeating: 2, count: 4096).write(to: file)
        // Keep both the original and the replacement on the disposable test volume.
        let destination = dir.appendingPathComponent("MovedTake.mp4")
        let move: RecordingLibrary.TrashMover = { url in
            try FileManager.default.moveItem(at: url, to: destination)
            return destination
        }
        XCTAssertThrowsError(try RecordingLibrary.moveToTrash(item, using: move), "A file that changed since listing must not move")
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        let current = try XCTUnwrap(RecordingLibrary.scan(dir).first)
        let trashed = try XCTUnwrap(RecordingLibrary.moveToTrash(current, using: move))
        XCTAssertEqual(trashed, destination)
        XCTAssertEqual(try Data(contentsOf: trashed), Data(repeating: 2, count: 4096))
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: trashed.path), "The fixture must retain the moved take")
    }
}
