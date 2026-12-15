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
    // Keep the picture surround neutral. Use the user's macOS accent for
    // native controls and selection washes, with separate text-safe inks.
    static let accent = Color.accentColor
    static let accentInk = adaptive(light: 0x165CAB, dark: 0x91C4FF)
    static let startButton = adaptive(light: 0x125FC6, dark: 0x1665CE)
    static let stopButton = adaptive(light: 0xB42334, dark: 0xC53040)
    static let healthyInk = adaptive(light: 0x196844, dark: 0x76DAA5)
    static let warningInk = adaptive(light: 0x8A4908, dark: 0xF7BD73)
    static let dangerInk = adaptive(light: 0xAD2432, dark: 0xFF8C90)
    static let canvas = adaptive(light: 0xF6F6F7, dark: 0x19191B)
    static let surface = adaptive(light: 0xFFFFFF, dark: 0x28282B)
    static let surfaceSubtle = adaptive(light: 0xEFEFF1, dark: 0x212123)
    static let secondaryInk = adaptive(light: 0x55565D, dark: 0xBDBDC4)
    static let border = adaptive(light: 0xDADADD, dark: 0x404044, lightContrast: 0x747479, darkContrast: 0x909097)
    static let monitor = Color(white: 0.045)

    private static func adaptive(light: UInt32, dark: UInt32, lightContrast: UInt32? = nil, darkContrast: UInt32? = nil) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let rgb: UInt32
            switch appearance.bestMatch(from: [.accessibilityHighContrastDarkAqua, .accessibilityHighContrastAqua, .darkAqua, .aqua]) {
            case .accessibilityHighContrastDarkAqua: rgb = darkContrast ?? dark
            case .accessibilityHighContrastAqua: rgb = lightContrast ?? light
            case .darkAqua: rgb = dark
            default: rgb = light
            }
            return NSColor(
                srgbRed: CGFloat((rgb >> 16) & 0xff) / 255,
                green: CGFloat((rgb >> 8) & 0xff) / 255,
                blue: CGFloat(rgb & 0xff) / 255,
                alpha: 1
            )
        })
    }
}
