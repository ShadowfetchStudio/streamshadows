import SwiftUI

struct PreflightView: View {
    @ObservedObject var model: StreamViewModel
    @State private var testing = false
    @State private var result: PreflightCheck?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Local checks only. Nothing is sent to a platform. Confirm your key and public broadcast in the platform dashboard.")
                .font(.callout).foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(model.preflight) { item in row(item) }
                    if let result { row(result) }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Button(testing ? "Testing…" : "Test Encoder") {
                    guard let binary = model.detectedFFmpegPath else { return }
                    let preset = model.qualityPreset
                    let encoder = model.encoderPreference
                    testing = true
                    Task {
                        defer { testing = false }
                        do {
                            try await Task.detached {
                                try PreflightCheck.testEncoder(binary: binary, encoder: encoder, preset: preset)
                            }.value
                            result = .init("Encoder test", .pass, "\(preset.resolution) H.264 and AAC encoded successfully.")
                        } catch {
                            result = .init("Encoder test", .blocked, "Check FFmpeg and the selected H.264 encoder in Output.")
                        }
                    }
                }.disabled(testing || model.detectedFFmpegPath == nil || model.isEncodingActive)
                Spacer()
                if !model.streamState.isActive {
                    Button("Go Live") { dismiss(); model.startStream() }
                        .buttonStyle(.borderedProminent)
                        .disabled(testing || !model.canStartStream || result?.result == .blocked)
                }
            }
        }
    }

    private func row(_ item: PreflightCheck) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: item.result == .pass ? "checkmark.circle.fill" :
                    item.result == .blocked ? "xmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(item.result == .pass ? StudioStyle.healthyInk : item.result == .blocked ? StudioStyle.dangerInk : StudioStyle.warningInk)
                .accessibilityLabel(item.result == .pass ? "Ready" : item.result == .blocked ? "Blocked" : "Warning")
            VStack(alignment: .leading, spacing: 3) {
                Text(item.label).fontWeight(.medium)
                Text(item.detail).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
            }
        }
    }
}

private struct ReadingStyle: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack {
            configuration.label.foregroundStyle(.secondary)
            Spacer()
            configuration.content.fontWeight(.medium)
        }
    }
}

struct PerformanceView: View {
    @ObservedObject var model: StreamViewModel
    var body: some View {
        ScrollView {
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                let timing = model.renderTimings
                let budget = 1000.0 / Double(model.qualityPreset.fps)
                VStack(alignment: .leading, spacing: 14) {
                    Toggle("Performance mode · limit preview to 12 fps", isOn: $model.performanceMode)
                    GroupBox("Compositor") {
                        VStack(spacing: 8) {
                            LabeledContent("Output slots", value: timing.frames.formatted())
                            LabeledContent("Missed slots", value: timing.missed.formatted())
                            LabeledContent("Average / peak render time", value: String(format: "%.2f / %.2f ms", timing.averageMs, timing.peakMs))
                            ProgressView(value: min(1, timing.averageMs / budget))
                                .tint(timing.averageMs > budget * 0.8 ? .orange : .accentColor)
                            Text(String(format: "%.2f ms available per output frame · includes cached frames", budget))
                                .font(.caption).foregroundStyle(.secondary)
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(8)
                    }
                    GroupBox("Encoders") {
                        VStack(spacing: 8) {
                            LabeledContent("Stream FPS / speed", value: "\(model.telemetry.fps) / \(model.telemetry.speed)")
                            LabeledContent("Dropped stream frames", value: model.telemetry.droppedFrames.formatted())
                            LabeledContent("Dropped recording frames", value: model.recorder.droppedVideoFrames.formatted())
                            if let latency = model.telemetry.pipelineLatencyMs {
                                LabeledContent("Video pipeline", value: String(format: "%.1f ms", latency))
                            }
                            if let buffer = model.replayBuffer {
                                LabeledContent("Replay available", value: "\(buffer.snapshot().duration) seconds")
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(8)
                    }
                    UplinkDiagnostics(telemetry: model.telemetry, history: model.uplinkHistory, state: model.streamState)
                }.monospacedDigit().labeledContentStyle(ReadingStyle())
            }
        }
    }
}
