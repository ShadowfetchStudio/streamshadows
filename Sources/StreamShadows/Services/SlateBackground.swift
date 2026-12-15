import CoreGraphics

/// Render once on first use. Both compositors use the same artwork, scaled to the
/// output aspect ratio. Legacy slates retain the original flat background.
enum SlateBackground: String, CaseIterable, Identifiable, Codable, Sendable {
    case midnight, aurora, dusk, ember
    var id: Self { self }
    var title: String { rawValue.capitalized }

    var image: CGImage? {
        switch self {
        case .midnight: nil
        case .aurora: Self.auroraImage
        case .dusk: Self.duskImage
        case .ember: Self.emberImage
        }
    }

    private static let auroraImage = draw([0x103C63, 0x082338, 0x117D76], glow: 0x42DBC9)
    private static let duskImage = draw([0x584390, 0x1B183E, 0x8D376C], glow: 0xEE91C8)
    private static let emberImage = draw([0x6E2747, 0x30142C, 0xCB582A], glow: 0xFFB44D)

    private static func draw(_ colors: [Int], glow: Int) -> CGImage? {
        let space = CGColorSpaceCreateDeviceRGB()
        func color(_ number: Int, alpha: CGFloat = 1) -> CGColor {
            CGColor(red: CGFloat(number >> 16 & 255) / 255, green: CGFloat(number >> 8 & 255) / 255,
                    blue: CGFloat(number & 255) / 255, alpha: alpha)
        }
        guard let context = CGContext(data: nil, width: 1024, height: 1024, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              let base = CGGradient(colorsSpace: space, colors: colors.map { color($0) } as CFArray, locations: nil),
              let halo = CGGradient(colorsSpace: space, colors: [color(glow, alpha: 0.74), color(glow, alpha: 0)] as CFArray,
                                    locations: nil) else { return nil }
        context.scaleBy(x: 1024, y: 1024)
        context.drawLinearGradient(base, start: CGPoint(x: 0, y: 1), end: CGPoint(x: 1, y: 0), options: [])
        let point = CGPoint(x: 0.84, y: -0.18)
        context.drawRadialGradient(halo, startCenter: point, startRadius: 0, endCenter: point, endRadius: 0.82, options: [])
        for i in 0..<3 {
            let h = CGFloat(i) * 0.078
            context.beginPath()
            context.move(to: .zero)
            context.addLine(to: CGPoint(x: 0, y: 0.32 + h))
            context.addCurve(to: CGPoint(x: 1, y: 0.07 + h),
                             control1: CGPoint(x: 0.31, y: 0.04 - h),
                             control2: CGPoint(x: 0.7, y: 0.54 - h))
            context.addLine(to: CGPoint(x: 1, y: 0))
            context.closePath()
            context.setFillColor(color(glow, alpha: 0.11))
            context.fillPath()
        }
        return context.makeImage()
    }
}
