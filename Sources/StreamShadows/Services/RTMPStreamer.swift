import Foundation
import Darwin

public enum RTMPStreamerError: LocalizedError, Sendable {
    case alreadyStreaming
    case invalidConfiguration(String)
    case ffmpegNotFound
    case noValidDestinations
    case pipeCreationFailed(String)
    case processFailedToStart(String)

    public var errorDescription: String? {
        switch self {
        case .alreadyStreaming: return "A stream is already active or finishing."
        case .invalidConfiguration(let message): return message
        case .ffmpegNotFound:
            return "FFmpeg was not found. Install FFmpeg (e.g. `brew install ffmpeg`) or set its path in the Output tab."
        case .noValidDestinations:
            return "Enable at least one streaming platform (YouTube, Twitch, or X) with a valid rtmp:// or rtmps:// URL and stream key."
        case .pipeCreationFailed(let msg):
            return "Failed to initialize media pipes: \(msg)"
        case .processFailedToStart(let msg):
            return "Failed to launch FFmpeg encoder: \(msg)"
        }
    }
}

/// Manages FFmpeg hardware/software encoding and RTMP(S) output to one or multiple platforms.
public final class RTMPStreamer: @unchecked Sendable {
    public static let maxPendingVideoFrames = 6
    public static let maxPendingAudioFrames = 24

    private let lock = NSLock()
    private let lifecycle = NSLock()
    private let finalization = DispatchGroup()
    private var process: Process?
    private var tempDirURL: URL?

    private var videoFD: Int32 = -1
    private var audioFD: Int32 = -1
    private var isStopping = true
    private var secretsToRedact: [String] = []
    private var lastErrorLine: String?
    private var videoCadence: PublisherFrameCadence?
    private var latestFrame = 0
    private var lastProgress = DispatchTime.now()
    private var watchdog: DispatchSourceTimer?
    private var platforms: [StreamingPlatform] = []
    public var onDestinationFailure: (@Sendable (StreamingPlatform) -> Void)?

    private var pendingVideoFrames: Int = 0
    private var pendingAudioFrames: Int = 0
    private var droppedFrames = 0
    public var droppedVideoFrames: Int { lock.withLock { droppedFrames } }
    private var nv12Converter: NV12Converter? // Owned by videoWriteQueue.
    private var activeVideoSize: (width: Int, height: Int) = (0, 0)

    private let videoWriteQueue = DispatchQueue(label: "com.shadowfetch.streamshadows.rtmp.video", qos: .userInteractive)
    private let audioWriteQueue = DispatchQueue(label: "com.shadowfetch.streamshadows.rtmp.audio", qos: .userInteractive)

    public var onTelemetry: (@Sendable (StreamTelemetry) -> Void)?
    public var onLogLine: (@Sendable (String) -> Void)?
    public var onTerminated: (@Sendable (Int32, String?) -> Void)?

    public init() {
        // Ignore SIGPIPE so writing to a closed FFmpeg FIFO returns EPIPE instead of terminating the app
        signal(SIGPIPE, SIG_IGN)
    }

    public static func detectFFmpegPath(customPath: String = "") -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        func isExecutableFile(_ path: String) -> Bool {
            var info = stat()
            return stat(path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFREG
                && FileManager.default.isExecutableFile(atPath: path)
        }
        var candidates: [String] = []
        let trimmedCustom = customPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedCustom.isEmpty {
            return isExecutableFile(trimmedCustom) ? trimmedCustom : nil
        }
        if let bundlePath = Bundle.main.resourcePath {
            candidates.append("\(bundlePath)/ffmpeg")
        }
        candidates.append(contentsOf: [
            "\(home)/.local/bin/ffmpeg",
            "/opt/homebrew/bin/ffmpeg",
            "/usr/local/bin/ffmpeg",
            "/usr/bin/ffmpeg"
        ])

        for path in candidates where isExecutableFile(path) {
            return path
        }

        if let envPath = ProcessInfo.processInfo.environment["PATH"] {
            for dir in envPath.split(separator: ":") {
                let candidate = "\(dir)/ffmpeg"
                if isExecutableFile(candidate) {
                    return candidate
                }
            }
        }
        return nil
    }

