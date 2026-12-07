import SwiftUI

/// Shared colors for the studio chrome. The video monitor stays dark so light
/// and dark appearances show the same frame against the same surround.
enum StudioStyle {
    static let accent = adaptive(light: 0x00675F, dark: 0x48C9B5)
    static let accentInk = adaptive(light: 0x00594F, dark: 0x78E0CB)
    static let startButton = adaptive(light: 0x00675F, dark: 0x08796E)
    static let stopButton = adaptive(light: 0xAF3244, dark: 0xB23748)
    static let warningInk = adaptive(light: 0x8C4C00, dark: 0xFFC27C)
    static let dangerInk = adaptive(light: 0xA6213E, dark: 0xFF9CA8)
    static let canvas = adaptive(light: 0xE9EFF3, dark: 0x101820)
    static let surface = adaptive(light: 0xFCFDFE, dark: 0x202C36)
    static let surfaceSubtle = adaptive(light: 0xF1F5F7, dark: 0x17222B)
    static let border = adaptive(light: 0xCAD4DA, dark: 0x394956)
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
