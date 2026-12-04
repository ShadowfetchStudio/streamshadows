import XCTest
@testable import StreamShadows

final class StreamShadowsTests: XCTestCase {
    func test1440pCaptureKeepsFullSizeUnlessPublishingToX() throws {
        for includesX in [false, true] {
            let args = RTMPStreamer.buildFFmpegArguments(videoPipePath: "video", audioPipePath: "audio",
                preset: .p1440_60, encoder: .softwareX264, destinationURLs: ["rtmp://127.0.0.1/live/test"],
                includesX: includesX)
            func value(_ flag: String) throws -> String { args[try XCTUnwrap(args.firstIndex(of: flag)) + 1] }
            XCTAssertEqual(try value("-video_size"), "2560x1440")
            XCTAssertEqual(try value("-r"), includesX ? "30" : "60")
            XCTAssertEqual(try value("-b:v"), includesX ? "4500k" : "12000k")
            XCTAssertEqual(try value("-vf").contains("scale=1920:1080"), includesX)
        }
    }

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
        XCTAssertTrue(singleArgs.contains("h264_videotoolbox"))
        XCTAssertTrue(singleArgs.contains("flv"))
        XCTAssertFalse(singleArgs.contains("tee"))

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
            $0.contains(#"[f=flv:onfail=ignore:rw_timeout=10000000:flvflags=no_duration_filesize]rtmps://a.rtmps.youtube.com/live2/key\|1|[f=flv:onfail=ignore:rw_timeout=10000000:flvflags=no_duration_filesize]rtmp://live.twitch.tv/app/key\[2\]"#)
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
            for includesX in [true, false] {
                let fps = includesX && (preset == .p1080_60 || preset == .p1440_60) ? 30 : preset.fps
                let args = RTMPStreamer.buildFFmpegArguments(videoPipePath: "v", audioPipePath: "a", preset: preset,
                        encoder: .softwareX264, destinationURLs: ["rtmp://127.0.0.1/live/test"], includesX: includesX)
                for flag in ["-framerate", "-r"] {
                    let index = try XCTUnwrap(args.firstIndex(of: flag))
                    XCTAssertEqual(args[index + 1], String(fps))
                }
                XCTAssertEqual(PublisherFrameCadence(sourceFPS: preset.fps, publishingFPS: fps) == nil, fps == preset.fps)
            }
        }
    }

    func testEncoderUsesInstalledCABundleAndRespectsCustomTrust() throws {
        let cert = FileManager.default.temporaryDirectory.appendingPathComponent("ss-ca-\(UUID())")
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

    func testInvalidExplicitEncoderPathIsReported() {
        let folder = FileManager.default.temporaryDirectory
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
        XCTAssertTrue(plain.hasValidIngestURL)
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
        let vtArgs = RTMPStreamer.buildFFmpegArguments(
            videoPipePath: "/tmp/v.fifo",
            audioPipePath: "/tmp/a.fifo",
            preset: .p1080_30,
            encoder: .hardwareVideoToolbox,
            destinationURLs: ["rtmps://a.rtmps.youtube.com/live2/key1"]
        )
        XCTAssertTrue(vtArgs.contains("-constant_bit_rate"))
        XCTAssertTrue(vtArgs.contains("nv12"))
        XCTAssertTrue(vtArgs.contains("-prio_speed"))
        XCTAssertFalse(vtArgs.contains("-maxrate"), "VideoToolbox disables CBR when -maxrate is combined with -constant_bit_rate")

        let x264Args = RTMPStreamer.buildFFmpegArguments(
            videoPipePath: "/tmp/v.fifo",
            audioPipePath: "/tmp/a.fifo",
            preset: .p1080_30,
            encoder: .softwareX264,
            destinationURLs: [
                "rtmps://a.rtmps.youtube.com/live2/key1",
                "rtmps://a.live.x.com/x/key2"
            ]
        )
        XCTAssertTrue(x264Args.contains("-minrate"))
        XCTAssertTrue(x264Args.contains("-maxrate"))
        XCTAssertTrue(x264Args.contains { $0.contains("nal-hrd=cbr") })
        XCTAssertTrue(x264Args.contains { $0.contains("queue_size=240") })
        XCTAssertTrue(vtArgs.contains("nv12"))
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
}
