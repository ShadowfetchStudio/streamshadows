import SwiftUI
import Security
import XCTest
@testable import StreamShadows

final class InspectorPresentationTests: XCTestCase {
    private struct EmptyKeys: StreamKeyStorage {
        func loadStreamKey(for platform: StreamingPlatform) -> String { "" }
        func saveStreamKey(_ key: String, for platform: StreamingPlatform) -> OSStatus { errSecSuccess }
    }

    @MainActor
    func testOnlyKeyStudioCanShowCredentialsWhileIdle() {
        XCTAssertTrue(DestinationsPanel.canRevealCredentials(activity: .key, encoding: false))
        // A different window (including Settings) can be key in the same active app.
        XCTAssertFalse(DestinationsPanel.canRevealCredentials(activity: .active, encoding: false))
        XCTAssertFalse(DestinationsPanel.canRevealCredentials(activity: .inactive, encoding: false))
        XCTAssertFalse(DestinationsPanel.canRevealCredentials(activity: .key, encoding: true))
    }

    @MainActor
    func testDestinationStatusMatchesPublisherLimitsAndDescribesMissingInputs() {
        var dest = StreamDestinationConfig(platform: .custom, isEnabled: true, ingestURL: "")
        XCTAssertEqual(DestinationsPanel.setupProblem(for: dest), .missingServer)
        dest.ingestURL = "https://example.invalid"
        XCTAssertEqual(DestinationsPanel.setupProblem(for: dest), .invalidServer)
        dest.ingestURL = "rtmps://example.invalid/live"
        XCTAssertEqual(DestinationsPanel.setupProblem(for: dest), .missingKey)
        dest.streamKey = "fixture key"
        XCTAssertEqual(DestinationsPanel.setupProblem(for: dest), .invalidKey)
        dest.streamKey = String(repeating: "k", count: 4096)
        XCTAssertEqual(DestinationsPanel.setupProblem(for: dest), .length)
        dest.streamKey = "fixture"
        XCTAssertNil(DestinationsPanel.setupProblem(for: dest))
        dest.ingestURL = "rtmps://example.invalid:0/live"
        XCTAssertEqual(DestinationsPanel.setupProblem(for: dest), .invalidServer)
        dest.isEnabled = false
        XCTAssertNil(DestinationsPanel.setupProblem(for: dest))
    }

    @MainActor
    func testRemovedDestinationRejectsDelayedEditorCallback() throws {
        let suite = "StreamShadowsInspector-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = StreamViewModel(defaults: defaults, keychain: EmptyKeys(), serverKeychain: EmptyKeys())
        let panel = DestinationsPanel(viewModel: model, revealedKeys: .constant([]))
        model.addDestination(.custom)
        let destination = try XCTUnwrap(model.visibleDestinations.first { $0.platform == .custom })
        let key = panel.destinationBinding(destination, \.streamKey)
        let server = panel.destinationBinding(destination, \.ingestURL)
        model.removeDestination(.custom)
        XCTAssertFalse(model.visiblePlatforms.contains(.custom))
        key.wrappedValue = "stale"
        server.wrappedValue = "rtmps://example.invalid/stale"
        XCTAssertEqual(model.destinations.first { $0.platform == .custom }, StreamDestinationConfig(platform: .custom))
    }

    func testLogFollowTracksRotationAtCapacityAndCanPause() {
        let lines = (0..<250).map { "Line \($0)" }
        let before = InspectorLogTail(lines: lines, following: true)
        let after = InspectorLogTail(lines: Array(lines.dropFirst()) + ["Line 250"], following: true)
        XCTAssertNotEqual(before, after)
        XCTAssertEqual(after.target, 249)
        XCTAssertNil(InspectorLogTail(lines: after.lines, following: false).target)
        XCTAssertNil(InspectorLogTail(lines: [], following: true).target)
    }
}
