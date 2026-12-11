import XCTest
import CoreVideo
import Darwin
@testable import StreamShadows

/// Repeatable glass-to-glass latency measurement over a constrained uplink.
///
/// The publisher sends to a local relay that paces bytes like a home uplink, and the relay forwards to a
/// local FFmpeg RTMP receiver. Every 100 ms the synthetic screen shows a new 14-bit sequence number drawn as
/// bars. The receiver decodes each picture to 16 gray samples, so every decoded frame reports which capture
/// it came from. Latency is the time between the capture change and the first decoded picture carrying it.
/// Nothing leaves 127.0.0.1.
///
/// Opt in with `STREAMSHADOWS_UPLINK=1`. Optional: `STREAMSHADOWS_UPLINK_SECONDS` (default 90),
/// `STREAMSHADOWS_UPLINK_PROFILE` (`congested`, the default, `steady`, or `slowPeer`), `STREAMSHADOWS_UPLINK_PRESET`
/// (default `1080p30`), `STREAMSHADOWS_UPLINK_ENCODER` (`h264_videotoolbox` default or `libx264`) and
/// `STREAMSHADOWS_UPLINK_REPORT` (a path for a JSON summary).
final class UplinkLatencyTests: XCTestCase {
    func testLatencyStaysBoundedOnCongestedUplink() throws {
        let env = ProcessInfo.processInfo.environment
        guard env["STREAMSHADOWS_UPLINK"] == "1" else { throw XCTSkip("Set STREAMSHADOWS_UPLINK=1 for the uplink latency run.") }
        let seconds = try XCTUnwrap(Double(env["STREAMSHADOWS_UPLINK_SECONDS"] ?? "90"), "Invalid duration")
        guard seconds.isFinite, seconds > 0 else { return XCTFail("Duration must be finite and positive") }
        let profile = try XCTUnwrap(UplinkProfile(rawValue: env["STREAMSHADOWS_UPLINK_PROFILE"] ?? "congested"), "Unknown uplink profile")
        let preset = try XCTUnwrap(VideoQualityPreset(rawValue: env["STREAMSHADOWS_UPLINK_PRESET"] ?? "1080p30"), "Unknown video preset")
        let encoder = try XCTUnwrap(VideoEncoderPreference(rawValue: env["STREAMSHADOWS_UPLINK_ENCODER"] ?? VideoEncoderPreference.hardwareVideoToolbox.rawValue), "Unknown encoder")
        let mode = try XCTUnwrap(StreamLatencyMode(rawValue: env["STREAMSHADOWS_UPLINK_MODE"] ?? StreamLatencyMode.ultraLow.rawValue), "Unknown latency mode")
        let result = try UplinkLatencyBench.run(seconds: seconds, profile: profile, preset: preset, encoder: encoder, latencyMode: mode)
        print(result.summaryLine)
        for window in result.windows { print("UPLINK window \(window)") }
        if let path = env["STREAMSHADOWS_UPLINK_REPORT"] {
            let data = try JSONEncoder.pretty.encode(result)
            try data.write(to: URL(fileURLWithPath: path))
        }
        XCTAssertGreaterThan(result.samples, Int(seconds * 3), "Too few decoded markers to judge latency")
        if encoder == .hardwareVideoToolbox {
            XCTAssertEqual(result.maxDecodeOffsetMs, 0, "The hardware stream has no frame reordering")
            XCTAssertGreaterThan(result.maxMediaPerSecondMs, 0, "No receiver video clock samples")
        }
        if profile == .slowPeer {
            XCTAssertGreaterThan(result.samples, Int(Double(result.markersSent) * 0.80), "A slow second destination must not interrupt the healthy receiver")
            XCTAssertLessThan(result.p95Ms, 400)
        } else if profile == .steady {
            XCTAssertLessThan(result.p95Ms, 400)
        } else {
            // A congested uplink must never build an ever-growing backlog: the last window stays near the first.
            XCTAssertLessThan(result.lastWindowMedianMs, 1_500)
            XCTAssertLessThan(result.p95Ms, 2_000)
        }
    }

