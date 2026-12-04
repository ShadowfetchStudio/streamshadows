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

    func testStoppedDevicesCanRestartAndLateNotificationsDoNotDetachTheirReplacements() {
        let manager = CaptureManager()
        let oldCamera = AVCaptureSession(), camera = AVCaptureSession()
        let oldMic = AVCaptureSession(), mic = AVCaptureSession()
        let errors = Counts()
        manager.onCaptureError = { _ in errors.increment() }
        let lostFrame = expectation(description: "The stopped camera clears its last frame")
        manager.onCameraVideoFrame = { frame in
            if frame == nil { lostFrame.fulfill() }
        }
        manager.attachCameraSession(oldCamera, deviceID: "missing-camera", output: AVCaptureVideoDataOutput())
        manager.attachMicrophoneSession(oldMic, deviceID: "missing-mic", output: AVCaptureAudioDataOutput())
        NotificationCenter.default.post(name: AVCaptureSession.runtimeErrorNotification, object: oldCamera)
        NotificationCenter.default.post(name: AVCaptureSession.didStopRunningNotification, object: oldMic)
        XCTAssertEqual(errors.value, 2)
        wait(for: [lostFrame], timeout: 1)
        manager.onCameraVideoFrame = nil
        // A retry must attempt to open the device again. Reusing the dead session would return success.
        XCTAssertThrowsError(try manager.startCameraCapture(deviceID: "missing-camera"))
        XCTAssertThrowsError(try manager.startMicrophoneCapture(deviceID: "missing-mic"))

        manager.attachCameraSession(camera, deviceID: "missing-camera", output: AVCaptureVideoDataOutput())
        manager.attachMicrophoneSession(mic, deviceID: "missing-mic", output: AVCaptureAudioDataOutput())
        NotificationCenter.default.post(name: AVCaptureSession.didStopRunningNotification, object: oldCamera)
        NotificationCenter.default.post(name: AVCaptureSession.didStopRunningNotification, object: oldMic)
        XCTAssertEqual(errors.value, 2)
        XCTAssertNoThrow(try manager.startCameraCapture(deviceID: "missing-camera"))
        XCTAssertNoThrow(try manager.startMicrophoneCapture(deviceID: "missing-mic"))
        XCTAssertThrowsError(try manager.startCameraCapture(deviceID: "missing-camera", forceRestart: true))
        XCTAssertThrowsError(try manager.startMicrophoneCapture(deviceID: "missing-mic", forceRestart: true))
    }

    func testReplacementCameraWaitsForItsOwnFirstFrame() throws {
        let manager = CaptureManager()
        let oldOutput = AVCaptureVideoDataOutput(), newOutput = AVCaptureVideoDataOutput()
        let oldConnection = AVCaptureConnection(inputPorts: [], output: oldOutput)
        let newConnection = AVCaptureConnection(inputPorts: [], output: newOutput)
        let oldSession = AVCaptureSession(), newSession = AVCaptureSession()
        var pixel: CVPixelBuffer?
        XCTAssertEqual(CVPixelBufferCreate(nil, 4, 4, kCVPixelFormatType_32BGRA, nil, &pixel), kCVReturnSuccess)
        let image = try XCTUnwrap(pixel)
        var format: CMVideoFormatDescription?
        XCTAssertEqual(CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: image,
                                                                     formatDescriptionOut: &format), noErr)
        var sample: CMSampleBuffer?
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
        XCTAssertEqual(CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: image,
                       formatDescription: try XCTUnwrap(format), sampleTiming: &timing, sampleBufferOut: &sample), noErr)
        let frame = try XCTUnwrap(sample)
        manager.attachCameraSession(oldSession, deviceID: "camera", output: oldOutput)
        manager.captureOutput(oldOutput, didOutput: frame, from: oldConnection)
        XCTAssertTrue(manager.hasCameraFrame(for: "camera"))
        manager.stopCameraCapture()
        manager.attachCameraSession(newSession, deviceID: "camera", output: newOutput)
        manager.captureOutput(oldOutput, didOutput: frame, from: oldConnection)
        XCTAssertFalse(manager.hasCameraFrame(for: "camera"))
        manager.captureOutput(newOutput, didOutput: frame, from: newConnection)
        XCTAssertTrue(manager.hasCameraFrame(for: "camera"))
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

    func testPausedPreviewCanResumeWhileOfflineAndWhileEncoding() {
        let compositor = FrameCompositor()
        var config = CompositorConfig()
        config.width = 96
        config.height = 64
        config.isPreviewPaused = true
        compositor.updateConfig(config)
        let previews = Counts(), frames = Counts()
        compositor.onPreviewFrame = { _ in previews.increment() }
        compositor.onEncodedVideoFrame = { frame in frames.increment(); frame.recycle() }
        compositor.start()
        defer { compositor.stop() }
        config.isPreviewPaused = false
        compositor.updateConfig(config)
        XCTAssertTrue(eventually { previews.value == 1 })
        config.isPreviewPaused = true
        config.isStreaming = true
        compositor.updateConfig(config)
        XCTAssertTrue(eventually { frames.value >= 3 })
        XCTAssertEqual(previews.value, 1)
        config.isStreaming = false
        compositor.updateConfig(config)
        config.isPreviewPaused = false
        compositor.updateConfig(config)
        XCTAssertTrue(eventually { previews.value == 2 })
    }

    func testQuartzFallbackPreservesOrientationAndMirrorsOnlyTheCamera() throws {
        let width = 16, height = 16
        var pixel: CVPixelBuffer?
        XCTAssertEqual(CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, nil, &pixel), kCVReturnSuccess)
        let source = try XCTUnwrap(pixel)
        CVPixelBufferLockBaseAddress(source, [])
        let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(source))
        for y in 0..<height {
            let row = base.advanced(by: y * CVPixelBufferGetBytesPerRow(source)).assumingMemoryBound(to: UInt8.self)
            for x in 0..<width {
                let value: UInt8 = (x < width / 2 ? 10 : 110) + (y < height / 2 ? 0 : 30)
                for channel in 0..<3 { row[4 * x + channel] = value }
                row[4 * x + 3] = 255
            }
        }
        CVPixelBufferUnlockBaseAddress(source, [])
        let compositor = FrameCompositor(metalDevice: nil)
        var config = CompositorConfig()
        config.width = width
        config.height = height
        config.isStreaming = true
        config.isPreviewPaused = true
        compositor.updateConfig(config)
        let upright = Counts(), mirrored = Counts()
        compositor.onEncodedVideoFrame = { frame in
            defer { frame.recycle() }
            let first = frame.pointer.load(as: UInt8.self)
            let last = frame.pointer.load(fromByteOffset: 4 * (width * height - 1), as: UInt8.self)
            if first == 10 && last == 140 { upright.increment() }
            if first == 110 && last == 40 { mirrored.increment() }
        }
        compositor.updateScreenFrame(source)
        compositor.updateCameraFrame(source)
        compositor.start()
        defer { compositor.stop() }
        XCTAssertTrue(eventually { upright.value > 0 })
        config.mode = .cameraOnly
        compositor.updateConfig(config)
        XCTAssertTrue(eventually { mirrored.value > 0 })
    }

    func testFullSurfaceWindowPreservesOpaquePixelsAndCompositesTransparency() throws {
        // Width 17 also exercises the partial SIMD group and Core Video row padding.
        let w = 17, h = 8
        func window(transparentCorner: Bool) throws -> CVPixelBuffer {
            var pixel: CVPixelBuffer?
            XCTAssertEqual(CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_32BGRA, nil, &pixel), kCVReturnSuccess)
            let buffer = try XCTUnwrap(pixel)
            CVPixelBufferLockBaseAddress(buffer, [])
            defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
            let bytes = try XCTUnwrap(CVPixelBufferGetBaseAddress(buffer))
            let stride = CVPixelBufferGetBytesPerRow(buffer)
            memset(bytes, 255, stride * h)
            if transparentCorner {
                memset(bytes.advanced(by: (h - 1) * stride + (w - 1) * 4), 0, 4)
            }
            return buffer
        }
        let compositor = FrameCompositor(metalDevice: nil)
        var config = CompositorConfig()
        config.width = w
        config.height = h
        config.isStreaming = true
        config.isPreviewPaused = true
        compositor.updateConfig(config)
        let opaqueFrames = Counts(), blendedFrames = Counts()
        compositor.onEncodedVideoFrame = { buffer in
            defer { buffer.recycle() }
            let rgba = buffer.pointer.advanced(by: buffer.byteCount - 4).assumingMemoryBound(to: UInt8.self)
            if rgba[0] == 255 && rgba[3] == 255 { opaqueFrames.increment() }
            if (1..<50).contains(rgba[0]) && rgba[3] == 255 { blendedFrames.increment() }
        }
        let entireWindow = CGRect(x: 0, y: 0, width: w, height: h)
        compositor.updateScreenFrame(try window(transparentCorner: false), contentRect: entireWindow)
        compositor.start()
        defer { compositor.stop() }
        XCTAssertTrue(eventually { opaqueFrames.value > 0 })
        let translucent = try window(transparentCorner: true)
        let missingGeometry = CaptureManager.windowContentRect([:], pixelBuffer: translucent)
        XCTAssertEqual(missingGeometry, entireWindow)
        compositor.updateScreenFrame(translucent, contentRect: missingGeometry)
        XCTAssertTrue(eventually { blendedFrames.value > 0 })
    }

    func testFullWindowCompositorServiceTime() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["STREAMSHADOWS_COMPOSITOR_BENCHMARK"] == "1",
                          "Opt-in 1080p Quartz render-service benchmark")
        let width = 1920, height = 1080
        var pixel: CVPixelBuffer?
        XCTAssertEqual(CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, nil, &pixel), kCVReturnSuccess)
        let source = try XCTUnwrap(pixel)
        CVPixelBufferLockBaseAddress(source, [])
        memset(CVPixelBufferGetBaseAddress(source), 255, CVPixelBufferGetBytesPerRow(source) * height)
        CVPixelBufferUnlockBaseAddress(source, [])
        let compositor = FrameCompositor(metalDevice: nil)
        var config = CompositorConfig()
        config.width = width
        config.height = height
        config.isStreaming = true
        config.isPreviewPaused = true
        config.fps = 60
        compositor.updateConfig(config)
        let frames = Counts()
        compositor.onEncodedVideoFrame = { frame in frames.increment(); frame.recycle() }
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        var samples = [Double]()
        for tick in 0..<150 {
            // Keep normal 60 fps clock gating while measuring only the rendering work.
            Thread.sleep(forTimeInterval: 0.018)
            compositor.updateScreenFrame(source, contentRect: rect)
            let start = DispatchTime.now().uptimeNanoseconds
            compositor.renderTick()
            let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
            if tick >= 20 { samples.append(elapsed) }
        }
        XCTAssertEqual(frames.value, 150)
        samples.sort()
        print("Full-window service time (ms), 130 samples: p50=\(samples[65]), p95=\(samples[123])")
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

    func testMicrophoneChangeDropsDelayedAudioAndAcceptsTheNewSource() throws {
        let mixer = AudioMixer(), manager = CaptureManager()
        var settings = AudioMixerSettings()
        settings.isStreaming = true
        settings.micDelayMs = 300
        mixer.updateSettings(settings)
        let packets = Counts(), audible = Counts()
        mixer.onMixedPCMFrame = { data in
            if data.contains(where: { $0 != 0 }) { audible.increment() }
            packets.increment()
        }
        let oldSession = AVCaptureSession()
        manager.attachMicrophoneSession(oldSession, deviceID: "old", output: AVCaptureAudioDataOutput())
        let cleared = expectation(description: "Microphone detach flushes its input")
        manager.onMicAudioEnded = {
            mixer.clearMicInput()
            cleared.fulfill()
        }
        let tone = try tonePacket()
        mixer.start()
        defer { mixer.stop() }
        XCTAssertTrue(eventually { packets.value >= 2 })
        mixer.appendMicAudio(tone)
        let before = packets.value
        XCTAssertTrue(eventually { packets.value >= before + 2 })
        NotificationCenter.default.post(name: AVCaptureSession.didStopRunningNotification, object: oldSession)
        wait(for: [cleared], timeout: 1)
        let after = packets.value
        XCTAssertTrue(eventually { packets.value >= after + 18 })
        XCTAssertEqual(audible.value, 0)
        mixer.appendMicAudio(tone)
        XCTAssertTrue(eventually { audible.value > 0 })
    }

    func testReplacingScreenCaptureDropsQueuedDesktopAudio() throws {
        let mixer = AudioMixer()
        var settings = AudioMixerSettings()
        settings.isStreaming = true
        mixer.updateSettings(settings)
        let tone = try tonePacket()
        mixer.appendSystemAudio(tone)
        mixer.clearSystemInput()
        let packets = Counts(), audible = Counts()
        mixer.onMixedPCMFrame = { data in
            if data.contains(where: { $0 != 0 }) { audible.increment() }
            packets.increment()
        }
        mixer.start()
        defer { mixer.stop() }
        XCTAssertTrue(eventually { packets.value >= 3 })
        XCTAssertEqual(audible.value, 0)
        mixer.appendSystemAudio(tone)
        XCTAssertTrue(eventually { audible.value > 0 })
    }

    func testMixerBoundsTheAgeOfBothLiveInputsAfterAStall() throws {
        let silence = try tonePacket(amplitude: 0)
        let marker = try tonePacket()
        for microphone in [false, true] {
            let mixer = AudioMixer()
            var settings = AudioMixerSettings()
            settings.isStreaming = true
            mixer.updateSettings(settings)
            let submit = microphone ? mixer.appendMicAudio : mixer.appendSystemAudio
            // Simulate capture callbacks accumulating during a half-second mixer stall.
            for _ in 0..<24 { submit(silence) }
            submit(marker)
            let silentChunks = Counts(), markerSeen = Counts()
            let received = expectation(description: "Newest input reaches the output")
            mixer.onMixedPCMFrame = { data in
                guard markerSeen.value == 0 else { return }
                if data.contains(where: { $0 != 0 }) {
                    markerSeen.increment()
                    received.fulfill()
                } else {
                    silentChunks.increment()
                }
            }
            let start = DispatchTime.now().uptimeNanoseconds
            mixer.start()
            wait(for: [received], timeout: 2)
            let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
            mixer.stop()
            print("MIXER buffered marker microphone=\(microphone): \(silentChunks.value) preceding chunks, \(elapsed) ms")
            XCTAssertLessThanOrEqual(silentChunks.value, 5)
        }
    }

    private func tonePacket(amplitude: Float = 0.5) throws -> CMSampleBuffer {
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
