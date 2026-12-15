import Foundation
import AppKit

@MainActor
final class DestinationChanges {
    fileprivate var pendingKeyWrites: Set<StreamingPlatform> = []
    fileprivate var pendingServers: Set<StreamingPlatform> = []
    fileprivate var destinationSaveTasks: [StreamingPlatform: Task<Void, Never>] = [:]
}

extension StreamViewModel {
    // MARK: - Destination Management (Debounced Keychain + UserDefaults)

    public func updateDestination(_ updated: StreamDestinationConfig) {
        guard !streamState.isActive,
              let idx = destinations.firstIndex(where: { $0.platform == updated.platform }) else { return }
        let platform = updated.platform
        let previous = destinations[idx]
        guard previous != updated else { return }
        destinations[idx] = updated
        if previous.isEnabled != updated.isEnabled {
            defaults.set(updated.isEnabled, forKey: "dest_enabled_\(platform.rawValue)")
        }
        if previous.ingestURL != updated.ingestURL { credentials.pendingServers.insert(platform) }
        if previous.streamKey != updated.streamKey { credentials.pendingKeyWrites.insert(platform) }

        credentials.destinationSaveTasks[platform]?.cancel()
        credentials.destinationSaveTasks[platform] = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, let self else { return }
            self.savePendingKey(for: platform)
            self.savePendingServer(for: platform)
            self.credentials.destinationSaveTasks.removeValue(forKey: platform)
        }
    }

    /// Show a destination card. Adding never enables streaming on its own.
    public func addDestination(_ platform: StreamingPlatform) {
        guard !streamState.isActive, !visiblePlatforms.contains(platform) else { return }
        visiblePlatforms.append(platform)
        defaults.set(visiblePlatforms.map(\.rawValue), forKey: "visibleDestinations")
    }

    /// Hide a destination, turn it off and delete its stream key from Keychain.
    public func removeDestination(_ platform: StreamingPlatform) {
        guard !streamState.isActive, visiblePlatforms.contains(platform),
              let idx = destinations.firstIndex(where: { $0.platform == platform }) else { return }
        credentials.destinationSaveTasks[platform]?.cancel()
        credentials.destinationSaveTasks.removeValue(forKey: platform)
        // Keep the card available for retry if the Keychain is locked.
        destinations[idx].isEnabled = false
        defaults.set(false, forKey: "dest_enabled_\(platform.rawValue)")
        let status = keychain.saveStreamKey("", for: platform)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            statusBanner = "Could not remove the \(platform.displayName) stream key. Unlock Keychain and try again."
            return
        }
        credentials.pendingKeyWrites.remove(platform)
        destinations[idx].streamKey = ""
        if defaults.string(forKey: "dest_url_\(platform.rawValue)") == Self.protectedServerMarker {
            let status = serverKeychain.saveStreamKey("", for: platform)
            guard status == errSecSuccess || status == errSecItemNotFound else {
                statusBanner = "Could not remove the \(platform.displayName) server from Keychain. Unlock Keychain and try again."
                return
            }
        }
        credentials.pendingServers.remove(platform)
        destinations[idx] = StreamDestinationConfig(platform: platform)
        visiblePlatforms.removeAll { $0 == platform }
        failedDestinations.remove(platform)
        defaults.removeObject(forKey: "dest_url_\(platform.rawValue)")
        defaults.removeObject(forKey: "dest_enabled_\(platform.rawValue)")
        defaults.set(visiblePlatforms.map(\.rawValue), forKey: "visibleDestinations")
        appendLog("Removed \(platform.displayName) from Destinations.")
    }

    public func resetIngestURL(for platform: StreamingPlatform) {
        guard var destination = destinations.first(where: { $0.platform == platform }) else { return }
        destination.ingestURL = platform.defaultIngestURL
        updateDestination(destination)
    }

    private func savePendingServer(for platform: StreamingPlatform) {
        guard credentials.pendingServers.contains(platform),
              let destination = destinations.first(where: { $0.platform == platform }) else { return }
        let key = "dest_url_\(platform.rawValue)"
        let protect = destination.needsProtectedServerStorage
        if protect || defaults.string(forKey: key) == Self.protectedServerMarker {
            let status = serverKeychain.saveStreamKey(protect ? destination.ingestURL : "", for: platform)
            guard status == errSecSuccess || (!protect && status == errSecItemNotFound) else {
                statusBanner = "Could not update the \(platform.displayName) server in Keychain. Unlock Keychain and try again."
                return
            }
        }
        defaults.set(protect ? Self.protectedServerMarker : destination.ingestURL, forKey: key)
        credentials.pendingServers.remove(platform)
    }

    private func savePendingKey(for platform: StreamingPlatform) {
        guard credentials.pendingKeyWrites.contains(platform),
              let destination = destinations.first(where: { $0.platform == platform }) else { return }
        let status = keychain.saveStreamKey(destination.streamKey, for: platform)
        if status == errSecSuccess || (destination.streamKey.isEmpty && status == errSecItemNotFound) {
            credentials.pendingKeyWrites.remove(platform)
        } else {
            statusBanner = destination.streamKey.isEmpty
                ? "Could not remove the \(platform.displayName) stream key from Keychain."
                : "Could not save the \(platform.displayName) stream key to Keychain."
            appendLog("Keychain save warning for \(platform.displayName): OSStatus \(status)")
        }
    }

    func flushPendingDestinationSaves() {
        for task in credentials.destinationSaveTasks.values { task.cancel() }
        credentials.destinationSaveTasks.removeAll()
        for platform in Array(credentials.pendingKeyWrites) { savePendingKey(for: platform) }
        for platform in Array(credentials.pendingServers) { savePendingServer(for: platform) }
    }

    func loadDestinations() {
        let keys = keychain.loadStreamKeys(for: StreamingPlatform.allCases)
        destinations = StreamingPlatform.allCases.map { platform in
            let storedURL = defaults.string(forKey: "dest_url_\(platform.rawValue)")
            let serverURL = storedURL == Self.protectedServerMarker ? serverKeychain.loadStreamKey(for: platform) : storedURL
            if storedURL == Self.protectedServerMarker, serverURL?.isEmpty != false {
                statusBanner = "Could not read the \(platform.displayName) server. Unlock Keychain and reopen StreamShadows."
            }
            return StreamDestinationConfig(
                platform: platform,
                isEnabled: defaults.bool(forKey: "dest_enabled_\(platform.rawValue)"),
                ingestURL: serverURL,
                streamKey: keys[platform] ?? ""
            )
        }
        for destination in destinations where destination.needsProtectedServerStorage {
            let platform = destination.platform
            if defaults.string(forKey: "dest_url_\(platform.rawValue)") != Self.protectedServerMarker {
                credentials.pendingServers.insert(platform)
                savePendingServer(for: platform)
            }
        }
        visiblePlatforms = Self.restoredVisiblePlatforms(
            stored: defaults.stringArray(forKey: "visibleDestinations"), destinations: destinations)
    }

    /// Saved order first, then anything that is enabled or holds a key, so configured destinations never disappear.
    static func restoredVisiblePlatforms(stored: [String]?, destinations: [StreamDestinationConfig]) -> [StreamingPlatform] {
        var visible = (stored?.compactMap(StreamingPlatform.init(rawValue:))) ?? StreamingPlatform.defaultVisible
        for dest in destinations where !visible.contains(dest.platform)
            && (dest.isEnabled || !dest.streamKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) {
            visible.append(dest.platform)
        }
        return visible.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }
}