    /// Escapes special characters for FFmpeg's `tee` muxer target syntax.
    public static func escapeTeeTarget(_ target: String) -> String {
        var escaped = ""
        escaped.reserveCapacity(target.count + 8)
        for ch in target {
            switch ch {
            case "\\", "|", "[", "]", "'":
                escaped.append("\\")
                escaped.append(ch)
            default:
                escaped.append(ch)
            }
        }
        return escaped
    }

    public static func buildFFmpegArguments(
        videoPipePath: String,
        audioPipePath: String,
        preset: VideoQualityPreset,
        encoder: VideoEncoderPreference,
        destinationURLs: [String],
        includesX: Bool = false,
        autoReconnect: Bool = true
    ) -> [String] {
        let fps = preset.publishingFPS(includesX: includesX)
        var args: [String] = [
            "-nostdin", "-hide_banner",
            "-loglevel", "warning",
            "-stats",
        ]
        args += RawCaptureInputs.arguments(video: videoPipePath, audio: audioPipePath, preset: preset, fps: fps)
        args += [
            "-map", "0:v:0",
            "-map", "1:a:0",
            "-c:v", encoder.rawValue,
            "-pix_fmt", encoder == .hardwareVideoToolbox ? "nv12" : "yuv420p",
            "-vf", "setpts=(RTCTIME-RTCSTART)/(1000000*TB)",
            "-r", "\(fps)",
            "-bf", "0",
            "-g", "\(fps * (includesX && destinationURLs.count == 1 ? 3 : 2))",
            "-b:v", "\(preset.videoBitrateKbps)k"
        ]

        if encoder == .hardwareVideoToolbox {
            // VideoToolbox treats -constant_bit_rate and -maxrate (DataRateLimits) as mutually exclusive:
            // passing -maxrate silently disables CBR and causes bitrate to collapse on low-motion scenes.
            args.append(contentsOf: [
                "-profile:v", "high",
                "-coder", "cabac",
                "-constant_bit_rate", "true",
                "-prio_speed", "true",
                "-realtime", "true"
            ])
        } else {
            args.append(contentsOf: [
                "-minrate", "\(preset.videoBitrateKbps)k",
                "-maxrate", "\(preset.videoBitrateKbps)k",
                "-bufsize", "\(preset.videoBitrateKbps * 2)k",
                "-preset", "veryfast",
                "-tune", "zerolatency",
                "-x264-params", "nal-hrd=cbr:force-cfr=1"
            ])
        }

        // Audio encoding
        args.append(contentsOf: [
            "-c:a", "aac",
            "-b:a", "\(includesX ? 128 : preset.audioBitrateKbps)k",
            "-ar", "48000",
            "-ac", "2"
        ])

        if destinationURLs.count == 1, let onlyURL = destinationURLs.first {
            args.append(contentsOf: [
                "-rw_timeout", "10000000", "-flush_packets", "1", "-flvflags", "no_duration_filesize", "-f", "flv",
                onlyURL
            ])
        } else {
            // Each destination gets its own bounded encoded-packet queue (~3s of video+audio packets).
            // A brief network hiccup should not trigger keyframe-drop cascades, while a stalled receiver
            // still cannot hold up a healthy broadcast or the capture pipeline.
            var fifoOptions = "queue_size=240:drop_pkts_on_overflow=1:restart_with_keyframe=1"
            if autoReconnect {
                // Retry each interrupted output in its own FIFO worker. Bound retries so a
                // permanently unavailable destination is still reported by the tee muxer.
                fifoOptions += ":attempt_recovery=1:recover_any_error=1:max_recovery_attempts=3:recovery_wait_time=1"
            }
            args.append(contentsOf: ["-flags", "+global_header", "-use_fifo", "1", "-fifo_options", fifoOptions])
            let teeTargets = destinationURLs
                .map { "[f=flv:onfail=ignore:rw_timeout=10000000:flvflags=no_duration_filesize]\(escapeTeeTarget($0))" }
                .joined(separator: "|")
            args.append(contentsOf: [
                "-f", "tee",
                teeTargets
            ])
        }

        return args
    }

