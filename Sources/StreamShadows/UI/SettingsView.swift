import SwiftUI

enum SettingsTab: String, CaseIterable, Identifiable {
    case general, broadcast, shortcuts, updates
    var id: Self { self }
    var title: String {
        switch self {
        case .general: "General"
        case .broadcast: "Broadcast"
        case .shortcuts: "Shortcuts"
        case .updates: "Updates"
        }
    }
    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .broadcast: "dot.radiowaves.left.and.right"
        case .shortcuts: "keyboard"
        case .updates: "arrow.down.circle"
        }
    }

    /// The Studio tools that used to live in the studio sheet now open here.
    init?(tool: StudioTool) {
        switch tool {
        case .workspace: self = .general
        case .shortcuts: self = .shortcuts
        case .updates: self = .updates
        default: return nil
        }
    }
}

/// The app's Settings window (⌘,). Per-session controls stay in the inspector.
struct SettingsView: View {
    @ObservedObject var model: StreamViewModel

    var body: some View {
        TabView(selection: $model.settingsTab) {
            ForEach(SettingsTab.allCases) { tab in
                SettingsPane(model: model, tab: tab)
                    .tabItem { Label(tab.title, systemImage: tab.symbol) }
                    .tag(tab)
            }
        }
        .frame(width: 560)
        .frame(minHeight: 420)
        .preferredColorScheme(model.studioAppearance.colorScheme)
    }

}

struct SettingsPane: View {
    @ObservedObject var model: StreamViewModel
    let tab: SettingsTab

    var body: some View {
        switch tab {
        case .general: GeneralSettingsPane(model: model)
        case .broadcast: BroadcastSettingsPane(model: model)
        case .shortcuts: ShortcutsSettingsPane(model: model)
        case .updates: UpdateSettings(updater: model.updater)
        }
    }
}

struct GeneralSettingsPane: View {
    @ObservedObject var model: StreamViewModel

    var body: some View {
        Form {
            Section("Appearance") {
                Picker("Appearance", selection: $model.studioAppearance) {
                    ForEach(StudioAppearance.allCases) { item in Text(item.title).tag(item) }
                }
                .pickerStyle(.segmented)
            }
            Section {
                Toggle("Show inspector", isOn: Binding(get: { !model.inspectorHidden }, set: { model.inspectorHidden = !$0 }))
                Toggle("Compact audio mixer", isOn: $model.mixerCollapsed)
                LabeledContent("Layout") {
                    Button("Reset Layout") { model.runQuickAction(.resetLayout) }
                }
            } header: {
                Text("Studio Window")
            } footer: {
                if model.isFocusPreview {
                    Text("Exit Focus with ⌘⇧F to see layout changes.").foregroundStyle(StudioStyle.secondaryInk)
                }
            }
            Section {
                Toggle("Show framing guides", isOn: $model.guidesVisible)
                ForEach(PreviewGuide.allCases) { guide in
                    Toggle(isOn: Binding(get: { model.visibleGuides.contains(guide) }, set: { _ in model.toggleGuide(guide) })) {
                        Label(guide.title, systemImage: guide.symbol)
                    }
                }
            } header: {
                Text("Preview")
            } footer: {
                Text("Guides appear only in the preview. They never reach your video or snapshots. ⌘⇧G toggles them.")
                    .foregroundStyle(StudioStyle.secondaryInk)
            }
            Section {
                Toggle("Performance mode", isOn: $model.performanceMode)
            } footer: {
                Text("Limits the preview to 12 fps and 640 pixels on the long edge. Output quality stays the same.")
                    .foregroundStyle(StudioStyle.secondaryInk)
            }
        }
        .formStyle(.grouped)
    }
}

struct BroadcastSettingsPane: View {
    @ObservedObject var model: StreamViewModel

    var startDescription: String {
        model.reviewBeforeLive
            ? "Buttons and shortcuts open Preflight for review. Choose Go Live there to start broadcasting."
            : "When setup is ready, Go Live and stream shortcuts start broadcasting immediately."
    }

    var stopDescription: String {
        guard model.confirmBeforeStopping else {
            return "Stop Stream and stream shortcuts end the broadcast immediately."
        }
        return "After \(Int(StreamViewModel.stopConfirmationThreshold)) seconds live, stopping in the app asks for confirmation. The global shortcut always stops immediately. Canceling a start or reconnect skips confirmation."
    }

    var reconnectDescription: String {
        guard model.autoReconnectEnabled else { return "If the connection drops, you’ll need to restart the stream." }
        let limit = model.reconnectWindow == .untilStopped
            ? "until you stop the stream"
            : "for \(model.reconnectWindow.title)"
        return "If the connection drops, StreamShadows retries every few seconds \(limit). A destination that drops keeps retrying on its own every 15 seconds while the others keep streaming. Local recording continues throughout. After your Mac wakes, the time starts again."
    }

