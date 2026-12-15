import SwiftUI

private struct LayerPreview: View {
    @ObservedObject var frame: DisplayValue<CGImage?>
    var body: some View {
        if let image = frame.value {
            Image(decorative: image, scale: 1).resizable().scaledToFit()
        } else {
            Label("Waiting for preview", systemImage: "film").foregroundStyle(.white.opacity(0.75))
        }
    }
}

struct SceneEditor: View {
    @ObservedObject var model: StreamViewModel
    @State private var name = ""
    @State private var text = ""
    @State private var address = ""
    @State private var confirmRemoval = false
    private var active: Int? { model.scenes.firstIndex { $0.id == model.activeSceneID } }
    private var label: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    var body: some View {
        VStack(spacing: 10) {
            LayerPreview(frame: model.previewDisplay)
                .frame(height: 116).frame(maxWidth: .infinity)
                .background(StudioStyle.monitor, in: RoundedRectangle(cornerRadius: 8))
                .clipShape(RoundedRectangle(cornerRadius: 8))
            controls
        }
    }

    private var controls: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Menu {
                        ForEach(model.scenes) { scene in
                            Button(scene.name) { model.applyScene(scene) }
                        }
                    } label: {
                        Text(active.map { model.scenes[$0].name } ?? "Choose scene").lineLimit(1)
                    }
                    if let active {
                        Button("Save Layout") { model.saveCurrentLayoutToScene(model.scenes[active].id) }
                        Button { confirmRemoval = true } label: { Image(systemName: "trash") }
                            .disabled(model.scenes.count == 1).help("Remove scene")
                            .confirmationDialog("Remove this scene from your presets?", isPresented: $confirmRemoval) {
                                Button("Remove Scene", role: .destructive) {
                                    guard let index = self.active, model.scenes.count > 1 else { return }
                                    model.scenes.remove(at: index)
                                    model.activeSceneID = nil
                                    model.persistScenes()
                                }
                            }
                    }
                }
                HStack {
                    TextField("Scene name", text: $name)
                    Button("Save As") { model.addScene(label); name = "" }.disabled(label.isEmpty)
                    Button("New Slate") { model.addScene(label, slate: true); name = "" }.disabled(label.isEmpty)
                    if let active {
                        Button("Rename") {
                            model.scenes[active].name = label
                            model.persistScenes()
                            name = ""
                        }.disabled(label.isEmpty)
                    }
                }
                Text("Save As copies your current scene. New Slate switches to a title card with both sources muted.")
                    .font(.caption).foregroundStyle(.secondary)
                Divider()
                Label("Live layers", systemImage: "square.3.layers.3d").font(.headline)
                Text("Changes go to preview and active outputs immediately. Save the layout before switching scenes. Later layers appear on top.")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    TextField("Title or lower third", text: $text)
                    Button("Add Text") { model.layers.append(StudioLayer(kind: .text, content: text)); text = "" }
                        .disabled(text.isEmpty)
                    Button("Add Image…", action: model.addImage)
                }
                HStack {
                    SecureField("HTTPS widget address", text: $address)
                    Button("Add Browser") { if model.addBrowser(address) { address = "" } }.disabled(address.isEmpty)
                }
                Text("Only use trusted widgets. Visual snapshots at up to 8 fps. The URL is saved in Keychain.")
                    .font(.caption).foregroundStyle(.secondary)
                ForEach($model.layers) { $layer in
                    GroupBox {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Toggle(isOn: $layer.visible) { Text(layer.title).lineLimit(1) }
                                Spacer()
                                Button("Bring to Front") {
                                    let id = layer.id
                                    if let index = model.layers.firstIndex(where: { $0.id == id }) {
                                        model.layers.move(fromOffsets: IndexSet(integer: index), toOffset: model.layers.count)
                                    }
                                }
                                Button { let id = layer.id; model.layers.removeAll { $0.id == id } } label: {
                                    Image(systemName: "minus.circle")
                                }.accessibilityLabel("Remove layer")
                            }
                            if layer.kind == .text { TextField("Text", text: $layer.content) }
                            Grid(alignment: .leading) {
                                GridRow {
                                    Text("Width"); Slider(value: $layer.width, in: 0.05...1)
                                    Text("Opacity"); Slider(value: $layer.opacity)
                                }
                                GridRow {
                                    Text("Left → Right"); Slider(value: $layer.x)
                                    Text("Top → Bottom"); Slider(value: $layer.y)
                                }
                            }.font(.caption)
                        }.padding(5)
                    }
                }
            }.padding(.trailing, 8)
        }
        .textFieldStyle(.roundedBorder)
    }
}
