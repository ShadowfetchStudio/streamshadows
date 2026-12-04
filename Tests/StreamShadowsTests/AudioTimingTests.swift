import XCTest
@testable import StreamShadows

final class AudioTimingTests: XCTestCase {
    func testIrregularInputBuffersKeepContinuousStereoAndSampleClock() {
        let sizes = [512, 127, 1, 128, 23, 48, 105]
        for rate in [44_100, 96_000] {
            let frames = rate * 2
            let input = (0..<frames).flatMap { frame -> [Float] in
                let left = Float(sin(Double(frame) * 0.03))
                return [left, -left]
            }
            var reference = StereoStreamResampler()
            let expected = reference.convert(input, from: Double(rate))
            var device = StereoStreamResampler()
            var actual: [Float] = []
            var cursor = 0
            var index = 0
            while cursor < frames {
                let end = min(frames, cursor + sizes[index % sizes.count])
                actual += device.convert(Array(input[(2 * cursor)..<(2 * end)]), from: Double(rate))
                cursor = end
                index += 1
            }
            XCTAssertEqual(actual, expected)
            XCTAssertEqual(Double(actual.count / 2), 96_000, accuracy: 1)
        }
    }

    func testBacklogLimitPreservesLargeDevicePacketsAndWraparound() {
        var samples = FloatRingBuffer(capacity: 12)
        samples.push([1, 2, 3, 4, 5, 6])
        XCTAssertEqual(samples.pop(count: 4), [1, 2, 3, 4])
        samples.push([7, 8, 9, 10, 11, 12, 13, 14], maximumQueuedSamples: 6)
        XCTAssertEqual(samples.count, 8)
        XCTAssertEqual(samples.pop(count: 8), [7, 8, 9, 10, 11, 12, 13, 14])
        samples.push([1, 2, 3, 4], maximumQueuedSamples: 6)
        samples.push([5, 6, 7, 8], maximumQueuedSamples: 6)
        XCTAssertEqual(samples.pop(count: 6), [3, 4, 5, 6, 7, 8])
    }

    func testDeviceRateChangeStartsWithNewInput() {
        var device = StereoStreamResampler()
        _ = device.convert([1, -1, 1, -1], from: 44_100)
        XCTAssertEqual(device.convert([0.5, -0.5], from: 48_000), [0.5, -0.5])
        XCTAssertEqual(device.convert([0.25, -0.25], from: 44_100), [0.25, -0.25])
    }
}
