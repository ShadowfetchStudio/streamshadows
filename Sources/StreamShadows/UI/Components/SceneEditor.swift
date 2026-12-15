import SwiftUI

struct SceneEditor: View {
    @ObservedObject var model: StreamViewModel
    @State private var selectedID: UUID?
    @State private var prompt: Prompt?
    @State private var draft = ""
    @State private var removal: ScenePreset?
    @State private var removeWidget: UUID?
    @State private var history = LayerHistory()

    private var artwork: LayerHistory.Artwork {
        .init(sceneID: model.activeSceneID, layers: model.layers, background: model.slateBackground)
    }

    private func editingChanged(_ active: Bool) {
        history.editingChanged(active, at: artwork)
    }

    private func restore(back: Bool) {
        guard let target = history.step(back: back, from: artwork) else { return }
        if model.layers != target.layers { model.layers = target.layers }
        model.slateBackground = target.background
    }

    private enum Prompt: Equatable {
        case saveAs, rename(String), slate, text, editText(UUID), browser
        var title: String {
            switch self {
            case .rename: "Rename Scene"
            case .slate: "New Muted Slate"
            case .saveAs: "Save Scene As"
            case .text: "Add Text Layer"
            case .editText: "Edit Text"
            case .browser: "Add Browser Layer"
            }
        }
        var isText: Bool {
            switch self {
            case .text, .editText: true
            default: false
            }
        }
        var hint: String {
            switch self {
            case .slate: "Switches to a title card and mutes the microphone and desktop."
            case .browser: "Use a trusted HTTPS address. The widget refreshes up to 8 times a second. Its address stays in Keychain."
            case .text, .editText: "Up to 120 characters. Changes appear on the preview and any active outputs when you confirm."
            case .saveAs: "Save the current layout and audio mutes as a new scene."
            case .rename: "This changes the scene name. Text layers keep their current wording."
            }
        }
    }

    private var selected: StudioLayer? {
        model.layers.first(where: { $0.id == selectedID }) ?? model.layers.last
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            toolbar
            HStack(alignment: .top, spacing: 12) {
                LayerCanvas(frame: model.previewDisplay, model: model, selection: selected?.id, editingChanged: editingChanged)
                layerList.frame(width: 225)
            }
            .frame(height: 214)
            HStack(spacing: 6) {
                Image(systemName: model.isEncodingActive ? "dot.radiowaves.left.and.right" : "hand.draw")
                    .foregroundStyle(model.isEncodingActive ? StudioStyle.dangerInk : StudioStyle.accentInk)
                Text(model.isEncodingActive ? "Edits appear on active outputs immediately. Save before switching scenes." :
                        "Drag the selected layer in the preview. Save changes before switching scenes.")
                    .font(.callout).foregroundStyle(StudioStyle.secondaryInk)
            }
            editingTools
            ScrollView {
                if let selected {
                    properties(binding(for: selected))
                } else {
                    VStack(spacing: 8) {
                        Image(systemName: "square.3.layers.3d").font(.title).foregroundStyle(StudioStyle.accentInk)
                        Text("Add a layer to your scene").font(.headline)
                        Text("Choose Text, Image, or Browser above to get started.")
                            .font(.callout).foregroundStyle(StudioStyle.secondaryInk)
                    }.frame(maxWidth: .infinity).padding(.vertical, 26)
                }
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .onChange(of: artwork, initial: true) { history.record(artwork) }
        .onChange(of: model.activeSceneID) { selectedID = nil; prompt = nil; draft = ""; removeWidget = nil }
        .onChange(of: model.layers.map(\.id)) { old, new in
            if let added = new.last(where: { !old.contains($0) }) { selectedID = added }
        }
        .confirmationDialog("Remove this saved scene?", isPresented: Binding(
            get: { removal != nil }, set: { if !$0 { removal = nil } }), presenting: removal
        ) { scene in
            Button("Remove \(scene.name)", role: .destructive) { model.removeScene(scene.id) }
        } message: { _ in
            Text("The current picture stays on screen. Profiles that use this scene will keep their other settings.")
        }
        .confirmationDialog("Remove browser layer?", isPresented: Binding(
            get: { removeWidget != nil }, set: { if !$0 { removeWidget = nil } }), presenting: removeWidget
        ) { id in
            Button("Remove Browser Layer", role: .destructive) { model.layers.removeAll { $0.id == id } }
        } message: { _ in
            Text("This clears layer undo history. The widget address is deleted when no saved scene uses it.")
        }
        .alert(prompt?.title ?? "Scene", isPresented: Binding(get: { prompt != nil }, set: { if !$0 { prompt = nil } }),
               presenting: prompt) { action in
            if action == .browser {
                SecureField("HTTPS address", text: $draft)
            } else {
                TextField(action.isText ? "Title or lower third" : "Scene name", text: $draft)
            }
            Button("Cancel", role: .cancel) { draft = "" }
            Button(action == .browser || action == .text ? "Add" : "Save") { submit(action) }
                .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || (action.isText && draft.count > 120))
        } message: { action in Text(action.hint) }
    }

