import XCTest
import Security
import CryptoKit
import WebKit
@testable import StreamShadows

final class Studio3Tests: XCTestCase {
    func folder() throws -> URL {
        let url = TestStorage.root.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func testThreeAudioTracksDecodeInAllContainers() throws {
        let binary = try XCTUnwrap(RTMPStreamer.detectFFmpegPath())
        let dir = try folder()
        for format in RecordingFormat.allCases {
            let url = dir.appendingPathComponent("take." + format.fileExtension)
            let recorder = LocalRecorder()
            let pool = FrameBufferPool()
            try recorder.start(outputURL: url, format: format, preset: .p720_30, encoder: .softwareX264,
                               customFFmpegPath: binary, separateAudio: true)
            for _ in 0..<16 {
                let frame = pool.acquire(byteCount: 1280 * 720 * 4)
                memset(frame.pointer, 0, frame.byteCount)
                recorder.writeVideoFrame(frame)
                let desktop = Data(repeating: 31, count: 3840)
                recorder.writeAudioFrame(desktop, captureTimeNs: DispatchTime.now().uptimeNanoseconds,
                                         stems: [desktop, Data(count: 3840)])
                usleep(20_000)
            }
            recorder.stopAndWait(timeout: 10)
            for index in 0...2 {
                let audio = dir.appendingPathComponent("\(format.rawValue)-\(index).raw")
                try MediaCommand.run(binary, ["-v", "error", "-i", url.path, "-map", "0:a:\(index)", "-f", "s16le", audio.path])
                let bytes = try Data(contentsOf: audio)
                XCTAssertGreaterThan(bytes.count, 10_000)
                XCTAssertEqual(bytes.allSatisfy { $0 == 0 }, index == 2)
            }
        }
    }

    @MainActor
    func testBrowserLayersOnlyLoadHTTPSAndNeverEncodeTheAddress() throws {
        XCTAssertNil(BrowserSource.address("javascript:alert(1)"))
        XCTAssertNil(BrowserSource.address("file:///private/file"))
        XCTAssertNil(BrowserSource.address("https://user:password@example.invalid"))
        XCTAssertNotNil(BrowserSource.address("https://example.invalid/alerts?token=demo"))
        let scene = ScenePreset.slate(id: "test", name: "Intermission", icon: "clock")
        XCTAssertTrue(scene.micAudioMuted && scene.systemAudioMuted)
        XCTAssertFalse(scene.sourceMode.usesScreen || scene.sourceMode.usesCamera)
        XCTAssertEqual(try JSONDecoder().decode(ScenePreset.self, from: JSONEncoder().encode(scene)), scene)
        let old = try JSONEncoder().encode(ScenePreset.defaults[0])
        XCTAssertNil(try JSONDecoder().decode(ScenePreset.self, from: old).layers)
        XCTAssertTrue(VideoQualityPreset.vertical1080.portrait)
        XCTAssertEqual(VideoQualityPreset.vertical1080.width * 16, VideoQualityPreset.vertical1080.height * 9)
        XCTAssertFalse(PublishingProfile(preset: .vertical720, platforms: [.instagram],
                                         latencyMode: .balanced).warnings.contains { $0.message.contains("letterboxed") })
    }

    @MainActor
    func testBrowserLayerRendersChangingWebKitContentAndStops() async throws {
        var widget: WKWebView?
        let source = BrowserSource { view, request in
            widget = view
            XCTAssertFalse(view.configuration.websiteDataStore.isPersistent)
            view.loadSimulatedRequest(request, responseHTML: """
                <html><body style="background:#ff0000"></body></html>
                """)
        }
        defer { source.stop() }
        var sampled: [NSColor] = []
        source.start(url: try XCTUnwrap(BrowserSource.address("https://widget.invalid/overlay")), onFailure: {
            XCTFail("Synthetic widget failed to load")
        }) { image in
            let bitmap = NSBitmapImageRep(cgImage: image)
            if let value = bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh / 2)?.usingColorSpace(.sRGB) {
                sampled.append(value)
            }
        }
        let deadline = Date().addingTimeInterval(8)
        while sampled.count < 2 && Date() < deadline { try await Task.sleep(for: .milliseconds(50)) }
        let red = try XCTUnwrap(sampled.last)
        // Wide-gamut Macs and hosted runners convert snapshots through different
        // display profiles. Verify the dominant channel and an actual DOM change.
        XCTAssertGreaterThan(red.redComponent - max(red.greenComponent, red.blueComponent), 0.7)
        let view = try XCTUnwrap(widget)
        _ = try await view.evaluateJavaScript("document.body.style.background = '#00ff00'")
        while !sampled.contains(where: { $0.greenComponent > 0.8 }) && Date() < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        let green = try XCTUnwrap(sampled.last)
        XCTAssertGreaterThan(green.greenComponent - max(green.redComponent, green.blueComponent), 0.7)
        source.stop()
        let count = sampled.count
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(sampled.count, count)
    }

