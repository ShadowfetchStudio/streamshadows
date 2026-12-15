import SwiftUI
import AppKit
import Combine

enum InspectorTab: String, CaseIterable, Identifiable {
    case sources = "Sources"
    case destinations = "Destinations"
    case output = "Output"

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .sources: "rectangle.on.rectangle"
        case .destinations: "antenna.radiowaves.left.and.right"
        case .output: "slider.horizontal.3"
        }
    }
}

struct InspectorSidebar: View {
    @ObservedObject var viewModel: StreamViewModel
    @Binding var selectedTab: InspectorTab
    let outputRequest: Int
    @State private var revealedKeys: Set<StreamingPlatform> = []
    @State private var windowSearchText: String = ""

    var body: some View {
        VStack(spacing: 0) {
            Picker("Inspector", selection: $selectedTab) {
                ForEach(InspectorTab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 12).frame(height: 44)

            ScrollViewReader { scroll in
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        switch selectedTab {
                        case .sources:
                            sourcesSection
                        case .destinations:
                            DestinationsPanel(viewModel: viewModel, revealedKeys: $revealedKeys)
                        case .output:
                            outputSection.id(OutputSection.top)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                }
                .id(selectedTab)
                .onChange(of: outputRequest, initial: true) {
                    guard selectedTab == .output else { return }
                    scroll.scrollTo(viewModel.outputSection, anchor: .top)
                }
                .onChange(of: selectedTab) { _, tab in
                    if tab != .output { viewModel.outputSection = .top }
                }
                .onChange(of: viewModel.destinationRequest, initial: true) {
                    if selectedTab == .destinations, let platform = viewModel.destinationRequest {
                        scroll.scrollTo(platform, anchor: .top)
                    }
                }
                .onChange(of: viewModel.visiblePlatforms) { previous, current in
                    if selectedTab == .destinations, let added = current.first(where: { !previous.contains($0) }) {
                        scroll.scrollTo(added, anchor: .top)
                    }
                }
            }
            .groupBoxStyle(InspectorGroupStyle())
        }
        .background(StudioStyle.canvas)
        .onChange(of: selectedTab) { _, tab in
            if tab != .destinations { revealedKeys.removeAll() }
        }
        .onChange(of: viewModel.isEncodingActive) { _, active in
            if active { revealedKeys.removeAll() }
        }
        .onChange(of: viewModel.showsCommands || viewModel.studioTool != nil) { _, covered in
            if covered { revealedKeys.removeAll() }
        }
        .task(id: revealedKeys) {
            guard !revealedKeys.isEmpty else { return }
            try? await Task.sleep(for: .seconds(20))
            if !Task.isCancelled { revealedKeys.removeAll() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            revealedKeys.removeAll()
        }
    }

    // MARK: - Sources Tab

    private var sourcesSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    sectionTitle("Source", icon: "rectangle.on.rectangle")
                    Spacer()
                    Button("Layers…") { viewModel.studioTool = .scenes }.buttonStyle(.borderless)
                        .help("Edit text, images and browser layers")
                }
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 7) {
                    ForEach(StreamSourceMode.allCases) { mode in
                        let selected = viewModel.sourceMode == mode
                        Button { viewModel.chooseMode(mode) } label: {
                            HStack(spacing: 6) {
                                Image(systemName: mode.symbolName).frame(width: 18)
                                Text(mode.title).lineLimit(1)
                            }
                            .font(.callout.weight(.medium))
                            .frame(maxWidth: .infinity, minHeight: 36)
                            .foregroundStyle(selected ? Color.white : .primary)
                            .background(selected ? StudioStyle.startButton : StudioStyle.surface, in: RoundedRectangle(cornerRadius: 10))
                            .overlay {
                                RoundedRectangle(cornerRadius: 10).strokeBorder(selected ? .clear : StudioStyle.border, lineWidth: 1)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .help(mode == .slate ? "Switch to a title card and mute both sources" : "Switch to \(mode.title)")
                    }
                }
            }

            if viewModel.sourceMode == .slate {
                GroupBox {
                    VStack(alignment: .leading, spacing: 8) {
                        sectionTitle("Slate", icon: "text.rectangle")
                        Text("A title card uses your layers without a display or camera. Check the mixer before speaking.")
                            .font(.callout).foregroundStyle(StudioStyle.secondaryInk)
                        Button("Edit Slate…") { viewModel.studioTool = .scenes }
                    }
                }
            }

            if viewModel.sourceMode.usesScreen && viewModel.hasScreenPermission {
                GroupBox {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            sectionTitle(
                                viewModel.screenTargetMode == .display ? "Display" : "Window",
                                icon: viewModel.screenTargetMode == .display ? "display.2" : "macwindow"
                            )
                            Spacer()
                            Button {
                                Task { await viewModel.refreshScreenSources() }
                            } label: {
                                Image(systemName: "arrow.clockwise")
                            }
                            .buttonStyle(.borderless)
                            .disabled(viewModel.refreshingScreenSources)
                            .accessibilityLabel("Refresh capture sources")
                            .help("Refresh displays and windows")
                        }

                        Picker("Capture Target", selection: Binding(
                            get: { viewModel.screenTargetMode },
                            set: { viewModel.selectScreenTargetMode($0) }
                        )) {
                            ForEach(ScreenCaptureTargetMode.allCases) { target in
                                Text(target.title).tag(target)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()

                        if viewModel.screenTargetMode == .display {
                            if viewModel.displays.isEmpty {
                                Text("No displays detected.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            } else {
                                if viewModel.selectedDisplayID == nil {
                                    HStack(spacing: 8) {
                                        Image(systemName: "exclamationmark.triangle.fill")
                                            .foregroundStyle(.orange)
                                            .font(.caption)
                                        Text("Saved display unavailable.")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                        Spacer()
                                        Button("Use Main") {
                                            viewModel.selectPrimaryDisplay()
                                        }
                                        .buttonStyle(.borderedProminent)
                                        .tint(StudioStyle.startButton)
                                        .controlSize(.mini)
                                    }
                                    .padding(8)
                                    .background(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .fill(Color.orange.opacity(0.12))
                                    )
                                }

                                VStack(spacing: 6) {
                                    ForEach(viewModel.displays) { display in
                                        let isSelected = display.id == viewModel.selectedDisplayID
                                        let isLiveFrame = isSelected && viewModel.captured.displayID == display.id && viewModel.captured.hasScreenFrame
                                        Button {
                                            viewModel.selectDisplay(display.id)
                                        } label: {
                                            HStack(spacing: 9) {
                                                Image(systemName: "display")
                                                    .font(.body.weight(.medium))
                                                    .foregroundStyle(isSelected ? StudioStyle.accentInk : Color.secondary)
                                                    .frame(width: 30, height: 30)
                                                    .background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 7))
                                                VStack(alignment: .leading, spacing: 3) {
                                                    Text(display.name)
                                                        .font(.callout.weight(.semibold))
                                                        .lineLimit(2)
                                                    Text(display.subtitleLabel)
                                                        .font(.caption.monospacedDigit())
                                                        .foregroundStyle(.secondary)
                                                }
                                                Spacer(minLength: 3)
                                                if isSelected { selectionIndicator(hasFrame: isLiveFrame) }
                                            }
                                            .modifier(CaptureRowSurface(selected: isSelected))
                                        }
                                        .buttonStyle(.plain)
                                        .accessibilityLabel(display.name)
                                        .accessibilityValue(isSelected
                                            ? "\(display.subtitleLabel), \(isLiveFrame ? "receiving video" : "waiting for video")"
                                            : display.subtitleLabel)
                                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                                        .help(isSelected ? "Retry capture from \(display.name)" : "Switch capture to \(display.name)")
                                    }
                                }
                            }

                            Toggle("Hide StreamShadows from capture", isOn: $viewModel.excludeSelfFromCapture)
                                .font(.callout)
                                .help("Hide the studio window when capturing its display")
                        } else {
                            if viewModel.windows.isEmpty {
                                VStack(alignment: .leading, spacing: 8) {
                                    Text("No shareable windows found. Open an app or game, then click Refresh.")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    Button {
                                        Task { await viewModel.refreshScreenSources() }
                                    } label: {
                                        Label("Refresh Windows", systemImage: "arrow.clockwise")
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                    .disabled(viewModel.refreshingScreenSources)
                                }
                            } else {
                                // Search filter for fast window selection
                                HStack(spacing: 6) {
                                    Image(systemName: "magnifyingglass")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    TextField("Filter windows…", text: $windowSearchText)
                                        .textFieldStyle(.plain)
                                        .font(.callout)
                                        .accessibilityLabel("Filter windows")
                                    if !windowSearchText.isEmpty {
                                        Button {
                                            windowSearchText = ""
                                        } label: {
                                            Image(systemName: "xmark.circle.fill")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                        .buttonStyle(.plain)
                                        .accessibilityLabel("Clear window filter")
                                    }
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background(
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .fill(StudioStyle.canvas)
                                )

                                let filteredWindows = viewModel.windows.filter { $0.matchesSearch(windowSearchText) }
                                if filteredWindows.isEmpty {
                                    Text("No windows match \"\(windowSearchText)\".")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .padding(.vertical, 4)
                                } else {
                                    ScrollView {
                                        LazyVStack(spacing: 5) {
                                            ForEach(filteredWindows) { win in
                                                windowCard(for: win)
                                            }
                                        }
                                    }
                                    .frame(maxHeight: 260)
                                }
                            }

                            Text("Games on another Space are labeled “Other Space.” For exclusive fullscreen, choose Full Screen.")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }

                    }
                }
            }

            // Camera selection (optional or primary)
            if viewModel.sourceMode.usesCamera && viewModel.hasCameraPermission {
                GroupBox {
                    VStack(alignment: .leading, spacing: 10) {
                        sectionTitle("Camera", icon: "video")

                        if viewModel.cameras.isEmpty {
                            Text("No camera detected.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            Picker("Select Camera", selection: Binding(
                                get: { viewModel.selectedCameraID ?? "" },
                                set: { viewModel.selectCamera($0.isEmpty ? nil : $0) }
                            )) {
                                ForEach(viewModel.cameras) { cam in
                                    Text(cam.name).tag(cam.id)
                                }
                            }
                            .labelsHidden()
                        }

                        Toggle("Mirror Camera Horizontally", isOn: $viewModel.mirrorCamera)
                            .font(.callout)

                        if viewModel.sourceMode == .screenWithCameraPiP {
                            Divider()
                            VStack(alignment: .leading, spacing: 8) {
                                Text("Picture-in-Picture Placement")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)

                                Picker("Corner", selection: $viewModel.pipPosition) {
                                    ForEach(PiPPosition.allCases) { pos in
                                        Text(pos.title).tag(pos)
                                    }
                                }
                                .pickerStyle(.menu)

                                Picker("Size", selection: $viewModel.pipSize) {
                                    ForEach(PiPSize.allCases) { size in
                                        Text(size.title).tag(size)
                                    }
                                }
                                .pickerStyle(.segmented)

                                Picker("Shape", selection: $viewModel.pipShape) {
                                    ForEach(PiPShape.allCases) { shape in
                                        Text(shape.title).tag(shape)
                                    }
                                }
                                .pickerStyle(.segmented)
                            }
                        }
                    }
                }
            }

            // Permissions checklist
            GroupBox {
                VStack(alignment: .leading, spacing: 11) {
                    sectionTitle("Permissions", icon: "lock.shield")

                    permissionRow(
                        title: "Screen Recording",
                        granted: viewModel.hasScreenPermission,
                        action: { viewModel.requestScreenPermission() },
                        settingsPane: "Privacy_ScreenCapture",
                        previewAsks: viewModel.sourceMode.usesScreen
                    )
                    permissionRow(
                        title: "Camera",
                        granted: viewModel.hasCameraPermission,
                        action: { viewModel.requestCameraPermission() },
                        settingsPane: "Privacy_Camera",
                        previewAsks: viewModel.sourceMode == .cameraOnly
                    )
                    permissionRow(
                        title: "Microphone",
                        granted: viewModel.hasMicPermission,
                        action: { viewModel.requestMicPermission() },
                        settingsPane: "Privacy_Microphone"
                    )
                }
            }
        }
    }

    private func windowCard(for win: WindowOption) -> some View {
        let isSelected = viewModel.selectedWindow?.identifies(win) == true
        let isLiveFrame = isSelected && viewModel.captured.window?.identifies(win) == true && viewModel.captured.hasScreenFrame
        let appIcon = viewModel.cachedAppIcon(for: win.processID)
        return Button {
            viewModel.selectWindow(win.id)
        } label: {
            HStack(spacing: 9) {
                if let appIcon {
                    Image(nsImage: appIcon)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 28, height: 28)
                        .accessibilityHidden(true)
                } else {
                    Image(systemName: "macwindow")
                        .foregroundStyle(.secondary)
                        .frame(width: 28)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(win.appName)
                        .font(.callout.weight(.semibold))
                        .lineLimit(1)
                    if !win.title.isEmpty {
                        Text(win.title)
                            .font(.caption)
                            .lineLimit(2)
                            .truncationMode(.middle)
                    }
                    Text(win.isOnScreen ? win.resolutionLabel : "\(win.resolutionLabel) · Other Space")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 3)
                if isSelected { selectionIndicator(hasFrame: isLiveFrame) }
            }
            .modifier(CaptureRowSurface(selected: isSelected))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(win.pickerLabel)
        .accessibilityValue(isSelected ? (isLiveFrame ? "Receiving video" : "Waiting for video") : "")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .help(isSelected ? "Retry capture from \(win.displayLabel)" : "Capture \(win.displayLabel)")
    }

    private func selectionIndicator(hasFrame: Bool) -> some View {
        Image(systemName: hasFrame ? "checkmark.circle.fill" : "hourglass")
            .font(.callout.weight(.semibold))
            .foregroundStyle(hasFrame ? StudioStyle.accentInk : Color.secondary)
            .accessibilityHidden(true)
    }

    private func sectionTitle(_ title: String, icon: String) -> some View {
        HStack(spacing: 7) {
            Image(systemName: icon)
                .foregroundStyle(StudioStyle.accentInk)
                .accessibilityHidden(true)
            Text(title).accessibilityAddTraits(.isHeader)
        }
        .font(.headline)
    }

    private func permissionRow(
        title: String,
        granted: Bool,
        action: @escaping () -> Void,
        settingsPane: String,
        previewAsks: Bool = false
    ) -> some View {
        HStack {
            Image(systemName: granted ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(granted ? StudioStyle.healthyInk : StudioStyle.secondaryInk)
                .accessibilityHidden(true)
            Text(title).font(.callout)
            Spacer(minLength: 4)
            if granted {
                Text("Allowed").font(.callout).foregroundStyle(StudioStyle.secondaryInk)
            } else {
                if !previewAsks {
                    Button("Allow", action: action).controlSize(.small)
                        .accessibilityLabel("Allow \(title)")
                }
                Button { viewModel.openSystemSettingsPrivacy(settingsPane) } label: {
                    Image(systemName: "gearshape").frame(width: 22, height: 20)
                }
                .buttonStyle(.borderless)
                .help("Open \(title) in System Settings")
                .accessibilityLabel("Open \(title) settings")
            }
        }
    }

    // MARK: - Output Tab

    private var outputSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            if viewModel.streamState.isActive || viewModel.telemetry.framesSent > 0 || viewModel.uplinkHistory.hasMeasurements {
                UplinkDiagnostics(telemetry: viewModel.telemetry, history: viewModel.uplinkHistory,
                                  state: viewModel.streamState)
            }
            GroupBox {
                VStack(alignment: .leading, spacing: 10) {
                    sectionTitle("Video quality", icon: "slider.horizontal.3")

                    if viewModel.isEncodingActive {
                        LabeledContent("Preset", value: viewModel.qualityPreset.rawValue)
                        LabeledContent("Encoder", value: viewModel.encoderPreference == .hardwareVideoToolbox ? "VideoToolbox" : "x264")
                        Label("Stop streaming, recording and replay to change video settings.", systemImage: "lock")
                            .font(.caption).foregroundStyle(.secondary)
                    } else {
                        Picker("Canvas orientation", selection: Binding(
                            get: { viewModel.qualityPreset.portrait }, set: viewModel.selectOrientation
                        )) {
                            Text("Landscape").tag(false)
                            Text("Portrait").tag(true)
                        }
                        .pickerStyle(.segmented).labelsHidden()
                        .help("Switch the canvas orientation. Restores your last size and frame rate for this orientation.")
                        Picker("Preset", selection: $viewModel.qualityPreset) {
                            ForEach(VideoQualityPreset.allCases.filter { $0.portrait == viewModel.qualityPreset.portrait }) { preset in
                                Text("\(preset.resolution) · \(preset.fps) fps · \(preset.videoBitrateKbps.formatted()) kbps").tag(preset)
                            }
                        }
                        .labelsHidden()
                        Text("Encoder").font(.subheadline.weight(.semibold))
                        Picker("Encoder", selection: $viewModel.encoderPreference) {
                            Text("VideoToolbox").tag(VideoEncoderPreference.hardwareVideoToolbox)
                            Text("x264").tag(VideoEncoderPreference.softwareX264)
                        }
                        .pickerStyle(.segmented).labelsHidden()
                        .help("VideoToolbox uses Apple hardware. x264 uses the CPU.")
                    }

                    if viewModel.sourceMode.usesScreen {
                        Toggle("Crop screen to fill canvas", isOn: $viewModel.fillScreen)
                            .help("Center-crops the screen to the output aspect ratio.")
                    }
                    Toggle("Performance mode", isOn: $viewModel.performanceMode)
                        .help("Limits preview to 12 fps and 640 pixels on the long edge. Output quality is unchanged.")

                    if viewModel.streamState.isActive {
                        LabeledContent("Stream latency", value: viewModel.latencyMode.shortLabel)
                    } else {
                        Text("Stream latency").font(.subheadline.weight(.semibold))
                        Picker("Stream latency", selection: $viewModel.latencyMode) {
                            ForEach(StreamLatencyMode.allCases) { mode in Text(mode.shortLabel).tag(mode) }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                    }

                    Text(viewModel.latencyMode.summary)
                        .font(.caption)
                        .foregroundStyle(StudioStyle.secondaryInk)

                    Toggle("Auto-reconnect on stream drop", isOn: $viewModel.autoReconnectEnabled)
                        .disabled(viewModel.streamState.isActive)
                        .help("Set before starting a stream. Each destination retries independently.")
                        .font(.callout)
                        .padding(.top, 4)
                }
            }.id(OutputSection.video)

            GroupBox {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        sectionTitle("Local recording", icon: "record.circle")
                        Spacer()
                        if viewModel.recordingState.isRecording || viewModel.recordingState.isPaused {
                            Text(viewModel.recordingElapsedText)
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(viewModel.recordingState.isPaused ? .orange : .red)
                        }
                    }

                    HStack {
                        Button("Library") { viewModel.studioTool = .library }
                        Button("Recording Tools…") { viewModel.studioTool = .recording }
                    }
                    if !viewModel.recordingCapacity.isEmpty {
                        Text(viewModel.recordingCapacity).font(.caption.monospacedDigit())
                    }
                    Picker("Format", selection: $viewModel.recordingFormat) {
                        ForEach(RecordingFormat.allCases) { fmt in
                            Text(fmt.title).tag(fmt)
                        }
                    }
                    .disabled(viewModel.recordingState.isActive)

                    Toggle("Add desktop and microphone tracks", isOn: $viewModel.separateAudio)
                        .font(.callout).disabled(viewModel.recordingState.isActive)
                        .help("Keeps the mix as the default audio track. Adds two stereo tracks that respect source and master mutes.")
                    Toggle("High-quality recording", isOn: $viewModel.highQualityRecording)
                        .font(.callout)
                        .disabled(viewModel.recordingState.isActive)
                        .help("Preserve more detail in the local file. Uses more disk space at the selected resolution and frame rate.")

                    Text(viewModel.qualityPreset.recordingEstimateLabel(
                        encoder: viewModel.encoderPreference,
                        highQuality: viewModel.highQualityRecording
                    ))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)

                    Toggle("Ask where to save when clicking Record", isOn: $viewModel.askRecordingLocationOnRecord)
                        .font(.callout)

                    Toggle("3-second countdown before recording", isOn: $viewModel.recordingCountdownEnabled)
                        .font(.callout)

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Default Folder")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Text(viewModel.recordingDirectoryPath)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                    }

                    HStack(spacing: 8) {
                        Button("Choose…") {
                            viewModel.chooseRecordingFolder()
                        }
                        .controlSize(.small)
                        .disabled(viewModel.recordingState.isActive)

                        Button("Open Folder") {
                            viewModel.openRecordingsFolder()
                        }
                        .controlSize(.small)

                        if viewModel.lastRecordingURL != nil {
                            Button("Reveal Last") {
                                viewModel.revealLastRecordingInFinder()
                            }
                            .controlSize(.small)
                        }
                    }
                }
            }.id(OutputSection.recording)

            GroupBox {
                VStack(alignment: .leading, spacing: 8) {
                    sectionTitle("Appearance", icon: "circle.lefthalf.filled")
                    Picker("Appearance", selection: $viewModel.studioAppearance) {
                        ForEach(StudioAppearance.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .accessibilityLabel("Studio appearance")
                }
            }.id(OutputSection.appearance)

            GroupBox {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        sectionTitle("FFmpeg engine", icon: "cpu")
                        Spacer()
                        if viewModel.detectedFFmpegPath != nil {
                            Label("Detected", systemImage: "checkmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(StudioStyle.accentInk)
                        } else {
                            Label("Missing", systemImage: "exclamationmark.triangle")
                                .font(.caption)
                                .foregroundStyle(.primary)
                        }
                        Button {
                            viewModel.refreshFFmpegDetection()
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Check for FFmpeg again")
                        .help("Check for FFmpeg again")
                    }

                    if let path = viewModel.detectedFFmpegPath {
                        Text(path)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    } else if viewModel.customFFmpegPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text("Install FFmpeg with Homebrew (`brew install ffmpeg`) or enter its executable path.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Enter the path to an executable FFmpeg file, or clear the field for automatic detection.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    HStack(spacing: 6) {
                        TextField("Custom FFmpeg path (optional)", text: $viewModel.customFFmpegPath)
                            .textFieldStyle(.roundedBorder)
                            .font(.caption.monospaced())
                            .accessibilityLabel("Custom FFmpeg executable path")
                            .disabled(viewModel.isEncodingActive)

                        Button("Browse…") {
                            viewModel.chooseCustomFFmpegPath()
                        }
                        .controlSize(.small)
                        .disabled(viewModel.isEncodingActive)
                        .help("Choose an FFmpeg executable file")

                        if !viewModel.customFFmpegPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Button {
                                viewModel.clearCustomFFmpegPath()
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.borderless)
                            .disabled(viewModel.isEncodingActive)
                            .accessibilityLabel("Clear custom FFmpeg path")
                            .help("Resume automatic FFmpeg detection")
                        }
                    }
                }
            }.id(OutputSection.engine)

            GroupBox {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        sectionTitle("Stream logs", icon: "list.bullet.rectangle")
                        Spacer()
                        Button("Copy") {
                            viewModel.copyLogsToClipboard()
                        }
                        .font(.caption)
                        .buttonStyle(.borderless)
                        .disabled(viewModel.logs.isEmpty)
                        Button("Clear") {
                            viewModel.clearLogs()
                        }
                        .font(.caption)
                        .buttonStyle(.borderless)
                        .disabled(viewModel.logs.isEmpty)
                    }

                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 4) {
                                if viewModel.logs.isEmpty {
                                    Text("No log messages yet.")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                } else {
                                    ForEach(Array(viewModel.logs.enumerated()), id: \.offset) { index, line in
                                        Text(line)
                                            .font(.caption2.monospaced())
                                            .foregroundStyle(.secondary)
                                            .textSelection(.enabled)
                                            .id(index)
                                    }
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .onChange(of: viewModel.logs.count) { _, count in
                            guard count > 0 else { return }
                            proxy.scrollTo(count - 1, anchor: .bottom)
                        }
                    }
                    .frame(height: 150)
                    .padding(8)
                    .background(StudioStyle.canvas, in: RoundedRectangle(cornerRadius: 7))
                }
            }.id(OutputSection.logs)
        }
    }
}

private struct InspectorGroupStyle: GroupBoxStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.content
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(13)
            .background(StudioStyle.surface, in: RoundedRectangle(cornerRadius: 12))
            .overlay {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(StudioStyle.border, lineWidth: 1)
                    .allowsHitTesting(false)
            }
    }
}

private struct CaptureRowSurface: ViewModifier {
    let selected: Bool

    func body(content: Content) -> some View {
        content
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? StudioStyle.accent.opacity(0.13) : StudioStyle.canvas, in: RoundedRectangle(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(selected ? StudioStyle.accent.opacity(0.65) : StudioStyle.border, lineWidth: 1)
                    .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
    }
}
