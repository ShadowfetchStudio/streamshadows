import SwiftUI

/// The mixer already decays held peaks. Keep the conversion and readouts here so
/// metering does not invalidate the entire window or the application's menus.
struct MeterReading: Equatable {
    let decibels: Double
    static let floor = -48.0

    init(amplitude: Float) {
        decibels = amplitude.isFinite && amplitude > 0 ? 20 * log10(Double(min(amplitude, 1))) : -.infinity
    }

    var label: String {
        if !decibels.isFinite { return "−∞ dB" }
        if decibels < Self.floor { return "<−48 dB" }
        return "\(Int(decibels.rounded())) dB"
    }

    var ink: Color {
        if decibels >= -3 { return StudioStyle.dangerInk }
        if decibels >= -12 { return StudioStyle.warningInk }
        return StudioStyle.secondaryInk
    }
}

struct LevelMeterView: View {
    @ObservedObject var meters: DisplayValue<AudioLevels>
    let name: String
    let peak: KeyPath<AudioLevels, Float>
    let isMuted: Bool

    var body: some View {
        let reading = MeterReading(amplitude: isMuted ? 0 : meters.value[keyPath: peak])
        HStack(spacing: 6) {
            Canvas { context, size in
                let count = 32
                let pitch = size.width / CGFloat(count)
                let segmentWidth = max(0, pitch - min(1.5, pitch * 0.25))
                let floor = MeterReading.floor
                for index in 0..<count {
                    let threshold = floor + Double(index) * -floor / Double(count)
                    let color: Color
                    if reading.decibels < threshold {
                        color = Color.primary.opacity(0.10)
                    } else if threshold >= -3 {
                        color = StudioStyle.dangerInk
                    } else if threshold >= -12 {
                        color = StudioStyle.warningInk
                    } else {
                        color = StudioStyle.healthyInk
                    }
                    let rect = CGRect(x: CGFloat(index) * pitch, y: 0, width: segmentWidth, height: size.height)
                    context.fill(Path(roundedRect: rect, cornerRadius: 1.3), with: .color(color))
                }
            }.frame(height: 9)
            Text(isMuted ? "Muted" : reading.label)
                .font(.system(size: 11, weight: .medium).monospacedDigit())
                .foregroundStyle(isMuted ? StudioStyle.dangerInk : reading.ink)
                .lineLimit(1).frame(width: 49, alignment: .trailing)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(name) peak level")
        .accessibilityValue(isMuted ? "Muted" : reading.decibels.isFinite ? "\(reading.label)FS" : "Silent")
        .help("Peak level relative to digital full scale (dBFS)")
    }
}
