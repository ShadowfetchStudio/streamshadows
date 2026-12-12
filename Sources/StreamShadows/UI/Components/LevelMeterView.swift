import SwiftUI

struct LevelMeterView: View {
    @ObservedObject var meters: DisplayValue<AudioLevels>
    let name: String
    let peak: KeyPath<AudioLevels, Float>
    let isMuted: Bool

    var body: some View {
        let amplitude = meters.value[keyPath: peak]
        let hasSignal = !isMuted && amplitude.isFinite && amplitude > 0
        let decibels = hasSignal ? 20 * log10(Double(min(amplitude, 1))) : -.infinity
        let floorDB = -48.0

        Canvas { context, size in
            let count = 24
            let pitch = size.width / CGFloat(count)
            let segmentWidth = max(0, pitch - 1.5)
            for index in 0..<count {
                let threshold = floorDB + Double(index) * -floorDB / Double(count)
                let color: Color
                if decibels < threshold {
                    color = StudioStyle.border.opacity(0.55)
                } else if threshold >= -3 {
                    color = StudioStyle.dangerInk
                } else if threshold >= -12 {
                    color = StudioStyle.warningInk
                } else {
                    color = StudioStyle.healthyInk
                }
                let rect = CGRect(x: CGFloat(index) * pitch, y: 0, width: segmentWidth, height: size.height)
                context.fill(Path(roundedRect: rect, cornerRadius: 2), with: .color(color))
            }
        }
        .frame(height: 8)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(name) peak level")
        .accessibilityValue(isMuted ? "Muted" : hasSignal ? "\(Int(decibels.rounded())) dBFS" : "Silent")
    }
}