    func testSlateLayerIsRenderedIntoVerticalOutput() throws {
        for compositor in [FrameCompositor(metalDevice: nil), FrameCompositor()] {
            let layer = StudioLayer(kind: .text, content: "LIVE", width: 0.9, x: 0.5, y: 0.5)
            let rendered = RenderLayer(settings: layer, image: try XCTUnwrap(layer.staticImage()))
            let seen = DispatchSemaphore(value: 0)
            var cfg = CompositorConfig()
            cfg.mode = .slate
            cfg.width = 180
            cfg.height = 320
            cfg.isStreaming = true
            cfg.performanceMode = true
            compositor.setLayers([rendered])
            compositor.updateConfig(cfg)
            compositor.onEncodedVideoFrame = { frame in
                defer { frame.recycle() }
                guard frame.byteCount == 180 * 320 * 4 else { return }
                let bytes = frame.pointer.assumingMemoryBound(to: UInt8.self)
                if stride(from: 0, to: frame.byteCount, by: 4).contains(where: { bytes[$0] > 225 }) { seen.signal() }
            }
            compositor.start()
            XCTAssertEqual(seen.wait(timeout: .now() + 2), .success)
            compositor.stop()
        }
    }

    func testFFmpegArgumentsHideKeyAndServerQuery() throws {
        let endpoint = try PublishingEndpoint(StreamDestinationConfig(platform: .youtube, isEnabled: true,
            ingestURL: "rtmps://server.invalid:443/live2/?token=private", streamKey: "my-key?param=a=b"))
        let arguments = endpoint.localArguments(["-tls_verify", "1", "-f", "flv", "oldtarget"], port: 27180)
        XCTAssertFalse(arguments.joined().contains("my-key"))
        XCTAssertFalse(arguments.joined().contains("private"))
        XCTAssertFalse(arguments.joined().contains("server.invalid"))
        XCTAssertFalse(arguments.contains("-tls_verify"))
        XCTAssertEqual(arguments.last, "rtmp://127.0.0.1:27180/live/stream")
        XCTAssertTrue(endpoint.encrypted)
        XCTAssertEqual(endpoint.port, 443)
        XCTAssertEqual(endpoint.host, "server.invalid")
        XCTAssertEqual(endpoint.key.bytes, Data("my-key?param=a=b".utf8))
        XCTAssertEqual(endpoint.application.bytes, Data("live2?token=private".utf8))
        XCTAssertEqual(endpoint.tcURL.bytes, Data("rtmps://server.invalid:443/live2?token=private".utf8))
        XCTAssertThrowsError(try PublishingEndpoint(StreamDestinationConfig(platform: .youtube, isEnabled: true,
            streamKey: "x\nrtmp_app=other")))
    }

