import XCTest
@testable import StreamShadows

final class LocalLatencyCheckTests: XCTestCase {
    func testLatencySummaryUsesBothMiddleSamples() {
        let result = LocalLatencyResult(preset: .p720_30, encoder: .softwareX264, samples: [9, 2, 100, 1])
        XCTAssertEqual(result.medianMilliseconds, 5.5)
        XCTAssertEqual(result.maximumMilliseconds, 100)
    }

    func testInvalidExplicitEncoderIsReported() async {
        do {
            _ = try await LocalLatencyCheck.run(preset: .p720_30, encoder: .softwareX264, ffmpegPath: "/not-an-encoder")
            XCTFail("A missing encoder must fail the diagnostic")
        } catch {
            guard case RTMPStreamerError.ffmpegNotFound = error else { return XCTFail("Unexpected error: \(error)") }
        }
    }

    func testCancelStopsSession() async throws {
        guard RTMPStreamer.detectFFmpegPath() != nil else { throw XCTSkip("FFmpeg is required") }
        let job = Task { try await LocalLatencyCheck.run(preset: .p720_30, encoder: .softwareX264, ffmpegPath: "") }
        try await Task.sleep(for: .milliseconds(500))
        job.cancel()
        do {
            _ = try await job.value
            XCTFail("Cancelled diagnostics must not return partial measurements")
        } catch is CancellationError {}
    }

    func testRealSoftwareLoopbackCheck() async throws {
        guard RTMPStreamer.detectFFmpegPath() != nil else { throw XCTSkip("FFmpeg is required") }
        let result = try await LocalLatencyCheck.run(preset: .p720_30, encoder: .softwareX264, ffmpegPath: "")
        XCTAssertEqual(result.samples.count, 8)
        XCTAssertTrue(result.samples.allSatisfy { $0 > 0 && $0 < 2000 })
        print("LOCAL CHECK software 720p30: median=\(result.medianMilliseconds)ms maximum=\(result.maximumMilliseconds)ms")
    }
}
