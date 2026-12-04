import Foundation
import Darwin

public enum LocalRecorderError: LocalizedError, Sendable {
    case alreadyRecording
    case ffmpegNotFound
    case directoryCreationFailed(String)
    case insufficientDiskSpace(String)
    case processFailedToStart(String)

    public var errorDescription: String? {
        switch self {
        case .alreadyRecording:
            return "A recording is already active or finishing."
        case .ffmpegNotFound:
            return "FFmpeg was not found. Install FFmpeg (e.g. `brew install ffmpeg`) or set its path in the Output tab."
        case .directoryCreationFailed(let msg):
            return "Could not create recordings folder: \(msg)"
        case .insufficientDiskSpace(let msg):
            return msg
        case .processFailedToStart(let msg):
            return "Failed to launch FFmpeg recorder: \(msg)"
        }
    }
}

/// Records the composited video and mixed stereo audio directly to local MP4, MKV, or MOV files.
/// Features timestamped capture, pause/resume, disk-space checks, and graceful EOF finalization.
public final class LocalRecorder: @unchecked Sendable {
    public static let maxPendingVideoFrames = 3
    public static let maxPendingAudioFrames = 16
    public static let minimumFreeDiskBytes: Int64 = 150 * 1024 * 1024 // 150 MiB

    private let lock = NSLock()
    private let lifecycle = NSLock()
    private let finalization = DispatchGroup()
    private var process: Process?
    private var inputHandle: FileHandle?
    private var stagingURL: URL?
    public var inProgressURL: URL? { lock.withLock { stagingURL } }

    private var origin: UInt64 = 0
    private var pauseTime: UInt64 = 0
    private var nextAudioSample: UInt64?
    private var isStopping = true
    private var isPaused = false
    private var lastErrorLine: String?
    private var lowSpaceStop = false
    private var diskMonitor: DispatchSourceTimer?
    private let diskSpace: @Sendable (URL) -> Int64?
    private let diskCheckInterval: DispatchTimeInterval

    private var pendingVideoFrames: Int = 0
    private var pendingAudioFrames: Int = 0
    private var droppedFrames = 0
    public var droppedVideoFrames: Int { lock.withLock { droppedFrames } }

    private let writer = DispatchQueue(label: "com.shadowfetch.streamshadows.recorder.input", qos: .userInitiated)

    public var onLogLine: (@Sendable (String) -> Void)?
    public var onFinished: (@Sendable (URL?, Int32, String?) -> Void)?

    public convenience init() {
        self.init(diskCheckInterval: .seconds(5), diskSpace: Self.availableDiskSpaceBytes(for:))
    }

    init(diskCheckInterval: DispatchTimeInterval, diskSpace: @escaping @Sendable (URL) -> Int64?) {
        self.diskCheckInterval = diskCheckInterval
        self.diskSpace = diskSpace
        signal(SIGPIPE, SIG_IGN)
    }

