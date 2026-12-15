import SwiftUI
import QuickLook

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

private struct LibraryView: View {
    @ObservedObject var model: StreamViewModel
    @State private var items: [RecordingItem] = []
    @State private var preview: URL?
    @State private var rename: RecordingItem?
    @State private var filename = ""
    @State private var search = ""
    @State private var error: String?
    @State private var refresh = 0
    @State private var loading = true

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                TextField("Filter recordings", text: $search)
                Button("Open Folder", action: model.openRecordingsFolder)
                Button { refresh += 1 } label: { Image(systemName: "arrow.clockwise") }.help("Refresh library")
            }
            Text(model.recordingDirectoryPath).font(.caption).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
            if model.recovering { ProgressView("Recovering a copy…").controlSize(.small) }
            if let error { Text(error).foregroundStyle(.secondary) }
            if loading { ProgressView() }
            else if items.isEmpty {
                ContentUnavailableView("No recordings yet", systemImage: "film.stack",
                                       description: Text("MP4, MKV and MOV files in your recording folder appear here."))
            } else {
                List {
                    ForEach([true, false], id: \.self) { partial in
                        let rows = items.filter { $0.partial == partial && (search.isEmpty || $0.title.localizedCaseInsensitiveContains(search)) }
                        if !rows.isEmpty {
                            Section(partial ? "Recover recordings · originals are kept" : "Recordings") {
                                ForEach(rows) { item in
                                    HStack {
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(item.title).lineLimit(1).truncationMode(.middle)
                                            Text("\(item.date.formatted()) · \(LocalRecorder.formatByteCount(item.size))")
                                                .font(.caption).foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        if item.partial {
                                            Button("Recover Copy") {
                                                Task { await model.recoverRecording(item); refresh += 1 }
                                            }.disabled(model.recovering || model.detectedFFmpegPath == nil)
                                        } else {
                                            Button("Preview") { preview = item.url }
                                            Menu {
                                                Button("Open") { NSWorkspace.shared.open(item.url) }
                                                Button("Rename…") {
                                                    filename = item.url.deletingPathExtension().lastPathComponent
                                                    rename = item
                                                }
                                            } label: { Image(systemName: "ellipsis.circle") }
                                            .menuStyle(.borderlessButton).fixedSize().accessibilityLabel("Recording options")
                                        }
                                        Button { NSWorkspace.shared.activateFileViewerSelecting([item.url]) } label: {
                                            Image(systemName: "folder")
                                        }.help("Reveal in Finder")
                                    }.buttonStyle(.bordered).controlSize(.small).padding(.vertical, 4)
                                }
                            }
                        }
                    }
                }.listStyle(.inset).quickLookPreview($preview)
            }
        }
        .task(id: refresh) {
            do {
                items = try await model.libraryItems()
                error = nil
            } catch { self.error = error.localizedDescription }
            loading = false
        }
        .onChange(of: model.lastRecordingURL) { refresh += 1 }
        .alert("Rename recording", isPresented: Binding(get: { rename != nil }, set: { if !$0 { rename = nil } }),
               presenting: rename) { item in
            TextField("Filename without extension", text: $filename)
            Button("Rename") {
                let name = filename
                Task {
                    do {
                        let result = try await Task.detached(priority: .utility) {
                            try RecordingLibrary.rename(item, to: name)
                        }.value
                        if item.url == model.lastRecordingURL { model.lastRecordingURL = result }
                        refresh += 1
                    } catch { self.error = error.localizedDescription }
                }
            }
            Button("Cancel", role: .cancel) {}
        }
    }
}

private struct RecordingToolsView: View {
    @ObservedObject var model: StreamViewModel
    @State private var start = Date.now.addingTimeInterval(300)
    @State private var end = Date.now.addingTimeInterval(3900)
    var body: some View {
        Form {
            Section("Instant replay") {
                Picker("Length", selection: $model.replaySeconds) {
                    ForEach([30, 60, 90, 120], id: \.self) { Text("\($0) seconds").tag($0) }
                }.disabled(model.replayActive)
                HStack {
                    Button(model.replayActive ? "Stop Buffer" : "Start Buffer", action: model.toggleReplay)
                        .disabled(model.replayStopping || (!model.replayActive && model.detectedFFmpegPath == nil))
                    Button(model.replaySaving ? "Saving…" : "Save Replay", action: model.saveReplay)
                        .disabled(!model.replayActive || model.replaySaving || model.replayStopping)
                }
                if model.replayActive {
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        let seconds = model.replayBufferedSeconds
                        ProgressView(value: Double(min(seconds, model.replaySeconds)), total: Double(model.replaySeconds)) {
                            Text("\(seconds) seconds buffered").font(.caption.monospacedDigit())
                        }
                    }
                }
                Text("Keeps recent mixed video and audio in memory with a separate encoder. Save a clip as MP4 in your recording folder with ⌘⇧S.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Storage") {
                Stepper("Warn below \(model.lowStorageGB) GB", value: $model.lowStorageGB, in: 1...100)
                Text("Recording stops automatically before space runs out. Streaming continues.")
                    .font(.caption).foregroundStyle(.secondary)
                if !model.recordingCapacity.isEmpty { Text(model.recordingCapacity).monospacedDigit() }
            }
            Section("One-time schedule") {
                if let schedule = model.schedule {
                    LabeledContent(schedule.running ? "Started" : "Starts", value: schedule.start.formatted())
                    LabeledContent("Ends", value: schedule.end.formatted())
                    Button(schedule.running ? "Cancel Automatic Stop" : "Cancel Schedule", action: model.cancelSchedule)
                } else {
                    DatePicker("Start", selection: $start)
                    DatePicker("End", selection: $end)
                    Text("Leave StreamShadows open. Uses your current sources and default folder at start time. Skips the save dialog and countdown.")
                        .font(.caption).foregroundStyle(.secondary)
                    Button("Schedule Recording") { model.armSchedule(start: start, end: end) }
                        .disabled(start <= Date() || end <= start || model.detectedFFmpegPath == nil)
                }
            }
        }.formStyle(.grouped)
    }
}
