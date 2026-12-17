import SwiftUI

struct EncoderCheckInput: Equatable {
    let path: String?
    let encoder: VideoEncoderPreference
    let preset: VideoQualityPreset

    @MainActor init(_ model: StreamViewModel) {
        path = model.detectedFFmpegPath
        encoder = model.encoderPreference
        preset = model.qualityPreset
    }
}

struct PreflightView: View {
    @ObservedObject var model: StreamViewModel
    @State private var testing = false
    @State private var tested: (input: EncoderCheckInput, result: PreflightCheck)?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let input = EncoderCheckInput(model)
        let result = tested?.input == input ? tested?.result : nil
        let checks = (result.map { [$0] } ?? []) + model.preflight
        let blockedChecks = checks.filter { $0.result == .blocked }
        let blocked = blockedChecks.count
        let ordered = blockedChecks + checks.filter { $0.result == .caution } + checks.filter { $0.result == .pass }
        let warnings = checks.filter { $0.result == .caution }.count
        let color = blocked > 0 ? StudioStyle.dangerInk : warnings > 0 ? StudioStyle.warningInk : StudioStyle.healthyInk
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Image(systemName: blocked > 0 ? "exclamationmark.octagon.fill" : warnings > 0 ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .font(.title).foregroundStyle(color).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(blocked > 0 ? "Setup incomplete" : warnings > 0 ? "Review before going live" : "Local setup ready")
                        .font(.headline).accessibilityAddTraits(.isHeader)
                    Text(blocked > 0 ? "Resolve the blocked items first. Warnings are optional." :
                            "Confirm your key and live status in the platform dashboard.")
                        .font(.callout).foregroundStyle(StudioStyle.secondaryInk)
                }
                Spacer()
                Text("\(checks.count - blocked - warnings) of \(checks.count) ready")
                    .font(.callout.weight(.medium).monospacedDigit()).fixedSize()
            }
            .padding(.horizontal, 12).padding(.vertical, 6)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(ordered) { item in
                        row(item)
                        if item.id != ordered.last?.id { Divider().padding(.leading, 28) }
                    }
                }
                .padding(.horizontal, 14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(StudioStyle.surface, in: RoundedRectangle(cornerRadius: 13))
            }
            .scrollBounceBehavior(.basedOnSize)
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
                            tested = (input, .init("Encoder test", .pass, "\(preset.resolution) H.264 and AAC encoded successfully."))
                        } catch {
                            tested = (input, .init("Encoder test", .blocked, "Check FFmpeg and the selected H.264 encoder in Output.", .video))
                        }
                    }
                }.disabled(testing || model.detectedFFmpegPath == nil || model.isEncodingActive)
                .help(testDescription)
                if testing {
                    ProgressView().controlSize(.small).accessibilityLabel("Testing encoder")
                }
                Text(testDescription).font(.callout).foregroundStyle(StudioStyle.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                if !model.streamState.isActive, let first = blockedChecks.first, let target = first.destination {
                    Button(first.repairTitle) {
                        model.reviewPreflightIssue(target, platform: first.platform)
                    }
                    .buttonStyle(.borderedProminent).tint(StudioStyle.startButton)
                    .disabled(testing)
                } else if !model.streamState.isActive {
                    Button("Go Live") {
                        guard !model.streamState.isActive, model.canStartStream else { return }
                        dismiss()
                        model.startStream()
                    }
                        .buttonStyle(.borderedProminent).tint(StudioStyle.startButton)
                        .disabled(testing || !model.canStartStream || result?.result == .blocked)
                }
            }
        }
    }

    private var testDescription: String {
        if testing { return "Encoding a local sample…" }
        if model.detectedFFmpegPath == nil { return "Set up FFmpeg in Output to test the encoder." }
        if model.isEncodingActive { return "Stop active outputs to test the encoder." }
        return "Uses synthetic video and audio on this Mac."
    }

    private func row(_ item: PreflightCheck) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: item.result == .pass ? "checkmark.circle.fill" :
                    item.result == .blocked ? "xmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(item.result == .pass ? StudioStyle.healthyInk : item.result == .blocked ? StudioStyle.dangerInk : StudioStyle.warningInk)
                .frame(width: 18)
                .accessibilityLabel(item.result == .pass ? "Ready" : item.result == .blocked ? "Blocked" : "Warning")
            VStack(alignment: .leading, spacing: 3) {
                Text(item.label).fontWeight(.medium)
                Text(item.detail).font(.callout).foregroundStyle(StudioStyle.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            Spacer(minLength: 4)
            if item.result != .pass, let destination = item.destination {
                Button(item.platform?.displayName ?? destination.rawValue) {
                    model.reviewPreflightIssue(destination, platform: item.platform)
                }
                    .controlSize(.small).disabled(testing)
                    .accessibilityLabel("Review \(item.platform?.displayName ?? item.label) in \(destination.rawValue)")
                    .help("Review \(item.platform?.displayName ?? item.label) in \(destination.rawValue)")
            }
        }.padding(.vertical, 9)
    }
}

