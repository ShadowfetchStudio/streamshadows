import SwiftUI

struct AudioMixerPanel: View {
    @ObservedObject var viewModel: StreamViewModel
    @State private var showMicProcessingPopover = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "slider.horizontal.3")
                    .foregroundStyle(StudioStyle.accentInk)
                    .accessibilityHidden(true)
                Text("Audio mixer")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 4)

                Button {
                    viewModel.micMonitoringEnabled.toggle()
                } label: {
                    Label(viewModel.micMonitoringEnabled ? "Monitor on" : "Monitor", systemImage: "headphones")
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(.bordered)
                .tint(viewModel.micMonitoringEnabled ? StudioStyle.accent : nil)
                .controlSize(.small)
                .disabled(!viewModel.hasMicPermission || viewModel.microphones.isEmpty)
                .accessibilityLabel("Headphone microphone monitor")
                .accessibilityValue(viewModel.micMonitoringEnabled ? "On" : "Off")
                .help("Listen to your processed microphone in headphones (excluded from Desktop Sound)")

                Button {
                    showMicProcessingPopover.toggle()
                } label: {
                    Label(micProcessingActive ? "Mic FX on" : "Mic FX", systemImage: "waveform.badge.mic")
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(.bordered)
                .tint(micProcessingActive ? StudioStyle.accent : nil)
                .controlSize(.small)
                .popover(isPresented: $showMicProcessingPopover, arrowEdge: .top) {
                    micProcessingPopover
                }
                .accessibilityLabel("Microphone processing")
                .accessibilityValue(micProcessingStatus)
                .help(micProcessingStatus)

                if !viewModel.microphones.isEmpty {
                    Picker("Microphone input", selection: Binding(
                        get: { viewModel.selectedMicID ?? "" },
                        set: { viewModel.selectMicrophone($0.isEmpty ? nil : $0) }
                    )) {
                        ForEach(viewModel.microphones) { mic in
                            Text(mic.name).tag(mic.id)
                        }
                    }
                    .pickerStyle(.menu)
                    .controlSize(.small)
                    .frame(maxWidth: 200)
                    .labelsHidden()
                    .help("Select microphone input")
                }
            }

            HStack(alignment: .top, spacing: 8) {
                mixerStrip(
                    title: "Desktop Sound",
                    compactTitle: "Desktop",
                    icon: "speaker.wave.2.fill",
                    isEnabled: $viewModel.systemAudioEnabled,
                    isMuted: $viewModel.systemAudioMuted,
                    volume: $viewModel.systemAudioVolume,
                    maxVolume: 1.5,
                    peak: \.systemPeak,
                    unavailableMessage: viewModel.sourceMode.usesScreen ? nil : "Screen capture only",
                    showsDuckingBadge: true
                )
                mixerStrip(
                    title: "Microphone",
                    icon: "mic.fill",
                    isEnabled: $viewModel.micAudioEnabled,
                    isMuted: $viewModel.micAudioMuted,
                    volume: $viewModel.micAudioVolume,
                    maxVolume: 2,
                    peak: \.micPeak,
                    unavailableMessage: micUnavailableMessage
                )
                mixerStrip(
                    title: "Master Output",
                    icon: "waveform",
                    isMuted: $viewModel.masterMuted,
                    volume: $viewModel.masterVolume,
                    maxVolume: 1.5,
                    peak: \.masterPeak
                )
            }
        }
        .padding(13)
        .background(StudioStyle.surface, in: RoundedRectangle(cornerRadius: 14))
        .overlay {
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(StudioStyle.border, lineWidth: 1)
                .allowsHitTesting(false)
        }
    }

    private var gateLabel: String {
        let threshold = viewModel.micNoiseGateThreshold
        return threshold > 0.0001 ? threshold.formatted(.percent.precision(.fractionLength(0...2))) : "Off"
    }

    private var duckingLabel: String {
        let amount = viewModel.audioDuckingAmount
        return amount > 0.01 ? "-\(Int((amount * 100).rounded()))%" : "Off"
    }

    private var micProcessingActive: Bool {
        viewModel.micNoiseGateThreshold > 0.0001 || viewModel.micDelayMs > 0 || viewModel.audioDuckingAmount > 0.01
    }

    private var micProcessingStatus: String {
        "Noise gate \(gateLabel.lowercased()), sync delay \(viewModel.micDelayMs) ms, ducking \(duckingLabel.lowercased())"
    }

    private var micUnavailableMessage: String? {
        if !viewModel.hasMicPermission {
            return "Mic permission needed"
        }
        if viewModel.microphones.isEmpty {
            return "No mic detected"
        }
        return nil
    }

    private var micProcessingPopover: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("Microphone processing", systemImage: "waveform.badge.mic")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if micProcessingActive {
                    Button("Reset") {
                        viewModel.resetMicProcessing()
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)
                    .accessibilityLabel("Reset microphone processing")
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Noise gate")
                        .font(.subheadline.weight(.medium))
                    Spacer()
                    Text(gateLabel)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Slider(
                    value: Binding(
                        get: { Double(viewModel.micNoiseGateThreshold) },
                        set: { viewModel.micNoiseGateThreshold = Float($0) }
                    ),
                    in: 0...0.15
                )
                .accessibilityLabel("Noise gate")
                .accessibilityValue(gateLabel)
                Text("Suppress microphone input below this level.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Divider()

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Mic sync delay")
                        .font(.subheadline.weight(.medium))
                    Spacer()
                    Text("\(viewModel.micDelayMs) ms")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Slider(
                    value: Binding(
                        get: { Double(viewModel.micDelayMs) },
                        set: { viewModel.micDelayMs = Int($0.rounded()) }
                    ),
                    in: 0...300,
                    step: 10
                )
                .accessibilityLabel("Microphone sync delay")
                .accessibilityValue("\(viewModel.micDelayMs) milliseconds")
                Text("Delay microphone audio to line up with the camera.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Divider()

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Auto audio ducking")
                        .font(.subheadline.weight(.medium))
                    Spacer()
                    Text(duckingLabel)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Slider(
                    value: Binding(
                        get: { Double(viewModel.audioDuckingAmount) },
                        set: { viewModel.audioDuckingAmount = Float($0) }
                    ),
                    in: 0...0.70,
                    step: 0.05
                )
                .accessibilityLabel("Auto audio ducking")
                .accessibilityValue(duckingLabel)
                Text("Smoothly lower Desktop Sound while you speak.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .frame(width: 275)
    }

    private func mixerStrip(
        title: String,
        compactTitle: String? = nil,
        icon: String,
        isEnabled: Binding<Bool>? = nil,
        isMuted: Binding<Bool>,
        volume: Binding<Float>,
        maxVolume: Float,
        peak: KeyPath<AudioLevels, Float>,
        unavailableMessage: String? = nil,
        showsDuckingBadge: Bool = false
    ) -> some View {
        let isActive = (isEnabled?.wrappedValue ?? true) && unavailableMessage == nil
        let gainLabel = volume.wrappedValue.formatted(.percent.precision(.fractionLength(0)))
        let muteAction = isMuted.wrappedValue ? "Unmute \(title)" : "Mute \(title)"
        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(isActive && !isMuted.wrappedValue ? StudioStyle.accentInk : Color.secondary)
                    .accessibilityHidden(true)
                ViewThatFits(in: .horizontal) {
                    Text(title).fixedSize(horizontal: true, vertical: false)
                    Text(compactTitle ?? title)
                }
                .font(.callout.weight(.semibold))
                .lineLimit(1)
                .accessibilityLabel(title)
                .accessibilityAddTraits(.isHeader)
                if showsDuckingBadge {
                    DuckingBadgeView(meters: viewModel.meterDisplay)
                }
                Spacer(minLength: 0)
                if let isEnabled {
                    Toggle("Enable \(title)", isOn: isEnabled)
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                        .labelsHidden()
                        .disabled(unavailableMessage != nil)
                }
            }
            .frame(minHeight: 17)

            Group {
                if let unavailableMessage {
                    Text(unavailableMessage)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                } else {
                    LevelMeterView(meters: viewModel.meterDisplay, name: title, peak: peak, isMuted: !isActive || isMuted.wrappedValue)
                }
            }
            .frame(height: 13)

            HStack(spacing: 4) {
                Button {
                    isMuted.wrappedValue.toggle()
                } label: {
                    Image(systemName: isMuted.wrappedValue ? "speaker.slash.fill" : "speaker.wave.1.fill")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(isMuted.wrappedValue ? StudioStyle.accentInk : Color.secondary)
                        .frame(width: 24, height: 22)
                        .background(isMuted.wrappedValue ? StudioStyle.accent.opacity(0.14) : Color.clear, in: RoundedRectangle(cornerRadius: 5))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(unavailableMessage != nil)
                .accessibilityLabel(muteAction)
                .help(muteAction)

                Slider(
                    value: Binding(
                        get: { Double(volume.wrappedValue) },
                        set: { volume.wrappedValue = Float($0) }
                    ),
                    in: 0...Double(maxVolume)
                )
                .controlSize(.small)
                .disabled(!isActive)
                .accessibilityLabel("\(title) gain")
                .accessibilityValue(gainLabel)

                Text(gainLabel)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 32, alignment: .trailing)
                    .accessibilityHidden(true)
            }
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(StudioStyle.surfaceSubtle, in: RoundedRectangle(cornerRadius: 9))
        .overlay {
            RoundedRectangle(cornerRadius: 9)
                .strokeBorder(StudioStyle.border.opacity(0.55), lineWidth: 0.5)
                .allowsHitTesting(false)
        }
    }
}

private struct DuckingBadgeView: View {
    @ObservedObject var meters: DisplayValue<AudioLevels>

    var body: some View {
        if meters.value.isDucking {
            Text("DUCK")
                .font(.system(size: 9, weight: .bold))
                .tracking(0.4)
                .padding(.horizontal, 5)
                .padding(.vertical, 1.5)
                .background(Color.orange.opacity(0.18), in: Capsule())
                .foregroundStyle(.orange)
                .accessibilityLabel("Auto-ducking active")
        }
    }
}
