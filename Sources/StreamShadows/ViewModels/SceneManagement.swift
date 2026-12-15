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

    var currentScene: ScenePreset? { scenes.first { $0.id == activeSceneID } }
    var previousScene: ScenePreset? { scenes.first { $0.id == previousSceneID } }

    var hasSceneEdits: Bool {
        guard let saved = currentScene else { return !layers.isEmpty }
        return (saved.layers ?? []) != layers || (saved.fillScreen ?? false) != fillScreen
            || (sourceMode == .slate && (saved.slateBackground ?? .midnight) != slateBackground)
            || saved.sourceMode != sourceMode || (sourceMode.usesScreen && saved.screenTargetMode != screenTargetMode)
            || saved.pipPosition != pipPosition || saved.pipSize != pipSize || saved.pipShape != pipShape
            || saved.mirrorCamera != mirrorCamera || saved.systemAudioMuted != systemAudioMuted
            || saved.micAudioMuted != micAudioMuted
    }

    // Editing the order changes the numbered shortcuts too. Profiles reference stable scene IDs.
    func moveScene(_ id: String, by offset: Int) {
        guard let index = scenes.firstIndex(where: { $0.id == id }),
              (offset == 1 || offset == -1), scenes.indices.contains(index + offset) else { return }
        scenes.swapAt(index, index + offset)
        persistScenes()
    }

    func renameScene(_ id: String, to name: String) {
        let label = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !label.isEmpty, let index = scenes.firstIndex(where: { $0.id == id }) else { return }
        scenes[index].name = label
        persistScenes()
    }

    func duplicateScene(_ id: String) {
        guard let index = scenes.firstIndex(where: { $0.id == id }) else { return }
        let source = scenes[index]
        var name = source.name + " Copy"
        var number = 2
        while scenes.contains(where: { $0.name == name }) {
            name = source.name + " Copy \(number)"
            number += 1
        }
        let copy = ScenePreset(id: UUID().uuidString, name: name, symbolName: source.symbolName,
                               sourceMode: source.sourceMode, screenTargetMode: source.screenTargetMode,
                               pipPosition: source.pipPosition, pipSize: source.pipSize, pipShape: source.pipShape,
                               mirrorCamera: source.mirrorCamera, systemAudioMuted: source.systemAudioMuted,
                               micAudioMuted: source.micAudioMuted, layers: source.layers, fillScreen: source.fillScreen,
                               slateBackground: source.slateBackground)
        scenes.insert(copy, at: index + 1)
        persistScenes()
        statusBanner = "Duplicated the saved layout as “\(name)”."
    }

    func removeScene(_ id: String) {
        guard scenes.count > 1, let index = scenes.firstIndex(where: { $0.id == id }) else { return }
        scenes.remove(at: index)
        if previousSceneID == id { previousSceneID = nil }
        if activeSceneID == id { activeSceneID = nil }
        for i in profiles.indices where profiles[i].sceneID == id { profiles[i].sceneID = nil }
        persistScenes()
    }

    func chooseMode(_ mode: StreamSourceMode) {
        guard mode != sourceMode else { return }
        if mode == .slate, !isEncodingActive, currentScene == nil, layers.isEmpty {
            tryPracticeSlate()
        } else {
            sourceMode = mode
        }
    }

    /// First-run practice must not load private media, a previously saved browser widget
    /// or an unmuted custom slate. It never starts an encoder or changes an active output.
    func tryPracticeSlate() {
        guard !isEncodingActive, layers.isEmpty, !shuttingDown else { return }
        if let slate = scenes.first(where: {
            $0.sourceMode == .slate && $0.systemAudioMuted && $0.micAudioMuted &&
            $0.layers?.count == 1 && $0.layers?.first?.kind == .text &&
            $0.layers?.first?.visible == true && $0.layers?.first?.content == "Starting Soon"
        }) {
            applyScene(slate)
        } else {
            addScene("Starting Soon", slate: true)
        }
        // This explicit preview action should show the slate even if the
        // prior source was paused. Never reveal its frozen picture on resume.
        previewDisplay.value = nil
        if isPreviewManuallyPaused { isPreviewManuallyPaused = false }
    }

    public func applyScene(_ scene: ScenePreset) {
        if let activeSceneID, scene.id != activeSceneID { previousSceneID = activeSceneID }
        // Stop screen/camera composition before a new slate loads its images or widgets.
        if scene.sourceMode == .slate { sourceMode = .slate }
        activeSceneID = scene.id
        layers = scene.layers ?? []
        slateBackground = scene.slateBackground ?? .midnight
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
        scenes[idx].slateBackground = slateBackground
        scenes[idx].fillScreen = fillScreen
        scenes[idx].sourceMode = sourceMode
        scenes[idx].screenTargetMode = screenTargetMode
        scenes[idx].pipPosition = pipPosition
        scenes[idx].pipSize = pipSize
        scenes[idx].pipShape = pipShape
        scenes[idx].mirrorCamera = mirrorCamera
        scenes[idx].systemAudioMuted = systemAudioMuted
        scenes[idx].micAudioMuted = micAudioMuted
        if let activeSceneID, sceneID != activeSceneID { previousSceneID = activeSceneID }
        else if previousSceneID == sceneID { previousSceneID = nil }
        activeSceneID = sceneID
        persistScenes()
        statusBanner = "Saved current layout to “\(scenes[idx].name)”."
    }
}
