import SwiftUI

enum StudioTool: String, CaseIterable, Identifiable {
    case preflight = "Preflight", performance = "Performance"
    case scenes = "Scenes", profiles = "Profiles", shortcuts = "Shortcuts"
    case library = "Library", recording = "Recording", updates = "Updates"
    case workspace = "Workspace"
    var id: Self { self }
    var icon: String {
        switch self {
        case .workspace: "gearshape"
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
                Spacer()
                SettingsLink {
                    Label("Settings…", systemImage: "gearshape")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 10).frame(height: 34)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("App settings, shortcuts and updates (⌘,)")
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
                        .keyboardShortcut(.cancelAction).buttonStyle(.borderedProminent).tint(StudioStyle.startButton)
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
                case .workspace: WorkspaceSettings(model: model)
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
        .tint(StudioStyle.accentInk)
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
    @State private var replacement: StudioProfile?
    @State private var rename: StudioProfile?
    @State private var renamed = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Save your scene selection, crop, video quality, audio levels, replay length, and platforms. Profiles share server addresses and Keychain entries.")
                .font(.callout).foregroundStyle(StudioStyle.secondaryInk)
            HStack {
                TextField("New profile name", text: $name).textFieldStyle(.roundedBorder)
                Button("Save Current Settings") { model.saveProfile(named: name); name = "" }
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if model.isEncodingActive {
                Label("Stop streaming, recording and replay before applying a profile.", systemImage: "lock")
                    .foregroundStyle(StudioStyle.secondaryInk)
            }
            if model.profiles.isEmpty {
                ContentUnavailableView("No Profiles Yet", systemImage: "person.crop.rectangle.stack",
                                       description: Text("Name your current setup to reuse it later."))
            } else {
                List(model.profiles) { profile in
                    HStack(spacing: 12) {
                        Image(systemName: profile.quality.portrait ? "rectangle.portrait" : "rectangle")
                            .font(.title3.weight(.medium))
                            .foregroundStyle(StudioStyle.accentInk).frame(width: 38, height: 38)
                            .background(StudioStyle.accent.opacity(0.11), in: RoundedRectangle(cornerRadius: 9))
                        VStack(alignment: .leading, spacing: 4) {
                            Text(profile.name).font(.headline).lineLimit(1).help(profile.name)
                            Text("\(profile.quality.resolution) · \(profile.quality.fps) fps · \(profile.encoder.title)")
                                .lineLimit(1)
                            Text(profile.platforms.isEmpty ? "Recording only" : profile.platforms.map(\.displayName).joined(separator: ", "))
                                .foregroundStyle(StudioStyle.secondaryInk).lineLimit(2)
                        }.font(.callout).padding(.vertical, 8)
                        Spacer(minLength: 4)
                        Button("Apply") { model.applyProfile(profile) }.disabled(model.isEncodingActive)
                        Menu {
                            Button("Rename…") { rename = profile; renamed = profile.name }
                            Button("Replace with Current Settings…") { replacement = profile }
                            Divider()
                            Button("Remove…", role: .destructive) { removal = profile }
                        } label: { Image(systemName: "ellipsis.circle") }
                        .menuStyle(.borderlessButton).fixedSize().accessibilityLabel("Options for \(profile.name)")
                    }.buttonStyle(.bordered)
                }.listStyle(.inset).clipShape(RoundedRectangle(cornerRadius: 12))
            }
        }
        .alert("Rename Profile", isPresented: Binding(get: { rename != nil }, set: { if !$0 { rename = nil } }),
               presenting: rename) { profile in
            TextField("Profile name", text: $renamed)
            Button("Save") { model.renameProfile(profile.id, to: renamed) }
                .disabled(renamed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Replace saved settings?", isPresented: Binding(get: { replacement != nil }, set: { if !$0 { replacement = nil } }),
                            presenting: replacement) { profile in
            Button("Replace \(profile.name)", role: .destructive) { model.saveProfile(named: profile.name, replacing: profile.id) }
        }
        .confirmationDialog("Remove profile?", isPresented: Binding(get: { removal != nil }, set: { if !$0 { removal = nil } }),
                            presenting: removal) { profile in
            Button("Remove \(profile.name)", role: .destructive) { model.profiles.removeAll { $0.id == profile.id } }
        }
    }
}

struct ShortcutSettings: View {
    @ObservedObject var model: StreamViewModel
    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                StudioSection(title: "In StreamShadows", icon: "keyboard") {
                    Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
                        shortcutRow("Quick Actions", "⌘K", "Workspace Settings", "⌘,")
                        shortcutRow("Preflight", "⌘⇧B", "Library", "⌘⇧O")
                        shortcutRow("Toggle Inspector", "⌘⌥I", "Toggle Mixer", "⌃⌘M")
                        shortcutRow("Focus Preview", "⌘⇧F", "Show Guides", "⌘⇧G")
                        shortcutRow("Save Preview", "⌘⇧E", "Save Replay", "⌘⇧S")
                        shortcutRow("Toggle Recording", "⌘⇧R", "Pause or Resume", "⌘⇧P")
                        shortcutRow("Toggle Stream", "⌘⇧L", "Mute or Unmute Mic", "⌘⇧M")
                        shortcutRow("Switch Scene", "⌘1–9", "Refresh Sources", "⌘⇧U")
                        shortcutRow("Switch Target", "⌘⇧T", "Cycle Display", "⌘⇧D")
                    }
                }
                StudioSection(title: "Global Shortcuts", icon: "globe") {
                    Toggle("Enable in other apps and games", isOn: $model.shortcutsEnabled)
                        .toggleStyle(.switch)
                    Text("Hold ⌘ Command + ⌥ Option + ⇧ Shift. Use R to record, P to pause, S to save replay, M to mute, L to stream, and 1–9 for scenes.")
                        .font(.callout).foregroundStyle(StudioStyle.secondaryInk)
                    Text(model.reviewBeforeLive ? "The stream shortcut opens Preflight before starting. It stops an active stream immediately." :
                            "The stream shortcut starts or stops a broadcast immediately.")
                        .font(.callout.weight(.medium)).foregroundStyle(StudioStyle.warningInk)
                    ForEach(model.shortcutConflicts, id: \.self) { Text("Unavailable · " + $0).foregroundStyle(StudioStyle.dangerInk) }
                }
            }
        }.scrollBounceBehavior(.basedOnSize)
    }

    private func shortcutRow(_ first: String, _ a: String, _ second: String, _ b: String) -> some View {
        GridRow {
            Text(first).frame(maxWidth: .infinity, alignment: .leading)
            KeyCap(text: a).accessibilityHidden(false)
            Text(second).frame(maxWidth: .infinity, alignment: .leading)
            KeyCap(text: b).accessibilityHidden(false)
        }.font(.callout)
    }
}
