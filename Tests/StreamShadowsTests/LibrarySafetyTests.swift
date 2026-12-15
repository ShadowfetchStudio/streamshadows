import Foundation
import Security
import XCTest
@testable import StreamShadows

final class LibrarySafetyTests: XCTestCase {
    private struct EmptyKeys: StreamKeyStorage, WidgetAddressStorage {
        func loadStreamKey(for platform: StreamingPlatform) -> String { "" }
        func saveStreamKey(_ key: String, for platform: StreamingPlatform) -> OSStatus { errSecSuccess }
        func load(account: String) -> String { "" }
        func save(_ key: String, account: String) -> OSStatus { errSecSuccess }
        func delete(account: String) -> OSStatus { errSecSuccess }
    }

    @MainActor
    private func studio() throws -> StreamViewModel {
        let suite = "LibrarySafety-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: suite) }
        return StreamViewModel(defaults: defaults, keychain: EmptyKeys(), serverKeychain: EmptyKeys(), browserKeychain: EmptyKeys())
    }

    private func take(partial: Bool = false) throws -> RecordingItem {
        let dir = TestStorage.root.appendingPathComponent("library-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let name = partial ? ".streamshadows-\(UUID()).mov" : "Take.mov"
        try Data([1, 2, 3]).write(to: dir.appendingPathComponent(name))
        return try XCTUnwrap(RecordingLibrary.scan(dir).first)
    }

    func testMenusOfferTrashOnceAndNeverPreviewAnInterruptedTake() throws {
        let menu = LibraryAction.actions(for: try take())
        XCTAssertEqual(menu.filter { $0 == .trash }.count, 1)
        XCTAssertEqual(menu.last, .trash)
        XCTAssertTrue(menu.contains(.preview))
        XCTAssertEqual(LibraryAction.actions(for: try take(partial: true)), [.reveal, .trash])
    }

    @MainActor
    func testTrashPreservesLastRecordingWithMatchingNameInAnotherFolder() async throws {
        let model = try studio()
        let last = try take(), other = try take()
        model.lastRecordingURL = last.url
        let move: RecordingLibrary.TrashMover = { file in
            let moved = file.deletingLastPathComponent().appendingPathComponent("Moved.mov")
            try FileManager.default.moveItem(at: file, to: moved)
            return moved
        }
        try await model.trashRecording(other, using: move)
        XCTAssertEqual(model.lastRecordingURL, last.url)
        XCTAssertEqual(try Data(contentsOf: last.url), Data([1, 2, 3]))
        try await model.trashRecording(last, using: move)
        XCTAssertNil(model.lastRecordingURL)
    }

    @MainActor
    func testRecoveryAndTrashAreMutuallyExclusiveForOnePartialFile() async throws {
        let model = try studio()
        let item = try take(partial: true)
        model.detectedFFmpegPath = nil
        XCTAssertTrue(model.recoveryRestriction(for: item)?.contains("FFmpeg") == true)
        model.take.trashingPartialIDs.insert(item.url.lastPathComponent)
        XCTAssertTrue(model.recoveryRestriction(for: item)?.contains("Trash") == true)
        model.take.trashingPartialIDs.removeAll()
        model.take.recoveringPartialID = item.url.lastPathComponent
        model.recovering = true
        XCTAssertNotNil(model.trashRestriction(for: item))
        XCTAssertNil(model.trashRestriction(for: try take(partial: true)))
        do {
            try await model.trashRecording(item) { _ in
                XCTFail("A recovering original must never reach the file mover")
                return nil
            }
            XCTFail("Expected the stale confirmation to be refused")
        } catch RecordingLibrary.RecoveryError.changed {}
        XCTAssertEqual(try Data(contentsOf: item.url), Data([1, 2, 3]))
    }
}
