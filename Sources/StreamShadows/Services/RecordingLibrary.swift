import Foundation

struct RecordingItem: Identifiable, Sendable, Hashable {
    let url: URL
    let size: Int64
    let date: Date
    let partial: Bool
    var id: URL { url }
    var title: String { partial ? "Interrupted \(url.pathExtension.uppercased())" : url.lastPathComponent }
    var isReplay: Bool {
        !partial && url.lastPathComponent.hasPrefix("Replay_StreamShadows_") && url.pathExtension.lowercased() == "mp4"
    }
    var fingerprint: String { "\(url.lastPathComponent):\(size):\(date.timeIntervalSince1970)" }
}

struct LibraryFilter: Equatable, Sendable {
    enum Kind: String, CaseIterable, Identifiable {
        case all = "All", takes = "Recordings", replays = "Replays", interrupted = "Interrupted"
        var id: Self { self }
    }

    enum Order: String, CaseIterable, Identifiable {
        case newest = "Newest First", oldest = "Oldest First", name = "Name", largest = "Largest First"
        var id: Self { self }
    }

    var query = ""
    var kind: Kind = .all
    var order: Order = .newest

    func matches(_ items: [RecordingItem]) -> [RecordingItem] {
        LibraryIndex(items, order: order).matches(self)
    }
}

/// Build once per scan or sort change. Keystrokes only narrow the sorted rows.
struct LibraryIndex: Sendable {
    private struct Row: Sendable {
        let item: RecordingItem
        let name: String
        let search: String

        init(_ item: RecordingItem) {
            self.item = item
            name = item.url.lastPathComponent
            search = item.partial ? item.title + " " + name : name
        }
    }

    private let rows: [Row]
    var count: Int { rows.count }

    init(_ items: [RecordingItem], order: LibraryFilter.Order) {
        rows = items.map(Row.init).sorted { left, right in
            let lhs = left.item, rhs = right.item
            if lhs.partial != rhs.partial { return lhs.partial }
            switch order {
            case .oldest where lhs.date != rhs.date: return lhs.date < rhs.date
            case .newest where lhs.date != rhs.date: return lhs.date > rhs.date
            case .largest where lhs.size != rhs.size: return lhs.size > rhs.size
            default: return left.name.localizedStandardCompare(right.name) == .orderedAscending
            }
        }
    }

    func matches(_ filter: LibraryFilter) -> [RecordingItem] {
        let terms = filter.query.split(whereSeparator: \.isWhitespace).map(String.init)
        return rows.compactMap { row in
            let item = row.item
            switch filter.kind {
            case .takes where item.partial || item.isReplay: return nil
            case .replays where !item.isReplay: return nil
            case .interrupted where !item.partial: return nil
            default: break
            }
            return terms.allSatisfy { row.search.localizedStandardContains($0) } ? item : nil
        }
    }
}

/// Resolve counts, byte totals and the Quick Look order off the main thread.
/// Recovery fragments can only be revealed or repaired, never previewed.
struct LibraryResults: Sendable {
    let visible: [RecordingItem]
    let previewURLs: [URL]
    let totalBytes: Int64
    let countLabel: String

    init(items: [RecordingItem] = [], filter: LibraryFilter = .init()) {
        self.init(index: LibraryIndex(items, order: filter.order), filter: filter)
    }

    init(index: LibraryIndex, filter: LibraryFilter) {
        visible = index.matches(filter)
        previewURLs = visible.compactMap { $0.partial ? nil : $0.url }
        totalBytes = visible.reduce(0) { sum, item in
            let (value, overflow) = sum.addingReportingOverflow(item.size)
            return overflow ? .max : value
        }
        let total = index.count == 1 ? "1 file" : "\(index.count) files"
        countLabel = visible.count == index.count ? total : "\(visible.count) of \(total)"
    }

    func item(_ url: URL?) -> RecordingItem? {
        guard let url else { return nil }
        return visible.first { $0.id == url }
    }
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

    typealias TrashMover = @Sendable (URL) throws -> URL?

    static func systemTrash(_ url: URL) throws -> URL? {
        var trashed: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &trashed)
        return trashed as URL?
    }

    /// Move a recording to the Trash, never delete it. Refuses a file that changed
    /// since the Library listed it. Returns the file's location in the Trash.
    @discardableResult
    static func moveToTrash(_ item: RecordingItem, using move: TrashMover = systemTrash) throws -> URL? {
        try checkUnchanged(item)
        return try move(item.url)
    }

    static func recover(_ item: RecordingItem, ffmpeg: String, cancel: CommandCancellation? = nil) throws -> URL {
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
                                               "-map", "0:v:0", "-map", "0:a?", "-c", "copy", staging.path], cancel: cancel)
        try MediaCommand.run(ffmpeg, options + ["-i", staging.path, "-map", "0:v:0", "-frames:v", "1", "-f", "null", "-"],
                             cancel: cancel)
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
    static func run(_ binary: String, _ args: [String], timeout: TimeInterval = 600,
                    cancel: CommandCancellation? = nil) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: binary)
        process.environment = RTMPStreamer.encoderEnvironment(ProcessInfo.processInfo.environment)
        process.arguments = args
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        defer { cancel?.register(nil) }
        guard cancel?.register(process) != false else { throw CancellationError() }
        try process.run()
        if cancel?.isCancelled == true { cancel?.forceStop() }
        if done.wait(timeout: .now() + timeout) == .timedOut {
            if process.isRunning { process.terminate() }
            if done.wait(timeout: .now() + 2) == .timedOut, process.isRunning { kill(process.processIdentifier, SIGKILL) }
            throw CocoaError(.executableRuntimeMismatch)
        }
        if cancel?.isCancelled == true { throw CancellationError() }
        guard process.terminationStatus == 0 else { throw CocoaError(.fileReadCorruptFile) }
    }
}

/// Stops a running `MediaCommand` from another thread, for example when the app quits
/// during a recovery. The command's own cleanup still runs; source files are never touched.
final class CommandCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var cancelled = false

    var isCancelled: Bool { lock.withLock { cancelled } }

    /// Returns false when already cancelled, so the caller does not start the process.
    @discardableResult
    func register(_ process: Process?) -> Bool {
        lock.withLock {
            self.process = process
            return !cancelled
        }
    }

    private func requestCancellation() -> Process? {
        lock.withLock {
            cancelled = true
            return process
        }
    }

    /// Only used when the quit deadline has elapsed or launch raced cancellation.
    func forceStop() {
        guard let running = requestCancellation(), running.isRunning else { return }
        kill(running.processIdentifier, SIGKILL)
    }

    func cancel() {
        guard let running = requestCancellation(), running.isRunning else { return }
        running.terminate()
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2) {
            if running.isRunning { kill(running.processIdentifier, SIGKILL) }
        }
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