    func testLongBenchmarkCountsMarkersAfterTheBarcodeWraps() {
        let clock = MarkerClock()
        clock.start = DispatchTime.now().uptimeNanoseconds
        for value in 1..<(1 << 14) { clock.sent(value) }
        clock.received((1 << 14) - 1)
        clock.sent(1)
        clock.received(1)
        clock.received(1)
        XCTAssertEqual(clock.totalSent, 1 << 14)
        XCTAssertEqual(clock.samples.count, 2)
    }

    /// Reuse one publisher across a congestion/recovery cycle and an isolated two-output session.
    func testPublisherRestartAfterCongestion() throws {
        guard ProcessInfo.processInfo.environment["STREAMSHADOWS_UPLINK_RESTART"] == "1" else {
            throw XCTSkip("Set STREAMSHADOWS_UPLINK_RESTART=1 to exercise two successive RTMP sessions.")
        }
        let publisher = RTMPStreamer()
        let single = try UplinkLatencyBench.run(seconds: 38, profile: .recovery, preset: .p720_30,
                                                encoder: .hardwareVideoToolbox, latencyMode: .ultraLow, publisher: publisher)
        print(single.summaryLine)
        let lowest = try XCTUnwrap(single.videoKbpsSteps.min())
        XCTAssertLessThan(lowest, VideoQualityPreset.p720_30.videoBitrateKbps)
        XCTAssertGreaterThan(try XCTUnwrap(single.videoKbpsSteps.last), lowest, "Bitrate should rise on the restored connection")
        XCTAssertLessThan(single.lastWindowMedianMs, 400)
        let multi = try UplinkLatencyBench.run(seconds: 16, profile: .slowPeer, preset: .p720_30,
                                               encoder: .hardwareVideoToolbox, latencyMode: .ultraLow, publisher: publisher)
        print(multi.summaryLine)
        XCTAssertEqual(multi.videoKbpsSteps, [VideoQualityPreset.p720_30.videoBitrateKbps])
        XCTAssertGreaterThan(multi.samples, Int(Double(multi.markersSent) * 0.8))
        XCTAssertLessThan(multi.p95Ms, 400)
    }
}

enum UplinkProfile: String, Codable {
    /// No pacing: the relay only forwards. Measures the pipeline itself.
    case steady
    /// Healthy measured destination alongside a second receiver limited to 12% capacity after startup.
    case slowPeer
    /// One connection drops to half capacity from 4–10 seconds, then fully recovers.
    case recovery
    /// 10 s at 110% of the stream's bitrate, then a 5 s dip to 60%. Average capacity is about 93%
    /// of the stream, like busy Wi-Fi or a shared home uplink.
    case congested

    func bytesPerSecond(at t: Double, streamKbps: Int) -> Double? {
        switch self {
        case .steady, .slowPeer: return nil
        case .recovery: return (4..<10).contains(t) ? Double(streamKbps) * 1_000 / 8 * 0.5 : nil
        case .congested:
            let factor = t.truncatingRemainder(dividingBy: 15) < 10 ? 1.10 : 0.60
            return Double(streamKbps) * 1000 / 8 * factor
        }
    }
}

struct UplinkLatencyResult: Codable {
    var profile: String
    var preset: String
    var encoder: String
    var latencyMode: String
    var seconds: Double
    var samples: Int
    var markersSent: Int
    var medianMs: Double
    var p95Ms: Double
    var maxMs: Double
    var firstWindowMedianMs: Double
    var lastWindowMedianMs: Double
    var droppedVideoFrames: Int
    var receivedKbps: Double
    var windows: [String]
    var maxDecodeOffsetMs: Double
    var maxMediaAheadMs: Double
    var maxMediaPerSecondMs: Double
    var videoKbpsSteps: [Int]

