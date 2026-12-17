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

/// Remembers what the operator approved before a recording countdown begins.
struct RecordingDestination: Sendable {
    let url: URL
    private enum ExchangeError: Error { case unavailable }
    private enum Policy: Sendable {
        case automatic
        case selected(FileVersion?)
    }
    private let policy: Policy

    static func automatic(in directory: URL, format: RecordingFormat, date: Date = Date()) -> Self {
        Self(url: LocalRecorder.makeRecordingURL(in: directory, format: format, date: date), policy: .automatic)
    }

    static func replay(in directory: URL, date: Date = Date()) -> Self {
        let name = LocalRecorder.makeRecordingURL(in: directory, format: .mp4, date: date).lastPathComponent
        return Self(url: directory.appendingPathComponent("Replay_" + name), policy: .automatic)
    }

    static func selected(_ url: URL, format: RecordingFormat) throws -> Self {
        let normalized = LocalRecorder.normalizedOutputURL(url, format: format)
        return try Self(url: normalized, policy: .selected(FileVersion(at: normalized)))
    }

    func finalize(staging: URL, swap: (URL, URL) -> Int32 = { renamex_np($0.path, $1.path, UInt32(RENAME_SWAP)) }) throws -> URL {
        let manager = FileManager.default
        guard let take = try FileVersion(at: staging), take.size > 0 else {
            throw CocoaError(.fileReadCorruptFile)
        }
        switch policy {
        case .selected(let original):
            if let original, let current = try FileVersion(at: url) {
                guard current == original else { throw CocoaError(.fileWriteFileExists) }
                let created = try manager.attributesOfItem(atPath: staging.path)[.creationDate]
                try Self.adoptAttributes(of: url, to: staging)
                let exchanged: Bool
                do {
                    exchanged = try Self.exchange(staging, with: url, expecting: original, swap: swap)
                } catch ExchangeError.unavailable {
                    // The volume cannot verify which file it displaced. Keep the
                    // approved name intact and return the actual new take URL.
                    // That separate take keeps the approved file's permissions and tags, not its age.
                    if let created { try manager.setAttributes([.creationDate: created], ofItemAtPath: staging.path) }
                    return try saveAlongside(staging)
                }
                guard exchanged else {
                    // The approved take was removed after the check. Nothing is left to replace.
                    try manager.moveItem(at: staging, to: url)
                    return url
                }
            } else {
                try manager.moveItem(at: staging, to: url)
            }
            return url
        case .automatic:
            return try saveAlongside(staging)
        }
    }

    private func saveAlongside(_ staging: URL) throws -> URL {
        let manager = FileManager.default
        let name = url.deletingPathExtension().lastPathComponent
        let folder = url.deletingLastPathComponent()
        var candidate = url
        var number = 1
        while true {
            do {
                try manager.moveItem(at: staging, to: candidate)
                return candidate
            } catch let error as CocoaError where error.code == .fileWriteFileExists {
                number += 1
                candidate = folder.appendingPathComponent("\(name)-\(number)").appendingPathExtension(url.pathExtension)
            }
        }
    }

    /// `replaceItemAt` kept the approved file's permissions, creation date, tags and other
    /// extended attributes. The swap moves the staged file's own metadata into place, so
    /// copy the approved file's first. Reading it leaves its identity check unchanged.
    private static func adoptAttributes(of original: URL, to staging: URL) throws {
        guard copyfile(original.path, staging.path, nil, copyfile_flags_t(COPYFILE_ACL | COPYFILE_XATTR)) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        let earlier = try FileManager.default.attributesOfItem(atPath: original.path)
        let kept = [FileAttributeKey.posixPermissions, .creationDate].reduce(into: [FileAttributeKey: Any]()) {
            $0[$1] = earlier[$1]
        }
        try FileManager.default.setAttributes(kept, ofItemAtPath: staging.path)
    }

