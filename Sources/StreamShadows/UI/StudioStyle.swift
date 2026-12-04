import SwiftUI

/// Shared colors for the studio chrome. The video monitor stays dark so light
/// and dark appearances show the same frame against the same surround.
enum StudioStyle {
    static let accent = adaptive(light: 0x00675F, dark: 0x48C9B5)
    static let accentInk = adaptive(light: 0x00594F, dark: 0x78E0CB)
    static let startButton = adaptive(light: 0x00675F, dark: 0x08796E)
    static let warningInk = adaptive(light: 0x865006, dark: 0xF4BF67)
    static let dangerInk = adaptive(light: 0xA32B3B, dark: 0xFF8E9B)
    static let stopButton = adaptive(light: 0xAF3244, dark: 0xB23748)
    static let canvas = adaptive(light: 0xE8EEF0, dark: 0x101921)
    static let surface = adaptive(light: 0xFCFDFD, dark: 0x1D2933)
    static let surfaceSubtle = adaptive(light: 0xEFF4F5, dark: 0x16212B)
    static let border = adaptive(light: 0xC7D3D7, dark: 0x364653)
    static let monitor = Color(red: 0.042, green: 0.054, blue: 0.061)

    private static func adaptive(light: UInt32, dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let rgb = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(
                srgbRed: CGFloat((rgb >> 16) & 0xff) / 255,
                green: CGFloat((rgb >> 8) & 0xff) / 255,
                blue: CGFloat(rgb & 0xff) / 255,
                alpha: 1
            )
        })
    }
}