    var summaryLine: String {
        "UPLINK \(encoder) \(preset) \(latencyMode) \(profile) \(Int(seconds))s: samples=\(samples)/\(markersSent) "
            + "median=\(Int(medianMs))ms p95=\(Int(p95Ms))ms max=\(Int(maxMs))ms "
            + "first10s=\(Int(firstWindowMedianMs))ms last10s=\(Int(lastWindowMedianMs))ms "
            + "drops=\(droppedVideoFrames) received=\(Int(receivedKbps))kbps "
            + "mediaAhead=\(Int(maxMediaAheadMs))ms mediaPerSec=\(Int(maxMediaPerSecondMs))ms videoKbps=\(videoKbpsSteps)"
    }
}

extension JSONEncoder {
    static var pretty: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }
}

enum UplinkLatencyBench {
    static func freePort() -> UInt16 {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(fd) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &address) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, size) == 0 && getsockname(fd, $0, &size) == 0
            }
        }
        return UInt16(bigEndian: address.sin_port)
    }

    /// 16 vertical bars: white guard, 14 data bits (MSB first), black guard.
    static func markerFrame(_ sequence: Int) -> CVPixelBuffer? {
        var pixel: CVPixelBuffer?
        guard CVPixelBufferCreate(nil, 256, 144, kCVPixelFormatType_32BGRA, nil, &pixel) == kCVReturnSuccess,
              let buffer = pixel else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let stride = CVPixelBufferGetBytesPerRow(buffer) / 4
        let pixels = base.assumingMemoryBound(to: UInt32.self)
        for bar in 0..<16 {
            let on: Bool
            switch bar {
            case 0: on = true
            case 15: on = false
            default: on = (sequence >> (14 - bar)) & 1 == 1
            }
            let color: UInt32 = on ? 0xffffffff : 0xff000000
            for y in 0..<144 {
                for x in (bar * 16)..<(bar * 16 + 16) { pixels[y * stride + x] = color }
            }
        }
        return buffer
    }

    static func decode(_ bars: ArraySlice<UInt8>) -> Int? {
        guard bars.count == 16, let first = bars.first, let last = bars.last, first > 170, last < 85 else { return nil }
        var value = 0
        for sample in bars.dropFirst().dropLast() {
            if sample > 100 && sample < 155 { return nil } // Mid-transition blend.
            value = (value << 1) | (sample >= 128 ? 1 : 0)
        }
        return value
    }

    static func run(seconds: Double, profile: UplinkProfile, preset: VideoQualityPreset,
                    encoder: VideoEncoderPreference, latencyMode: StreamLatencyMode,
                    publisher: RTMPStreamer = RTMPStreamer()) throws -> UplinkLatencyResult {
        guard let ffmpeg = RTMPStreamer.detectFFmpegPath() else { throw XCTSkip("Install ffmpeg to run the uplink bench.") }
        let receiverPort = freePort()
        let relayPort = freePort()
        let streamKbps = preset.videoBitrateKbps + preset.audioBitrateKbps

        let slowReceiver = Process()
        var slowRelay: PacedRelay?
        var slowDestination: StreamDestinationConfig?
        defer {
            slowRelay?.close()
            if slowReceiver.isRunning {
                kill(slowReceiver.processIdentifier, SIGKILL)
                slowReceiver.waitUntilExit()
            }
        }
        if profile == .slowPeer {
            let port = freePort()
            slowReceiver.executableURL = URL(fileURLWithPath: ffmpeg)
            slowReceiver.arguments = ["-nostdin", "-v", "error", "-listen", "1", "-i",
                                      "rtmp://127.0.0.1:\(port)/live/peer", "-c", "copy", "-f", "null", "-"]
            slowReceiver.standardError = FileHandle.nullDevice
            slowReceiver.standardOutput = FileHandle.nullDevice
            try slowReceiver.run()
            let slowPort = freePort()
            slowRelay = try PacedRelay(listenPort: slowPort, targetPort: port) { t in
                t < 3 ? nil : Double(streamKbps) * 1_000 / 8 * 0.12
            }
            slowDestination = StreamDestinationConfig(platform: .twitch, isEnabled: true,
                                                       ingestURL: "rtmp://127.0.0.1:\(slowPort)/live", streamKey: "peer")
        }

        let receiver = Process()
        let output = Pipe()
        receiver.executableURL = URL(fileURLWithPath: ffmpeg)
        receiver.arguments = ["-v", "error", "-listen", "1", "-probesize", "8192", "-analyzeduration", "1",
                              "-fflags", "nobuffer", "-flags", "low_delay", "-threads", "1",
                              "-i", "rtmp://127.0.0.1:\(receiverPort)/live/bench",
                              "-map", "0:v", "-vf", "scale=16:1:flags=area", "-pix_fmt", "gray",
                              "-f", "rawvideo", "-flush_packets", "1", "pipe:1",
                              // Per-packet timestamps as they arrive: how fast media time advances against real time.
                              "-map", "0", "-c", "copy", "-f", "framecrc", "-flush_packets", "1", "pipe:2"]
        receiver.standardOutput = output
        let packets = Pipe()
        receiver.standardError = packets
        try receiver.run()
        defer {
            if receiver.isRunning {
                kill(receiver.processIdentifier, SIGKILL)
                receiver.waitUntilExit()
            }
        }
        Thread.sleep(forTimeInterval: 0.3)

        let relay = try PacedRelay(listenPort: relayPort, targetPort: receiverPort) { t in
            profile.bytesPerSecond(at: t, streamKbps: streamKbps)
        }
        defer { relay.close() }

        let clock = MarkerClock()
        let pending = PendingBytes()
        output.fileHandleForReading.readabilityHandler = { handle in
            let bytes = handle.availableData
            for frame in pending.frames(appending: bytes) {
                if let value = decode(frame[...]) { clock.received(value) }
            }
        }
        defer { output.fileHandleForReading.readabilityHandler = nil }
        let pace = MediaPaceProbe()
        packets.fileHandleForReading.readabilityHandler = { pace.append($0.availableData) }
        defer { packets.fileHandleForReading.readabilityHandler = nil }

        let compositor = FrameCompositor()
        let mixer = AudioMixer()
        defer { compositor.stop(); mixer.stop(); publisher.stopAndWait() }
        if ProcessInfo.processInfo.environment["STREAMSHADOWS_UPLINK_VERBOSE"] == "1" {
            let origin = DispatchTime.now().uptimeNanoseconds
            publisher.onLogLine = { line in
                print(String(format: "UPLINK log %.2fs %@", Double(DispatchTime.now().uptimeNanoseconds - origin) / 1e9, line))
            }
            publisher.onTelemetry = { t in
                print(String(format: "UPLINK stats %.2fs frame=%d fps=%@ bitrate=%@ speed=%@ send=%.0fms live=%d drops=%d pace=%.3f queue=%.0fms peak=%.0fms jitter=%.1fms",
                             Double(DispatchTime.now().uptimeNanoseconds - origin) / 1e9, t.framesSent, t.fps, t.bitrate, t.speed,
                             t.sendDelayMs ?? -1, t.liveBitrateKbps ?? -1, t.droppedFrames,
                             t.sendPace ?? -1, t.socketBacklogMs ?? -1, t.peakBacklogMs ?? -1, t.networkJitterMs ?? -1))
            }
        }
        var config = CompositorConfig()
        config.width = preset.width
        config.height = preset.height
        config.fps = preset.fps
        config.isStreaming = true
        compositor.updateScreenFrame(markerFrame(0))
        compositor.updateConfig(config)
        compositor.onEncodedVideoFrame = { publisher.writeVideoFrame($0) }
        var mix = AudioMixerSettings()
        mix.isStreaming = true
        mixer.updateSettings(mix)
        mixer.onTimestampedPCMFrame = { publisher.writeAudioFrame($0, captureTimeNs: $1) }
        let destination = StreamDestinationConfig(platform: .youtube, isEnabled: true,
                                                  ingestURL: "rtmp://127.0.0.1:\(relayPort)/live", streamKey: "bench")
        try publisher.start(destinations: [destination] + [slowDestination].compactMap { $0 }, preset: preset, encoder: encoder,
                            customFFmpegPath: ffmpeg, latencyMode: latencyMode)
        compositor.start()
        mixer.start()

        let start = DispatchTime.now().uptimeNanoseconds
        relay.startClock(at: start)
        slowRelay?.startClock(at: start)
        clock.start = start
        var sequence = 1
        var videoKbpsSteps: [Int] = []
        while Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9 < seconds {
            if let rate = publisher.currentLiveBitrateKbps, rate != videoKbpsSteps.last {
                videoKbpsSteps.append(rate)
            }
            clock.sent(sequence)
            compositor.updateScreenFrame(markerFrame(sequence))
            sequence = (sequence + 1) % (1 << 14)
            if sequence == 0 { sequence = 1 }
            Thread.sleep(forTimeInterval: 0.1)
        }
        if let slowRelay {
            XCTAssertGreaterThan(slowRelay.forwardedBytes, 32_768, "The slow peer must actually receive media")
        }
        let dropped = publisher.droppedVideoFrames
        if let path = ProcessInfo.processInfo.environment["STREAMSHADOWS_UPLINK_PACE_DUMP"] { pace.dump(to: path, origin: start) }
        let samples = clock.samples
        let latencies = samples.map(\.1).sorted()
        guard !latencies.isEmpty else {
            throw NSError(domain: "UplinkLatencyBench", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "The local RTMP receiver decoded no capture markers."])
        }
        func percentile(_ values: [Double], _ p: Double) -> Double {
            guard !values.isEmpty else { return .nan }
            return values[min(values.count - 1, Int(Double(values.count - 1) * p))]
        }
        var windows: [String] = []
        var windowMedians: [Double] = []
        var lower = 0.0
        while lower < seconds {
            let slice = samples.filter { $0.0 >= lower && $0.0 < lower + 10 }.map(\.1).sorted()
            if !slice.isEmpty {
                windowMedians.append(percentile(slice, 0.5))
                windows.append("\(Int(lower))-\(Int(lower + 10))s n=\(slice.count) median=\(Int(percentile(slice, 0.5)))ms max=\(Int(slice.last ?? 0))ms")
            }
            lower += 10
        }
        let kbps = Double(relay.forwardedBytes) * 8 / 1000 / seconds
        return UplinkLatencyResult(
            profile: profile.rawValue, preset: preset.rawValue, encoder: encoder.rawValue,
            latencyMode: latencyMode.rawValue, seconds: seconds, samples: latencies.count, markersSent: clock.totalSent,
            medianMs: percentile(latencies, 0.5), p95Ms: percentile(latencies, 0.95), maxMs: latencies.last ?? .nan,
            firstWindowMedianMs: windowMedians.first ?? .nan, lastWindowMedianMs: windowMedians.last ?? .nan,
            droppedVideoFrames: dropped, receivedKbps: kbps, windows: windows,
            maxDecodeOffsetMs: pace.maxDecodeOffsetMs, maxMediaAheadMs: pace.maxAheadMs, maxMediaPerSecondMs: pace.maxMediaPerWallSecondMs, videoKbpsSteps: videoKbpsSteps)
    }
}