    func testRTMPCommandsSurviveFragmentationAndLeaveMatchingMediaBytesAlone() throws {
        let secret = String(repeating: "long-test-key-✨", count: 160)
        let dest = StreamDestinationConfig(platform: .custom, isEnabled: true,
                                           ingestURL: "rtmps://example.invalid:443/app?test=a", streamKey: secret)
        let endpoint = try PublishingEndpoint(dest)
        func string(_ value: String) -> Data {
            let bytes = Data(value.utf8)
            return Data([2, UInt8(bytes.count / 256), UInt8(bytes.count % 256)]) + bytes
        }
        func wire(_ bytes: Data, type: UInt8 = 20) -> Data {
            var result = Data([3, 0, 0, 0, 0, UInt8(bytes.count / 256), UInt8(bytes.count % 256), type, 1, 0, 0, 0])
            for start in stride(from: 0, to: bytes.count, by: 128) {
                if start != 0 { result.append(0xC3) }
                result.append(bytes[start..<min(start + 128, bytes.count)])
            }
            return result
        }
        func command(_ name: String, with key: String) -> Data {
            wire(string(name) + Data(count: 9) + Data([5]) + string(key))
        }
        let handshake = Data(count: 3073)
        let media = wire(Data(endpoint.key.marker.utf8), type: 9)
        var input = handshake, expected = handshake
        for name in ["releaseStream", "FCPublish", "publish", "FCUnpublish"] {
            if name == "FCUnpublish" {
                input.append(media)
                expected.append(media)
            }
            input.append(command(name, with: endpoint.key.marker))
            expected.append(command(name, with: secret))
        }
        for size in [1, 7, 128, 4096, input.count] {
            var filter = RTMPCommandFilter(endpoint)
            var bytes = Data()
            for start in stride(from: 0, to: input.count, by: size) {
                bytes.append(try filter.feed(input[start..<min(start + size, input.count)]))
            }
            XCTAssertTrue(filter.published)
            XCTAssertEqual(bytes, expected)
        }
        var invalid = RTMPCommandFilter(endpoint)
        XCTAssertThrowsError(try invalid.feed(handshake + command("publish", with: "wrong")))
        var beforeCredentials = RTMPCommandFilter(endpoint)
        XCTAssertThrowsError(try beforeCredentials.feed(handshake + media))
    }

    /// Every RTMP connection relays the whole stream through one filter for hours.
    /// Forwarded bytes must be released, not kept behind the filter's read position.
    func testRTMPCommandFilterKeepsMemoryFlatOverALongStream() throws {
        // Address Sanitizer's quarantine keeps freed blocks counted as in use, so malloc totals mean nothing there.
        if dlsym(UnsafeMutableRawPointer(bitPattern: -2), "__asan_init") != nil {
            throw XCTSkip("Malloc statistics are not meaningful under Address Sanitizer.")
        }
        let endpoint = try PublishingEndpoint(StreamDestinationConfig(platform: .custom, isEnabled: true,
            ingestURL: "rtmp://example.invalid/app", streamKey: "synthetic-filter-key"))
        func string(_ value: String) -> Data {
            let bytes = Data(value.utf8)
            return Data([2, UInt8(bytes.count / 256), UInt8(bytes.count % 256)]) + bytes
        }
        func wire(_ bytes: Data, type: UInt8) -> Data {
            // Type 0 chunk header: timestamp 0, 24-bit length, message type, stream 1.
            var result = Data([3, 0, 0, 0, UInt8(bytes.count >> 16), UInt8((bytes.count >> 8) & 0xFF),
                               UInt8(bytes.count & 0xFF), type, 1, 0, 0, 0])
            for start in stride(from: 0, to: bytes.count, by: 128) {
                if start != 0 { result.append(0xC3) }
                result.append(bytes[start..<min(start + 128, bytes.count)])
            }
            return result
        }
        func mallocBytesInUse() -> Int {
            var stats = malloc_statistics_t()
            malloc_zone_statistics(nil, &stats)
            return stats.size_in_use
        }

        var filter = RTMPCommandFilter(endpoint)
        let publish = wire(string("publish") + Data(count: 9) + Data([5]) + string(endpoint.key.marker), type: 20)
        _ = try filter.feed(Data(count: 3073) + publish)
        XCTAssertTrue(filter.published)

        // 64 video messages of about 4 KB, delivered the way NWConnection does: up to 32 KiB at a time.
        var stream = Data()
        for _ in 0..<64 { stream.append(wire(Data(count: 4000), type: 9)) }
        let baseline = mallocBytesInUse()
        var peak = 0, forwarded = 0, feeds = 0
        for _ in 0..<1000 {
            var start = stream.startIndex
            while start < stream.endIndex {
                let end = min(start + 32768, stream.endIndex)
                forwarded += try filter.feed(stream[start..<end]).count
                start = end
                feeds += 1
                if feeds % 50 == 0 { peak = max(peak, mallocBytesInUse() - baseline) }
            }
        }
        XCTAssertEqual(forwarded, 1000 * stream.count)
        XCTAssertLessThan(peak, 32 << 20, "The filter held \(peak >> 20) MiB after forwarding \(forwarded >> 20) MiB")
    }

