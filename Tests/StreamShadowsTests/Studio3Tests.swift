import XCTest
import Security
@testable import StreamShadows

final class Studio3Tests: XCTestCase {
    func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func testThreeAudioTracksDecodeInAllContainers() throws {
        let binary = try XCTUnwrap(RTMPStreamer.detectFFmpegPath())
        let dir = try folder()
        for format in RecordingFormat.allCases {
            let url = dir.appendingPathComponent("take." + format.fileExtension)
            let recorder = LocalRecorder()
            let pool = FrameBufferPool()
            try recorder.start(outputURL: url, format: format, preset: .p720_30, encoder: .softwareX264,
                               customFFmpegPath: binary, separateAudio: true)
            for _ in 0..<16 {
                let frame = pool.acquire(byteCount: 1280 * 720 * 4)
                memset(frame.pointer, 0, frame.byteCount)
                recorder.writeVideoFrame(frame)
                let desktop = Data(repeating: 31, count: 3840)
                recorder.writeAudioFrame(desktop, captureTimeNs: DispatchTime.now().uptimeNanoseconds,
                                         stems: [desktop, Data(count: 3840)])
                usleep(20_000)
            }
            recorder.stopAndWait(timeout: 10)
            for index in 0...2 {
                let audio = dir.appendingPathComponent("\(format.rawValue)-\(index).raw")
                try MediaCommand.run(binary, ["-v", "error", "-i", url.path, "-map", "0:a:\(index)", "-f", "s16le", audio.path])
                let bytes = try Data(contentsOf: audio)
                XCTAssertGreaterThan(bytes.count, 10_000)
                XCTAssertEqual(bytes.allSatisfy { $0 == 0 }, index == 2)
            }
        }
    }

    func testStorageReservesRoomForFinalization() {
        let gb: Int64 = 1_000_000_000
        func estimate(_ free: Int64) -> StorageEstimate {
            StorageEstimate(free: free, written: gb, elapsed: 10, nominalKbps: 5000, warningGB: 3)
        }
        XCTAssertEqual(estimate(10 * gb).level, .normal)
        XCTAssertEqual(estimate(10 * gb).remainingSeconds, 95)
        XCTAssertEqual(estimate(3 * gb).level, .warning)
        XCTAssertEqual(estimate(gb / 2).level, .stop)
        XCTAssertEqual(StorageEstimate(free: 0, written: 0, elapsed: 0, nominalKbps: 0, warningGB: 2).level, .stop)
    }

    func testScheduleHonorsStartAndStopWithoutLateCapture() {
        let date = Date()
        var schedule = RecordingSchedule(start: date, end: date.addingTimeInterval(300))
        XCTAssertEqual(schedule.action(now: date.addingTimeInterval(-1)), .wait)
        XCTAssertEqual(schedule.action(now: date), .start)
        XCTAssertEqual(schedule.action(now: schedule.end), .missed)
        schedule.running = true
        XCTAssertEqual(schedule.action(now: date), .wait)
        XCTAssertEqual(schedule.action(now: schedule.end), .stop)
    }

    func testRecoverCopyAndIgnoreSymlinksActiveFilesAndUnknownNames() throws {
        let binary = try XCTUnwrap(RTMPStreamer.detectFFmpegPath())
        let dir = try folder()
        let partial = dir.appendingPathComponent(".streamshadows-\(UUID()).mp4")
        try MediaCommand.run(binary, ["-v", "error", "-f", "lavfi", "-i", "color=c=red:s=64x64",
                                      "-t", "1", "-c:v", "libx264", "-movflags", "frag_keyframe+empty_moov", partial.path])
        let original = try Data(contentsOf: partial)
        try FileManager.default.createSymbolicLink(at: dir.appendingPathComponent(".streamshadows-\(UUID()).mp4"),
                                                    withDestinationURL: partial)
        try original.write(to: dir.appendingPathComponent(".streamshadows-other.mp4"))
        XCTAssertTrue(try RecordingLibrary.scan(dir, excluding: partial).isEmpty)
        let items = try RecordingLibrary.scan(dir)
        XCTAssertEqual(items.count, 1)
        let result = try RecordingLibrary.recover(XCTUnwrap(items.first), ffmpeg: binary)
        XCTAssertTrue(FileManager.default.fileExists(atPath: result.path))
        XCTAssertEqual(try Data(contentsOf: partial), original)
        XCTAssertEqual(try RecordingLibrary.scan(dir).count, 2)
        try Data([0x00, 0x01]).write(to: partial)
        let changed = try XCTUnwrap(RecordingLibrary.scan(dir).first(where: \.partial))
        XCTAssertThrowsError(try RecordingLibrary.recover(changed, ffmpeg: binary))
        XCTAssertEqual(try Data(contentsOf: partial), Data([0, 1]))
    }
}
