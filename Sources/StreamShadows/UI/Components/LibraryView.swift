import SwiftUI
import QuickLook

/// Both the row menu and the context menu share this ordered set of actions.
enum LibraryAction: Hashable {
    case preview, open, rename, copyPath, reveal, trash

    static func actions(for item: RecordingItem) -> [Self] {
        item.partial ? [.reveal, .trash] : [.preview, .open, .rename, .copyPath, .reveal, .trash]
    }
}

enum LibraryIssue {
    case scan(String), action(String)

    var message: String {
        switch self { case .scan(let text), .action(let text): text }
    }

    var canDismiss: Bool {
        if case .scan = self { return false }
        return true
    }
}

struct LibraryView: View {
    @ObservedObject var model: StreamViewModel
    @State private var items: [RecordingItem] = []
    @State private var preview: URL?
    @State private var rename: RecordingItem?
    @State private var filename = ""
    @State private var filter = LibraryFilter()
    @State private var results = LibraryResults()
    @State private var selection: URL?
    @State private var scanRevision = 0
    @State private var index: LibraryIndex?
    @State private var indexedSort: Sort?
    private struct Sort: Equatable {
        let order: LibraryFilter.Order
        let revision: Int
    }
    private struct Query: Equatable {
        let filter: LibraryFilter
        let revision: Int
    }
    @State private var error: LibraryIssue?
    @State private var refresh = 0
    @State private var loading = true
    @State private var trashing: RecordingItem?

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack {
                StudioSearchField(prompt: "Search by name or format", label: "Search Library", query: $filter.query)
                Button(action: model.openRecordingsFolder) { Label("Open Folder", systemImage: "folder") }
                    .help(model.recordingDirectoryPath)
                StudioIconButton(title: "Refresh Library", symbol: "arrow.clockwise") { refresh += 1 }
                    .disabled(loading)
            }
            HStack {
                Picker("Show", selection: $filter.kind) {
                    ForEach(LibraryFilter.Kind.allCases) { kind in Text(kind.rawValue).tag(kind) }
                }.pickerStyle(.segmented).labelsHidden()
                    .accessibilityLabel("Filter recordings by type")
                    .help("Replays are identified by their original Replay_StreamShadows_ filename prefix.")
                Spacer()
                Picker("Sort by", selection: $filter.order) {
                    ForEach(LibraryFilter.Order.allCases) { sort in Text(sort.rawValue).tag(sort) }
                }.labelsHidden().fixedSize().accessibilityLabel("Sort by")
            }
            if model.recovering {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Recovering a copy… The original is not changed.").font(.callout)
                    Spacer()
                    Button("Cancel Recovery", action: model.cancelRecovery).controlSize(.small)
                }
            }
            if !loading && !model.recovering && model.detectedFFmpegPath == nil,
               let partial = results.visible.first, partial.partial,
               let issue = model.recoveryRestriction(for: partial) {
                Label(issue, systemImage: "info.circle")
                    .font(.callout).foregroundStyle(StudioStyle.warningInk)
            }
            if let error {
                HStack(alignment: .top) {
                    Label(error.message, systemImage: "exclamationmark.circle.fill")
                        .foregroundStyle(StudioStyle.dangerInk).textSelection(.enabled)
                    Spacer()
                    if error.canDismiss {
                        Button { self.error = nil } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).accessibilityLabel("Dismiss Library error")
                    }
                }
            }
            if loading {
                ProgressView()
                    .accessibilityLabel("Loading recordings")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            else if error?.canDismiss == false {
                ContentUnavailableView("Couldn’t Load Recordings", systemImage: "folder.badge.questionmark",
                                       description: Text("Check folder access, then refresh the Library."))
            } else if items.isEmpty {
                ContentUnavailableView("No Recordings Yet", systemImage: "film.stack",
                                       description: Text("MP4, MKV and MOV files in your recording folder appear here."))
            } else if results.visible.isEmpty {
                ContentUnavailableView {
                    Label("No Matching Files", systemImage: "magnifyingglass")
                } description: {
                    Text("Try another name or show all recordings.")
                } actions: {
                    Button("Clear Filters") { filter = LibraryFilter() }
                }
            } else {
                fileList
            }
            HStack {
                Label(model.recordingsFolder.lastPathComponent, systemImage: "folder")
                    .lineLimit(1).truncationMode(.middle).help(model.recordingDirectoryPath)
                Spacer()
                if !loading {
                    if results.item(selection)?.partial == false {
                        Text("Space to preview · Return to rename").lineLimit(1).fixedSize()
                        Spacer()
                    }
                    Text("\(results.countLabel) · \(LocalRecorder.formatByteCount(results.totalBytes))")
                        .monospacedDigit().fixedSize()
                }
            }.font(.callout).foregroundStyle(StudioStyle.secondaryInk)
        }
        .task(id: refresh) {
            loading = true
            do {
                let list = try await model.libraryItems()
                guard !Task.isCancelled else { return }
                items = list
                error = nil
            } catch {
                guard !Task.isCancelled else { return }
                items = []
                self.error = .scan(error.localizedDescription)
            }
            scanRevision += 1
        }
        .task(id: Query(filter: filter, revision: scanRevision)) {
            guard scanRevision > 0 else { return }
            let search = filter, source = items
            let sort = Sort(order: search.order, revision: scanRevision)
            let cached = sort == indexedSort ? index : nil
            let (sorted, next) = await Task.detached(priority: .userInitiated) {
                let sorted = cached ?? LibraryIndex(source, order: search.order)
                return (sorted, LibraryResults(index: sorted, filter: search))
            }.value
            guard !Task.isCancelled else { return }
            if cached == nil {
                index = sorted
                indexedSort = sort
            }
            results = next
            if next.item(selection) == nil { selection = nil }
            if next.item(preview)?.partial != false { preview = nil }
            loading = false
        }
        .onChange(of: model.lastRecordingURL) { refresh += 1 }
        .onChange(of: model.recordingDirectoryPath) { refresh += 1 }
        .confirmationDialog(trashing.map { "Move “\($0.title)” to the Trash?" } ?? "",
                            isPresented: Binding(get: { trashing != nil }, set: { if !$0 { trashing = nil } }),
                            presenting: trashing) { item in
            Button("Move to Trash", role: .destructive) {
                Task {
                    do {
                        try await model.trashRecording(item)
                        model.statusBanner = "Moved \(item.title) to the Trash."
                        refresh += 1
                    } catch { self.error = .action("Could not move \(item.title) to the Trash. \(error.localizedDescription)") }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { item in
            Text(item.partial
                 ? "This interrupted take can no longer be recovered from the Library. You can still restore it from the Trash."
                 : "\(LocalRecorder.formatByteCount(item.size)) will move to the Trash. You can restore it from there.")
        }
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
                    } catch { self.error = .action(error.localizedDescription) }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { item in
            if item.isReplay {
                Text("Keep the Replay_StreamShadows_ prefix to keep this file in the Replays filter.")
            }
        }
    }

    private var fileList: some View {
        List(results.visible, selection: $selection) { item in
            if item.partial {
                itemRow(item)
            } else {
                itemRow(item).draggable(item.url)
            }
        }
        .listStyle(.inset).clipShape(RoundedRectangle(cornerRadius: 12))
        .onDeleteCommand {
            guard let item = results.item(selection) else { return }
            if let issue = model.trashRestriction(for: item) { error = .action(issue) }
            else { trashing = item }
        }
        .contextMenu(forSelectionType: URL.self) { urls in
            if let item = results.item(urls.first) { fileActions(item) }
        } primaryAction: { urls in
            if let item = results.item(urls.first), !item.partial { preview = item.url }
        }
        .onKeyPress(.return) {
            guard let item = results.item(selection), !item.partial else { return .ignored }
            beginRename(item)
            return .handled
        }
        .onKeyPress(.space) {
            guard let item = results.item(selection), !item.partial else { return .ignored }
            preview = preview == item.url ? nil : item.url
            return .handled
        }
        .quickLookPreview($preview, in: results.previewURLs)
    }

    private func beginRename(_ item: RecordingItem) {
        filename = item.url.deletingPathExtension().lastPathComponent
        rename = item
    }

    @ViewBuilder
    private func fileActions(_ item: RecordingItem) -> some View {
        ForEach(LibraryAction.actions(for: item), id: \.self) { action in
            switch action {
            case .preview:
                Button("Quick Look") { preview = item.url }
            case .open:
                Button("Open") { NSWorkspace.shared.open(item.url) }
            case .rename:
                Button("Rename…") { beginRename(item) }
            case .copyPath:
                Button("Copy File Path") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(item.url.path, forType: .string)
                }
            case .reveal:
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
            case .trash:
                let issue = model.trashRestriction(for: item)
                Divider()
                Button("Move to Trash…", role: .destructive) { trashing = item }
                    .disabled(issue != nil)
                    .help(issue ?? "Move this take to the Trash after confirmation")
            }
        }
    }

    private func itemRow(_ item: RecordingItem) -> some View {
        HStack(spacing: 10) {
            let symbol = item.partial ? "exclamationmark.triangle" : item.isReplay ? "gobackward" : "film"
            let ink = item.partial ? StudioStyle.warningInk : item.isReplay ? StudioStyle.healthyInk : StudioStyle.accentInk
            Image(systemName: symbol).font(.title3)
                .foregroundStyle(ink).frame(width: 36, height: 36)
                .background(ink.opacity(0.1), in: RoundedRectangle(cornerRadius: 9))
                .accessibilityLabel(item.partial ? "Interrupted" : item.isReplay ? "Replay" : "Recording")
            VStack(alignment: .leading, spacing: 4) {
                Text(item.title).font(.body.weight(.medium)).lineLimit(1).truncationMode(.middle)
                    .help(item.title)
                Text("\(item.date.formatted(date: .abbreviated, time: .shortened)) · \(LocalRecorder.formatByteCount(item.size))")
                    .font(.callout).foregroundStyle(StudioStyle.secondaryInk)
            }
            Spacer(minLength: 4)
            if item.partial {
                let issue = model.recoveryRestriction(for: item)
                Button("Recover Copy") {
                    Task { await model.recoverRecording(item); refresh += 1 }
                }
                .disabled(issue != nil)
                .accessibilityLabel("Recover copy of \(item.title)")
                .help(issue ?? "Attempt to repair a copy and keep the original file")
            } else {
                Button("Preview") { preview = item.url }
                    .accessibilityLabel("Preview \(item.title)")
            }
            Menu { fileActions(item) } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("Options for \(item.title)")
            Button { NSWorkspace.shared.activateFileViewerSelecting([item.url]) } label: {
                Image(systemName: "folder")
            }.help("Reveal in Finder").accessibilityLabel("Reveal \(item.title) in Finder")
        }.buttonStyle(.bordered).controlSize(.small).padding(.vertical, 6)
    }
}
