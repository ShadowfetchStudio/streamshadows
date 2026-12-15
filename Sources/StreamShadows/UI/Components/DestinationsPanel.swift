import SwiftUI
import AppKit

/// Destinations tab: the services this broadcast goes to, their keys, and the stream they will receive.
struct DestinationsPanel: View {
    @ObservedObject var viewModel: StreamViewModel
    @Binding var revealedKeys: Set<StreamingPlatform>
    @State private var expanded: Set<StreamingPlatform> = []
    @State private var pendingRemoval: StreamingPlatform?
    @State private var enabledOnly = false
    enum Field: Hashable { case server(StreamingPlatform), key(StreamingPlatform) }
    @FocusState private var focused: Field?

    static func repairField(for dest: StreamDestinationConfig) -> Field? {
        switch setupProblem(for: dest) {
        case .missingServer, .invalidServer: .server(dest.platform)
        case .missingKey, .invalidKey, .length: .key(dest.platform)
        case nil: nil
        }
    }
    @Environment(\.controlActiveState) private var activity

    private var isLocked: Bool { viewModel.streamState.isActive }

    var body: some View {
        let cards = viewModel.visibleDestinations
        let active = cards.filter(\.isEnabled)
        let enabledCount = active.count
        let filterEnabled = isLocked || (enabledOnly && viewModel.destinationRequest == nil)
        let visible = filterEnabled && !active.isEmpty ? active : cards
        VStack(alignment: .leading, spacing: 12) {
            if !cards.isEmpty { header(enabledCount: enabledCount, total: cards.count) }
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
        .task(id: viewModel.destinationRequest) {
            guard let platform = viewModel.destinationRequest else { return }
            enabledOnly = false
            revealedKeys.remove(platform)
            expanded.insert(platform)
            // Let the disclosure insert its secure editors before requesting focus.
            await Task.yield()
            guard !Task.isCancelled, viewModel.destinationRequest == platform else { return }
            defer { viewModel.destinationRequest = nil }
            guard !isLocked, let dest = viewModel.visibleDestinations.first(where: { $0.platform == platform }) else { return }
            focused = Self.repairField(for: dest)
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
                    .font(.headline).accessibilityAddTraits(.isHeader)
                Label("Keys in Keychain", systemImage: "lock")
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
                    .menuStyle(.button).buttonStyle(.bordered).controlSize(.regular)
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
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Label("Per destination", systemImage: "dot.radiowaves.left.and.right")
                    .font(.callout.weight(.medium))
                Spacer(minLength: 0)
                Text("\(String(profile.width))×\(String(profile.height)) · \(profile.fps) fps")
                    .font(.callout.monospacedDigit())
            }
            Text("\(profile.videoKbps.formatted()) kbps video · \(profile.audioKbps) kbps audio · \(profile.keyframeSeconds)s keyframes")
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(StudioStyle.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
            if !profile.adjustments.isEmpty {
                Text("Limited by the selected services. Local recording keeps your full preset.")
                    .font(.subheadline).foregroundStyle(StudioStyle.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 9)
        .overlay(alignment: .top) { Divider() }
        .overlay(alignment: .bottom) { Divider() }
        .accessibilityElement(children: .combine)
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "antenna.radiowaves.left.and.right.slash")
                .font(.title2).foregroundStyle(StudioStyle.secondaryInk)
            Text("No destinations").font(.headline)
            Text("Add YouTube, Twitch, Kick or any of \(StreamingPlatform.allCases.count - 4) other services, or a custom RTMP server.")
                .font(.callout).foregroundStyle(StudioStyle.secondaryInk).multilineTextAlignment(.center)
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
                // Ignore any final editor callback from a card removed while editing.
                guard viewModel.visiblePlatforms.contains(dest.platform),
                      var updated = viewModel.destinations.first(where: { $0.platform == dest.platform }) else { return }
                updated[keyPath: keyPath] = newVal
                viewModel.updateDestination(updated)
            }
        )
    }

    enum SetupProblem: String {
        case missingServer = "Server required"
        case invalidServer = "Invalid server URL"
        case missingKey = "Key required"
        case invalidKey = "Invalid stream key"
        case length = "Address or key too long"
    }