    func testRouteBackpressureKeepsFreshAudioWhileWaitingForAKeyframe() {
        let key = FLVPacket.fixture(timestamp: 0)
        let audio = FLVPacket.fixture(timestamp: 21, keyframe: false)
        var bytes = FLVPacket.fixture(timestamp: 33).data
        bytes[11] = 0x27 // Inter-coded AVC frame
        let delta = FLVPacket(data: bytes)
        var route = FLVSendState.starting
        XCTAssertFalse(route.accept(key, available: false))
        XCTAssertFalse(route.accept(audio, available: true))
        XCTAssertFalse(route.accept(delta, available: true))
        XCTAssertTrue(route.accept(key, available: true))
        XCTAssertFalse(route.accept(audio, available: false))
        XCTAssertTrue(route.accept(delta, available: true))
        XCTAssertFalse(route.accept(delta, available: false))
        XCTAssertTrue(route.accept(audio, available: true))
        XCTAssertFalse(route.accept(delta, available: true))
        XCTAssertFalse(route.accept(key, available: false))
        XCTAssertTrue(route.accept(audio, available: true))
        XCTAssertFalse(route.accept(delta, available: true))
        XCTAssertTrue(route.accept(key, available: true))
        XCTAssertTrue(route.accept(delta, available: true))
    }

    func testReconnectAndReplayIgnorePrerollWithoutShiftingNewAudio() throws {
        // At 963 ms the next two delivered AAC packets had already started.
        // A newly connected output should begin with the next complete frame.
        var segment = FLVSegment(start: 963)
        let tags: [FLVPacket] = [
            .fixture(timestamp: 963), .fixture(timestamp: 938, keyframe: false),
            .fixture(timestamp: 960, keyframe: false), .fixture(timestamp: 981, keyframe: false),
            .fixture(timestamp: 996), .fixture(timestamp: 1002, keyframe: false)
        ]
        XCTAssertEqual(tags.compactMap { segment.media($0) }.map { FLVPacket(data: $0).timestamp }, [0, 18, 33, 39])
        var wrapped = FLVSegment(start: .max - 10)
        XCTAssertNil(wrapped.media(.fixture(timestamp: .max - 24, keyframe: false)))
        let after = try XCTUnwrap(wrapped.media(.fixture(timestamp: 3, keyframe: false)))
        XCTAssertEqual(FLVPacket(data: after).timestamp, 14)
        let exact = FLVPacket.fixture(timestamp: 0, keyframe: false)
        var initial = FLVSegment(start: 0)
        XCTAssertNil(initial.media(.fixture(timestamp: .max, keyframe: false)))
        XCTAssertEqual(initial.media(exact), exact.data)
        XCTAssertNotNil(initial.media(.fixture(timestamp: .max, keyframe: false)))
    }

    func testReplayDurationHandlesEarlierAudioAndTimestampWrap() {
        let replay = ReplayBuffer(seconds: 30)
        let preamble = Data([1])
        let start = UInt32.max - 1_000
        let audio = FLVPacket.fixture(timestamp: start - 25, keyframe: false)
        XCTAssertEqual(FLVPacket(data: audio.rebased(to: start)).timestamp, 0)
        let next = FLVPacket.fixture(timestamp: 1_000)
        XCTAssertEqual(FLVPacket(data: next.rebased(to: start)).timestamp, 2_001)
        replay.append(.fixture(timestamp: start), preamble: preamble)
        replay.append(.fixture(timestamp: start - 25, keyframe: false), preamble: preamble)
        XCTAssertEqual(replay.snapshot().duration, 0)
        replay.append(.fixture(timestamp: 1_000), preamble: preamble)
        XCTAssertEqual(replay.snapshot().duration, 2)
        replay.append(.fixture(timestamp: 31_200), preamble: preamble)
        XCTAssertEqual(replay.snapshot().duration, 30)
        XCTAssertEqual(replay.snapshot().groups.first?.start, 1_000)
    }

