import Foundation
import XCTest
@testable import StreamShadows

final class RecordingDestinationTests: XCTestCase {
    private let manager = FileManager.default
    private var folder: URL!
    private var url: URL!
    private var staged: URL!
    private let newTake = Data("new recording".utf8)

    override func setUpWithError() throws {
        folder = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try manager.createDirectory(at: folder, withIntermediateDirectories: false)
        url = folder.appendingPathComponent("take.mkv")
        staged = folder.appendingPathComponent("stage.mkv")
        try newTake.write(to: staged)
    }

    override func tearDownWithError() throws {
        try manager.removeItem(at: folder)
    }

    func testRejectsExistingDirectoryAndSymbolicLink() throws {
        try manager.createDirectory(at: url, withIntermediateDirectories: false)
        let child = url.appendingPathComponent("other-document")
        let original = Data("another document".utf8)
        try original.write(to: child)
        XCTAssertThrowsError(try RecordingDestination(url))
        let symlink = folder.appendingPathComponent("link.mkv")
        try manager.createSymbolicLink(at: symlink, withDestinationURL: child)
        XCTAssertThrowsError(try RecordingDestination(symlink))
        XCTAssertEqual(try Data(contentsOf: child), original)
    }

    func testFileCreatedDuringRecordingPreservedWithStagedTake() throws {
        let destination = try RecordingDestination(url)
        let otherTake = Data("other take".utf8)
        try otherTake.write(to: url)
        XCTAssertThrowsError(try destination.publish(staged))
        XCTAssertEqual(try Data(contentsOf: url), otherTake)
        XCTAssertEqual(try Data(contentsOf: staged), newTake)
    }

    func testEditedDestinationIsPreserved() throws {
        try Data("initial".utf8).write(to: url)
        let destination = try RecordingDestination(url)
        let edited = Data("edited by another app".utf8)
        try edited.write(to: url)
        XCTAssertThrowsError(try destination.publish(staged))
        XCTAssertEqual(try Data(contentsOf: url), edited)
        XCTAssertEqual(try Data(contentsOf: staged), newTake)
    }

    func testUnchangedApprovedFileIsReplacedAndKeepsPermissions() throws {
        try Data("previous recording".utf8).write(to: url)
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        let destination = try RecordingDestination(url)
        try destination.publish(staged)
        XCTAssertEqual(try Data(contentsOf: url), newTake)
        XCTAssertFalse(manager.fileExists(atPath: staged.path))
        XCTAssertEqual(try manager.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int, 0o600)
    }

    func testNewDestinationReceivesCompletedTake() throws {
        let destination = try RecordingDestination(url)
        try destination.publish(staged)
        XCTAssertEqual(try Data(contentsOf: url), newTake)
        XCTAssertFalse(manager.fileExists(atPath: staged.path))
    }
}