/// Watches the receiver's packet timestamps as they arrive. Ingest servers such as YouTube reject a
/// publisher whose media time runs ahead of real time ("faster than realtime").
final class MediaPaceProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var partial = ""
    /// (arrival seconds, media milliseconds) for stream 0 (video).
    private var points: [(Double, Double)] = []
    private var decodeOffsetMs = 0.0
    var maxDecodeOffsetMs: Double { lock.withLock { decodeOffsetMs } }

    func append(_ data: Data) {
        let now = Double(DispatchTime.now().uptimeNanoseconds) / 1e9
        lock.withLock {
            partial += String(decoding: data, as: UTF8.self)
            while let newline = partial.firstIndex(of: "\n") {
                let line = String(partial[..<newline])
                partial = String(partial[partial.index(after: newline)...])
                let fields = line.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                guard fields.count >= 3, fields[0] == "0", let dts = Double(fields[1]),
                      let pts = Double(fields[2]) else { continue }
                decodeOffsetMs = max(decodeOffsetMs, abs(pts - dts))
                points.append((now, dts))
            }
        }
    }

    func dump(to path: String, origin: UInt64) {
        let o = Double(origin) / 1e9
        let text = lock.withLock { points.map { String(format: "%.3f,%.0f", $0.0 - o, $0.1) }.joined(separator: "\n") }
        try? text.write(toFile: path, atomically: true, encoding: .utf8)
    }

    /// Largest amount by which media time advanced more than real time between any two packets.
    var maxAheadMs: Double {
        lock.withLock {
            var best = 0.0
            var minLag = Double.infinity   // min over earlier packets of (media - wall)
            for (t, d) in points {
                let lag = d - t * 1000
                if minLag.isFinite { best = max(best, lag - minLag) }
                minLag = min(minLag, lag)
            }
            return best
        }
    }

    /// Most media time delivered within any one second of arrival time (1,000 is realtime).
    var maxMediaPerWallSecondMs: Double {
        lock.withLock {
            var best = 0.0
            var lower = 0
            for upper in points.indices {
                while points[upper].0 - points[lower].0 > 1 { lower += 1 }
                best = max(best, points[upper].1 - points[lower].1)
            }
            return best
        }
    }
}

