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
        // Keep running in the menu bar if actively streaming or recording
        guard let vm = viewModel else { return true }
        return !vm.isEncodingActive
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let vm = viewModel else { return .terminateNow }

        if vm.isEncodingActive {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "Stop Active Broadcast / Recording?"
            alert.informativeText = "StreamShadows is currently streaming or recording. Quitting now will stop the broadcast and finalize your recording."
            alert.addButton(withTitle: "Stop & Quit")
            alert.addButton(withTitle: "Cancel")

            let response = alert.runModal()
            if response != .alertFirstButtonReturn {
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
                .preferredColorScheme(viewModel.studioAppearance.colorScheme)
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
                .disabled(!viewModel.recordingState.isActive && !viewModel.canStartRecording)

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

                Button(viewModel.isFocusPreview ? "Show Inspector" : "Focus Preview") {
                    viewModel.isFocusPreview.toggle()
                }
                .keyboardShortcut("f", modifiers: [.command, .shift])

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
        if viewModel.streamState.isLive {
            Label("SENDING", systemImage: "dot.radiowaves.left.and.right")
        } else if viewModel.recordingState.isRecording {
            Label("REC", systemImage: "record.circle.fill")
        } else if viewModel.recordingState.isPaused {
            Label("PAUSED", systemImage: "pause.circle.fill")
        } else {
            Image(systemName: "dot.radiowaves.left.and.right")
        }
    }

    @ViewBuilder
    private var menuBarContent: some View {
        ShowMainWindowButton()

        Divider()

        Button(viewModel.recordingState.isActive ? "Stop Recording (\(viewModel.recordingElapsedText))" : "Start Recording…") {
            viewModel.toggleRecording()
        }
        .disabled(!viewModel.recordingState.isActive && !viewModel.canStartRecording)

        if viewModel.recordingState.isRecording || viewModel.recordingState.isPaused {
            Button(viewModel.recordingState.isPaused ? "Resume Recording" : "Pause Recording") {
                viewModel.togglePauseRecording()
            }
        }

        Button(viewModel.streamState.isActive ? "Stop Stream (\(viewModel.elapsedTimeText))" : "Go Live") {
            viewModel.toggleStream()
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

private struct ShowMainWindowButton: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Show StreamShadows") {
            NSApp.activate()
            openWindow(id: "main")
        }
    }
}