    /// Swaps the take into place in one step, then confirms the displaced file is the approved one.
    /// Another app can save over the destination by rename after the version check. That file is
    /// swapped back instead of deleted. Returns false if the destination no longer exists.
    private static func exchange(_ staging: URL, with url: URL, expecting original: FileVersion, swap: (URL, URL) -> Int32) throws -> Bool {
        func failure() -> POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        guard swap(staging, url) == 0 else {
            let code = errno
            if code == ENOTSUP || code == EINVAL { throw ExchangeError.unavailable }
            if code == ENOENT, (try? FileVersion(at: url)) == nil,
               (try? FileVersion(at: staging)) != nil { return false }
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
        // Renaming updates the change time, so compare identity and content metadata only.
        let displaced = try? FileVersion(at: staging)
        var reason: Error = CocoaError(.fileWriteFileExists)
        if displaced?.isSameFile(as: original) == true {
            if unlink(staging.path) == 0 { return true }
            reason = failure()
        }
        // Restore both files: the other save at the destination, the take at its staging path.
        guard renamex_np(staging.path, url.path, UInt32(RENAME_SWAP)) == 0 else { throw failure() }
        throw reason
    }

    // A save-panel replacement applies to the file that existed at the start of the take.
    private struct FileVersion: Sendable, Equatable {
        func isSameFile(as other: Self) -> Bool {
            device == other.device && inode == other.inode && size == other.size
                && modifiedSeconds == other.modifiedSeconds && modifiedNanoseconds == other.modifiedNanoseconds
        }

        let device: dev_t
        let inode: ino_t
        let size: off_t
        let modifiedSeconds: Int
        let modifiedNanoseconds: Int
        // Sync tools can restore mtime after an in-place edit of equal length.
        let changedSeconds: Int
        let changedNanoseconds: Int

        init?(at url: URL) throws {
            var info = stat()
            guard lstat(url.path, &info) == 0 else {
                if errno == ENOENT || errno == ENOTDIR { return nil }
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            guard (info.st_mode & S_IFMT) == S_IFREG else {
                throw POSIXError(.EINVAL)
            }
            device = info.st_dev
            inode = info.st_ino
            size = info.st_size
            modifiedSeconds = info.st_mtimespec.tv_sec
            modifiedNanoseconds = info.st_mtimespec.tv_nsec
            changedSeconds = info.st_ctimespec.tv_sec
            changedNanoseconds = info.st_ctimespec.tv_nsec
        }
    }

}

/// Records the composited video and mixed stereo audio directly to local MP4, MKV, or MOV files.
/// Features timestamped capture, pause/resume, disk-space checks, and graceful EOF finalization.
public final class LocalRecorder: @unchecked Sendable {
    public static let maxPendingVideoFrames = 3
    public static let maxPendingAudioFrames = 16
    public static let minimumFreeDiskBytes: Int64 = 150 * 1024 * 1024 // 150 MB

    private let lock = NSLock()
    private let lifecycle = NSLock()
    private let finalization = DispatchGroup()
    private var process: Process?
    private var inputHandle: FileHandle?
    private var stagingURL: URL?
    public var inProgressURL: URL? { lock.withLock { stagingURL } }

    private var origin: UInt64 = 0
    private var activeSegmentStartNs: UInt64 = 0
    private var pauseTime: UInt64 = 0
    private var isStopping = true
    private var isPaused = false
    private var separateAudio = false
    private var lastErrorLine: String?

    private var pendingVideoFrames: Int = 0
    private var pendingAudioFrames: Int = 0
    private var droppedFrames = 0
    // What reached the encoder, so a take stopped before its first picture is not kept as interrupted.
    private var acceptedVideo = false
    private var acceptedAudioBytes = 0

    /// Reported when a take ends before anything worth keeping was written.
    public static let nothingRecordedMessage = "Recording stopped before any media was written."
    /// A stopped take with no picture and less sound than this holds nothing to recover.
    static let discardableAudioBytes = 2 * Int(AudioMixer.sampleRate) * AudioMixer.channels * MemoryLayout<Int16>.size
    public var droppedVideoFrames: Int { lock.withLock { droppedFrames } }

    private let writer = DispatchQueue(label: "com.shadowfetch.streamshadows.recorder.input", qos: .userInitiated)

    public var onLogLine: (@Sendable (String) -> Void)?
    public var onFinished: (@Sendable (URL?, Int32, String?) -> Void)?

    private let uptimeNanoseconds: @Sendable () -> UInt64

    public convenience init() {
        self.init(uptimeNanoseconds: { DispatchTime.now().uptimeNanoseconds })
    }

    init(uptimeNanoseconds: @escaping @Sendable () -> UInt64) {
        self.uptimeNanoseconds = uptimeNanoseconds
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
        // Some volumes cannot report purgeable capacity. Check actual free space.
        var info = statvfs()
        guard statvfs(directory.path, &info) == 0 else { return values?.volumeAvailableCapacityForImportantUsage }
        let physical = Int64(info.f_bavail) * Int64(info.f_frsize)
        let reported = values?.volumeAvailableCapacityForImportantUsage ?? 0
        return reported > 0 ? min(physical, reported) : physical
    }

    /// URL resource values cache metadata across copies of the same URL. Ask the
    /// filesystem for the current length each time a growing take is inspected.
    static func recordingFileSize(at url: URL) throws -> Int64 {
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        guard info.st_mode & S_IFMT == S_IFREG else { throw POSIXError(.EINVAL) }
        return info.st_size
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
        highQuality: Bool = false, separateAudio: Bool = false
    ) -> [String] {
        let recordBitrateKbps = preset.recordingVideoBitrateKbps(highQuality: highQuality)

        // The muxer closes a fragment on the next keyframe. Bound the
        // uncommitted interval without changing the live publisher or MKV.
        let fragmented = format == .mp4 || format == .mov
        var args: [String] = [
            "-hide_banner",
            "-loglevel", "warning",
            "-n", "-abort_on", "empty_output+empty_output_stream",
        ]
        args += [
            "-f", "matroska", "-nofind_stream_info", "-i", "pipe:0",
            "-map", "0:v:0", "-map", separateAudio ? "0:a" : "0:a:0",
            "-af", "aresample=async=1:min_hard_comp=0.05:first_pts=0",
            "-fps_mode", "cfr",
            // Video encoding
            "-c:v", encoder.rawValue,
            "-pix_fmt", encoder == .hardwareVideoToolbox ? "nv12" : "yuv420p",
            "-r", "\(preset.fps)",
            "-g", String(preset.fps * (fragmented ? 1 : 2))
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

        if separateAudio {
            for (index, title) in ["Mix", "Desktop", "Microphone"].enumerated() {
                args += ["-metadata:s:a:\(index)", "title=\(title)", "-metadata:s:a:\(index)", "handler_name=\(title)",
                         "-disposition:a:\(index)", index == 0 ? "default" : "0"]
            }
        }

        if fragmented {
            args.append(contentsOf: ["-movflags", "+frag_keyframe+empty_moov+default_base_moof", "-flush_packets", "1"])
        }

        args.append(outputPath.hasPrefix("-") ? "./\(outputPath)" : outputPath)
        return args
    }

    public func setPaused(_ paused: Bool) {
        lock.withLock {
            guard isPaused != paused, !isStopping else { return }
            let now = uptimeNanoseconds()
            if paused {
                pauseTime = now
            } else {
                origin += now - pauseTime
                activeSegmentStartNs = now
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
        highQuality: Bool = false, separateAudio: Bool = false
    ) throws -> URL {
        try start(destination: RecordingDestination.selected(outputURL, format: format),
                  format: format, preset: preset, encoder: encoder, customFFmpegPath: customFFmpegPath,
                  highQuality: highQuality, separateAudio: separateAudio)
    }

    @discardableResult
    func start(destination: RecordingDestination, format: RecordingFormat, preset: VideoQualityPreset,
               encoder: VideoEncoderPreference, customFFmpegPath: String = "", highQuality: Bool = false, separateAudio: Bool = false) throws -> URL {
        try lifecycle.withLock {
            guard lock.withLock({ process == nil }) else { throw LocalRecorderError.alreadyRecording }
            try launch(destination: destination, format: format, preset: preset, encoder: encoder,
                       customFFmpegPath: customFFmpegPath, highQuality: highQuality, separateAudio: separateAudio)
        }
        onLogLine?("Recording started → \(destination.url.path)")
        return destination.url
    }

    private func launch(destination: RecordingDestination, format: RecordingFormat, preset: VideoQualityPreset,
                        encoder: VideoEncoderPreference, customFFmpegPath: String, highQuality: Bool, separateAudio: Bool) throws {
        guard let ffmpegPath = RTMPStreamer.detectFFmpegPath(customPath: customFFmpegPath) else {
            throw LocalRecorderError.ffmpegNotFound
        }

        let parentDir = destination.url.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)
        } catch {
            throw LocalRecorderError.directoryCreationFailed(error.localizedDescription)
        }

        if let freeBytes = Self.availableDiskSpaceBytes(for: parentDir), freeBytes < Self.minimumFreeDiskBytes {
            throw LocalRecorderError.insufficientDiskSpace(
                "Not enough disk space to record (\(Self.formatByteCount(freeBytes)) available). Free up space or choose another drive."
            )
        }

        // Finalize alongside the destination so approving Replace in the save panel
        // cannot truncate the previous take if capture fails or is stopped early.
        let staging = parentDir.appendingPathComponent(".streamshadows-\(UUID()).\(format.fileExtension)")
        let args = Self.buildFFmpegArguments(
            preset: preset,
            encoder: encoder,
            format: format,
            outputPath: staging.path,
            highQuality: highQuality, separateAudio: separateAudio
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
            self.origin = uptimeNanoseconds()
            self.activeSegmentStartNs = self.origin
            self.stagingURL = staging
            self.isStopping = false
            self.isPaused = false
            self.separateAudio = separateAudio
            self.lastErrorLine = nil
            self.pendingVideoFrames = 0
            self.pendingAudioFrames = 0
            self.droppedFrames = 0
            self.acceptedVideo = false
            self.acceptedAudioBytes = 0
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
            let (detail, discardable) = self.lock.withLock {
                // Stop was requested before the encoder exited, and it never received a picture or two seconds of sound.
                let empty = self.isStopping && !self.acceptedVideo && self.acceptedAudioBytes < Self.discardableAudioBytes
                self.isStopping = true
                return (self.lastErrorLine, empty)
            }
            let (finalURL, error) = Self.finishFile(staging: staging, destination: destination, exitCode: code,
                                                    encoderDetail: detail, discardable: discardable)
            self.cleanupInput()
            self.onFinished?(finalURL, code, error)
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
            writer.async {
                Self.writeData(TimestampedCapture.header(preset: preset, separateAudio: separateAudio), to: handle.fileDescriptor)
            }
        }
    }

    static func finishFile(staging: URL, destination: RecordingDestination, exitCode: Int32,
                           encoderDetail: String?, discardable: Bool = false) -> (URL?, String?) {
        let size: Int64
        do {
            size = try recordingFileSize(at: staging)
        } catch let error as POSIXError where error.code == .ENOENT {
            return (nil, encoderDetail.map { "Recording failed: \($0)" } ?? "No recording file was found at \(staging.path).")
        } catch {
            return (nil, "Could not inspect the recording. Check for the take at \(staging.path): \(error.localizedDescription)")
        }
        guard size > 0 else {
            // Only remove a confirmed empty regular file. unlink cannot remove a directory.
            _ = unlink(staging.path)
            return (nil, encoderDetail.map { "Recording failed: \($0)" } ?? nothingRecordedMessage)
        }
        guard exitCode == 0 else {
            // FFmpeg aborts a take whose video stream stayed empty, after writing only headers and a little audio.
            // Keeping that file would list an unrecoverable take as Interrupted.
            if discardable {
                _ = unlink(staging.path)
                return (nil, nothingRecordedMessage)
            }
            return (nil, "Recording interrupted. Partial file at \(staging.path). \(encoderDetail ?? "")")
        }
        do {
            return (try destination.finalize(staging: staging), nil)
        } catch {
            return (nil, "Could not finalize recording. Recover the take at \(staging.path): \(error.localizedDescription)")
        }
    }

    private enum Packet: Sendable {
        case video(PooledFrameBuffer)
        case audio([Data])
    }

    public func writeVideoFrame(_ buffer: PooledFrameBuffer) { enqueue(.video(buffer)) }
    public func writeAudioFrame(_ data: Data) { enqueue(.audio([data])) }

    func writeAudioFrame(_ data: Data, captureTimeNs: UInt64, stems: [Data] = []) {
        enqueue(.audio([data] + stems), captureTimeNs: captureTimeNs)
    }

    private func enqueue(_ incoming: Packet, captureTimeNs: UInt64? = nil) {
        lock.withLock {
            let now = uptimeNanoseconds()
            let capture = min(captureTimeNs ?? now, now)
            let packet: Packet
            let video: Bool
            let count: Int
            switch incoming {
            case .video(let buffer):
                guard !isStopping, !isPaused, inputHandle != nil, pendingVideoFrames < Self.maxPendingVideoFrames else {
                    if !isStopping && !isPaused && inputHandle != nil { droppedFrames += 1 }
                    buffer.recycle()
                    return
                }
                pendingVideoFrames += 1
                acceptedVideo = true
                packet = incoming
                video = true
                count = buffer.byteCount
            case .audio(let tracks):
                let data = tracks[0]
                guard !isStopping, !isPaused, inputHandle != nil, pendingAudioFrames < Self.maxPendingAudioFrames else { return }
                // A delayed chunk can straddle Start or Resume. Retain only its active stereo samples.
                let audio: Data
                if capture < activeSegmentStartNs {
                    let gap = activeSegmentStartNs - capture
                    let seconds = gap / 1_000_000_000
                    let remainder = gap % 1_000_000_000
                    let rate = UInt64(AudioMixer.sampleRate)
                    let skippedFrames = seconds * rate + (remainder * rate + 999_999_999) / 1_000_000_000
                    let stride = AudioMixer.channels * MemoryLayout<Int16>.size
                    guard skippedFrames < UInt64(data.count / stride) else { return }
                    audio = data.dropFirst(Int(skippedFrames) * stride)
                } else {
                    audio = data
                }
                pendingAudioFrames += 1
                acceptedAudioBytes += audio.count
                var channels = [audio]
                if separateAudio {
                    for index in 1...2 {
                        channels.append(tracks.indices.contains(index) && tracks[index].count == data.count
                                        ? tracks[index].suffix(audio.count) : Data(count: audio.count))
                    }
                }
                packet = .audio(channels)
                video = false
                count = audio.count
            }
            guard let handle = inputHandle, let owner = process else { return }
            let milliseconds = (max(capture, activeSegmentStartNs) - origin) / 1_000_000
            writer.async {
                let fd = handle.fileDescriptor
                Self.writeData(TimestampedCapture.packetPrefix(video: video, milliseconds: milliseconds, bytes: count), to: fd)
                switch packet {
                case .video(let buffer):
                    Self.writeAll(fd: fd, base: buffer.pointer, count: count)
                    buffer.recycle()
                case .audio(let tracks):
                    for (index, bytes) in tracks.enumerated() {
                        if index > 0 {
                            Self.writeData(TimestampedCapture.packetPrefix(video: false, milliseconds: milliseconds,
                                                                          bytes: count, audioIndex: UInt8(index)), to: fd)
                        }
                        Self.writeData(bytes, to: fd)
                    }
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

    private func requestStop() -> Process? {
        let proc = lifecycle.withLock {
            lock.withLock {
                isStopping = true
                isPaused = false
                closeInputLocked()
                return process
            }
        }

        return proc
    }

    func finish() async {
        _ = requestStop()
        await withCheckedContinuation { done in
            finalization.notify(queue: .global(qos: .utility)) { done.resume() }
        }
    }

    /// Ask the muxer to finish and wait at most `timeout` seconds. Returns false
    /// when the file is still being written, for example on a stalled network
    /// volume. The staging file then stays on disk for the Library to recover.
    func finish(timeout: TimeInterval) async -> Bool {
        _ = requestStop()
        return await withCheckedContinuation { done in
            let once = OneShot()
            finalization.notify(queue: .global(qos: .utility)) { if once.claim() { done.resume(returning: true) } }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + max(0, timeout)) {
                if once.claim() { done.resume(returning: false) }
            }
        }
    }

    func forceStop() {
        if let proc = requestStop(), proc.isRunning { kill(proc.processIdentifier, SIGKILL) }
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

/// Lets the first of several callbacks win, so a continuation resumes exactly once.
final class OneShot: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false
    func claim() -> Bool {
        lock.withLock {
            if claimed { return false }
            claimed = true
            return true
        }
    }
}