    var body: some View {
        Form {
            Section {
                Toggle("Review preflight before going live", isOn: $model.reviewBeforeLive)
            } footer: {
                Text(startDescription)
                    .foregroundStyle(StudioStyle.secondaryInk)
            }
            Section {
                Toggle("Ask before ending a broadcast", isOn: $model.confirmBeforeStopping)
            } footer: {
                Text(stopDescription)
                    .foregroundStyle(StudioStyle.secondaryInk)
            }
            Section {
                Toggle("Reconnect automatically", isOn: $model.autoReconnectEnabled)
                    .disabled(model.streamState.isActive)
                Picker("Keep trying for", selection: $model.reconnectWindow) {
                    ForEach(ReconnectWindow.allCases) { Text($0.title).tag($0) }
                }
                .disabled(!model.autoReconnectEnabled || model.streamState.isActive)
            } footer: {
                Text(reconnectDescription)
                    .foregroundStyle(StudioStyle.secondaryInk)
            }
            Section {
                Toggle("Play a sound when something goes wrong", isOn: $model.alertSoundEnabled)
            } footer: {
                Text("StreamShadows sends a notification when the stream drops, reconnects or ends, when a destination drops, and when a recording stops on its own. Choose how they appear in System Settings › Notifications.")
                    .foregroundStyle(StudioStyle.secondaryInk)
            }
            Section {
                Toggle("Hide StreamShadows when capturing a display", isOn: $model.excludeSelfFromCapture)
            } footer: {
                Text(model.excludeSelfFromCapture
                     ? "Display capture excludes the studio window."
                     : "The studio window can appear in your stream and recordings.")
                    .foregroundStyle(StudioStyle.secondaryInk)
            }
        }
        .formStyle(.grouped)
    }
}

struct ShortcutsSettingsPane: View {
    @ObservedObject var model: StreamViewModel

    @State private var query = ""

    struct ShortcutGroup: Identifiable {
        var id: String
        let rows: [(String, String)]
    }

    private static let groups = [
        ShortcutGroup(id: "Broadcast and recording", rows: [
            ("Go Live or Stop Stream", "⌘⇧L"), ("Preflight", "⌘⇧B"),
            ("Start or Stop Recording", "⌘⇧R"), ("Pause or Resume Recording", "⌘⇧P"),
            ("Save Replay", "⌘⇧S"), ("Mute or Unmute Microphone", "⌘⇧M")
        ]),
        ShortcutGroup(id: "Studio", rows: [
            ("Quick Actions", "⌘K"), ("Settings", "⌘,"), ("Recording Library", "⌘⇧O"),
            ("Switch Scene", "⌘1–⌘9"), ("Show or Hide Inspector", "⌘⌥I"),
            ("Expand or Collapse Mixer", "⌃⌘M")
        ]),
        ShortcutGroup(id: "Preview and capture", rows: [
            ("Focus Preview", "⌘⇧F"), ("Preview Guides", "⌘⇧G"),
            ("Save Preview as PNG", "⌘⇧E"), ("Refresh Displays and Windows", "⌘⇧U"),
            ("Full Screen or Single Window", "⌘⇧T"), ("Cycle Display", "⌘⇧D")
        ]),
        ShortcutGroup(id: "In the Library list", rows: [
            ("Search Library", "⌘F"), ("Quick Look", "Space"), ("Rename", "Return")
        ])
    ]

    static func matching(_ query: String) -> [ShortcutGroup] {
        let terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !terms.isEmpty else { return groups }
        return groups.compactMap { group in
            let matches = group.rows.filter { row in
                let text = "\(group.id) \(row.0) \(row.1)"
                return terms.allSatisfy { text.localizedStandardContains($0) }
            }
            return matches.isEmpty ? nil : ShortcutGroup(id: group.id, rows: matches)
        }
    }

    var globalStreamDescription: String {
        model.reviewBeforeLive
            ? "⌘⌥⇧L opens Preflight before starting. During a broadcast, it stops immediately without confirmation."
            : "⌘⌥⇧L starts or stops a broadcast immediately without confirmation."
    }

    var body: some View {
        let results = Self.matching(query)
        VStack(spacing: 0) {
            StudioSearchField(prompt: "Find an in-app shortcut", label: "Search shortcuts", query: $query)
                .padding(.horizontal, 20).padding(.top, 12)
                .background(StudioStyle.canvas)
            Form {
                if results.isEmpty {
                    ContentUnavailableView.search(text: query)
                }
                ForEach(results) { section in
                    Section(section.id) {
                        ForEach(section.rows, id: \.0) { row in
                            LabeledContent(row.0) {
                                KeyCap(text: row.1)
                            }
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(row.0)
                            .accessibilityValue(row.1)
                        }
                    }
                }
                Section {
                    Toggle("Enable global shortcuts", isOn: $model.shortcutsEnabled)
                    ForEach(model.shortcutConflicts, id: \.self) { conflict in
                        Label("Unavailable: \(conflict)", systemImage: "exclamationmark.triangle")
                            .foregroundStyle(StudioStyle.dangerInk)
                    }
                } header: {
                    Text("In Other Apps and Games")
                } footer: {
                    Text("Hold ⌘ Command, ⌥ Option and ⇧ Shift, then press R to record, P to pause, S to save a replay, M to mute, or 1–9 for scenes. " + globalStreamDescription)
                        .foregroundStyle(StudioStyle.secondaryInk)
                }
            }
            .formStyle(.grouped)
        }
    }
}
