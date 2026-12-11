import SwiftUI

/// Sender measurements stop updating with the broadcast and remain available for review.
struct UplinkDiagnostics: View {
    let telemetry: StreamTelemetry
    let history: UplinkHistory
    let state: StreamState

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
                    if let rate = telemetry.liveBitrateKbps {
                        Text("\(rate.formatted()) kbps")
                            .font(.caption.monospacedDigit().weight(.medium))
                            .accessibilityLabel("Encoder target \(rate) kilobits per second")
                            .help("Current video encoder target")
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
            }
        }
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
