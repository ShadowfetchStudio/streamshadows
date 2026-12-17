import XCTest
@testable import StreamShadows

final class StreamShadowsTests: XCTestCase {
    func testDestinationFullRTMPURLFormattingAndValidation() {
        let yt = StreamDestinationConfig(
            platform: .youtube,
            isEnabled: true,
            ingestURL: "rtmps://a.rtmps.youtube.com/live2/",
            streamKey: "abcd-1234"
        )
        XCTAssertTrue(yt.hasValidIngestURL)
        XCTAssertEqual(yt.fullRTMPURL, "rtmps://a.rtmps.youtube.com/live2/abcd-1234")
        XCTAssertTrue(yt.isReadyToStream)

        let twitch = StreamDestinationConfig(platform: .twitch, isEnabled: true, streamKey: "live_999")
        XCTAssertEqual(twitch.fullRTMPURL, "rtmps://ingest.global-contribute.live-video.net:443/app/live_999")

        let twitchNoSlash = StreamDestinationConfig(
            platform: .twitch,
            isEnabled: true,
            ingestURL: "rtmp://live.twitch.tv/app",
            streamKey: "live_999"
        )
        XCTAssertTrue(twitchNoSlash.hasValidIngestURL)
        XCTAssertEqual(twitchNoSlash.fullRTMPURL, "rtmp://live.twitch.tv/app/live_999")

        let xEmptyKey = StreamDestinationConfig(
            platform: .x,
            isEnabled: true,
            ingestURL: "rtmps://va.pscp.tv:443/x/",
            streamKey: "   "
        )
        XCTAssertTrue(xEmptyKey.hasValidIngestURL)
        XCTAssertNil(xEmptyKey.fullRTMPURL)
        XCTAssertFalse(xEmptyKey.isReadyToStream)

        // Reject non-RTMP(S) schemes
        let badScheme = StreamDestinationConfig(
            platform: .youtube,
            isEnabled: true,
            ingestURL: "https://example.com/live/",
            streamKey: "key123"
        )
        XCTAssertFalse(badScheme.hasValidIngestURL)
        XCTAssertNil(badScheme.fullRTMPURL)
        XCTAssertFalse(badScheme.isReadyToStream)
    }

