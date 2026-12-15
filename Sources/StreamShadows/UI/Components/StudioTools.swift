import SwiftUI
import QuickLook

enum StudioTool: String, CaseIterable, Identifiable {
    case scenes = "Scenes"
    case library = "Library", recording = "Recording"
    var id: Self { self }
    var icon: String {
        switch self {
        case .scenes: "square.stack.3d.up"
        case .library: "film.stack"
        case .recording: "record.circle"
        }
    }
}

struct StudioTools: View {
    @ObservedObject var model: StreamViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("STUDIO").font(.caption.bold()).foregroundStyle(.secondary).tracking(1.3)
                    .padding(.horizontal, 10).padding(.bottom, 10)
                ForEach(StudioTool.allCases) { tool in
                    Button { model.studioTool = tool } label: {
                        Label(tool.rawValue, systemImage: tool.icon)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(9)
                            .background(model.studioTool == tool ? StudioStyle.accent.opacity(0.18) : .clear,
                                        in: RoundedRectangle(cornerRadius: 7))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(model.studioTool == tool ? .isSelected : [])
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction).padding(.leading, 8)
            }
            .padding(14).frame(width: 172).background(StudioStyle.surface)
            Divider()
            VStack(alignment: .leading, spacing: 16) {
                Text(model.studioTool?.rawValue ?? "Studio").font(.title2.bold())
                if let message = model.statusBanner {
                    HStack {
                        Text(message).font(.callout).lineLimit(3).help(message)
                        Spacer()
                        Button(action: model.dismissStatusBanner) { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).accessibilityLabel("Dismiss")
                    }.foregroundStyle(.secondary)
                }
                switch model.studioTool {
                case .scenes: SceneEditor(model: model)
                case .library: LibraryView(model: model)
                case .recording: RecordingToolsView(model: model)
                case nil: EmptyView()
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(22)
        }
        .frame(width: 765, height: 555)
        .background(StudioStyle.canvas)
        .tint(StudioStyle.accent)
    }
}

private struct LibraryView: View {
    @ObservedObject var model: StreamViewModel
    @State private var items: [RecordingItem] = []
    @State private var preview: URL?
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
                                            Button("Open") { NSWorkspace.shared.open(item.url) }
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
    }
}

private struct RecordingToolsView: View {
    @ObservedObject var model: StreamViewModel
    @State private var start = Date.now.addingTimeInterval(300)
    @State private var end = Date.now.addingTimeInterval(3900)
    var body: some View {
        Form {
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