    private var editingTools: some View {
        HStack(spacing: 9) {
            Button { restore(back: true) } label: { Label("Undo", systemImage: "arrow.uturn.backward") }
                .disabled(!history.canUndo || prompt != nil).keyboardShortcut("z")
                .help("Undo a layer or background change (⌘Z)")
            Button { restore(back: false) } label: { Label("Redo", systemImage: "arrow.uturn.forward") }
                .disabled(!history.canRedo || prompt != nil).keyboardShortcut("z", modifiers: [.command, .shift])
                .help("Redo a layer or background change (⌘⇧Z)")
            Divider().frame(height: 16)
            Button {
                guard let selected, let copy = selected.duplicate(),
                      let index = model.layers.firstIndex(where: { $0.id == selected.id }) else { return }
                model.layers.insert(copy, at: index + 1)
            } label: { Label("Duplicate", systemImage: "plus.square.on.square") }
                .disabled(selected == nil || selected?.kind == .browser)
                .help("Duplicate the selected text or image layer")
            Spacer()
            Toggle(isOn: $model.guidesVisible) { Label("Guides", systemImage: "grid") }
                .toggleStyle(.button).help("Show preview guides (⌘⇧G)")
        }
        .controlSize(.regular)
        .frame(height: 30)
    }

    private func binding(for layer: StudioLayer) -> Binding<StudioLayer> {
        Binding(get: { model.layers.first(where: { $0.id == layer.id }) ?? layer }, set: { updated in
            guard let index = model.layers.firstIndex(where: { $0.id == layer.id }) else { return }
            model.layers[index] = updated
        })
    }

    private func ask(_ prompt: Prompt, initial: String = "") {
        draft = initial
        self.prompt = prompt
    }

    private func submit(_ action: Prompt) {
        let value = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        draft = ""
        guard !value.isEmpty else { return }
        switch action {
        case .saveAs: model.addScene(value)
        case .slate: model.addScene(value, slate: true)
        case .rename(let id): model.renameScene(id, to: value)
        case .text: model.layers.append(StudioLayer(kind: .text, content: String(value.prefix(120))))
        case .editText(let id):
            if let index = model.layers.firstIndex(where: { $0.id == id && $0.kind == .text }) {
                model.layers[index].content = String(value.prefix(120))
            }
        case .browser: _ = model.addBrowser(value)
        }
    }

