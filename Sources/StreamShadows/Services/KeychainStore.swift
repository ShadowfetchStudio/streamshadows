import Foundation
import Security

protocol StreamKeyStorage: Sendable {
    func loadStreamKey(for platform: StreamingPlatform) -> String
    func saveStreamKey(_ key: String, for platform: StreamingPlatform) -> OSStatus
    func loadStreamKeys(for platforms: [StreamingPlatform]) -> [StreamingPlatform: String]
}

extension StreamKeyStorage {
    func loadStreamKeys(for platforms: [StreamingPlatform]) -> [StreamingPlatform: String] {
        platforms.reduce(into: [:]) { keys, platform in
            let key = loadStreamKey(for: platform)
            if !key.isEmpty { keys[platform] = key }
        }
    }
}

protocol WidgetAddressStorage: Sendable {
    func save(_ key: String, account: String) -> OSStatus
    func load(account: String) -> String
    func delete(account: String) -> OSStatus
}

public final class KeychainStore: StreamKeyStorage, WidgetAddressStorage {
    private let service: String

    /// The release app's bundle identifier, so its Keychain items keep their names.
    /// A renamed QA or test build gets its own items and never reads the owner's keys.
    public static var appService: String {
        Bundle.main.bundleIdentifier.flatMap { $0.isEmpty ? nil : $0 } ?? "com.shadowfetch.streamshadows"
    }

    public init(service: String = KeychainStore.appService) {
        self.service = service
    }

    @discardableResult
    public func saveStreamKey(_ key: String, for platform: StreamingPlatform) -> OSStatus {
        save(key, account: "stream_key_\(platform.rawValue)")
    }

    func save(_ key: String, account: String) -> OSStatus {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)

        if trimmed.isEmpty {
            return delete(account: account)
        }

        let data = Data(trimmed.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]

        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]

        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var newItem = query
            newItem[kSecValueData as String] = data
            newItem[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            return SecItemAdd(newItem as CFDictionary, nil)
        }
        return status
    }

    public func loadStreamKey(for platform: StreamingPlatform) -> String {
        load(account: "stream_key_\(platform.rawValue)")
    }

    func load(account: String) -> String {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]

        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess,
              let data = result as? Data,
              let string = String(data: data, encoding: .utf8) else {
            return ""
        }
        return string
    }

    /// Startup reads one attribute-only query, then fetches secrets only for accounts that exist,
    /// instead of a Keychain round trip for every supported service.
    public func loadStreamKeys(for platforms: [StreamingPlatform]) -> [StreamingPlatform: String] {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound || status == errSecInteractionNotAllowed
            || status == errSecUserCanceled || status == errSecAuthFailed {
            return [:]
        }
        guard status == errSecSuccess, let items = result as? [[String: Any]] else {
            // Fall back to per-account reads if enumeration is unavailable.
            return platforms.reduce(into: [:]) { keys, platform in
                let key = loadStreamKey(for: platform)
                if !key.isEmpty { keys[platform] = key }
            }
        }
        let accounts = Set(items.compactMap { $0[kSecAttrAccount as String] as? String })
        return platforms.reduce(into: [:]) { keys, platform in
            guard accounts.contains("stream_key_\(platform.rawValue)") else { return }
            let key = loadStreamKey(for: platform)
            if !key.isEmpty { keys[platform] = key }
        }
    }

    @discardableResult
    public func deleteStreamKey(for platform: StreamingPlatform) -> OSStatus {
        delete(account: "stream_key_\(platform.rawValue)")
    }

    func delete(account: String) -> OSStatus {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        return SecItemDelete(query as CFDictionary)
    }
}
