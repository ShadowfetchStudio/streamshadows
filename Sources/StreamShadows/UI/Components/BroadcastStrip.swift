import SwiftUI

/// Shows the selected routes before a broadcast, then the measured signal as it leaves the Mac.
struct BroadcastStrip: View {
    @ObservedObject var viewModel: StreamViewModel
    let openInspector: (InspectorTab) -> Void

    var body: some View {
        let profile = viewModel.publishingProfile
        HStack(spacing: 16) {
            destinationButton
            Spacer(minLength: 0)
            separator

            if viewModel.hasNoLiveOutput {
                Label("No destination is receiving the stream", systemImage: "exclamationmark.triangle.fill")
                    .font(.subheadline.weight(.medium)).foregroundStyle(StudioStyle.warningInk)
                Spacer()
                Button("Manage Destinations") { openInspector(.destinations) }.controlSize(.small)
            } else if viewModel.streamState.isLive {
                liveReadings(profile: profile)
            } else {
                routeButton("Capture", value: viewModel.captureSetupIssue == nil ? viewModel.activeSourceSummary : "Check source",
                            tab: .sources, icon: viewModel.sourceMode.symbolName)
                separator
                routeButton("Live output", value: "\(viewModel.qualityPreset.resolution) · \(profile.fps) fps", tab: .output, icon: "rectangle.stack")
                separator
                routeButton("Latency mode", value: viewModel.latencyMode.shortLabel, tab: .output, icon: "timer")
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
        .background(StudioStyle.surfaceSubtle)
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
                    metric("Destinations", value: "0 of \(names.count) sending")
                        .foregroundStyle(StudioStyle.warningInk).fixedSize()
                } else if !disconnected.isEmpty {
                    metric("Destinations", value: "\(disconnected.count) disconnected")
                        .foregroundStyle(StudioStyle.warningInk).fixedSize()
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
        .accessibilityValue(names.map { name in
            disconnected.contains { $0.displayName == name } ? "\(name), disconnected" : name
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
            VStack(alignment: .leading, spacing: 1) {
                Text("Connection").font(.caption).foregroundStyle(.secondary)
                Label(status, systemImage: limited ? "arrow.down.right" : "waveform.path.ecg")
                    .font(.subheadline.weight(.semibold))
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
                HStack(spacing: 8) {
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

    private func routeButton(_ title: String, value: String, tab: InspectorTab, icon: String) -> some View {
        Button { openInspector(tab) } label: {
            HStack(spacing: 7) {
                Image(systemName: icon).foregroundStyle(StudioStyle.accentInk)
                metric(title, value: value)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityLabel("Open \(tab.rawValue.lowercased()) settings for \(title.lowercased())")
        .accessibilityValue(value)
        .help("Open \(tab.rawValue)")
    }

    private func metric(_ title: String, value: String, ink: Color = .primary) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value)
                .font(.system(.body, design: .rounded).weight(.semibold).monospacedDigit())
                .foregroundStyle(ink)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .accessibilityElement(children: .combine)
    }
}
