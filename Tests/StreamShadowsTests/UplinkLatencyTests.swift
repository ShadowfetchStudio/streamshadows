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
/// `STREAMSHADOWS_UPLINK_PROFILE` (`congested`, the default, or `steady`), `STREAMSHADOWS_UPLINK_PRESET`
/// (default `1080p30`), `STREAMSHADOWS_UPLINK_ENCODER` (`h264_videotoolbox` default or `libx264`) and
/// `STREAMSHADOWS_UPLINK_REPORT` (a path for a JSON summary).
final class UplinkLatencyTests: XCTestCase {
    func testLatencyStaysBoundedOnCongestedUplink() throws {
        let env = ProcessInfo.processInfo.environment
        guard env["STREAMSHADOWS_UPLINK"] == "1" else { throw XCTSkip("Set STREAMSHADOWS_UPLINK=1 for the uplink latency run.") }
        let seconds = Double(env["STREAMSHADOWS_UPLINK_SECONDS"] ?? "") ?? 90
        let profile = UplinkProfile(rawValue: env["STREAMSHADOWS_UPLINK_PROFILE"] ?? "congested") ?? .congested
        let preset = VideoQualityPreset(rawValue: env["STREAMSHADOWS_UPLINK_PRESET"] ?? "1080p30") ?? .p1080_30
        let encoder = VideoEncoderPreference(rawValue: env["STREAMSHADOWS_UPLINK_ENCODER"] ?? "") ?? .hardwareVideoToolbox
        let mode = StreamLatencyMode(rawValue: env["STREAMSHADOWS_UPLINK_MODE"] ?? "") ?? .ultraLow
        let result = try UplinkLatencyBench.run(seconds: seconds, profile: profile, preset: preset, encoder: encoder, latencyMode: mode)
        print(result.summaryLine)
        for window in result.windows { print("UPLINK window \(window)") }
        if let path = env["STREAMSHADOWS_UPLINK_REPORT"] {
            let data = try JSONEncoder.pretty.encode(result)
            try data.write(to: URL(fileURLWithPath: path))
        }
        XCTAssertGreaterThan(result.samples, Int(seconds * 3), "Too few decoded markers to judge latency")
        if profile == .steady {
            XCTAssertLessThan(result.p95Ms, 400)
        } else {
            // A congested uplink must never build an ever-growing backlog: the last window stays near the first.
            XCTAssertLessThan(result.lastWindowMedianMs, 1_500)
            XCTAssertLessThan(result.p95Ms, 2_000)
        }
    }
}

enum UplinkProfile: String, Codable {
    /// No pacing: the relay only forwards. Measures the pipeline itself.
    case steady
    /// 10 s at 110% of the stream's bitrate, then a 5 s dip to 60%. Average capacity is about 93%
    /// of the stream, like busy Wi-Fi or a shared home uplink.
    case congested

