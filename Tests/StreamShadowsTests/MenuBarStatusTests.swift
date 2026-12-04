import XCTest
@testable import StreamShadows

final class MenuBarStatusTests: XCTestCase {
    func testLiveStreamAlsoShowsPausedRecording() {
        let status = MenuBarStatus(stream: .live(startedAt: Date()), recording: .paused(accumulated: 4, fileURL: URL(fileURLWithPath: "/test.mkv")))
        XCTAssertEqual(status.title, "SENDING · PAUSED")
        XCTAssertEqual(status.description, "Sending stream, Recording paused")
    }

    func testRecoveryAndFinalizationStayVisibleWithMainWindowClosed() {
        let status = MenuBarStatus(stream: .reconnecting(attempt: 1, maxAttempts: 5), recording: .stopping)
        XCTAssertEqual(status.title, "RETRY · SAVING")
        XCTAssertFalse(status.description.isEmpty)
        XCTAssertTrue(MenuBarStatus(stream: .idle, recording: .idle).title.isEmpty)
    }
}
