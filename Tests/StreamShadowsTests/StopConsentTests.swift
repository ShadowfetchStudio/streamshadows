import XCTest
import Security
@testable import StreamShadows

final class StopConsentTests: XCTestCase {
    private struct Empty: StreamKeyStorage {
        func loadStreamKey(for platform: StreamingPlatform) -> String { "" }
        func saveStreamKey(_ key: String, for platform: StreamingPlatform) -> OSStatus { errSecSuccess }
    }

    @MainActor
    func testStopConfirmationExpiresWhenSessionChanges() throws {
        let name = "StopConsent-\(UUID())"
        let defaults = TestStorage.makeDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let vm = StreamViewModel(defaults: defaults, keychain: Empty(), serverKeychain: Empty(), browserKeychain: TestWidgetStore())
        let start = Date(timeIntervalSince1970: 60)
        vm.streamState = .live(startedAt: start)
        XCTAssertEqual(vm.destinationStatus(.youtube), "Sending")
        XCTAssertTrue(vm.requestStreamToggle(now: start.addingTimeInterval(11)))
        vm.streamState = .reconnecting(attempt: 1, givesUpAt: nil)
        XCTAssertFalse(vm.confirmingStreamStop)
        XCTAssertEqual(vm.destinationStatus(.youtube), "Reconnecting")
        vm.streamState = .live(startedAt: start.addingTimeInterval(40))
        XCTAssertFalse(vm.confirmingStreamStop)
        vm.confirmStreamStop(startedAt: start)
        XCTAssertTrue(vm.streamState.isLive)
        vm.streamState = .stopping
        XCTAssertTrue(vm.streamMenuDisabled)
        XCTAssertEqual(vm.studioSubtitle, "Stopping…")
        vm.streamState = .idle
    }
}