    func testFFmpegSingleAndMultiDestinationArgumentsAndTeeEscaping() {
        let singleArgs = RTMPStreamer.buildFFmpegArguments(
            videoPipePath: "/tmp/v.fifo",
            audioPipePath: "/tmp/a.fifo",
            preset: .p1080_30,
            encoder: .hardwareVideoToolbox,
            destinationURLs: ["rtmps://a.rtmps.youtube.com/live2/key1"]
        )
        // Native Apple Silicon VideoToolbox encodes in-process and remuxes via zero-probe Matroska.
        XCTAssertTrue(singleArgs.contains("matroska"))
        XCTAssertTrue(singleArgs.contains("copy"))
        XCTAssertTrue(singleArgs.contains("-tcp_nodelay"))
        XCTAssertTrue(singleArgs.contains("flv"))
        XCTAssertFalse(singleArgs.contains("tee"))

        let fallbackHWArgs = RTMPStreamer.buildFFmpegArguments(
            videoPipePath: "/tmp/v.fifo",
            audioPipePath: "/tmp/a.fifo",
            preset: .p1080_30,
            encoder: .hardwareVideoToolbox,
            destinationURLs: ["rtmps://a.rtmps.youtube.com/live2/key1"],
            useNativeVideoToolbox: false
        )
        XCTAssertTrue(fallbackHWArgs.contains("h264_videotoolbox"))

        let multiArgs = RTMPStreamer.buildFFmpegArguments(
            videoPipePath: "/tmp/v.fifo",
            audioPipePath: "/tmp/a.fifo",
            preset: .p720_60,
            encoder: .softwareX264,
            destinationURLs: [
                "rtmps://a.rtmps.youtube.com/live2/key|1",
                "rtmp://live.twitch.tv/app/key[2]"
            ]
        )
        XCTAssertTrue(multiArgs.contains("libx264"))
        XCTAssertTrue(multiArgs.contains("tee"))
        XCTAssertTrue(multiArgs.contains {
            let buffer = RTMPStreamer.sendBufferBytes(
                profile: PublishingProfile(preset: .p720_60, platforms: [], latencyMode: .ultraLow),
                latencyMode: .ultraLow
            )
            let opts = "[f=flv:onfail=ignore:tcp_nodelay=1:send_buffer_size=\(buffer):rw_timeout=10000000:flvflags=no_duration_filesize"
            return $0.contains(opts + ":tls_verify=1]" + #"rtmps://a.rtmps.youtube.com/live2/key\|1|"# + opts + "]" + #"rtmp://live.twitch.tv/app/key\[2\]"#)
        })
    }

    func testPublisherSelectsLiveFramesBeforeWritingCappedXFeeds() throws {
        var cadence = try XCTUnwrap(PublisherFrameCadence(sourceFPS: 60, publishingFPS: 30))
        let accepted = (0..<120).filter { frame in
            let jitter = frame.isMultiple(of: 3) ? 700_000 : 0
            return cadence.admitsFrame(at: UInt64(frame * 1_000_000_000 / 60 + jitter))
        }
        XCTAssertEqual(accepted, Array(stride(from: 0, to: 120, by: 2)))
        XCTAssertTrue(cadence.admitsFrame(at: 5_000_000_000))
        XCTAssertFalse(cadence.admitsFrame(at: 5_001_000_000))
        for preset in VideoQualityPreset.allCases {
            for platforms: [StreamingPlatform] in [[.x], [.youtube]] {
                let profile = PublishingProfile(preset: preset, platforms: platforms, latencyMode: .ultraLow)
                let fps = profile.fps
                let args = RTMPStreamer.buildFFmpegArguments(videoPipePath: "v", audioPipePath: "a", preset: preset,
                        encoder: .softwareX264, destinationURLs: ["rtmp://127.0.0.1/live/test"], platforms: platforms)
                let index = try XCTUnwrap(args.firstIndex(of: "-framerate"))
                XCTAssertEqual(args[index + 1], String(fps))
                // Output follows the admitted frames; FFmpeg must not duplicate frames to a constant rate.
                XCTAssertFalse(args.contains("-r"))
                XCTAssertEqual(args[try XCTUnwrap(args.firstIndex(of: "-fps_mode")) + 1], "vfr")
                XCTAssertEqual(PublisherFrameCadence(sourceFPS: preset.fps, publishingFPS: fps) == nil, fps == preset.fps)
            }
        }
    }

    /// The publisher's input is NV12. x264 encodes it directly, so no swscale pass runs
    /// between capture and encoder, and four slice threads replace one per core.
    /// Round 12 measured the CPU this saves.
    func testSoftwarePublisherPassesCaptureNV12StraightToX264() throws {
        for localFLV in [false, true] {
            let args = RTMPStreamer.buildFFmpegArguments(preset: .p720_30, encoder: .softwareX264,
                                                         destinationURLs: ["rtmp://127.0.0.1/live/test"], localFLV: localFLV)
            XCTAssertEqual(args[try XCTUnwrap(args.firstIndex(of: "-pix_fmt")) + 1], "nv12")
            XCTAssertEqual(args[try XCTUnwrap(args.firstIndex(of: "-c:v")) + 1], "libx264")
            XCTAssertEqual(args[try XCTUnwrap(args.firstIndex(of: "-threads")) + 1], "4")
        }
        let header = TimestampedCapture.nv12Header(width: 1280, height: 720, fps: 30)
        XCTAssertNotNil(header.range(of: Data("NV12".utf8)))
    }

    func testEncoderUsesInstalledCABundleAndRespectsCustomTrust() throws {
        let cert = TestStorage.root.appendingPathComponent("ss-ca-\(UUID())")
        try Data().write(to: cert)
        defer { try? FileManager.default.removeItem(at: cert) }
        XCTAssertEqual(RTMPStreamer.encoderEnvironment(["PATH": "/bin"], caBundle: cert.path),
                       ["PATH": "/bin", "SSL_CERT_FILE": cert.path])
        for variable in ["SSL_CERT_FILE", "SSL_CERT_DIR"] {
            let custom = [variable: "/configured"]
            XCTAssertEqual(RTMPStreamer.encoderEnvironment(custom, caBundle: cert.path), custom)
        }
        XCTAssertEqual(RTMPStreamer.encoderEnvironment([:], caBundle: cert.path + ".missing"), [:])
        let reporting = ["FFREPORT": "file=report.log", "SSL_CERT_DIR": "/trusted"]
        XCTAssertEqual(RTMPStreamer.encoderEnvironment(reporting, caBundle: cert.path),
                       ["SSL_CERT_DIR": "/trusted"])
    }

    func testRTMPSRequestsCertificateVerificationPerDestination() throws {
        func arguments(_ urls: [String]) -> [String] {
            RTMPStreamer.buildFFmpegArguments(videoPipePath: "v", audioPipePath: "a", preset: .p720_30,
                                               encoder: .softwareX264, destinationURLs: urls)
        }
        let tls = "rtmps://localhost:4443/live/fixture"
        let plain = "rtmp://localhost:1935/live/fixture"
        let single = arguments([tls])
        XCTAssertEqual(single[try XCTUnwrap(single.firstIndex(of: "-tls_verify")) + 1], "1")
        XCTAssertFalse(arguments([plain]).contains("-tls_verify"))
        let targets = try XCTUnwrap(arguments([tls, plain]).last).components(separatedBy: "|")
        XCTAssertEqual(targets.count, 2)
        XCTAssertTrue(targets[0].contains(":tls_verify=1]"))
        XCTAssertFalse(targets[1].contains("tls_verify"))
    }

    func testInvalidExplicitEncoderPathIsReported() {
        let folder = TestStorage.root
        XCTAssertNil(RTMPStreamer.detectFFmpegPath(customPath: folder.path))
        XCTAssertNil(RTMPStreamer.detectFFmpegPath(customPath: folder.appendingPathComponent(UUID().uuidString).path))
        XCTAssertEqual(RTMPStreamer.detectFFmpegPath(customPath: "  /bin/sh  "), "/bin/sh")
    }

    func testSecretRedactionInLogs() {
        let raw = "Opening 'rtmps://a.rtmps.youtube.com/live2/super-secret-key-123' for writing"
        let redacted = RTMPStreamer.redactSecrets(in: raw, secrets: ["super-secret-key-123"])
        XCTAssertFalse(redacted.contains("super-secret-key-123"))
        XCTAssertTrue(redacted.contains("••••••••"))
    }

    func testProgressLineParsing() {
        let line = "frame=  120 fps= 30 q=-0.0 size=    1420kB time=00:00:04.00 bitrate=2908.2kbits/s speed=1.00x"
        let parsed = RTMPStreamer.parseProgressLine(line)
        XCTAssertNotNil(parsed)
        XCTAssertEqual(parsed?.framesSent, 120)
        XCTAssertEqual(parsed?.fps, "30")
        XCTAssertEqual(parsed?.bitrate, "2908.2kbits/s")
        XCTAssertEqual(parsed?.speed, "1.00x")
    }

    func testProgressParserRejectsDiagnosticsAndNonnumericDisplayFields() {
        XCTAssertNil(RTMPStreamer.parseProgressLine("Opening stream with frame=1 fps=30"))
        XCTAssertNil(RTMPStreamer.parseProgressLine("frame=1 fps=fixture-text"))
        XCTAssertNil(RTMPStreamer.parseProgressLine("frame=1 fps=30 bitrate=fixture-text speed=1x"))
        XCTAssertNil(RTMPStreamer.parseProgressLine("frame=1 fps=30 speed=fixture-text"))
        let startup = RTMPStreamer.parseProgressLine("frame=1 fps=0.0 bitrate=N/A speed=N/A")
        XCTAssertEqual(startup?.framesSent, 1)
        XCTAssertEqual(startup?.bitrate, "N/A")
    }

    func testPrivateServerParametersDoNotAlterPublisherTelemetryOrFailedRoute() throws {
        let manager = FileManager.default
        let folder = TestStorage.root.appendingPathComponent("ss-telemetry-\(UUID())")
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: folder) }
        let encoder = folder.appendingPathComponent("fixture-encoder")
        let script = """
        #!/bin/sh
        printf '%s\\n' 'frame=  120 fps=30 bitrate=462.1kbits/s speed=1.00x' '[tee] Slave muxer #1 failed: fixture-key' >&2
        exit 1
        """
        try Data(script.utf8).write(to: encoder)
        try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: encoder.path)
        let publisher = RTMPStreamer()
        let progress = expectation(description: "Original numeric telemetry")
        let failure = expectation(description: "Correct disconnected route")
        let ended = expectation(description: "Fixture writer exited")
        publisher.onTelemetry = { telemetry in
            XCTAssertEqual(telemetry.framesSent, 120)
            XCTAssertEqual(telemetry.bitrate, "462.1kbits/s")
            progress.fulfill()
        }
        publisher.onDestinationFailure = { platform in
            XCTAssertEqual(platform, .twitch)
            failure.fulfill()
        }
        publisher.onLogLine = { line in XCTAssertFalse(line.contains("fixture-key")) }
        publisher.onTerminated = { _, _ in ended.fulfill() }
        let destinations = [StreamingPlatform.youtube, .twitch].map {
            StreamDestinationConfig(platform: $0, isEnabled: true,
                                    ingestURL: "rtmps://localhost/live?mode=a&v=1", streamKey: "fixture-key")
        }
        try publisher.start(destinations: destinations, preset: .p720_30, encoder: .softwareX264,
                            customFFmpegPath: encoder.path)
        wait(for: [progress, failure, ended], timeout: 3)
    }

    func testLimiterIsContinuousAndToleratesInvalidDeviceSamples() {
        XCTAssertGreaterThanOrEqual(AudioMixer.softClip(0.9201), AudioMixer.softClip(0.92))
        XCTAssertEqual(AudioMixer.softClip(-0.97), -AudioMixer.softClip(0.97))
        let (data, peak) = AudioMixer.mixToInt16PCM(systemSamples: [.nan, .infinity], micSamples: [0, 0],
                                                     systemGain: 1, micGain: 1, masterGain: 1)
        XCTAssertEqual(peak, 0)
        XCTAssertTrue(data.allSatisfy { $0 == 0 })
    }

    func testAudioMixerMixingAndSoftClipping() {
        let sys: [Float] = [0.5, -0.5, 0.8, -0.8]
        let mic: [Float] = [0.25, -0.25, 0.8, -0.8]

        let (data, peak) = AudioMixer.mixToInt16PCM(
            systemSamples: sys,
            micSamples: mic,
            systemGain: 1.0,
            micGain: 1.0,
            masterGain: 1.0
        )

        XCTAssertEqual(data.count, 4 * MemoryLayout<Int16>.size)
        XCTAssertLessThanOrEqual(peak, 1.0)
        XCTAssertGreaterThan(peak, 0.9)

        let (silentData, silentPeak) = AudioMixer.mixToInt16PCM(
            systemSamples: sys,
            micSamples: mic,
            systemGain: 1.0,
            micGain: 1.0,
            masterGain: 0.0
        )
        XCTAssertEqual(silentPeak, 0.0)
        XCTAssertTrue(silentData.allSatisfy { $0 == 0 })
    }

    func testFloatRingBufferWraparoundOverflowAndUnderrun() {
        var ring = FloatRingBuffer(capacity: 4)
        ring.push([1, 2, 3])
        XCTAssertEqual(ring.count, 3)

        let first = ring.pop(count: 2)
        XCTAssertEqual(first, [1, 2])
        XCTAssertEqual(ring.count, 1)

        // Wrap around and overflow oldest sample (3)
        ring.push([4, 5, 6, 7])
        XCTAssertEqual(ring.count, 4)
        let second = ring.pop(count: 6) // Request more than available -> zero padded
        XCTAssertEqual(second, [4, 5, 6, 7, 0, 0])
        XCTAssertEqual(ring.count, 0)
    }

    func testAudioResampling44100To48000() {
        // 441 frames at 44.1kHz = 10ms -> should resample to 480 frames at 48kHz
        var input = [Float](repeating: 0, count: 441 * 2)
        for i in 0..<441 {
            input[i * 2] = 0.5
            input[i * 2 + 1] = -0.25
        }
        let output = AudioMixer.resampleStereo(input, fromSampleRate: 44_100, toSampleRate: 48_000)
        XCTAssertEqual(output.count, 480 * 2)
        XCTAssertEqual(output[0], 0.5, accuracy: 0.001)
        XCTAssertEqual(output[1], -0.25, accuracy: 0.001)
        XCTAssertEqual(output[output.count - 2], 0.5, accuracy: 0.001)
        XCTAssertEqual(output[output.count - 1], -0.25, accuracy: 0.001)
    }

    func testDecode24BitSignedInterleavedPCM() {
        // 2 frames of mono 24-bit signed LE:
        // Frame 0: +0x400000 (+0.5 full scale) -> bytes [0x00, 0x00, 0x40]
        // Frame 1: -0x400000 (-0.5 full scale, 0xC00000) -> bytes [0x00, 0x00, 0xC0]
        let rawBytes: [UInt8] = [0x00, 0x00, 0x40, 0x00, 0x00, 0xC0]
        let decoded = rawBytes.withUnsafeBufferPointer { ptr in
            AudioMixer.decode24BitSignedInterleaved(ptr.baseAddress!, numFrames: 2, channels: 1)
        }
        XCTAssertEqual(decoded.count, 4)
        XCTAssertEqual(decoded[0], 0.5, accuracy: 0.001)
        XCTAssertEqual(decoded[1], 0.5, accuracy: 0.001) // mono upmixed to stereo
        XCTAssertEqual(decoded[2], -0.5, accuracy: 0.001)
        XCTAssertEqual(decoded[3], -0.5, accuracy: 0.001)
    }

    func testFrameBufferPoolReuseAndResize() {
        let pool = FrameBufferPool(maxPoolSize: 2)
        let buf1 = pool.acquire(byteCount: 1024)
        let ptr1 = buf1.pointer

        // Retain a second consumer reference (simultaneous stream + record)
        buf1.retain()
        buf1.recycle()
        // Should NOT be recycled yet while second consumer still holds it
        let bufOther = pool.acquire(byteCount: 1024)
        XCTAssertNotEqual(bufOther.pointer, ptr1)
        bufOther.recycle()

        // Final release returns buf1 to the pool
        buf1.recycle()
        let buf2 = pool.acquire(byteCount: 1024)
        XCTAssertEqual(buf2.pointer, ptr1, "Expected pool to reuse recycled buffer after all consumers release")
        buf2.recycle()

        let buf3 = pool.acquire(byteCount: 2048)
        XCTAssertEqual(buf3.byteCount, 2048)
        buf3.recycle()
    }

    func testLocalRecorderFFmpegArgumentsAndFilename() {
        let dir = URL(fileURLWithPath: "/tmp/recordings", isDirectory: true)
        let mp4URL = LocalRecorder.makeRecordingURL(in: dir, format: .mp4)
        XCTAssertTrue(mp4URL.lastPathComponent.hasPrefix("StreamShadows_"))
        XCTAssertEqual(mp4URL.pathExtension, "mp4")

        let mp4Args = LocalRecorder.buildFFmpegArguments(
            preset: .p1080_30,
            encoder: .hardwareVideoToolbox,
            format: .mp4,
            outputPath: mp4URL.path
        )
        XCTAssertTrue(mp4Args.contains("h264_videotoolbox"))
        XCTAssertTrue(mp4Args.contains("+frag_keyframe+empty_moov+default_base_moof"))
        XCTAssertEqual(mp4Args.last, mp4URL.path)
        for format in [RecordingFormat.mp4, .mov, .mkv] {
            for encoder in [VideoEncoderPreference.hardwareVideoToolbox, .softwareX264] {
                let args = LocalRecorder.buildFFmpegArguments(
                    preset: .p720_30, encoder: encoder, format: format, outputPath: mp4URL.path
                )
                XCTAssertEqual(args.drop(while: { $0 != "-g" }).dropFirst().first, format == .mkv ? "60" : "30")
            }
        }

        let mkvArgs = LocalRecorder.buildFFmpegArguments(
            preset: .p720_30,
            encoder: .softwareX264,
            format: .mkv,
            outputPath: "/tmp/recordings/out.mkv"
        )
        XCTAssertTrue(mkvArgs.contains("libx264"))
        XCTAssertFalse(mkvArgs.contains("-movflags"))
    }

    func testNoiseGateAttenuatesQuietNoiseAndPassesSpeech() {
        var gain: Float = 1.0
        let quietNoise: [Float] = [0.005, -0.004, 0.003, -0.002]
        // Run several chunks below threshold so gate closes
        var output = quietNoise
        for _ in 0..<20 {
            output = AudioMixer.applyNoiseGate(quietNoise, threshold: 0.05, currentGain: &gain)
        }
        XCTAssertLessThan(gain, 0.05)
        XCTAssertLessThan(abs(output.last ?? 1.0), 0.001)

        // Loud speech above threshold should open gate quickly
        let speech: [Float] = [0.4, -0.4, 0.5, -0.5]
        _ = AudioMixer.applyNoiseGate(speech, threshold: 0.05, currentGain: &gain)
        XCTAssertGreaterThan(gain, 0.8)
    }

    func testMeaningfulErrorLineDetection() {
        XCTAssertTrue(RTMPStreamer.isMeaningfulErrorLine("rtmps://a.rtmps.youtube.com/live2/••••: Connection refused"))
        XCTAssertTrue(RTMPStreamer.isMeaningfulErrorLine("Server returned 403 Forbidden (access denied)"))
        XCTAssertTrue(RTMPStreamer.isMeaningfulErrorLine("No space left on device"))
        XCTAssertFalse(RTMPStreamer.isMeaningfulErrorLine("Stream #0:0: Video: h264"))
    }

    func testDestinationRejectsInternalWhitespaceControlCharsAndExtractsURLSecrets() {
        let newlineKey = StreamDestinationConfig(
            platform: .youtube,
            isEnabled: true,
            ingestURL: "rtmps://a.rtmps.youtube.com/live2/",
            streamKey: "abc\ndef"
        )
        XCTAssertTrue(newlineKey.hasValidIngestURL)
        XCTAssertNil(newlineKey.fullRTMPURL)
        XCTAssertFalse(newlineKey.isReadyToStream)

        let spaceURL = StreamDestinationConfig(
            platform: .twitch,
            isEnabled: true,
            ingestURL: "rtmps://ingest.example.com/app live",
            streamKey: "key123"
        )
        XCTAssertFalse(spaceURL.hasValidIngestURL)
        XCTAssertNil(spaceURL.fullRTMPURL)

        let plain = StreamDestinationConfig(
            platform: .twitch,
            isEnabled: true,
            ingestURL: "rtmp://user:topsecret@live.twitch.tv/app/",
            streamKey: "key123"
        )
        XCTAssertFalse(plain.hasValidIngestURL)
        XCTAssertNil(plain.fullRTMPURL)
        XCTAssertThrowsError(try PublishingEndpoint(plain))
        XCTAssertTrue(StreamDestinationConfig.setupIssue(in: [plain])?.contains("Remove the login") == true)
        for url in ["rtmps://user@host.invalid/live", "rtmps://:pass@host.invalid/live", "rtmp://a%40b:p%40ss@host.invalid/live"] {
            var draft = plain
            draft.ingestURL = url
            XCTAssertFalse(draft.isReadyToStream)
            XCTAssertThrowsError(try PublishingEndpoint(draft))
        }
        XCTAssertFalse(plain.isEncryptedIngestURL)
        XCTAssertTrue(plain.urlSecretsToRedact.contains("topsecret"))
        let redacted = RTMPStreamer.redactSecrets(
            in: "Connecting to rtmp://user:topsecret@live.twitch.tv/app/key123",
            secrets: plain.urlSecretsToRedact + ["key123"]
        )
        XCTAssertFalse(redacted.contains("topsecret"))
        XCTAssertFalse(redacted.contains("key123"))

        let encrypted = StreamDestinationConfig(platform: .youtube, isEnabled: true, streamKey: "k")
        XCTAssertTrue(encrypted.isEncryptedIngestURL)
    }

    func testRecordingEstimateLabelAndNormalizedOutputURL() {
        XCTAssertEqual(VideoQualityPreset.p1080_30.recordingVideoBitrateKbps(highQuality: false), 8_000)
        XCTAssertEqual(VideoQualityPreset.p1080_30.recordingVideoBitrateKbps(highQuality: true), 24_000)
        XCTAssertTrue(VideoQualityPreset.p1080_60.recordingEstimateLabel(encoder: .hardwareVideoToolbox, highQuality: true).contains("40 Mbps"))
        XCTAssertTrue(VideoQualityPreset.p720_30.recordingEstimateLabel(encoder: .softwareX264, highQuality: false).contains("CRF 20"))

        let missingExt = URL(fileURLWithPath: "/tmp/my-take")
        XCTAssertEqual(LocalRecorder.normalizedOutputURL(missingExt, format: .mkv).pathExtension, "mkv")
        let explicitExt = URL(fileURLWithPath: "/tmp/my-take.mp4")
        XCTAssertEqual(LocalRecorder.normalizedOutputURL(explicitExt, format: .mp4).path, "/tmp/my-take.mp4")
    }

    func testFloatRingBufferPopIntoReuseAndWraparound() {
        var ring = FloatRingBuffer(capacity: 5)
        ring.push([10, 20, 30, 40])
        var scratch = [Float](repeating: -1, count: 3)
        ring.pop(into: &scratch)
        XCTAssertEqual(scratch, [10, 20, 30])
        ring.push([50, 60, 70])
        ring.pop(into: &scratch)
        XCTAssertEqual(scratch, [40, 50, 60])
        ring.pop(into: &scratch)
        XCTAssertEqual(scratch, [70, 0, 0])
        XCTAssertEqual(ring.count, 0)
    }

    func testHardwareAndSoftwareCBRArgumentsAndBuffering() {
        let nativeVTArgs = RTMPStreamer.buildFFmpegArguments(
            videoPipePath: "/tmp/v.fifo",
            audioPipePath: "/tmp/a.fifo",
            preset: .p1080_30,
            encoder: .hardwareVideoToolbox,
            destinationURLs: ["rtmps://a.rtmps.youtube.com/live2/key1"]
        )
        XCTAssertTrue(nativeVTArgs.contains("matroska"))
        XCTAssertTrue(nativeVTArgs.contains("copy"))
        XCTAssertTrue(nativeVTArgs.contains("-tcp_nodelay"))
        XCTAssertTrue(nativeVTArgs.contains("-max_interleave_delta"))

        let fallbackVTArgs = RTMPStreamer.buildFFmpegArguments(
            videoPipePath: "/tmp/v.fifo",
            audioPipePath: "/tmp/a.fifo",
            preset: .p1080_30,
            encoder: .hardwareVideoToolbox,
            destinationURLs: ["rtmps://a.rtmps.youtube.com/live2/key1"],
            useNativeVideoToolbox: false
        )
        XCTAssertTrue(fallbackVTArgs.contains("-constant_bit_rate"))
        XCTAssertTrue(fallbackVTArgs.contains("nv12"))
        XCTAssertTrue(fallbackVTArgs.contains("-prio_speed"))
        XCTAssertFalse(fallbackVTArgs.contains("-maxrate"), "VideoToolbox disables CBR when -maxrate is combined with -constant_bit_rate")

        let x264Args = RTMPStreamer.buildFFmpegArguments(
            videoPipePath: "/tmp/v.fifo",
            audioPipePath: "/tmp/a.fifo",
            preset: .p1080_30,
            encoder: .softwareX264,
            destinationURLs: [
                "rtmps://a.rtmps.youtube.com/live2/key1",
                "rtmps://a.live.x.com/x/key2"
            ],
            latencyMode: .ultraLow
        )
        XCTAssertTrue(x264Args.contains("-minrate"))
        XCTAssertTrue(x264Args.contains("-maxrate"))
        XCTAssertTrue(x264Args.contains { $0.contains("nal-hrd=cbr") })
        XCTAssertTrue(x264Args.contains { $0.contains("queue_size=90") })

        let balancedArgs = RTMPStreamer.buildFFmpegArguments(
            videoPipePath: "/tmp/v.fifo",
            audioPipePath: "/tmp/a.fifo",
            preset: .p1080_30,
            encoder: .softwareX264,
            destinationURLs: [
                "rtmps://a.rtmps.youtube.com/live2/key1",
                "rtmps://a.live.x.com/x/key2"
            ],
            latencyMode: .balanced
        )
        XCTAssertTrue(balancedArgs.contains { $0.contains("queue_size=180") })
    }

    func testNV12ConverterProducesValidBT709Planes() throws {
        let width = 64, height = 36
        let converter = try XCTUnwrap(NV12Converter(width: width, height: height))
        XCTAssertEqual(converter.nv12ByteCount, width * height * 3 / 2)

        // Bright white BGRA frame -> Y near 235, Cb/Cr near 128
        let white = [UInt8](repeating: 255, count: width * height * 4)
        let whitePtr = white.withUnsafeBytes { raw in
            converter.convertBGRA(raw.baseAddress!, byteCount: raw.count)
        }
        let yWhite = try XCTUnwrap(whitePtr).load(as: UInt8.self)
        let cbWhite = try XCTUnwrap(whitePtr).load(fromByteOffset: width * height, as: UInt8.self)
        XCTAssertGreaterThanOrEqual(yWhite, 230)
        XCTAssertEqual(Int(cbWhite), 128, accuracy: 2)

        // Black BGRA frame -> Y near 16
        var black = [UInt8](repeating: 0, count: width * height * 4)
        for i in stride(from: 3, to: black.count, by: 4) { black[i] = 255 }
        let blackPtr = black.withUnsafeBytes { raw in
            converter.convertBGRA(raw.baseAddress!, byteCount: raw.count)
        }
        let yBlack = try XCTUnwrap(blackPtr).load(as: UInt8.self)
        XCTAssertLessThanOrEqual(yBlack, 20)
    }

    func testAutoAudioDuckingAttenuatesWhenSpeakingAndReleases() {
        var gain: Float = 1.0
        let speech = [Float](repeating: 0.35, count: 64)
        for _ in 0..<10 {
            _ = AudioMixer.stepDuckingGain(micSamples: speech, micGain: 1.0, duckingAmount: 0.5, currentGain: &gain)
        }
        XCTAssertLessThan(gain, 0.55)

        let silence = [Float](repeating: 0, count: 64)
        for _ in 0..<80 {
            _ = AudioMixer.stepDuckingGain(micSamples: silence, micGain: 1.0, duckingAmount: 0.5, currentGain: &gain)
        }
        XCTAssertGreaterThan(gain, 0.95)
    }

    func testStreamHealthAndBitrateTelemetryParsing() {
        let healthy = StreamTelemetry(fps: "60", bitrate: "5950.4kbits/s", speed: "1.00x", framesSent: 600, droppedFrames: 0)
        XCTAssertEqual(healthy.bitrateKbps ?? 0, 5950.4, accuracy: 0.1)
        XCTAssertEqual(healthy.speedMultiplier ?? 0, 1.0, accuracy: 0.01)
        XCTAssertEqual(healthy.healthLevel(targetBitrateKbps: 6000, hasFailedDestination: false), .excellent)

        let fair = StreamTelemetry(fps: "58", bitrate: "4200kbits/s", speed: "0.94x", framesSent: 600, droppedFrames: 5)
        XCTAssertEqual(fair.healthLevel(targetBitrateKbps: 6000, hasFailedDestination: false), .fair)

        let poor = StreamTelemetry(fps: "40", bitrate: "2000kbits/s", speed: "0.80x", framesSent: 600, droppedFrames: 40)
        XCTAssertEqual(poor.healthLevel(targetBitrateKbps: 6000, hasFailedDestination: false), .poor)
        XCTAssertEqual(healthy.healthLevel(targetBitrateKbps: 6000, hasFailedDestination: true), .poor)
    }

    func testStreamLatencyModesAndMatroskaH264Header() throws {
        XCTAssertEqual(PublishingProfile(preset: .p1080_30, platforms: [.youtube], latencyMode: .ultraLow).keyframeSeconds, 1)
        XCTAssertEqual(PublishingProfile(preset: .p1080_30, platforms: [.youtube], latencyMode: .balanced).keyframeSeconds, 2)
        XCTAssertEqual(PublishingProfile(preset: .p1080_30, platforms: [.x], latencyMode: .ultraLow).keyframeSeconds, 3)
        XCTAssertEqual(PublishingProfile(preset: .p1080_30, platforms: [.x, .youtube], latencyMode: .ultraLow).keyframeSeconds, 1)

        let avcC = Data([0x01, 0x42, 0x00, 0x1F, 0xFF, 0xE1, 0x00, 0x04, 0x67, 0x42, 0x00, 0x1F, 0x01, 0x00, 0x02, 0x68, 0xCE])
        let header = TimestampedCapture.encodedH264Header(width: 1280, height: 720, fps: 30, avcC: avcC)
        XCTAssertTrue(header.range(of: Data("V_MPEG4/ISO/AVC".utf8)) != nil)
        XCTAssertTrue(header.range(of: Data("A_PCM/INT/LIT".utf8)) != nil)
        XCTAssertTrue(header.range(of: avcC) != nil)

        let keyPrefix = TimestampedCapture.packetPrefix(video: true, milliseconds: 100, bytes: 32, keyframe: true)
        let interPrefix = TimestampedCapture.packetPrefix(video: true, milliseconds: 133, bytes: 32, keyframe: false)
        XCTAssertEqual(keyPrefix.last, 0x80)
        XCTAssertEqual(interPrefix.last, 0x00)
    }

    func testVideoToolboxSeparatesSameMillisecondFramesAndResumesCaptureTime() throws {
        final class PacketTimes: @unchecked Sendable {
            private let lock = NSLock()
            private var times: [UInt64] = []
            func append(_ timestamp: UInt64) { lock.withLock { times.append(timestamp) } }
            var all: [UInt64] { lock.withLock { times } }
        }
        let times = PacketTimes()
        let start = DispatchTime.now().uptimeNanoseconds
        let encoder = try XCTUnwrap(VideoToolboxEncoder(width: 320, height: 180, fps: 60,
                                                       bitrateKbps: 1_000, originNs: start) {
            times.append($0.timestampMs)
        })
        let pool = FrameBufferPool()
        for (i, us) in [0, 146_006, 146_970, 179_000].enumerated() {
            let frame = pool.acquire(byteCount: 320 * 180 * 4)
            memset(frame.pointer, Int32(30 * i), frame.byteCount)
            encoder.encode(buffer: frame, captureTimeNs: start + UInt64(us) * 1_000)
            frame.recycle()
        }
        encoder.flushAndInvalidate()
        XCTAssertEqual(times.all, [0, 146, 147, 179])
    }

    func testNativeVideoToolboxEncoderProducesAVCCKeyframeAndHeader() throws {
        final class PacketBox: @unchecked Sendable {
            private let lock = NSLock()
            private var value: VideoToolboxEncoder.EncodedPacket?
            func storeIfEmpty(_ packet: VideoToolboxEncoder.EncodedPacket) -> Bool {
                lock.withLock {
                    guard value == nil else { return false }
                    value = packet
                    return true
                }
            }
            var packet: VideoToolboxEncoder.EncodedPacket? { lock.withLock { value } }
        }

        let received = expectation(description: "VideoToolbox emitted encoded keyframe")
        let box = PacketBox()
        let encoder = try XCTUnwrap(VideoToolboxEncoder(
            width: 320,
            height: 180,
            fps: 30,
            bitrateKbps: 1000,
            keyframeIntervalSeconds: 1,
            latencyMode: .ultraLow
        ) { packet in
            if box.storeIfEmpty(packet) { received.fulfill() }
        })
        defer { encoder.invalidate() }

        let pool = FrameBufferPool(maxPoolSize: 2)
        let frame = pool.acquire(byteCount: 320 * 180 * 4)
        memset(frame.pointer, 0x80, frame.byteCount)
        encoder.encode(buffer: frame, forceKeyframe: true)
        frame.recycle()
        encoder.flushAndInvalidate()

        wait(for: [received], timeout: 5)
        let packet = try XCTUnwrap(box.packet)
        XCTAssertTrue(packet.isKeyframe)
        XCTAssertNotNil(packet.avccHeader)
        XCTAssertFalse(packet.payload.isEmpty)
        XCTAssertLessThan(packet.encodeLatencyMs, 500)
    }
}
