import Foundation
import Security

protocol StreamKeyStorage: Sendable {
    func loadStreamKey(for platform: StreamingPlatform) -> String
    func saveStreamKey(_ key: String, for platform: StreamingPlatform) -> OSStatus
    func loadIngestURL(for platform: StreamingPlatform) -> String
    func saveIngestURL(_ url: String, for platform: StreamingPlatform) -> OSStatus
}

public final class KeychainStore: StreamKeyStorage {
    private let service: String

    public init(service: String = "com.shadowfetch.streamshadows") {
        self.service = service
    }

    public func loadStreamKey(for platform: StreamingPlatform) -> String {
        load(account: "stream_key_\(platform.rawValue)")
    }

    @discardableResult
    public func saveStreamKey(_ key: String, for platform: StreamingPlatform) -> OSStatus {
        save(key.trimmingCharacters(in: .whitespacesAndNewlines), account: "stream_key_\(platform.rawValue)")
    }

    @discardableResult
    public func deleteStreamKey(for platform: StreamingPlatform) -> OSStatus {
        saveStreamKey("", for: platform)
    }

    func loadIngestURL(for platform: StreamingPlatform) -> String {
        load(account: "ingest_url_\(platform.rawValue)")
    }

    func saveIngestURL(_ url: String, for platform: StreamingPlatform) -> OSStatus {
        save(url, account: "ingest_url_\(platform.rawValue)")
    }

    private func query(account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    private func save(_ value: String, account: String) -> OSStatus {
        var query = query(account: account)
        if value.isEmpty { return SecItemDelete(query as CFDictionary) }
        let data = Data(value.utf8)
        let attributes = [kSecValueData as String: data]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        guard status == errSecItemNotFound else { return status }
        query[kSecValueData as String] = data
        query[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        return SecItemAdd(query as CFDictionary, nil)
    }

    private func load(account: String) -> String {
        var query = query(account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }
}