    public static func redactSecrets(in text: String, secrets: [String]) -> String {
        var sanitized = text
        for secret in secrets where !secret.isEmpty {
            sanitized = sanitized.replacingOccurrences(of: secret, with: "••••••••")
        }
        return sanitized
    }

    /// Relocatable OpenSSL builds may point at the build machine's CA directory.
    /// Honor an explicit CA file or directory, otherwise supply the Mac's CA bundle.
    static func encoderEnvironment(_ inherited: [String: String], caBundle: String = "/etc/ssl/cert.pem") -> [String: String] {
        var environment = inherited
        // FFmpeg reports include the complete command line, including destination keys.
        environment.removeValue(forKey: "FFREPORT")
        if environment["SSL_CERT_FILE"] == nil, environment["SSL_CERT_DIR"] == nil,
           FileManager.default.isReadableFile(atPath: caBundle) {
            environment["SSL_CERT_FILE"] = caBundle
        }
        return environment
    }

    public func start(
        destinations: [StreamDestinationConfig],
        preset: VideoQualityPreset,
        encoder: VideoEncoderPreference,
        customFFmpegPath: String = "",
        autoReconnect: Bool = true
    ) throws {
        let activeDestinations = destinations.filter { $0.isReadyToStream }
        try lifecycle.withLock {
            guard lock.withLock({ process == nil }) else { throw RTMPStreamerError.alreadyStreaming }
            if let issue = StreamDestinationConfig.setupIssue(in: destinations) {
                throw RTMPStreamerError.invalidConfiguration(issue)
            }
            try launch(activeDestinations: activeDestinations, preset: preset, encoder: encoder,
                       customFFmpegPath: customFFmpegPath, autoReconnect: autoReconnect)
        }
        let fps = preset.publishingFPS(includesX: activeDestinations.contains { $0.platform == .x })
        onLogLine?("Starting \(encoder.title) stream (\(preset.width)x\(preset.height) @ \(fps)fps) to \(activeDestinations.map(\.platform.displayName).joined(separator: ", "))…")
    }

