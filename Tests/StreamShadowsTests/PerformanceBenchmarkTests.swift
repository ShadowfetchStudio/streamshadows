import XCTest
@testable import StreamShadows

final class PerformanceBenchmarkTests: XCTestCase {
    func testHotPathPerformanceMetrics() {
        let count = AudioMixer.chunkFrames * 2
        let sys = (0..<count).map { Float(sin(Double($0) * 0.03)) * 0.45 }
        let mic = (0..<count).map { Float(cos(Double($0) * 0.05)) * 0.35 }

        let mixStart = CFAbsoluteTimeGetCurrent()
        var totalBytes = 0
        for _ in 0..<2_000 {
            let (data, _) = AudioMixer.mixToInt16PCM(
                systemSamples: sys, micSamples: mic,
                systemGain: 0.9, micGain: 0.85, masterGain: 1.0
            )
            totalBytes &+= data.count
        }
        let mixMs = (CFAbsoluteTimeGetCurrent() - mixStart) * 1000

        var duckGain: Float = 1.0
        var gateGain: Float = 1.0
        let dspStart = CFAbsoluteTimeGetCurrent()
        for _ in 0..<2_000 {
            _ = AudioMixer.stepDuckingGain(micSamples: mic, micGain: 0.9, duckingAmount: 0.4, currentGain: &duckGain)
            let gated = AudioMixer.applyNoiseGate(mic, threshold: 0.02, currentGain: &gateGain)
            totalBytes &+= gated.count
        }
        let dspMs = (CFAbsoluteTimeGetCurrent() - dspStart) * 1000

        let mkvStart = CFAbsoluteTimeGetCurrent()
        for i in 0..<50_000 {
            let prefix = TimestampedCapture.packetPrefix(video: (i & 1) == 0, milliseconds: UInt64(i * 33), bytes: 4096, keyframe: (i % 60) == 0)
            totalBytes &+= prefix.count
        }
        let mkvMs = (CFAbsoluteTimeGetCurrent() - mkvStart) * 1000

        XCTAssertGreaterThan(totalBytes, 0)
        print(String(format: "BENCHMARK mixToInt16PCM=%.2fms dspGateDuck=%.2fms mkvPrefix=%.2fms", mixMs, dspMs, mkvMs))
    }
}
