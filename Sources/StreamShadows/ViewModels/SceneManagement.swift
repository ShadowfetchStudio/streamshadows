import SwiftUI
import UniformTypeIdentifiers

extension StreamViewModel {
    func persistScenes() {
        if let data = try? JSONEncoder().encode(scenes) { defaults.set(data, forKey: "scenePresets") }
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
}

