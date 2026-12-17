import XCTest
import CoreVideo
import Darwin
@testable import StreamShadows

/// Real FFmpeg, real local RTMP sockets, synthetic video/audio. Never reads stream keys.
final class PublisherIntegrationTests: XCTestCase {
    private struct MediaTrack: Decodable {
        var index: Int
        var codec_name: String
        var width: Int?
        var height: Int?
        var sample_rate: String?
        var channels: Int?
        var nb_read_frames: String?
        var has_b_frames: Int?
    }

    private struct MediaPacket: Decodable {
        let stream_index: Int
        let dts_time: String?
        let pts_time: String
        let duration_time: String?
    }

    private struct Probe: Decodable {
        var streams: [MediaTrack]
        var format: [String: String]
        var packets: [MediaPacket]?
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

    private func probeMedia(_ url: URL, live: Bool) throws -> (tracks: [MediaTrack], seconds: Double) {
        let probe = Process()
        probe.executableURL = URL(fileURLWithPath: try executable("ffprobe"))
        let entries = "stream=index,codec_name,width,height,sample_rate,channels,nb_read_frames,has_b_frames:format=duration"
            + ":packet=stream_index,pts_time,dts_time,duration_time"
        probe.arguments = ["-v","error","-count_frames","-show_entries",
                           entries,"-of","json",url.path]
        let pipe = Pipe()
        probe.standardOutput = pipe
        try probe.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        probe.waitUntilExit()
        XCTAssertEqual(probe.terminationStatus, 0, url.lastPathComponent)
        let result = try JSONDecoder().decode(Probe.self, from: data)
        // Live video is variable frame rate. Frame counts reveal missing frames,
        // but comparing counts to nominal FPS does not measure A/V sync.
        let packets = try XCTUnwrap(result.packets)
        let video = try XCTUnwrap(result.streams.first { $0.codec_name == "h264" })
        let audio = try XCTUnwrap(result.streams.first { $0.codec_name == "aac" })
        var first = Double.infinity
        var last: [Int: Double] = [:]
        var dts: [Int: Double] = [:]
        var regressions = 0
        var firstRegression: String?
        for packet in packets {
            let id = packet.stream_index
            guard id == video.index || id == audio.index, let pts = Double(packet.pts_time) else { continue }
            first = min(first, pts)
            let end = pts + (packet.duration_time.flatMap(Double.init) ?? 0)
            last[id] = max(last[id] ?? -.infinity, end)
            if let stamp = packet.dts_time.flatMap(Double.init) {
                if let previous = dts[id], stamp <= previous {
                    regressions += 1
                    if firstRegression == nil {
                        firstRegression = "\(id == video.index ? "video" : "audio") \(previous) → \(stamp)"
                    }
                }
                dts[id] = stamp
            }
        }
        let videoEnd = try XCTUnwrap(last[video.index])
        let audioEnd = try XCTUnwrap(last[audio.index])
        XCTAssertEqual(dts.count, 2)
        XCTAssertEqual(regressions, 0, "Non-increasing decode times in \(url.lastPathComponent) \(firstRegression ?? "")")
        print("TIMELINE \(url.lastPathComponent) videoEnd=\(videoEnd) audioEnd=\(audioEnd) dtsErrors=\(regressions)")
        guard live else { return (result.streams, try XCTUnwrap(Double(result.format["duration"] ?? ""))) }
        // A reconnected FLV may retain the broadcast's original timestamps.
        return (result.streams, max(videoEnd, audioEnd) - first)
    }

    func testHardwareReplayAcceptsAudioAfterStartupDelay() throws {
        let publisher = RTMPStreamer()
        let replay = ReplayBuffer(seconds: 30)
        let finished = expectation(description: "Cold-start replay drained both tracks")
        publisher.onTerminated = { code, issue in
            XCTAssertEqual(code, 0)
            XCTAssertNil(issue)
            finished.fulfill()
        }
        try publisher.startReplay(preset: .p720_30, encoder: .hardwareVideoToolbox,
                                  customFFmpegPath: executable("ffmpeg")) {
            replay.append($0, preamble: $1)
        }
        let pool = FrameBufferPool()
        let frame = pool.acquire(byteCount: 1280 * 720 * 4)
        defer { frame.recycle() }
        memset(frame.pointer, 0x40, frame.byteCount)
        let pcm = Data(count: 960 * 2 * 2)
        frame.retain()
        publisher.writeVideoFrame(frame)
        // Delay the first audio block past the publisher's gap threshold.
        Thread.sleep(forTimeInterval: 0.245)
        for _ in 0..<55 {
            publisher.writeAudioFrame(pcm)
            frame.retain()
            publisher.writeVideoFrame(frame)
            Thread.sleep(forTimeInterval: 0.02)
        }
        publisher.stopAndWait()
        wait(for: [finished], timeout: 5)
        let snapshot = replay.snapshot()
        let first = try XCTUnwrap(snapshot.groups.first)
        XCTAssertTrue(first.packets.first?.isKeyframe == true)
        XCTAssertEqual(first.start, 0)
        var media = first.header
        for group in snapshot.groups {
            for tag in group.packets { media.append(tag.data) }
        }
        let url = TestStorage.root.appendingPathComponent("\(UUID()).flv")
        defer { try? FileManager.default.removeItem(at: url) }
        try media.write(to: url)
        let result = try probeMedia(url, live: true)
        for track in result.tracks where ["h264", "aac"].contains(track.codec_name) {
            XCTAssertGreaterThan(Int(track.nb_read_frames ?? "") ?? 0, 4)
        }
        try MediaCommand.run(executable("ffmpeg"), ["-v", "error", "-xerror", "-i", url.path,
                                                   "-map", "0:v", "-map", "0:a", "-f", "null", "-"])
    }

