import Foundation

/// Let a release or endurance run use the same volume as its scratch data even
/// when XCTest resets TMPDIR. Each test still owns its own UUID-named files.
enum TestStorage {
    static let root: URL = {
        if let path = ProcessInfo.processInfo.environment["STREAMSHADOWS_TEST_DIRECTORY"], !path.isEmpty {
            return URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
        }
        return FileManager.default.temporaryDirectory
    }()
}
