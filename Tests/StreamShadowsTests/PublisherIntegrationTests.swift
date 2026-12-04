import XCTest
import CoreVideo
import Darwin
import os
@testable import StreamShadows

/// Real FFmpeg, real local RTMP sockets, synthetic video/audio. Never reads stream keys.
final class PublisherIntegrationTests: XCTestCase {
    private struct MediaTrack: Decodable {
        var codec_name: String
        var width: Int?
        var height: Int?
        var sample_rate: String?
        var channels: Int?
        var nb_read_frames: String?
        var has_b_frames: Int?
        var start_time: String?
    }

    private struct Probe: Decodable {
        var streams: [MediaTrack]
        var format: [String: String]
    }

    private func executable(_ name: String) throws -> String {
        if name == "ffmpeg", let path = RTMPStreamer.detectFFmpegPath() { return path }
        let paths = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":")
        guard let path = paths.map({ "\($0)/\(name)" }).first(where: FileManager.default.isExecutableFile) else {
            throw XCTSkip("Install \(name) to run the media integration suite.")
        }
        return path
    }

    private func port() throws -> UInt16 {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(fd) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let success = withUnsafeMutablePointer(to: &address) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, size) == 0 && getsockname(fd, $0, &size) == 0
            }
        }
        return try XCTUnwrap(success ? UInt16(bigEndian: address.sin_port) : nil)
    }

    @discardableResult
    private func inspect(_ url: URL, preset: VideoQualityPreset, fps: Int, duration: Double, live: Bool, recovered: Bool = false) throws -> (video: Double, audio: Double) {
        let probe = Process()
        probe.executableURL = URL(fileURLWithPath: try executable("ffprobe"))
        probe.arguments = ["-v","error","-count_frames","-show_entries",
                           "stream=codec_name,width,height,sample_rate,channels,nb_read_frames,has_b_frames,start_time:format=duration",
                           "-of","json",url.path]
        let pipe = Pipe()
        probe.standardOutput = pipe
        try probe.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        probe.waitUntilExit()
        XCTAssertEqual(probe.terminationStatus, 0, url.lastPathComponent)
        let result = try JSONDecoder().decode(Probe.self, from: data)
        let video = try XCTUnwrap(result.streams.first { $0.codec_name == "h264" })
        let audio = try XCTUnwrap(result.streams.first { $0.codec_name == "aac" })
        XCTAssertEqual(video.width, preset.width)
        XCTAssertEqual(video.height, preset.height)
        XCTAssertEqual(audio.sample_rate, "48000")
        XCTAssertEqual(audio.channels, 2)
        if live { XCTAssertEqual(video.has_b_frames, 0) }
        let seconds = try XCTUnwrap(Double(result.format["duration"] ?? ""))
        let frames = try XCTUnwrap(Int(video.nb_read_frames ?? ""))
        let audioFrames = try XCTUnwrap(Int(audio.nb_read_frames ?? ""))
        let videoSeconds = Double(frames) / Double(fps)
        let audioSeconds = Double(audioFrames * 1024) / 48000
        if recovered {
            XCTAssertGreaterThan(frames, fps * 2, "Expected more than two seconds of decoded video after reconnect")
        } else {
            XCTAssertGreaterThan(seconds, duration * 0.75)
            XCTAssertLessThan(seconds, duration + 0.7)
        }
        XCTAssertLessThan(abs(videoSeconds - audioSeconds), max(0.4, duration * 0.04),
                          "\(url.lastPathComponent) decoded video \(videoSeconds)s and audio \(audioSeconds)s")
        let bytes = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        let starts = (video: try XCTUnwrap(Double(video.start_time ?? "")),
                      audio: try XCTUnwrap(Double(audio.start_time ?? "")))
        print("MEDIA bytes=\(bytes) \(url.lastPathComponent) seconds=\(seconds) videoFrames=\(frames) audioFrames=\(audioFrames) starts=\(starts)")
        return starts
    }

    private func checkRecoveryMarker(in file: URL, fps: Int, ffmpeg: String,
                                     starts: (video: Double, audio: Double)) throws {
        func decode(_ arguments: [String]) throws -> Data {
            let proc = Process()
            let pipe = Pipe()
            proc.executableURL = URL(fileURLWithPath: ffmpeg)
            proc.arguments = ["-v", "error", "-i", file.path] + arguments + ["pipe:1"]
            proc.standardOutput = pipe
            try proc.run()
            let bytes = pipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            XCTAssertEqual(proc.terminationStatus, 0)
            return bytes
        }
        let pixels = try decode(["-map", "0:v:0", "-vf", "scale=1:1", "-pix_fmt", "gray", "-fps_mode", "passthrough", "-f", "rawvideo"])
        let pcm = try decode(["-map", "0:a:0", "-ac", "1", "-ar", "8000", "-f", "s16le"])
        let flash = try XCTUnwrap(pixels.firstIndex { $0 > 230 })
        let tone = try XCTUnwrap(pcm.withUnsafeBytes {
            $0.bindMemory(to: Int16.self).firstIndex { abs(Int($0)) > 2_000 }
        })
        let videoTime = starts.video + Double(flash) / Double(fps)
        let audioTime = starts.audio + Double(tone) / 8000
        let offset = videoTime - audioTime
        print("Decoded flash/tone offset (\(file.lastPathComponent)): \(offset) seconds")
        XCTAssertLessThan(abs(offset), 0.25, "A lost PCM interval must not shift subsequent speech")
    }

    enum EncoderLoad { case normal, suspended, slowFilter }

    func runPipeline(_ platforms: [StreamingPlatform], preset: VideoQualityPreset, encoder: VideoEncoderPreference,
                     format: RecordingFormat, seconds: Double, offline: StreamingPlatform? = nil,
                     disconnect: StreamingPlatform? = nil, restoreDestination: Bool = false, highQuality: Bool = false, encoderLoad: EncoderLoad = .normal) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ss-health-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let ffmpeg = try executable("ffmpeg")
        var publisherBinary = ffmpeg
        let pidFile = folder.appendingPathComponent("publisher.pid")
        if encoderLoad != .normal {
            let launcher = folder.appendingPathComponent("publisher")
            try FileManager.default.createSymbolicLink(atPath: folder.appendingPathComponent("engine").path,
                                                       withDestinationPath: ffmpeg)
            let script = encoderLoad == .slowFilter ? #"""
            #!/usr/bin/env python3
            import os
            import sys
            from pathlib import Path
            args = sys.argv[1:]
            index = args.index("-vf") + 1
            # Charge processing time before the normal video filter, without changing its output pixels.
            args[index] = "realtime=speed=0.90," + args[index]
            os.execv(Path(__file__).with_name("engine"), ["ffmpeg", *args])
            """# : #"""
            #!/bin/sh
            echo "$$" > "${0}.pid"
            exec "${0%/*}/engine" "$@"
            """#
            try Data(script.utf8).write(to: launcher)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: launcher.path)
            publisherBinary = launcher.path
        }
        _ = try executable("ffprobe")
        var receivers: [(Process, URL)] = []
        defer { for (process, _) in receivers where process.isRunning { kill(process.processIdentifier, SIGKILL) } }
        var destinations: [StreamDestinationConfig] = []
        func listen(_ dest: StreamDestinationConfig, to url: URL) throws -> Process {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: ffmpeg)
            process.arguments = ["-nostdin","-loglevel","error","-rw_timeout","3000000","-listen","1","-probesize","32768","-analyzeduration","1",
                                 "-i",try XCTUnwrap(dest.fullRTMPURL),"-c","copy","-flush_packets","1",url.path]
            process.standardError = FileHandle.nullDevice
            try process.run()
            return process
        }
        for platform in platforms {
            let base = "rtmp://127.0.0.1:\(try port())/live"
            let dest = StreamDestinationConfig(platform: platform, isEnabled: true, ingestURL: base, streamKey: "local-test")
            destinations.append(dest)
            if platform == offline { continue }
            let url = folder.appendingPathComponent("\(platform.rawValue).flv")
            let process = try listen(dest, to: url)
            receivers.append((process, url))
        }
        Thread.sleep(forTimeInterval: 0.3)
        let streamer = RTMPStreamer()
        let recorder = LocalRecorder()
        let compositor = FrameCompositor()
        let mixer = AudioMixer()
        let recDone = expectation(description: "recording finalized")
        let streamDone = expectation(description: "publisher closed")
        let failedPlatform = restoreDestination ? nil : offline ?? disconnect
        let failure = failedPlatform.map { expectation(description: "\($0.displayName) failure reported") }
        streamer.onDestinationFailure = { platform in
            XCTAssertEqual(platform, failedPlatform)
            failure?.fulfill()
        }
        let expectedRecording = folder.appendingPathComponent("record.\(format.rawValue)")
        recorder.onFinished = { url, _, error in
            XCTAssertNil(error)
            XCTAssertEqual(url, expectedRecording)
            recDone.fulfill()
        }
        streamer.onTerminated = { _, error in
            XCTAssertNil(error)
            streamDone.fulfill()
        }
        let poolStart = Date()
        compositor.onEncodedVideoFrame = { buffer in
            buffer.retain()
            streamer.writeVideoFrame(buffer)
            recorder.writeVideoFrame(buffer)
        }
        let marking = OSAllocatedUnfairLock(initialState: false)
        let wave = (0..<AudioMixer.chunkFrames).flatMap { index -> [Int16] in
            let sample = Int16(12_000 * sin(Double(index) * .pi / 24))
            return [sample, sample]
        }
        let tone = wave.withUnsafeBytes { Data($0) }
        mixer.onMixedPCMFrame = { data in
            recorder.writeAudioFrame(data)
            streamer.writeAudioFrame(marking.withLock { $0 } ? tone : data)
        }
        var config = CompositorConfig()
        config.width = preset.width
        config.height = preset.height
        config.fps = preset.fps
        config.mode = .screenWithCameraPiP
        config.isStreaming = true
        config.isPreviewPaused = true
        let patterns: [CVPixelBuffer] = try (0..<12).map { phase in
            var pixel: CVPixelBuffer?
            XCTAssertEqual(CVPixelBufferCreate(nil, 256, 144, kCVPixelFormatType_32BGRA, nil, &pixel), kCVReturnSuccess)
            let buffer = try XCTUnwrap(pixel)
            CVPixelBufferLockBaseAddress(buffer, [])
            let stride = CVPixelBufferGetBytesPerRow(buffer) / 4
            let pixels = try XCTUnwrap(CVPixelBufferGetBaseAddress(buffer)).assumingMemoryBound(to: UInt32.self)
            for y in 0..<144 {
                for x in 0..<256 {
                    let wave = UInt32((x * 3 + y * 7 + phase * 19) & 255)
                    pixels[y * stride + x] = 0xff000000 | (wave << 16) | ((255 - wave) << 8) | UInt32(x)
                }
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            return buffer
        }
        var white: CVPixelBuffer?
        if encoderLoad != .normal {
            XCTAssertEqual(CVPixelBufferCreate(nil, 256, 144, kCVPixelFormatType_32BGRA, nil, &white), kCVReturnSuccess)
            let flash = try XCTUnwrap(white)
            CVPixelBufferLockBaseAddress(flash, [])
            memset(CVPixelBufferGetBaseAddress(flash), 255, CVPixelBufferGetBytesPerRow(flash) * 144)
            CVPixelBufferUnlockBaseAddress(flash, [])
        }
        compositor.updateCameraFrame(patterns[0])
        compositor.updateScreenFrame(patterns[1])
        compositor.updateConfig(config)
        var mix = AudioMixerSettings()
        mix.isStreaming = true
        mixer.updateSettings(mix)
        try recorder.start(outputURL: expectedRecording, format: format, preset: preset, encoder: encoder, customFFmpegPath: ffmpeg, highQuality: highQuality)
        if !platforms.isEmpty {
            try streamer.start(destinations: destinations, preset: preset, encoder: encoder, customFFmpegPath: publisherBinary)
        } else {
            streamDone.fulfill()
        }
        compositor.start()
        mixer.start()
        let start = Date()
        var firstPacket: Double?
        var stalled = false
        var disconnected = false
        var replacementURL: URL?
        var tick = 0
        while Date().timeIntervalSince(start) < seconds {
            if let disconnect, !disconnected, Date().timeIntervalSince(start) >= 2,
               let (peer, _) = receivers.first(where: { $0.1.deletingPathExtension().lastPathComponent == disconnect.rawValue }) {
                kill(peer.processIdentifier, SIGKILL)
                disconnected = true
            }
            if restoreDestination, replacementURL == nil, offline != nil || disconnected,
               Date().timeIntervalSince(start) >= (offline == nil ? 3 : 1),
               let dest = destinations.first(where: { $0.platform == (offline ?? disconnect) }) {
                let url = folder.appendingPathComponent("recovered.flv")
                let process = try listen(dest, to: url)
                receivers.append((process, url))
                replacementURL = url
            }
            compositor.updateScreenFrame(patterns[tick % patterns.count])
            compositor.updateCameraFrame(patterns[(tick + 3) % patterns.count])
            if tick % 12 == 0 {
                let step = tick / 12
                config.pipPosition = PiPPosition.allCases[step % 4]
                config.pipShape = PiPShape.allCases[step % 3]
                config.pipSize = PiPSize.allCases[step % 3]
                config.mode = StreamSourceMode.allCases[step % 3]
                config.mirrorCamera = step.isMultiple(of: 2)
                compositor.updateConfig(config)
            }
            if encoderLoad != .normal {
                let elapsed = Date().timeIntervalSince(start)
                if encoderLoad == .suspended && !stalled && elapsed >= 5 {
                    let pidText = try String(contentsOf: pidFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
                    let pid = try XCTUnwrap(Int32(pidText))
                    guard pid > 1, kill(pid, SIGSTOP) == 0 else { throw POSIXError(.ESRCH) }
                    // Only the disposable publisher stops. Capture, both receivers and recording continue.
                    Thread.sleep(forTimeInterval: 1.8)
                    XCTAssertEqual(kill(pid, SIGCONT), 0)
                    stalled = true
                }
                let markerWindow = encoderLoad == .suspended ? 8.5..<9.0 : 5.5..<6.3
                let flash = markerWindow.contains(elapsed)
                if flash, let white {
                    config.mode = .screenOnly
                    compositor.updateConfig(config)
                    compositor.updateScreenFrame(white)
                }
                marking.withLock { $0 = flash }
            }
            tick += 1
            if firstPacket == nil, let output = receivers.first?.1,
               let attrs = try? FileManager.default.attributesOfItem(atPath: output.path),
               let size = attrs[.size] as? NSNumber, size.intValue > 1024 {
                firstPacket = Date().timeIntervalSince(poolStart)
            }
            Thread.sleep(forTimeInterval: 0.04)
        }
        // Pause recording while the live feeds continue, then resume.
        recorder.setPaused(true)
        Thread.sleep(forTimeInterval: 0.65)
        recorder.setPaused(false)
        Thread.sleep(forTimeInterval: 0.4)
        compositor.stop()
        mixer.stop()
        recorder.stop()
        if !platforms.isEmpty { streamer.stop() }
        wait(for: [recDone, streamDone] + [failure].compactMap { $0 }, timeout: 10)
        try inspect(expectedRecording, preset: preset, fps: preset.fps, duration: seconds + 0.4, live: false)
        for (receiver, url) in receivers {
            if url.deletingPathExtension().lastPathComponent == disconnect?.rawValue { continue }
            let deadline = Date().addingTimeInterval(8)
            while receiver.isRunning && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
            XCTAssertFalse(receiver.isRunning, "Receiver did not observe disconnect: \(url.lastPathComponent)")
            guard FileManager.default.fileExists(atPath: url.path) else {
                XCTFail("No media received at \(url.lastPathComponent)")
                continue
            }
            let output = preset.publishingPreset(includesX: platforms.contains(.x))
            let starts = try inspect(url, preset: output, fps: output.fps,
                        duration: seconds + 1.05, live: true, recovered: url == replacementURL)
            if encoderLoad == .slowFilter || (encoderLoad == .suspended && url != replacementURL) {
                try checkRecoveryMarker(in: url, fps: output.fps, ffmpeg: ffmpeg, starts: starts)
            }
        }
        if !receivers.isEmpty {
            let latency = try XCTUnwrap(firstPacket)
            print("LOCAL first media bytes=\(latency)s \(preset.rawValue) \(encoder.rawValue) drops=\(streamer.droppedVideoFrames)")
            XCTAssertLessThan(latency, 3)
        }
    }

    func testPublisherKeepsSpecificFailureAndClearsItForNextSession() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ss-diagnostics-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let publisher = RTMPStreamer()
        let key = "private|fixture"
        let dest = StreamDestinationConfig(platform: .youtube, isEnabled: true, ingestURL: "rtmp://127.0.0.1/live", streamKey: key)
        let encoder = folder.appendingPathComponent("encoder")
        let summary = "Error opening output files: Input/output error"
        let sanitized = "Server error: unauthorized ••••••••"
        let causes = [("TLS certificate verify failed", "TLS certificate verify failed"),
                      ("Server error: unauthorized \(key)", sanitized),
                      ("Server error: unauthorized \(RTMPStreamer.escapeTeeTarget(key))", sanitized),
                      (summary, summary)]
        for (cause, expected) in causes {
            let script = "#!/bin/sh\nprintf '%s\\n%s' '\(cause)' '\(summary)' >&2\nexit 1\n"
            try Data(script.utf8).write(to: encoder)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: encoder.path)
            let ended = expectation(description: "Received the current encoder's failure")
            publisher.onTerminated = { code, message in
                XCTAssertNotEqual(code, 0)
                XCTAssertEqual(message, "Stream failed: " + expected)
                ended.fulfill()
            }
            try publisher.start(destinations: [dest], preset: .p720_30, encoder: .softwareX264, customFFmpegPath: encoder.path)
            wait(for: [ended], timeout: 3)
        }
    }

    func testRecorderKeepsSplitEncoderCauseAheadOfExitSummary() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ss-recorder-diagnostics-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let script = """
        #!/bin/sh
        printf '%s' 'Cannot create compression ' >&2
        sleep 0.05
        printf '%s\\r%s' 'session: -12903' 'Nothing was written into output file' >&2
        exit 1
        """
        let encoder = folder.appendingPathComponent("encoder")
        try Data(script.utf8).write(to: encoder)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: encoder.path)
        let done = expectation(description: "Recorder reports the hardware failure")
        let recorder = LocalRecorder()
        recorder.onFinished = { url, code, message in
            XCTAssertNil(url)
            XCTAssertEqual(code, 1)
            XCTAssertEqual(message, "Recording failed: Cannot create compression session: -12903")
            done.fulfill()
        }
        try recorder.start(outputURL: folder.appendingPathComponent("record.mp4"), format: .mp4,
                           preset: .p720_30, encoder: .hardwareVideoToolbox, customFFmpegPath: encoder.path)
        wait(for: [done], timeout: 3)
    }

    func testActiveEncodersRejectASecondStart() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ss-lifecycle-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let encoder = folder.appendingPathComponent("encoder")
        try Data("#!/bin/sh\nexec /bin/sleep 1\n".utf8).write(to: encoder)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: encoder.path)

        let recorder = LocalRecorder()
        let publisher = RTMPStreamer()
        let output = folder.appendingPathComponent("take.mp4")
        let target = StreamDestinationConfig(platform: .youtube, isEnabled: true,
                                             ingestURL: "rtmp://127.0.0.1/live", streamKey: "local-test")
        func startRecorder() throws {
            try recorder.start(outputURL: output, format: .mp4, preset: .p720_30,
                               encoder: .softwareX264, customFFmpegPath: encoder.path)
        }
        func startPublisher() throws {
            try publisher.start(destinations: [target], preset: .p720_30, encoder: .softwareX264,
                                customFFmpegPath: encoder.path)
        }

        try startRecorder()
        try startPublisher()
        defer { recorder.stopAndWait(); publisher.stopAndWait() }
        let originalStagingURL = try XCTUnwrap(recorder.inProgressURL)
        XCTAssertThrowsError(try startRecorder())
        XCTAssertEqual(recorder.inProgressURL, originalStagingURL)
        XCTAssertThrowsError(try startPublisher())
        recorder.stop()
        XCTAssertThrowsError(try startRecorder(), "The first take is still finalizing")
        recorder.stopAndWait()
        publisher.stopAndWait()
        XCTAssertNoThrow(try startRecorder())
        XCTAssertNoThrow(try startPublisher())
    }

    func testStartupFailureProtectsPreviousTake() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ss-startup-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let previous = Data("previous recording".utf8)
        let output = folder.appendingPathComponent("take.mp4")
        try previous.write(to: output)
        let stalledEncoder = folder.appendingPathComponent("stall")
        try Data("#!/bin/sh\nexec /bin/sleep 60\n".utf8).write(to: stalledEncoder)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: stalledEncoder.path)
        let recorder = LocalRecorder()
        let streamer = RTMPStreamer()
        let recordingFailure = expectation(description: "record failure")
        let publishingFailure = expectation(description: "stream failure")
        recorder.onFinished = { url, _, error in
            XCTAssertNil(url)
            XCTAssertNotNil(error)
            recordingFailure.fulfill()
        }
        streamer.onTerminated = { _, error in
            XCTAssertTrue(error?.contains("input") == true)
            publishingFailure.fulfill()
        }
        try recorder.start(outputURL: output, format: .mp4, preset: .p720_30, encoder: .softwareX264,
                           customFFmpegPath: stalledEncoder.path)
        try streamer.start(destinations: [StreamDestinationConfig(platform: .youtube, isEnabled: true,
                           ingestURL: "rtmp://127.0.0.1/live", streamKey: "local-test")],
                           preset: .p720_30, encoder: .softwareX264, customFFmpegPath: stalledEncoder.path)
        recorder.stopAndWait(timeout: 0.25)
        wait(for: [recordingFailure, publishingFailure], timeout: 8)
        XCTAssertEqual(try Data(contentsOf: output), previous)
    }

    func testDecodedLoopbackLatency() throws {
        try verifyDecodedLoopbackLatency(encoder: .hardwareVideoToolbox)
    }

    func testSoftwareDecodedLoopbackLatency() throws {
        try verifyDecodedLoopbackLatency(encoder: .softwareX264)
    }

    func testSoftwareDecodedLatencyUnderBackpressureAndRecovery() throws {
        try verifyDecodedLoopbackLatency(encoder: .softwareX264, throttleInput: true)
    }

    func testHardwareDecodedLatencyUnderBackpressureAndRecovery() throws {
        try verifyDecodedLoopbackLatency(encoder: .hardwareVideoToolbox, throttleInput: true)
    }

    private func verifyDecodedLoopbackLatency(encoder: VideoEncoderPreference, throttleInput: Bool = false) throws {
        guard ProcessInfo.processInfo.environment["STREAMSHADOWS_STRESS"] == "1" else { throw XCTSkip("Extended timing test") }
        let binary = try executable("ffmpeg")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ss-latency-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        var publisherBinary = binary
        if throttleInput {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            let bundled = Bundle(for: PublisherIntegrationTests.self).url(forResource: "pace-video-input", withExtension: "py")
            let fixture = bundled ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Fixtures/pace-video-input.py")
            let launcher = folder.appendingPathComponent("paced-encoder")
            try FileManager.default.copyItem(at: fixture, to: launcher)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: launcher.path)
            try FileManager.default.createSymbolicLink(atPath: folder.appendingPathComponent("engine").path,
                                                       withDestinationPath: binary)
            publisherBinary = launcher.path
        }
        let base = "rtmp://127.0.0.1:\(try port())/live"
        let destination = StreamDestinationConfig(platform: .youtube, isEnabled: true, ingestURL: base, streamKey: "latency")
        let receiver = Process()
        let pipe = Pipe()
        receiver.executableURL = URL(fileURLWithPath: binary)
        receiver.arguments = ["-v","error","-listen","1","-probesize","8192","-analyzeduration","1","-flags","low_delay",
                              "-threads","1","-i",try XCTUnwrap(destination.fullRTMPURL),"-map","0:v","-vf","scale=1:1",
                              "-pix_fmt","gray","-f","rawvideo","-flush_packets","1","pipe:1"]
        receiver.standardOutput = pipe
        receiver.standardError = FileHandle.nullDevice
        try receiver.run()
        defer {
            pipe.fileHandleForReading.readabilityHandler = nil
            if receiver.isRunning { kill(receiver.processIdentifier, SIGKILL) }
        }
        let clock = PulseClock()
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let bytes = handle.availableData
            for byte in bytes { clock.received(bright: byte > 128) }
        }
        let compositor = FrameCompositor()
        let mixer = AudioMixer()
        let publisher = RTMPStreamer()
        defer { compositor.stop(); mixer.stop(); publisher.stopAndWait() }
        let frames = try [UInt8(0), UInt8(255)].map { value in
            var pixel: CVPixelBuffer?
            CVPixelBufferCreate(nil, 128, 128, kCVPixelFormatType_32BGRA, nil, &pixel)
            let buffer = try XCTUnwrap(pixel)
            CVPixelBufferLockBaseAddress(buffer, [])
            let linear = try XCTUnwrap(CVPixelBufferGetBaseAddress(buffer)).assumingMemoryBound(to: UInt32.self)
            let color = UInt32(value) * 0x010101 | 0xff000000
            linear.initialize(repeating: color, count: CVPixelBufferGetDataSize(buffer) / 4)
            CVPixelBufferUnlockBaseAddress(buffer, [])
            return buffer
        }
        var config = CompositorConfig()
        config.width = 1280; config.height = 720; config.fps = 30
        config.isStreaming = true
        compositor.updateScreenFrame(frames[0])
        compositor.updateConfig(config)
        compositor.onEncodedVideoFrame = { publisher.writeVideoFrame($0) }
        var mix = AudioMixerSettings()
        mix.isStreaming = true
        mixer.updateSettings(mix)
        mixer.onMixedPCMFrame = { publisher.writeAudioFrame($0) }
        Thread.sleep(forTimeInterval: 0.25)
        try publisher.start(destinations: [destination], preset: .p720_30, encoder: encoder, customFFmpegPath: publisherBinary)
        compositor.start()
        mixer.start()
        Thread.sleep(forTimeInterval: 1.5)

        func measure(pulses: Int, spacing: Double, phase: String) throws -> Double {
            let previousSamples = clock.delays.count
            let previousDrops = publisher.droppedVideoFrames
            for index in 1...pulses {
                clock.sent(bright: !index.isMultiple(of: 2))
                compositor.updateScreenFrame(frames[index % 2])
                // Sample different phases of the 30 Hz compositor.
                Thread.sleep(forTimeInterval: spacing)
            }
            let delays = clock.delays.dropFirst(previousSamples).sorted()
            XCTAssertEqual(delays.count, pulses, "Missing decoded pulses during \(phase)")
            guard delays.count == pulses else { throw CocoaError(.coderValueNotFound) }
            let median = (delays[(pulses - 1) / 2] + delays[pulses / 2]) / 2
            print("LOOPBACK \(phase) \(encoder.rawValue) pulses=\(pulses) median=\(median) ms max=\(delays[pulses - 1]) ms dropped=\(publisher.droppedVideoFrames - previousDrops)")
            return median
        }

        if throttleInput {
            let loaded = try measure(pulses: 8, spacing: 1.217, phase: "15 fps reader")
            XCTAssertGreaterThan(publisher.droppedVideoFrames, 0)
            // The relay now reads at full speed. Keep the same publisher, receiver, and media clocks.
            try Data().write(to: folder.appendingPathComponent("full-speed"))
            Thread.sleep(forTimeInterval: 1)
            let recovered = try measure(pulses: 4, spacing: 0.617, phase: "recovered")
            if encoder == .softwareX264 {
                XCTAssertLessThan(loaded, 450, "Stale input pictures persisted at the encoder")
            } else {
                // The hardware encoder has its own fixed pipeline delay. Budget the delay added by backlog.
                XCTAssertLessThan(loaded - recovered, 250, "The congested publisher retained stale pictures")
            }
            XCTAssertLessThan(recovered, loaded)
        } else {
            _ = try measure(pulses: 8, spacing: 0.617, phase: "steady")
            XCTAssertLessThan(try XCTUnwrap(clock.delays.max()), 600)
        }
    }

    func testRecordingClockAfterVideoGapAndPause() throws {
        _ = try executable("ffmpeg")
        let recorder = LocalRecorder()
        let pool = FrameBufferPool()
        let output = FileManager.default.temporaryDirectory.appendingPathComponent("ss-clock-\(UUID()).mkv")
        defer { try? FileManager.default.removeItem(at: output) }
        let done = expectation(description: "saved after a capture gap")
        recorder.onFinished = { url, _, error in
            XCTAssertEqual(url, output)
            XCTAssertNil(error)
            done.fulfill()
        }
        try recorder.start(outputURL: output, format: .mkv, preset: .p720_30, encoder: .softwareX264)
        let samples = (0..<960).flatMap { index -> [Int16] in
            let value = Int16(12000 * sin(Double(index) * .pi / 24))
            return [value, value]
        }
        let tone = samples.withUnsafeBytes { Data($0) }
        let start = Date()
        var nextVideo = 0.0
        var nextAudio = 0.18 // the first audio packet arrives after video
        var paused = false
        var delayedMixer = false
        while Date().timeIntervalSince(start) < 4.5 {
            let now = Date().timeIntervalSince(start)
            // A delayed mixer tick emits its buffered 48 kHz chunks in a burst.
            // They still represent adjacent samples, including while the video source is idle.
            if !delayedMixer, now >= 1.3 {
                delayedMixer = true
                Thread.sleep(forTimeInterval: 0.14)
                continue
            }
            let shouldPause = (2.8..<3.4).contains(now)
            if paused != shouldPause {
                recorder.setPaused(shouldPause)
                if !shouldPause { nextAudio = now + 0.16 } // preserve a real gap on resume
                paused = shouldPause
            }
            if now >= nextAudio {
                recorder.writeAudioFrame(tone)
                nextAudio += 0.02
            }
            if now >= nextVideo {
                // Simulate one second of capture starvation while the microphone keeps running.
                if !(1..<2).contains(now) {
                    let frame = pool.acquire(byteCount: 1280 * 720 * 4)
                    memset(frame.pointer, 255, frame.byteCount / 2)
                    memset(frame.pointer.advanced(by: frame.byteCount / 2), 0, frame.byteCount / 2)
                    recorder.writeVideoFrame(frame)
                }
                nextVideo += 1.0 / 30
            }
            Thread.sleep(forTimeInterval: 0.002)
        }
        recorder.stop()
        wait(for: [done], timeout: 6)
        try inspect(output, preset: .p720_30, fps: 30, duration: 3.9, live: false)

        let decode = Process()
        decode.executableURL = URL(fileURLWithPath: try executable("ffmpeg"))
        decode.arguments = ["-v","error","-i",output.path,"-map","0:v","-vf","scale=1:2","-frames:v","1",
                            "-pix_fmt","gray","-f","rawvideo","pipe:1"]
        let pixels = Pipe()
        decode.standardOutput = pixels
        try decode.run()
        let result = pixels.fileHandleForReading.readDataToEndOfFile()
        decode.waitUntilExit()
        XCTAssertEqual(result.count, 2)
        if result.count == 2 {
            XCTAssertGreaterThan(result[0], 180, "Top of recorded image should be bright")
            XCTAssertLessThan(result[1], 75, "Bottom of recorded image should be dark")
        }

        // Decode across the video gap and measure the original 1 kHz microphone tone.
        func decodeAudio(from start: Double, seconds: Double) throws -> [Int16] {
            let audio = Process()
            audio.executableURL = decode.executableURL
            audio.arguments = ["-v", "error", "-i", output.path, "-ss", String(start), "-t", String(seconds),
                               "-map", "0:a:0", "-ac", "1", "-ar", "8000", "-f", "s16le", "pipe:1"]
            let pcm = Pipe()
            audio.standardOutput = pcm
            try audio.run()
            let decoded = pcm.fileHandleForReading.readDataToEndOfFile()
            audio.waitUntilExit()
            XCTAssertEqual(audio.terminationStatus, 0)
            return decoded.withUnsafeBytes { bytes in
                (0..<(bytes.count / 2)).map {
                    Int16(littleEndian: bytes.loadUnaligned(fromByteOffset: $0 * 2, as: Int16.self))
                }
            }
        }
        let samplesAfterEncoding = try decodeAudio(from: 1.25, seconds: 0.4)
        XCTAssertEqual(samplesAfterEncoding.count, 3200)
        XCTAssertGreaterThan(samplesAfterEncoding.max() ?? 0, 5000)
        let cycles = zip(samplesAfterEncoding, samplesAfterEncoding.dropFirst()).filter { $0 <= 0 && $1 > 0 }.count
        let frequency = Double(cycles) / 0.4
        print("RECORDING_CLOCK sampleHz=\(frequency) decodedSamples=\(samplesAfterEncoding.count)")
        XCTAssertEqual(frequency, 1000, accuracy: 8)
        // The clock preserves late starts on both sides of a pause without moving the tone earlier.
        for start in [0.05, 2.88] {
            let silence = try decodeAudio(from: start, seconds: 0.04)
            XCTAssertEqual(silence.count, 320)
            XCTAssertLessThan(silence.map { abs(Int($0)) }.max() ?? .max, 256, "Expected silence at \(start)s")
        }
        XCTAssertGreaterThan(try decodeAudio(from: 3.2, seconds: 0.04).max() ?? 0, 5_000)
    }

    func testSoftwareMultistreamRecoversAfterReceiverDisconnects() throws {
        try runPipeline([.youtube, .x], preset: .p720_30, encoder: .softwareX264,
                        format: .mp4, seconds: 10, disconnect: .youtube, restoreDestination: true, encoderLoad: .suspended)
    }

    func testSoftwareMultistreamRecoversWhenReceiverStartsLate() throws {
        try runPipeline([.youtube, .x], preset: .p720_30, encoder: .softwareX264,
                        format: .mp4, seconds: 8, offline: .x, restoreDestination: true, encoderLoad: .slowFilter)
    }

    func testSoftwareMultistreamReportsPermanentOutageAndKeepsHealthyReceiver() throws {
        try runPipeline([.youtube, .x], preset: .p720_30, encoder: .softwareX264,
                        format: .mp4, seconds: 8, offline: .x)
    }

    func testTransientMultistreamDisconnectRecovers() throws {
        try runPipeline([.youtube, .x], preset: .p720_30, encoder: .hardwareVideoToolbox,
                        format: .mp4, seconds: 10, disconnect: .youtube, restoreDestination: true)
    }

    func testLateMultistreamReceiverJoinsRunningBroadcast() throws {
        try runPipeline([.youtube, .x], preset: .p720_30, encoder: .hardwareVideoToolbox,
                        format: .mp4, seconds: 8, offline: .x, restoreDestination: true)
    }

    func testHighQualityRetainsMoreDetailOnTheSameFrames() throws {
        let ffmpeg = try executable("ffmpeg")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ss-quality-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        func run(_ args: [String], input: URL? = nil) throws -> String {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: ffmpeg)
            process.arguments = args
            let source = try input.map { try FileHandle(forReadingFrom: $0) }
            defer { try? source?.close() }
            process.standardInput = source ?? FileHandle.nullDevice
            let diagnostics = Pipe()
            process.standardError = diagnostics
            process.standardOutput = FileHandle.nullDevice
            try process.run()
            let output = String(decoding: diagnostics.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            process.waitUntilExit()
            XCTAssertEqual(process.terminationStatus, 0, output)
            return output
        }

        let source = folder.appendingPathComponent("reference.mkv")
        _ = try run(["-v", "error", "-f", "lavfi", "-i",
                     "testsrc2=size=1280x720:rate=30,noise=alls=16:allf=t+u:all_seed=7",
                     "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000",
                     "-t", "3", "-c:v", "ffv1", "-pix_fmt", "yuv420p", "-c:a", "pcm_s16le", source.path])
        for encoder in VideoEncoderPreference.allCases {
            func measure(highQuality: Bool) throws -> Double {
                let output = folder.appendingPathComponent("\(encoder.rawValue)-\(highQuality).mkv")
                _ = try run(LocalRecorder.buildFFmpegArguments(preset: .p720_30, encoder: encoder,
                             format: .mkv, outputPath: output.path, highQuality: highQuality), input: source)
                let report = try run(["-hide_banner", "-nostats", "-i", output.path, "-i", source.path,
                    "-filter_complex", "[0:v]setpts=PTS-STARTPTS[a];[1:v]setpts=PTS-STARTPTS[b];[a][b]psnr",
                    "-an", "-f", "null", "-"])
                let result = try XCTUnwrap(report.components(separatedBy: "average:").last?.split(separator: " ").first)
                return try XCTUnwrap(Double(result))
            }
            let standard = try measure(highQuality: false)
            let high = try measure(highQuality: true)
            print("QUALITY \(encoder.rawValue) standard=\(standard) dB high=\(high) dB")
            XCTAssertGreaterThan(high, standard)
        }
    }

    func testHighQualityRecordingWithoutStream() throws {
        try runPipeline([], preset: .p1080_30, encoder: .hardwareVideoToolbox, format: .mp4, seconds: 4, highQuality: true)
    }

    func testSimultaneousStreamAndRecording() throws {
        try runPipeline([.youtube], preset: .p720_30, encoder: .softwareX264, format: .mp4, seconds: 3)
    }

    func testSoftwareGameplayLowMotionBitrateStaysConstant() throws {
        try assertConstantBitrateOnLowMotionScene(encoder: .softwareX264)
    }

    func testHardwareGameplayLowMotionBitrateStaysConstant() throws {
        try assertConstantBitrateOnLowMotionScene(encoder: .hardwareVideoToolbox)
    }

    private func assertConstantBitrateOnLowMotionScene(encoder: VideoEncoderPreference) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ss-cbr-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let ffmpeg = try executable("ffmpeg")
        let ffprobe = try executable("ffprobe")
        let preset: VideoQualityPreset = .p720_30
        let dest = StreamDestinationConfig(platform: .youtube, isEnabled: true,
                                           ingestURL: "rtmp://127.0.0.1:\(try port())/live", streamKey: "cbr-test")
        let outputURL = folder.appendingPathComponent("cbr.flv")
        let receiver = Process()
        receiver.executableURL = URL(fileURLWithPath: ffmpeg)
        receiver.arguments = ["-nostdin", "-loglevel", "error", "-rw_timeout", "3000000", "-listen", "1",
                              "-probesize", "32768", "-analyzeduration", "1",
                              "-i", try XCTUnwrap(dest.fullRTMPURL), "-c", "copy", "-flush_packets", "1", outputURL.path]
        receiver.standardError = FileHandle.nullDevice
        try receiver.run()
        defer { if receiver.isRunning { kill(receiver.processIdentifier, SIGKILL) } }
        Thread.sleep(forTimeInterval: 0.3)

        let streamer = RTMPStreamer()
        let compositor = FrameCompositor()
        let mixer = AudioMixer()
        let streamDone = expectation(description: "cbr publisher closed")
        streamer.onTerminated = { _, error in
            XCTAssertNil(error)
            streamDone.fulfill()
        }
        compositor.onEncodedVideoFrame = { buffer in streamer.writeVideoFrame(buffer) }
        mixer.onMixedPCMFrame = { data in streamer.writeAudioFrame(data) }

        var config = CompositorConfig()
        config.width = preset.width
        config.height = preset.height
        config.fps = preset.fps
        config.mode = .screenOnly
        config.isStreaming = true
        config.isPreviewPaused = true
        var pixel: CVPixelBuffer?
        XCTAssertEqual(CVPixelBufferCreate(nil, preset.width, preset.height, kCVPixelFormatType_32BGRA, nil, &pixel), kCVReturnSuccess)
        let staticFrame = try XCTUnwrap(pixel)
        CVPixelBufferLockBaseAddress(staticFrame, [])
        memset(CVPixelBufferGetBaseAddress(staticFrame), 0x24,
               CVPixelBufferGetBytesPerRow(staticFrame) * CVPixelBufferGetHeight(staticFrame))
        CVPixelBufferUnlockBaseAddress(staticFrame, [])
        compositor.updateScreenFrame(staticFrame)
        compositor.updateConfig(config)
        var mix = AudioMixerSettings()
        mix.isStreaming = true
        mixer.updateSettings(mix)

        try streamer.start(destinations: [dest], preset: preset, encoder: encoder, customFFmpegPath: ffmpeg)
        compositor.start()
        mixer.start()
        Thread.sleep(forTimeInterval: 5.0)
        compositor.stop()
        mixer.stop()
        streamer.stop()
        wait(for: [streamDone], timeout: 10)

        let deadline = Date().addingTimeInterval(8)
        while receiver.isRunning && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
        XCTAssertFalse(receiver.isRunning, "CBR receiver did not observe disconnect")

        let probe = Process()
        probe.executableURL = URL(fileURLWithPath: ffprobe)
        probe.arguments = ["-v", "error", "-show_entries", "stream=codec_name:format=duration", "-of", "json", outputURL.path]
        let pipe = Pipe()
        probe.standardOutput = pipe
        try probe.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        probe.waitUntilExit()
        XCTAssertEqual(probe.terminationStatus, 0)
        let parsed = try JSONDecoder().decode(Probe.self, from: data)
        let duration = try XCTUnwrap(Double(parsed.format["duration"] ?? ""))
        let bytes = try XCTUnwrap(outputURL.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        let kbps = (Double(bytes) * 8.0 / 1000.0) / max(0.1, duration)
        print("CBR \(encoder.rawValue) low-motion kbps=\(Int(kbps.rounded())) target=\(preset.videoBitrateKbps) drops=\(streamer.droppedVideoFrames)")
        XCTAssertGreaterThan(kbps, Double(preset.videoBitrateKbps) * 0.75,
                             "Bitrate collapsed to \(Int(kbps)) kbps on low-motion scene (target \(preset.videoBitrateKbps) kbps)")
    }

    func testExtendedMatrix() throws {
        guard ProcessInfo.processInfo.environment["STREAMSHADOWS_STRESS"] == "1" else {
            throw XCTSkip("Set STREAMSHADOWS_STRESS=1 for the full local receiver matrix.")
        }
        let platforms = StreamingPlatform.allCases
        for (i, preset) in VideoQualityPreset.allCases.enumerated() {
            for (j, encoder) in VideoEncoderPreference.allCases.enumerated() {
                let targets = j == 0 ? platforms : [platforms[i % platforms.count]]
                try runPipeline(targets, preset: preset, encoder: encoder,
                                format: RecordingFormat.allCases[(i+j) % 3], seconds: 5, highQuality: true)
            }
        }
        try runPipeline(platforms, preset: .p720_60, encoder: .hardwareVideoToolbox, format: .mov, seconds: 7, disconnect: .x)
        try runPipeline(platforms, preset: .p1080_30, encoder: .hardwareVideoToolbox, format: .mp4,
                        seconds: Double(ProcessInfo.processInfo.environment["STREAMSHADOWS_SOAK_SECONDS"] ?? "") ?? 30, offline: .twitch)
    }
}

/// Only match an observed transition to the currently outstanding color change.
private final class PulseClock: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: (Bool, UInt64)?
    private var samples: [Double] = []
    var delays: [Double] { lock.withLock { samples } }

    func sent(bright: Bool) {
        lock.withLock { pending = (bright, DispatchTime.now().uptimeNanoseconds) }
    }

    func received(bright: Bool) {
        lock.withLock {
            guard let (expected, start) = pending, expected == bright else { return }
            samples.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
            pending = nil
        }
    }
}
