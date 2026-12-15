import SwiftUI

struct SceneShelf: View {
    @ObservedObject var model: StreamViewModel
    @State private var hovered: ScenePreset.ID?

    var body: some View {
        HStack(spacing: 8) {
            Button { model.studioTool = .scenes } label: {
                Label("Scenes", systemImage: "square.stack.3d.up")
                    .font(.headline).frame(height: 34).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Edit scenes and layers")
            Divider().frame(height: 22)
            GeometryReader { bounds in
                let count = max(1, Int((bounds.size.width + 6) / 126))
                let current = model.scenes.firstIndex(where: { $0.id == model.activeSceneID }) ?? 0
                let start = min(current / count * count, max(0, model.scenes.count - count))
                let end = min(start + count, model.scenes.count)
                HStack(spacing: 6) {
                    ForEach(Array(model.scenes[start..<end]), id: \.id) { scene in
                        let index = model.scenes.firstIndex(where: { $0.id == scene.id }) ?? 0
                        sceneButton(scene, index: index)
                    }
                }
                .frame(width: bounds.size.width, height: bounds.size.height, alignment: .leading)
            }
            Menu {
                Button("Edit Scenes and Layers…") { model.studioTool = .scenes }
                if let previous = model.previousScene {
                    Button("Return to \(previous.name)") { model.applyScene(previous) }
                }
                if let current = model.currentScene {
                    Button("Save Layout to \(current.name)") { model.saveCurrentLayoutToScene(current.id) }
                }
                Divider()
                ForEach(Array(model.scenes.enumerated()), id: \.element.id) { index, scene in
                    Button { model.applyScene(scene) } label: {
                        Label(scene.name + (index < 9 ? "   ⌘\(index + 1)" : ""),
                              systemImage: scene.id == model.activeSceneID ? "checkmark" : scene.symbolName)
                    }
                }
            } label: {
                Image(systemName: "ellipsis.circle").font(.title3).frame(width: 32, height: 32)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).controlSize(.large).fixedSize()
            .accessibilityLabel("All scenes and scene actions")
            .help("Show all scenes and shortcuts")
            if let scene = model.currentScene, model.hasSceneEdits {
                Button("Save") { model.saveCurrentLayoutToScene(scene.id) }
                    .controlSize(.small)
                    .help("Save changes to “\(scene.name)” before switching scenes")
                    .accessibilityLabel("Save changes to \(scene.name)")
            }
        }
        .frame(height: 46)
    }

    private func sceneButton(_ scene: ScenePreset, index: Int) -> some View {
        let active = model.activeSceneID == scene.id
        let edited = active && model.hasSceneEdits
        let key = index < 9 ? " (⌘\(index + 1))" : ""
        return Button {
            if active && edited { model.studioTool = .scenes }
            else { model.applyScene(scene) }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: scene.symbolName)
                    .font(.body.weight(.medium))
                Text(scene.name).font(.callout.weight(active ? .semibold : .medium))
                    .lineLimit(1).minimumScaleFactor(0.94).truncationMode(.tail)
                if active {
                    Image(systemName: edited ? "pencil" : "checkmark")
                        .font(.subheadline.weight(.bold))
                }
            }
            .padding(.horizontal, 8).frame(maxWidth: active ? 145 : 156, minHeight: 32)
            .foregroundStyle(Color.primary)
            .background(active ? StudioStyle.accent.opacity(0.16) : Color.primary.opacity(hovered == scene.id ? 0.09 : 0.035),
                        in: RoundedRectangle(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8).strokeBorder(active ? StudioStyle.accentInk.opacity(0.6) : StudioStyle.border)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            if inside { hovered = scene.id }
            else if hovered == scene.id { hovered = nil }
        }
        .layoutPriority(active ? 1 : 0)
        .contextMenu {
            Button("Edit Scenes and Layers…") { model.studioTool = .scenes }
            Button("Save Current Layout to “\(scene.name)”") { model.saveCurrentLayoutToScene(scene.id) }
            Button("Duplicate Saved Scene") { model.duplicateScene(scene.id) }
            Divider()
            Button("Move Left") { model.moveScene(scene.id, by: -1) }.disabled(index == 0)
            Button("Move Right") { model.moveScene(scene.id, by: 1) }.disabled(index + 1 == model.scenes.count)
        }
        .accessibilityLabel("Scene \(scene.name)" + (edited ? ", unsaved changes" : ""))
        .accessibilityAddTraits(active ? .isSelected : [])
        .help(edited ? "Edit changes to \(scene.name)" : "Switch to \(scene.name)\(key)")
    }
}
