import SwiftUI

/// The engine already decays held peaks. All channels share a linear dBFS
/// scale so a given reading occupies the same position on each track.
struct MeterReading: Equatable {
    let decibels: Double
    static let floor = -48.0
    static let warning = -12.0
    static let danger = -3.0

    init(amplitude: Float) {
        decibels = amplitude.isFinite && amplitude > 0 ? 20 * log10(Double(min(amplitude, 1))) : -.infinity
    }

    static func position(_ db: Double) -> CGFloat {
        guard db.isFinite else { return 0 }
        return CGFloat(min(1, max(0, (db - floor) / -floor)))
    }

    var label: String {
        if !decibels.isFinite { return "−∞ dB" }
        if decibels < Self.floor { return "<−48 dB" }
        // Don't announce an overload or full scale when we still have headroom.
        if decibels < 0 && decibels > -1 {
            return decibels > -0.1 ? ">−0.1 dB" : String(format: "%.1f dB", decibels)
        }
        return "\(Int(decibels.rounded())) dB"
    }

    var ink: Color {
        if decibels >= Self.danger { return StudioStyle.dangerInk }
        if decibels >= Self.warning { return StudioStyle.warningInk }
        return StudioStyle.secondaryInk
    }

    var spokenValue: String {
        guard decibels.isFinite else { return "Silent" }
        if decibels < Self.floor { return "Below minus 48 dBFS" }
        if decibels == 0 { return "0 dBFS, full scale" }
        if decibels > -0.1 { return "Above minus 0.1 dBFS" }
        return "\(label)FS"
    }
}

struct LevelMeterView: View {
    @ObservedObject var meters: DisplayValue<AudioLevels>
    let name: String
    let peak: KeyPath<AudioLevels, Float>
    let isMuted: Bool
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiate

    var body: some View {
        let reading = MeterReading(amplitude: isMuted ? 0 : meters.value[keyPath: peak])
        let highContrast = contrast == .increased || differentiate
        HStack(spacing: 6) {
            Canvas { context, size in
                let bounds = CGRect(origin: .zero, size: size)
                let track = Path(roundedRect: bounds, cornerRadius: size.height / 2)
                context.clip(to: track)

                // Leave two fixed notches at the warning and danger boundaries.
                // Their positions, plus the number, also work without hue cues.
                let end = size.width * MeterReading.position(reading.decibels)
                let warning = size.width * MeterReading.position(MeterReading.warning)
                let danger = size.width * MeterReading.position(MeterReading.danger)
                let gap: CGFloat = highContrast ? 2 : 1
                func fill(_ start: CGFloat, to limit: CGFloat, color: Color) {
                    guard limit > start else { return }
                    let rail = CGRect(x: start, y: 0, width: limit - start, height: size.height)
                    context.fill(Path(rail), with: .color(.primary.opacity(highContrast ? 0.22 : 0.11)))
                    let right = min(limit, end)
                    guard right > start else { return }
                    let rect = CGRect(x: start, y: 0, width: right - start, height: size.height)
                    context.fill(Path(rect), with: .color(highContrast ? .primary : color))
                }
                fill(0, to: warning - gap, color: StudioStyle.healthyInk)
                fill(warning, to: danger - gap, color: StudioStyle.warningInk)
                fill(danger, to: size.width, color: StudioStyle.dangerInk)
            }
            .frame(height: highContrast ? 8 : 6)
            .accessibilityHidden(true)

            Text(isMuted ? "Muted" : reading.label)
                .font(.callout.weight(.medium).monospacedDigit())
                .foregroundStyle(highContrast ? Color.primary : isMuted ? StudioStyle.dangerInk : reading.ink)
                .lineLimit(1).frame(width: 56, alignment: .trailing)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(name) peak level")
        .accessibilityValue(isMuted ? "Muted" : reading.spokenValue)
        .help("Peak level in dBFS. Marks at −12 and −3 dB. Full scale is 0 dB.")
    }
}
