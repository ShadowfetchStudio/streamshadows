import Accessibility
import AppKit
import SwiftUI

/// Sender measurements stop updating with the broadcast and remain available for review.
struct UplinkDiagnostics: View {
    let telemetry: StreamTelemetry
    let history: UplinkHistory
    let state: StreamState
    @State private var copyFeedback: (message: String, id: UUID)?

    private var title: String {
        if state.isLive { return "Live connection" }
        if state.isActive { return "Connection" }
        return "Last stream"
    }

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label(title, systemImage: "waveform.path.ecg")
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    if history.hasMeasurements || telemetry.framesSent > 0 {
                        Button(action: copyReport) {
                            Label(copyFeedback?.message ?? "Copy report", systemImage: "doc.on.doc")
                        }
                        .font(.caption)
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Copy connection report")
                        .help("Copy numeric connection readings and bitrate changes. Excludes stream keys, URLs and logs.")
                        .task(id: copyFeedback?.id) {
                            guard copyFeedback != nil else { return }
                            do { try await Task.sleep(for: .seconds(2)) } catch { return }
                            copyFeedback = nil
                        }
                    }
                }
                if history.hasMeasurements || telemetry.liveBitrateKbps != nil {
                    HStack(spacing: 6) {
                        reading("Send pace", value: pace(telemetry.sendPace), warning: telemetry.sendingFast)
                            .help("Seconds of video handed to FFmpeg per second. 1.00× is real time.")
                        reading("TCP queue", value: duration(telemetry.socketBacklogMs), warning: telemetry.queuePressure)
                            .help("Estimated delay from pending and unacknowledged data on this Mac’s connection.")
                        reading("Queue jitter", value: duration(telemetry.networkJitterMs))
                            .help("Variation in estimated TCP queue delay.")
                    }
                } else if let speed = telemetry.speedMultiplier {
                    LabeledContent("FFmpeg average speed", value: pace(speed))
                        .font(.callout.monospacedDigit())
                }
                if let peak = history.peakBacklogMs {
                    queueChart
                    HStack {
                        Text("Stream peaks")
                        Spacer()
                        Text("\(pace(history.peakPace)) pace · \(duration(peak)) queued")
                            .monospacedDigit()
                    }
                    .font(.caption)
                    .accessibilityElement(children: .combine)
                } else if state == .starting {
                    Text("Waiting for the first frames…").font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("TCP queue estimates are available for a single destination with Apple VideoToolbox.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let rate = telemetry.liveBitrateKbps {
                    HStack {
                        Text("Target \(rate.formatted()) kbps")
                        Spacer()
                        Label("\(history.bitrateReductions)", systemImage: "arrow.down.right")
                        Label("\(history.bitrateIncreases)", systemImage: "arrow.up.right")
                    }
                    .font(.caption.monospacedDigit())
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Video target \(rate) kilobits per second, \(history.bitrateReductions) reductions, \(history.bitrateIncreases) increases")
                    .help("Video encoder target and the number of decreases and increases observed during this stream.")
                }
            }
        }
    }

    private func copyReport() {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        let copied = pasteboard.setString(history.connectionReport(latest: telemetry), forType: .string)
        copyFeedback = (copied ? "Copied" : "Copy failed", UUID())
        AccessibilityNotification.Announcement(copied ? "Connection report copied" : "Could not copy connection report").post()
    }

    private func reading(_ label: String, value: String, warning: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value)
                .font(.system(.body, design: .rounded).weight(.semibold).monospacedDigit())
                .foregroundStyle(warning ? StudioStyle.warningInk : .primary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label), \(value == "—" ? "Unavailable" : value)")
    }

    private var queueChart: some View {
        let recentPeak = history.samples.map(\.backlogMs).max()
        return VStack(spacing: 4) {
            HStack {
                Text("TCP queue · last \(UplinkHistory.window) s")
                Spacer()
                Text("Max \(duration(recentPeak))").monospacedDigit()
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            Canvas { context, size in
                let step = size.width / CGFloat(UplinkHistory.window)
                let scale = max(200, recentPeak ?? 0)
                for sample in history.samples {
                    let x = size.width - CGFloat(history.latestSecond - sample.second + 1) * step
                    let height = max(2, CGFloat(sample.backlogMs / scale) * size.height)
                    let bar = CGRect(x: x, y: size.height - height, width: max(1, step - 1), height: height)
                    let color = sample.backlogMs >= StreamTelemetry.queueWarningMs ? StudioStyle.warningInk : StudioStyle.accent
                    context.fill(Path(roundedRect: bar, cornerRadius: 1), with: .color(color))
                }
            }
            .frame(height: 40)
            .padding(5)
            .background(StudioStyle.canvas, in: RoundedRectangle(cornerRadius: 6))
            .accessibilityHidden(true)
        }
        .accessibilityElement(children: .combine)
        .help("Each bar shows the highest queue estimate in one second. Empty intervals have no samples.")
    }

    private func duration(_ value: Double?) -> String {
        value.map { String(format: "%.0f ms", $0) } ?? "—"
    }

    private func pace(_ value: Double?) -> String {
        value.map { String(format: "%.2f×", $0) } ?? "—"
    }
}

extension UplinkHistory {
    func connectionReport(latest: StreamTelemetry) -> String {
        var lines = ["StreamShadows · Local connection report"]
        if let target = latest.liveBitrateKbps {
            lines.append("Video target \(target) kbps")
        }
        if let lowest = lowestBitrateKbps {
            lines.append("Lowest target \(lowest) kbps · reductions \(bitrateReductions) · increases \(bitrateIncreases)")
        }
        if latest.framesSent > 0 {
            lines.append("Latest connection · \(latest.framesSent) frames sent · \(latest.droppedFrames) dropped")
            if let rate = latest.bitrateKbps, rate.isFinite, rate > 0 {
                lines.append(String(format: "FFmpeg bitrate %.0f kbps", rate))
            }
            if let speed = latest.speedMultiplier {
                lines.append(String(format: "FFmpeg average speed %.2f×", speed))
            }
        }
        if let delay = latest.sendDelayMs {
            lines.append(String(format: "Send delay %.0f ms", delay))
        }
        if let pace = latest.sendPace {
            lines.append(String(format: "Send pace %.2f×", pace))
        }
        if let peakPace {
            lines.append(String(format: "Peak send pace %.2f×", peakPace))
        }
        if let queue = latest.socketBacklogMs {
            lines.append(String(format: "TCP queue %.0f ms", queue))
        }
        if let jitter = latest.networkJitterMs {
            lines.append(String(format: "Queue jitter %.0f ms", jitter))
        }
        if let peakBacklogMs {
            lines.append(String(format: "Peak TCP queue %.0f ms", peakBacklogMs))
        }
        if let peak = samples.max(by: { $0.backlogMs < $1.backlogMs }) {
            let threshold = StreamTelemetry.queueWarningMs
            let elevated = samples.filter { $0.backlogMs >= threshold }.count
            lines.append("Last \(Self.window) s · queue ≥ \(Int(threshold)) ms in \(elevated) of \(samples.count) sampled seconds")
            let peakDelay = String(format: "%.0f ms", peak.backlogMs)
            lines.append("Window peak \(peakDelay), \(latestSecond - peak.second) s before latest reading")
        }
        return lines.joined(separator: "\n")
    }
}