private struct ReadingStyle: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack {
            configuration.label.foregroundStyle(StudioStyle.secondaryInk)
            Spacer()
            configuration.content.fontWeight(.medium)
        }
    }
}

/// Read all counters together so a session restart cannot split the total.
struct FramePressure {
    let startup: Int
    let encoder: Int
    let send: Int

    init(_ counts: (startup: Int, encoder: Int, send: Int)) {
        (startup, encoder, send) = counts
    }

    var total: Int { startup + encoder + send }
    var guidance: String? {
        var tips: [String] = []
        if encoder > 0 { tips.append("If replacements keep rising, try a lower frame rate or resolution.") }
        if send > 0 { tips.append("If send drops keep rising, check upload speed and bitrate.") }
        return tips.isEmpty ? nil : tips.joined(separator: " ")
    }
}

struct PerformanceView: View {
    @ObservedObject var model: StreamViewModel
    var body: some View {
        ScrollView {
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                let pressure = FramePressure(model.streamer.videoDropCounts)
                let timing = model.renderTimings
                let budget = 1000.0 / Double(model.qualityPreset.fps)
                let utilization = timing.averageMs / budget
                VStack(alignment: .leading, spacing: 14) {
                    Toggle("Performance mode · limit preview to 12 fps", isOn: $model.performanceMode)
                    GroupBox("Compositor") {
                        VStack(spacing: 8) {
                            LabeledContent("Output slots", value: timing.frames.formatted())
                            LabeledContent("Missed slots", value: timing.missed.formatted())
                            LabeledContent("Average / peak render time", value: String(format: "%.2f / %.2f ms", timing.averageMs, timing.peakMs))
                            ProgressView(value: min(1, utilization))
                                .accessibilityLabel("Average frame budget used")
                                .accessibilityValue(utilization.formatted(.percent.precision(.fractionLength(0))))
                                .tint(utilization > 0.8 ? StudioStyle.warningInk : Color.accentColor)
                            Text(String(format: "%.2f ms available per output frame · includes cached frames", budget))
                                .font(.callout).foregroundStyle(StudioStyle.secondaryInk)
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(8)
                    }
                    GroupBox("Encoders") {
                        VStack(spacing: 8) {
                            LabeledContent("Stream FPS / speed", value: "\(model.telemetry.fps) / \(model.telemetry.speed)")
                            LabeledContent("Dropped stream frames", value: pressure.total.formatted())
                            if pressure.total > 0 {
                                LabeledContent("During startup", value: pressure.startup.formatted())
                                LabeledContent("Replaced before encoding", value: pressure.encoder.formatted())
                                LabeledContent("Dropped before sending", value: pressure.send.formatted())
                                if let guidance = pressure.guidance {
                                    Text(guidance).font(.callout).foregroundStyle(StudioStyle.secondaryInk)
                                }
                            }
                            LabeledContent("Dropped recording frames", value: model.recorder.droppedVideoFrames.formatted())
                            if let latency = model.telemetry.pipelineLatencyMs {
                                LabeledContent("Video pipeline", value: String(format: "%.1f ms", latency))
                            }
                            if model.replayBuffer != nil {
                                LabeledContent("Replay available", value: "\(model.replayBufferedSeconds) seconds")
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(8)
                    }
                    UplinkDiagnostics(telemetry: model.telemetry, history: model.uplinkHistory, state: model.streamState)
                }.monospacedDigit().labeledContentStyle(ReadingStyle())
            }
        }
    }
}
