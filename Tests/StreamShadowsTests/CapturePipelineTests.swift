import AVFoundation
import CoreVideo
import ScreenCaptureKit
import XCTest
@testable import StreamShadows

final class CapturePipelineTests: XCTestCase {
    private final class Counts: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0

        func increment() { lock.withLock { count += 1 } }
        var value: Int { lock.withLock { count } }
    }

    private final class LastPixel: @unchecked Sendable {
        private let lock = NSLock()
        private var blue: UInt8?
        func set(_ frame: PooledFrameBuffer) {
            lock.withLock { blue = frame.pointer.load(as: UInt8.self) }
        }
        var value: UInt8? { lock.withLock { blue } }
    }

    func testStaticPreviewIsNotRedrawnWhileEncoderKeepsRunning() throws {
        let compositor = FrameCompositor()
        var config = CompositorConfig()
        config.width = 160
        config.height = 90
        config.isStreaming = true
        compositor.updateConfig(config)
        let previews = Counts()
        let frames = Counts()
        let pixelValue = LastPixel()
        compositor.onPreviewFrame = { _ in previews.increment() }
        compositor.onEncodedVideoFrame = { frame in
            pixelValue.set(frame)
            frames.increment()
            frame.recycle()
        }
        compositor.start()
        defer { compositor.stop() }
        XCTAssertTrue(eventually { frames.value >= 5 && previews.value >= 1 })
        XCTAssertEqual(previews.value, 1)
        var pixel: CVPixelBuffer?
        XCTAssertEqual(CVPixelBufferCreate(nil, 160, 90, kCVPixelFormatType_32BGRA, nil, &pixel), kCVReturnSuccess)
        let newFrame = try XCTUnwrap(pixel)
        CVPixelBufferLockBaseAddress(newFrame, [])
        memset(CVPixelBufferGetBaseAddress(newFrame), 255,
               CVPixelBufferGetBytesPerRow(newFrame) * CVPixelBufferGetHeight(newFrame))
        CVPixelBufferUnlockBaseAddress(newFrame, [])
        compositor.updateScreenFrame(newFrame)
        XCTAssertTrue(eventually { previews.value >= 2 })
        compositor.updateCameraFrame(newFrame) // Unused in screen-only mode.
        let encodedBefore = frames.value
        XCTAssertTrue(eventually { frames.value >= encodedBefore + 4 })
        XCTAssertEqual(previews.value, 2)
        XCTAssertEqual(pixelValue.value, 255)
        compositor.updateScreenFrame(nil)
        XCTAssertTrue(eventually { previews.value == 3 && pixelValue.value != 255 })
    }

    func testWindowPaddingIsCenteredAfterResizeOnRetinaCapture() throws {
        let width = 160, height = 90
        var pixel: CVPixelBuffer?
        XCTAssertEqual(CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, nil, &pixel), kCVReturnSuccess)
        let source = try XCTUnwrap(pixel)
        CVPixelBufferLockBaseAddress(source, [])
        memset(CVPixelBufferGetBaseAddress(source), 255, CVPixelBufferGetBytesPerRow(source) * height)
        CVPixelBufferUnlockBaseAddress(source, [])
        let compositor = FrameCompositor()
        var config = CompositorConfig()
        config.width = width
        config.height = height
        config.isStreaming = true
        compositor.updateConfig(config)
        let centeredNarrow = Counts(), centeredWide = Counts()
        compositor.onEncodedVideoFrame = { frame in
            defer { frame.recycle() }
            func white(_ x: Int, _ y: Int) -> Bool {
                frame.pointer.load(fromByteOffset: (y * width + x) * 4, as: UInt8.self) > 240
            }
            if !white(29, 45), white(30, 45), white(129, 45), !white(130, 45) { centeredNarrow.increment() }
            if !white(80, 24), white(80, 25), white(80, 64), !white(80, 65) { centeredWide.increment() }
        }
        func setContent(_ points: CGRect) {
            let info: [SCStreamFrameInfo: Any] = [.contentRect: points.dictionaryRepresentation, .scaleFactor: CGFloat(2)]
            let rect = CaptureManager.windowContentRect(info, pixelBuffer: source)
            XCTAssertNotNil(rect)
            compositor.updateScreenFrame(source, contentRect: rect)
        }
        setContent(CGRect(x: 0, y: 0, width: 50, height: 45))
        compositor.start()
        defer { compositor.stop() }
        XCTAssertTrue(eventually { centeredNarrow.value > 0 })
        setContent(CGRect(x: 0, y: 0, width: 80, height: 20))
        XCTAssertTrue(eventually { centeredWide.value > 0 })
    }

    func testSilentMetersPublishOnceWhilePCMContinues() {
        let mixer = AudioMixer()
        var settings = AudioMixerSettings()
        settings.isStreaming = true
        mixer.updateSettings(settings)
        let meters = Counts()
        let chunks = Counts()
        mixer.onLevelsUpdated = { _ in meters.increment() }
        mixer.onMixedPCMFrame = { _ in chunks.increment() }
        mixer.start()
        defer { mixer.stop() }
        XCTAssertTrue(eventually { chunks.value >= 6 && meters.value >= 1 })
        XCTAssertEqual(meters.value, 1)
    }

    func testMutedMicrophoneDoesNotReplayIntoTheStreamAfterUnmute() throws {
        let mixer = AudioMixer()
        var settings = AudioMixerSettings()
        settings.isStreaming = true
        settings.micAudioMuted = true
        settings.micDelayMs = 300
        mixer.updateSettings(settings)
        let packets = Counts()
        let audible = Counts()
        mixer.onMixedPCMFrame = { data in
            if data.contains(where: { $0 != 0 }) { audible.increment() }
            packets.increment()
        }
        let tone = try tonePacket()
        mixer.start()
        defer { mixer.stop() }
        XCTAssertTrue(eventually { packets.value >= 2 })
        let beforeTone = packets.value
        mixer.appendMicAudio(tone)
        XCTAssertTrue(eventually { packets.value >= beforeTone + 3 })
        settings.micAudioMuted = false
        mixer.updateSettings(settings)
        let unmutedAt = packets.value
        XCTAssertTrue(eventually { packets.value >= unmutedAt + 18 })
        XCTAssertEqual(audible.value, 0, "Audio captured while muted escaped the lip-sync delay after unmuting")
        mixer.appendMicAudio(tone)
        XCTAssertTrue(eventually { audible.value > 0 }, "New microphone input must remain audible after unmuting")
    }

    private func tonePacket() throws -> CMSampleBuffer {
        let format = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000,
                                                 channels: 2, interleaved: true))
        let samples = [Float](repeating: 0.5, count: AudioMixer.chunkFrames * 2)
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
        var sampleBuffer: CMSampleBuffer?
        XCTAssertEqual(CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: data,
                      formatDescription: format.formatDescription, sampleCount: AudioMixer.chunkFrames,
                      presentationTimeStamp: .zero, packetDescriptions: nil, sampleBufferOut: &sampleBuffer), noErr)
        return try XCTUnwrap(sampleBuffer)
    }

    private func eventually(_ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(3)
        while !condition(), Date() < deadline { Thread.sleep(forTimeInterval: 0.01) }
        return condition()
    }
}
