import SwiftUI
import UniformTypeIdentifiers

extension StreamViewModel {
    /// Save As shares widget IDs. A saved scene, hidden layer or live unsaved
    /// edit may still need the same Keychain account after a different copy is removed.
    func removeUnusedWidgetAddresses(from previous: [StudioLayer], includeLive: Bool = true) {
        for item in previous where item.kind == .browser {
            if includeLive && layers.contains(where: { $0.id == item.id }) { continue }
            if scenes.contains(where: { $0.layers?.contains(where: { $0.id == item.id }) == true }) { continue }
            let status = layerRenderer.store.delete(account: item.id.uuidString)
            if status != errSecSuccess && status != errSecItemNotFound {
                statusBanner = "Could not remove an unused widget address from Keychain. Unlock Keychain and try again."
            }
        }
    }

    func persistScenes() {
        if let data = try? JSONEncoder().encode(scenes) {
            let previous = defaults.data(forKey: "scenePresets").flatMap { try? JSONDecoder().decode([ScenePreset].self, from: $0) }
            defaults.set(data, forKey: "scenePresets")
            defaults.set(true, forKey: "studio3SceneMigration")
            removeUnusedWidgetAddresses(from: previous?.flatMap { $0.layers ?? [] } ?? [])
        }
    }

    func addScene(_ name: String, slate: Bool = false) {
        let id = UUID().uuidString
        let label = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !label.isEmpty else { return }
        let scene = ScenePreset.slate(id: id, name: label, icon: slate ? "text.rectangle" : sourceMode.symbolName)
        scenes.append(scene)
        if slate {
            persistScenes()
            applyScene(scene)
        } else {
            saveCurrentLayoutToScene(id)
        }
    }

    func addBrowser(_ address: String) -> Bool {
        guard let url = BrowserSource.address(address) else {
            statusBanner = "Enter a full HTTPS address without embedded login credentials."
            return false
        }
        let item = StudioLayer(kind: .browser, content: "", width: 0.48)
        guard layerRenderer.store.save(url.absoluteString, account: item.id.uuidString) == errSecSuccess else {
            statusBanner = "Could not store this widget in Keychain. Unlock Keychain and try again."
            return false
        }
        layers.append(item)
        return true
    }

    func addImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg, .heic, .tiff, .gif]
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            layers.append(StudioLayer(kind: .image, content: url.path, width: 0.22, x: 0.95, y: 0.05))
        }
    }
    // MARK: - Scene Presets

    public func applyScene(_ scene: ScenePreset) {
        // Stop screen/camera composition before a new slate loads its images or widgets.
        if scene.sourceMode == .slate { sourceMode = .slate }
        activeSceneID = scene.id
        layers = scene.layers ?? []
        fillScreen = scene.fillScreen ?? false
        if scene.sourceMode != .slate { sourceMode = scene.sourceMode }
        if scene.sourceMode.usesScreen && screenTargetMode != scene.screenTargetMode {
            screenTargetMode = scene.screenTargetMode
        }
        pipPosition = scene.pipPosition
        pipSize = scene.pipSize
        pipShape = scene.pipShape
        mirrorCamera = scene.mirrorCamera
        systemAudioMuted = scene.systemAudioMuted
        micAudioMuted = scene.micAudioMuted
        appendLog("Switched to scene “\(scene.name)”.")
    }

    public func applyScene(at index: Int) {
        guard scenes.indices.contains(index) else { return }
        applyScene(scenes[index])
    }

    public func saveCurrentLayoutToScene(_ sceneID: String) {
        guard let idx = scenes.firstIndex(where: { $0.id == sceneID }) else { return }
        scenes[idx].layers = layers
        scenes[idx].fillScreen = fillScreen
        scenes[idx].sourceMode = sourceMode
        scenes[idx].screenTargetMode = screenTargetMode
        scenes[idx].pipPosition = pipPosition
        scenes[idx].pipSize = pipSize
        scenes[idx].pipShape = pipShape
        scenes[idx].mirrorCamera = mirrorCamera
        scenes[idx].systemAudioMuted = systemAudioMuted
        scenes[idx].micAudioMuted = micAudioMuted
        activeSceneID = sceneID
        persistScenes()
        statusBanner = "Saved current layout to “\(scenes[idx].name)”."
    }
}