/// Records when each marker was shown and when the receiver first decoded it.
final class MarkerClock: @unchecked Sendable {
    private let lock = NSLock()
    private var sentAt: [Int: (ordinal: Int, uptime: UInt64)] = [:]
    private var sentCount = 0
    private var lastSeenOrdinal = 0
    var totalSent: Int { lock.withLock { sentCount } }
    private var recorded: [(Double, Double)] = []
    var start: UInt64 = 0
    var samples: [(Double, Double)] { lock.withLock { recorded } }

    func sent(_ value: Int) {
        lock.withLock {
            sentCount += 1
            sentAt[value] = (sentCount, DispatchTime.now().uptimeNanoseconds)
        }
    }

    func received(_ value: Int) {
        let now = DispatchTime.now().uptimeNanoseconds
        lock.withLock {
            // The 14-bit barcode wraps after about 28 minutes. Compare the source ordinals
            // so following laps still contribute samples and repeated decodes count only once.
            guard let mark = sentAt[value], mark.ordinal > lastSeenOrdinal, now >= mark.uptime else { return }
            lastSeenOrdinal = mark.ordinal
            recorded.append((Double(mark.uptime - start) / 1e9, Double(now - mark.uptime) / 1e6))
        }
    }
}

final class PendingBytes: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer: [UInt8] = []

    func frames(appending data: Data) -> [[UInt8]] {
        lock.withLock {
            buffer.append(contentsOf: data)
            var result: [[UInt8]] = []
            while buffer.count >= 16 {
                result.append(Array(buffer.prefix(16)))
                buffer.removeFirst(16)
            }
            return result
        }
    }
}