    func testReplayRetainsOnlyRecentDecodableGroupsAndCanSaveWhileArmed() throws {
        let encoder = RTMPStreamer()
        let binary = try XCTUnwrap(RTMPStreamer.detectFFmpegPath())
        let output = try folder()
        let buffer = ReplayBuffer(seconds: 2)
        let compositor = FrameCompositor()
        let mixer = AudioMixer()
        var video = CompositorConfig()
        video.isStreaming = true
        video.isPreviewPaused = true
        video.mode = .slate
        video.width = 720
        video.height = 1280
        compositor.updateConfig(video)
        var audio = AudioMixerSettings()
        audio.isStreaming = true
        mixer.updateSettings(audio)
        compositor.onEncodedVideoFrame = { encoder.writeVideoFrame($0) }
        mixer.onTimestampedPCMFrame = { encoder.writeAudioFrame($0, captureTimeNs: $1) }
        try encoder.startReplay(preset: .vertical720, encoder: .softwareX264, customFFmpegPath: binary) {
            buffer.append($0, preamble: $1)
        }
        defer { compositor.stop(); mixer.stop(); encoder.stopAndWait() }
        compositor.start()
        mixer.start()
        Thread.sleep(forTimeInterval: 4.75)
        let snapshot = buffer.snapshot()
        XCTAssertGreaterThan(snapshot.groups.first?.start ?? 0, 1000)
        XCTAssertTrue(snapshot.groups.allSatisfy { $0.packets.first?.isKeyframe == true })
        XCTAssertTrue((2...3).contains(snapshot.duration))
        let file = try snapshot.save(in: output, binary: binary)
        try MediaCommand.run(binary, ["-v", "error", "-xerror", "-i", file.path, "-map", "0:v", "-map", "0:a", "-f", "null", "-"])
        XCTAssertFalse(buffer.snapshot().groups.isEmpty)
    }

    func testSyntheticPreflightEncodesLandscapeAndPortrait() throws {
        let path = try XCTUnwrap(RTMPStreamer.detectFFmpegPath())
        try PreflightCheck.testEncoder(binary: path, encoder: .softwareX264, preset: .vertical720)
        if ProcessInfo.processInfo.environment["GITHUB_ACTIONS"] != "true" {
            try PreflightCheck.testEncoder(binary: path, encoder: .hardwareVideoToolbox, preset: .p1080_60)
        }
        var timings = RenderTimings()
        timings.record(elapsedNs: 6_000_000)
        timings.record(elapsedNs: 2_000_000)
        XCTAssertEqual(timings.averageMs, 4)
        XCTAssertEqual(timings.peakMs, 6)
    }

    func testPreflightRejectsAnExecutableThatProducesNoMedia() throws {
        let executable = try folder().appendingPathComponent("empty-encoder")
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        XCTAssertThrowsError(try PreflightCheck.testEncoder(binary: executable.path, encoder: .softwareX264, preset: .p720_30))
    }

