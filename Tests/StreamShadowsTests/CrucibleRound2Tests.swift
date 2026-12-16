import XCTest
import Darwin
import Network
import os
@testable import StreamShadows

final class CrucibleRound2Tests: XCTestCase {
    /// R2-D2 (R1 O2): Unit test verifying initial failure vs mid-stream drop vs TLS failure wording.
    func testPublishingConnectionFailureMessageDistinguishesInitialConnectFromMidStreamDrop() {
        let reset = NWError.posix(.ECONNRESET)
        let initial = PublishingConnection.failureMessage(for: reset, wasConnected: false)
        XCTAssertTrue(initial.contains("Could not connect to the ingest server"), initial)

        let midStream = PublishingConnection.failureMessage(for: reset, wasConnected: true)
        XCTAssertTrue(midStream.contains("Lost connection to the ingest server"), midStream)
        XCTAssertFalse(midStream.contains("Could not connect"), midStream)

        let tls = NWError.tls(errSSLProtocol)
        let tlsInitial = PublishingConnection.failureMessage(for: tls, wasConnected: false)
        let tlsMid = PublishingConnection.failureMessage(for: tls, wasConnected: true)
        XCTAssertTrue(tlsInitial.contains("Could not verify the secure connection"), tlsInitial)
        XCTAssertEqual(tlsInitial, tlsMid)
    }

    /// R2-D5 (R1 O7): EphemeralUserDefaults isolates test state in memory without creating
    /// empty plist files in ~/Library/Preferences.
    func testEphemeralUserDefaultsStoresTypedValuesWithoutTouchingPreferencesDirectory() {
        let prefsDir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Preferences")
        let before = (try? FileManager.default.contentsOfDirectory(atPath: prefsDir.path))?.count ?? 0

        let defaults = TestStorage.makeDefaults()
        defaults.set(true, forKey: "flag")
        defaults.set(42, forKey: "count")
        defaults.set("rtmps://example.invalid/live", forKey: "url")
        defaults.set(["youtube", "twitch"], forKey: "platforms")
        defaults.set(Data([1, 2, 3]), forKey: "blob")

        XCTAssertTrue(defaults.bool(forKey: "flag"))
        XCTAssertEqual(defaults.integer(forKey: "count"), 42)
        XCTAssertEqual(defaults.string(forKey: "url"), "rtmps://example.invalid/live")
        XCTAssertEqual(defaults.stringArray(forKey: "platforms"), ["youtube", "twitch"])
        XCTAssertEqual(defaults.data(forKey: "blob"), Data([1, 2, 3]))

        defaults.removeObject(forKey: "flag")
        XCTAssertNil(defaults.object(forKey: "flag"))
        XCTAssertFalse(defaults.bool(forKey: "flag"))

        let after = (try? FileManager.default.contentsOfDirectory(atPath: prefsDir.path))?.count ?? 0
        XCTAssertEqual(after, before, "EphemeralUserDefaults must not create preference files on disk")
    }
    /// R2-D2 (R1 O2): A mid-stream connection reset after the ingest connection became ready
    /// must report a lost connection rather than "Could not connect to the ingest server…".
    func testMidStreamConnectionResetReportsLostConnectionInsteadOfCouldNotConnect() throws {
        guard let ffmpeg = RTMPStreamer.detectFFmpegPath() else { throw XCTSkip("FFmpeg required") }
        let receiverPort = try freeLoopbackPort()
        let folder = TestStorage.root.appendingPathComponent("ss-r2-reset-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let receiver = RestartingReceiver(ffmpeg: ffmpeg,
                                          url: "rtmp://127.0.0.1:\(receiverPort)/live/r2-reset-key",
                                          folder: folder)
        try receiver.start()
        defer { receiver.stop() }
        let proxy = try FaultProxy(forwardingTo: receiverPort)
        defer { proxy.stop() }

        let streamer = RTMPStreamer()
        let live = expectation(description: "stream sends frames")
        live.assertForOverFulfill = false
        let terminated = expectation(description: "stream terminates after mid-stream reset")
        let state = OSAllocatedUnfairLock(initialState: (sawLive: false, message: String?.none, feeding: true))

        streamer.onTelemetry = { stats in
            if stats.framesSent > 0 {
                let first = state.withLock { s -> Bool in
                    guard !s.sawLive else { return false }
                    s.sawLive = true
                    return true
                }
                if first { live.fulfill() }
            }
        }
        streamer.onTerminated = { _, message in
            state.withLock { $0.message = message }
            terminated.fulfill()
        }

        let dest = StreamDestinationConfig(platform: .youtube, isEnabled: true,
                                           ingestURL: "rtmp://127.0.0.1:\(proxy.port)/live",
                                           streamKey: "r2-reset-key")
        try streamer.start(destinations: [dest], preset: .p720_30, encoder: .softwareX264,
                           customFFmpegPath: ffmpeg, autoReconnect: false, latencyMode: .ultraLow)

        let pool = FrameBufferPool(maxPoolSize: 4)
        let silence = Data(count: 960 * 2 * 2)
        let feeder = DispatchQueue(label: "test.r2.reset.feeder")
        feeder.async {
            while state.withLock({ $0.feeding }) {
                let frame = pool.acquire(byteCount: 1280 * 720 * 4)
                memset(frame.pointer, 0x30, frame.byteCount)
                streamer.writeVideoFrame(frame)
                streamer.writeAudioFrame(silence)
                Thread.sleep(forTimeInterval: 1.0 / 30.0)
            }
        }
        defer {
            state.withLock { $0.feeding = false }
            streamer.stopAndWait(timeout: 3)
        }

        wait(for: [live], timeout: 12)
        // Abruptly reset the established TCP connection mid-stream.
        proxy.resetAll()
        wait(for: [terminated], timeout: 12)
        state.withLock { $0.feeding = false }

        let message = try XCTUnwrap(state.withLock { $0.message }, "Expected failure message on mid-stream reset")
        print("R2-D2 termination message: \(message)")
        XCTAssertFalse(message.contains("Could not connect to the ingest server"),
                       "Mid-stream reset should not say 'Could not connect': \(message)")
        XCTAssertTrue(message.contains("Lost connection to the ingest server") || message.lowercased().contains("broken pipe") || message.lowercased().contains("reset"),
                      "Expected lost-connection cause, got: \(message)")
    }

