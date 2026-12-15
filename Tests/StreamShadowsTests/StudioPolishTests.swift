import AppKit
import SwiftUI
import XCTest
@testable import StreamShadows

final class StudioPolishTests: XCTestCase {
    @MainActor
    func testStudioTextAndTransportContrast() throws {
        func luminance(_ color: Color) -> Double {
            guard let rgb = NSColor(color).usingColorSpace(.sRGB) else { XCTFail("Expected sRGB"); return .nan }
            func linear(_ c: CGFloat) -> Double {
                c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(rgb.redComponent) + 0.7152 * linear(rgb.greenComponent) + 0.0722 * linear(rgb.blueComponent)
        }
        func contrast(_ ink: Color, _ surface: Color) -> Double {
            let a = luminance(ink), b = luminance(surface)
            return (max(a, b) + 0.05) / (min(a, b) + 0.05)
        }
        for name: NSAppearance.Name in [.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua] {
            let appearance = try XCTUnwrap(NSAppearance(named: name))
            appearance.performAsCurrentDrawingAppearance {
                for surface in [StudioStyle.canvas, StudioStyle.surface, StudioStyle.surfaceSubtle] {
                    for ink in [StudioStyle.secondaryInk, StudioStyle.accentInk, StudioStyle.warningInk,
                                StudioStyle.dangerInk, StudioStyle.healthyInk] {
                        XCTAssertGreaterThanOrEqual(contrast(ink, surface), 4.5, "\(name) \(ink)")
                    }
                }
                for fill in [StudioStyle.startButton, StudioStyle.stopButton] {
                    XCTAssertGreaterThanOrEqual(contrast(.white, fill), 4.5)
                }
            }
        }
    }
}