/// One-connection TCP relay. Upstream bytes are paced to `rate(t)` bytes per second; a small receive
/// window models a real network path instead of letting loopback absorb unlimited data.
final class PacedRelay: @unchecked Sendable {
    private let listenFD: Int32
    private let targetPort: UInt16
    private let rate: @Sendable (Double) -> Double?
    private let lock = NSLock()
    private var clockStart: UInt64 = 0
    private var fds: [Int32] = []
    private let workers = DispatchGroup()
    private var closing = false
    private var bytes = 0
    var forwardedBytes: Int { lock.withLock { bytes } }

    init(listenPort: UInt16, targetPort: UInt16, rate: @escaping @Sendable (Double) -> Double?) throws {
        self.targetPort = targetPort
        self.rate = rate
        listenFD = socket(AF_INET, SOCK_STREAM, 0)
        var one: Int32 = 1
        setsockopt(listenFD, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))
        var window: Int32 = 64 * 1024
        setsockopt(listenFD, SOL_SOCKET, SO_RCVBUF, &window, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        address.sin_port = listenPort.bigEndian
        let bound = withUnsafePointer(to: &address) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(listenFD, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0
            }
        }
        guard bound, listen(listenFD, 1) == 0 else {
            Darwin.close(listenFD)
            throw NSError(domain: "PacedRelay", code: Int(errno))
        }
        workers.enter()
        Thread.detachNewThread { [self] in
            defer { workers.leave() }
            acceptLoop()
        }
    }

    func startClock(at uptime: UInt64) {
        lock.withLock { clockStart = uptime }
    }

    func close() {
        let all = lock.withLock {
            closing = true
            return fds
        }
        for fd in all { shutdown(fd, SHUT_RDWR) }
        // Wait for both pumps before closing descriptors. A subsequent fixture can immediately
        // reuse their numbers, so outstanding writes or shutdowns must finish first.
        workers.wait()
        for fd in all { Darwin.close(fd) }
        Darwin.close(listenFD)
    }

    private func acceptLoop() {
        var listener = pollfd(fd: listenFD, events: Int16(POLLIN), revents: 0)
        repeat {
            if lock.withLock({ closing }) { return }
            let ready = poll(&listener, 1, 100)
            if ready > 0 { break }
            if ready < 0 && errno != EINTR { return }
        } while true
        let client = accept(listenFD, nil, nil)
        guard client >= 0 else { return }
        let server = socket(AF_INET, SOCK_STREAM, 0)
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        address.sin_port = targetPort.bigEndian
        let connected = withUnsafePointer(to: &address) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(server, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0
            }
        }
        var one: Int32 = 1
        setsockopt(server, IPPROTO_TCP, TCP_NODELAY, &one, socklen_t(MemoryLayout<Int32>.size))
        let registered = lock.withLock {
            guard connected, !closing else { return false }
            fds = [client, server]
            return true
        }
        guard registered else {
            Darwin.close(client)
            Darwin.close(server)
            return
        }
        workers.enter()
        Thread.detachNewThread { [self] in
            defer { workers.leave() }
            pump(from: server, to: client, paced: false)
        }
        pump(from: client, to: server, paced: true)
    }

    private func pump(from source: Int32, to destination: Int32, paced: Bool) {
        var buffer = [UInt8](repeating: 0, count: 4096)
        var next = DispatchTime.now().uptimeNanoseconds
        while true {
            let count = read(source, &buffer, buffer.count)
            if count <= 0 { break }
            if paced {
                let now = DispatchTime.now().uptimeNanoseconds
                let start = lock.withLock { clockStart }
                let t = start == 0 || now < start ? 0 : Double(now - start) / 1e9
                if let bytesPerSecond = rate(t), bytesPerSecond > 0 {
                    // Keep up to 20 ms of credit so scheduler oversleep does not lower the modeled capacity.
                    next = max(next, now &- 20_000_000) + UInt64(Double(count) / bytesPerSecond * 1e9)
                    if next > now { usleep(useconds_t((next - now) / 1000)) }
                }
                lock.withLock { bytes += count }
            }
            var offset = 0
            while offset < count {
                let written = buffer.withUnsafeBytes { write(destination, $0.baseAddress! + offset, count - offset) }
                if written <= 0 { return }
                offset += written
            }
        }
        shutdown(destination, SHUT_WR)
    }
}
