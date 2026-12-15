import SwiftUI

struct ContentView: View {
    @ObservedObject var viewModel: StreamViewModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openWindow) private var openWindow
    @State private var slowSaveURL: URL?
    @State private var confirmForceStop = false

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            BroadcastStrip(viewModel: viewModel, openInspector: viewModel.openInspector)
            Divider()
            GeometryReader { bounds in
                HStack(spacing: 0) {
                    VStack(spacing: 0) {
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
                        if !viewModel.isFocusPreview {
                            SceneShelf(model: viewModel)
                            AudioMixerPanel(viewModel: viewModel)
                        }
                    }
                    .padding(.horizontal, bounds.size.width < 1050 ? 12 : 16)
                    .padding(.bottom, bounds.size.width < 1050 ? 10 : 14)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(StudioStyle.canvas)

                    if viewModel.inspectorVisible {
                        Divider()
                        InspectorSidebar(viewModel: viewModel, selectedTab: $viewModel.inspectorTab, outputRequest: viewModel.outputRequest)
                            .frame(width: min(390, max(312, bounds.size.width * 0.29)))
                    }
                }
            }
        }
        .background(StudioStyle.canvas)
        .onAppear {
            viewModel.revealStudio = { [openWindow] in
                NSApp.activate()
                openWindow(id: "main")
            }
        }
        .allowsHitTesting(!viewModel.showsCommands)
        .accessibilityHidden(viewModel.showsCommands)
        .overlay { if viewModel.showsCommands { QuickActionsPanel(model: viewModel) } }
        .disabled(viewModel.shuttingDown)
        .sheet(isPresented: Binding(get: { viewModel.studioTool != nil }, set: { if !$0 { viewModel.studioTool = nil } })) {
            StudioTools(model: viewModel)
        }
        .tint(StudioStyle.accentInk)
        .task(id: viewModel.recordingState == .stopping) {
            slowSaveURL = nil
            confirmForceStop = false
            guard viewModel.recordingState == .stopping, let url = viewModel.recorder.inProgressURL else { return }
            try? await Task.sleep(for: .seconds(15))
            guard !Task.isCancelled, viewModel.recordingState == .stopping,
                  viewModel.recorder.inProgressURL == url else { return }
            slowSaveURL = url
        }
        .confirmationDialog("Stop saving this recording?", isPresented: $confirmForceStop) {
            Button("Force Stop", role: .destructive) {
                guard viewModel.recordingState == .stopping, let slowSaveURL,
                      viewModel.recorder.inProgressURL == slowSaveURL else { return }
                viewModel.recorder.forceStop()
            }
            Button("Keep Waiting", role: .cancel) {}
        } message: {
            Text("Force stopping can leave an incomplete recording. If possible, wait for the file to finish saving.")
        }
    }

    private var header: some View {
        ViewThatFits(in: .horizontal) {
            headerContents(compact: false)
            headerContents(compact: true)
        }
    }

    private func headerContents(compact: Bool) -> some View {
        HStack(spacing: compact ? 8 : 12) {
            HStack(spacing: 3) {
                Button { viewModel.studioTool = .preflight } label: {
                    Label("Studio", systemImage: "switch.2")
                        .font(.body.weight(.medium)).frame(height: 30)
                        .padding(.horizontal, 9).contentShape(Rectangle())
                }.buttonStyle(.plain).help("Studio tools and preflight")
                if !compact {
                    Divider().frame(height: 16)
                    StudioIconButton(title: "Recording Library", symbol: "film.stack", shortcut: "⌘⇧O") {
                        viewModel.studioTool = .library
                    }
                    StudioIconButton(title: "Replay and Schedule", symbol: "clock.arrow.circlepath",
                                     selected: viewModel.replayActive || viewModel.schedule != nil) {
                        viewModel.studioTool = .recording
                    }
                }
            }
            .padding(.horizontal, 5).padding(.vertical, 2)
            .modifier(ControlSurface(shape: Capsule()))
            .fixedSize()
            Button { viewModel.showsCommands.toggle() } label: {
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass").font(.body.weight(.medium))
                    if !compact {
                        Text("Quick Actions").font(.callout)
                        KeyCap(text: "⌘K")
                    }
                }
                .padding(.horizontal, 10).frame(height: 34)
                .background(.primary.opacity(0.055), in: Capsule())
                .contentShape(Capsule())
            }
            .accessibilityLabel("Quick Actions").help("Search commands and scenes (⌘K)").buttonStyle(.plain)
            Spacer(minLength: 2)
            statusPill
            if viewModel.streamState.isLive {
                Text(viewModel.elapsedTimeText)
                    .font(.system(.body, design: .monospaced).weight(.medium))
                    .accessibilityLabel("Stream duration \(viewModel.elapsedTimeText)")
            }
            if let schedule = viewModel.schedule {
                let time = schedule.running ? schedule.end : schedule.start
                let action = schedule.running ? "Recording stops" : "Recording starts"
                Button { viewModel.studioTool = .recording } label: {
                    if compact {
                        Image(systemName: "clock.badge.checkmark")
                    } else {
                        Label(time.formatted(date: .omitted, time: .shortened), systemImage: schedule.running ? "timer" : "clock.badge.checkmark")
                            .labelStyle(.titleAndIcon).font(.callout.monospacedDigit()).fixedSize()
                    }
                }
                .help("\(action) at \(time.formatted())")
                .accessibilityLabel("\(action) at \(time.formatted())")
            }

            Divider().frame(height: 22)
            if viewModel.recordingState.isRecording || viewModel.recordingState.isPaused {
                recordingStatus(compact: compact)
                Button(action: viewModel.togglePauseRecording) {
                    Image(systemName: viewModel.recordingState.isPaused ? "play.fill" : "pause.fill")
                        .frame(width: 14)
                }
                .accessibilityLabel(viewModel.recordingState.isPaused ? "Resume recording" : "Pause recording")
                .help(viewModel.recordingState.isPaused ? "Resume recording (⌘⇧P)" : "Pause recording (⌘⇧P)")
            }

            if slowSaveURL != nil, viewModel.recordingState == .stopping {
                Button("Force Stop…", role: .destructive) { confirmForceStop = true }
                    .help("Saving is taking longer than expected. Stop only if FFmpeg is stuck.")
            } else {
                Button(action: viewModel.toggleRecording) {
                    HStack(spacing: 6) {
                        Image(systemName: viewModel.recordingState.isActive ? "stop.circle.fill" : "record.circle")
                            .foregroundStyle(StudioStyle.dangerInk)
                        Text(recordButtonTitle)
                    }.fixedSize()
                }
                .disabled(viewModel.recordingState == .stopping ||
                          (!viewModel.recordingState.isActive && !viewModel.canStartRecording))
                .tint(Color.primary)
                .help(recordingHelp)
            }

            Button(action: streamAction) {
                Label(streamButtonTitle, systemImage: viewModel.streamState.isActive ? "stop.fill" : "dot.radiowaves.left.and.right")
                    .fixedSize()
                    .frame(minWidth: 80)
                    .foregroundStyle(.white)
            }
            .buttonStyle(.borderedProminent)
            .fixedSize()
            .tint(viewModel.streamState.isActive ? StudioStyle.stopButton : StudioStyle.startButton)
            .disabled(viewModel.streamState == .stopping)
            .help(viewModel.streamState.isActive ? "Stop streaming (⌘⇧L)" :
                  viewModel.streamSetupIssue ?? (viewModel.reviewBeforeLive ? "Review before going live (⌘⇧L)" : "Start streaming (⌘⇧L)"))
            StudioIconButton(title: viewModel.inspectorVisible ? "Hide Inspector" : "Show Inspector",
                             symbol: "sidebar.right", selected: viewModel.inspectorVisible, shortcut: "⌘⌥I") {
                viewModel.toggleInspector()
            }
        }
        .buttonStyle(.bordered)
        .controlSize(compact ? .regular : .large)
        .lineLimit(1)
        .fontWeight(.medium)
        .padding(.horizontal, compact ? 12 : 16)
        .frame(height: 56)
        .background(StudioStyle.canvas)
    }

    private func streamAction() {
        if !viewModel.streamState.isActive, let issue = viewModel.streamSetupIssue {
            if viewModel.detectedFFmpegPath == nil {
                viewModel.openOutput(.engine)
            } else {
                viewModel.openInspector(viewModel.captureSetupIssue == nil ? .destinations : .sources)
            }
            viewModel.statusBanner = issue
        } else {
            viewModel.toggleStream()
        }
    }

    private var replayControl: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let buffered = viewModel.replayBufferedSeconds
            let waiting = viewModel.replayStopping || buffered == 0
            let title = viewModel.replaySaving ? "Saving…" : viewModel.replayStopping ? "Stopping…" : "Replay \(buffered)s"
            Button(action: viewModel.saveReplay) {
                Label(title, systemImage: "gobackward")
                    .monospacedDigit().font(.caption).fixedSize()
            }
            .disabled(waiting || viewModel.replaySaving)
            .contextMenu { ReplayClipMenu(model: viewModel, buffered: buffered) }
            .help("Save the last \(buffered) seconds of replay (⌘⇧S). Right-click for a shorter clip.")
            .accessibilityLabel("Save replay, \(buffered) seconds buffered")
        }
    }

    private func recordingStatus(compact: Bool) -> some View {
        HStack(spacing: 5) {
            Image(systemName: viewModel.recordingState.isPaused ? "pause.fill" : "record.circle.fill")
                .foregroundStyle(viewModel.recordingState.isPaused ? .orange : .red)
            Text(viewModel.recordingState.isPaused ? "Paused" : "REC")
                .fontWeight(.bold)
            Text(viewModel.recordingElapsedText)
            if !viewModel.recordingFileSizeText.isEmpty && !compact {
                Text(viewModel.recordingFileSizeText)
                    .foregroundStyle(.secondary)
            }
        }
        .font(.callout.monospacedDigit())
        .fixedSize()
        .accessibilityElement(children: .combine)
        .help(viewModel.recordingCapacity)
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
        case .idle, .error:
            if viewModel.streamSetupIssue != nil { return "Set Up Stream" }
            return viewModel.reviewBeforeLive ? "Review Live…" : "Go Live"
        case .starting: return "Cancel Start"
        case .live: return "Stop Stream"
        case .reconnecting: return "Cancel Retry"
        case .stopping: return "Stopping…"
        }
    }

    private var statusPill: some View {
        let (label, color): (String, Color) = {
            switch viewModel.streamState {
            case .idle: return ("OFFLINE", .secondary)
            case .starting: return viewModel.hasNoLiveOutput ? ("NO OUTPUT", .orange) : ("CONNECTING", .orange)
            case .live: return viewModel.hasNoLiveOutput ? ("NO OUTPUT", .orange) : ("SENDING", .red)
            case .reconnecting(let attempt, let limit): return ("RECONNECT \(attempt)/\(limit)", .orange)
            case .stopping: return ("STOPPING", .orange)
            case .error: return ("ERROR", .red)
            }
        }()
        return HStack(spacing: 6) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(label)
                .font(.system(size: 11, weight: .bold))
                .tracking(0.45)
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
            HStack(spacing: 7) {
                sourceMenu
                if viewModel.replayActive || viewModel.replaySaving {
                    replayControl.buttonStyle(.bordered).controlSize(.small)
                }
                Spacer(minLength: 4)
                Button { viewModel.openOutput(.video) } label: {
                    Text(verbatim: "\(viewModel.qualityPreset.resolution) · \(viewModel.qualityPreset.fps) fps")
                        .font(.callout.monospacedDigit()).foregroundStyle(StudioStyle.secondaryInk)
                        .fixedSize().frame(height: 30).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Open output preset settings")
                .help("Selected studio preset · \(viewModel.encoderPreference.title)")
                Divider().frame(height: 16)
                HStack(spacing: 1) {
                    Button { viewModel.guidesVisible.toggle() } label: {
                        Image(systemName: "grid").font(.system(size: 14, weight: .medium))
                            .frame(width: 25, height: 30).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(viewModel.guidesVisible ? "Hide guides" : "Show guides")
                    .help("Toggle preview guides (⌘⇧G)")
                    Menu {
                        ForEach(PreviewGuide.allCases) { guide in
                            Toggle(isOn: Binding(get: { viewModel.visibleGuides.contains(guide) },
                                                 set: { _ in viewModel.toggleGuide(guide) })) {
                                Label(guide.title, systemImage: guide.symbol)
                            }
                        }
                        Divider()
                        Text("Preview only · excluded from video and snapshots")
                    } label: {
                        Image(systemName: "chevron.down").font(.caption.bold()).frame(width: 16, height: 30)
                    }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .accessibilityLabel("Choose preview guides").help("Choose preview guides")
                }
                .foregroundStyle(viewModel.guidesVisible ? StudioStyle.accentInk : Color.primary)
                .background(viewModel.guidesVisible ? StudioStyle.accent.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 8))
                StudioIconButton(title: "Save Preview as PNG", symbol: "camera", shortcut: "⌘⇧E",
                                 action: viewModel.exportPreview)
                    .disabled(viewModel.captureSetupIssue != nil || viewModel.savingPreview)
                StudioIconButton(title: viewModel.isPreviewManuallyPaused ? "Resume Preview" : "Pause Preview",
                                 symbol: viewModel.isPreviewManuallyPaused ? "play.fill" : "pause.fill",
                                 selected: viewModel.isPreviewManuallyPaused, action: viewModel.togglePreviewPaused)
                StudioIconButton(title: viewModel.isFocusPreview ? "Exit Focus" : "Focus Preview",
                                 symbol: viewModel.isFocusPreview ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                                 shortcut: "⌘⇧F", action: toggleFocus)
            }
            .frame(height: 42)
            ZStack {
                StudioStyle.monitor
                PreviewPicture(preview: viewModel.previewDisplay, viewModel: viewModel) {
                    viewModel.openInspector(.sources)
                }
                .background(PreviewWindowObserver(viewModel: viewModel))
                .onTapGesture(count: 2, perform: toggleFocus)
                if viewModel.isPreviewManuallyPaused {
                    VStack(spacing: 8) {
                        Label("PREVIEW PAUSED", systemImage: "pause.circle.fill")
                            .font(.caption.weight(.bold))
                            .tracking(0.6)
                        Button("Resume Live Preview", action: viewModel.togglePreviewPaused)
                            .buttonStyle(.borderedProminent).tint(StudioStyle.startButton)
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
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(.primary.opacity(0.12), lineWidth: 1).allowsHitTesting(false)
            }
        }
    }

    private func toggleFocus() {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
            viewModel.isFocusPreview.toggle()
        }
    }

    private var sourceMenu: some View {
        Menu {
            Picker("Mode", selection: Binding(get: { viewModel.sourceMode }, set: viewModel.chooseMode)) {
                ForEach(StreamSourceMode.allCases) { mode in Label(mode.title, systemImage: mode.symbolName).tag(mode) }
            }.pickerStyle(.inline)
            Divider()
            if viewModel.sourceMode.usesScreen && viewModel.hasScreenPermission {
                Picker("Capture", selection: Binding(get: { viewModel.screenTargetMode }, set: viewModel.selectScreenTargetMode)) {
                    ForEach(ScreenCaptureTargetMode.allCases) { target in Text(target.title).tag(target) }
                }
                if viewModel.screenTargetMode == .display {
                    ForEach(viewModel.displays) { display in
                        Button { viewModel.selectDisplay(display.id) } label: {
                            Label(display.name, systemImage: viewModel.selectedDisplayID == display.id ? "checkmark" : "display")
                        }
                    }
                } else {
                    ForEach(viewModel.windows) { window in
                        Button { viewModel.selectWindow(window.id) } label: {
                            Label(window.pickerLabel, systemImage: viewModel.selectedWindowID == window.id ? "checkmark" : "macwindow")
                        }
                    }
                }
                Button("Refresh Sources") { Task { await viewModel.refreshScreenSources() } }
                    .disabled(viewModel.refreshingScreenSources)
            }
            if viewModel.sourceMode.usesCamera && viewModel.hasCameraPermission {
                Picker("Camera", selection: Binding(get: { viewModel.selectedCameraID }, set: viewModel.selectCamera)) {
                    if viewModel.selectedCameraID == nil { Text("Select a camera").tag(nil as String?) }
                    ForEach(viewModel.cameras) { device in Text(device.name).tag(Optional(device.id)) }
                }
                Toggle("Mirror Camera", isOn: $viewModel.mirrorCamera)
                if viewModel.sourceMode == .screenWithCameraPiP {
                    Picker("Corner", selection: $viewModel.pipPosition) {
                        ForEach(PiPPosition.allCases) { position in Text(position.title).tag(position) }
                    }
                }
            }
            if viewModel.sourceMode == .slate {
                Button("Edit Layers…") { viewModel.studioTool = .scenes }
            }
            Divider()
            Button("Show Sources") { viewModel.openInspector(.sources) }
        } label: {
            HStack(spacing: 7) {
                Image(systemName: viewModel.sourceMode.symbolName)
                    .foregroundStyle(StudioStyle.accentInk)
                Text(viewModel.activeSourceSummary).font(.headline)
                    .lineLimit(1).truncationMode(.middle)
                Image(systemName: "chevron.down").font(.caption.bold()).foregroundStyle(.secondary)
            }
            .frame(height: 30)
            .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton).menuIndicator(.visible)
        .fixedSize(horizontal: false, vertical: true).frame(maxWidth: 220, alignment: .leading)
        .foregroundStyle(Color.primary)
        .accessibilityLabel("Preview source, \(viewModel.activeSourceSummary)")
        .help("\(viewModel.activeSourceSummary) · Change capture source")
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
        .padding(9)
        .background(StudioStyle.surface, in: RoundedRectangle(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(isError ? Color.red.opacity(0.55) : StudioStyle.border)
                .allowsHitTesting(false)
        }
        .padding(.top, 6)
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
                .overlay {
                    let size = CGSize(width: image.width, height: image.height)
                    if viewModel.guidesVisible {
                        PreviewGrid(guides: viewModel.visibleGuides, image: size)
                    }
                    if viewModel.sourceMode == .screenWithCameraPiP, !viewModel.isPreviewManuallyPaused,
                       viewModel.hasCameraPermission, viewModel.captured.hasCameraFrame,
                       viewModel.selectedCameraID != nil, viewModel.captured.cameraID == viewModel.selectedCameraID {
                        CameraPlacement(model: viewModel, image: size)
                    }
                }
        } else {
            ZStack {
                LinearGradient(colors: [Color(red: 0.14, green: 0.18, blue: 0.26), StudioStyle.monitor],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                VStack(spacing: 10) {
                    let screen = viewModel.sourceMode.usesScreen && !viewModel.hasScreenPermission
                    let camera = viewModel.sourceMode == .cameraOnly && !viewModel.hasCameraPermission
                    Image(systemName: camera ? "video" : "rectangle.on.rectangle")
                        .font(.system(size: 34, weight: .medium))
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(Color(red: 0.55, green: 0.77, blue: 1))
                        .accessibilityHidden(true)
                    Text(screen ? "Share your screen" : camera ? "Connect your camera" : "Preview")
                        .font(.title2.weight(.semibold)).foregroundStyle(.white)
                    Text(screen ? "Allow screen recording to preview a display or window." :
                         camera ? "Allow camera access to preview video." : issue ?? "Waiting for the first frame…")
                        .font(.body).foregroundStyle(.white.opacity(0.8))
                        .multilineTextAlignment(.center).frame(maxWidth: 390)
                    HStack(spacing: 10) {
                        recoveryActions
                        if !viewModel.isEncodingActive, viewModel.layers.isEmpty, screen || camera {
                            Button("Try a Muted Slate", action: viewModel.tryPracticeSlate)
                                .help("Preview a Starting Soon card without sharing your screen or camera")
                        }
                    }.padding(.top, 5)
                }
                .padding(12)
            }
            .environment(\.colorScheme, .dark)
        }
    }

    @ViewBuilder
    private var recoveryActions: some View {
        if viewModel.sourceMode.usesScreen && !viewModel.hasScreenPermission {
            Button("Allow Screen Recording", action: viewModel.requestScreenPermission).buttonStyle(.borderedProminent).tint(StudioStyle.startButton)
        } else if viewModel.sourceMode == .cameraOnly && !viewModel.hasCameraPermission {
            Button("Allow Camera", action: viewModel.requestCameraPermission).buttonStyle(.borderedProminent).tint(StudioStyle.startButton)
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
struct PreviewLayerView: NSViewRepresentable {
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