    private var toolbar: some View {
        HStack(spacing: 8) {
            Menu {
                ForEach(Array(model.scenes.enumerated()), id: \.element.id) { index, scene in
                    Button { model.applyScene(scene) } label: {
                        Label(scene.name + (index < 9 ? "   ⌘\(index + 1)" : ""),
                              systemImage: model.activeSceneID == scene.id ? "checkmark" : scene.symbolName)
                    }
                }
            } label: {
                Text(model.currentScene?.name ?? "Choose Scene").lineLimit(1)
            }.frame(maxWidth: 195).accessibilityLabel("Switch scene")

            if let scene = model.currentScene {
                Button(model.hasSceneEdits ? "Save Changes" : "Save Layout") { model.saveCurrentLayoutToScene(scene.id) }
                    .buttonStyle(.borderedProminent).tint(StudioStyle.startButton).disabled(!model.hasSceneEdits)
                Menu {
                    Button("Rename…") { ask(.rename(scene.id), initial: scene.name) }
                    Button("Duplicate Saved Scene") { model.duplicateScene(scene.id) }
                    Divider()
                    Button("Move Earlier") { model.moveScene(scene.id, by: -1) }
                        .disabled(scene.id == model.scenes.first?.id)
                    Button("Move Later") { model.moveScene(scene.id, by: 1) }
                        .disabled(scene.id == model.scenes.last?.id)
                    Divider()
                    Button("Remove…", role: .destructive) { removal = scene }.disabled(model.scenes.count == 1)
                } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton).fixedSize().accessibilityLabel("Manage scene")
                    .help("Rename, duplicate, reorder or remove the selected scene")
            }
            Spacer(minLength: 0)
            if model.sourceMode == .slate {
                Picker("Background", selection: $model.slateBackground) {
                    ForEach(SlateBackground.allCases) { item in Text(item.title).tag(item) }
                }.labelsHidden().help("Slate background")
            }
            Menu {
                Button("Save Current Layout As…") { ask(.saveAs) }
                Button("New Muted Slate…") { ask(.slate) }
            } label: { Label("New Scene", systemImage: "plus") }
            .fixedSize()
        }
        .lineLimit(1)
    }

    private var layerList: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Layers").font(.headline)
                Spacer()
                Text("Front to back").font(.caption).foregroundStyle(StudioStyle.secondaryInk)
            }
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 2) {
                        if model.layers.isEmpty {
                            Text("No layers yet").foregroundStyle(.secondary).padding(.vertical, 24)
                        }
                        ForEach(model.layers.reversed()) { layer in
                            let active = layer.id == selected?.id
                            HStack(spacing: 4) {
                                Button {
                                    selectedID = layer.id
                                } label: {
                                    Label(layer.title.isEmpty ? "Text" : layer.title,
                                          systemImage: layer.kind == .text ? "textformat" : layer.kind == .image ? "photo" : "globe")
                                        .lineLimit(1).truncationMode(.middle)
                                        .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading).contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityAddTraits(active ? .isSelected : [])
                                Button { binding(for: layer).visible.wrappedValue.toggle() } label: {
                                    Image(systemName: layer.visible ? "eye" : "eye.slash")
                                        .frame(width: 24, height: 26).contentShape(Rectangle())
                                }.buttonStyle(.plain)
                                    .accessibilityLabel((layer.visible ? "Hide " : "Show ") + layer.title)
                            }
                            .padding(.horizontal, 6)
                            .background(active ? StudioStyle.accent.opacity(0.15) : .clear, in: RoundedRectangle(cornerRadius: 7))
                            .id(layer.id)
                        }
                    }
                }
                .onChange(of: selected?.id) { if let selected { proxy.scrollTo(selected.id) } }
            }
            Divider()
            HStack(spacing: 5) {
                Button("Text…") { ask(.text) }
                Button("Image…", action: model.addImage)
                Button("Browser…") { ask(.browser) }
            }.controlSize(.small).frame(maxWidth: .infinity)
        }
        .padding(10)
        .background(StudioStyle.surface, in: RoundedRectangle(cornerRadius: 11))
    }

    private func properties(_ layer: Binding<StudioLayer>) -> some View {
        let item = layer.wrappedValue
        let index = model.layers.firstIndex { $0.id == item.id } ?? 0
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                if item.kind == .text {
                    Button { ask(.editText(item.id), initial: item.content) } label: {
                        HStack {
                            Text(item.content).lineLimit(1).truncationMode(.tail)
                            Spacer()
                            Image(systemName: "pencil").foregroundStyle(StudioStyle.accentInk)
                        }.padding(.horizontal, 9).frame(height: 28)
                            .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 7))
                            .contentShape(Rectangle())
                    }.buttonStyle(.plain).help("Edit text").accessibilityLabel("Edit text, \(item.content)")
                    Picker("Style", selection: Binding(get: { layer.textStyle.wrappedValue ?? .classic },
                                                       set: { layer.textStyle.wrappedValue = $0 })) {
                        ForEach(StudioLayer.TitleStyle.allCases) { style in Text(style.rawValue.capitalized).tag(style) }
                    }.labelsHidden().help("Text style")
                } else { Text(item.title).lineLimit(1).font(.headline); Spacer() }
                Menu("Position") {
                    ForEach(LayerPosition.allCases) { position in
                        Button(position.title) {
                            var moved = layer.wrappedValue
                            moved.x = position.point.x
                            moved.y = position.point.y
                            layer.wrappedValue = moved
                        }
                    }
                }.fixedSize().help("Place the layer on the canvas")
                Button { reorder(item.id, by: 1) } label: { Image(systemName: "chevron.up") }
                    .disabled(index == model.layers.count - 1).accessibilityLabel("Move layer forward").help("Move forward")
                Button { reorder(item.id, by: -1) } label: { Image(systemName: "chevron.down") }
                    .disabled(index == 0).accessibilityLabel("Move layer backward").help("Move backward")
                Button(role: .destructive) {
                    if item.kind == .browser { removeWidget = item.id }
                    else { model.layers.removeAll { $0.id == item.id } }
                } label: {
                    Image(systemName: "trash")
                }.accessibilityLabel("Remove layer").help("Remove layer")
            }
            Grid(horizontalSpacing: 14, verticalSpacing: 7) {
                GridRow {
                    slider("Width", layer.width, minimum: 0.05)
                    slider("Opacity", layer.opacity)
                }
                GridRow {
                    slider("Horizontal", layer.x)
                    slider("Vertical", layer.y)
                }
            }
        }
        .padding(12)
        .background(StudioStyle.surface, in: RoundedRectangle(cornerRadius: 11))
    }

    private func slider(_ title: String, _ value: Binding<Double>, minimum: Double = 0) -> some View {
        HStack(spacing: 6) {
            Text(title).frame(width: 72, alignment: .leading)
            Slider(value: value, in: minimum...1, onEditingChanged: editingChanged)
                .controlSize(.small).accessibilityLabel(title)
            Text(value.wrappedValue.formatted(.percent.precision(.fractionLength(0))))
                .monospacedDigit().frame(width: 39, alignment: .trailing)
        }.font(.callout)
    }

    private enum LayerPosition: String, CaseIterable, Identifiable {
        case center = "Center", lowerThird = "Lower Third", topLeft = "Top Left", topRight = "Top Right"
        case bottomLeft = "Bottom Left", bottomRight = "Bottom Right"
        var id: Self { self }
        var title: String { rawValue }
        var point: CGPoint {
            switch self {
            case .center: CGPoint(x: 0.5, y: 0.5)
            case .lowerThird: CGPoint(x: 0.5, y: 0.82)
            case .topLeft: CGPoint(x: 0.05, y: 0.05)
            case .topRight: CGPoint(x: 0.95, y: 0.05)
            case .bottomLeft: CGPoint(x: 0.05, y: 0.95)
            case .bottomRight: CGPoint(x: 0.95, y: 0.95)
            }
        }
    }

    private func reorder(_ id: UUID, by offset: Int) {
        guard let index = model.layers.firstIndex(where: { $0.id == id }),
              model.layers.indices.contains(index + offset) else { return }
        model.layers.swapAt(index, index + offset)
    }
}