    private func launch(activeDestinations: [StreamDestinationConfig], preset: VideoQualityPreset,
                        encoder: VideoEncoderPreference, customFFmpegPath: String, autoReconnect: Bool) throws {
        guard let ffmpegPath = Self.detectFFmpegPath(customPath: customFFmpegPath) else {
            throw RTMPStreamerError.ffmpegNotFound
        }

        let urls = activeDestinations.compactMap { $0.fullRTMPURL }
        guard !urls.isEmpty else {
            throw RTMPStreamerError.noValidDestinations
        }

        let keys = activeDestinations.map { $0.streamKey.trimmingCharacters(in: .whitespacesAndNewlines) }
        let urlSecrets = activeDestinations.flatMap(\.urlSecretsToRedact)
        let rawSecrets = keys + urlSecrets
        // The tee muxer can print either the escaped target or the original URL.
        let secrets = Set(rawSecrets + rawSecrets.map(Self.escapeTeeTarget)).sorted { $0.count > $1.count }

        let sessionDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("streamshadows-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: sessionDir, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])

        let videoPipeURL = sessionDir.appendingPathComponent("video.fifo")
        let audioPipeURL = sessionDir.appendingPathComponent("audio.fifo")

        guard mkfifo(videoPipeURL.path, 0o600) == 0 else {
            try? FileManager.default.removeItem(at: sessionDir)
            throw RTMPStreamerError.pipeCreationFailed("video FIFO errno=\(errno)")
        }
        guard mkfifo(audioPipeURL.path, 0o600) == 0 else {
            try? FileManager.default.removeItem(at: sessionDir)
            throw RTMPStreamerError.pipeCreationFailed("audio FIFO errno=\(errno)")
        }

        let includesX = activeDestinations.contains { $0.platform == .x }
        let args = Self.buildFFmpegArguments(
            videoPipePath: videoPipeURL.path,
            audioPipePath: audioPipeURL.path,
            preset: preset,
            encoder: encoder,
            destinationURLs: urls,
            includesX: includesX,
            autoReconnect: autoReconnect
        )

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: ffmpegPath)
        proc.arguments = args
        proc.environment = Self.encoderEnvironment(ProcessInfo.processInfo.environment)

        let stderrPipe = Pipe()
        proc.standardError = stderrPipe
        proc.standardOutput = FileHandle.nullDevice

        lock.lock()
        self.process = proc
        self.tempDirURL = sessionDir
        self.isStopping = false
        self.secretsToRedact = secrets
        self.lastErrorLine = nil
        self.videoCadence = PublisherFrameCadence(sourceFPS: preset.fps, publishingFPS: preset.publishingFPS(includesX: includesX))
        self.latestFrame = 0
        self.lastProgress = .now()
        self.platforms = activeDestinations.map(\.platform)
        self.pendingVideoFrames = 0
        self.pendingAudioFrames = 0
        self.droppedFrames = 0
        self.activeVideoSize = (preset.width, preset.height)
        lock.unlock()

        let diagnostics = EncoderDiagnostics(handle: stderrPipe.fileHandleForReading) { [weak self, weak proc] line in
            if let proc { self?.handleStderrLine(line, from: proc) }
        }

        let completion = finalization
        completion.enter()
        proc.terminationHandler = { [weak self] terminatedProc in
            defer { completion.leave() }
            diagnostics.finish()
            guard let self else { return }
            let code = terminatedProc.terminationStatus
            let (wasStopping, detail): (Bool, String?) = self.lock.withLock {
                let stopping = self.isStopping
                self.isStopping = true
                return (stopping, self.lastErrorLine)
            }

            self.cleanupPipesAndTempDir()
            let message: String?
            if !wasStopping {
                if let detail, !detail.isEmpty {
                    message = "Stream failed: \(detail)"
                } else {
                    message = "Stream encoder exited unexpectedly (code \(code)). Check your stream key, ingest URL, and internet connection."
                }
            } else {
                message = nil
            }
            self.onTerminated?(code, message)
        }

        do {
            try proc.run()
        } catch {
            try? stderrPipe.fileHandleForWriting.close()
            diagnostics.finish()
            completion.leave()
            cleanupPipesAndTempDir()
            throw RTMPStreamerError.processFailedToStart(error.localizedDescription)
        }
        // Close parent's write copy so EOF arrives immediately when FFmpeg exits.
        try? stderrPipe.fileHandleForWriting.close()

        monitorProgress(of: proc)

        // Open both FIFOs non-blocking with a bounded retry loop so an early ffmpeg crash never deadlocks the queues
        let vPath = videoPipeURL.path
        let aPath = audioPipeURL.path
        videoWriteQueue.async { [weak self] in
            self?.openFIFOWithRetry(path: vPath, process: proc, isVideo: true)
        }
        audioWriteQueue.async { [weak self] in
            self?.openFIFOWithRetry(path: aPath, process: proc, isVideo: false)
        }
    }

