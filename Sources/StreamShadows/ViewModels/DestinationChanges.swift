import Foundation
import AppKit

@MainActor
final class DestinationChanges {
    fileprivate var pendingKeyWrites: Set<StreamingPlatform> = []
    // A previous process may have written a custom address before saving its marker.
    fileprivate var unresolvedServers: Set<StreamingPlatform> = []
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
        // Mark the affected fields before the debounce. If either store fails
        // or the app quits mid-edit, never silently combine old and new values.
        if previous.ingestURL != updated.ingestURL {
            credentials.pendingServers.insert(platform)
            if !defaults.bool(forKey: "dest_pending_server_\(platform.rawValue)") {
                defaults.set(true, forKey: "dest_pending_server_\(platform.rawValue)")
            }
        }
        if previous.streamKey != updated.streamKey, credentials.pendingKeyWrites.insert(platform).inserted {
            defaults.set(true, forKey: "dest_pending_key_\(platform.rawValue)")
        }
        if previous.isEnabled != updated.isEnabled {
            defaults.set(updated.isEnabled, forKey: "dest_enabled_\(platform.rawValue)")
        }
        guard credentials.pendingServers.contains(platform) || credentials.pendingKeyWrites.contains(platform) else { return }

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
        if defaults.string(forKey: "dest_url_\(platform.rawValue)") == Self.protectedServerMarker ||
            defaults.bool(forKey: "dest_pending_server_\(platform.rawValue)") {
            let status = serverKeychain.saveStreamKey("", for: platform)
            guard status == errSecSuccess || status == errSecItemNotFound else {
                statusBanner = "Could not remove the \(platform.displayName) server from Keychain. Unlock Keychain and try again."
                return
            }
        }
        credentials.unresolvedServers.remove(platform)
        credentials.pendingServers.remove(platform)
        defaults.removeObject(forKey: "dest_pending_key_\(platform.rawValue)")
        defaults.removeObject(forKey: "dest_pending_server_\(platform.rawValue)")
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
        if protect || credentials.unresolvedServers.contains(platform) || defaults.string(forKey: key) == Self.protectedServerMarker {
            let status = serverKeychain.saveStreamKey(protect ? destination.ingestURL : "", for: platform)
            guard status == errSecSuccess || (!protect && status == errSecItemNotFound) else {
                statusBanner = "Could not update the \(platform.displayName) server in Keychain. Unlock Keychain and try again."
                return
            }
        }
        defaults.set(protect ? Self.protectedServerMarker : destination.ingestURL, forKey: key)
        defaults.removeObject(forKey: "dest_pending_server_\(platform.rawValue)")
        credentials.unresolvedServers.remove(platform)
        credentials.pendingServers.remove(platform)
    }

    private func savePendingKey(for platform: StreamingPlatform) {
        guard credentials.pendingKeyWrites.contains(platform),
              let destination = destinations.first(where: { $0.platform == platform }) else { return }
        let status = keychain.saveStreamKey(destination.streamKey, for: platform)
        if status == errSecSuccess || (destination.streamKey.isEmpty && status == errSecItemNotFound) {
            credentials.pendingKeyWrites.remove(platform)
            defaults.removeObject(forKey: "dest_pending_key_\(platform.rawValue)")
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
            let serverIncomplete = defaults.bool(forKey: "dest_pending_server_\(platform.rawValue)")
            if serverIncomplete { credentials.unresolvedServers.insert(platform) }
            let keyIncomplete = defaults.bool(forKey: "dest_pending_key_\(platform.rawValue)")
            let serverURL = serverIncomplete ? "" : (storedURL == Self.protectedServerMarker ? serverKeychain.loadStreamKey(for: platform) : storedURL)
            if serverIncomplete || keyIncomplete {
                statusBanner = "A \(platform.displayName) connection edit was not saved. Re-enter the missing details in Destinations."
            } else if storedURL == Self.protectedServerMarker, serverURL?.isEmpty != false {
                statusBanner = "Could not read the \(platform.displayName) server. Unlock Keychain and reopen StreamShadows."
            }
            return StreamDestinationConfig(
                platform: platform,
                isEnabled: defaults.bool(forKey: "dest_enabled_\(platform.rawValue)"),
                ingestURL: serverURL,
                streamKey: keyIncomplete ? "" : (keys[platform] ?? "")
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
