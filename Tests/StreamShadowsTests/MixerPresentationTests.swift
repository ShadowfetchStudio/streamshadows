import XCTest
@testable import StreamShadows

final class MixerPresentationTests: XCTestCase {
    func testNearFullScaleReadoutRetainsHeadroom() {
        let near = MeterReading(amplitude: 0.95)
        XCTAssertEqual(near.label, "-0.4 dB")
        XCTAssertEqual(near.spokenValue, "-0.4 dBFS")
        let justBelow = MeterReading(amplitude: Float(1).nextDown)
        XCTAssertEqual(justBelow.label, ">−0.1 dB")
        XCTAssertEqual(justBelow.spokenValue, "Above minus 0.1 dBFS")
        XCTAssertEqual(MeterReading(amplitude: 1).spokenValue, "0 dBFS, full scale")
        XCTAssertEqual(MeterReading(amplitude: 0.001).spokenValue, "Below minus 48 dBFS")
        XCTAssertEqual(MeterReading(amplitude: .nan).spokenValue, "Silent")
    }

    func testMeterPositionsAreBoundedAndHaveSharedThresholds() {
        for value: Double in [-.infinity, .nan, -80, -48] {
            XCTAssertEqual(MeterReading.position(value), 0)
        }
        XCTAssertEqual(MeterReading.position(-24), 0.5)
        XCTAssertEqual(MeterReading.position(MeterReading.warning), 0.75)
        XCTAssertEqual(MeterReading.position(MeterReading.danger), 0.9375)
        XCTAssertEqual(MeterReading.position(0), 1)
        XCTAssertEqual(MeterReading.position(5), 1)
    }

    func testHeadphoneMenuDistinguishesPausedMicFromLiveMix() {
        for available in [true, false] {
            for enabled in [true, false] {
                for muted in [true, false] {
                    let ready = MixerMonitor.canHearMic(available: available, enabled: enabled, muted: muted)
                    XCTAssertEqual(MixerMonitor.mic.title(micAvailable: ready),
                                   !available || !enabled || muted ? "Mic paused" : "Mic on")
                    XCTAssertEqual(MixerMonitor.mix.title(micAvailable: ready), "Mix on")
                    XCTAssertEqual(MixerMonitor.off.title(micAvailable: ready), "Monitor")
                }
            }
        }
    }
}