    // Use the publisher's endpoint validation too. A URL can parse but carry
    // an unusable port or exceed the protocol limits.
    static func setupProblem(for dest: StreamDestinationConfig) -> SetupProblem? {
        guard dest.isEnabled else { return nil }
        if !dest.hasValidIngestURL {
            return dest.ingestURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? .missingServer : .invalidServer
        }
        if dest.streamKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .missingKey }
        guard dest.isReadyToStream else { return .invalidKey }
        do {
            _ = try PublishingEndpoint(dest)
            return nil
        } catch RTMPStreamerError.invalidConfiguration {
            return .length
        } catch {
            return .invalidServer
        }
    }

    static func canRevealCredentials(activity: ControlActiveState, encoding: Bool) -> Bool {
        activity == .key && !encoding
    }

    private func status(for dest: StreamDestinationConfig, problem: SetupProblem?) -> (String, Color)? {
        guard dest.isEnabled else { return nil }
        if viewModel.streamState.isActive, let state = viewModel.routes[dest.platform] {
            switch state {
            case .sending: return (state.title, StudioStyle.healthyInk)
            case .disconnected: return (state.title, StudioStyle.dangerInk)
            case .stopped: return (state.title, StudioStyle.secondaryInk)
            default: return (state.title, StudioStyle.warningInk)
            }
        }
        if viewModel.streamState.isActive && viewModel.failedDestinations.contains(dest.platform) {
            return ("Disconnected", StudioStyle.dangerInk)
        }
        if viewModel.streamState.isLive { return ("Sending", StudioStyle.healthyInk) }
        if viewModel.streamState.isActive {
            switch viewModel.streamState {
            case .reconnecting: return ("Reconnecting", StudioStyle.warningInk)
            case .stopping: return ("Stopping", StudioStyle.secondaryInk)
            default: return ("Connecting", StudioStyle.warningInk)
            }
        }
        if let problem {
            return (problem.rawValue, problem == .missingKey ? StudioStyle.warningInk : StudioStyle.dangerInk)
        }
        return ("Ready", StudioStyle.healthyInk)
    }

    private func destinationCard(for dest: StreamDestinationConfig) -> some View {
        let platform = dest.platform
        let isExpanded = expanded.contains(platform)
        let problem = isLocked ? nil : Self.setupProblem(for: dest)
        return GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    PlatformBadge(platform: platform, size: 28)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(platform.displayName)
                            .font(.headline)
                            .lineLimit(1)
                            .accessibilityAddTraits(.isHeader)
                        if let (text, color) = status(for: dest, problem: problem) {
                            Text(text).font(.callout.weight(.medium))
                                .foregroundStyle(color)
                                .lineLimit(2)
                        } else {
                            Text(platform.category.title)
                                .font(.callout)
                                .foregroundStyle(StudioStyle.secondaryInk)
                                .lineLimit(1)
                        }
                    }
                    .layoutPriority(1)
                    Spacer(minLength: 4)
                    if !isLocked {
                        let enabled = destinationBinding(dest, \.isEnabled)
                        Toggle("", isOn: Binding(get: { enabled.wrappedValue }, set: { value in
                            enabled.wrappedValue = value
                            guard value, !isLocked,
                                  let current = viewModel.visibleDestinations.first(where: { $0.platform == platform }),
                                  Self.setupProblem(for: current) != nil else { return }
                            viewModel.destinationRequest = platform
                        }))
                            .toggleStyle(.switch).controlSize(.small).labelsHidden()
                            .accessibilityLabel("Stream to \(platform.displayName)")
                    }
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
                    }
                    .controlSize(.regular)
                    .accessibilityHint("Applies to \(platform.displayName) only")
                }

                if !isLocked {
                    connectionEditor(for: dest, expanded: isExpanded, problem: problem)
                }
                if (!isExpanded || isLocked) && dest.isEnabled && dest.hasValidIngestURL && !dest.isEncryptedIngestURL {
                    Label("Unencrypted RTMP", systemImage: "lock.open")
                        .font(.callout).foregroundStyle(StudioStyle.warningInk)
                }
                if dest.isEnabled {
                    let profile = viewModel.publishingProfile
                    ForEach(profile.notes(for: platform)) { note in
                        let isWarning = profile.warnings.contains(note)
                        Label(note.message, systemImage: isWarning ? "exclamationmark.triangle.fill" : "info.circle")
                            .font(.callout)
                            .foregroundStyle(isWarning ? StudioStyle.warningInk : StudioStyle.secondaryInk)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func connectionEditor(for dest: StreamDestinationConfig, expanded isExpanded: Bool, problem: SetupProblem?) -> some View {
        let platform = dest.platform
        Button {
            if isExpanded {
                revealedKeys.remove(platform)
                expanded.remove(platform)
            } else {
                expanded.insert(platform)
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                    .font(.caption.weight(.semibold)).frame(width: 12)
                Text(problem != nil ? "Set up connection" : "Connection settings")
                Spacer()
                Image(systemName: "key")
            }
            .font(.callout.weight(.medium))
            .foregroundStyle(problem != nil ? StudioStyle.accentInk : StudioStyle.secondaryInk)
            .frame(minHeight: 22)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(platform.displayName) connection settings")
        .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")

        if isExpanded {
            Divider()
            connectionFields(for: dest, problem: problem)
            Text(platform.setupHint)
                .font(.callout).foregroundStyle(StudioStyle.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
            if let url = platform.dashboardURL {
                Link(destination: url) { Label("Open \(platform.displayName) dashboard", systemImage: "arrow.up.right.square") }
                    .font(.callout).help("Opens your browser")
            }
        }
        if platform == .youtube && dest.isEnabled {
            Label(
                viewModel.latencyMode == .ultraLow
                    ? "Choose Ultra-low latency in YouTube Studio."
                    : "For interactive streams, choose Ultra-Low in Output.",
                systemImage: viewModel.latencyMode == .ultraLow ? "bolt" : "clock"
            )
            .font(.subheadline).foregroundStyle(StudioStyle.secondaryInk)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private func connectionFields(for dest: StreamDestinationConfig, problem: SetupProblem?) -> some View {
        let platform = dest.platform
        let canReveal = Self.canRevealCredentials(activity: activity, encoding: viewModel.isEncodingActive)
        let isRevealed = canReveal && revealedKeys.contains(platform)
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(!platform.requiresAssignedServer && dest.ingestURL == platform.defaultIngestURL ? "Default server" : "Server")
                    .font(.callout.weight(.medium)).foregroundStyle(StudioStyle.secondaryInk)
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
            .focused($focused, equals: .server(platform))
            .accessibilityLabel("\(platform.displayName) server URL")
            .disabled(isLocked)
            if URLComponents(string: dest.ingestURL.trimmingCharacters(in: .whitespacesAndNewlines))?.user != nil {
                Label("The server login will be visible in FFmpeg’s process arguments. Use a separate stream key if available.",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(StudioStyle.warningInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if problem == .invalidServer || problem == .missingServer {
                Label(platform.requiresAssignedServer
                      ? "\(platform.displayName) assigns your server. Paste the rtmp:// or rtmps:// URL it shows."
                      : "Check the server URL and port. Use rtmp:// or rtmps://.",
                      systemImage: "exclamationmark.circle.fill")
                    .font(.callout).foregroundStyle(StudioStyle.dangerInk)
            } else if dest.isEnabled && !dest.isEncryptedIngestURL {
                if platform.defaultIsUnencrypted && dest.ingestURL == platform.defaultIngestURL {
                    Label("\(platform.displayName) publishes plain RTMP ingest only, so the key is not encrypted in transit.",
                          systemImage: "lock.open")
                        .font(.callout).foregroundStyle(StudioStyle.secondaryInk)
                } else if !platform.requiresAssignedServer && !platform.defaultIsUnencrypted {
                    Label("Unencrypted RTMP. Click Reset for encrypted RTMPS.", systemImage: "lock.open.fill")
                        .font(.callout).foregroundStyle(StudioStyle.warningInk)
                } else {
                    Label("Unencrypted RTMP. Use an rtmps:// URL if the service offers one.", systemImage: "lock.open.fill")
                        .font(.callout).foregroundStyle(StudioStyle.warningInk)
                }
            }
        }

        VStack(alignment: .leading, spacing: 4) {
            Text("Stream key").font(.callout.weight(.medium)).foregroundStyle(StudioStyle.secondaryInk)
            HStack(spacing: 6) {
                let keyBinding = destinationBinding(dest, \.streamKey)
                Group {
                    if isRevealed { TextField("Paste stream key", text: keyBinding) }
                    else { SecureField("Paste stream key", text: keyBinding) }
                }
                .textFieldStyle(.roundedBorder).font(.callout.monospaced()).privacySensitive()
                .focused($focused, equals: .key(platform))
                .accessibilityLabel("\(platform.displayName) stream key")
                .disabled(isLocked)

                Button {
                    guard canReveal else { return }
                    if isRevealed { revealedKeys.remove(platform) } else { revealedKeys = [platform] }
                } label: {
                    Image(systemName: isRevealed ? "eye.slash" : "eye")
                }
                .buttonStyle(.borderless)
                .disabled(!canReveal)
                .accessibilityLabel("\(isRevealed ? "Hide" : "Show") \(platform.displayName) connection credentials")
                .help(!canReveal ? "Return to the studio and stop streaming, recording and replay to reveal credentials." :
                      (isRevealed ? "Hide server URL and stream key" : "Reveal server URL and stream key for 20 seconds"))
            }
            if problem == .missingKey {
                Text("Paste the key from your streaming service.")
                    .font(.callout).foregroundStyle(StudioStyle.warningInk)
            } else if problem == .invalidKey {
                Text("Check for spaces or line breaks in the key.")
                    .font(.callout).foregroundStyle(StudioStyle.dangerInk)
            } else if problem == .length {
                Text("Check for duplicated text in the server URL or stream key.")
                    .font(.callout).foregroundStyle(StudioStyle.dangerInk)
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
        guard platform != .x, let rgb = UInt32(platform.accentHex.dropFirst(), radix: 16) else {
            return (StudioStyle.surfaceSubtle, .primary)
        }
        // Blend toward a neutral midtone to keep bright brand swatches out of the preview's periphery.
        func muted(_ value: UInt32) -> Double {
            0.65 * (Double(value & 0xff) / 255) + 0.35 * 0.65
        }
        let r = muted(rgb >> 16), g = muted(rgb >> 8), b = muted(rgb)
        func linear(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        let luminance = 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
        // Pick the ink with the higher WCAG contrast ratio against the fill.
        let contrastWhite = 1.05 / (luminance + 0.05), contrastBlack = (luminance + 0.05) / 0.05
        return (Color(.sRGB, red: r, green: g, blue: b), contrastWhite >= contrastBlack ? .white : .black)
    }
}