    /// R2-D3 (R1 O1): A fragmented MP4 recording must flush its first playable fragment to disk
    /// within ~4 s of Record (not ~6.5 s), shrinking the data-loss window on sudden crash/disk-full.
    func testFragmentedMP4ReachesDiskPromptlyDuringRecording() throws {
        guard let ffmpeg = RTMPStreamer.detectFFmpegPath() else { throw XCTSkip("FFmpeg required") }
        let folder = TestStorage.root.appendingPathComponent("ss-r2-mp4flush-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let recorder = LocalRecorder()
        let output = folder.appendingPathComponent("prompt.mp4")
        try recorder.start(outputURL: output, format: .mp4, preset: .p720_30,
                           encoder: .hardwareVideoToolbox, customFFmpegPath: ffmpeg)
        defer { recorder.stopAndWait(timeout: 5) }

        let staging = try XCTUnwrap(recorder.inProgressURL)
        let pool = FrameBufferPool(maxPoolSize: 4)
        let silence = Data(count: 960 * 2 * 2)
        let started = ContinuousClock.now
        var firstFragmentSeconds: Double?

        // Feed 30 fps video + 50 Hz audio for up to 5 seconds, checking staging file size.
        for tick in 0..<150 {
            let frame = pool.acquire(byteCount: 1280 * 720 * 4)
            memset(frame.pointer, Int32(tick & 0x7F), frame.byteCount)
            // A featureless frame can encode to only a few hundred bytes.
            // Include a moving textured strip so the byte floor measures a
            // recording with detail, regardless of VideoToolbox implementation.
            let pixels = frame.pointer.assumingMemoryBound(to: UInt32.self)
            for i in 0..<(1280 * 8) {
                pixels[(tick * 4) * 1280 + i] = 0xff000000 | ((UInt32(i) &* 2654435761) & 0xffffff)
            }
            recorder.writeVideoFrame(frame)
            recorder.writeAudioFrame(silence)
            if tick % 2 == 0 { recorder.writeAudioFrame(silence) }
            if firstFragmentSeconds == nil,
               let size = try? LocalRecorder.recordingFileSize(at: staging), size > 32_768 {
                let elapsed = ContinuousClock.now - started
                firstFragmentSeconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
                break
            }
            Thread.sleep(forTimeInterval: 1.0 / 30.0)
        }

        let elapsed = try XCTUnwrap(firstFragmentSeconds, "Staging MP4 never flushed >32 KiB within 5 s")
        // Decode a snapshot taken before stop. Finalization must not mask a
        // missing or incomplete media fragment.
        let snapshot = folder.appendingPathComponent("live-fragment.mp4")
        try FileManager.default.copyItem(at: staging, to: snapshot)
        let decoder = Process()
        decoder.executableURL = URL(fileURLWithPath: ffmpeg)
        decoder.arguments = ["-nostdin", "-v", "error", "-xerror", "-i", snapshot.path,
                             "-map", "0:v:0", "-frames:v", "1", "-abort_on", "empty_output",
                             "-f", "null", "-"]
        try decoder.run()
        decoder.waitUntilExit()
        XCTAssertEqual(decoder.terminationStatus, 0)
        print(String(format: "R2-O1 MP4 first fragment on disk in %.2f s", elapsed))
        XCTAssertLessThan(elapsed, 4.8, "First MP4 fragment should reach disk within 4.8 s (was ~6.5 s / >5 s without -flush_packets 1)")
    }

    /// R2-D1: Closing and restarting routes in DestinationHub must not leak pipe file descriptors.
    func testDestinationHubClosesPipeDescriptorsAcrossRestarts() throws {
        guard let ffmpeg = RTMPStreamer.detectFFmpegPath() else { throw XCTSkip("FFmpeg required") }
        let port = try freeLoopbackPort()
        let dest = StreamDestinationConfig(platform: .youtube, isEnabled: true,
                                           ingestURL: "rtmp://127.0.0.1:\(port)/live",
                                           streamKey: "r2-fd-key")
        let profile = PublishingProfile(preset: .p720_30, platforms: [.youtube], latencyMode: .ultraLow)
        let hub = try DestinationHub(destinations: [dest], binary: ffmpeg, profile: profile,
                                     latency: .ultraLow, reconnect: false) { _, _ in }

        func openFDCount() -> Int {
            let bytes = proc_pidinfo(getpid(), PROC_PIDLISTFDS, 0, nil, 0)
            guard bytes > 0 else { return 0 }
            return Int(bytes) / MemoryLayout<proc_fdinfo>.stride
        }

        let baseline = openFDCount()
        let preamble = Data("FLV".utf8) + Data([1, 5, 0, 0, 0, 9, 0, 0, 0, 0])
        let keyframe = FLVPacket.fixture(timestamp: 0, keyframe: true)

        for _ in 0..<6 {
            hub.setEnabled(true, for: .youtube)
            hub.receive(keyframe, preamble: preamble)
            Thread.sleep(forTimeInterval: 0.15)
            hub.setEnabled(false, for: .youtube)
            Thread.sleep(forTimeInterval: 0.15)
        }
        hub.finish()
        Thread.sleep(forTimeInterval: 0.3)

        let after = openFDCount()
        print("R2-D1 open FDs: baseline=\(baseline) after=\(after) delta=\(after - baseline)")
        XCTAssertLessThanOrEqual(after - baseline, 4, "RouteWriter leaked file descriptors across restarts (delta=\(after - baseline))")
    }
}
