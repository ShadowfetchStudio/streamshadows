import SwiftUI

struct AudioMixerPanel: View {
    @ObservedObject var viewModel: StreamViewModel
    @State private var showMicProcessingPopover = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) {
                        viewModel.toggleMixer()
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: viewModel.mixerCollapsed ? "chevron.right" : "chevron.down")
                            .font(.caption.weight(.bold)).frame(width: 14)
                        Text("Audio Mixer").font(.headline)
                    }
                    .frame(height: 25).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(viewModel.mixerCollapsed ? "Expand audio mixer" : "Collapse audio mixer")
                .help("Toggle mixer controls (⌃⌘M)")
                if viewModel.mixerCollapsed {
                    compactMixer
                } else {
                    Spacer(minLength: 4)
                    audioTools
                }
            }
            if !viewModel.mixerCollapsed {
                channelStrips
            }
        }
        .padding(.horizontal, 13).padding(.vertical, viewModel.mixerCollapsed ? 7 : 10)
        .background(StudioStyle.surface, in: RoundedRectangle(cornerRadius: 15))
        .overlay {
            RoundedRectangle(cornerRadius: 15)
                .strokeBorder(StudioStyle.border, lineWidth: 1)
                .allowsHitTesting(false)
        }
    }

    @ViewBuilder
    private var compactMixer: some View {
        Divider().frame(height: 18)
        compactMute("Desktop", symbol: "speaker.wave.2.fill", muted: $viewModel.systemAudioMuted)
            .disabled(!viewModel.sourceMode.usesScreen || !viewModel.hasScreenPermission || !viewModel.systemAudioEnabled)
        compactMute("Mic", symbol: "mic.fill", muted: $viewModel.micAudioMuted)
            .disabled(micUnavailableMessage != nil || !viewModel.micAudioEnabled)
        Divider().frame(height: 18)
        compactMute("Master", symbol: "waveform", muted: $viewModel.masterMuted)
        LevelMeterView(meters: viewModel.meterDisplay, name: "Master Output", peak: \.masterPeak,
                       isMuted: viewModel.masterMuted)
        if viewModel.mixMonitoringEnabled || viewModel.micMonitoringEnabled {
            Button {
                viewModel.mixMonitoringEnabled = false
                viewModel.micMonitoringEnabled = false
            } label: { Image(systemName: "headphones") }
            .controlSize(.small)
            .accessibilityLabel("Stop headphone monitoring").help("Stop headphone monitoring")
        }
    }

    private func compactMute(_ name: String, symbol: String, muted: Binding<Bool>) -> some View {
        let action = (muted.wrappedValue ? "Unmute " : "Mute ") + name
        return Button { muted.wrappedValue.toggle() } label: {
            Label(name, systemImage: muted.wrappedValue ? "speaker.slash.fill" : symbol)
                .font(.callout.weight(.medium)).lineLimit(1).fixedSize()
                .foregroundStyle(muted.wrappedValue ? StudioStyle.dangerInk : .primary)
                .frame(height: 25).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(action).accessibilityLabel(action)
    }

    @ViewBuilder
    private var audioTools: some View {
        Menu {
            Button(!viewModel.mixMonitoringEnabled && !viewModel.micMonitoringEnabled ? "✓ Off" : "Off") {
                viewModel.mixMonitoringEnabled = false
                viewModel.micMonitoringEnabled = false
            }
            Button(viewModel.micMonitoringEnabled ? "✓ Processed microphone" : "Processed microphone") {
                viewModel.mixMonitoringEnabled = false
                viewModel.micMonitoringEnabled = true
            }.disabled(!viewModel.hasMicPermission || viewModel.microphones.isEmpty)
            Button(viewModel.mixMonitoringEnabled ? "✓ Outgoing mix" : "Outgoing mix") {
                viewModel.micMonitoringEnabled = false
                viewModel.mixMonitoringEnabled = true
            }
            Divider()
            Text("Use headphones to prevent feedback.")
        } label: {
            Label(viewModel.mixMonitoringEnabled ? "Mix on" : viewModel.micMonitoringEnabled ? "Mic on" : "Monitor",
                  systemImage: "headphones").font(.callout.weight(.medium))
        }
        .fixedSize().controlSize(.small)
        .help("Monitor the processed microphone or the outgoing mix in headphones")

        Button {
            showMicProcessingPopover.toggle()
        } label: {
            Label(micProcessingActive ? "Mic FX on" : "Mic FX", systemImage: "waveform.badge.mic")
                .font(.callout.weight(.medium))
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
            .frame(maxWidth: 186)
            .labelsHidden()
            .help("Select microphone input")
        }
    }

    private var channelStrips: some View {
        HStack(alignment: .top, spacing: 12) {
            mixerStrip(
                title: "Desktop Sound",
                compactTitle: "Desktop",
                icon: "speaker.wave.2.fill",
                isEnabled: $viewModel.systemAudioEnabled,
                isMuted: $viewModel.systemAudioMuted,
                volume: $viewModel.systemAudioVolume,
                maxVolume: 1.5,
                peak: \.systemPeak,
                unavailableMessage: !viewModel.sourceMode.usesScreen ? "Screen capture only" :
                    (viewModel.hasScreenPermission ? nil : "Needs screen access"),
                showsDuckingBadge: true
            )
            Divider().frame(height: 72)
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
            Divider().frame(height: 72)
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
                    .font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                if micProcessingActive {
                    Button("Reset", action: viewModel.resetMicProcessing)
                        .buttonStyle(.borderless).font(.caption)
                        .accessibilityLabel("Reset microphone processing")
                }
            }
            fxSlider(title: "Noise gate", valueLabel: gateLabel, accessibilityLabel: "Noise gate", accessibilityValue: gateLabel,
                     help: "Suppress microphone input below this level.", range: 0...0.15, step: nil,
                     binding: Binding(get: { Double(viewModel.micNoiseGateThreshold) }, set: { viewModel.micNoiseGateThreshold = Float($0) }))
            Divider()
            fxSlider(title: "Mic sync delay", valueLabel: "\(viewModel.micDelayMs) ms", accessibilityLabel: "Microphone sync delay",
                     accessibilityValue: "\(viewModel.micDelayMs) milliseconds", help: "Delay microphone audio to line up with the camera.",
                     range: 0...300, step: 10,
                     binding: Binding(get: { Double(viewModel.micDelayMs) }, set: { viewModel.micDelayMs = Int($0.rounded()) }))
            Divider()
            fxSlider(title: "Auto audio ducking", valueLabel: duckingLabel, accessibilityLabel: "Auto audio ducking", accessibilityValue: duckingLabel,
                     help: "Smoothly lower Desktop Sound while you speak.", range: 0...0.70, step: 0.05,
                     binding: Binding(get: { Double(viewModel.audioDuckingAmount) }, set: { viewModel.audioDuckingAmount = Float($0) }))
        }
        .padding(16)
        .frame(width: 275)
    }

    private func fxSlider(
        title: String, valueLabel: String, accessibilityLabel: String, accessibilityValue: String,
        help: String, range: ClosedRange<Double>, step: Double?, binding: Binding<Double>
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).font(.subheadline.weight(.medium))
                Spacer()
                Text(valueLabel).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            Group {
                if let step { Slider(value: binding, in: range, step: step) }
                else { Slider(value: binding, in: range) }
            }
            .accessibilityLabel(accessibilityLabel)
            .accessibilityValue(accessibilityValue)
            Text(help).font(.caption).foregroundStyle(.secondary)
        }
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
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(isActive && !isMuted.wrappedValue ? StudioStyle.accentInk : StudioStyle.secondaryInk)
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
                    DuckingBadgeView(meters: viewModel.meterDisplay).layoutPriority(-1)
                }
                Spacer(minLength: 0)
                if let isEnabled {
                    Toggle("Enable \(title)", isOn: isEnabled)
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .tint(StudioStyle.accent)
                        .labelsHidden()
                        .disabled(unavailableMessage != nil)
                }
            }
            .frame(minHeight: 17)

            Group {
                if let unavailableMessage {
                    Text(unavailableMessage)
                        .font(.caption)
                        .foregroundStyle(StudioStyle.secondaryInk)
                } else if !isActive {
                    Text("Off").font(.caption.weight(.medium)).foregroundStyle(StudioStyle.secondaryInk)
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
                        .font(.callout.weight(.medium))
                        .foregroundStyle(isMuted.wrappedValue ? StudioStyle.dangerInk : StudioStyle.secondaryInk)
                        .frame(width: 26, height: 24)
                        .background(isMuted.wrappedValue ? StudioStyle.dangerInk.opacity(0.14) : Color.clear, in: RoundedRectangle(cornerRadius: 5))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!isActive)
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

                Button {
                    volume.wrappedValue = 1
                } label: {
                    Text(gainLabel).font(.callout.monospacedDigit())
                        .frame(minWidth: 37, minHeight: 24, alignment: .trailing)
                }
                .buttonStyle(.plain)
                .foregroundStyle(StudioStyle.secondaryInk)
                .disabled(!isActive)
                .accessibilityLabel("Reset \(title) gain to 100 percent")
                .help("Reset gain to 100%")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct DuckingBadgeView: View {
    @ObservedObject var meters: DisplayValue<AudioLevels>

    var body: some View {
        if meters.value.isDucking {
            ViewThatFits(in: .horizontal) {
                Text("DUCK")
                    .font(.system(size: 9, weight: .bold))
                    .tracking(0.4)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1.5)
                    .background(Color.orange.opacity(0.18), in: Capsule())
                    .fixedSize()
                Image(systemName: "arrow.down.circle.fill")
                    .font(.caption.weight(.semibold)).fixedSize()
            }
            .foregroundStyle(StudioStyle.warningInk)
            .help("Desktop sound is lowered while you speak")
            .accessibilityLabel("Auto-ducking active")
        }
    }
}
