import AppKit
import ImageIO
import Security
import SwiftUI
import UniformTypeIdentifiers
import XCTest
@testable import StreamShadows

/// Accessibility checks on key controls and the Settings window. Set
/// STREAMSHADOWS_REVIEW_IMAGES=<folder> to also write light and dark PNGs for review.
final class AccessibilityAndSettingsTests: XCTestCase {
    private struct Keys: StreamKeyStorage {
        func loadStreamKey(for platform: StreamingPlatform) -> String { "" }
        func saveStreamKey(_ key: String, for platform: StreamingPlatform) -> OSStatus { errSecSuccess }
    }

    @MainActor
    private func model() throws -> StreamViewModel {
        let suite = "StreamShadowsA11y-\(UUID())"
        let defaults = TestStorage.makeDefaults()
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: suite) }
        return StreamViewModel(defaults: defaults, keychain: Keys(), serverKeychain: TestKeys(), browserKeychain: TestWidgetStore())
    }

    @MainActor
    private func host<V: View>(_ view: V, size: CGSize, dark: Bool = false) -> (NSWindow, NSHostingView<AnyView>) {
        _ = NSApplication.shared
        let hosting = NSHostingView(rootView: AnyView(view.frame(width: size.width, height: size.height)
            .environment(\.colorScheme, dark ? .dark : .light)))
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = hosting
        hosting.frame = CGRect(origin: .zero, size: size)
        hosting.layoutSubtreeIfNeeded()
        return (window, hosting)
    }

    /// Labels of every accessibility element under `root`, breadth first.
    @MainActor
    private func labels(in root: NSView) -> [String] {
        var found: [String] = []
        var queue: [Any] = [root]
        var visited = 0
        var seen = Set<ObjectIdentifier>()
        while !queue.isEmpty, visited < 20000 {
            let element = queue.removeFirst()
            visited += 1
            if !seen.insert(ObjectIdentifier(element as AnyObject)).inserted { continue }
            if let object = element as? NSObject {
                func get(_ name: String) -> Any? {
                    let selector = NSSelectorFromString(name)
                    guard object.responds(to: selector) else { return nil }
                    return object.perform(selector)?.takeUnretainedValue()
                }
                for key in ["accessibilityLabel", "accessibilityTitle", "accessibilityValue"] {
                    if let text = get(key) as? String, !text.isEmpty { found.append(text) }
                }
                for key in ["accessibilityChildren", "accessibilityChildrenInNavigationOrder"] {
                    queue.append(contentsOf: get(key) as? [Any] ?? [])
                }
                if let view = object as? NSView { queue.append(contentsOf: view.subviews) }
            }
        }
        return found
    }

    @MainActor
    func testKeyStudioControlsHaveAccessibilityLabels() async throws {
        let vm = try model()
        vm.hasScreenPermission = true
        let (window, hosting) = host(ContentView(viewModel: vm), size: CGSize(width: 1220, height: 780))
        defer { window.contentView = nil; window.close() }
        try await Task.sleep(for: .milliseconds(200))
        // SwiftUI exposes only AppKit-backed controls without a running assistive
        // client; check those, and check the transport text below.
        let all = labels(in: hosting)
        for expected in ["Sources", "Destinations", "Output", "Full Screen", "Single Window"] {
            XCTAssertTrue(all.contains(expected), "Missing accessibility label \(expected). Found: \(all.prefix(40))")
        }
    }

    @MainActor
    func testTransportStatesAreAlwaysSpelledOut() throws {
        let vm = try model()
        let states: [StreamState] = [.idle, .starting, .live(startedAt: Date()), .reconnecting(attempt: 2, givesUpAt: nil),
                                     .stopping, .error("x")]
        for state in states {
            vm.streamState = state
            XCTAssertFalse(vm.streamStatus.text.isEmpty, "\(state) needs a word, not only a color")
            XCTAssertFalse(vm.streamButtonTitle.isEmpty)
        }
        vm.streamState = .live(startedAt: Date())
        XCTAssertEqual(vm.streamStatus, StreamStatus(text: "LIVE", tone: .live))
        XCTAssertEqual(vm.streamButtonTitle, "Stop Stream")
        vm.streamState = .reconnecting(attempt: 2, givesUpAt: nil)
        XCTAssertEqual(vm.streamStatus.text, "RECONNECTING")
        vm.streamState = .reconnecting(attempt: 2, givesUpAt: Date(timeIntervalSince1970: 1000 + 252))
        vm.reconnectClock = Date(timeIntervalSince1970: 1000)
        XCTAssertEqual(vm.streamStatus.text, "RECONNECTING · 4:12")
        XCTAssertEqual(vm.streamButtonTitle, "Cancel Retry")
        vm.streamState = .idle
    }

    @MainActor
    func testMeterReadingIsAnnouncedInDecibels() throws {
        XCTAssertEqual(MeterReading(amplitude: 0.5).label, "-6 dB")
        XCTAssertEqual(MeterReading(amplitude: 0).label, "−∞ dB")
        XCTAssertEqual(MeterReading(amplitude: 0.001).label, "<−48 dB")
    }

    @MainActor
    func testSettingsToolsOpenTheSettingsWindow() throws {
        let vm = try model()
        var opened = 0
        vm.openSettingsHandler = { opened += 1 }
        vm.studioTool = .shortcuts
        XCTAssertNil(vm.studioTool, "Settings-type tools must not open the studio sheet")
        XCTAssertEqual(vm.settingsTab, .shortcuts)
        vm.studioTool = .updates
        XCTAssertEqual(vm.settingsTab, .updates)
        vm.runQuickAction(.output(.appearance))
        XCTAssertEqual(vm.settingsTab, .general)
        XCTAssertEqual(opened, 3)
        vm.studioTool = .library
        XCTAssertEqual(vm.studioTool, .library, "Production tools stay in the studio sheet")
    }

    @MainActor
    func testSettingsPanesRenderInLightAndDark() async throws {
        let vm = try model()
        let output = ProcessInfo.processInfo.environment["STREAMSHADOWS_REVIEW_IMAGES"].map { URL(fileURLWithPath: $0) }
        if let output { try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true) }
        for tab in SettingsTab.allCases {
            for dark in [false, true] {
                vm.settingsTab = tab
                let size = CGSize(width: 560, height: tab == .shortcuts ? 760 : 520)
                let (window, hosting) = host(SettingsPane(model: vm, tab: tab), size: size, dark: dark)
                defer { window.contentView = nil; window.close() }
                try await Task.sleep(for: .milliseconds(150))
                hosting.displayIfNeeded()
                let bitmap = try XCTUnwrap(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
                hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
                let image = try XCTUnwrap(bitmap.cgImage)
                XCTAssertGreaterThan(image.width, 0)
                if let output {
                    let url = output.appendingPathComponent("settings-\(tab.rawValue)-\(dark ? "dark" : "light").png")
                    let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
                    CGImageDestinationAddImage(destination, image, nil)
                    XCTAssertTrue(CGImageDestinationFinalize(destination))
                }
            }
        }
    }
}
