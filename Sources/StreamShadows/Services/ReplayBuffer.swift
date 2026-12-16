import Foundation

/// Group encoded packets by keyframe. Snapshots share immutable Data storage
/// with the live buffer. No BGRA surfaces or uncompressed audio accumulate.
final class ReplayBuffer: @unchecked Sendable {
    struct Group: Sendable {
        let header: Data
        let start: UInt32
        var packets: [FLVPacket] = []
        var bytes = 0
    }

    struct Clip: Sendable {
        let groups: [Group]
        var duration: Int {
            guard let first = groups.first, let last = groups.last?.packets.last else { return 0 }
            let elapsed = last.timestamp &- first.start
            // Audio queued just before a keyframe may be delivered after it.
            // Do not interpret a few milliseconds of skew as a 49-day clip.
            return elapsed <= UInt32(Int32.max) ? Int(elapsed / 1000) : 0
        }

        /// Keep complete GOPs. Start on the last keyframe at or before the
        /// requested cut so neither decoder needs missing reference frames.
        func last(seconds: Int) -> Clip {
            guard seconds > 0, seconds < duration, let end = groups.last?.packets.last?.timestamp else { return self }
            let target = UInt32(seconds * 1000)
            guard let index = groups.lastIndex(where: {
                let elapsed = end &- $0.start
                return elapsed >= target && elapsed <= UInt32(Int32.max)
            }) else { return self }
            return Clip(groups: Array(groups[index...]))
        }

        func save(in directory: URL, binary: String, id: UUID = UUID(), cancel: CommandCancellation? = nil) throws -> URL {
            guard cancel?.isCancelled != true else { throw CancellationError() }
            guard let first = groups.first, duration >= 1 else { throw ReplayError.warmingUp }
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let size = groups.reduce(0) { $0 + $1.bytes }
            if let free = LocalRecorder.availableDiskSpaceBytes(for: directory), free < Int64(size) + LocalRecorder.minimumFreeDiskBytes {
                throw RecordingLibrary.RecoveryError.space
            }
            let stage = Self.stagingURL(in: directory, id: id)
            let output = RecordingDestination.replay(in: directory)
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: binary)
            proc.arguments = ["-hide_banner", "-loglevel", "error", "-n", "-abort_on", "empty_output+empty_output_stream",
                              "-f", "flv", "-i", "pipe:0", "-map", "0:v:0", "-map", "0:a:0", "-c", "copy",
                              "-movflags", "+faststart", stage.path]
            proc.environment = RTMPStreamer.encoderEnvironment(ProcessInfo.processInfo.environment)
            let input = Pipe()
            proc.standardInput = input
            proc.standardError = FileHandle.nullDevice
            proc.standardOutput = FileHandle.nullDevice
            defer { cancel?.register(nil) }
            guard cancel?.register(proc) != false else { throw CancellationError() }
            try proc.run()
            try? input.fileHandleForReading.close()
            // During a normal failure the in-memory clip can be saved again. At quit
            // the buffer goes away, so preserve any staged bytes for recovery.
            var muxed = false
            defer {
                if !muxed && cancel?.isCancelled != true { try? FileManager.default.removeItem(at: stage) }
            }
            if cancel?.isCancelled == true {
                cancel?.forceStop()
                proc.waitUntilExit()
                throw CancellationError()
            }
            let timeout = DispatchWorkItem {
                if proc.isRunning { kill(proc.processIdentifier, SIGKILL) }
            }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 180, execute: timeout)
            defer { timeout.cancel() }
            let handle = input.fileHandleForWriting
            do {
                var segment = FLVSegment(start: first.start)
                try handle.write(contentsOf: first.header)
                for group in groups {
                    for tag in group.packets {
                        guard let data = segment.media(tag) else { continue }
                        try handle.write(contentsOf: data)
                    }
                }
                try handle.close()
            } catch {
                try? handle.close()
                if proc.isRunning { proc.terminate() }
                proc.waitUntilExit()
                throw error
            }
            proc.waitUntilExit()
            guard proc.terminationStatus == 0 else { throw ReplayError.saveFailed }
            // A complete file that cannot be moved into place stays recoverable from the library.
            muxed = true
            return try output.finalize(staging: stage)
        }

        static func stagingURL(in directory: URL, id: UUID) -> URL {
            directory.appendingPathComponent(".streamshadows-\(id).mp4")
        }
    }

    enum ReplayError: LocalizedError {
        case warmingUp, saveFailed
        var errorDescription: String? {
            switch self {
            case .warmingUp: "Wait for the first second of replay video."
            case .saveFailed: "Could not save the replay. Check available storage and FFmpeg."
            }
        }
    }

    private let lock = NSLock()
    private var groups: [Group] = []
    private var bytes = 0
    private let limitMs: UInt32
    private let maxBytes: Int

    init(seconds: Int, maxBytes: Int = 200 * 1024 * 1024) {
        limitMs = UInt32(max(1, min(120, seconds)) * 1000)
        self.maxBytes = maxBytes
    }

    func append(_ packet: FLVPacket, preamble: Data) {
        lock.withLock {
            if packet.isKeyframe && !preamble.isEmpty {
                groups.append(Group(header: preamble, start: packet.timestamp))
            }
            guard !groups.isEmpty else { return }
            let index = groups.count - 1
            groups[index].packets.append(packet)
            groups[index].bytes += packet.data.count
            bytes += packet.data.count
            while !groups.isEmpty && (bytes > maxBytes ||
                    (groups.count > 1 && (limitMs...UInt32(Int32.max)).contains(packet.timestamp &- groups[1].start))) {
                bytes -= groups.removeFirst().bytes
            }
        }
    }

    func snapshot() -> Clip { lock.withLock { Clip(groups: groups) } }
}
