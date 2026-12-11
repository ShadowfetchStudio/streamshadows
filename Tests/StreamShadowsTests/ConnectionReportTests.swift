import XCTest
@testable import StreamShadows

extension WorkflowTests {
    func testRestartPreservesSessionCountsWithoutCountingTheNewPresetAsRecovery() {
        var history = UplinkHistory()
        history.record(StreamTelemetry(liveBitrateKbps: 6000), second: 1)
        history.record(StreamTelemetry(liveBitrateKbps: 4500), second: 2)
        history.record(StreamTelemetry(liveBitrateKbps: 4500), second: 3)
        history.beginConnection()
        history.record(StreamTelemetry(liveBitrateKbps: 6000), second: 5)
        XCTAssertEqual(history.bitrateIncreases, 0)
        XCTAssertEqual(history.bitrateReductions, 1)
        XCTAssertEqual(history.lowestBitrateKbps, 4500)
    }

    func testConnectionReportSeparatesSessionPeaksFromRecentQueueSpikes() {
        var history = UplinkHistory()
        var stats = StreamTelemetry(bitrate: "4180kbits/s", speed: "1.0x", framesSent: 980, droppedFrames: 2,
                                    sendDelayMs: 70, liveBitrateKbps: 6000, sendPace: 1.18,
                                    socketBacklogMs: 40, networkJitterMs: 12, peakBacklogMs: 500)
        history.record(stats, second: 100)
        stats.liveBitrateKbps = 4000
        stats.sendPace = 1.01
        stats.peakBacklogMs = 150
        history.record(stats, second: 154)
        stats.peakBacklogMs = 42
        history.record(stats, second: 154)
        stats.liveBitrateKbps = 4400
        history.record(stats, second: 160)

        let report = history.connectionReport(latest: stats)
        XCTAssertTrue(report.contains("Video target 4400 kbps"))
        XCTAssertTrue(report.contains("Lowest target 4000 kbps · reductions 1 · increases 1"))
        XCTAssertTrue(report.contains("980 frames sent · 2 dropped"))
        XCTAssertTrue(report.contains("FFmpeg bitrate 4180 kbps"))
        XCTAssertTrue(report.contains("Send pace 1.01×"))
        XCTAssertTrue(report.contains("Peak send pace 1.18×"))
        XCTAssertTrue(report.contains("Peak TCP queue 500 ms"))
        XCTAssertTrue(report.contains("queue ≥ 150 ms in 1 of 2 sampled seconds"))
        XCTAssertTrue(report.contains("Window peak 150 ms, 6 s before latest reading"))
    }

    func testConnectionReportOmitsRawTextAndUnavailableSocketMetrics() {
        let privateText = "rtmps://example.invalid/live/private-key"
        let stats = StreamTelemetry(fps: privateText, bitrate: "4100kbits/s \(privateText)",
                                    speed: "0.98x \(privateText)", framesSent: 100)
        var history = UplinkHistory()
        history.record(stats, second: 123456)
        let report = history.connectionReport(latest: stats)
        XCTAssertFalse(report.contains("private-key"))
        XCTAssertFalse(report.contains("123456"))
        XCTAssertFalse(report.contains("TCP queue"))
        XCTAssertFalse(report.contains("Send pace"))
        XCTAssertFalse(report.contains("Video target"))
        XCTAssertTrue(report.contains("FFmpeg average speed 0.98×"))
    }
}
