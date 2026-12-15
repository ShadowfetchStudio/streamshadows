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
                    Text("Exit Focus with ⌘⇧F to see layout changes.").foregroundStyle(.secondary)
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
                    .foregroundStyle(.secondary)
            }
            Section {
                Toggle("Performance mode", isOn: $model.performanceMode)
            } footer: {
                Text("Limits the preview to 12 fps and 640 pixels on the long edge. Output quality stays the same.")
                    .foregroundStyle(.secondary)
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

    var body: some View {
        Form {
            Section {
                Toggle("Review preflight before going live", isOn: $model.reviewBeforeLive)
            } footer: {
                Text(startDescription)
                    .foregroundStyle(.secondary)
            }
            Section {
                Toggle("Ask before ending a broadcast", isOn: $model.confirmBeforeStopping)
            } footer: {
                Text(stopDescription)
                    .foregroundStyle(.secondary)
            }
            Section {
                Toggle("Reconnect automatically", isOn: $model.autoReconnectEnabled)
                    .disabled(model.streamState.isActive)
            } footer: {
                Text(model.autoReconnectEnabled
                     ? "If the connection drops, StreamShadows tries again up to 5 times with growing pauses. After your Mac wakes, it starts counting again."
                     : "If the connection drops, you’ll need to restart the stream.")
                    .foregroundStyle(.secondary)
            }
            Section {
                Toggle("Hide StreamShadows when capturing a display", isOn: $model.excludeSelfFromCapture)
            } footer: {
                Text(model.excludeSelfFromCapture
                     ? "Display capture excludes the studio window."
                     : "The studio window can appear in your stream and recordings.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

struct ShortcutsSettingsPane: View {
    @ObservedObject var model: StreamViewModel

    static let rows: [(String, String)] = [
        ("Go Live or Stop Stream", "⌘⇧L"), ("Start or Stop Recording", "⌘⇧R"),
        ("Pause or Resume Recording", "⌘⇧P"), ("Save Replay", "⌘⇧S"),
        ("Mute or Unmute Microphone", "⌘⇧M"), ("Switch Scene", "⌘1–⌘9"),
        ("Quick Actions", "⌘K"), ("Settings", "⌘,"),
        ("Preflight", "⌘⇧B"), ("Recording Library", "⌘⇧O"),
        ("Show or Hide Inspector", "⌘⌥I"), ("Expand or Collapse Mixer", "⌃⌘M"),
        ("Focus Preview", "⌘⇧F"), ("Preview Guides", "⌘⇧G"),
        ("Save Preview as PNG", "⌘⇧E"), ("Refresh Displays and Windows", "⌘⇧U"),
        ("Full Screen or Single Window", "⌘⇧T"), ("Cycle Display", "⌘⇧D")
    ]

    var globalStreamDescription: String {
        model.reviewBeforeLive
            ? "⌘⌥⇧L opens Preflight before starting. During a broadcast, it stops immediately without confirmation."
            : "⌘⌥⇧L starts or stops a broadcast immediately without confirmation."
    }

    var body: some View {
        Form {
            Section("In StreamShadows") {
                ForEach(Self.rows, id: \.0) { row in
                    LabeledContent(row.0) {
                        Text(row.1).font(.body.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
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
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}