    public static func defaultRecordingsDirectory() -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Movies", isDirectory: true)
            .appendingPathComponent("StreamShadows", isDirectory: true)
    }

    private static let filenameDateLock = NSLock()
    private static let filenameDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss-SSS"
        return formatter
    }()

    public static func makeRecordingURL(in directory: URL, format: RecordingFormat, date: Date = Date()) -> URL {
        let stamp = filenameDateLock.withLock { filenameDateFormatter.string(from: date) }
        return directory.appendingPathComponent("StreamShadows_\(stamp).\(format.fileExtension)")
    }

    static func normalizedOutputURL(_ url: URL, format: RecordingFormat) -> URL {
        let ext = url.pathExtension.lowercased()
        if ext.isEmpty {
            return url.appendingPathExtension(format.fileExtension)
        }
        return url
    }

    public static func availableDiskSpaceBytes(for directory: URL) -> Int64? {
        let values = try? directory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        if let available = values?.volumeAvailableCapacityForImportantUsage, available > 0 {
            return available
        }
        // Some volumes cannot report purgeable capacity. Check actual free space.
        var info = statvfs()
        guard statvfs(directory.path, &info) == 0 else { return values?.volumeAvailableCapacityForImportantUsage }
        return Int64(info.f_bavail) * Int64(info.f_frsize)
    }

    public static func formatByteCount(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useMB, .useGB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: max(0, bytes))
    }

    public static func buildFFmpegArguments(
        preset: VideoQualityPreset,
        encoder: VideoEncoderPreference,
        format: RecordingFormat,
        outputPath: String,
        highQuality: Bool = false
    ) -> [String] {
        let recordBitrateKbps = preset.recordingVideoBitrateKbps(highQuality: highQuality)

        var args: [String] = [
            "-hide_banner",
            "-loglevel", "warning",
            "-n", "-abort_on", "empty_output+empty_output_stream",
        ]
        args += [
            "-f", "matroska", "-nofind_stream_info", "-i", "pipe:0",
            "-map", "0:v:0", "-map", "0:a:0",
            "-af", "aresample=async=1:min_hard_comp=0.01:first_pts=0",
            "-fps_mode", "cfr",
            // Video encoding
            "-c:v", encoder.rawValue,
            "-pix_fmt", encoder == .hardwareVideoToolbox ? "nv12" : "yuv420p",
            "-r", "\(preset.fps)",
            "-g", "\(preset.fps * 2)"
        ]

        if encoder == .hardwareVideoToolbox {
            args.append(contentsOf: [
                "-profile:v", "high",
                "-coder", "cabac",
                "-prio_speed", "true",
                "-b:v", "\(recordBitrateKbps)k",
                "-realtime", "true",
                "-bf", "0"
            ])
        } else {
            args.append(contentsOf: ["-preset", "veryfast", "-tune", "zerolatency", "-crf", highQuality ? "16" : "20"])
        }

        // Audio encoding
        args.append(contentsOf: [
            "-c:a", "aac",
            "-b:a", highQuality ? "320k" : "192k",
            "-ar", "48000",
            "-ac", "2"
        ])

        if format == .mp4 || format == .mov {
            args.append(contentsOf: ["-movflags", "+frag_keyframe+empty_moov+default_base_moof"])
        }

        args.append(outputPath)
        return args
    }

    public func setPaused(_ paused: Bool) {
        lock.withLock {
            guard isPaused != paused, !isStopping else { return }
            let now = DispatchTime.now().uptimeNanoseconds
            if paused {
                pauseTime = now
            } else {
                origin += now - pauseTime
                nextAudioSample = nil
            }
            self.isPaused = paused
        }
    }

    @discardableResult
    public func start(
        outputURL: URL,
        format: RecordingFormat,
        preset: VideoQualityPreset,
        encoder: VideoEncoderPreference,
        customFFmpegPath: String = "",
        highQuality: Bool = false
    ) throws -> URL {
        let resolvedOutputURL = Self.normalizedOutputURL(outputURL, format: format)
        try lifecycle.withLock {
            guard lock.withLock({ process == nil }) else { throw LocalRecorderError.alreadyRecording }
            try launch(outputURL: resolvedOutputURL, format: format, preset: preset, encoder: encoder,
                       customFFmpegPath: customFFmpegPath, highQuality: highQuality)
        }
        onLogLine?("Recording started → \(resolvedOutputURL.path)")
        return resolvedOutputURL
    }

    private func launch(outputURL: URL, format: RecordingFormat, preset: VideoQualityPreset,
                        encoder: VideoEncoderPreference, customFFmpegPath: String, highQuality: Bool) throws {
        guard let ffmpegPath = RTMPStreamer.detectFFmpegPath(customPath: customFFmpegPath) else {
            throw LocalRecorderError.ffmpegNotFound
        }

        let parentDir = outputURL.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)
        } catch {
            throw LocalRecorderError.directoryCreationFailed(error.localizedDescription)
        }

        if let freeBytes = diskSpace(parentDir), freeBytes < Self.minimumFreeDiskBytes {
            throw LocalRecorderError.insufficientDiskSpace(
                "Not enough disk space to record (\(Self.formatByteCount(freeBytes)) available). Free up space or choose another drive."
            )
        }

        let destination = try RecordingDestination(outputURL)

        // Finalize alongside the destination so approving Replace in the save panel
        // cannot truncate the previous take if capture fails or is stopped early.
        let staging = parentDir.appendingPathComponent(".streamshadows-\(UUID()).\(format.fileExtension)")
        let args = Self.buildFFmpegArguments(
            preset: preset,
            encoder: encoder,
            format: format,
            outputPath: staging.path,
            highQuality: highQuality
        )

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: ffmpegPath)
        proc.arguments = args
        proc.environment = RTMPStreamer.encoderEnvironment(ProcessInfo.processInfo.environment)

        let input = Pipe()
        proc.standardInput = input
        let stderrPipe = Pipe()
        proc.standardError = stderrPipe
        proc.standardOutput = FileHandle.nullDevice

        lock.withLock {
            self.process = proc
            self.origin = DispatchTime.now().uptimeNanoseconds
            self.nextAudioSample = nil
            self.stagingURL = staging
            self.isStopping = false
            self.isPaused = false
            self.lastErrorLine = nil
            self.lowSpaceStop = false
            self.pendingVideoFrames = 0
            self.pendingAudioFrames = 0
            self.droppedFrames = 0
        }

        let diagnostics = EncoderDiagnostics(handle: stderrPipe.fileHandleForReading) { [weak self] line in
            guard let self else { return }
            self.lock.withLock { EncoderDiagnostics.retainCause(line, in: &self.lastErrorLine) }
            self.onLogLine?("[REC] \(line)")
        }

        let completion = finalization
        completion.enter()
        proc.terminationHandler = { [weak self] terminatedProc in
            defer { completion.leave() }
            diagnostics.finish()
            guard let self else { return }
            let code = terminatedProc.terminationStatus
            let (detail, lowSpaceStop) = self.lock.withLock {
                self.isStopping = true
                return (self.lastErrorLine, self.lowSpaceStop)
            }
            let manager = FileManager.default
            let size = (try? staging.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            var finalURL: URL?
            var errorMessage: String?
            if code == 0 && size > 0 {
                do {
                    try destination.publish(staging)
                    finalURL = outputURL
                    if lowSpaceStop {
                        errorMessage = "Recording stopped because the drive is low on space. Your take was saved at \(outputURL.path)."
                    }
                } catch {
                    errorMessage = "Could not finalize recording. Recover the take at \(staging.path): \(error.localizedDescription)"
                }
            } else if size > 0 {
                errorMessage = "Recording interrupted. Partial file at \(staging.path). \(detail ?? "")"
            } else {
                try? manager.removeItem(at: staging)
                errorMessage = detail.map { "Recording failed: \($0)" } ?? "Recording stopped before any media was written."
            }
            self.cleanupInput()
            self.onFinished?(finalURL, code, errorMessage)
        }

        do {
            try proc.run()
        } catch {
            try? input.fileHandleForReading.close()
            try? stderrPipe.fileHandleForWriting.close()
            diagnostics.finish()
            completion.leave()
            cleanupInput()
            throw LocalRecorderError.processFailedToStart(error.localizedDescription)
        }
        // Close parent's unused ends of the pipes so EOF propagates reliably.
        try? input.fileHandleForReading.close()
        try? stderrPipe.fileHandleForWriting.close()

        let handle = input.fileHandleForWriting
        lock.withLock {
            guard self.process === proc, !isStopping else { return }
            inputHandle = handle
            // Capacity checks on a network or removable volume can block. Keep them
            // away from the media writer and never let an old check stop a new take.
            let monitor = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
            monitor.schedule(deadline: .now() + diskCheckInterval, repeating: diskCheckInterval, leeway: .milliseconds(100))
            monitor.setEventHandler { [weak self, diskSpace] in
                guard let free = diskSpace(parentDir), free < Self.minimumFreeDiskBytes else { return }
                _ = self?.requestStop(lowSpaceOwner: proc)
            }
            diskMonitor = monitor
            monitor.resume()
            writer.async {
                Self.writeData(TimestampedCapture.header(preset: preset), to: handle.fileDescriptor)
            }
        }
    }

    private enum Packet: Sendable {
        case video(PooledFrameBuffer)
        case audio(Data)
    }

    public func writeVideoFrame(_ buffer: PooledFrameBuffer) { enqueue(.video(buffer)) }
    public func writeAudioFrame(_ data: Data) { enqueue(.audio(data)) }

    private func enqueue(_ packet: Packet) {
        lock.withLock {
            let video: Bool
            let count: Int
            let wallMilliseconds = (DispatchTime.now().uptimeNanoseconds - origin) / 1_000_000
            let milliseconds: UInt64
            switch packet {
            case .video(let buffer):
                guard !isStopping, !isPaused, inputHandle != nil, pendingVideoFrames < Self.maxPendingVideoFrames else {
                    if !isStopping && !isPaused && inputHandle != nil { droppedFrames += 1 }
                    buffer.recycle()
                    return
                }
                pendingVideoFrames += 1
                video = true
                count = buffer.byteCount
                milliseconds = wallMilliseconds
            case .audio(let data):
                guard !isStopping, !isPaused, inputHandle != nil, !data.isEmpty, data.count.isMultiple(of: 4) else { return }
                // The mixer emits contiguous stereo s16 chunks, including silence on source loss.
                // One delayed tick may emit several together. Arrival time anchors the segment;
                // the sample clock preserves their spacing and the time of any queue drops.
                let firstSample = nextAudioSample ?? wallMilliseconds * 48
                milliseconds = firstSample / 48
                nextAudioSample = firstSample + UInt64(data.count / 4)
                guard pendingAudioFrames < Self.maxPendingAudioFrames else { return }
                pendingAudioFrames += 1
                video = false
                count = data.count
            }
            guard let handle = inputHandle, let owner = process else { return }
            writer.async {
                let fd = handle.fileDescriptor
                Self.writeData(TimestampedCapture.packetPrefix(video: video, milliseconds: milliseconds, bytes: count), to: fd)
                switch packet {
                case .video(let buffer):
                    Self.writeAll(fd: fd, base: buffer.pointer, count: count)
                    buffer.recycle()
                case .audio(let data): Self.writeData(data, to: fd)
                }
                self.lock.withLock {
                    guard self.process === owner else { return }
                    if video { self.pendingVideoFrames -= 1 } else { self.pendingAudioFrames -= 1 }
                }
            }
        }
    }

    private static func writeData(_ data: Data, to fd: Int32) {
        data.withUnsafeBytes { bytes in
            if let base = bytes.baseAddress { writeAll(fd: fd, base: base, count: bytes.count) }
        }
    }

    private func closeInputLocked() {
        if let handle = inputHandle {
            writer.async { try? handle.close() }
            inputHandle = nil
        }
    }

    public func stop() {
        _ = requestStop()
    }

    private func requestStop(lowSpaceOwner: Process? = nil) -> Process? {
        let (proc, shouldStop): (Process?, Bool) = lifecycle.withLock {
            lock.withLock {
                if let lowSpaceOwner {
                    guard process === lowSpaceOwner, !isStopping else { return (nil, false) }
                    lowSpaceStop = true
                }
                diskMonitor?.cancel()
                diskMonitor = nil
                let shouldStop = !isStopping
                isStopping = true
                isPaused = false
                closeInputLocked()
                return (process, shouldStop)
            }
        }

        if shouldStop, let proc, proc.isRunning {
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 4.0) {
                if proc.isRunning {
                    proc.terminate()
                }
            }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 6.0) {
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

    private func cleanupInput() {
        lock.withLock {
            diskMonitor?.cancel()
            diskMonitor = nil
            closeInputLocked()
            process = nil
            stagingURL = nil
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
}
