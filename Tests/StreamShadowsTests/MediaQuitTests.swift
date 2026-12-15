import Foundation
import Security
import XCTest
@testable import StreamShadows

final class MediaQuitTests: XCTestCase {
    private struct EmptyKeys: StreamKeyStorage, WidgetAddressStorage {
        func loadStreamKey(for platform: StreamingPlatform) -> String { "" }
        func saveStreamKey(_ key: String, for platform: StreamingPlatform) -> OSStatus { errSecSuccess }
        func load(account: String) -> String { "" }
        func save(_ key: String, account: String) -> OSStatus { errSecSuccess }
        func delete(account: String) -> OSStatus { errSecSuccess }
    }

    @MainActor
    private func studio() throws -> StreamViewModel {
        let suite = "MediaQuit-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: suite) }
        return StreamViewModel(defaults: defaults, keychain: EmptyKeys(), serverKeychain: EmptyKeys(), browserKeychain: EmptyKeys())
    }

    @MainActor
    func testSkipStopsStalledReplayAndPreservesStagedBytes() async throws {
        let model = try studio()
        let folder = TestStorage.root.appendingPathComponent("quit-replay-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let encoder = folder.appendingPathComponent("stalled-muxer")
        let script = """
        #!/bin/sh
        for last; do :; done
        cat > "$last"
        exec sleep 8
        """
        try Data(script.utf8).write(to: encoder)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: encoder.path)
        model.recordingDirectoryPath = folder.path
        model.detectedFFmpegPath = encoder.path
        let buffer = ReplayBuffer(seconds: 10)
        let video = FLVPacket.fixture(timestamp: 0)
        let audio = FLVPacket.fixture(timestamp: 1200, keyframe: false)
        let header = Data("FLV".utf8)
        let bytes = header + video.data + audio.data
        buffer.append(video, preamble: header)
        buffer.append(audio, preamble: Data())
        model.replayBuffer = buffer
        model.saveReplay()
        let cancellation = try XCTUnwrap(model.take.replaySaveCancellation)
        defer { cancellation.forceStop() }
        let stage = try XCTUnwrap(model.replaySaveURL)
        let deadline = ContinuousClock.now + .seconds(3)
        while (try? Data(contentsOf: stage)) != bytes && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(try Data(contentsOf: stage), bytes)
        model.finalizationLimit = 30
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(100))
            model.skipFinalizationWait = true
        }
        let start = ContinuousClock.now
        await model.finishPendingMedia()
        XCTAssertLessThan(start.duration(to: .now), .seconds(3))
        XCTAssertTrue(cancellation.isCancelled)
        XCTAssertFalse(model.replaySaving)
        XCTAssertNil(model.replaySaveTask)
        XCTAssertNil(model.lastRecordingURL)
        XCTAssertEqual(try Data(contentsOf: stage), bytes)
    }

    @MainActor
    func testDeadlineBoundsNonresponsiveRecoveryWithNoRecorder() async throws {
        let model = try studio()
        model.finalizationLimit = 0.1
        let token = CommandCancellation()
        model.recoveryCancellation = token
        // Simulate a filesystem operation that does not respond to process cancellation.
        let pending = Task<Void, Never> { try? await Task.sleep(for: .seconds(8)) }
        model.recoveryTask = pending
        defer { pending.cancel() }
        let start = ContinuousClock.now
        await model.finishPendingMedia()
        XCTAssertLessThan(start.duration(to: .now), .seconds(3))
        XCTAssertTrue(token.isCancelled)
        XCTAssertTrue(model.logs.contains { $0.contains("before all media tasks finished") })
    }

    @MainActor
    func testNormalQuitLetsReplayFinishWithoutCancellation() async throws {
        let model = try studio()
        let token = CommandCancellation()
        model.take.replaySaveCancellation = token
        model.finalizationLimit = 3
        model.replaySaveTask = Task {
            try? await Task.sleep(for: .milliseconds(100))
            model.replaySaveTask = nil
        }
        await model.finishPendingMedia()
        XCTAssertNil(model.replaySaveTask)
        XCTAssertFalse(token.isCancelled)
    }
}
