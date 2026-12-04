import SwiftUI
import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var viewModel: StreamViewModel?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // Keep running in the menu bar if actively streaming or recording
        guard let vm = viewModel else { return true }
        return !vm.isEncodingActive
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let vm = viewModel else { return .terminateNow }

        if vm.isEncodingActive {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "Quit StreamShadows?"
            alert.informativeText = "Quitting stops active outputs and lets the recorder finalize its file."
            alert.addButton(withTitle: "Keep Running").keyEquivalent = "\u{1b}"
            alert.addButton(withTitle: "Stop and Quit").hasDestructiveAction = true

            let response = alert.runModal()
            if response != .alertSecondButtonReturn {
                return .terminateCancel
            }
        }

        vm.shutdownSynchronously()
        return .terminateNow
    }
}

@main
struct StreamShadowsApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var viewModel = StreamViewModel()

    var body: some Scene {
        Window("StreamShadows", id: "main") {
            ContentView(viewModel: viewModel)
                .frame(minWidth: 900, minHeight: 640)
                .task { await viewModel.bootstrap() }
                .onAppear {
                    appDelegate.viewModel = viewModel
                }
        }
        .defaultSize(width: 1220, height: 780)
        .windowResizability(.contentMinSize)
        .commands {
            CommandMenu("Broadcast") {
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

                Button(viewModel.streamState.isActive ? "Stop Stream" : "Go Live") {
                    viewModel.toggleStream()
                }
                .keyboardShortcut("l", modifiers: [.command, .shift])
                .disabled(viewModel.streamState == .stopping || (!viewModel.streamState.isActive && !viewModel.canStartStream))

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

                ForEach(Array(viewModel.scenes.prefix(3).enumerated()), id: \.element.id) { index, scene in
                    Button("Scene: \(scene.name)") {
                        viewModel.applyScene(scene)
                    }
                    .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: [.command])
                }
            }
        }

        MenuBarExtra {
            menuBarContent
        } label: {
            menuBarLabel
        }
    }

    @ViewBuilder
    private var menuBarLabel: some View {
        let status = MenuBarStatus(stream: viewModel.streamState, recording: viewModel.recordingState)
        if status.title.isEmpty {
            Image(systemName: status.symbol).accessibilityLabel("StreamShadows")
        } else {
            Label(status.title, systemImage: status.symbol)
                .accessibilityLabel("StreamShadows, \(status.description)")
        }
    }

    @ViewBuilder
    private var menuBarContent: some View {
        ShowMainWindowButton()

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

        Button(viewModel.streamState.isActive ? "Stop Stream (\(viewModel.elapsedTimeText))" : "Go Live") {
            viewModel.toggleStream()
        }
        .disabled(viewModel.streamState == .stopping || (!viewModel.streamState.isActive && !viewModel.canStartStream))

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

private struct ShowMainWindowButton: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Show StreamShadows") {
            NSApp.activate()
            openWindow(id: "main")
        }
    }
}

struct MenuBarStatus {
    let title: String
    let description: String
    let symbol: String

    init(stream: StreamState, recording: RecordingState) {
        typealias Output = (title: String, description: String, symbol: String)
        let broadcast: Output?
        switch stream {
        case .starting: broadcast = ("STARTING", "Starting stream", "dot.radiowaves.left.and.right")
        case .live: broadcast = ("SENDING", "Sending stream", "dot.radiowaves.left.and.right")
        case .reconnecting: broadcast = ("RETRY", "Reconnecting stream", "arrow.clockwise")
        case .stopping: broadcast = ("ENDING", "Stopping stream", "stop.circle")
        case .error: broadcast = ("STREAM ERR", "Stream error", "exclamationmark.triangle")
        case .idle: broadcast = nil
        }

        let take: Output?
        switch recording {
        case .countdown(let remaining, _): take = ("REC \(remaining)", "Recording starts in \(remaining)", "timer")
        case .recording: take = ("REC", "Recording", "record.circle.fill")
        case .paused: take = ("PAUSED", "Recording paused", "pause.circle.fill")
        case .stopping: take = ("SAVING", "Finalizing recording", "externaldrive")
        case .error: take = ("REC ERR", "Recording error", "exclamationmark.triangle")
        case .idle: take = nil
        }

        let states = [broadcast, take].compactMap { $0 }
        title = states.map { $0.title }.joined(separator: " · ")
        description = states.map { $0.description }.joined(separator: ", ")
        symbol = states.first?.symbol ?? "dot.radiowaves.left.and.right"
    }
}