    func testReleaseValidationRejectsDowngradesAndChangedBytes() throws {
        let bytes = Data("sample".utf8)
        let hash = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        let asset = AppRelease.Asset(name: "StreamShadows-3.10.0-mac-arm64.zip", size: bytes.count, digest: "sha256:" + hash)
        let release = AppRelease(tag_name: "v3.10.0", prerelease: false, draft: false, assets: [asset])
        XCTAssertTrue(release.isNewer(than: "3.9.1"))
        XCTAssertFalse(release.isNewer(than: "3.10.0"))
        XCTAssertFalse(release.isNewer(than: "4.0.0"))
        XCTAssertNil(AppRelease.components("3.0.0-beta"))
        XCTAssertNil(AppRelease.components("3.0.0/../../"))
        let checksum = Data("\(hash)  \(asset.name)\n".utf8)
        try release.verify(bytes, checksum: checksum)
        XCTAssertThrowsError(try release.verify(Data("tamper".utf8), checksum: checksum))
        XCTAssertThrowsError(try release.verify(bytes, checksum: bytes))
        let unsigned = try folder().appendingPathComponent("StreamShadows.app")
        try FileManager.default.createDirectory(at: unsigned, withIntermediateDirectories: true)
        XCTAssertThrowsError(try StagedUpdate.validate(unsigned, version: "3.10.0"))
    }

