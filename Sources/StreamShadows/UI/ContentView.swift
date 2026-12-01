import SwiftUI

struct ContentView: View {
    @ObservedObject var viewModel: StreamViewModel
    @State private var inspectorTab: InspectorTab = .sources

    var body: some View {
        VStack(spacing: 0) {
            topHeaderBar
            Divider()

            HStack(spacing: 0) {
                // Left/Center Stage: Preview + Audio Mixer
                VStack(spacing: 14) {
                    if let banner = viewModel.statusBanner {
                        bannerView(banner, isError: false) {
                            viewModel.dismissStatusBanner()
                        }
                    }
                    if case .error(let message) = viewModel.streamState {
                        bannerView(message, isError: true) {
                            viewModel.dismissStreamError()
                        }
                    }
                    if case .error(let message) = viewModel.recordingState {
                        bannerView(message, isError: true) {
                            viewModel.dismissRecordingError()
                        }
                    }

                    previewStage
                    AudioMixerPanel(viewModel: viewModel)
                }
                .padding(16)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(red: 0.07, green: 0.08, blue: 0.11))

                Divider()

                // Right Inspector Panel
                InspectorSidebar(viewModel: viewModel, selectedTab: $inspectorTab)
                    .frame(width: 340)
            }
        }
        .task {
            await viewModel.bootstrap()
        }
    }

    // MARK: - Responsive Top Header Bar

    private var topHeaderBar: some View {
        VStack(spacing: 6) {
            HStack(spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "dot.radiowaves.left.and.right")
                        .font(.title3.weight(.bold))
                        .foregroundStyle(.purple)
                    Text("StreamShadows")
                        .font(.title3.weight(.bold))
                        .fixedSize()
                }

                statusPill

                if viewModel.recordingState.isRecording || viewModel.recordingState.isPaused {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(viewModel.recordingState.isPaused ? Color.orange : Color.red)
                            .frame(width: 8, height: 8)
                        Text(viewModel.recordingState.isPaused ? "PAUSED \(viewModel.recordingElapsedText)" : "REC \(viewModel.recordingElapsedText)")
                            .font(.caption.weight(.bold).monospacedDigit())
                        if !viewModel.recordingFileSizeText.isEmpty {
                            Text("• \(viewModel.recordingFileSizeText)")
                                .font(.caption2.monospacedDigit())
                                .opacity(0.85)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Capsule().fill((viewModel.recordingState.isPaused ? Color.orange : Color.red).opacity(0.18)))
                    .foregroundStyle(viewModel.recordingState.isPaused ? .orange : .red)
                    .fixedSize()
                }

                Spacer(minLength: 8)

                // Pause/Resume Recording button when actively recording or paused
                if viewModel.recordingState.isRecording || viewModel.recordingState.isPaused {
                    Button {
                        viewModel.togglePauseRecording()
                    } label: {
                        Image(systemName: viewModel.recordingState.isPaused ? "play.fill" : "pause.fill")
                            .padding(.horizontal, 6)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.bordered)
                    .help(viewModel.recordingState.isPaused ? "Resume Recording (⌘⇧P)" : "Pause Recording (⌘⇧P)")
                }

                Button {
                    viewModel.toggleRecording()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: viewModel.recordingState.isActive ? "stop.circle.fill" : "record.circle")
                        Text(recordButtonTitle)
                            .fontWeight(.semibold)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                }
                .buttonStyle(.bordered)
                .tint(viewModel.recordingState.isActive ? .red : .secondary)
                .disabled(!viewModel.recordingState.isActive && !viewModel.canStartRecording)
                .fixedSize()
                .help(viewModel.recordingState.isActive
                      ? "Stop local recording (⌘⇧R)"
                      : viewModel.captureSetupIssue ?? "Choose save location & record locally (⌘⇧R)")

                Button {
                    if !viewModel.streamState.isActive, let issue = viewModel.streamSetupIssue {
                        if viewModel.detectedFFmpegPath == nil {
                            inspectorTab = .output
                        } else {
                            inspectorTab = viewModel.captureSetupIssue == nil ? .destinations : .sources
                        }
                        viewModel.statusBanner = issue
                    } else {
                        viewModel.toggleStream()
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: viewModel.streamState.isActive ? "stop.fill" : "play.fill")
                        Text(streamButtonTitle)
                            .fontWeight(.semibold)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .tint(viewModel.streamState.isActive ? .red : .purple)
                .disabled(viewModel.streamState == .stopping)
                .fixedSize()
                .help(viewModel.canStartStream || viewModel.streamState.isActive
                      ? "Start or stop streaming (⌘⇧L)"
                      : (viewModel.streamSetupIssue ?? "Configure Destinations"))
            }

            // Secondary telemetry & destinations bar (shown when live or destinations configured — prevents clipping at 980px)
            if viewModel.streamState.isLive || !viewModel.readyDestinations.isEmpty {
                HStack(spacing: 10) {
                    if viewModel.streamState.isLive {
                        HStack(spacing: 8) {
                            Label(viewModel.elapsedTimeText, systemImage: "clock")
                            Text("•")
                            Text("\(viewModel.telemetry.fps) fps")
                            Text("•")
                            Text(viewModel.telemetry.bitrate)
                            if viewModel.telemetry.droppedFrames > 0 {
                                Text("•")
                                Text("\(viewModel.telemetry.droppedFrames) dropped")
                                    .foregroundStyle(.orange)
                            }
                        }
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    }

                    Spacer()

                    HStack(spacing: 6) {
                        ForEach(viewModel.readyDestinations) { dest in
                            Label(dest.platform.displayName, systemImage: viewModel.streamState.isActive && viewModel.failedDestinations.contains(dest.platform) ? "exclamationmark.triangle.fill" : "dot.radiowaves.left.and.right")
                                .foregroundStyle(viewModel.streamState.isActive && viewModel.failedDestinations.contains(dest.platform) ? Color.orange : Color.primary)
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Capsule().fill(Color.white.opacity(0.08)))
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var recordButtonTitle: String {
        switch viewModel.recordingState {
        case .idle, .error: return "Record"
        case .countdown(let rem, _): return "Cancel (\(rem))"
        case .recording, .paused: return "Stop Rec"
        case .stopping: return "Saving…"
        }
    }

    private var streamButtonTitle: String {
        switch viewModel.streamState {
        case .idle, .error: return viewModel.streamSetupIssue == nil ? "Go Live" : "Set Up Stream"
        case .starting: return "Starting…"
        case .live: return "Stop Stream"
        case .reconnecting: return "Cancel"
        case .stopping: return "Stopping…"
        }
    }

    private var statusPill: some View {
        let (label, color): (String, Color) = {
            switch viewModel.streamState {
            case .idle: return ("OFFLINE", .gray)
            case .starting: return ("CONNECTING", .orange)
            case .live: return ("SENDING", .red)
            case .reconnecting(let attempt, let max): return ("RECONNECT \(attempt)/\(max)", .orange)
            case .stopping: return ("STOPPING", .orange)
            case .error: return ("ERROR", .red)
            }
        }()

        return HStack(spacing: 6) {
            Circle()
                .fill(color)
                .frame(width: 8, height: 8)
            Text(label)
                .font(.caption.weight(.bold))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(Capsule().fill(color.opacity(0.18)))
        .foregroundStyle(color)
        .fixedSize()
    }

    // MARK: - Preview Stage

    private var previewStage: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.black)

            PreviewPicture(
                preview: viewModel.previewDisplay,
                viewModel: viewModel,
                onOpenSources: { inspectorTab = .sources }
            )
            .background(PreviewWindowObserver(viewModel: viewModel))

            // Countdown overlay
            if case .countdown(let remaining, _) = viewModel.recordingState {
                ZStack {
                    Color.black.opacity(0.55)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    VStack(spacing: 8) {
                        Text("\(remaining)")
                            .font(.system(size: 72, weight: .bold, design: .rounded))
                            .foregroundStyle(.white)
                        Text("Recording starts in…")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.white.opacity(0.8))
                    }
                }
            }

            // Corner mode badge & quick screen/window switcher
            VStack {
                HStack(spacing: 8) {
                    Menu {
                        ForEach(StreamSourceMode.allCases) { mode in
                            Button {
                                viewModel.sourceMode = mode
                            } label: {
                                if viewModel.sourceMode == mode {
                                    Label(mode.title, systemImage: "checkmark")
                                } else {
                                    Label(mode.title, systemImage: mode.symbolName)
                                }
                            }
                        }
                    } label: {
                        Label(viewModel.sourceMode.title, systemImage: viewModel.sourceMode.symbolName)
                            .font(.caption2.weight(.semibold))
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(.ultraThinMaterial, in: Capsule())
                    .help("Switch Stream Mode")

                    if viewModel.sourceMode.usesScreen {
                        Button {
                            viewModel.toggleScreenTargetMode()
                        } label: {
                            Label(
                                viewModel.screenTargetMode.title,
                                systemImage: viewModel.screenTargetMode == .display ? "display" : "macwindow"
                            )
                            .font(.caption2.weight(.semibold))
                        }
                        .buttonStyle(.plain)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(.ultraThinMaterial, in: Capsule())
                        .help("Toggle Full Screen / Single Window (⌘⇧T)")

                        if viewModel.screenTargetMode == .display && !viewModel.displays.isEmpty {
                            Picker("Screen", selection: Binding(
                                get: { viewModel.selectedDisplayID },
                                set: { viewModel.selectDisplay($0) }
                            )) {
                                if viewModel.selectedDisplayID == nil {
                                    Text("Choose a display…").tag(nil as CGDirectDisplayID?)
                                }
                                ForEach(viewModel.displays) { display in
                                    Text("\(display.name) (\(display.subtitleLabel))")
                                        .tag(Optional(display.id))
                                }
                            }
                            .pickerStyle(.menu)
                            .labelsHidden()
                            .controlSize(.small)
                            .frame(maxWidth: 250)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(.ultraThinMaterial, in: Capsule())
                            .help("Choose which screen to capture")
                        } else if viewModel.screenTargetMode == .window {
                            Picker("Window", selection: Binding(
                                get: { viewModel.selectedWindowID },
                                set: { viewModel.selectWindow($0) }
                            )) {
                                Text(viewModel.windows.isEmpty ? "No windows found…" : "Choose a window…")
                                    .tag(nil as CGWindowID?)
                                ForEach(viewModel.windows) { win in
                                    Text(win.isOnScreen ? win.pickerLabel : "[Other Space] \(win.pickerLabel)")
                                        .tag(Optional(win.id))
                                }
                            }
                            .pickerStyle(.menu)
                            .labelsHidden()
                            .controlSize(.small)
                            .frame(maxWidth: 260)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(.ultraThinMaterial, in: Capsule())
                            .help("Choose which window to capture")
                        }

                        Button {
                            Task { await viewModel.refreshScreenSources() }
                        } label: {
                            Image(systemName: "arrow.clockwise")
                                .font(.caption2.weight(.semibold))
                        }
                        .buttonStyle(.plain)
                        .disabled(viewModel.refreshingScreenSources)
                        .padding(5)
                        .background(.ultraThinMaterial, in: Circle())
                        .help("Refresh displays and windows (⌘⇧U)")
                    }

                    Spacer()
                    Text("\(viewModel.qualityPreset.width)×\(viewModel.qualityPreset.height) • \(viewModel.qualityPreset.fps)fps")
                        .font(.caption2.monospacedDigit())
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(.ultraThinMaterial, in: Capsule())
                }
                Spacer()
            }
            .padding(10)
        }
        .aspectRatio(16.0 / 9.0, contentMode: .fit)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(
                    (viewModel.streamState.isLive || viewModel.recordingState.isRecording)
                        ? Color.red.opacity(0.7)
                        : Color.white.opacity(0.1),
                    lineWidth: (viewModel.streamState.isLive || viewModel.recordingState.isRecording) ? 2 : 1
                )
        )
    }

    private func bannerView(_ message: String, isError: Bool, onDismiss: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            Image(systemName: isError ? "exclamationmark.octagon.fill" : "info.circle.fill")
                .foregroundStyle(isError ? .red : .orange)
            Text(message)
                .font(.caption)
                .lineLimit(2)
            Spacer()
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .help("Dismiss")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill((isError ? Color.red : Color.orange).opacity(0.15))
        )
    }
}

