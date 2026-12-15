import Foundation

struct RecordingItem: Identifiable, Sendable, Hashable {
    let url: URL
    let size: Int64
    let date: Date
    let partial: Bool
    var id: URL { url }
    var title: String { partial ? "Interrupted \(url.pathExtension.uppercased())" : url.lastPathComponent }
    var fingerprint: String { "\(url.lastPathComponent):\(size):\(date.timeIntervalSince1970)" }
}

enum RecordingLibrary {
    static func isPartial(_ url: URL) -> Bool {
        let stem = url.deletingPathExtension().lastPathComponent
        let prefix = ".streamshadows-"
        return stem.hasPrefix(prefix) && UUID(uuidString: String(stem.dropFirst(prefix.count))) != nil
            && RecordingFormat(rawValue: url.pathExtension.lowercased()) != nil
    }

    static func scan(_ folder: URL, excluding: URL? = nil) throws -> [RecordingItem] {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        let entries: [URL]
        do {
            entries = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys))
        } catch CocoaError.fileReadNoSuchFile { return [] }
        return entries.compactMap { file -> RecordingItem? in
            let partial = isPartial(file)
            guard file.lastPathComponent != excluding?.lastPathComponent,
                  RecordingFormat(rawValue: file.pathExtension.lowercased()) != nil,
                  partial || !file.lastPathComponent.hasPrefix("."),
                  let values = try? file.resourceValues(forKeys: keys),
                  values.isRegularFile == true, values.isSymbolicLink != true,
                  let size = values.fileSize, size > 0 else { return nil }
            return RecordingItem(url: file, size: Int64(size), date: values.contentModificationDate ?? .distantPast,
                                 partial: partial)
        }.sorted { $0.date > $1.date }
    }

    // NSFileManager can cache resource values on the URL returned from a scan.
    // Re-read both the size and the modification time before acting on that row.
    private static func checkUnchanged(_ item: RecordingItem) throws {
        let current = URL(fileURLWithPath: item.url.path)
        guard try LocalRecorder.recordingFileSize(at: current) == item.size,
              try current.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate == item.date
        else { throw RecoveryError.changed }
    }

    static func rename(_ item: RecordingItem, to name: String) throws -> URL {
        let stem = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !item.partial, !item.url.lastPathComponent.hasPrefix("."), !stem.isEmpty, !stem.hasPrefix("."),
              stem.rangeOfCharacter(from: CharacterSet(charactersIn: "/:").union(.controlCharacters)) == nil
        else { throw CocoaError(.fileWriteInvalidFileName) }
        try checkUnchanged(item)
        let target = item.url.deletingLastPathComponent().appendingPathComponent(stem).appendingPathExtension(item.url.pathExtension)
        if target == item.url { return target }
        try FileManager.default.moveItem(at: item.url, to: target)
        return target
    }

    static func recover(_ item: RecordingItem, ffmpeg: String) throws -> URL {
        guard isPartial(item.url), item.partial else { throw RecoveryError.changed }
        try checkUnchanged(item)
        let folder = item.url.deletingLastPathComponent()
        let media = item.url.pathExtension.lowercased()
        let staging = folder.appendingPathComponent(".repair-\(UUID()).\(media)")
        let destination = folder.appendingPathComponent("Recovered-\(UUID().uuidString.prefix(8)).\(media)")
        if let free = LocalRecorder.availableDiskSpaceBytes(for: folder),
           free - LocalRecorder.minimumFreeDiskBytes < item.size { throw RecoveryError.space }
        let options = ["-nostdin", "-v", "error", "-n", "-abort_on", "empty_output", "-protocol_whitelist", "file",
                       "-f", media == "mkv" ? "matroska" : "mov"]
        defer { try? FileManager.default.removeItem(at: staging) }
        // Restrict demuxing to our containers, never follow network references, and keep all AAC tracks.
        try MediaCommand.run(ffmpeg, options + ["-fflags", "+discardcorrupt", "-i", item.url.path,
                                               "-map", "0:v:0", "-map", "0:a?", "-c", "copy", staging.path])
        try MediaCommand.run(ffmpeg, options + ["-i", staging.path, "-map", "0:v:0", "-frames:v", "1", "-f", "null", "-"])
        try checkUnchanged(item)
        try FileManager.default.moveItem(at: staging, to: destination)
        return destination
    }

    enum RecoveryError: LocalizedError {
        case changed, space
        var errorDescription: String? {
            switch self {
            case .changed: "The file changed. Refresh the library and try again."
            case .space: "Free space for a copy before attempting recovery."
            }
        }
    }
}

/// Runs off the main actor. No stdin, inherited FFREPORT or unbounded log buffers.
enum MediaCommand {
    static func run(_ binary: String, _ args: [String], timeout: TimeInterval = 600) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: binary)
        process.environment = RTMPStreamer.encoderEnvironment(ProcessInfo.processInfo.environment)
        process.arguments = args
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        try process.run()
        if done.wait(timeout: .now() + timeout) == .timedOut {
            if process.isRunning { process.terminate() }
            if done.wait(timeout: .now() + 2) == .timedOut, process.isRunning { kill(process.processIdentifier, SIGKILL) }
            throw CocoaError(.executableRuntimeMismatch)
        }
        guard process.terminationStatus == 0 else { throw CocoaError(.fileReadCorruptFile) }
    }
}

struct StorageEstimate: Equatable {
    enum Level { case normal, warning, stop }
    let remainingSeconds: Int
    let level: Level

    init(free: Int64, written: Int64, elapsed: Int, nominalKbps: Int, warningGB: Int) {
        let rate = elapsed >= 5 && written > 0 ? max(1, written / Int64(elapsed)) : Int64(max(1, nominalKbps)) * 125
        let reserve = max(LocalRecorder.minimumFreeDiskBytes, rate * 5)
        remainingSeconds = Int(max(0, free - reserve) / rate)
        level = free <= reserve ? .stop : free <= Int64(warningGB) * 1_000_000_000 ? .warning : .normal
    }
}