    func testUpgradeFixtureReplacesOnlyTestCopyAndKeepsPreviousBundle() throws {
        guard let previous = ProcessInfo.processInfo.environment["STREAMSHADOWS_TEST_OLD_APP"],
              let archive = ProcessInfo.processInfo.environment["STREAMSHADOWS_TEST_NEW_ZIP"] else {
            throw XCTSkip("Requires two signed release fixtures.")
        }
        let directory = try folder()
        let current = directory.appendingPathComponent("StreamShadows.app")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: previous), to: current)
        func version(_ plist: URL) throws -> String {
            let contents = try PropertyListSerialization.propertyList(from: Data(contentsOf: plist), format: nil)
            let info = try XCTUnwrap(contents as? [String: Any])
            return try XCTUnwrap(info["CFBundleShortVersionString"] as? String)
        }
        let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let old = try version(current.appendingPathComponent("Contents/Info.plist"))
        let next = try version(repository.appendingPathComponent("Resources/Info.plist"))
        try StagedUpdate.validate(current, version: old)
        let staged = try StagedUpdate.extract(Data(contentsOf: URL(fileURLWithPath: archive)), for: current, version: next)
        defer { staged.discard() }
        try staged.install(over: current, installed: old)
        try StagedUpdate.validate(current, version: next)
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        let backup = try XCTUnwrap(files.first { $0.lastPathComponent.hasPrefix(".StreamShadows-\(old)-") })
        try StagedUpdate.validate(backup, version: old)
        try StagedUpdate.validate(URL(fileURLWithPath: previous), version: old)
    }

    /// Explicitly opt into checking the public download, including its checksum,
    /// signature and exact version. No application is opened or installed.
    func testPublicUpdateMatchesApprovedVersion() async throws {
        guard let expected = ProcessInfo.processInfo.environment["STREAMSHADOWS_VERIFY_GITHUB_VERSION"] else {
            throw XCTSkip("Set STREAMSHADOWS_VERIFY_GITHUB_VERSION for a public release check.")
        }
        let directory = try folder()
        let current = directory.appendingPathComponent("StreamShadows.app")
        let latest = try await AppRelease.latest()
        XCTAssertEqual(latest.tag_name, "v" + expected)
        guard latest.version == expected else { return }
        let staged = try await latest.stage(for: current, installed: "0.0.0")
        defer { staged.discard() }
        XCTAssertEqual(staged.version, expected)
        XCTAssertFalse(FileManager.default.fileExists(atPath: current.path))
        try StagedUpdate.validate(staged.app, version: expected)
    }

    func testLibraryRenamePreservesExtensionAndNeverOverwrites() throws {
        let dir = try folder()
        let take = dir.appendingPathComponent("take.mov")
        let target = dir.appendingPathComponent("new.mov")
        try Data([1,2,3]).write(to: take)
        let item = try XCTUnwrap(RecordingLibrary.scan(dir).first)
        try Data([4]).write(to: target)
        XCTAssertThrowsError(try RecordingLibrary.rename(item, to: "new"))
        XCTAssertThrowsError(try RecordingLibrary.rename(item, to: "../bad"))
        XCTAssertEqual(try Data(contentsOf: target), Data([4]))
        let result = try RecordingLibrary.rename(item, to: "Creative")
        XCTAssertEqual(result.lastPathComponent, "Creative.mov")
        XCTAssertEqual(try Data(contentsOf: result), Data([1,2,3]))
    }

    func testLibraryRejectsSameSizeFileChangedAfterScan() throws {
        let dir = try folder()
        let url = dir.appendingPathComponent("take.mp4")
        try Data([4, 5, 6]).write(to: url)
        let item = try XCTUnwrap(RecordingLibrary.scan(dir).first)
        try Data([1, 2, 3]).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: item.date.addingTimeInterval(10)], ofItemAtPath: url.path)
        XCTAssertThrowsError(try RecordingLibrary.rename(item, to: "moved"))
        XCTAssertEqual(try Data(contentsOf: url), Data([1, 2, 3]))
    }

    func testTwoReplaysSavedInTheSameSecondDoNotCollide() throws {
        let dir = try folder()
        let date = Date()
        for value in UInt8(1)...2 {
            let stage = ReplayBuffer.Clip.stagingURL(in: dir, id: UUID())
            try Data([value]).write(to: stage)
            let saved = try RecordingDestination.replay(in: dir, date: date).finalize(staging: stage)
            XCTAssertTrue(saved.lastPathComponent.hasPrefix("Replay_"))
            XCTAssertEqual(try Data(contentsOf: saved), Data([value]))
        }
        XCTAssertEqual(try RecordingLibrary.scan(dir).count, 2)
    }

    /// A replay whose encoder fails must not leave a hidden staging file behind. The library
    /// would list it as an interrupted recording that cannot be repaired.
    func testFailedReplaySaveRemovesItsStagingFile() throws {
        let dir = try folder()
        let tools = try folder()
        let encoder = tools.appendingPathComponent("failing-encoder")
        // Write part of the input to the output path, as a disk-full or killed muxer would, then fail.
        try Data("#!/bin/sh\nfor last; do :; done\ncat > \"$last\"\nexit 1\n".utf8).write(to: encoder)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: encoder.path)
        let packets = [FLVPacket.fixture(timestamp: 0), .fixture(timestamp: 600, keyframe: false),
                       .fixture(timestamp: 1_200, keyframe: false)]
        let group = ReplayBuffer.Group(header: Data("FLV".utf8), start: 0, packets: packets,
                                       bytes: packets.reduce(0) { $0 + $1.data.count })
        let clip = ReplayBuffer.Clip(groups: [group])
        XCTAssertEqual(clip.duration, 1)
        let id = UUID()
        XCTAssertThrowsError(try clip.save(in: dir, binary: encoder.path, id: id))
        XCTAssertFalse(FileManager.default.fileExists(atPath: ReplayBuffer.Clip.stagingURL(in: dir, id: id).path))
        XCTAssertTrue(try RecordingLibrary.scan(dir).isEmpty)
    }

    func testStorageReservesRoomForFinalization() {
        let gb: Int64 = 1_000_000_000
        func estimate(_ free: Int64) -> StorageEstimate {
            StorageEstimate(free: free, written: gb, elapsed: 10, nominalKbps: 5000, warningGB: 3)
        }
        XCTAssertEqual(estimate(10 * gb).level, .normal)
        XCTAssertEqual(estimate(10 * gb).remainingSeconds, 95)
        XCTAssertEqual(estimate(3 * gb).level, .warning)
        XCTAssertEqual(estimate(gb / 2).level, .stop)
        XCTAssertEqual(StorageEstimate(free: 0, written: 0, elapsed: 0, nominalKbps: 0, warningGB: 2).level, .stop)
    }

    func testScheduleHonorsStartAndStopWithoutLateCapture() {
        let date = Date()
        var schedule = RecordingSchedule(start: date, end: date.addingTimeInterval(300))
        XCTAssertEqual(schedule.action(now: date.addingTimeInterval(-1)), .wait)
        XCTAssertEqual(schedule.action(now: date), .start)
        XCTAssertEqual(schedule.action(now: schedule.end), .missed)
        schedule.running = true
        XCTAssertEqual(schedule.action(now: date), .wait)
        XCTAssertEqual(schedule.action(now: schedule.end), .stop)
    }

    func testRecoverInterruptedMultiTrackRecordingsInEveryContainer() throws {
        let binary = try XCTUnwrap(RTMPStreamer.detectFFmpegPath())
        let dir = try folder()
        for format in RecordingFormat.allCases {
            let partial = dir.appendingPathComponent(".streamshadows-\(UUID()).\(format.rawValue)")
            var args = ["-nostdin", "-v", "error", "-f", "lavfi", "-i", "testsrc2=size=160x90:rate=24"]
            for tone in [440, 550, 660] {
                args += ["-f", "lavfi", "-i", "sine=frequency=\(tone):sample_rate=48000"]
            }
            args += ["-t", "4", "-map", "0:v", "-map", "1:a", "-map", "2:a", "-map", "3:a",
                     "-c:v", "libx264", "-preset", "ultrafast", "-g", "24", "-sc_threshold", "0",
                     "-c:a", "aac", "-ac", "2"]
            args += format == .mkv ? ["-cluster_time_limit", "500"] :
                ["-movflags", "+frag_keyframe+empty_moov+default_base_moof"]
            try MediaCommand.run(binary, args + [partial.path])

            // Lose the trailer and cut into a media fragment, as on a drive disconnect.
            let complete = try Data(contentsOf: partial)
            let interrupted = complete.prefix(complete.count * 7 / 10)
            try interrupted.write(to: partial)
            // Foundation can return the temporary folder with its symlinks resolved
            // (/var → /private/var). Match the app-generated name, as the library does.
            let input = try XCTUnwrap(RecordingLibrary.scan(dir).first { $0.url.lastPathComponent == partial.lastPathComponent })
            let copy = try RecordingLibrary.recover(input, ffmpeg: binary)
            XCTAssertEqual(try Data(contentsOf: partial), interrupted)
            XCTAssertEqual(copy.pathExtension, format.rawValue)
            // Every retained track must supply decodable media a second into the copy.
            try MediaCommand.run(binary, ["-nostdin", "-v", "error", "-xerror", "-i", copy.path,
                                          "-ss", "1", "-t", "0.5", "-map", "0:v:0", "-map", "0:a:0",
                                          "-map", "0:a:1", "-map", "0:a:2", "-abort_on", "empty_output+empty_output_stream",
                                          "-f", "null", "-"])
        }
    }

    func testRecoverCopyAndIgnoreSymlinksActiveFilesAndUnknownNames() throws {
        let binary = try XCTUnwrap(RTMPStreamer.detectFFmpegPath())
        let dir = try folder()
        let partial = dir.appendingPathComponent(".streamshadows-\(UUID()).mp4")
        try MediaCommand.run(binary, ["-v", "error", "-f", "lavfi", "-i", "color=c=red:s=64x64",
                                      "-t", "1", "-c:v", "libx264", "-movflags", "frag_keyframe+empty_moov", partial.path])
        let original = try Data(contentsOf: partial)
        try FileManager.default.createSymbolicLink(at: dir.appendingPathComponent(".streamshadows-\(UUID()).mp4"),
                                                    withDestinationURL: partial)
        try original.write(to: dir.appendingPathComponent(".streamshadows-other.mp4"))
        XCTAssertTrue(try RecordingLibrary.scan(dir, excluding: partial).isEmpty)
        let items = try RecordingLibrary.scan(dir)
        XCTAssertEqual(items.count, 1)
        let result = try RecordingLibrary.recover(XCTUnwrap(items.first), ffmpeg: binary)
        XCTAssertTrue(FileManager.default.fileExists(atPath: result.path))
        XCTAssertEqual(try Data(contentsOf: partial), original)
        XCTAssertEqual(try RecordingLibrary.scan(dir).count, 2)
        try Data([0x00, 0x01]).write(to: partial)
        let changed = try XCTUnwrap(RecordingLibrary.scan(dir).first(where: \.partial))
        XCTAssertThrowsError(try RecordingLibrary.recover(changed, ffmpeg: binary))
        XCTAssertEqual(try Data(contentsOf: partial), Data([0, 1]))
    }
}
