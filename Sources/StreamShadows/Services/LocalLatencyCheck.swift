import CoreVideo
import Darwin
import Foundation

struct LocalLatencyResult: Sendable {
    let preset: VideoQualityPreset
    let encoder: VideoEncoderPreference
    let samples: [Double]

    var medianMilliseconds: Double {
        let sorted = samples.sorted()
        return (sorted[(sorted.count - 1) / 2] + sorted[sorted.count / 2]) / 2
    }
    var maximumMilliseconds: Double { samples.max() ?? 0 }
}

private struct LatencyCheckError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// The reader timestamps the decoded pixel on its own queue, independently of UI or polling delays.
private final class DecodedPulseClock: @unchecked Sendable {
    private let lock = NSLock()
    private var ready = false
    private var pending: (bright: Bool, sent: UInt64)?
    private var samples = [Double]()
    private var publisherError: String?

    var hasDarkFrame: Bool { lock.withLock { ready } }
    var delays: [Double] { lock.withLock { samples } }
    var failure: String? { lock.withLock { publisherError } }

    func failed(_ message: String) { lock.withLock { publisherError = message } }

    func mark(bright: Bool) {
        lock.withLock { pending = (bright, DispatchTime.now().uptimeNanoseconds) }
    }

    func received(_ bytes: Data) {
        lock.withLock {
            for byte in bytes {
                let bright = byte > 128
                if !bright { ready = true }
                guard let change = pending, change.bright == bright else { continue }
                let elapsed = DispatchTime.now().uptimeNanoseconds - change.sent
                samples.append(Double(elapsed) / 1_000_000)
                pending = nil
            }
        }
    }
}

