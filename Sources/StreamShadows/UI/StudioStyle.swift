import SwiftUI

enum StudioAppearance: String, CaseIterable, Identifiable {
    case system
    case light
    case dark

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: "System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

/// Shared colors for the studio chrome. Neutral pro grays avoid color casts
/// around the video monitor so light and dark appearances stay color-accurate.
enum StudioStyle {
    static let accent = adaptive(light: 0x007AFF, dark: 0x0A84FF)
    static let accentInk = adaptive(light: 0x0066D6, dark: 0x409CFF)
    static let startButton = adaptive(light: 0x007AFF, dark: 0x0A84FF)
    static let stopButton = adaptive(light: 0xD70015, dark: 0xFF3B30)
    static let healthyInk = adaptive(light: 0x248A3D, dark: 0x30D158)
    static let warningInk = adaptive(light: 0xB25000, dark: 0xFF9F0A)
    static let dangerInk = adaptive(light: 0xD70015, dark: 0xFF453A)
    static let canvas = adaptive(light: 0xF5F5F7, dark: 0x161618)
    static let surface = adaptive(light: 0xFFFFFF, dark: 0x222225)
    static let surfaceSubtle = adaptive(light: 0xECECF0, dark: 0x1C1C1F)
    static let border = adaptive(light: 0xD8D8DE, dark: 0x36363A)
    static let monitor = Color(red: 0.039, green: 0.039, blue: 0.047)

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
