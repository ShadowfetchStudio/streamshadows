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
    static let accentInk = adaptive(light: 0x005DBD, dark: 0x6AB3FF)
    static let startButton = adaptive(light: 0x0061CE, dark: 0x1268DA)
    static let stopButton = adaptive(light: 0xC11C26, dark: 0xD02532)
    static let healthyInk = adaptive(light: 0x17743B, dark: 0x4DD589)
    static let warningInk = adaptive(light: 0x994700, dark: 0xFFB450)
    static let dangerInk = adaptive(light: 0xC10C21, dark: 0xFF756B)
    static let canvas = adaptive(light: 0xF1F2F6, dark: 0x151517)
    static let surface = adaptive(light: 0xFFFFFF, dark: 0x232326)
    static let surfaceSubtle = adaptive(light: 0xE9EBF1, dark: 0x1D1D20)
    static let secondaryInk = adaptive(light: 0x515360, dark: 0xB5B6C0)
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