enum LocalLatencyCheck {
    static func run(preset: VideoQualityPreset, encoder: VideoEncoderPreference,
                    ffmpegPath: String) async throws -> LocalLatencyResult {
        try Task.checkCancellation()
        guard let binary = RTMPStreamer.detectFFmpegPath(customPath: ffmpegPath) else {
            throw RTMPStreamerError.ffmpegNotFound
        }
        let port = try loopbackPort()
        let session = StreamDestinationConfig(platform: .custom, isEnabled: true,
                                              ingestURL: "rtmp://127.0.0.1:\(port)/local",
                                              streamKey: UUID().uuidString)
        guard let address = session.fullRTMPURL else { throw RTMPStreamerError.noValidDestinations }
        let receiver = Process()
        let pixels = Pipe()
        let clock = DecodedPulseClock()
        receiver.executableURL = URL(fileURLWithPath: binary)
        receiver.arguments = ["-nostdin", "-v", "error", "-listen", "1", "-timeout", "8", "-probesize", "8192",
                              "-analyzeduration", "1", "-flags", "low_delay", "-threads", "1",
                              "-i", address, "-map", "0:v", "-vf", "scale=1:1", "-pix_fmt", "gray",
                              "-f", "rawvideo", "-flush_packets", "1", "pipe:1"]
        receiver.environment = RTMPStreamer.encoderEnvironment(ProcessInfo.processInfo.environment)
        receiver.standardOutput = pixels
        receiver.standardError = FileHandle.nullDevice
        try receiver.run()
        try? pixels.fileHandleForWriting.close()
        pixels.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil } else { clock.received(data) }
        }
        let publisher = RTMPStreamer()
        let compositor = FrameCompositor()
        let mixer = AudioMixer()
        defer {
            compositor.stop()
            mixer.stop()
            if receiver.isRunning { kill(receiver.processIdentifier, SIGKILL) }
            receiver.waitUntilExit()
            pixels.fileHandleForReading.readabilityHandler = nil
            publisher.stopAndWait(timeout: 2)
        }
        // FFmpeg accepts one connection. Probe for its bound port without consuming that connection.
        try await wait(seconds: 4, timeout: "The local decoder could not start.", receiver: receiver,
                       clock: clock) { try loopbackPortInUse(port) }

        let frames = try [false, true].map { try testFrame(bright: $0, width: preset.width, height: preset.height) }
        let contentRect = CGRect(x: 0, y: 0, width: preset.width, height: preset.height)
        var config = CompositorConfig()
        config.width = preset.width
        config.height = preset.height
        config.fps = preset.fps
        config.isStreaming = true
        config.isPreviewPaused = true
        compositor.updateConfig(config)
        compositor.updateScreenFrame(frames[0], contentRect: contentRect)
        compositor.onEncodedVideoFrame = { publisher.writeVideoFrame($0) }
        var audio = AudioMixerSettings()
        audio.isStreaming = true
        mixer.updateSettings(audio)
        mixer.onMixedPCMFrame = { publisher.writeAudioFrame($0) }
        publisher.onTerminated = { _, error in
            clock.failed(error ?? "The selected encoder stopped during the check.")
        }
        try publisher.start(destinations: [session], preset: preset, encoder: encoder, customFFmpegPath: binary)
        compositor.start()
        mixer.start()
        try await wait(seconds: 8, timeout: "No starting frame reached the local decoder.", receiver: receiver,
                       clock: clock) { clock.hasDarkFrame }
        for index in 0..<8 {
            // Vary the phase against both 30 and 60 fps frame clocks.
            try await Task.sleep(for: .milliseconds(211 + 17 * index))
            let bright = index.isMultiple(of: 2)
            clock.mark(bright: bright)
            compositor.updateScreenFrame(frames[bright ? 1 : 0], contentRect: contentRect)
            try await wait(seconds: 2, timeout: "A video change did not reach the local decoder in time.",
                           receiver: receiver, clock: clock) { clock.delays.count == index + 1 }
        }
        return LocalLatencyResult(preset: preset, encoder: encoder, samples: clock.delays)
    }

    private static func wait(seconds: Int, timeout: String, receiver: Process,
                             clock: DecodedPulseClock, until ready: () throws -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(seconds)
        while true {
            try Task.checkCancellation()
            if let failure = clock.failure { throw LatencyCheckError(message: failure) }
            guard receiver.isRunning else { throw LatencyCheckError(message: "The local FFmpeg decoder stopped.") }
            if try ready() { return }
            guard ContinuousClock.now < deadline else { throw LatencyCheckError(message: timeout) }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private static func testFrame(bright: Bool, width: Int, height: Int) throws -> CVPixelBuffer {
        var frame: CVPixelBuffer?
        guard CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, nil, &frame) == kCVReturnSuccess,
              let frame, CVPixelBufferLockBaseAddress(frame, []) == kCVReturnSuccess else {
            throw LatencyCheckError(message: "Could not create the local test image.")
        }
        defer { CVPixelBufferUnlockBaseAddress(frame, []) }
        guard let storage = CVPixelBufferGetBaseAddress(frame) else {
            throw LatencyCheckError(message: "Could not access the local test image.")
        }
        storage.assumingMemoryBound(to: UInt32.self).initialize(repeating: bright ? 0xffff_ffff : 0xff00_0000,
                                                                count: CVPixelBufferGetDataSize(frame) / 4)
        return frame
    }

    private static func loopbackPortInUse(_ port: UInt16) throws -> Bool {
        do {
            _ = try loopbackPort(port)
            return false
        } catch let error as POSIXError where error.code == .EADDRINUSE { return true }
    }

    private static func loopbackPort(_ port: UInt16 = 0) throws -> UInt16 {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(fd) }
        var address = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        address.sin_len = UInt8(length)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        address.sin_port = port.bigEndian
        try withUnsafeMutablePointer(to: &address) { pointer in
            try pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                guard Darwin.bind(fd, $0, length) == 0, getsockname(fd, $0, &length) == 0 else {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
            }
        }
        return UInt16(bigEndian: address.sin_port)
    }
}
