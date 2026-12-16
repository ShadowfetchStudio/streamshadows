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

    /// Isolated in-memory UserDefaults that never asks cfprefsd to create a
    /// plist in ~/Library/Preferences (resolves R1 O7).
    static func makeDefaults() -> UserDefaults { EphemeralUserDefaults() }
}

final class EphemeralUserDefaults: UserDefaults, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: Any] = [:]

    init() { super.init(suiteName: nil)! }

    override func object(forKey defaultName: String) -> Any? {
        lock.withLock { storage[defaultName] }
    }

    override func set(_ value: Any?, forKey defaultName: String) {
        lock.withLock {
            if let value { storage[defaultName] = value }
            else { _ = storage.removeValue(forKey: defaultName) }
        }
    }

    override func removeObject(forKey defaultName: String) {
        lock.withLock { _ = storage.removeValue(forKey: defaultName) }
    }

    override func set(_ value: Bool, forKey defaultName: String) { set(NSNumber(value: value), forKey: defaultName) }
    override func set(_ value: Int, forKey defaultName: String) { set(NSNumber(value: value), forKey: defaultName) }
    override func set(_ value: Float, forKey defaultName: String) { set(NSNumber(value: value), forKey: defaultName) }
    override func set(_ value: Double, forKey defaultName: String) { set(NSNumber(value: value), forKey: defaultName) }
    override func set(_ url: URL?, forKey defaultName: String) { set(url?.absoluteString, forKey: defaultName) }

    override func bool(forKey defaultName: String) -> Bool {
        if let n = object(forKey: defaultName) as? NSNumber { return n.boolValue }
        if let s = object(forKey: defaultName) as? String { return NSString(string: s).boolValue }
        return false
    }

    override func integer(forKey defaultName: String) -> Int {
        if let n = object(forKey: defaultName) as? NSNumber { return n.intValue }
        if let s = object(forKey: defaultName) as? String { return Int(s) ?? 0 }
        return 0
    }

    override func float(forKey defaultName: String) -> Float {
        if let n = object(forKey: defaultName) as? NSNumber { return n.floatValue }
        if let s = object(forKey: defaultName) as? String { return Float(s) ?? 0 }
        return 0
    }

    override func double(forKey defaultName: String) -> Double {
        if let n = object(forKey: defaultName) as? NSNumber { return n.doubleValue }
        if let s = object(forKey: defaultName) as? String { return Double(s) ?? 0 }
        return 0
    }

    override func string(forKey defaultName: String) -> String? {
        if let s = object(forKey: defaultName) as? String { return s }
        if let n = object(forKey: defaultName) as? NSNumber { return n.stringValue }
        return nil
    }

    override func data(forKey defaultName: String) -> Data? { object(forKey: defaultName) as? Data }
    override func array(forKey defaultName: String) -> [Any]? { object(forKey: defaultName) as? [Any] }
    override func stringArray(forKey defaultName: String) -> [String]? { object(forKey: defaultName) as? [String] }
    override func dictionary(forKey defaultName: String) -> [String: Any]? { object(forKey: defaultName) as? [String: Any] }
    override func dictionaryRepresentation() -> [String: Any] { lock.withLock { storage } }
    override func persistentDomain(forName domainName: String) -> [String: Any]? { lock.withLock { storage } }
    override func removePersistentDomain(forName domainName: String) { lock.withLock { storage.removeAll() } }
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
