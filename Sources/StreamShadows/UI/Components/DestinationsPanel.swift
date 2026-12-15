import SwiftUI
import AppKit

/// Destinations tab: the services this broadcast goes to, their keys, and the stream they will receive.
struct DestinationsPanel: View {
    @ObservedObject var viewModel: StreamViewModel
    @Binding var revealedKeys: Set<StreamingPlatform>
    @State private var expanded: Set<StreamingPlatform> = []
    @State private var pendingRemoval: StreamingPlatform?
    @State private var enabledOnly = false

    private var isLocked: Bool { viewModel.streamState.isActive }

    var body: some View {
        let cards = viewModel.visibleDestinations
        let active = cards.filter(\.isEnabled)
        let enabledCount = active.count
        let filterEnabled = isLocked || (enabledOnly && viewModel.destinationRequest == nil)
        let visible = filterEnabled && !active.isEmpty ? active : cards
        VStack(alignment: .leading, spacing: 12) {
            header(enabledCount: enabledCount, total: cards.count)
            if enabledCount > 0 { publishingSummary }
            if visible.isEmpty {
                emptyState
            } else {
                ForEach(visible) { dest in destinationCard(for: dest).id(dest.platform) }
                if !isLocked && !viewModel.addablePlatforms.isEmpty {
                    addMenu(label: Label("Add another destination", systemImage: "plus.circle"))
                        .menuStyle(.button).buttonStyle(.bordered).controlSize(.regular)
                        .frame(maxWidth: .infinity)
                }
            }
        }
        .onChange(of: enabledCount) { _, count in
            if count == 0 { enabledOnly = false }
        }
        .onChange(of: viewModel.destinationRequest, initial: true) {
            guard let platform = viewModel.destinationRequest else { return }
            enabledOnly = false
            expanded.insert(platform)
            Task { @MainActor in
                if viewModel.destinationRequest == platform { viewModel.destinationRequest = nil }
            }
        }
        .confirmationDialog(
            "Remove \(pendingRemoval?.displayName ?? "destination")?",
            isPresented: Binding(get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } }),
            presenting: pendingRemoval
        ) { platform in
            Button("Remove and Delete Key", role: .destructive) {
                revealedKeys.remove(platform)
                expanded.remove(platform)
                viewModel.removeDestination(platform)
            }
            Button("Cancel", role: .cancel) {}
        } message: { platform in
            Text("\(platform.displayName) is turned off and its stream key is deleted from Keychain. You can add it again from Add Destination.")
        }
    }

    // MARK: Header and summary

    private func header(enabledCount: Int, total: Int) -> some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(enabledCount == 0 ? "No destinations enabled" : "\(enabledCount) of \(total) enabled")
                    .font(.subheadline.weight(.semibold))
                Label("Keys in Keychain", systemImage: "key")
                    .font(.caption).foregroundStyle(StudioStyle.secondaryInk)
            }
            Spacer(minLength: 6)
            if isLocked {
                Label("Locked", systemImage: "lock.fill").font(.callout).foregroundStyle(StudioStyle.secondaryInk)
                    .help("Stop streaming to edit connections.")
            } else {
                if enabledCount > 0 && enabledCount < total {
                    StudioIconButton(title: enabledOnly ? "Show All Destinations" : "Show Enabled Only",
                                     symbol: enabledOnly ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle",
                                     selected: enabledOnly) {
                        enabledOnly.toggle()
                        revealedKeys.removeAll()
                    }
                }
                addMenu(label: Label("Add", systemImage: "plus"))
                    .menuStyle(.button).buttonStyle(.borderedProminent).tint(StudioStyle.startButton).controlSize(.small)
                    .fixedSize()
                    .help("Add a streaming service")
            }
        }
    }

    private func addMenu(label: Label<Text, Image>) -> some View {
        Menu {
            ForEach(StreamingPlatform.grouped(viewModel.addablePlatforms), id: \.0) { category, platforms in
                Section(category.title) {
                    ForEach(platforms) { platform in
                        Button(platform.displayName) {
                            enabledOnly = false
                            viewModel.addDestination(platform)
                            expanded.insert(platform)
                        }
                    }
                }
            }
        } label: { label }
        .disabled(isLocked || viewModel.addablePlatforms.isEmpty)
        .accessibilityLabel("Add destination")
    }

    private var publishingSummary: some View {
        let profile = viewModel.publishingProfile
        return VStack(alignment: .leading, spacing: 6) {
            Label {
                Text("Output per destination · \(String(profile.width))×\(String(profile.height)) · \(profile.fps) fps · \(profile.videoKbps.formatted()) kbps · \(profile.audioKbps) kbps audio · \(profile.keyframeSeconds) s keyframes")
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "dot.radiowaves.left.and.right")
            }
            .font(.caption)
            .foregroundStyle(StudioStyle.accentInk)
            if !profile.adjustments.isEmpty {
                Text("Lowered to fit the strictest service you enabled. Local recording keeps the full Output preset.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(StudioStyle.accent.opacity(0.09), in: RoundedRectangle(cornerRadius: 10))
        .accessibilityElement(children: .combine)
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "antenna.radiowaves.left.and.right.slash")
                .font(.title2).foregroundStyle(.secondary)
            Text("No destinations").font(.headline)
            Text("Add YouTube, Twitch, Kick or any of \(StreamingPlatform.allCases.count - 4) other services, or a custom RTMP server.")
                .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
            addMenu(label: Label("Add Destination", systemImage: "plus"))
                .menuStyle(.button).buttonStyle(.borderedProminent).tint(StudioStyle.startButton)
                .fixedSize()
        }
        .padding(.vertical, 24)
        .frame(maxWidth: .infinity)
    }

    // MARK: Destination card

    func destinationBinding<T>(_ dest: StreamDestinationConfig, _ keyPath: WritableKeyPath<StreamDestinationConfig, T>) -> Binding<T> {
        Binding(
            get: { (viewModel.destinations.first { $0.platform == dest.platform } ?? dest)[keyPath: keyPath] },
            set: { newVal in
                guard var updated = viewModel.destinations.first(where: { $0.platform == dest.platform }) else { return }
                updated[keyPath: keyPath] = newVal
                viewModel.updateDestination(updated)
            }
        )
    }

    private func status(for dest: StreamDestinationConfig) -> (String, Color)? {
        guard dest.isEnabled else { return nil }
        if viewModel.streamState.isActive, let state = viewModel.routes[dest.platform] {
            switch state {
            case .sending: return (state.title, .green)
            case .disconnected: return (state.title, .red)
            case .stopped: return (state.title, .secondary)
            default: return (state.title, .orange)
            }
        }
        if viewModel.streamState.isActive && viewModel.failedDestinations.contains(dest.platform) { return ("Disconnected", .red) }
        if viewModel.streamState.isLive { return ("Sending", .green) }
        if viewModel.streamState.isActive {
            switch viewModel.streamState {
            case .reconnecting: return ("Reconnecting", .orange)
            case .stopping: return ("Stopping", .secondary)
            default: return ("Connecting", .orange)
            }
        }
        if !dest.hasValidIngestURL { return (dest.platform.requiresAssignedServer ? "Server required" : "Invalid URL", .red) }
        if !dest.isReadyToStream { return ("Key required", .orange) }
        return ("Ready", .green)
    }

    private func destinationCard(for dest: StreamDestinationConfig) -> some View {
        let platform = dest.platform
        let isExpanded = expanded.contains(platform)
        return GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    PlatformBadge(platform: platform, size: 28)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(platform.displayName)
                            .font(.headline)
                            .lineLimit(1)
                            .accessibilityAddTraits(.isHeader)
                        if let (text, color) = status(for: dest) {
                            Text(text).font(.caption.weight(.semibold))
                                .padding(.horizontal, 6).padding(.vertical, 1)
                                .background(Capsule().fill(color.opacity(0.2)))
                                .fixedSize()
                        } else {
                            Text(platform.category.title)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .layoutPriority(1)
                    Spacer(minLength: 4)
                    Toggle("", isOn: destinationBinding(dest, \.isEnabled))
                        .toggleStyle(.switch).controlSize(.small).labelsHidden()
                        .accessibilityLabel("Stream to \(platform.displayName)")
                        .disabled(isLocked)
                    Menu {
                        if let url = platform.dashboardURL {
                            Button("Open \(platform.displayName) Dashboard") { NSWorkspace.shared.open(url) }
                        }
                        if !platform.requiresAssignedServer && dest.ingestURL != platform.defaultIngestURL {
                            Button("Reset Server to Default") { viewModel.resetIngestURL(for: platform) }
                                .disabled(isLocked)
                        }
                        Divider()
                        Button("Remove Destination…", role: .destructive) { pendingRemoval = platform }
                            .disabled(isLocked)
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .menuStyle(.button).buttonStyle(.borderless).menuIndicator(.hidden)
                    .fixedSize()
                    .disabled(isLocked && platform.dashboardURL == nil)
                    .accessibilityLabel("\(platform.displayName) options")
                    .help("More options")
                }

                if viewModel.streamState.isLive || viewModel.streamState == .starting,
                   let route = viewModel.routes[platform] {
                    let resume = route == .stopped || route == .disconnected
                    Button(resume ? "Retry Destination" : route == .sending ? "Stop Destination" : "Cancel Connection") {
                        viewModel.setRoute(platform, enabled: resume)
                    }.controlSize(.small)
                }

                Button {
                    if isExpanded {
                        revealedKeys.remove(platform)
                        expanded.remove(platform)
                    } else {
                        expanded.insert(platform)
                    }
                } label: {
                    HStack {
                        Label(dest.isEnabled && !dest.isReadyToStream ? "Set up connection" : "Connection settings",
                              systemImage: "key")
                        Spacer()
                        Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                    }
                    .font(.caption.weight(.medium))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(StudioStyle.accentInk)
                .accessibilityLabel("\(platform.displayName) connection settings")
                .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")

                if isExpanded { connectionFields(for: dest) }
                if !isExpanded && dest.isEnabled && dest.hasValidIngestURL && !dest.isEncryptedIngestURL {
                    Label("Unencrypted RTMP", systemImage: "lock.open")
                        .font(.caption).foregroundStyle(StudioStyle.warningInk)
                }
                if platform == .youtube && dest.isEnabled {
                    let kf = viewModel.publishingProfile.keyframeSeconds
                    Label(
                        viewModel.latencyMode == .ultraLow
                            ? "Ultra-Low mode active (\(kf)s keyframes). Select Ultra-low latency in YouTube Studio."
                            : "Balanced mode (\(kf)s keyframes). Switch to Ultra-Low in Output for interactive streams.",
                        systemImage: viewModel.latencyMode == .ultraLow ? "bolt.fill" : "clock"
                    )
                    .font(.caption).foregroundStyle(viewModel.latencyMode == .ultraLow ? StudioStyle.accentInk : .secondary)
                }
                if dest.isEnabled {
                    let profile = viewModel.publishingProfile
                    ForEach(profile.notes(for: platform)) { note in
                        let isWarning = profile.warnings.contains(note)
                        Label(note.message, systemImage: isWarning ? "exclamationmark.triangle.fill" : "info.circle.fill")
                            .font(.caption)
                            .foregroundStyle(isWarning ? Color.orange : .primary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                if isExpanded {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(platform.setupHint).font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        if let url = platform.dashboardURL {
                            Spacer(minLength: 0)
                            Link(destination: url) { Image(systemName: "arrow.up.right.square") }
                                .font(.caption)
                                .help("Open \(platform.displayName) in your browser")
                                .accessibilityLabel("Open \(platform.displayName) dashboard")
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func connectionFields(for dest: StreamDestinationConfig) -> some View {
        let platform = dest.platform
        let isRevealed = !viewModel.isEncodingActive && revealedKeys.contains(platform)
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(!platform.requiresAssignedServer && dest.ingestURL == platform.defaultIngestURL ? "Default server" : "Server")
                    .font(.caption.weight(.medium)).foregroundStyle(.secondary)
                Spacer()
                if !platform.requiresAssignedServer && dest.ingestURL != platform.defaultIngestURL {
                    Button("Reset") { viewModel.resetIngestURL(for: platform) }
                        .font(.caption).buttonStyle(.borderless)
                        .disabled(isLocked)
                        .accessibilityLabel("Reset \(platform.displayName) server URL")
                        .help("Restore \(platform.displayName)'s default server")
                }
            }
            let prompt = platform.requiresAssignedServer ? "Paste the server URL from \(platform.displayName)" : "rtmps://…"
            let server = destinationBinding(dest, \.ingestURL)
            Group {
                // Keep the field editor and caret when URL punctuation introduces private components.
                if isRevealed { TextField(prompt, text: server) }
                else { SecureField(prompt, text: server) }
            }
            .textFieldStyle(.roundedBorder).font(.callout.monospaced()).privacySensitive()
            .accessibilityLabel("\(platform.displayName) server URL")
            .disabled(isLocked)
            if URLComponents(string: dest.ingestURL.trimmingCharacters(in: .whitespacesAndNewlines))?.user != nil {
                Label("The server login will be visible in FFmpeg’s process arguments. Use a separate stream key if available.",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(StudioStyle.warningInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if dest.isEnabled && !dest.hasValidIngestURL {
                Label(platform.requiresAssignedServer
                      ? "\(platform.displayName) assigns your server. Paste the rtmp:// or rtmps:// URL it shows."
                      : "Enter a valid rtmp:// or rtmps:// server URL.",
                      systemImage: "exclamationmark.circle.fill")
                    .font(.caption).foregroundStyle(.red)
            } else if dest.isEnabled && !dest.isEncryptedIngestURL {
                if platform.defaultIsUnencrypted && dest.ingestURL == platform.defaultIngestURL {
                    Label("\(platform.displayName) publishes plain RTMP ingest only, so the key is not encrypted in transit.",
                          systemImage: "lock.open")
                        .font(.caption).foregroundStyle(.secondary)
                } else if !platform.requiresAssignedServer && !platform.defaultIsUnencrypted {
                    Label("Unencrypted RTMP. Click Reset for encrypted RTMPS.", systemImage: "lock.open.fill")
                        .font(.caption).foregroundStyle(.orange)
                } else {
                    Label("Unencrypted RTMP. Use an rtmps:// URL if the service offers one.", systemImage: "lock.open.fill")
                        .font(.caption).foregroundStyle(.orange)
                }
            }
        }

        VStack(alignment: .leading, spacing: 4) {
            Text("Stream key").font(.caption.weight(.medium)).foregroundStyle(.secondary)
            HStack(spacing: 6) {
                let keyBinding = destinationBinding(dest, \.streamKey)
                Group {
                    if isRevealed { TextField("Paste stream key", text: keyBinding) }
                    else { SecureField("Paste stream key", text: keyBinding) }
                }
                .textFieldStyle(.roundedBorder).font(.callout.monospaced()).privacySensitive()
                .accessibilityLabel("\(platform.displayName) stream key")
                .disabled(isLocked)

                Button {
                    if isRevealed { revealedKeys.remove(platform) } else { revealedKeys = [platform] }
                } label: {
                    Image(systemName: isRevealed ? "eye.slash" : "eye")
                }
                .buttonStyle(.borderless)
                .disabled(viewModel.isEncodingActive)
                .accessibilityLabel("\(isRevealed ? "Hide" : "Show") \(platform.displayName) connection credentials")
                .help(viewModel.isEncodingActive ? "Credentials stay hidden during recording and streaming." :
                      (isRevealed ? "Hide server URL and stream key" : "Reveal server URL and stream key for 20 seconds"))
            }
        }
    }
}

/// Brand-colored monogram. Text color is picked for contrast against the fill.
struct PlatformBadge: View {
    let platform: StreamingPlatform
    var size: CGFloat = 30

    var body: some View {
        let (fill, ink) = Self.colors(for: platform)
        Text(platform.monogram)
            .font(.system(size: size * (platform.monogram.count > 1 ? 0.40 : 0.52), weight: .heavy, design: .rounded))
            .foregroundStyle(ink)
            .frame(width: size, height: size)
            .background(fill, in: RoundedRectangle(cornerRadius: size * 0.26, style: .continuous))
            .accessibilityHidden(true)
    }

    static func colors(for platform: StreamingPlatform) -> (Color, Color) {
        if platform == .x { return (Color.primary, Color(nsColor: .windowBackgroundColor)) }
        guard let rgb = UInt32(platform.accentHex.dropFirst(), radix: 16) else { return (StudioStyle.accent, .white) }
        let r = Double((rgb >> 16) & 0xFF) / 255, g = Double((rgb >> 8) & 0xFF) / 255, b = Double(rgb & 0xFF) / 255
        func linear(_ c: Double) -> Double { c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        let luminance = 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
        // Pick the ink with the higher WCAG contrast ratio against the fill.
        let contrastWhite = 1.05 / (luminance + 0.05), contrastBlack = (luminance + 0.05) / 0.05
        return (Color(.sRGB, red: r, green: g, blue: b), contrastWhite >= contrastBlack ? .white : .black)
    }
}
