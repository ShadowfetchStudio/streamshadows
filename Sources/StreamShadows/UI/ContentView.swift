import SwiftUI

struct ContentView: View {
    @ObservedObject var viewModel: StreamViewModel
    @State private var inspectorTab: InspectorTab

    init(viewModel: StreamViewModel, inspectorTab: InspectorTab = .sources) {
        self.viewModel = viewModel
        _inspectorTab = State(initialValue: inspectorTab)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            GeometryReader { bounds in
                HStack(spacing: 0) {
                    VStack(spacing: 14) {
                        if let banner = viewModel.statusBanner {
                            notice(banner, isError: false, dismiss: viewModel.dismissStatusBanner)
                        }
                        if case .error(let message) = viewModel.streamState {
                            notice(message, isError: true, dismiss: viewModel.dismissStreamError)
                        }
                        if case .error(let message) = viewModel.recordingState {
                            notice(message, isError: true, dismiss: viewModel.dismissRecordingError)
                        }
                        monitor
                        AudioMixerPanel(viewModel: viewModel)
                    }
                    .padding(bounds.size.width < 1050 ? 12 : 18)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(StudioStyle.canvas)

                    if !viewModel.isFocusPreview {
                        Divider()
                        InspectorSidebar(viewModel: viewModel, selectedTab: $inspectorTab)
                            .frame(width: min(390, max(312, bounds.size.width * 0.29)))
                    }
                }
            }
        }
        .background(StudioStyle.canvas)
        .tint(StudioStyle.accent)
    }

    private var header: some View {
        VStack(spacing: 9) {
            HStack(spacing: 12) {
                Image(systemName: "dot.radiowaves.left.and.right")
                    .font(.system(size: 21, weight: .semibold))
                    .foregroundStyle(Color(red: 0.51, green: 0.95, blue: 0.83))
                    .frame(width: 37, height: 37)
                    .background(
                        LinearGradient(colors: [Color(red: 0.11, green: 0.25, blue: 0.25), StudioStyle.monitor],
                                       startPoint: .topLeading, endPoint: .bottomTrailing),
                        in: RoundedRectangle(cornerRadius: 10)
                    )
                    .accessibilityHidden(true)
                Text("StreamShadows")
                    .font(.title2.weight(.bold))
                    .tracking(-0.6)
                statusPill
                Spacer(minLength: 8)

                if viewModel.recordingState.isRecording || viewModel.recordingState.isPaused {
                    recordingStatus
                    Button(action: viewModel.togglePauseRecording) {
                        Image(systemName: viewModel.recordingState.isPaused ? "play.fill" : "pause.fill")
                            .frame(width: 14)
                    }
                    .accessibilityLabel(viewModel.recordingState.isPaused ? "Resume recording" : "Pause recording")
                    .help(viewModel.recordingState.isPaused ? "Resume recording (⌘⇧P)" : "Pause recording (⌘⇧P)")
                }

                Button(action: viewModel.toggleRecording) {
                    Label(recordButtonTitle, systemImage: viewModel.recordingState.isActive ? "stop.circle.fill" : "record.circle")
                }
                .disabled(viewModel.recordingState == .stopping ||
                          (!viewModel.recordingState.isActive && !viewModel.canStartRecording))
                .help(recordingHelp)

                Button(action: streamAction) {
                    Label(streamButtonTitle, systemImage: viewModel.streamState.isActive ? "stop.fill" : "dot.radiowaves.left.and.right")
                        .frame(minWidth: 80)
                        .foregroundStyle(.white)
                }
                .buttonStyle(.borderedProminent)
                .tint(viewModel.streamState.isActive ? StudioStyle.stopButton : StudioStyle.startButton)
                .disabled(viewModel.streamState == .stopping)
                .help(viewModel.streamState.isActive ? "Stop streaming (⌘⇧L)" :
                      viewModel.streamSetupIssue ?? "Start streaming (⌘⇧L)")
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .fontWeight(.semibold)

            if viewModel.streamState.isLive || !viewModel.readyDestinations.isEmpty {
                HStack(spacing: 8) {
                    if !viewModel.readyDestinations.isEmpty {
                        Image(systemName: "antenna.radiowaves.left.and.right")
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("Configured destinations")
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(viewModel.readyDestinations) { destination in
                                    let failed = viewModel.streamState.isActive && viewModel.failedDestinations.contains(destination.platform)
                                    Button {
                                        inspectorTab = .destinations
                                    } label: {
                                        HStack(spacing: 5) {
                                            if failed {
                                                Image(systemName: "exclamationmark.triangle.fill")
                                            } else {
                                                Circle()
                                                    .fill(PlatformBadge.colors(for: destination.platform).0)
                                                    .frame(width: 7, height: 7)
                                                    .accessibilityHidden(true)
                                            }
                                            Text(destination.platform.displayName)
                                                .lineLimit(1)
                                        }
                                        .font(.caption.weight(.semibold))
                                        .padding(.vertical, 3)
                                        .padding(.horizontal, 8)
                                        .background(StudioStyle.canvas, in: Capsule())
                                        .foregroundStyle(failed ? Color.orange : .primary)
                                        .fixedSize()
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel("\(destination.platform.displayName)\(failed ? ", disconnected" : "") settings")
                                    .help("Open destination settings")
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Spacer(minLength: 8)
                    if viewModel.streamState.isLive {
                        HStack(spacing: 10) {
                            streamHealthBadge
                            Text(viewModel.latencyMode.shortLabel)
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(StudioStyle.accent.opacity(0.12), in: Capsule())
                                .foregroundStyle(StudioStyle.accentInk)
                            if !viewModel.bitrateHistory.isEmpty {
                                BitrateSparklineView(
                                    samples: viewModel.bitrateHistory,
                                    targetKbps: Double(viewModel.publishingProfile.videoKbps),
                                    health: viewModel.streamHealth
                                )
                            }
                            Label(viewModel.elapsedTimeText, systemImage: "clock")
                            Text("\(viewModel.telemetry.fps) fps")
                            Text(viewModel.telemetry.bitrate)
                            if let sendMs = viewModel.telemetry.sendDelayMs {
                                Text(String(format: "%.0f ms send", sendMs))
                                    .foregroundStyle(sendMs > 400 ? Color.orange : .secondary)
                                    .help("Capture to network handoff. StreamShadows skips anything older than \(viewModel.latencyMode.liveSendBudgetMs) ms so delay cannot build up.")
                            } else if let encMs = viewModel.telemetry.pipelineLatencyMs {
                                Text(String(format: "%.0f ms pipe", encMs))
                                    .help("Capture to encoder input")
                            }
                            if let liveKbps = viewModel.telemetry.liveBitrateKbps, liveKbps < viewModel.publishingProfile.videoKbps {
                                Label("Uplink limited · \(liveKbps) kbps", systemImage: "arrow.down.right")
                                    .foregroundStyle(.orange)
                                    .help("Your connection could not keep up, so the video bitrate was lowered to keep the delay low. It rises again once the uplink recovers.")
                            }
                            if viewModel.telemetry.droppedFrames > 0 {
                                Text("\(viewModel.telemetry.droppedFrames) dropped")
                                    .foregroundStyle(.orange)
                            }
                        }
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .layoutPriority(1)
                        .accessibilityElement(children: .combine)
                    }
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 11)
        .background(StudioStyle.surface)
    }

    private func streamAction() {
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
    }

    private var recordingStatus: some View {
        HStack(spacing: 5) {
            Image(systemName: viewModel.recordingState.isPaused ? "pause.fill" : "record.circle.fill")
                .foregroundStyle(viewModel.recordingState.isPaused ? .orange : .red)
            Text(viewModel.recordingState.isPaused ? "Paused" : "REC")
                .fontWeight(.bold)
            Text(viewModel.recordingElapsedText)
            if !viewModel.recordingFileSizeText.isEmpty {
                Text(viewModel.recordingFileSizeText)
                    .foregroundStyle(.secondary)
            }
        }
        .font(.caption.monospacedDigit())
        .accessibilityElement(children: .combine)
    }

    private var recordButtonTitle: String {
        switch viewModel.recordingState {
        case .idle, .error: return "Record"
        case .countdown(let remaining, _): return "Cancel (\(remaining))"
        case .recording, .paused: return "Stop Rec"
        case .stopping: return "Saving…"
        }
    }

    private var recordingHelp: String {
        if viewModel.recordingState.isActive { return "Stop local recording (⌘⇧R)" }
        if viewModel.detectedFFmpegPath == nil { return "Set the FFmpeg path in Output." }
        return viewModel.captureSetupIssue ?? "Record locally (⌘⇧R)"
    }

    private var streamButtonTitle: String {
        switch viewModel.streamState {
        case .idle, .error: return viewModel.streamSetupIssue == nil ? "Go Live" : "Set Up Stream"
        case .starting: return "Cancel Start"
        case .live: return "Stop Stream"
        case .reconnecting: return "Cancel Retry"
        case .stopping: return "Stopping…"
        }
    }

    private var streamHealthBadge: some View {
        let health = viewModel.streamHealth
        let color: Color = {
            switch health {
            case .excellent: return StudioStyle.accent
            case .fair: return .orange
            case .poor: return .red
            }
        }()
        return HStack(spacing: 4) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(health.label)
                .font(.caption2.weight(.semibold))
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 2.5)
        .background(color.opacity(0.14), in: Capsule())
        .foregroundStyle(color)
        .accessibilityLabel("Stream health: \(health.label)")
    }

    private var statusPill: some View {
        let (label, color): (String, Color) = {
            switch viewModel.streamState {
            case .idle: return ("OFFLINE", .secondary)
            case .starting: return ("CONNECTING", .orange)
            case .live: return ("SENDING", .red)
            case .reconnecting(let attempt, let limit): return ("RECONNECT \(attempt)/\(limit)", .orange)
            case .stopping: return ("STOPPING", .orange)
            case .error: return ("ERROR", .red)
            }
        }()
        return HStack(spacing: 6) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(label)
                .font(.caption2.weight(.bold))
                .tracking(0.6)
        }
        .fixedSize()
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(color.opacity(0.12), in: Capsule())
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Stream status: \(label)")
    }

    private var monitor: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "rectangle.inset.filled")
                    .foregroundStyle(StudioStyle.accentInk)
                    .accessibilityHidden(true)
                Text("Preview").font(.headline)
                Text(viewModel.activeSourceSummary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(StudioStyle.surfaceSubtle, in: Capsule())
                if viewModel.streamState.isLive || viewModel.recordingState.isRecording || viewModel.recordingState.isPaused {
                    HStack(spacing: 5) {
                        if viewModel.streamState.isLive {
                            monitorBadge("ON AIR", color: .red)
                        }
                        if viewModel.recordingState.isRecording {
                            monitorBadge("REC", color: .red)
                        } else if viewModel.recordingState.isPaused {
                            monitorBadge("PAUSED", color: .orange)
                        }
                    }
                }
                Spacer()
                HStack(spacing: 8) {
                    Text(verbatim: "\(viewModel.qualityPreset.width) × \(viewModel.qualityPreset.height)")
                    Divider().frame(height: 12)
                    Text("\(viewModel.qualityPreset.fps) fps")
                    Divider().frame(height: 12)
                    Text(viewModel.encoderPreference == .hardwareVideoToolbox ? "VideoToolbox" : "x264")
                    Divider().frame(height: 12)
                    Button(action: viewModel.togglePreviewPaused) {
                        Image(systemName: viewModel.isPreviewManuallyPaused ? "play.circle.fill" : "pause.circle")
                            .foregroundStyle(viewModel.isPreviewManuallyPaused ? .orange : .secondary)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(viewModel.isPreviewManuallyPaused ? "Resume live preview" : "Pause live preview")
                    .help(viewModel.isPreviewManuallyPaused ? "Resume Live Preview" : "Pause Preview (saves GPU while streaming)")
                    Button {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            viewModel.isFocusPreview.toggle()
                        }
                    } label: {
                        Image(systemName: "sidebar.right")
                            .foregroundStyle(viewModel.isFocusPreview ? StudioStyle.accentInk : .secondary)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(viewModel.isFocusPreview ? "Show inspector sidebar" : "Focus preview")
                    .help(viewModel.isFocusPreview ? "Show Inspector (⌘⇧F)" : "Focus Preview — hide inspector (⌘⇧F)")
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 13)
            .frame(height: 38)

            ZStack {
                StudioStyle.monitor
                PreviewPicture(preview: viewModel.previewDisplay, viewModel: viewModel) {
                    inspectorTab = .sources
                }
                .background(PreviewWindowObserver(viewModel: viewModel))
                if viewModel.isPreviewManuallyPaused {
                    VStack(spacing: 8) {
                        Label("PREVIEW PAUSED", systemImage: "pause.circle.fill")
                            .font(.caption.weight(.bold))
                            .tracking(0.6)
                        Button("Resume Live Preview", action: viewModel.togglePreviewPaused)
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10))
                    .environment(\.colorScheme, .dark)
                }
                if case .countdown(let remaining, _) = viewModel.recordingState {
                    ZStack {
                        Color.black.opacity(0.68)
                        VStack(spacing: 2) {
                            Text("\(remaining)").font(.system(size: 56, weight: .bold, design: .rounded))
                            Text("Recording starts in…").font(.headline)
                        }
                        .foregroundStyle(.white)
                        .accessibilityElement(children: .combine)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()

            sourceToolbar
                .padding(.horizontal, 12)
                .frame(height: 41)

            Divider()

            sceneStrip
                .padding(.horizontal, 12)
                .frame(height: 36)
                .background(StudioStyle.surfaceSubtle)
        }
        .background(StudioStyle.surface)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay {
            let active = viewModel.streamState.isLive || viewModel.recordingState.isRecording
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(active ? Color.red.opacity(0.75) : StudioStyle.border, lineWidth: active ? 2 : 1)
                .allowsHitTesting(false)
        }
    }

    private var sceneStrip: some View {
        HStack(spacing: 6) {
            Label("Scenes", systemImage: "square.stack.3d.up")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
                .labelStyle(.titleAndIcon)

            ForEach(Array(viewModel.scenes.enumerated()), id: \.element.id) { index, scene in
                let isActive = viewModel.activeSceneID == scene.id
                Button {
                    viewModel.applyScene(scene)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: scene.symbolName)
                            .font(.caption2)
                        Text(scene.name)
                            .font(.caption.weight(isActive ? .semibold : .medium))
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(
                        isActive ? StudioStyle.accent.opacity(0.18) : StudioStyle.surface,
                        in: Capsule()
                    )
                    .overlay {
                        Capsule()
                            .strokeBorder(isActive ? StudioStyle.accent.opacity(0.7) : StudioStyle.border, lineWidth: 1)
                            .allowsHitTesting(false)
                    }
                    .foregroundStyle(isActive ? StudioStyle.accentInk : .primary)
                }
                .buttonStyle(.plain)
                .contextMenu {
                    Button("Save Current Layout to “\(scene.name)”") {
                        viewModel.saveCurrentLayoutToScene(scene.id)
                    }
                }
                .accessibilityLabel("Scene \(scene.name)")
                .accessibilityAddTraits(isActive ? .isSelected : [])
                .help("Switch to \(scene.name) (⌘\(index + 1)) · Right-click to save current layout")
            }

            Spacer(minLength: 4)

            if let activeID = viewModel.activeSceneID,
               let activeScene = viewModel.scenes.first(where: { $0.id == activeID }) {
                Button {
                    viewModel.saveCurrentLayoutToScene(activeID)
                } label: {
                    Label("Save", systemImage: "square.and.arrow.down")
                        .font(.caption2.weight(.medium))
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .help("Save current source, PiP, and mute settings into “\(activeScene.name)”")
            }
        }
    }

    private func monitorBadge(_ text: String, color: Color) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 5, height: 5)
            Text(text)
                .font(.caption2.weight(.bold))
                .tracking(0.5)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 2.5)
        .background(color.opacity(0.14), in: Capsule())
        .foregroundStyle(color)
    }

    private var sourceToolbar: some View {
        HStack(spacing: 8) {
            Menu {
                ForEach(StreamSourceMode.allCases) { mode in
                    Button { viewModel.sourceMode = mode } label: {
                        Label(mode.title, systemImage: viewModel.sourceMode == mode ? "checkmark" : mode.symbolName)
                    }
                }
            } label: {
                Label(viewModel.sourceMode.title, systemImage: viewModel.sourceMode.symbolName)
                    .font(.caption.weight(.semibold))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Switch stream mode")

            if viewModel.sourceMode.usesScreen {
                Divider().frame(height: 14)
                Button(action: viewModel.toggleScreenTargetMode) {
                    Label(viewModel.screenTargetMode.title, systemImage: viewModel.screenTargetMode == .display ? "display" : "macwindow")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Switch between full screen and single window (⌘⇧T)")
                sourcePicker
                if viewModel.sourceMode == .screenWithCameraPiP {
                    Menu {
                        ForEach(PiPPosition.allCases) { pos in
                            Button { viewModel.pipPosition = pos } label: {
                                Label(pos.title, systemImage: viewModel.pipPosition == pos ? "checkmark" : "rectangle.inset.bottomright.filled")
                            }
                        }
                    } label: {
                        Label(viewModel.pipPosition.title, systemImage: "pip.enter")
                            .font(.caption)
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .accessibilityLabel("Picture-in-Picture corner")
                    .help("Change camera Picture-in-Picture corner")
                }
                Spacer(minLength: 0)
                Button {
                    Task { await viewModel.refreshScreenSources() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .controlSize(.small)
                .disabled(viewModel.refreshingScreenSources)
                .accessibilityLabel("Refresh capture sources")
                .help("Refresh displays and windows (⌘⇧U)")
            } else {
                Divider().frame(height: 14)
                if !viewModel.cameras.isEmpty {
                    Picker("Camera", selection: Binding(
                        get: { viewModel.selectedCameraID ?? "" },
                        set: { viewModel.selectCamera($0.isEmpty ? nil : $0) }
                    )) {
                        ForEach(viewModel.cameras) { cam in
                            Text(cam.name).tag(cam.id)
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(maxWidth: 240)
                    .help("Choose which camera to capture")
                } else {
                    Text("No camera detected")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Button {
                    viewModel.mirrorCamera.toggle()
                } label: {
                    Label("Mirror", systemImage: "arrow.left.and.right.righttriangle.left.righttriangle.right")
                }
                .buttonStyle(.bordered)
                .tint(viewModel.mirrorCamera ? StudioStyle.accent : nil)
                .controlSize(.small)
                .accessibilityLabel("Mirror camera horizontally")
                .accessibilityValue(viewModel.mirrorCamera ? "On" : "Off")
                .help("Flip camera horizontally")
            }
        }
    }

    @ViewBuilder
    private var sourcePicker: some View {
        if viewModel.screenTargetMode == .display && !viewModel.displays.isEmpty {
            Picker("Screen", selection: Binding(get: { viewModel.selectedDisplayID }, set: viewModel.selectDisplay)) {
                if viewModel.selectedDisplayID == nil {
                    Text("Choose a display…").tag(nil as CGDirectDisplayID?)
                }
                ForEach(viewModel.displays) { display in
                    Text("\(display.name) (\(display.subtitleLabel))").tag(Optional(display.id))
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .controlSize(.small)
            .frame(maxWidth: 250)
            .help("Choose which screen to capture")
        } else if viewModel.screenTargetMode == .window {
            Picker("Window", selection: Binding(get: { viewModel.selectedWindowID }, set: viewModel.selectWindow)) {
                Text(viewModel.windows.isEmpty ? "No windows found…" : "Choose a window…").tag(nil as CGWindowID?)
                ForEach(viewModel.windows) { window in
                    Text(window.isOnScreen ? window.pickerLabel : "[Other Space] \(window.pickerLabel)")
                        .tag(Optional(window.id))
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .controlSize(.small)
            .frame(maxWidth: 260)
            .help("Choose which window to capture")
        }
    }

    private func notice(_ message: String, isError: Bool, dismiss: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            Image(systemName: isError ? "exclamationmark.octagon.fill" : "info.circle.fill")
                .foregroundStyle(isError ? .red : StudioStyle.accentInk)
            Text(message)
                .font(.callout)
                .lineLimit(3)
                .help(message)
                .textSelection(.enabled)
            Spacer(minLength: 0)
            Button(action: dismiss) { Image(systemName: "xmark") }
                .buttonStyle(.borderless)
                .accessibilityLabel("Dismiss message")
        }
        .padding(10)
        .background(StudioStyle.surface, in: RoundedRectangle(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(isError ? Color.red.opacity(0.55) : StudioStyle.border)
                .allowsHitTesting(false)
        }
    }
}

private struct PreviewPicture: View {
    @ObservedObject var preview: DisplayValue<CGImage?>
    @ObservedObject var viewModel: StreamViewModel
    let onOpenSources: () -> Void

    var body: some View {
        let issue = viewModel.captureSetupIssue
        if issue == nil, let image = preview.value {
            PreviewLayerView(image: image, accessibilityLabel: "\(viewModel.sourceMode.title) preview")
        } else {
            VStack(spacing: 11) {
                Image(systemName: viewModel.sourceMode == .cameraOnly ? "video.slash" : "display")
                    .font(.system(size: 25, weight: .medium))
                    .foregroundStyle(Color(red: 0.51, green: 0.95, blue: 0.83))
                    .frame(width: 53, height: 48)
                    .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 11))
                    .accessibilityHidden(true)
                Text(issue ?? "Waiting for the first preview frame.")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 360)
                HStack {
                    recoveryActions
                }
                .controlSize(.small)
            }
            .padding(12)
            .environment(\.colorScheme, .dark)
        }
    }

    @ViewBuilder
    private var recoveryActions: some View {
        if viewModel.sourceMode.usesScreen && !viewModel.hasScreenPermission {
            Button("Grant Screen Recording", action: viewModel.requestScreenPermission)
        } else if viewModel.sourceMode == .cameraOnly && !viewModel.hasCameraPermission {
            Button("Grant Camera Access", action: viewModel.requestCameraPermission)
        } else if viewModel.sourceMode == .cameraOnly && viewModel.selectedCameraID == nil {
            Button("Open Sources", action: onOpenSources)
        } else if viewModel.sourceMode.usesScreen && viewModel.screenTargetMode == .display &&
                    viewModel.selectedDisplayID == nil && !viewModel.displays.isEmpty {
            Button("Use Main Display", action: viewModel.selectPrimaryDisplay)
        } else if viewModel.sourceMode.usesScreen && viewModel.screenTargetMode == .window &&
                    viewModel.selectedWindow == nil {
            Button("Refresh Windows") { Task { await viewModel.refreshScreenSources() } }
                .disabled(viewModel.refreshingScreenSources)
            Button("Open Sources", action: onOpenSources)
        } else {
            Button("Retry Capture", action: viewModel.retryActiveCapture)
        }
    }
}

// Hardware-composited CALayer preview surface: avoids SwiftUI Image diffing & re-upload overhead
// on every live frame while maintaining crisp aspect-fit scaling.
private struct PreviewLayerView: NSViewRepresentable {
    let image: CGImage
    let accessibilityLabel: String

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.wantsLayer = true
        view.layer?.contentsGravity = .resizeAspect
        view.layer?.magnificationFilter = .linear
        view.layer?.minificationFilter = .trilinear
        view.setAccessibilityRole(.image)
        view.setAccessibilityLabel(accessibilityLabel)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        nsView.layer?.contents = image
        CATransaction.commit()
        nsView.setAccessibilityLabel(accessibilityLabel)
    }
}

// Pause preview only when the window is genuinely miniaturized, closed, or the app is hidden.
// Never pause solely on occlusionState (which can falsely report non-visible across Spaces,
// Stage Manager, popovers, or initial layout and freeze the preview on a static frame).
private struct PreviewWindowObserver: NSViewRepresentable {
    let viewModel: StreamViewModel

    func makeNSView(context: Context) -> ObserverView {
        let view = ObserverView()
        view.viewModel = viewModel
        return view
    }

    func updateNSView(_ nsView: ObserverView, context: Context) {
        nsView.viewModel = viewModel
        nsView.syncVisibility()
    }

    final class ObserverView: NSView {
        weak var viewModel: StreamViewModel?

        deinit {
            NotificationCenter.default.removeObserver(self)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let center = NotificationCenter.default
            center.removeObserver(self)
            if let window {
                for name in [NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification,
                             NSWindow.didBecomeKeyNotification, NSWindow.didBecomeMainNotification] {
                    center.addObserver(self, selector: #selector(visibilityChanged(_:)), name: name, object: window)
                }
                center.addObserver(self, selector: #selector(closing(_:)),
                                   name: NSWindow.willCloseNotification, object: window)
            }
            for name in [NSApplication.didHideNotification, NSApplication.didUnhideNotification,
                         NSApplication.didBecomeActiveNotification] {
                center.addObserver(self, selector: #selector(visibilityChanged(_:)), name: name, object: NSApp)
            }
            syncVisibility()
        }

        @objc private func visibilityChanged(_ notification: Notification) {
            syncVisibility()
        }

        func syncVisibility() {
            guard let window else { return }
            let visible = !window.isMiniaturized && !NSApp.isHidden
            viewModel?.setPreviewWindowVisible(visible)
        }

        @objc private func closing(_ notification: Notification) {
            viewModel?.setPreviewWindowVisible(false)
        }
    }
}