    func bytesPerSecond(at t: Double, streamKbps: Int) -> Double? {
        switch self {
        case .steady: return nil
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
    var maxMediaAheadMs: Double
    var maxMediaPerSecondMs: Double

    var summaryLine: String {
        "UPLINK \(encoder) \(preset) \(latencyMode) \(profile) \(Int(seconds))s: samples=\(samples)/\(markersSent) "
            + "median=\(Int(medianMs))ms p95=\(Int(p95Ms))ms max=\(Int(maxMs))ms "
            + "first10s=\(Int(firstWindowMedianMs))ms last10s=\(Int(lastWindowMedianMs))ms "
            + "drops=\(droppedVideoFrames) received=\(Int(receivedKbps))kbps "
            + "mediaAhead=\(Int(maxMediaAheadMs))ms mediaPerSec=\(Int(maxMediaPerSecondMs))ms"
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
                    encoder: VideoEncoderPreference, latencyMode: StreamLatencyMode) throws -> UplinkLatencyResult {
        guard let ffmpeg = RTMPStreamer.detectFFmpegPath() else { throw XCTSkip("Install ffmpeg to run the uplink bench.") }
        let receiverPort = freePort()
        let relayPort = freePort()
        let streamKbps = preset.videoBitrateKbps + preset.audioBitrateKbps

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
        defer { if receiver.isRunning { kill(receiver.processIdentifier, SIGKILL) } }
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
        let publisher = RTMPStreamer()
        defer { compositor.stop(); mixer.stop(); publisher.stopAndWait() }
        if ProcessInfo.processInfo.environment["STREAMSHADOWS_UPLINK_VERBOSE"] == "1" {
            let origin = DispatchTime.now().uptimeNanoseconds
            publisher.onLogLine = { line in
                print(String(format: "UPLINK log %.2fs %@", Double(DispatchTime.now().uptimeNanoseconds - origin) / 1e9, line))
            }
            publisher.onTelemetry = { t in
                print(String(format: "UPLINK stats %.2fs frame=%d fps=%@ bitrate=%@ speed=%@ send=%.0fms live=%d drops=%d",
                             Double(DispatchTime.now().uptimeNanoseconds - origin) / 1e9, t.framesSent, t.fps, t.bitrate, t.speed,
                             t.sendDelayMs ?? -1, t.liveBitrateKbps ?? -1, t.droppedFrames))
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
        mixer.onMixedPCMFrame = { publisher.writeAudioFrame($0) }
        let destination = StreamDestinationConfig(platform: .youtube, isEnabled: true,
                                                  ingestURL: "rtmp://127.0.0.1:\(relayPort)/live", streamKey: "bench")
        try publisher.start(destinations: [destination], preset: preset, encoder: encoder,
                            customFFmpegPath: ffmpeg, latencyMode: latencyMode)
        compositor.start()
        mixer.start()

        let start = DispatchTime.now().uptimeNanoseconds
        relay.startClock(at: start)
        clock.start = start
        var sequence = 1
        while Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9 < seconds {
            clock.sent(sequence)
            compositor.updateScreenFrame(markerFrame(sequence))
            sequence = (sequence + 1) % (1 << 14)
            if sequence == 0 { sequence = 1 }
            Thread.sleep(forTimeInterval: 0.1)
        }
        let dropped = publisher.droppedVideoFrames
        if let path = ProcessInfo.processInfo.environment["STREAMSHADOWS_UPLINK_PACE_DUMP"] { pace.dump(to: path, origin: start) }
        let samples = clock.samples
        let latencies = samples.map(\.1).sorted()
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
            latencyMode: latencyMode.rawValue, seconds: seconds, samples: latencies.count, markersSent: sequence - 1,
            medianMs: percentile(latencies, 0.5), p95Ms: percentile(latencies, 0.95), maxMs: latencies.last ?? .nan,
            firstWindowMedianMs: windowMedians.first ?? .nan, lastWindowMedianMs: windowMedians.last ?? .nan,
            droppedVideoFrames: dropped, receivedKbps: kbps, windows: windows,
            maxMediaAheadMs: pace.maxAheadMs, maxMediaPerSecondMs: pace.maxMediaPerWallSecondMs)
    }
}

/// Watches the receiver's packet timestamps as they arrive. Ingest servers such as YouTube reject a
/// publisher whose media time runs ahead of real time ("faster than realtime").
final class MediaPaceProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var partial = ""
    /// (arrival seconds, media milliseconds) for stream 0 (video).
    private var points: [(Double, Double)] = []

    func append(_ data: Data) {
        let now = Double(DispatchTime.now().uptimeNanoseconds) / 1e9
        lock.withLock {
            partial += String(decoding: data, as: UTF8.self)
            while let newline = partial.firstIndex(of: "\n") {
                let line = String(partial[..<newline])
                partial = String(partial[partial.index(after: newline)...])
                let fields = line.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                guard fields.count >= 3, fields[0] == "0", let dts = Double(fields[1]) else { continue }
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
    private var sentAt: [Int: UInt64] = [:]
    private var seen: Set<Int> = []
    private var lastSeen = 0
    private var recorded: [(Double, Double)] = []
    var start: UInt64 = 0
    var samples: [(Double, Double)] { lock.withLock { recorded } }

    func sent(_ value: Int) {
        lock.withLock { sentAt[value] = DispatchTime.now().uptimeNanoseconds }
    }

    func received(_ value: Int) {
        let now = DispatchTime.now().uptimeNanoseconds
        lock.withLock {
            // Markers are shown in increasing order, so an older value is a misread, not a late frame.
            guard !seen.contains(value), value > lastSeen, let at = sentAt[value] else { return }
            lastSeen = value
            seen.insert(value)
            recorded.append((Double(at - start) / 1e9, Double(now - at) / 1e6))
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
        Thread.detachNewThread { [self] in acceptLoop() }
    }

    func startClock(at uptime: UInt64) {
        lock.withLock { clockStart = uptime }
    }

    func close() {
        let all = lock.withLock { () -> [Int32] in
            let copy = fds
            fds.removeAll()
            return copy
        }
        for fd in all { shutdown(fd, SHUT_RDWR); Darwin.close(fd) }
        shutdown(listenFD, SHUT_RDWR)
        Darwin.close(listenFD)
    }

    private func acceptLoop() {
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
        lock.withLock { fds = [client, server] }
        guard connected else { return }
        Thread.detachNewThread { [self] in pump(from: server, to: client, paced: false) }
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