    func testShortReplaySavesCompleteKeyframesWhileBufferContinues() throws {
        let binary = try executable("ffmpeg")
        let output = TestStorage.root.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: output) }
        let encoder = RTMPStreamer()
        let buffer = ReplayBuffer(seconds: 30)
        let compositor = FrameCompositor()
        let mixer = AudioMixer()
        var video = CompositorConfig()
        video.mode = .slate
        video.slateBackground = .aurora
        video.width = 1280
        video.height = 720
        video.isStreaming = true
        video.isPreviewPaused = true
        compositor.updateConfig(video)
        var audio = AudioMixerSettings()
        audio.isStreaming = true
        mixer.updateSettings(audio)
        compositor.onEncodedVideoFrame = { encoder.writeVideoFrame($0) }
        mixer.onTimestampedPCMFrame = { encoder.writeAudioFrame($0, captureTimeNs: $1) }
        try encoder.startReplay(preset: .p720_30, encoder: .softwareX264, customFFmpegPath: binary) {
            buffer.append($0, preamble: $1)
        }
        defer { compositor.stop(); mixer.stop(); encoder.stopAndWait() }
        compositor.start()
        mixer.start()
        let deadline = Date().addingTimeInterval(22)
        while buffer.snapshot().duration < 14 && Date() < deadline { Thread.sleep(forTimeInterval: 0.10) }
        let full = buffer.snapshot()
        let highlight = full.last(seconds: 10)
        XCTAssertTrue((10...12).contains(highlight.duration))
        XCTAssertLessThan(highlight.groups.count, full.groups.count)
        XCTAssertTrue(highlight.groups.allSatisfy { $0.packets.first?.isKeyframe == true })
        let url = try highlight.save(in: output, binary: binary)
        let media = try probeMedia(url, live: false)
        XCTAssertTrue((9.9...12.5).contains(media.seconds))
        XCTAssertTrue(media.tracks.contains { $0.codec_name == "aac" })
        XCTAssertTrue(media.tracks.contains { $0.codec_name == "h264" })
        try MediaCommand.run(binary, ["-v", "error", "-xerror", "-i", url.path,
                                      "-map", "0:v", "-map", "0:a", "-f", "null", "-"])
        XCTAssertGreaterThanOrEqual(buffer.snapshot().duration, full.duration)
        XCTAssertGreaterThan(buffer.snapshot().duration, highlight.duration)
    }

    private func inspect(_ url: URL, preset: VideoQualityPreset, fps: Int, duration: Double, live: Bool, recovered: Bool = false,
                         continuousAudio: Bool = false, submittedSamples: Int? = nil) throws {
        let (tracks, seconds) = try probeMedia(url, live: live)
        let video = try XCTUnwrap(tracks.first { $0.codec_name == "h264" }, "Missing H.264 track in \(url.lastPathComponent)")
        let audio = try XCTUnwrap(tracks.first { $0.codec_name == "aac" }, "Missing AAC track in \(url.lastPathComponent)")
        XCTAssertEqual(video.width, preset.width)
        XCTAssertEqual(video.height, preset.height)
        XCTAssertEqual(audio.sample_rate, "48000")
        XCTAssertEqual(audio.channels, 2)
        if live { XCTAssertEqual(video.has_b_frames, 0) }
        let frames = try XCTUnwrap(Int(video.nb_read_frames ?? ""))
        let audioFrames = try XCTUnwrap(Int(audio.nb_read_frames ?? ""))
        let videoSeconds = Double(frames) / Double(fps)
        let audioSeconds = Double(audioFrames * 1024) / 48000
        if let submittedSamples {
            XCTAssertEqual(audioSeconds, Double(submittedSamples) / 48_000, accuracy: 0.25,
                           "Decoded AAC coverage differs from PCM submitted to the publisher")
        }
        if continuousAudio {
            XCTAssertEqual(audioSeconds, seconds, accuracy: 0.25, "Missing decoded audio during sparse video")
        }
        if recovered {
            XCTAssertGreaterThan(seconds, 2, "Expected more than two seconds of media after reconnect")
            // The starved hosted runner can fall to 3-5 fps; there, require only that video resumed.
            let minimumFrames = ProcessInfo.processInfo.environment["GITHUB_ACTIONS"] == "true" ? 5 : fps
            XCTAssertGreaterThan(frames, minimumFrames, "Expected decoded video frames after reconnect")
        } else {
            XCTAssertGreaterThan(seconds, duration * 0.75)
            XCTAssertLessThan(seconds, duration + 0.7)
        }
        if live {
            // Live feeds are variable frame rate: frames skipped under load are not padded with duplicates,
            // so the frame count may fall a little short of the audio, but never run ahead of it.
            XCTAssertLessThan(videoSeconds - audioSeconds, max(0.4, duration * 0.04))
            // A CPU-bound software encode delivers fewer frames than the source on a busy Mac (~75%). A 3-core
            // hosted runner encoding 1080p x264 beside a recording encoder manages 8-27 fps (2.2.0 hid this by
            // padding with duplicate frames). Either way it must keep delivering frames, never stall.
            let environment = ProcessInfo.processInfo.environment
            let floor = environment["STREAMSHADOWS_STRESS"] == "1" ? 0.7
                : (environment["GITHUB_ACTIONS"] == "true" ? 0.12 : 0.4)
            XCTAssertGreaterThan(videoSeconds, audioSeconds * floor - 0.4)
        } else {
            XCTAssertLessThan(abs(videoSeconds - audioSeconds), max(0.4, duration * 0.04))
        }
        let bytes = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        print("MEDIA bytes=\(bytes) \(url.lastPathComponent) seconds=\(seconds) videoFrames=\(frames) audioFrames=\(audioFrames)")
    }

    func testSoftwareMultistreamRecognizesAnAlreadyAcceptedReceiver() throws {
        // A one-shot listener closes its listening socket on accept. Read a byte
        // from the server before checking readiness again so the race is deterministic.
        let number = try port()
        let destination = StreamDestinationConfig(platform: .x, isEnabled: true,
            ingestURL: "rtmp://127.0.0.1:\(number)/live", streamKey: "local-test")
        let folder = TestStorage.root.appendingPathComponent("ss-accepted-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let receiver = try listen(destination, to: folder.appendingPathComponent("fixture.flv"),
                                  ffmpeg: executable("ffmpeg"))
        defer {
            if receiver.isRunning { kill(receiver.processIdentifier, SIGKILL) }
            receiver.waitUntilExit()
        }
        let client = socket(AF_INET, SOCK_STREAM, 0)
        guard client >= 0 else { throw POSIXError(.EIO) }
        defer { close(client) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        address.sin_port = number.bigEndian
        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(client, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard result == 0 else { throw POSIXError(.ECONNREFUSED) }
        // RTMP C0 and C1. Leave the handshake open after the server replies.
        let hello = Data([3]) + Data(repeating: 0, count: 1536)
        try FileHandle(fileDescriptor: client, closeOnDealloc: false).write(contentsOf: hello)
        var descriptor = pollfd(fd: client, events: Int16(POLLIN), revents: 0)
        var byte: UInt8 = 0
        guard poll(&descriptor, 1, 3000) == 1, recv(client, &byte, 1, 0) == 1, byte == 3 else {
            return XCTFail("Local listener never acknowledged the RTMP handshake")
        }
        try waitForReceiver(receiver, destination: destination)
    }

    // A connection probe consumes FFmpeg's single accept. Observe the fixture's
    // own listening socket instead of guessing when process startup is complete.
    private func waitForReceiver(_ process: Process, destination: StreamDestinationConfig) throws {
        let port = try XCTUnwrap(URLComponents(string: destination.ingestURL)?.port)
        let deadline = ContinuousClock.now + .seconds(10)
        let pid = process.processIdentifier
        var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: 128)
        while process.isRunning && ContinuousClock.now < deadline {
            let bytes = fds.withUnsafeMutableBytes {
                proc_pidinfo(pid, PROC_PIDLISTFDS, 0, $0.baseAddress, Int32($0.count))
            }
            for fd in fds.prefix(max(0, Int(bytes)) / MemoryLayout<proc_fdinfo>.stride)
                where fd.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) {
                var info = socket_fdinfo()
                let size = Int32(MemoryLayout<socket_fdinfo>.size)
                guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDSOCKETINFO, &info, size) == size,
                      info.psi.soi_kind == Int32(SOCKINFO_TCP) else { continue }
                let tcp = info.psi.soi_proto.pri_tcp
                // A reconnect can reach FFmpeg before the very first poll. Its
                // single-use listener is then gone, but the accepted socket still
                // belongs to this child and has the expected local port.
                guard Int(UInt16(truncatingIfNeeded: tcp.tcpsi_ini.insi_lport).bigEndian) == port else { continue }
                if tcp.tcpsi_state == TSI_S_LISTEN || tcp.tcpsi_state == TSI_S_ESTABLISHED { return }
            }
            Thread.sleep(forTimeInterval: 0.01)
        }
        if process.isRunning { kill(pid, SIGKILL) }
        throw NSError(domain: "PublisherIntegrationTests", code: 1, userInfo: [
            NSLocalizedDescriptionKey: "Local FFmpeg receiver did not start listening for \(destination.platform.displayName)."
        ])
    }

    private func listen(_ dest: StreamDestinationConfig, to url: URL, ffmpeg: String) throws -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: ffmpeg)
        // Capture the RTMP-delivered FLV intact. Selecting tracks from a short probe can discard
        // a video track whose first picture arrives after the initial audio packets.
        process.arguments = ["-nostdin", "-loglevel", "warning", "-rw_timeout", "3000000", "-listen", "1",
                             "-f", "data", "-raw_packet_size", "1024", "-i", try XCTUnwrap(dest.fullRTMPURL),
                             "-map", "0:0", "-c", "copy", "-f", "data", "-flush_packets", "1", url.path]
        let log = url.appendingPathExtension("log")
        FileManager.default.createFile(atPath: log.path, contents: nil)
        let handle = try FileHandle(forWritingTo: log)
        defer { try? handle.close() }
        process.standardError = handle
        try process.run()
        try waitForReceiver(process, destination: dest)
        return process
    }

    private func finishReceiver(_ process: Process, at url: URL) throws {
        let deadline = Date().addingTimeInterval(8)
        while process.isRunning && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
        let diagnostic = try String(contentsOf: url.appendingPathExtension("log"), encoding: .utf8)
        guard !process.isRunning else {
            throw NSError(domain: "PublisherIntegrationTests", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "Receiver did not observe disconnect: \(url.lastPathComponent). \(diagnostic)"
            ])
        }
        // FFmpeg reports a final I/O error on normal RTMP disconnect. Preserve
        // other diagnostics to distinguish fixture errors from publisher failures.
        if process.terminationStatus != 0 || diagnostic.split(separator: "\n").contains(where: {
            !$0.contains("Error during demuxing: Input/output error")
        }) {
            print("LOCAL receiver", url.lastPathComponent, process.terminationStatus, diagnostic.prefix(800))
        }
        // FFmpeg's receiver accepts the wrong names and only logs a warning.
        XCTAssertFalse(diagnostic.contains("Unexpected stream"), diagnostic)
        XCTAssertFalse(diagnostic.contains("App field"), diagnostic)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), "No media received at \(url.lastPathComponent)")
    }

    func runPipeline(_ platforms: [StreamingPlatform], preset: VideoQualityPreset, encoder: VideoEncoderPreference,
                     format: RecordingFormat, seconds: Double, offline: StreamingPlatform? = nil,
                     disconnect: StreamingPlatform? = nil, restoreDestination: Bool = false, highQuality: Bool = false,
                     manualRestart: Bool = false) throws {
        print("PIPELINE \(preset.rawValue) \(encoder.rawValue) outputs=\(platforms.count)")
        let folder = TestStorage.root.appendingPathComponent("ss-health-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let ffmpeg = try executable("ffmpeg")
        _ = try executable("ffprobe")
        var receivers: [(Process, URL)] = []
        defer { for (process, _) in receivers where process.isRunning { kill(process.processIdentifier, SIGKILL) } }
        var destinations: [StreamDestinationConfig] = []
        for platform in platforms {
            let base = "rtmp://127.0.0.1:\(try port())/live2"
            let dest = StreamDestinationConfig(platform: platform, isEnabled: true, ingestURL: base, streamKey: "local-test?token=abc")
            destinations.append(dest)
            if platform == offline { continue }
            let url = folder.appendingPathComponent("\(platform.rawValue).flv")
            let process = try listen(dest, to: url, ffmpeg: ffmpeg)
            receivers.append((process, url))
        }
        let streamer = RTMPStreamer()
        let recorder = LocalRecorder()
        let compositor = FrameCompositor()
        let mixer = AudioMixer()
        let recDone = expectation(description: "recording finalized")
        streamer.onLogLine = { line in
            if EncoderDiagnostics.priority(of: line) != nil { print("LOCAL encoder", line.prefix(500)) }
        }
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
        compositor.updateCameraFrame(patterns[0])
        compositor.updateScreenFrame(patterns[1])
        compositor.updateConfig(config)
        var mix = AudioMixerSettings()
        mix.isStreaming = true
        mixer.updateSettings(mix)
        try recorder.start(outputURL: expectedRecording, format: format, preset: preset, encoder: encoder, customFFmpegPath: ffmpeg, highQuality: highQuality)
        if !platforms.isEmpty {
            try streamer.start(destinations: destinations, preset: preset, encoder: encoder, customFFmpegPath: ffmpeg)
        } else {
            streamDone.fulfill()
        }
        compositor.onEncodedVideoFrame = { buffer in
            buffer.retain()
            streamer.writeVideoFrame(buffer)
            recorder.writeVideoFrame(buffer)
        }
        mixer.onTimestampedPCMFrame = { data, captureTimeNs in
            recorder.writeAudioFrame(data, captureTimeNs: captureTimeNs)
            streamer.writeAudioFrame(data, captureTimeNs: captureTimeNs)
        }
        compositor.start()
        mixer.start()
        let start = Date()
        var firstPacket: Double?
        var disconnected = false
        var replacementURL: URL?
        var tick = 0
        while Date().timeIntervalSince(start) < seconds {
            if let disconnect, !disconnected, Date().timeIntervalSince(start) >= 2,
               let (peer, _) = receivers.first(where: { $0.1.deletingPathExtension().lastPathComponent == disconnect.rawValue }) {
                if manualRestart { streamer.setDestination(disconnect, enabled: false) }
                else { kill(peer.processIdentifier, SIGKILL) }
                disconnected = true
            }
            if restoreDestination, replacementURL == nil, offline != nil || disconnected,
               Date().timeIntervalSince(start) >= (offline == nil ? 3 : 1),
               let dest = destinations.first(where: { $0.platform == (offline ?? disconnect) }) {
                let url = folder.appendingPathComponent("recovered.flv")
                let process = try listen(dest, to: url, ffmpeg: ffmpeg)
                receivers.append((process, url))
                replacementURL = url
                if manualRestart { streamer.setDestination(dest.platform, enabled: true) }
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
            try finishReceiver(receiver, at: url)
            let expectedFPS = PublishingProfile(preset: preset, platforms: platforms, latencyMode: .ultraLow).fps
            try inspect(url, preset: preset, fps: expectedFPS, duration: seconds + 1.05, live: true, recovered: url == replacementURL)
        }
        if !receivers.isEmpty {
            let latency = try XCTUnwrap(firstPacket)
            let drops = streamer.videoDropCounts
            XCTAssertEqual(drops.startup + drops.encoder + drops.send, streamer.droppedVideoFrames)
            print("DROP SOURCES startup=\(drops.startup) encoder=\(drops.encoder) send=\(drops.send)")
            print("LOCAL first media bytes=\(latency)s \(preset.rawValue) \(encoder.rawValue) drops=\(streamer.droppedVideoFrames)")
            XCTAssertLessThan(latency, 3)
        }
    }

    func testProtectedPublishingDeliversExactKeysAndServerQueries() throws {
        let binary = try executable("ffmpeg")
        let folder = TestStorage.root.appendingPathComponent("ss-protocol-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for (index, key) in ["K", "special%=|?name=α&value=1", String(repeating: "abc-", count: 30)].enumerated() {
            let base = "rtmp://127.0.0.1:\(try port())"
            let app = "studio/subpath?token=example-\(index)"
            let dest = StreamDestinationConfig(platform: .custom, isEnabled: true, ingestURL: base + "/" + app, streamKey: key)
            let url = folder.appendingPathComponent("wire-\(index).flv")
            // FFmpeg in listen mode takes the expected stream name from the URL
            // and accepts a separate application name, including its query.
            let listener = Process(), log = Pipe()
            listener.executableURL = URL(fileURLWithPath: binary)
            listener.arguments = ["-nostdin", "-loglevel", "warning", "-rw_timeout", "3000000", "-listen", "1",
                                  "-rtmp_app", app, "-f", "data", "-i", base + "/live/" + key,
                                  "-map", "0", "-c", "copy", "-f", "data", url.path]
            listener.standardError = log
            try listener.run()
            defer { if listener.isRunning { kill(listener.processIdentifier, SIGKILL) } }
            try waitForReceiver(listener, destination: dest)
            let proc = Process()
            proc.executableURL = listener.executableURL
            let args = ["-nostdin", "-loglevel", "warning", "-f", "lavfi", "-i", "color=s=32x32",
                        "-t", "0.5", "-c:v", "libx264", "-flvflags", "no_duration_filesize", "-f", "flv", "unused"]
            let connection = try PublishingConnection(endpoint: PublishingEndpoint(dest), process: proc, arguments: args)
            let arguments = try XCTUnwrap(proc.arguments)
            XCTAssertFalse(arguments.contains(key))
            XCTAssertFalse(arguments.joined().contains("token=example"))
            try proc.run()
            let deadline = Date().addingTimeInterval(5)
            while proc.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.01) }
            if proc.isRunning { kill(proc.processIdentifier, SIGKILL); XCTFail("Publisher stalled") }
            proc.waitUntilExit()
            connection.finish()
            XCTAssertEqual(proc.terminationStatus, 0, connection.errorMessage ?? "Publisher failed")
            while listener.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.01) }
            if listener.isRunning { kill(listener.processIdentifier, SIGKILL); XCTFail("Receiver stalled") }
            listener.waitUntilExit()
            let diagnostic = String(decoding: log.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            XCTAssertFalse(diagnostic.contains("Unexpected stream"), diagnostic)
            XCTAssertFalse(diagnostic.contains("App field"), diagnostic)
            XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), diagnostic)
        }
    }

    func testProtectedPublishingRejectsUntrustedTLSBeforeSendingMedia() throws {
        let binary = try executable("ffmpeg")
        let openssl = try executable("openssl")
        let folder = TestStorage.root.appendingPathComponent("ss-tls-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let cert = folder.appendingPathComponent("test.pem"), key = folder.appendingPathComponent("test.key")
        try MediaCommand.run(openssl, ["req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "1",
                                      "-subj", "/CN=127.0.0.1", "-keyout", key.path, "-out", cert.path])
        let port = try port()
        let server = Process()
        server.executableURL = URL(fileURLWithPath: openssl)
        server.arguments = ["s_server", "-accept", "127.0.0.1:\(port)", "-quiet", "-key", key.path, "-cert", cert.path]
        server.standardError = FileHandle.nullDevice
        let received = Pipe()
        server.standardOutput = received
        try server.run()
        defer { if server.isRunning { kill(server.processIdentifier, SIGKILL) } }
        Thread.sleep(forTimeInterval: 0.3)
        XCTAssertTrue(server.isRunning)
        let dest = StreamDestinationConfig(platform: .custom, isEnabled: true,
                                           ingestURL: "rtmps://127.0.0.1:\(port)/studio", streamKey: "test-only")
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: binary)
        proc.standardError = FileHandle.nullDevice
        let args = ["-nostdin", "-loglevel", "error", "-f", "lavfi", "-i", "color=s=32x32",
                    "-t", "0.5", "-c:v", "libx264", "-f", "flv", "unused"]
        let connection = try PublishingConnection(endpoint: PublishingEndpoint(dest), process: proc, arguments: args)
        try proc.run()
        let deadline = Date().addingTimeInterval(6)
        while proc.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.01) }
        if proc.isRunning { kill(proc.processIdentifier, SIGKILL); XCTFail("Connection was not rejected") }
        proc.waitUntilExit()
        connection.finish()
        XCTAssertNotEqual(proc.terminationStatus, 0)
        XCTAssertTrue(connection.errorMessage?.contains("certificate") == true, connection.errorMessage ?? "No TLS error")
        if server.isRunning { kill(server.processIdentifier, SIGKILL) }
        server.waitUntilExit()
        XCTAssertTrue(received.fileHandleForReading.readDataToEndOfFile().isEmpty)
    }

    func testPublisherKeepsSpecificFailureAndClearsItForNextSession() throws {
        let folder = TestStorage.root.appendingPathComponent("ss-diagnostics-\(UUID())")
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
        let folder = TestStorage.root.appendingPathComponent("ss-recorder-diagnostics-\(UUID())")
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
        let folder = TestStorage.root.appendingPathComponent("ss-lifecycle-\(UUID())")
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
        let folder = TestStorage.root.appendingPathComponent("ss-startup-\(UUID())")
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

    private func verifyDecodedLoopbackLatency(encoder: VideoEncoderPreference) throws {
        guard ProcessInfo.processInfo.environment["STREAMSHADOWS_STRESS"] == "1" else { throw XCTSkip("Extended timing test") }
        let binary = try executable("ffmpeg")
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
        try publisher.start(destinations: [destination], preset: .p720_30, encoder: encoder, customFFmpegPath: binary)
        compositor.start()
        mixer.start()
        Thread.sleep(forTimeInterval: 1.5)
        for index in 1...8 {
            clock.sent(bright: !index.isMultiple(of: 2))
            compositor.updateScreenFrame(frames[index % 2])
            Thread.sleep(forTimeInterval: 0.8)
        }
        let delays = clock.delays.sorted()
        XCTAssertEqual(delays.count, 8)
        if delays.count == 8 {
            print("LOOPBACK capture change to decoded pixel: median=\(delays[4]) ms max=\(delays[7]) ms")
            XCTAssertLessThan(delays[7], 600)
        }
    }

    func testSoftwarePublisherDropsExpiredPCMAndKeepsRestartIsolated() throws {
        let folder = TestStorage.root.appendingPathComponent("ss-publisher-restart-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        func reader(named name: String, body: String) throws -> URL {
            let script = folder.appendingPathComponent(name)
            try Data(("#!/bin/sh\ncd \"$(/usr/bin/dirname \"$0\")\" || exit 1\n" + body).utf8).write(to: script)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
            return script
        }
        // The reader waits for two explicit releases. The second one occurs partway
        // through a known video frame, with the sole writer blocked behind that frame.
        let gate = folder.appendingPathComponent("advance")
        guard mkfifo(gate.path, 0o600) == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        let gateFD = open(gate.path, O_RDWR | O_NONBLOCK | O_CLOEXEC)
        guard gateFD >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        defer { close(gateFD) }
        func advanceReader() {
            var newline: UInt8 = 10
            XCTAssertEqual(Darwin.write(gateFD, &newline, 1), 1)
        }
        let paused = try reader(named: "paused", body: """
            : > ready
            IFS= read -r step < advance || exit 1
            /bin/dd iflag=fullblock bs=65536 count=25 > first.mkv 2>/dev/null || exit 1
            : > blocked
            IFS= read -r step < advance || exit 1
            exec /bin/cat >> first.mkv
            """)
        let restarted = try reader(named: "restarted", body: ": > restarted-ready\nexec /bin/cat > second.mkv")
        let publisher = RTMPStreamer()
        let pool = FrameBufferPool()
        let target = StreamDestinationConfig(platform: .youtube, isEnabled: true, ingestURL: "rtmp://127.0.0.1/live", streamKey: "fixture")
        func start(_ script: URL) throws {
            try publisher.start(destinations: [target], preset: .p720_30, encoder: .softwareX264, customFFmpegPath: script.path)
        }
        func sendVideo() {
            let frame = pool.acquire(byteCount: 1280 * 720 * 4)
            memset(frame.pointer, 64, frame.byteCount)
            publisher.writeVideoFrame(frame)
        }
        func pcm(_ marker: Int16) -> Data {
            [Int16](repeating: marker, count: 1920).withUnsafeBytes { Data($0) }
        }
        func sendSlots(_ marker: Int16, chunks: Int, endingAt end: UInt64) {
            let block = pcm(marker)
            for slot in (0..<chunks).reversed() {
                publisher.writeAudioFrame(block, captureTimeNs: end - UInt64(slot) * 20_000_000)
            }
        }
        func waitForMarker(_ marker: Int16, in filename: String) throws {
            let file = folder.appendingPathComponent(filename)
            let tail = pcm(marker).prefix(32)
            let deadline = ProcessInfo.processInfo.systemUptime + 5
            while ProcessInfo.processInfo.systemUptime < deadline {
                if let reader = FileHandle(forReadingAtPath: file.path) {
                    defer { try? reader.close() }
                    let end = try reader.seekToEnd()
                    if end >= UInt64(tail.count) {
                        try reader.seek(toOffset: end - UInt64(tail.count))
                        if try reader.read(upToCount: tail.count) == tail { return }
                    }
                }
                Thread.sleep(forTimeInterval: 0.005)
            }
            XCTFail("Reader did not acknowledge PCM marker \(marker) in \(filename)")
        }
        func audioMarkers(in file: String) throws -> [Int16: Int] {
            let decoder = Process(), pipe = Pipe()
            decoder.executableURL = URL(fileURLWithPath: try executable("ffmpeg"))
            decoder.arguments = ["-v", "error", "-i", folder.appendingPathComponent(file).path,
                                 "-map", "0:a:0", "-c:a", "copy", "-f", "s16le", "pipe:1"]
            decoder.standardOutput = pipe
            try decoder.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            decoder.waitUntilExit()
            XCTAssertEqual(decoder.terminationStatus, 0)
            return data.withUnsafeBytes { bytes in
                stride(from: 0, to: bytes.count, by: 2).reduce(into: [:]) { counts, offset in
                    counts[bytes.loadUnaligned(fromByteOffset: offset, as: Int16.self), default: 0] += 1
                }
            }
        }
        let firstExited = DispatchSemaphore(value: 0), finishCallback = DispatchSemaphore(value: 0)
        publisher.onTerminated = { _, _ in
            firstExited.signal()
            finishCallback.wait()
        }
        defer { finishCallback.signal(); publisher.stopAndWait() }
        // Separate process launch from the media age test. For the first
        // reader the gate still prevents consumption of the Matroska header.
        func waitForReader(_ name: String) throws {
            let marker = folder.appendingPathComponent(name)
            let deadline = ContinuousClock.now + .seconds(5)
            while !FileManager.default.fileExists(atPath: marker.path), ContinuousClock.now < deadline {
                Thread.sleep(forTimeInterval: 0.005)
            }
            XCTAssertTrue(FileManager.default.fileExists(atPath: marker.path), name)
        }
        try start(paused)
        try waitForReader("ready")
        sendVideo()
        // Six genuine capture slots following the first picture, delivered together
        // before the child can consume the header.
        Thread.sleep(forTimeInterval: 0.12)
        sendSlots(555, chunks: 6, endingAt: DispatchTime.now().uptimeNanoseconds)
        advanceReader()
        // Once the first picture completes, the publisher queues its six startup
        // blocks ahead of the next picture. The reader may still be buffering them.
        let firstPictureDeadline = ProcessInfo.processInfo.systemUptime + 5
        while publisher.currentPipelineLatencyMs == nil, ProcessInfo.processInfo.systemUptime < firstPictureDeadline {
            Thread.sleep(forTimeInterval: 0.005)
        }
        let firstLatency = try XCTUnwrap(publisher.currentPipelineLatencyMs, "First picture did not finish writing")
        print("PCM startup picture latency (ms)", firstLatency)
        sendVideo()
        let blocked = folder.appendingPathComponent("blocked")
        let deadline = ProcessInfo.processInfo.systemUptime + 5
        while !FileManager.default.fileExists(atPath: blocked.path), ProcessInfo.processInfo.systemUptime < deadline {
            Thread.sleep(forTimeInterval: 0.005)
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: blocked.path))
        // The combined 24 slots fit the 25-block queue. A single pause expires only
        // the first batch. Sending each batch together avoids aging it through repeated sleeps.
        // The second picture is blocked in the pipe. At capture cadence the first
        // pending picture occupies the mailbox and the next five replace it.
        let before = publisher.videoDropCounts
        for _ in 0..<6 {
            Thread.sleep(forTimeInterval: 0.04)
            sendVideo()
        }
        let after = publisher.videoDropCounts
        XCTAssertEqual(after.encoder - before.encoder, 5)
        XCTAssertEqual(after.startup, before.startup)
        XCTAssertEqual(after.send, before.send)
        print("Blocked encoder replacements", after.encoder - before.encoder)
        sendSlots(111, chunks: 12, endingAt: DispatchTime.now().uptimeNanoseconds)
        Thread.sleep(forTimeInterval: 0.55)
        sendSlots(222, chunks: 12, endingAt: DispatchTime.now().uptimeNanoseconds)
        advanceReader()
        Thread.sleep(forTimeInterval: 0.02)
        sendSlots(444, chunks: 1, endingAt: DispatchTime.now().uptimeNanoseconds)
        // stop() intentionally clears pending live packets; stop only after the
        // reader has acknowledged this fence, which follows all twelve fresh blocks.
        try waitForMarker(444, in: "first.mkv")
        publisher.stop()
        XCTAssertEqual(firstExited.wait(timeout: .now() + 5), .success)
        // Restart the same instance while its previous termination handler is still on the stack.
        publisher.onTerminated = nil
        try start(restarted)
        try waitForReader("restarted-ready")
        XCTAssertEqual(publisher.droppedVideoFrames, 0, "Drop accounting crossed a session boundary")
        sendVideo()
        publisher.writeAudioFrame(pcm(333)) // Exercise the API-compatible inferred timestamp.
        try waitForMarker(333, in: "second.mkv")
        finishCallback.signal()
        publisher.stopAndWait()
        // Each session opens with exactly one silent lead-in ahead of its first picture.
        let leadIn = Int(RTMPStreamer.softwareLeadInMs) * 48 * 2
        let first = try audioMarkers(in: "first.mkv")
        XCTAssertEqual(Set(first.keys), [0, 222, 444, 555], "Stale PCM escaped after the blocked write")
        XCTAssertEqual(first[0], leadIn, "Silent lead-in before the first picture")
        XCTAssertEqual(first[555], 6 * 1920, "PCM matched to the first picture was lost while opening the input")
        XCTAssertEqual(first[222], 12 * 1920, "Fresh PCM was lost during a sub-budget write stall")
        let second = try audioMarkers(in: "second.mkv")
        XCTAssertEqual(Set(second.keys), [0, 333], "Previous-session PCM leaked across restart")
        XCTAssertEqual(second[0], leadIn, "Silent lead-in before the restarted session's first picture")
    }

    /// FLV rejects any packet whose DTS is below the first packet it wrote. A loaded
    /// x264 can finish its first picture after the 50 ms interleave window has already
    /// sent AAC, which ended the stream with "Error muxing a packet" (CI runs on main
    /// 49495889197, 49498767257 and 49513427652). Encoder lookahead makes that delay
    /// deterministic: the wrapper only raises rc-lookahead from 0 to 20 pictures.
    func testSoftwareEncoderStartsWhenItsFirstPictureIsLate() throws {
        let ffmpeg = try executable("ffmpeg")
        let folder = TestStorage.root.appendingPathComponent("ss-late-picture-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let wrapper = folder.appendingPathComponent("lookahead-ffmpeg")
        try Data("""
            #!/bin/bash
            args=()
            for arg in "$@"; do args+=("${arg/rc-lookahead=0/rc-lookahead=20}"); done
            exec '\(ffmpeg)' "${args[@]}"
            """.utf8).write(to: wrapper)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: wrapper.path)

        final class Collected: @unchecked Sendable {
            private let lock = NSLock()
            private var packets: [FLVPacket] = []
            private var failures: [String] = []
            func add(_ packet: FLVPacket) { lock.withLock { packets.append(packet) } }
            func fail(_ message: String) { lock.withLock { failures.append(message) } }
            var snapshot: ([FLVPacket], [String]) { lock.withLock { (packets, failures) } }
        }
        let collected = Collected()
        let publisher = RTMPStreamer()
        publisher.onTerminated = { _, message in if let message { collected.fail(message) } }
        try publisher.startReplay(preset: .p720_30, encoder: .softwareX264, customFFmpegPath: wrapper.path) { packet, _ in
            collected.add(packet)
        }
        defer { publisher.stopAndWait() }
        let pool = FrameBufferPool()
        let tone = microphoneTone()
        // Let FFmpeg consume the input header first, so the first picture is written
        // at 0 ms rather than replaced in the mailbox, and AAC (first DTS 1 ms) leads.
        Thread.sleep(forTimeInterval: 1)
        let start = ProcessInfo.processInfo.systemUptime
        let startNs = DispatchTime.now().uptimeNanoseconds
        var videoSlot = 0, audioSlot = 0
        // Three seconds: well past the 20-picture lookahead at 30 fps.
        while videoSlot < 90 || audioSlot < 150 {
            let videoTime = Double(videoSlot) / 30, audioTime = Double(audioSlot) / 50
            let next = min(videoTime, audioTime)
            let wait = start + next - ProcessInfo.processInfo.systemUptime
            if wait > 0 { Thread.sleep(forTimeInterval: wait) }
            if videoTime <= audioTime {
                let frame = pool.acquire(byteCount: 1280 * 720 * 4)
                memset(frame.pointer, Int32(40 + videoSlot % 80), frame.byteCount)
                publisher.writeVideoFrame(frame)
                videoSlot += 1
            }
            if audioTime <= videoTime {
                publisher.writeAudioFrame(tone, captureTimeNs: startNs + UInt64(audioSlot) * 20_000_000)
                audioSlot += 1
            }
        }
        Thread.sleep(forTimeInterval: 0.3)
        let (packets, failures) = collected.snapshot
        XCTAssertEqual(failures, [], "The software encoder stopped while its first picture was late")
        let video = packets.filter { $0.type == 9 }, audio = packets.filter { $0.type == 8 }
        XCTAssertGreaterThan(video.count, 30, "Expected pictures after the lookahead delay")
        XCTAssertGreaterThan(audio.count, 50, "Expected AAC throughout")
        // Whichever track FFmpeg writes first, the other may never start earlier.
        let firstVideo = try XCTUnwrap(video.first).timestamp, firstAudio = try XCTUnwrap(audio.first).timestamp
        XCTAssertLessThanOrEqual(firstAudio, firstVideo)
        print("LATE PICTURE first audio=\(firstAudio) ms first video=\(firstVideo) ms packets=\(packets.count)")
    }

    func testTimestampedSoftwareInputPreservesNV12PlanesAndOrientation() throws {
        let width = 16, height = 16
        let luma = [UInt8](repeating: 235, count: width * height / 2) + [UInt8](repeating: 16, count: width * height / 2)
        let chroma = (0..<(width * height / 2)).map { UInt8($0.isMultiple(of: 2) ? 72 : 184) }
        let pixels = Data(luma + chroma)
        var stream = TimestampedCapture.nv12Header(width: width, height: height, fps: 30)
        stream.append(TimestampedCapture.packetPrefix(video: true, milliseconds: 0, bytes: pixels.count))
        stream.append(pixels)

        let decoder = Process()
        decoder.executableURL = URL(fileURLWithPath: try executable("ffmpeg"))
        decoder.arguments = ["-v", "error", "-f", "matroska", "-i", "pipe:0", "-map", "0:v:0", "-frames:v", "1",
                             "-pix_fmt", "nv12", "-f", "rawvideo", "pipe:1"]
        let input = Pipe(), output = Pipe()
        decoder.standardInput = input
        decoder.standardOutput = output
        try decoder.run()
        try input.fileHandleForWriting.write(contentsOf: stream)
        try input.fileHandleForWriting.close()
        let decoded = output.fileHandleForReading.readDataToEndOfFile()
        decoder.waitUntilExit()
        XCTAssertEqual(decoder.terminationStatus, 0)
        XCTAssertEqual(decoded, pixels)
    }

    private func microphoneTone() -> Data {
        let samples = (0..<960).flatMap { index -> [Int16] in
            let value = Int16(12000 * sin(Double(index) * .pi / 24))
            return [value, value]
        }
        return samples.withUnsafeBytes { Data($0) }
    }

    private final class RecorderTestClock: @unchecked Sendable {
        let start: UInt64 = 1_000_000_000
        private let lock = NSLock()
        private var elapsedMs: UInt64 = 0
        var now: UInt64 { lock.withLock { start + elapsedMs * 1_000_000 } }
        func set(_ milliseconds: UInt64) { lock.withLock { elapsedMs = milliseconds } }
    }

    func testRecordedAudioClipsAtStartAndResumeAndFlushesBeforeRestart() throws {
        let clock = RecorderTestClock()
        let recorder = LocalRecorder(uptimeNanoseconds: { clock.now })
        let directory = TestStorage.root.appendingPathComponent("ss-raw-clock-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let encoder = directory.appendingPathComponent("capture-input")
        try Data("#!/bin/sh\nfor destination do :; done\nexec /bin/cat > \"$destination\"\n".utf8).write(to: encoder)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: encoder.path)

        let old = Data(repeating: 0xee, count: 960 * 4)
        // Distinct samples check exactly which side of each boundary survives.
        let samples = (0..<960).flatMap { [Int16($0), -Int16($0)] }
        let pcm = samples.withUnsafeBytes { Data($0) }
        for take in 0...1 {
            clock.set(UInt64(take) * 300)
            let start = clock.now
            let file = directory.appendingPathComponent("take-\(take).mkv")
            try recorder.start(outputURL: file, format: .mkv, preset: .p720_30, encoder: .softwareX264,
                               customFFmpegPath: encoder.path)
            var expected = TimestampedCapture.header(preset: .p720_30)
            func expectAudio(_ bytes: Data, at ms: UInt64) {
                expected.append(TimestampedCapture.packetPrefix(video: false, milliseconds: ms, bytes: bytes.count))
                expected.append(bytes)
            }
            func elapsed(_ ms: UInt64) { clock.set(UInt64(take) * 300 + ms) }
            elapsed(30)
            recorder.writeAudioFrame(old, captureTimeNs: 0) // Includes late input from the previous take.
            recorder.writeAudioFrame(pcm, captureTimeNs: start - 10_000_001)
            expectAudio(pcm.dropFirst(481 * 4), at: 0)
            recorder.writeAudioFrame(pcm, captureTimeNs: start + 10_000_000)
            expectAudio(pcm, at: 10)
            elapsed(60)
            recorder.setPaused(true)
            recorder.writeAudioFrame(old, captureTimeNs: start + 60_000_000)
            elapsed(120)
            recorder.setPaused(false)
            elapsed(170)
            recorder.writeAudioFrame(old, captureTimeNs: start + 95_000_000)
            recorder.writeAudioFrame(pcm, captureTimeNs: start + 110_000_000)
            expectAudio(pcm.dropFirst(480 * 4), at: 60)
            for ms: UInt64 in [130, 150] {
                recorder.writeAudioFrame(pcm, captureTimeNs: start + ms * 1_000_000)
                expectAudio(pcm, at: ms - 60)
            }
            recorder.writeAudioFrame(pcm) // The original API uses the arrival time.
            expectAudio(pcm, at: 110)
            recorder.stopAndWait()
            XCTAssertEqual(try Data(contentsOf: file), expected)
        }
    }

    func testRecordingClockAfterVideoGapAndPause() throws {
        _ = try executable("ffmpeg")
        let clock = RecorderTestClock()
        let recorder = LocalRecorder(uptimeNanoseconds: { clock.now })
        let pool = FrameBufferPool()
        let output = TestStorage.root.appendingPathComponent("ss-clock-\(UUID()).mkv")
        defer { try? FileManager.default.removeItem(at: output) }
        let done = expectation(description: "saved after a capture gap")
        recorder.onFinished = { url, _, error in
            XCTAssertEqual(url, output)
            XCTAssertNil(error)
            done.fulfill()
        }
        try recorder.start(outputURL: output, format: .mkv, preset: .p720_30, encoder: .softwareX264)
        let tone = microphoneTone()
        var nextVideo = 0
        func deliver(_ slot: Int) {
            recorder.writeAudioFrame(tone, captureTimeNs: clock.start + UInt64(slot) * 20_000_000)
        }
        for slot in 0..<225 {
            // Delay one deadline by 52 ms. The real mixer can deliver these three
            // contiguous 20 ms blocks together without losing any captured audio.
            if slot == 69 {
                clock.set(1_372)
                for delayed in 66...68 { deliver(delayed) }
            }
            let ms = UInt64(slot) * 20
            clock.set(ms)
            if ms == 2_800 { recorder.setPaused(true) }
            if ms == 3_400 { recorder.setPaused(false) }
            if !(66...68).contains(slot) { deliver(slot) }
            if slot * 30 >= nextVideo * 50 {
                nextVideo += 1
                if !(1_000..<2_000).contains(ms) {
                    let frame = pool.acquire(byteCount: 1280 * 720 * 4)
                    memset(frame.pointer, 255, frame.byteCount / 2)
                    memset(frame.pointer.advanced(by: frame.byteCount / 2), 0, frame.byteCount / 2)
                    recorder.writeVideoFrame(frame)
                }
            }
            // Pace the real encoder independently of the capture/arrival clocks above.
            Thread.sleep(forTimeInterval: 0.020)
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

        try verifyMicrophoneTone(in: output, at: 1.25, checkContinuity: true)
    }

    private func verifyMicrophoneTone(in output: URL, at seconds: Double, checkContinuity: Bool = false) throws {
        let audio = Process()
        audio.executableURL = URL(fileURLWithPath: try executable("ffmpeg"))
        audio.arguments = ["-v", "error", "-i", output.path, "-ss", String(seconds), "-t", "0.4",
                           "-map", "0:a:0", "-ac", "1", "-ar", "8000", "-f", "s16le", "pipe:1"]
        let pcm = Pipe()
        audio.standardOutput = pcm
        try audio.run()
        let decoded = pcm.fileHandleForReading.readDataToEndOfFile()
        audio.waitUntilExit()
        XCTAssertEqual(audio.terminationStatus, 0)
        let samplesAfterEncoding = decoded.withUnsafeBytes { bytes in
            (0..<(bytes.count / 2)).map {
                Int16(littleEndian: bytes.loadUnaligned(fromByteOffset: $0 * 2, as: Int16.self))
            }
        }
        XCTAssertEqual(samplesAfterEncoding.count, 3200)
        XCTAssertGreaterThan(samplesAfterEncoding.max() ?? 0, 5000)
        // A whole-window crossing count confuses silence with a lower carrier frequency.
        // Measure pitch in audible 10 ms windows, and separately check the recording's coverage.
        var audibleSamples = 0, cycles = 0
        let strideSamples = 80
        for start in stride(from: 0, to: samplesAfterEncoding.count, by: strideSamples) {
            let end = min(start + strideSamples, samplesAfterEncoding.count)
            if checkContinuity && (samplesAfterEncoding[start..<end].max() ?? 0) <= 2_000 { continue }
            audibleSamples += end - start
            for i in start..<min(end, samplesAfterEncoding.count - 1) {
                if samplesAfterEncoding[i] <= 0 && samplesAfterEncoding[i + 1] > 0 { cycles += 1 }
            }
        }
        if checkContinuity {
            XCTAssertEqual(audibleSamples, samplesAfterEncoding.count, "Submitted microphone audio contained an unintended quiet interval")
        }
        XCTAssertEqual(Double(cycles) * 8_000 / Double(max(audibleSamples, 1)), 1_000, accuracy: 8)
    }

    /// Feed the publisher a fixed number of PCM samples and static frames on independent
    /// absolute deadlines. A mixer timer can legitimately skip expired 20 ms blocks under
    /// load, and the recorder pads those gaps, so neither can be the audio oracle here.
    private func publishKnownCapture(fps: Int, seconds: Int, gap: Range<Double>? = nil, lateJoin: Bool = false) throws {
        let directory = TestStorage.root.appendingPathComponent("ss-publisher-clock-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let ffmpeg = try executable("ffmpeg")
        let destinations = try [StreamingPlatform.youtube, .x].map {
            StreamDestinationConfig(platform: $0, isEnabled: true, ingestURL: "rtmp://127.0.0.1:\(try port())/live",
                                    streamKey: "local-test")
        }
        var receivers: [(Process, URL)] = []
        defer { for (child, _) in receivers where child.isRunning { kill(child.processIdentifier, SIGKILL) } }
        func startReceiver(_ index: Int) throws {
            let url = directory.appendingPathComponent("\(destinations[index].platform.rawValue).flv")
            receivers.append((try listen(destinations[index], to: url, ffmpeg: ffmpeg), url))
        }
        try startReceiver(0)
        if !lateJoin { try startReceiver(1) }
        let tone = microphoneTone()
        let silence = Data(repeating: 0, count: tone.count)
        let frame = FrameBufferPool().acquire(byteCount: 1280 * 720 * 4)
        defer { frame.recycle() }
        memset(frame.pointer, 64, frame.byteCount)
        let publisher = RTMPStreamer()
        publisher.onTerminated = { _, error in XCTAssertNil(error) }
        try publisher.start(destinations: destinations, preset: .p720_30, encoder: .softwareX264, customFFmpegPath: ffmpeg)
        defer { publisher.stopAndWait() }
        let startNs = DispatchTime.now().uptimeNanoseconds
        let start = ProcessInfo.processInfo.systemUptime
        var audioSlot = 0, videoSlot = 0, submittedSamples = 0, submittedFrames = 0
        var firstMedia: Double?
        while audioSlot < seconds * 50 || videoSlot < seconds * fps {
            let videoTime = Double(videoSlot) / Double(fps)
            let audioTime = Double(audioSlot) / 50
            let next = min(videoTime, audioTime)
            let wait = start + next - ProcessInfo.processInfo.systemUptime
            if wait > 0 { Thread.sleep(forTimeInterval: wait) }
            if lateJoin, receivers.count == 1, next >= 1 { try startReceiver(1) }
            let active = gap?.contains(next) != true
            if videoTime <= audioTime {
                if active {
                    frame.retain()
                    publisher.writeVideoFrame(frame)
                    submittedFrames += 1
                }
                videoSlot += 1
            }
            if audioTime <= videoTime {
                if active {
                    let block = next < (gap?.lowerBound ?? 0) ? silence : tone
                    publisher.writeAudioFrame(block, captureTimeNs: startNs + UInt64(audioSlot) * 20_000_000)
                    submittedSamples += block.count / (2 * MemoryLayout<Int16>.size)
                }
                audioSlot += 1
                if firstMedia == nil, audioSlot.isMultiple(of: 5),
                   let attrs = try? FileManager.default.attributesOfItem(atPath: receivers[0].1.path),
                   let size = attrs[.size] as? NSNumber, size.intValue > 1024 {
                    firstMedia = ProcessInfo.processInfo.systemUptime - start
                }
            }
        }
        Thread.sleep(forTimeInterval: 0.02)
        publisher.stopAndWait()
        let staleAudio = publisher.droppedAudioBlocks
        print("CAPTURE INPUT frames=\(submittedFrames) stereoSamples=\(submittedSamples) fps=\(fps) drops=\(publisher.droppedVideoFrames) staleAudioBlocks=\(staleAudio)")
        XCTAssertLessThan(try XCTUnwrap(firstMedia), 3)
        let gapDuration = gap.map { $0.upperBound - $0.lowerBound } ?? 0
        XCTAssertEqual(submittedSamples, Int((Double(seconds) - gapDuration) * 48_000))
        for (index, receiver) in receivers.enumerated() {
            let (process, file) = receiver
            try finishReceiver(process, at: file)
            let recovered = lateJoin && index == 1
            try inspect(file, preset: .p720_30, fps: fps, duration: Double(seconds), live: true,
                        recovered: recovered, continuousAudio: gap == nil,
                        submittedSamples: recovered ? nil : submittedSamples)
            if let gap {
                try verifyCaptureGap(file, gap: gap, end: Double(seconds))
            } else {
                try verifyMicrophoneTone(in: file, at: 1.25, checkContinuity: lateJoin)
            }
            if lateJoin { try verifyAudioTimeline(file, receiver: index, staleBlocks: staleAudio) }
        }
    }

    /// Every receiver of a continuous tone must decode audio without holes once it starts,
    /// whether it was connected from the start or joined late. Under CPU starvation the
    /// publisher discards PCM older than its live budget and counts each 20 ms block, so a
    /// hole it did not report is a delivery defect rather than scheduling pressure.
    private func verifyAudioTimeline(_ url: URL, receiver: Int, staleBlocks: Int) throws {
        let probe = Process()
        probe.executableURL = URL(fileURLWithPath: try executable("ffprobe"))
        probe.arguments = ["-v", "error", "-select_streams", "a:0", "-show_entries", "packet=pts_time,duration_time",
                           "-of", "csv=p=0", url.path]
        let pipe = Pipe()
        probe.standardOutput = pipe
        try probe.run()
        let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        probe.waitUntilExit()
        XCTAssertEqual(probe.terminationStatus, 0)
        let times = text.split(separator: "\n").compactMap { Double($0.split(separator: ",").first ?? "") }
        let first = try XCTUnwrap(times.first), last = try XCTUnwrap(times.last)
        let covered = Double(times.count * 1024) / 48_000
        let span = last - first + 1024.0 / 48_000
        let largestGap = zip(times, times.dropFirst()).map { $1 - $0 }.max() ?? 0
        // A starved route writer can also expire a few AAC packets past its own budget.
        let reported = Double(staleBlocks) * 0.02
        print("AUDIO TIMELINE receiver=\(receiver) first=\(first) last=\(last) covered=\(covered) missing=\(span - covered) reportedStale=\(reported) largestGap=\(largestGap)")
        XCTAssertLessThan(span - covered - reported, 0.1, "Receiver \(receiver) lost audio the publisher did not report as stale")
        if staleBlocks == 0 {
            XCTAssertLessThan(largestGap, 0.05, "Receiver \(receiver) audio timestamps jumped")
        }
    }

    func testSoftwareMultistreamResumesAfterCaptureGap() throws {
        try publishKnownCapture(fps: 30, seconds: 13, gap: 4..<5.5)
    }

    func testSoftwareMultistreamSparseVideoAcrossCaptureGap() throws {
        try publishKnownCapture(fps: 3, seconds: 13, gap: 4..<5.5)
    }

    private func verifyCaptureGap(_ url: URL, gap: Range<TimeInterval>, end: TimeInterval) throws {
        let probe = Process()
        probe.executableURL = URL(fileURLWithPath: try executable("ffprobe"))
        probe.arguments = ["-v", "error", "-show_frames", "-show_entries",
                           "frame=media_type,best_effort_timestamp_time,nb_samples", "-of", "json", url.path]
        let pipe = Pipe()
        probe.standardOutput = pipe
        try probe.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        probe.waitUntilExit()
        XCTAssertEqual(probe.terminationStatus, 0)
        struct Frame: Decodable {
            let media_type: String
            let best_effort_timestamp_time: String?
            let nb_samples: Int?
        }
        struct Frames: Decodable { let frames: [Frame] }
        let frames = try JSONDecoder().decode(Frames.self, from: data).frames
        func timestamps(_ type: String) -> [Double] {
            frames.filter { $0.media_type == type }.compactMap { $0.best_effort_timestamp_time.flatMap(Double.init) }
        }
        let audio = timestamps("audio")
        let video = timestamps("video")
        // Ignore startup and codec priming. Both equal-length windows must deliver
        // comparable decoded video cadence, even on a CPU-limited CI runner.
        let before = video.filter { (1..<3).contains($0) }.count
        let after = video.filter { ((end - 3)..<(end - 1)).contains($0) }.count
        XCTAssertGreaterThan(before, 3)
        XCTAssertGreaterThan(after, before / 2, "Decoded video stayed starved after capture resumed")
        let lastAudio = try XCTUnwrap(audio.last)
        let lastVideo = try XCTUnwrap(video.last)
        XCTAssertEqual(lastAudio, lastVideo, accuracy: 0.4, "Tracks ended on different clocks")
        // Raw PCM is absent during the pause. Verify timestamps jump at the
        // discontinuity, without encoding a backlog of old samples or filler.
        let largestGap = try XCTUnwrap(zip(audio, audio.dropFirst()).max { $0.1 - $0.0 < $1.1 - $1.0 })
        XCTAssertEqual(largestGap.0, gap.lowerBound, accuracy: 0.45)
        XCTAssertEqual(largestGap.1, gap.upperBound, accuracy: 0.45)
        let firstAudio = try XCTUnwrap(audio.first)
        let samples = frames.compactMap(\.nb_samples).reduce(0, +)
        let expectedAudio = lastAudio - firstAudio + 1024.0 / 48000 - (gap.upperBound - gap.lowerBound)
        XCTAssertEqual(Double(samples) / 48000, expectedAudio, accuracy: 0.25, "Lost PCM beyond the capture pause")
        try verifyMicrophoneTone(in: url, at: gap.upperBound + 0.75)
        print("CAPTURE GAP video frames before=\(before) after=\(after), audio gap=\(largestGap), final A/V delta=\(lastAudio - lastVideo)s")
    }

    func testSoftwareMultistreamRecoversAfterReceiverDisconnects() throws {
        try runPipeline([.youtube, .x], preset: .p720_30, encoder: .softwareX264,
                        format: .mp4, seconds: 10, disconnect: .youtube, restoreDestination: true)
    }

    func testSoftwareMultistreamRecoversWhenReceiverStartsLate() throws {
        try runPipeline([.youtube, .x], preset: .p720_30, encoder: .softwareX264,
                        format: .mp4, seconds: 8, offline: .x, restoreDestination: true)
    }

    func testSoftwareMultistreamLateJoinWithSparseVideo() throws {
        // A static scene prevents incidental scene-cut keyframes. Simulate a busy source
        // supplying only three frames per second to the 30 fps preset.
        // The reconnecting receiver needs another IDR before a 30-frame GOP elapses.
        try publishKnownCapture(fps: 3, seconds: 9, lateJoin: true)
    }

    func testSoftwareMultistreamReportsPermanentOutageAndKeepsHealthyReceiver() throws {
        try runPipeline([.youtube, .x], preset: .p720_30, encoder: .softwareX264,
                        format: .mp4, seconds: 8, offline: .x)
    }

    func testIndependentDestinationStopAndRetryLeavesPeerAndRecordingRunning() throws {
        try runPipeline([.youtube, .x], preset: .vertical720, encoder: .softwareX264,
                        format: .mov, seconds: 9, disconnect: .x, restoreDestination: true, manualRestart: true)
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
        let folder = TestStorage.root.appendingPathComponent("ss-quality-\(UUID())")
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
        let folder = TestStorage.root.appendingPathComponent("ss-cbr-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let ffmpeg = try executable("ffmpeg")
        let preset: VideoQualityPreset = .p720_30
        let dest = StreamDestinationConfig(platform: .youtube, isEnabled: true,
                                           ingestURL: "rtmp://127.0.0.1:\(try port())/live", streamKey: "cbr-test")
        let outputURL = folder.appendingPathComponent("cbr.flv")
        let receiver = try listen(dest, to: outputURL, ffmpeg: ffmpeg)
        defer { if receiver.isRunning { kill(receiver.processIdentifier, SIGKILL) } }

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

        let (tracks, duration) = try probeMedia(outputURL, live: true)
        let bytes = try XCTUnwrap(outputURL.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        let kbps = (Double(bytes) * 8.0 / 1000.0) / max(0.1, duration)
        let frames = try XCTUnwrap(tracks.first { $0.codec_name == "h264" }?.nb_read_frames.flatMap(Double.init))
        let frameShare = frames / max(0.1, duration * Double(preset.fps))
        print("CBR \(encoder.rawValue) low-motion kbps=\(Int(kbps.rounded())) target=\(preset.videoBitrateKbps) drops=\(streamer.droppedVideoFrames) frameShare=\(String(format: "%.2f", frameShare))")
        // Rate control budgets bitrate/fps per frame, so frames a CPU-starved machine never delivers also
        // lower the bitrate. That is deliberate: it is how skipped frames let a congested uplink catch up.
        // The 3-core hosted runner delivers 40-80% of 1080p frames, so CI only guards against the static-scene
        // collapse (~100 kbps); a Mac that keeps up must stay within 25% of the target.
        let share = ProcessInfo.processInfo.environment["GITHUB_ACTIONS"] == "true" ? 0.25 : 0.75
        XCTAssertGreaterThan(kbps, Double(preset.videoBitrateKbps) * share,
                             "Bitrate collapsed to \(Int(kbps)) kbps on low-motion scene (target \(preset.videoBitrateKbps) kbps)")
    }

    func testExtendedMatrix() throws {
        guard ProcessInfo.processInfo.environment["STREAMSHADOWS_STRESS"] == "1" else {
            throw XCTSkip("Set STREAMSHADOWS_STRESS=1 for the full local receiver matrix.")
        }
        let platforms: [StreamingPlatform] = [.youtube, .twitch, .kick, .x]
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