private struct PreviewPicture: View {
    @ObservedObject var preview: DisplayValue<CGImage?>
    @ObservedObject var viewModel: StreamViewModel
    let onOpenSources: () -> Void

    var body: some View {
        let setupIssue = viewModel.captureSetupIssue
        if setupIssue == nil, let cgImage = preview.value {
            Image(decorative: cgImage, scale: 1.0, orientation: .up)
                .resizable()
                .aspectRatio(16.0 / 9.0, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        } else {
            VStack(spacing: 12) {
                Image(systemName: viewModel.sourceMode == .cameraOnly ? "video.slash" : "tv.and.mediabox")
                    .font(.system(size: 36))
                    .foregroundStyle(.secondary)
                Text("Preview")
                    .font(.headline)
                    .foregroundStyle(.secondary)
                Text(setupIssue ?? "Waiting for the first preview frame.")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 340)

                HStack(spacing: 8) {
                    if viewModel.sourceMode.usesScreen && !viewModel.hasScreenPermission {
                        Button("Grant Screen Recording") {
                            viewModel.requestScreenPermission()
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.purple)
                        .controlSize(.small)
                    } else if viewModel.sourceMode == .cameraOnly && !viewModel.hasCameraPermission {
                        Button("Grant Camera Access") {
                            viewModel.requestCameraPermission()
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.purple)
                        .controlSize(.small)
                    } else if viewModel.sourceMode.usesScreen && viewModel.screenTargetMode == .display && viewModel.selectedDisplayID == nil && !viewModel.displays.isEmpty {
                        Button("Use Main Display") {
                            viewModel.selectPrimaryDisplay()
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.purple)
                        .controlSize(.small)
                    } else if viewModel.sourceMode.usesScreen && viewModel.screenTargetMode == .window && viewModel.selectedWindow == nil {
                        Button("Refresh Windows") {
                            Task { await viewModel.refreshScreenSources() }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.purple)
                        .controlSize(.small)
                        .disabled(viewModel.refreshingScreenSources)

                        Button("Open Sources") {
                            onOpenSources()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    } else {
                        Button("Retry Capture") {
                            viewModel.retryActiveCapture()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
            }
        }
    }
}


// Bind preview work to the window that actually contains it. The app can remain
// active through its menu bar while the main window is closed or fully covered.
private struct PreviewWindowObserver: NSViewRepresentable {
    let viewModel: StreamViewModel

    func makeNSView(context: Context) -> ObserverView {
        let view = ObserverView()
        view.viewModel = viewModel
        return view
    }

    func updateNSView(_ nsView: ObserverView, context: Context) {}

    final class ObserverView: NSView {
        weak var viewModel: StreamViewModel?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let center = NotificationCenter.default
            center.removeObserver(self)
            if let window {
                center.addObserver(self, selector: #selector(visibilityChanged(_:)),
                                   name: NSWindow.didChangeOcclusionStateNotification, object: window)
                center.addObserver(self, selector: #selector(closing(_:)),
                                   name: NSWindow.willCloseNotification, object: window)
            }
            updateVisibility()
        }

        @objc private func visibilityChanged(_ notification: Notification) {
            updateVisibility()
        }

        private func updateVisibility() {
            viewModel?.setPreviewWindowVisible(window?.occlusionState.contains(.visible) == true)
        }

        @objc private func closing(_ notification: Notification) {
            viewModel?.setPreviewWindowVisible(false)
        }
    }
}
