import SwiftUI
import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var viewModel: StreamViewModel?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // Closing the window must leave scheduled recordings and repairs running.
        guard let vm = viewModel else { return true }
        return !vm.isEncodingActive && vm.schedule == nil && !vm.recovering
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let vm = viewModel else { return .terminateNow }

        if vm.shuttingDown { return .terminateLater }
        if vm.isEncodingActive || vm.schedule != nil || vm.recovering {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "Stop Active Broadcast / Recording?"
            alert.informativeText = "Quitting ends the broadcast, stops the replay buffer, cancels schedules and any recovery in progress, and waits for recordings to finish saving. Originals are never changed."
            alert.addButton(withTitle: "Stop & Quit")
            alert.addButton(withTitle: "Cancel")

            let response = alert.runModal()
            if response != .alertFirstButtonReturn {
                return .terminateCancel
            }
        }

        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 390, height: 170),
                            styleMask: [.titled], backing: .buffered, defer: false)
        panel.title = "StreamShadows"
        panel.contentView = NSHostingView(rootView: FinalizingView(model: vm))
        if vm.recordingState.isActive || vm.recovering || vm.replaySaving {
            panel.center()
            panel.makeKeyAndOrderFront(nil)
        }
        Task { @MainActor in
            await vm.shutdown()
            panel.orderOut(nil)
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

struct FinalizingView: View {
    @ObservedObject var model: StreamViewModel
    @State private var allowSkip = false
    @State private var confirm = false

    var body: some View {
        VStack(spacing: 12) {
            ProgressView().controlSize(.small)
            Text(title).font(.headline)
            Text(allowSkip ? "Saving is taking longer than usual. The drive may be slow or disconnected."
                           : "Keep the recording drive connected.")
                .font(.callout).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if allowSkip && !model.skipFinalizationWait {
                Button("Quit Without Waiting…", role: .destructive) { confirm = true }
                    .confirmationDialog("Quit without waiting for the save to finish?", isPresented: $confirm) {
                        Button("Quit Without Waiting", role: .destructive) { model.skipFinalizationWait = true }
                        Button("Keep Waiting", role: .cancel) {}
                    } message: {
                        Text(model.recovering
                             ? "The recovery stops. Your original recording is not changed."
                             : "The unfinished take stays in its folder. Next time you open StreamShadows, Library offers to recover it.")
                    }
            }
        }
        .padding(20)
        .frame(width: 390)
        .accessibilityElement(children: .contain)
        .task { try? await Task.sleep(for: .seconds(15)); allowSkip = true }
    }

    private var title: String {
        model.recovering ? "Recovering a recording…" : model.replaySaving ? "Saving replay…" : "Finalizing recording…"
    }
}

/// Test the signed executable from the release archive without opening the
/// studio, inspecting the user's settings or requesting capture permission.
@main
enum StreamShadowsMain {
    @MainActor static func main() {
        guard CommandLine.arguments.dropFirst().first == "--check-encoder" else {
            StreamShadowsApp.main()
            return
        }
        guard let binary = RTMPStreamer.detectFFmpegPath() else {
            FileHandle.standardError.write(Data("Could not find FFmpeg. Add it to PATH and try again.\n".utf8))
            exit(EXIT_FAILURE)
        }
        var failed = false
        for encoder in VideoEncoderPreference.allCases {
            do {
                try PreflightCheck.testEncoder(binary: binary, encoder: encoder, preset: .p720_30)
                print("\(encoder.rawValue) passed (720p30 H.264 and AAC)")
            } catch {
                failed = true
                FileHandle.standardError.write(Data("\(encoder.rawValue) failed. \(error.localizedDescription)\n".utf8))
            }
        }
        if failed { exit(EXIT_FAILURE) }
    }
}

struct StreamShadowsApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var viewModel = StreamViewModel()

    var body: some Scene {
        Window("StreamShadows", id: "main") {
            ContentView(viewModel: viewModel)
                .preferredColorScheme(viewModel.studioAppearance.colorScheme)
                .frame(minWidth: 900, minHeight: 640)
                .task { await viewModel.bootstrap() }
                .onAppear {
                    appDelegate.viewModel = viewModel
                }
        }
        .defaultSize(width: 1220, height: 780)
        .windowResizability(.contentMinSize)
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") {
                    viewModel.showSettings(.updates)
                    Task { await viewModel.updater.check() }
                }
            }
            CommandGroup(replacing: .newItem) {
                Button("Show Recording Library") {
                    viewModel.revealStudio?()
                    viewModel.studioTool = .library
                }
                .keyboardShortcut("o", modifiers: [.command, .shift])
                Button("Open Recordings Folder", action: viewModel.openRecordingsFolder)
                Button("Show Last Recording in Finder") {
                    if let url = viewModel.lastRecordingURL { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                }
                .disabled(viewModel.lastRecordingURL == nil)
            }
            CommandGroup(before: .toolbar) {
                Button(viewModel.inspectorVisible ? "Hide Inspector" : "Show Inspector", action: viewModel.toggleInspector)
                    .keyboardShortcut("i", modifiers: [.command, .option])
                Button(viewModel.mixerCollapsed || viewModel.isFocusPreview ? "Expand Mixer" : "Collapse Mixer",
                       action: viewModel.toggleMixer)
                    .keyboardShortcut("m", modifiers: [.command, .control])
                Button(viewModel.isFocusPreview ? "Exit Focus" : "Focus Preview") {
                    viewModel.isFocusPreview.toggle()
                }
                .keyboardShortcut("f", modifiers: [.command, .shift])
                Button(viewModel.guidesVisible ? "Hide Preview Guides" : "Show Preview Guides") { viewModel.guidesVisible.toggle() }
                    .keyboardShortcut("g", modifiers: [.command, .shift])
                Button(viewModel.isPreviewManuallyPaused ? "Resume Preview" : "Pause Preview", action: viewModel.togglePreviewPaused)
                Button("Reset Workspace Layout") { viewModel.runQuickAction(.resetLayout) }
                Divider()
            }
            CommandGroup(replacing: .help) {
                Link("StreamShadows Help", destination: URL(string: "https://github.com/ShadowfetchStudio/streamshadows#readme")!)
                Link("Release Notes", destination: URL(string: "https://github.com/ShadowfetchStudio/streamshadows/blob/main/CHANGELOG.md")!)
                Divider()
                Button("Keyboard Shortcuts") { viewModel.showSettings(.shortcuts) }
            }
            CommandMenu("Studio") {
                Button("Quick Actions…") {
                    if !viewModel.showsCommands { viewModel.revealStudio?() }
                    viewModel.showsCommands.toggle()
                }
                    .keyboardShortcut("k")
                    .disabled(viewModel.studioTool != nil || viewModel.shuttingDown)
                Divider()
                ForEach(StudioTool.allCases.filter { SettingsTab(tool: $0) == nil && $0 != .library }) { tool in
                    Button(tool.rawValue + "…") {
                        viewModel.revealStudio?()
                        viewModel.studioTool = tool
                    }
                        .keyboardShortcut(tool.menuShortcut)
                }
                Divider()
                Button("Save Preview as PNG…", action: viewModel.exportPreview)
                    .keyboardShortcut("e", modifiers: [.command, .shift])
                    .disabled(viewModel.captureSetupIssue != nil || viewModel.savingPreview)
            }
            CommandMenu("Broadcast") {
                Button(viewModel.replayActive ? "Stop Replay Buffer" : "Start Replay Buffer", action: viewModel.toggleReplay)
                    .disabled(viewModel.replayStopping)
                Button("Save Replay", action: viewModel.saveReplay)
                    .keyboardShortcut("s", modifiers: [.command, .shift])
                    .disabled(!viewModel.replayActive || viewModel.replaySaving)
                Divider()
                Button(viewModel.recordingState.isActive ? "Stop Recording" : "Start Recording…") {
                    viewModel.toggleRecording()
                }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(viewModel.recordingState == .stopping || (!viewModel.recordingState.isActive && !viewModel.canStartRecording))

                Button(viewModel.recordingState.isPaused ? "Resume Recording" : "Pause Recording") {
                    viewModel.togglePauseRecording()
                }
                .keyboardShortcut("p", modifiers: [.command, .shift])
                .disabled(!(viewModel.recordingState.isRecording || viewModel.recordingState.isPaused))

                Divider()

                Button(viewModel.streamState.isActive ? "Stop Stream…" : viewModel.reviewBeforeLive ? "Review Before Going Live…" : "Go Live") {
                    if viewModel.requestStreamToggle() { viewModel.revealStudio?() }
                }
                .keyboardShortcut("l", modifiers: [.command, .shift])
                .disabled(!viewModel.streamState.isActive && !viewModel.canStartStream)

                Divider()

                Button(viewModel.screenTargetMode == .display ? "Switch to Single Window" : "Switch to Full Screen") {
                    viewModel.toggleScreenTargetMode()
                }
                .keyboardShortcut("t", modifiers: [.command, .shift])
                .disabled(!viewModel.sourceMode.usesScreen)

                Button("Cycle Display") {
                    viewModel.cycleDisplay()
                }
                .keyboardShortcut("d", modifiers: [.command, .shift])
                .disabled(!viewModel.sourceMode.usesScreen || viewModel.displays.count < 2)

                Button("Refresh Displays & Windows") {
                    Task { await viewModel.refreshScreenSources() }
                }
                .keyboardShortcut("u", modifiers: [.command, .shift])
                .disabled(viewModel.refreshingScreenSources)

                Divider()

                Button(viewModel.micAudioMuted ? "Unmute Microphone" : "Mute Microphone") {
                    viewModel.micAudioMuted.toggle()
                }
                .keyboardShortcut("m", modifiers: [.command, .shift])


                Divider()

                ForEach(Array(viewModel.scenes.prefix(9).enumerated()), id: \.element.id) { index, scene in
                    Button("Scene: \(scene.name)") {
                        viewModel.applyScene(scene)
                    }
                    .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: [.command])
                }
            }
        }

        Settings {
            SettingsView(model: viewModel)
        }

        MenuBarExtra {
            menuBarContent
        } label: {
            menuBarLabel
        }
    }

    @ViewBuilder
    private var menuBarLabel: some View {
        if viewModel.hasNoLiveOutput {
            Label("NO OUTPUT", systemImage: "exclamationmark.triangle.fill")
        } else if viewModel.streamState.isLive {
            Label("LIVE", systemImage: "dot.radiowaves.left.and.right")
        } else if viewModel.recordingState.isRecording {
            Label("REC", systemImage: "record.circle.fill")
        } else if viewModel.recordingState.isPaused {
            Label("PAUSED", systemImage: "pause.circle.fill")
        } else if viewModel.replayActive {
            Label("REPLAY", systemImage: "gobackward")
        } else if viewModel.schedule != nil {
            Label("SCHEDULED", systemImage: "clock.badge.checkmark")
        } else {
            Image(systemName: "dot.radiowaves.left.and.right")
        }
    }

    @ViewBuilder
    private var menuBarContent: some View {
        ShowMainWindowButton()
        if let schedule = viewModel.schedule {
            Text(schedule.running ? "Recording until \(schedule.end.formatted())" : "Recording starts \(schedule.start.formatted())")
            Button(schedule.running ? "Cancel Automatic Stop" : "Cancel Schedule", action: viewModel.cancelSchedule)
        }
        if viewModel.replayActive {
            Button("Save Replay", action: viewModel.saveReplay).disabled(viewModel.replaySaving)
            Button("Stop Replay Buffer", action: viewModel.toggleReplay)
        }

        Divider()

        Button(viewModel.recordingState.isActive ? "Stop Recording (\(viewModel.recordingElapsedText))" : "Start Recording…") {
            viewModel.toggleRecording()
        }
        .disabled(viewModel.recordingState == .stopping || (!viewModel.recordingState.isActive && !viewModel.canStartRecording))

        if viewModel.recordingState.isRecording || viewModel.recordingState.isPaused {
            Button(viewModel.recordingState.isPaused ? "Resume Recording" : "Pause Recording") {
                viewModel.togglePauseRecording()
            }
        }

        Button(viewModel.streamState.isActive ? "Stop Stream (\(viewModel.elapsedTimeText))…" : viewModel.reviewBeforeLive ? "Review Before Going Live…" : "Go Live") {
            if viewModel.requestStreamToggle() { viewModel.revealStudio?() }
        }
        .disabled(!viewModel.streamState.isActive && !viewModel.canStartStream)

        Divider()

        Button(viewModel.micAudioMuted ? "Unmute Microphone" : "Mute Microphone") {
            viewModel.micAudioMuted.toggle()
        }

        Divider()

        Button("Quit StreamShadows") {
            NSApp.terminate(nil)
        }
        .keyboardShortcut("q")
    }
}

private extension StudioTool {
    var menuShortcut: KeyboardShortcut? {
        switch self {
        case .preflight: KeyboardShortcut("b", modifiers: [.command, .shift])
        case .library: KeyboardShortcut("o", modifiers: [.command, .shift])
        default: nil
        }
    }
}

private struct ShowMainWindowButton: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Show StreamShadows") {
            NSApp.activate()
            openWindow(id: "main")
        }
    }
}
