import Foundation
@testable import StreamShadows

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

extension FLVPacket {
    /// Minimal synthetic tag for testing replay timelines without any user media.
    static func fixture(timestamp: UInt32, keyframe: Bool = true) -> Self {
        var bytes = Data(count: 18)
        bytes[0] = keyframe ? 9 : 8
        bytes[3] = 3
        bytes[4] = UInt8(truncatingIfNeeded: timestamp >> 16)
        bytes[5] = UInt8(truncatingIfNeeded: timestamp >> 8)
        bytes[6] = UInt8(truncatingIfNeeded: timestamp)
        bytes[7] = UInt8(truncatingIfNeeded: timestamp >> 24)
        bytes[11] = keyframe ? 0x17 : 0xAF
        bytes[12] = 1
        bytes[17] = 14
        return FLVPacket(data: bytes)
    }
}