    private func monitorProgress(of proc: Process) {
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        timer.schedule(deadline: .now() + 2, repeating: 2)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            let stalled = self.lock.withLock {
                guard self.process === proc, !self.isStopping, proc.isRunning,
                      DispatchTime.now().uptimeNanoseconds - self.lastProgress.uptimeNanoseconds > 15_000_000_000
                else { return false }
                self.lastErrorLine = "No encoder progress for 15 seconds. Check the ingest address and network connection."
                return true
            }
            if stalled { kill(proc.processIdentifier, SIGKILL) }
        }
        lock.withLock {
            if process === proc { watchdog = timer } else { timer.cancel() }
            timer.resume()
        }
    }

    private func openFIFOWithRetry(path: String, process: Process, isVideo: Bool) {
        let deadline = Date().addingTimeInterval(5.0)
        while Date() < deadline {
            lock.lock()
            let stopping = isStopping || self.process !== process
            lock.unlock()
            if stopping || !process.isRunning {
                return
            }

            let fd = Darwin.open(path, O_WRONLY | O_NONBLOCK)
            if fd >= 0 {
                // Switch to blocking writes once reader has opened the FIFO
                let flags = fcntl(fd, F_GETFL, 0)
                if flags >= 0 {
                    _ = fcntl(fd, F_SETFL, flags & ~O_NONBLOCK)
                }

                lock.lock()
                if isStopping || self.process !== process {
                    lock.unlock()
                    Darwin.close(fd)
                } else {
                    if isVideo {
                        self.videoFD = fd
                    } else {
                        self.audioFD = fd
                    }
                    lock.unlock()
                }
                return
            }

            // ENXIO means ffmpeg hasn't opened the read end yet; retry shortly
            if errno == ENXIO || errno == EINTR {
                usleep(10_000) // 10ms
                continue
            } else {
                break
            }
        }
        lock.withLock {
            guard self.process === process, !isStopping, process.isRunning else { return }
            lastErrorLine = "FFmpeg could not open the \(isVideo ? "video" : "audio") input. Check the FFmpeg path in Output."
            kill(process.processIdentifier, SIGKILL)
        }
    }

    /// Writes a pooled BGRA video frame with backpressure dropping and synchronized dual-FIFO gating.
    public func writeVideoFrame(_ buffer: PooledFrameBuffer) {
        lock.lock()
        guard !isStopping, videoFD >= 0, audioFD >= 0,
              videoCadence?.admitsFrame(at: DispatchTime.now().uptimeNanoseconds) != false else {
            lock.unlock()
            buffer.recycle()
            return
        }
        guard pendingVideoFrames < Self.maxPendingVideoFrames else {
            droppedFrames += 1
            lock.unlock()
            buffer.recycle()
            return
        }
        let owner = process
        pendingVideoFrames += 1
        lock.unlock()

        videoWriteQueue.async { [weak self] in
            defer {
                if let self {
                    self.lock.lock()
                    if self.process === owner { self.pendingVideoFrames -= 1 }
                    self.lock.unlock()
                }
                buffer.recycle()
            }
            guard let self else { return }
            self.lock.lock()
            let fd = self.videoFD
            let ready = (self.videoFD >= 0 && self.audioFD >= 0)
            let stopping = self.isStopping || self.process !== owner
            let size = self.activeVideoSize
            self.lock.unlock()
            guard ready, fd >= 0, !stopping else { return }
            if self.nv12Converter?.width != size.width || self.nv12Converter?.height != size.height {
                self.nv12Converter = NV12Converter(width: size.width, height: size.height)
            }
            if let converter = self.nv12Converter,
               let nv12Base = converter.convertBGRA(buffer.pointer, byteCount: buffer.byteCount) {
                Self.writeAll(fd: fd, base: nv12Base, count: converter.nv12ByteCount)
            }
        }
    }

    /// Writes mixed s16le stereo PCM audio with bounded queue backpressure and dual-FIFO gating.
    public func writeAudioFrame(_ data: Data) {
        lock.lock()
        let stopping = isStopping
        let bothPipesReady = (videoFD >= 0 && audioFD >= 0)
        if stopping || !bothPipesReady || pendingAudioFrames >= Self.maxPendingAudioFrames {
            lock.unlock()
            return
        }
        let owner = process
        pendingAudioFrames += 1
        lock.unlock()

        audioWriteQueue.async { [weak self] in
            defer {
                if let self {
                    self.lock.lock()
                    if self.process === owner { self.pendingAudioFrames -= 1 }
                    self.lock.unlock()
                }
            }
            guard let self else { return }
            self.lock.lock()
            let fd = self.audioFD
            let ready = (self.videoFD >= 0 && self.audioFD >= 0)
            let stopping = self.isStopping || self.process !== owner
            self.lock.unlock()
            guard ready, fd >= 0, !stopping else { return }
            data.withUnsafeBytes { rawBuffer in
                guard let base = rawBuffer.baseAddress else { return }
                Self.writeAll(fd: fd, base: base, count: rawBuffer.count)
            }
        }
    }

    public func stop() {
        _ = requestStop()
    }

    private func requestStop() -> Process? {
        let (proc, vfd, afd, shouldStop) = lifecycle.withLock {
            lock.withLock {
                let resources = (process, videoFD, audioFD, !isStopping)
                isStopping = true
                videoFD = -1
                audioFD = -1
                return resources
            }
        }
        guard shouldStop else { return proc }

        if vfd >= 0 {
            videoWriteQueue.async { [weak self] in
                Darwin.close(vfd)
                self?.nv12Converter = nil
            }
        } else {
            videoWriteQueue.async { [weak self] in self?.nv12Converter = nil }
        }
        if afd >= 0 { audioWriteQueue.async { Darwin.close(afd) } }

        if let proc, proc.isRunning {
            // Closing both inputs gives the muxer a chance to send its final packets
            // and RTMP unpublish before interrupting a blocked network write.
            if vfd < 0 || afd < 0 { proc.terminate() }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2) {
                if proc.isRunning { proc.terminate() }
            }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 3) {
                if proc.isRunning {
                    kill(proc.processIdentifier, SIGKILL)
                }
            }
        }
        return proc
    }

    /// Keep the app alive until the child exits and recording finalization has finished.
    public func stopAndWait(timeout: TimeInterval = 3) {
        let proc = requestStop()
        if finalization.wait(timeout: .now() + timeout) == .timedOut, let proc, proc.isRunning {
            kill(proc.processIdentifier, SIGKILL)
            _ = finalization.wait(timeout: .now() + 1)
        }
    }

    private func cleanupPipesAndTempDir() {
        lock.lock()
        let vfd = videoFD
        let afd = audioFD
        videoFD = -1
        audioFD = -1
        let dir = tempDirURL
        tempDirURL = nil
        process = nil
        watchdog?.cancel()
        watchdog = nil
        lock.unlock()

        if vfd >= 0 {
            videoWriteQueue.async { [weak self] in
                Darwin.close(vfd)
                self?.nv12Converter = nil
            }
        } else {
            videoWriteQueue.async { [weak self] in self?.nv12Converter = nil }
        }
        if afd >= 0 { audioWriteQueue.async { Darwin.close(afd) } }
        if let dir {
            try? FileManager.default.removeItem(at: dir)
        }
    }

    private static func writeAll(fd: Int32, base: UnsafeRawPointer, count: Int) {
        var totalWritten = 0
        while totalWritten < count {
            let written = Darwin.write(fd, base.advanced(by: totalWritten), count - totalWritten)
            if written < 0 {
                if errno == EINTR { continue }
                break
            }
            if written == 0 {
                break
            }
            totalWritten += written
        }
    }

    private func handleStderrLine(_ raw: String, from owner: Process) {
        let state = lock.withLock { process === owner ? (secretsToRedact, droppedFrames) : nil }
        guard let (secrets, dropped) = state else { return }
        let line = Self.redactSecrets(in: raw, secrets: secrets)
        if line.contains("frame="), line.contains("fps="), var telemetry = Self.parseProgressLine(line) {
            lock.withLock {
                if telemetry.framesSent > latestFrame {
                    latestFrame = telemetry.framesSent
                    lastProgress = .now()
                }
            }
            telemetry.droppedFrames = dropped
            onTelemetry?(telemetry)
            return
        }
        if let index = Self.failedOutputIndex(line),
           let platform = lock.withLock({ platforms.indices.contains(index) ? platforms[index] : nil }) {
            onDestinationFailure?(platform)
        }
        lock.withLock { EncoderDiagnostics.retainCause(line, in: &lastErrorLine) }
        onLogLine?(line)
    }

    static func failedOutputIndex(_ line: String) -> Int? {
        guard let start = line.range(of: "Slave muxer #"), line[start.upperBound...].contains("failed") else { return nil }
        return Int(line[start.upperBound...].prefix(while: { $0.isNumber }))
    }

    public static func isMeaningfulErrorLine(_ line: String) -> Bool {
        EncoderDiagnostics.priority(of: line) != nil
    }

    private static let progressRegex: NSRegularExpression? = try? NSRegularExpression(pattern: #"(\w+)=\s*([^\s]+)"#)

    public static func parseProgressLine(_ line: String) -> StreamTelemetry? {
        var telemetry = StreamTelemetry()
        guard let regex = progressRegex else { return nil }
        let nsRange = NSRange(line.startIndex..<line.endIndex, in: line)
        let matches = regex.matches(in: line, range: nsRange)

        var matched = false
        for match in matches {
            guard match.numberOfRanges == 3,
                  let keyRange = Range(match.range(at: 1), in: line),
                  let valRange = Range(match.range(at: 2), in: line) else { continue }
            let key = String(line[keyRange])
            let val = String(line[valRange])
            switch key {
            case "frame":
                telemetry.framesSent = Int(val) ?? 0
                matched = true
            case "fps":
                telemetry.fps = val
                matched = true
            case "bitrate":
                telemetry.bitrate = val
                matched = true
            case "speed":
                telemetry.speed = val
                matched = true
            default:
                break
            }
        }
        return matched ? telemetry : nil
    }
}

