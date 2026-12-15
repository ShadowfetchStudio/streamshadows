import SwiftUI

/// Shows the selected routes before a broadcast, then the measured signal as it leaves the Mac.
struct BroadcastStrip: View {
    @ObservedObject var viewModel: StreamViewModel
    let openInspector: (InspectorTab) -> Void

    var body: some View {
        let profile = viewModel.publishingProfile
        HStack(spacing: 10) {
            destinationButton
            separator

            if viewModel.hasNoLiveOutput {
                Label("No destination is receiving the stream", systemImage: "exclamationmark.triangle.fill")
                    .font(.subheadline.weight(.medium)).foregroundStyle(StudioStyle.warningInk)
                Spacer()
                Button("Manage Destinations") { openInspector(.destinations) }.controlSize(.small)
            } else if viewModel.streamState.isLive {
                liveReadings(profile: profile)
            } else {
                if viewModel.streamState.isActive {
                    setupButton("Capture", value: viewModel.captureSetupIssue == nil ? viewModel.activeSourceSummary : "Check source",
                                icon: viewModel.sourceMode.symbolName) { openInspector(.sources) }
                } else {
                    preflightButton
                }
                separator
                setupButton("Video bitrate", value: "\(profile.videoKbps.formatted()) kbps",
                            icon: "speedometer") { viewModel.openOutput(.video) }
                separator
                setupButton("Latency mode", value: viewModel.latencyMode.shortLabel,
                            icon: "timer") { viewModel.openOutput(.video) }
            }
        }
    }

    private var separator: some View {
        Divider().frame(height: 25)
    }

