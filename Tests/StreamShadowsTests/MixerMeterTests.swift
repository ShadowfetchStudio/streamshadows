import AVFoundation
import os
import XCTest
@testable import StreamShadows

final class MixerMeterTests: XCTestCase {
    // No capture devices, monitor playback or wall-clock sleeps.
    private struct SilentMonitor: AudioMonitorOutput {
        func setEnabled(_ enabled: Bool, onFailure: (@Sendable () -> Void)?) {}
        func play(interleavedStereo samples: [Float], gain: Float, limit: Bool) {}
        func stop() {}
    }

    private final class Fixture: Sendable {
        let time = OSAllocatedUnfairLock(initialState: UInt64(1_000_000_000))
        let readings = OSAllocatedUnfairLock(initialState: [AudioLevels]())
        let mixer: AudioMixer

        init() {
            let clock = time
            let output = readings
            mixer = AudioMixer(uptimeNanoseconds: { clock.withLock { $0 } }, monitor: SilentMonitor())
            mixer.onLevelsUpdated = { reading in output.withLock { $0.append(reading) } }
        }

        func advance(_ ticks: Int = 1) {
            for _ in 0..<ticks {
                time.withLock { $0 += 20_000_000 }
                mixer.mixOnce()
            }
        }

        var latest: AudioLevels? { readings.withLock { $0.last } }
    }

    func testSustainedInputShowsActualPostGainPeakWithoutRefreshingConstantLevels() throws {
        let f = Fixture()
        var settings = AudioMixerSettings()
        settings.micAudioVolume = 0.5
        settings.systemAudioVolume = 0.25
        f.mixer.updateSettings(settings)
        let fullScale = try packet(1)
        for _ in 0..<10 {
            f.mixer.appendMicAudio(fullScale)
            f.mixer.appendSystemAudio(fullScale)
            f.advance()
        }
        let levels = try XCTUnwrap(f.latest)
        XCTAssertEqual(levels, AudioLevels(systemPeak: 0.25, micPeak: 0.5, masterPeak: 0.75))
        XCTAssertEqual(MeterReading(amplitude: levels.micPeak).label, "-6 dB")
        XCTAssertEqual(f.readings.withLock { $0.count }, 1)
    }

    func testShortTransientSurvivesUntilDisplayThenReleases() throws {
        let f = Fixture()
        f.mixer.mixOnce()
        f.mixer.appendMicAudio(try packet(0.5))
        f.mixer.appendSystemAudio(try packet(0.25))
        f.advance()
        let silence = try packet(0)
        f.mixer.appendMicAudio(silence)
        f.mixer.appendSystemAudio(silence)
        f.advance()
        XCTAssertEqual(f.latest, AudioLevels(), "No extra UI updates between meter ticks")
        f.advance()
        XCTAssertEqual(f.latest, AudioLevels(systemPeak: 0.25, micPeak: 0.5, masterPeak: 0.75))
        f.advance(3)
        let fading = try XCTUnwrap(f.latest)
        XCTAssertEqual(fading.micPeak, 0.5 * 0.85 * 0.85 * 0.85, accuracy: 0.0001)
        XCTAssertEqual(fading.masterPeak, 0.75 * 0.8 * 0.8 * 0.8, accuracy: 0.0001)
        f.advance(60)
        XCTAssertEqual(f.latest, AudioLevels())
    }

    func testPendingTransientDoesNotCrossMuteOrSourceReset() throws {
        let f = Fixture()
        f.mixer.mixOnce()
        f.mixer.appendMicAudio(try packet(0.5))
        f.mixer.appendSystemAudio(try packet(0.25))
        f.advance()
        var settings = AudioMixerSettings()
        settings.systemAudioMuted = true
        f.mixer.updateSettings(settings)
        f.mixer.clearMicInput()
        f.advance(2)
        XCTAssertEqual(f.latest, AudioLevels())
    }

    func testMutedOfflineMixerParksAndResumesForCaptureMonitoringAndLiveSilence() throws {
        let f = Fixture()
        let mixer = f.mixer
        let frames = OSAllocatedUnfairLock(initialState: [Data]())
        mixer.onMixedPCMFrame = { frame in frames.withLock { $0.append(frame) } }
        var settings = AudioMixerSettings()
        settings.systemAudioEnabled = false
        settings.micAudioMuted = true
        mixer.updateSettings(settings)
        mixer.start()
        defer { mixer.stop() }
        XCTAssertFalse(mixer.hasScheduledMixTimer)
        XCTAssertEqual(f.latest, AudioLevels())

        settings.micAudioMuted = false
        mixer.updateSettings(settings)
        XCTAssertTrue(mixer.hasScheduledMixTimer)
        mixer.mixOnce() // Anchor the first meter interval before inserting audio.
        mixer.appendMicAudio(try packet(0.5))
        f.advance(3)
        XCTAssertEqual(f.latest?.micPeak, 0.5)
        settings.micAudioMuted = true
        mixer.updateSettings(settings)
        XCTAssertFalse(mixer.hasScheduledMixTimer)
        XCTAssertEqual(f.latest, AudioLevels())

        settings.mixMonitoringEnabled = true
        mixer.updateSettings(settings)
        XCTAssertTrue(mixer.hasScheduledMixTimer)
        settings.mixMonitoringEnabled = false
        mixer.updateSettings(settings)
        XCTAssertFalse(mixer.hasScheduledMixTimer)
        XCTAssertTrue(frames.withLock { $0.isEmpty })

        settings.isStreaming = true
        mixer.updateSettings(settings)
        XCTAssertTrue(mixer.hasScheduledMixTimer)
        mixer.mixOnce()
        f.advance(2)
        let silent = Data(count: AudioMixer.chunkFrames * 2 * MemoryLayout<Int16>.size)
        XCTAssertEqual(frames.withLock { $0 }, [silent, silent, silent])
        settings.isStreaming = false
        mixer.updateSettings(settings)
        XCTAssertFalse(mixer.hasScheduledMixTimer)
        mixer.stop()
        settings.systemAudioEnabled = true
        mixer.updateSettings(settings)
        XCTAssertFalse(mixer.hasScheduledMixTimer, "A settings update after stop must not restart the mixer")
    }

    private func packet(_ amplitude: Float) throws -> CMSampleBuffer {
        let format = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000,
                                                 channels: 2, interleaved: true))
        let samples = [Float](repeating: amplitude, count: AudioMixer.chunkFrames * 2)
        let size = samples.count * MemoryLayout<Float>.size
        var block: CMBlockBuffer?
        XCTAssertEqual(CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: size,
                       blockAllocator: nil, customBlockSource: nil, offsetToData: 0, dataLength: size,
                       flags: 0, blockBufferOut: &block), noErr)
        let data = try XCTUnwrap(block)
        XCTAssertEqual(samples.withUnsafeBytes {
            CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: data, offsetIntoDestination: 0,
                                          dataLength: size)
        }, noErr)
        var sample: CMSampleBuffer?
        XCTAssertEqual(CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: data,
                      formatDescription: format.formatDescription, sampleCount: AudioMixer.chunkFrames,
                      presentationTimeStamp: .zero, packetDescriptions: nil, sampleBufferOut: &sample), noErr)
        return try XCTUnwrap(sample)
    }
}
