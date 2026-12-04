import Darwin
import Foundation

/// Track the destination selected before encoding. A recording can run for hours while
/// Finder, a sync service or another recording changes the destination independently.
struct RecordingDestination {
    private struct Revision: Equatable {
        let device: dev_t
        let inode: ino_t
        let bytes: off_t
        let changeSeconds: Int
        let changeNanoseconds: Int

        init(_ info: stat) {
            device = info.st_dev
            inode = info.st_ino
            bytes = info.st_size
            changeSeconds = info.st_ctimespec.tv_sec
            changeNanoseconds = info.st_ctimespec.tv_nsec
        }
    }

    enum DestinationError: LocalizedError {
        case notAFile, changed

        var errorDescription: String? {
            switch self {
            case .notAFile: return "Choose a regular file as the recording destination."
            case .changed: return "The destination changed while recording."
            }
        }
    }

    private let url: URL
    private let original: Revision?

    init(_ url: URL) throws {
        guard url.isFileURL else { throw DestinationError.notAFile }
        self.url = url
        original = try Self.revision(at: url)
    }

    private static func revision(at url: URL) throws -> Revision? {
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            if errno == ENOENT { return nil }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        guard (info.st_mode & S_IFMT) == S_IFREG else { throw DestinationError.notAFile }
        return Revision(info)
    }

    func publish(_ staged: URL) throws {
        guard try Self.revision(at: url) == original else { throw DestinationError.changed }
        if original == nil {
            if renamex_np(staged.path, url.path, UInt32(RENAME_EXCL)) == 0 { return }
            guard errno == ENOTSUP else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            // exFAT does not implement exclusive rename. Reserve this name before
            // the same-volume rename, without copying a potentially very large take.
            let reserved = open(url.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
            guard reserved >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            defer { close(reserved) }
            if rename(staged.path, url.path) != 0 {
                let failure = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                var reservation = stat()
                if fstat(reserved, &reservation) == 0, (try? Self.revision(at: url)) == Revision(reservation) {
                    unlink(url.path)
                }
                throw failure
            }
        } else {
            // Keep permissions, ACLs and Finder metadata of a replaced document.
            let modification = try staged.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            guard copyfile(url.path, staged.path, nil, copyfile_flags_t(COPYFILE_METADATA | COPYFILE_NOFOLLOW)) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            if let modification {
                try FileManager.default.setAttributes([.modificationDate: modification], ofItemAtPath: staged.path)
            }
            guard try Self.revision(at: url) == original else { throw DestinationError.changed }
            // Unlike replaceItemAt, POSIX rename cannot remove a directory tree.
            guard rename(staged.path, url.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        }
    }
}