    private var destinationButton: some View {
        let enabled = viewModel.destinations.filter(\.isEnabled)
        let names = enabled.map(\.platform.displayName)
        let summary = names.isEmpty ? "Set up destinations" :
            names.prefix(2).joined(separator: ", ") + (names.count > 2 ? " +\(names.count - 2)" : "")
        let disconnected = viewModel.streamState.isActive ? viewModel.failedDestinations : []
        return Button { openInspector(.destinations) } label: {
            HStack(spacing: 9) {
                if let first = enabled.first {
                    HStack(spacing: -4) {
                        PlatformBadge(platform: first.platform, size: 24)
                        if enabled.count > 1 { PlatformBadge(platform: enabled[1].platform, size: 24) }
                    }
                } else {
                    Image(systemName: "antenna.radiowaves.left.and.right")
                        .foregroundStyle(StudioStyle.accentInk)
                }
                if viewModel.hasNoLiveOutput {
                    metric("Destinations", value: "0 of \(names.count) sending", ink: StudioStyle.warningInk).fixedSize()
                } else if !disconnected.isEmpty {
                    metric("Destinations", value: "\(disconnected.count) disconnected", ink: StudioStyle.warningInk).fixedSize()
                } else if viewModel.streamState.isActive && !viewModel.routes.isEmpty {
                    let count = viewModel.routes.values.filter { $0 == .sending }.count
                    metric("Destinations", value: "\(count) of \(names.count) sending").fixedSize()
                } else {
                    ViewThatFits(in: .horizontal) {
                        metric("Destinations", value: summary).fixedSize()
                        metric("Destinations", value: "\(names.count) enabled").fixedSize()
                    }
                }
                Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Open destinations")
        .accessibilityValue(enabled.isEmpty ? "None selected" : enabled.map { destination in
            let platform = destination.platform
            guard viewModel.streamState.isActive else { return platform.displayName }
            let state = viewModel.destinationStatus(platform)
            return "\(platform.displayName), \(state)"
        }.joined(separator: ", "))
        .help(names.isEmpty ? "Set up destinations" : "Open settings for " + names.joined(separator: ", "))
    }

    @ViewBuilder
    private func liveReadings(profile: PublishingProfile) -> some View {
        let telemetry = viewModel.telemetry
        let limited = telemetry.liveBitrateKbps.map { $0 < profile.videoKbps } ?? false
        let measured = telemetry.framesSent > 0
        let health = viewModel.streamHealth
        let healthInk = health == .poor ? StudioStyle.dangerInk :
            (limited || health == .fair ? StudioStyle.warningInk : StudioStyle.healthyInk)
        let status = connectionStatus(measured: measured, limited: limited, health: health)
        Button { openInspector(.output) } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text("Connection").font(.callout).foregroundStyle(StudioStyle.secondaryInk)
                Label(status, systemImage: limited ? "arrow.down.right" : "waveform.path.ecg")
                    .font(.body.weight(.medium))
                    .lineLimit(1).fixedSize()
                    .foregroundStyle(healthInk)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityLabel("Open connection diagnostics")
        .accessibilityValue(status)
        .help(limited ? "Encoder target reduced to \(telemetry.liveBitrateKbps ?? 0) kbps. Open Output for connection history." : "Open Output for connection diagnostics.")
        separator
        ViewThatFits(in: .horizontal) {
            if !viewModel.bitrateHistory.isEmpty {
                HStack(spacing: 5) {
                    metric("Bitrate", value: measured ? telemetry.bitrate : "—")
                    BitrateSparklineView(samples: viewModel.bitrateHistory, targetKbps: Double(profile.videoKbps), health: health)
                }
                .fixedSize()
            }
            metric("Bitrate", value: measured ? telemetry.bitrate : "—").fixedSize()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        separator
        metric("Frame rate", value: measured ? "\(telemetry.fps) fps" : "—")
            .frame(maxWidth: .infinity, alignment: .leading)
        if telemetry.droppedFrames > 0 {
            metric("Dropped", value: telemetry.droppedFrames.formatted(), ink: StudioStyle.warningInk)
        }
        separator
        if let send = telemetry.sendDelayMs {
            metric("Send delay · \(viewModel.latencyMode.shortLabel)", value: String(format: "%.0f ms", send),
                   ink: send > 400 ? StudioStyle.warningInk : .primary)
                .help(viewModel.readyDestinations.count > 1
                      ? "Capture to the shared handoff into FFmpeg’s destination queues. Platform and player delay are additional."
                      : "Capture to local network handoff, including estimated TCP backlog. Platform and player delay are additional.")
        } else if let pipe = telemetry.pipelineLatencyMs {
            metric("Encoder input", value: String(format: "%.0f ms", pipe))
                .help("Capture to encoder input on this Mac.")
        } else {
            metric("Send delay", value: "—").help("Waiting for a capture-to-network measurement.")
        }
    }

    private func connectionStatus(measured: Bool, limited: Bool, health: StreamHealthLevel) -> String {
        if !viewModel.failedDestinations.isEmpty { return health.label }
        if viewModel.telemetry.sendingFast { return "Sending fast" }
        if limited { return "Uplink limited" }
        if viewModel.telemetry.queuePressure { return "Queue spike" }
        return measured ? health.label : "Measuring…"
    }

    private var preflightButton: some View {
        let checks = viewModel.preflight
        let blocks = checks.filter { $0.result == .blocked }.count
        let warnings = checks.filter { $0.result == .caution }.count
        let value = blocks > 0 ? (blocks == 1 ? "1 issue" : "\(blocks) issues") :
                    warnings > 0 ? (warnings == 1 ? "1 warning" : "\(warnings) warnings") : "Ready"
        let symbol = blocks > 0 ? "exclamationmark.circle.fill" :
                     warnings > 0 ? "exclamationmark.triangle.fill" : "checkmark.circle.fill"
        return setupButton("Preflight", value: value, icon: symbol,
                           ink: blocks > 0 ? StudioStyle.dangerInk : warnings > 0 ? StudioStyle.warningInk : StudioStyle.healthyInk) {
            viewModel.studioTool = .preflight
        }
    }

    private func setupButton(_ title: String, value: String, icon: String, ink: Color = StudioStyle.secondaryInk,
                             action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: icon).foregroundStyle(ink)
                metric(title, value: value)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityLabel("Open \(title.lowercased())")
        .accessibilityValue(value)
        .help("Open \(title.lowercased())")
    }

    private func metric(_ title: String, value: String, ink: Color = .primary) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.callout).foregroundStyle(StudioStyle.secondaryInk)
            Text(value)
                .font(.body.weight(.medium).monospacedDigit())
                .foregroundStyle(ink)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .accessibilityElement(children: .combine)
    }
}
