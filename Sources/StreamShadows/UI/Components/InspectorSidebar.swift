import SwiftUI
import AppKit
import Combine

enum InspectorTab: String, CaseIterable, Identifiable {
    case sources = "Sources"
    case destinations = "Destinations"
    case output = "Output"

    var id: String { rawValue }
}

struct InspectorSidebar: View {
    @ObservedObject var viewModel: StreamViewModel
    @Binding var selectedTab: InspectorTab
    @State private var revealedKeys: Set<StreamingPlatform> = []
    @State private var expandedDestinations: Set<StreamingPlatform> = []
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
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity)
            .background(StudioStyle.surface)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    switch selectedTab {
                    case .sources:
                        sourcesSection
                    case .destinations:
                        destinationsSection
                    case .output:
                        outputSection
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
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
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            revealedKeys.removeAll()
        }
    }

    // MARK: - Sources Tab

    private var sourcesSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            // Mode selector
            VStack(alignment: .leading, spacing: 6) {
                sectionTitle("Stream mode", icon: "video.bubble")

                Picker("Stream Mode", selection: $viewModel.sourceMode) {
                    ForEach(StreamSourceMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }

            // Screen or Single Window selection
            if viewModel.sourceMode.usesScreen {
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
                                        .tint(StudioStyle.accent)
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

                        if !viewModel.hasScreenPermission {
                            Button("Grant Screen Recording Access") {
                                viewModel.requestScreenPermission()
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        }
                    }
                }
            }

            // Camera selection (optional or primary)
            if viewModel.sourceMode.usesCamera {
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
                VStack(alignment: .leading, spacing: 8) {
                    sectionTitle("macOS permissions", icon: "lock.shield")

                    permissionRow(
                        title: "Screen Recording",
                        granted: viewModel.hasScreenPermission,
                        action: { viewModel.requestScreenPermission() },
                        settingsPane: "Privacy_ScreenCapture"
                    )
                    permissionRow(
                        title: "Camera",
                        granted: viewModel.hasCameraPermission,
                        action: { viewModel.requestCameraPermission() },
                        settingsPane: "Privacy_Camera"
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
        settingsPane: String
    ) -> some View {
        HStack {
            Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(granted ? .green : .orange)
            Text(title)
                .font(.caption)
            Spacer()
            if !granted {
                Button("Allow") { action() }
                    .controlSize(.small)
                    .accessibilityLabel("Allow \(title)")
                Button("Settings") { viewModel.openSystemSettingsPrivacy(settingsPane) }
                    .controlSize(.mini)
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Open \(title) settings")
            } else {
                Text("Granted")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Destinations Tab

    private var destinationsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Stream keys are saved in macOS Keychain.", systemImage: "key")
                .labelStyle(.titleAndIcon)
                .font(.caption)
                .foregroundStyle(.secondary)

            ForEach(viewModel.destinations) { dest in
                destinationCard(for: dest)
            }
        }
    }

    private func destinationCard(for dest: StreamDestinationConfig) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Image(systemName: "antenna.radiowaves.left.and.right")
                        .font(.callout.weight(.medium))
                        .foregroundStyle(platformColor(dest.platform))
                        .frame(width: 30, height: 30)
                        .background(platformColor(dest.platform).opacity(0.12), in: RoundedRectangle(cornerRadius: 7))
                        .accessibilityHidden(true)

                    if dest.isEnabled {
                        Text(dest.platform.displayName)
                            .font(.headline)
                            .accessibilityAddTraits(.isHeader)
                    } else {
                        Button {
                            if expandedDestinations.contains(dest.platform) {
                                expandedDestinations.remove(dest.platform)
                                revealedKeys.remove(dest.platform)
                            } else {
                                expandedDestinations.insert(dest.platform)
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Text(dest.platform.displayName).font(.headline)
                                Image(systemName: expandedDestinations.contains(dest.platform) ? "chevron.down" : "chevron.right")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(dest.platform.displayName) settings")
                        .accessibilityValue(expandedDestinations.contains(dest.platform) ? "Expanded" : "Collapsed")
                    }

                    Spacer()

                    if dest.isEnabled {
                        let disconnected = viewModel.streamState.isActive && viewModel.failedDestinations.contains(dest.platform)
                        let statusText: String = {
                            if disconnected { return "Disconnected" }
                            if !dest.hasValidIngestURL { return "Invalid URL" }
                            if !dest.isReadyToStream { return "Key required" }
                            return "Ready"
                        }()
                        let statusColor: Color = {
                            if disconnected || !dest.hasValidIngestURL { return .red }
                            if !dest.isReadyToStream { return .orange }
                            return .green
                        }()
                        Text(statusText)
                            .font(.caption2.weight(.medium))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(statusColor.opacity(0.2)))
                            .foregroundStyle(.primary)
                    }

                    Toggle("", isOn: Binding(
                        get: { dest.isEnabled },
                        set: { newVal in
                            var updated = dest
                            updated.isEnabled = newVal
                            viewModel.updateDestination(updated)
                        }
                    ))
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .labelsHidden()
                    .accessibilityLabel("Enable \(dest.platform.displayName)")
                    .disabled(viewModel.streamState.isActive)
                }

                if dest.isEnabled || expandedDestinations.contains(dest.platform) {
                    destinationFields(dest)
                }
            }
        }
    }

    @ViewBuilder
    private func destinationFields(_ dest: StreamDestinationConfig) -> some View {
        let isRevealed = !viewModel.isEncodingActive && revealedKeys.contains(dest.platform)
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Ingest server")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Spacer()
                if !dest.platform.defaultIngestURL.isEmpty && dest.ingestURL != dest.platform.defaultIngestURL {
                    Button("Reset") {
                        viewModel.resetIngestURL(for: dest.platform)
                    }
                    .font(.caption2)
                    .buttonStyle(.borderless)
                    .disabled(viewModel.streamState.isActive)
                    .help("Restore default encrypted RTMPS server")
                }
            }

            let address = Binding(
                get: { dest.ingestURL },
                set: { newVal in
                    var updated = dest
                    updated.ingestURL = newVal
                    viewModel.updateDestination(updated)
                }
            )
            Group {
                if viewModel.isEncodingActive && dest.ingestURL != dest.platform.defaultIngestURL {
                    SecureField("Ingest server", text: address)
                } else {
                    TextField("rtmps://…", text: address)
                }
            }
            .textFieldStyle(.roundedBorder)
            .font(.callout.monospaced())
            .privacySensitive()
            .accessibilityLabel("\(dest.platform.displayName) ingest server")
            .disabled(viewModel.isEncodingActive)

            if dest.isEnabled && !dest.hasValidIngestURL {
                Label("Enter a valid rtmp:// or rtmps:// server URL.", systemImage: "exclamationmark.circle.fill")
                    .font(.caption2)
                    .foregroundStyle(.red)
            } else if dest.isEnabled && !dest.isEncryptedIngestURL && !dest.platform.defaultIngestURL.isEmpty {
                Label("Unencrypted RTMP — click Reset for encrypted RTMPS.", systemImage: "lock.open.fill")
                    .font(.caption2)
                    .foregroundStyle(.orange)
            }
        }

        VStack(alignment: .leading, spacing: 4) {
            Text("Stream key")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)

            HStack(spacing: 6) {
                if isRevealed {
                    TextField("Paste stream key", text: Binding(
                        get: { dest.streamKey },
                        set: { newVal in
                            var updated = dest
                            updated.streamKey = newVal
                            viewModel.updateDestination(updated)
                        }
                    ))
                    .textFieldStyle(.roundedBorder)
                    .font(.callout.monospaced())
                    .privacySensitive()
                    .accessibilityLabel("\(dest.platform.displayName) stream key")
                    .disabled(viewModel.streamState.isActive)
                } else {
                    SecureField("Paste stream key", text: Binding(
                        get: { dest.streamKey },
                        set: { newVal in
                            var updated = dest
                            updated.streamKey = newVal
                            viewModel.updateDestination(updated)
                        }
                    ))
                    .textFieldStyle(.roundedBorder)
                    .font(.callout.monospaced())
                    .privacySensitive()
                    .accessibilityLabel("\(dest.platform.displayName) stream key")
                    .disabled(viewModel.streamState.isActive)
                }

                Button {
                    if isRevealed {
                        revealedKeys.remove(dest.platform)
                    } else {
                        revealedKeys.insert(dest.platform)
                    }
                } label: {
                    Image(systemName: isRevealed ? "eye.slash" : "eye")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("\(isRevealed ? "Hide" : "Show") \(dest.platform.displayName) stream key")
                .disabled(viewModel.isEncodingActive)
                .help(viewModel.isEncodingActive ? "Keys are hidden while streaming or recording" : (isRevealed ? "Hide key" : "Show key"))
            }
        }

        let livePreset = viewModel.qualityPreset.publishingPreset(includesX: true)
        if dest.platform == .x && dest.isEnabled && livePreset != viewModel.qualityPreset {
            Text("With X enabled, all live destinations receive \(livePreset.height)p at \(livePreset.fps) fps. Local recording keeps your selected preset.")
                .font(.caption2)
        }
        if dest.platform == .youtube && dest.isEnabled {
            Divider()
            VStack(alignment: .leading, spacing: 5) {
                Label("Viewer latency", systemImage: "clock")
                    .font(.caption.weight(.semibold))
                Text("Before going live, choose Low latency or Ultra low latency in YouTube Live Control Room.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Link("Open YouTube Studio ↗", destination: URL(string: "https://studio.youtube.com")!)
                    .font(.caption.weight(.semibold))
            }
        }
        if !dest.isReadyToStream {
            Text(dest.platform.setupHint)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    private func platformColor(_ platform: StreamingPlatform) -> Color {
        switch platform {
        case .youtube: return Color(red: 1.0, green: 0.0, blue: 0.2)
        case .twitch: return Color(red: 0.57, green: 0.27, blue: 1.0)
        case .x: return .primary
        case .custom: return StudioStyle.accent
        }
    }

    // MARK: - Output Tab

    private var outputSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            GroupBox {
                VStack(alignment: .leading, spacing: 10) {
                    sectionTitle("Video quality", icon: "slider.horizontal.3")

                    Picker("Preset", selection: $viewModel.qualityPreset) {
                        ForEach(VideoQualityPreset.allCases) { preset in
                            Text(preset.title).tag(preset)
                        }
                    }
                    .labelsHidden()
                    .disabled(viewModel.isEncodingActive)

                    Text("Encoder")
                        .font(.subheadline.weight(.semibold))
                        .padding(.top, 4)

                    Picker("Encoder", selection: $viewModel.encoderPreference) {
                        ForEach(VideoEncoderPreference.allCases) { enc in
                            Text(enc.title).tag(enc)
                        }
                    }
                    .labelsHidden()
                    .disabled(viewModel.isEncodingActive)

                    Toggle("Auto-reconnect on stream drop", isOn: $viewModel.autoReconnectEnabled)
                        .font(.callout)
                        .padding(.top, 4)
                }
            }

            GroupBox {
                LocalLatencyCheckView(preset: viewModel.qualityPreset, encoder: viewModel.encoderPreference,
                                      ffmpegPath: viewModel.customFFmpegPath, outputActive: viewModel.isEncodingActive)
            }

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

                    Picker("Format", selection: $viewModel.recordingFormat) {
                        ForEach(RecordingFormat.allCases) { fmt in
                            Text(fmt.title).tag(fmt)
                        }
                    }
                    .disabled(viewModel.recordingState.isActive)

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
            }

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
            }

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
            }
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
