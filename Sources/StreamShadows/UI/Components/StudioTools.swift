import SwiftUI

enum StudioTool: String, CaseIterable, Identifiable {
    case preflight = "Preflight", performance = "Performance"
    case scenes = "Scenes", profiles = "Profiles", shortcuts = "Shortcuts"
    case library = "Library", recording = "Recording", updates = "Updates"
    var id: Self { self }
    var icon: String {
        switch self {
        case .preflight: "checklist"
        case .performance: "gauge.with.dots.needle.67percent"
        case .scenes: "square.stack.3d.up"
        case .profiles: "person.crop.rectangle.stack"
        case .shortcuts: "keyboard"
        case .updates: "arrow.down.circle"
        case .library: "film.stack"
        case .recording: "record.circle"
        }
    }
}

struct StudioTools: View {
    @ObservedObject var model: StreamViewModel
    @Environment(\.dismiss) private var dismiss

    static let size = CGSize(width: 846, height: 578)

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 18) {
                section("Broadcast", tools: [.preflight, .performance])
                section("Production", tools: [.scenes, .profiles, .recording, .library])
                section("Settings", tools: [.shortcuts, .updates])
                Spacer()
                HStack {
                    Image(systemName: "circle.lefthalf.filled")
                    Picker("Appearance", selection: $model.studioAppearance) {
                        ForEach(StudioAppearance.allCases) { option in Text(option.title).tag(option) }
                    }
                    .labelsHidden().accessibilityLabel("Studio appearance")
                }.padding(.horizontal, 8)
            }
            .padding(.horizontal, 12).padding(.vertical, 20)
            .frame(width: 182).background(StudioStyle.surface)
            Divider()
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(model.studioTool?.rawValue ?? "Studio").font(.title2.bold())
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button("Done") { dismiss() }
                        .keyboardShortcut(.cancelAction).buttonStyle(.borderedProminent)
                }
                if let message = model.statusBanner {
                    HStack {
                        Image(systemName: "info.circle.fill").foregroundStyle(StudioStyle.accentInk)
                        Text(message).font(.callout).lineLimit(2).help(message)
                        Spacer()
                        Button(action: model.dismissStatusBanner) { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).accessibilityLabel("Dismiss")
                    }
                    .padding(.horizontal, 9).padding(.vertical, 6)
                    .background(StudioStyle.accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
                }
                switch model.studioTool {
                case .preflight: PreflightView(model: model)
                case .performance: PerformanceView(model: model)
                case .profiles: ProfileEditor(model: model)
                case .shortcuts: ShortcutSettings(model: model)
                case .scenes: SceneEditor(model: model)
                case .updates: UpdateSettings(updater: model.updater)
                case .library: LibraryView(model: model)
                case .recording: RecordingToolsView(model: model)
                case nil: EmptyView()
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(20)
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .background(StudioStyle.canvas)
        .tint(StudioStyle.accent)
    }

    private func section(_ heading: String, tools: [StudioTool]) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(heading).font(.callout.weight(.semibold)).foregroundStyle(StudioStyle.secondaryInk)
                .padding(.horizontal, 10).padding(.bottom, 3)
            ForEach(tools) { tool in
                let selected = model.studioTool == tool
                Button { model.studioTool = tool } label: {
                    HStack(spacing: 8) {
                        Image(systemName: tool.icon).frame(width: 20)
                            .foregroundStyle(selected ? Color.white : StudioStyle.accentInk)
                        Text(tool.rawValue).font(.body.weight(selected ? .semibold : .regular))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10).frame(height: 34)
                    .foregroundStyle(selected ? Color.white : Color.primary)
                    .background(selected ? StudioStyle.startButton : .clear, in: RoundedRectangle(cornerRadius: 9))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }
}

private struct ProfileEditor: View {
    @ObservedObject var model: StreamViewModel
    @State private var name = ""
    @State private var removal: StudioProfile?
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Save your output, audio levels, enabled platforms and current scene selection. Profiles share your existing server addresses and Keychain entries.")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                TextField("New profile name", text: $name).textFieldStyle(.roundedBorder)
                Button("Save Current Settings") { model.saveProfile(named: name); name = "" }
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if model.isEncodingActive {
                Text("Stop streaming, recording and replay before applying a profile.").foregroundStyle(.secondary)
            }
            List(model.profiles) { profile in
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(profile.name).font(.headline)
                        Text("\(profile.quality.resolution) · \(profile.quality.fps) fps · \(profile.encoder.title)")
                        Text(profile.platforms.isEmpty ? "Recording only" : profile.platforms.map(\.displayName).joined(separator: ", "))
                            .foregroundStyle(.secondary)
                    }.font(.caption).padding(.vertical, 5)
                    Spacer()
                    Button("Apply") { model.applyProfile(profile) }.disabled(model.isEncodingActive)
                    Button { removal = profile } label: { Image(systemName: "trash") }.accessibilityLabel("Remove profile")
                }.buttonStyle(.bordered)
            }.listStyle(.inset)
        }
        .confirmationDialog("Remove profile?", isPresented: Binding(get: { removal != nil }, set: { if !$0 { removal = nil } }),
                            presenting: removal) { profile in
            Button("Remove \(profile.name)", role: .destructive) { model.profiles.removeAll { $0.id == profile.id } }
        }
    }
}

private struct ShortcutSettings: View {
    @ObservedObject var model: StreamViewModel
    var body: some View {
        Form {
            Section {
                Toggle("Enable global shortcuts", isOn: $model.shortcutsEnabled)
                Text("These combinations work in other apps and games. The live shortcut starts or stops a broadcast immediately.")
                    .font(.caption).foregroundStyle(.secondary)
                ForEach(model.shortcutConflicts, id: \.self) { Text("Unavailable · " + $0).foregroundStyle(.orange) }
            }
            Section("Hold ⌘ Command + ⌥ Option + ⇧ Shift") {
                ForEach(GlobalShortcuts.bindings.prefix(5), id: \.0) { binding in Text(binding.1) }
                Text("1–9 · Switch scenes in order")
            }
        }.formStyle(.grouped)
    }
}