/// Select one capture per output time slot before writing a lower-rate live feed.
struct PublisherFrameCadence {
    private let interval: UInt64
    private var origin: UInt64?
    private var lastSlot: UInt64 = 0

    init?(sourceFPS: Int, publishingFPS: Int) {
        guard sourceFPS > publishingFPS else { return nil }
        interval = 1_000_000_000 / UInt64(publishingFPS)
    }

    mutating func admitsFrame(at now: UInt64) -> Bool {
        guard let origin else {
            self.origin = now
            return true
        }
        // Allow a quarter-frame of scheduling jitter. After a capture gap, resume at the
        // current slot without submitting a burst of stale frames.
        let slot = (now - origin + interval / 4) / interval
        guard slot > lastSlot else { return false }
        lastSlot = slot
        return true
    }
}

/// FFmpeg runs independently of its stderr callbacks. Drain ready bytes on a single queue
/// before finalizing so even a fast exit or an unterminated final line reports its cause.
final class EncoderDiagnostics: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.shadowfetch.streamshadows.encoder.diagnostics", qos: .utility)
    private let source: DispatchSourceRead
    private let handle: FileHandle
    private let onLine: @Sendable (String) -> Void
    private var bytes = Data()
    private var oversized = false
    private var finished = false

    init(handle: FileHandle, onLine: @escaping @Sendable (String) -> Void) {
        self.handle = handle
        self.onLine = onLine
        let fd = handle.fileDescriptor
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setCancelHandler { try? handle.close() }
        source.setEventHandler { [weak self] in self?.drain() }
        source.resume()
    }

    func finish() {
        queue.sync {
            drain()
            finishReading()
        }
    }

    private func drain() {
        guard !finished else { return }
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = Darwin.read(handle.fileDescriptor, &buffer, buffer.count)
            if count < 0 && errno == EINTR { continue }
            if count <= 0 {
                if count == 0 || errno != EAGAIN { finishReading() }
                return
            }
            for byte in buffer.prefix(count) {
                if byte == 10 || byte == 13 {
                    emitLine()
                } else if bytes.count < 65_536 {
                    bytes.append(byte)
                } else {
                    // Discard an oversized line whole so partial stream keys cannot leak.
                    oversized = true
                }
            }
        }
    }

    private func finishReading() {
        guard !finished else { return }
        finished = true
        emitLine()
        source.cancel()
    }

    private func emitLine() {
        if !oversized && !bytes.isEmpty {
            let line = String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            if !line.isEmpty { onLine(line) }
        }
        bytes.removeAll(keepingCapacity: true)
        oversized = false
    }

    static func retainCause(_ line: String, in previous: inout String?) {
        guard let rank = priority(of: line), rank >= (previous.flatMap(priority(of:)) ?? -1) else { return }
        previous = line
    }

    static func priority(of line: String) -> Int? {
        let lower = line.lowercased()
        if ["cannot create compression session", "no space left", "read-only file system", "unknown encoder",
            "certificate", "handshake", "unauthorized", "forbidden", "authentication", "permission denied",
            "server error:", "connection refused", "failed to resolve", "timed out"].contains(where: lower.contains) {
            return 2
        }
        if ["error opening output", "input/output error", "conversion failed", "all tee outputs failed",
            "nothing was written", "task finished with error code", "terminating thread with return code"]
            .contains(where: lower.contains) { return 0 }
        if ["error", "failed", "cannot", "refused", "invalid", "broken pipe", "could not", "no such",
            "no space", "rejected", "unrecognized"].contains(where: lower.contains) { return 1 }
        return nil
    }
}
