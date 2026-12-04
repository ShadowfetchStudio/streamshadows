import SwiftUI

struct LocalLatencyCheckView: View {
    let preset: VideoQualityPreset
    let encoder: VideoEncoderPreference
    let ffmpegPath: String
    let outputActive: Bool

    @State private var request: UUID?
    @State private var result: LocalLatencyResult?
    @State private var issue: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Local latency check", systemImage: "stopwatch")
                .font(.headline)
            Text("Times eight picture changes through your encoder and a decoder on this Mac. The result excludes YouTube delivery and viewer buffering.")
                .font(.caption)
                .foregroundStyle(.secondary)
            if let result {
                Text("\(result.medianMilliseconds, specifier: "%.1f") ms median · \(result.maximumMilliseconds, specifier: "%.1f") ms slowest")
                    .font(.body.monospacedDigit())
                Text("\(result.preset.rawValue) · \(result.encoder.title) · \(result.samples.count) changes")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let issue {
                Label(issue, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .textSelection(.enabled)
            }
            if request != nil {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Measuring…").font(.callout)
                    Spacer()
                    Button("Cancel") { request = nil }
                }
            } else {
                Button("Run local check") {
                    result = nil
                    issue = nil
                    request = UUID()
                }
                .disabled(outputActive)
                if outputActive { Text("Available when streaming and recording have stopped.").font(.caption) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: request) {
            guard let identifier = request else { return }
            do {
                let measured = try await LocalLatencyCheck.run(preset: preset, encoder: encoder, ffmpegPath: ffmpegPath)
                if !Task.isCancelled, request == identifier { result = measured }
            } catch {
                if !Task.isCancelled, request == identifier { issue = error.localizedDescription }
            }
            if request == identifier { request = nil }
        }
        .onChange(of: outputActive) { _, active in if active { request = nil } }
        .onDisappear { request = nil }
    }
}
