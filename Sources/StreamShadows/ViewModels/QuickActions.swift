import Foundation

enum OutputSection: String, CaseIterable {
    case top, video, recording, appearance, engine, logs
}

/// Only deliberate local commands appear here. Typing a query, pressing Return on
/// an empty result, and selecting a setup page can never start a live broadcast.
struct QuickAction: Identifiable, Equatable {
    enum Action: Hashable {
        case tool(StudioTool), inspector(InspectorTab), output(OutputSection), scene(String)
        case guides, guide(PreviewGuide), focus, mixer, sidebar, pause, snapshot, saveReplay, resetLayout
    }
    var id: Action
    var title: String
    var symbol: String
    var group = "Studio"
    var shortcut: String?
    var keywords = ""

    // Multi-word, order-independent search. Never index device names, server URLs,
    // paths, stream keys, layer contents or log text.
    static func matches(_ query: String, in actions: [QuickAction]) -> [QuickAction] {
        let terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !terms.isEmpty else { return actions }
        return actions.filter { item in
            let searchable = [item.title, item.group, item.keywords, item.shortcut ?? ""].joined(separator: " ")
            return terms.allSatisfy { searchable.localizedStandardContains($0) }
        }
    }
}

extension StudioTool {
    var searchTerms: String {
        switch self {
        case .workspace: "settings preferences layout review before live"
        case .preflight: "test encoder ready start stream go live check setup"
        case .performance: "speed diagnostics metrics dropped frames render timing"
        case .scenes: "edit rename reorder overlay layers text image browser widgets title slate"
        case .profiles: "presets apply settings save"
        case .shortcuts: "keyboard global hotkeys"
        case .library: "recordings movies quick look recover rename finder clips"
        case .recording: "replay schedule disk space storage buffer recording tools"
        case .updates: "download release version github"
        }
    }

    var shortcut: String? {
        switch self {
        case .preflight: "⌘⇧B"
        case .workspace: "⌘,"
        case .library: "⌘⇧O"
        default: nil
        }
    }
}

extension StreamViewModel {
    var quickActions: [QuickAction] {
        var items = StudioTool.allCases.map { tool in
            QuickAction(id: .tool(tool), title: tool.rawValue, symbol: tool.icon,
                        shortcut: tool.shortcut, keywords: tool.searchTerms)
        }
        items += InspectorTab.allCases.map { tab in
            let keywords: String
            switch tab {
            case .sources: keywords = "screen display window camera microphone permissions capture"
            case .destinations: keywords = "server platform key route youtube twitch kick rtmp"
            case .output: keywords = "network uplink diagnostic connection latency"
            }
            return QuickAction(id: .inspector(tab), title: tab.rawValue, symbol: tab.symbol,
                               group: "Inspector", keywords: keywords)
        }
        items += [
            QuickAction(id: .output(.video), title: "Video Quality", symbol: "tv", group: "Output",
                        keywords: "portrait landscape format resolution preset fps bitrate stream encoder"),
            QuickAction(id: .output(.recording), title: "Recording Settings", symbol: "record.circle", group: "Output",
                        keywords: "mp4 mkv mov directory folder format countdown track"),
            QuickAction(id: .output(.appearance), title: "Appearance", symbol: "circle.lefthalf.filled", group: "Output",
                        keywords: "theme light dark system"),
            QuickAction(id: .output(.engine), title: "FFmpeg Engine", symbol: "cpu", group: "Output",
                        keywords: "path binary custom install"),
            QuickAction(id: .output(.logs), title: "Stream Logs", symbol: "list.bullet.rectangle", group: "Output",
                        keywords: "diagnostics debug"),
            QuickAction(id: .focus, title: isFocusPreview ? "Exit Focus" : "Focus Preview", symbol: "viewfinder",
                        group: "Workspace", shortcut: "⌘⇧F", keywords: "full screen"),
            QuickAction(id: .sidebar, title: inspectorVisible ? "Hide Inspector" : "Show Inspector", symbol: "sidebar.right",
                        group: "Workspace", shortcut: "⌘⌥I"),
            QuickAction(id: .mixer, title: mixerCollapsed || isFocusPreview ? "Expand Mixer" : "Collapse Mixer",
                        symbol: "slider.horizontal.3", group: "Workspace", shortcut: "⌃⌘M", keywords: "audio"),
            QuickAction(id: .resetLayout, title: "Reset Workspace Layout", symbol: "rectangle.3.group",
                        group: "Workspace", keywords: "restore panels default"),
            QuickAction(id: .pause, title: isPreviewManuallyPaused ? "Resume Preview" : "Pause Preview",
                        symbol: isPreviewManuallyPaused ? "play" : "pause", group: "Preview"),
            QuickAction(id: .snapshot, title: "Save Preview as PNG…", symbol: "camera",
                        group: "Preview", shortcut: "⌘⇧E", keywords: "picture photo frame export snapshot screenshot"),
            QuickAction(id: .guides, title: guidesVisible ? "Hide Guides" : "Show Guides",
                        symbol: "grid", group: "Preview", shortcut: "⌘⇧G")
        ]
        items += PreviewGuide.allCases.map { guide in
            QuickAction(id: .guide(guide), title: (visibleGuides.contains(guide) ? "Hide " : "Show ") + guide.title,
                        symbol: guide.symbol, group: "Preview", keywords: "composition guides grid")
        }
        if replayActive && !replaySaving && !replayStopping {
            items.append(QuickAction(id: .saveReplay, title: "Save Replay", symbol: "gobackward",
                                     group: "Recording", shortcut: "⌘⇧S"))
        }
        items += scenes.enumerated().map { index, scene in
            QuickAction(id: .scene(scene.id), title: scene.name, symbol: scene.symbolName,
                        group: "Switch Scene", shortcut: index < 9 ? "⌘\(index + 1)" : nil,
                        keywords: scene.sourceMode.title)
        }
        return items
    }

    func runQuickAction(_ action: QuickAction.Action) {
        showsCommands = false
        guard !shuttingDown else { return }
        switch action {
        case .tool(let tool): studioTool = tool
        case .inspector(let tab): openInspector(tab)
        case .output(let section): openOutput(section)
        case .scene(let id):
            guard let scene = scenes.first(where: { $0.id == id }) else { return }
            applyScene(scene)
        case .focus: isFocusPreview.toggle()
        case .mixer: toggleMixer()
        case .sidebar: toggleInspector()
        case .resetLayout:
            isFocusPreview = false
            mixerCollapsed = false
            guidesVisible = false
            openInspector(.sources)
        case .pause: togglePreviewPaused()
        case .guides: guidesVisible.toggle()
        case .guide(let guide): toggleGuide(guide)
        case .snapshot: exportPreview()
        case .saveReplay: saveReplay()
        }
    }
}
