import SwiftUI

/// Shows setup before transmission, then switches to measurements from the publisher.
struct BroadcastSignalBar: View {
    @ObservedObject var viewModel: StreamViewModel
    @Binding var inspectorTab: InspectorTab
    @State private var showHealthDetails = false

    var body: some View {
        HStack(spacing: 16) {
            if viewModel.streamState.isLive {
                liveStatus
            } else {
                setupStatus
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 8)
        .background(StudioStyle.surfaceSubtle)
    }

    private var setupStatus: some View {
        Group {
            setting(.sources, title: "Capture source", value: sourceName, icon: "rectangle.inset.filled",
                    issue: viewModel.captureSetupIssue)
            Divider().frame(height: 24)
            setting(.destinations, title: "Destinations", value: destinations, icon: "antenna.radiowaves.left.and.right",
                    issue: StreamDestinationConfig.setupIssue(in: viewModel.destinations))
            Divider().frame(height: 24)
            let preset = viewModel.publishingPreset
            setting(.output, title: "Live output", value: "\(preset.height)p · \(preset.fps) fps · \(mbps(Double(preset.videoBitrateKbps)))",
                    icon: "cpu", issue: viewModel.detectedFFmpegPath == nil ? "Set up FFmpeg in Output." : nil)
        }
    }

    private var sourceName: String {
        if viewModel.sourceMode == .cameraOnly {
            return viewModel.cameras.first { $0.id == viewModel.selectedCameraID }?.name ?? "Choose a camera"
        }
        if viewModel.screenTargetMode == .window {
            return viewModel.selectedWindow?.displayLabel ?? "Choose a window"
        }
        return viewModel.displays.first { $0.id == viewModel.selectedDisplayID }?.name ?? "Choose a display"
    }

    private var destinations: String {
        let names = viewModel.destinations.filter(\.isEnabled).map(\.platform.displayName)
        return names.isEmpty ? "Choose a destination" : names.joined(separator: ", ")
    }

    private func setting(_ tab: InspectorTab, title: String, value: String, icon: String, issue: String?) -> some View {
        Button {
            inspectorTab = tab
        } label: {
            HStack(spacing: 9) {
                Image(systemName: issue == nil ? icon : "exclamationmark.triangle.fill")
                    .foregroundStyle(issue == nil ? StudioStyle.accentInk : StudioStyle.warningInk)
                VStack(alignment: .leading, spacing: 2) {
                    caption(title)
                    Text(issue ?? value)
                        .font(.callout.weight(.semibold))
                        .lineLimit(1)
                }
                Spacer(minLength: 2)
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(issue ?? value)
        .accessibilityHint("Open \(tab.rawValue) settings")
        .help(issue ?? "Open \(tab.rawValue) settings")
    }

    private var healthInspector: InspectorTab {
        if !viewModel.failedDestinations.isEmpty { return .destinations }
        return viewModel.captureSetupIssue == nil ? .output : .sources
    }

    private var liveStatus: some View {
        let telemetry = viewModel.telemetry
        let recentBitrate = viewModel.recentBitrateKbps
        let health = viewModel.streamHealth
        let color = health == .excellent ? StudioStyle.accentInk : (health == .fair ? StudioStyle.warningInk : StudioStyle.dangerInk)
        return Group {
            Button {
                showHealthDetails.toggle()
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Label(health.label, systemImage: health == .excellent ? "waveform.path.ecg" : "exclamationmark.triangle.fill")
                        .font(.callout.weight(.bold))
                        .foregroundStyle(color)
                    Text(verbatim: String(viewModel.streamHealthDetail.prefix { $0 != "." }))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .frame(maxWidth: 270, alignment: .leading)
            .popover(isPresented: $showHealthDetails, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 10) {
                    Label("Stream health", systemImage: "waveform.path.ecg")
                        .font(.headline)
                    Text(viewModel.streamHealthDetail)
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Open \(healthInspector.rawValue)") {
                        showHealthDetails = false
                        inspectorTab = healthInspector
                    }
                    .controlSize(.small)
                }
                .padding(14)
                .frame(width: 270, alignment: .leading)
            }
            .accessibilityLabel("Stream health, \(health.label)")
            .accessibilityValue(viewModel.streamHealthDetail)
            .help(viewModel.streamHealthDetail)
            Divider().frame(height: 28)

            HStack(spacing: 8) {
                readout(recentBitrate == nil ? "Average bitrate" : "Recent bitrate",
                        value: (recentBitrate ?? telemetry.bitrateKbps).map(mbps) ?? "Unavailable")
                if recentBitrate != nil && !viewModel.bitrateHistory.isEmpty {
                    BitrateSparklineView(samples: viewModel.bitrateHistory,
                                         targetKbps: Double(viewModel.publishingPreset.videoBitrateKbps),
                                         health: health)
                        .accessibilityHidden(true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .help(recentBitrate == nil
                  ? "FFmpeg’s average since the encoder started. Recent output size is unavailable."
                  : "Recent encoded output over approximately five seconds. The dotted line is the target video bitrate.")
            Divider().frame(height: 28)
            readout("Encode speed", value: telemetry.speedMultiplier.map { String(format: "%.2f×", $0) } ?? "—")
                .frame(maxWidth: .infinity, alignment: .leading)
                .help("1.00× means the encoder is keeping up with real time.")
            readout("Frame rate", value: "\(telemetry.fps) fps")
                .frame(maxWidth: .infinity, alignment: .leading)
            readout("Input drops", value: telemetry.droppedFrames.formatted())
                .frame(maxWidth: .infinity, alignment: .leading)
                .help("Total video frames discarded by the publisher input during this encoder session.")
            Divider().frame(height: 28)
            setting(.destinations, title: "Sending to", value: destinations, icon: "antenna.radiowaves.left.and.right",
                    issue: viewModel.failedDestinations.isEmpty ? nil : "Check destinations")
                .frame(maxWidth: 170)
        }
    }

    private func readout(_ title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            caption(title)
            Text(value)
                .font(.system(.headline, design: .monospaced).weight(.semibold))
        }
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityElement(children: .combine)
    }

    private func caption(_ title: String) -> some View {
        Text(title)
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)
    }

    private func mbps(_ kbps: Double) -> String {
        String(format: "%.1f Mbps", kbps / 1000)
    }
}
