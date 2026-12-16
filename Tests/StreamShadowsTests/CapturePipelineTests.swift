import AVFoundation
import os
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

    // A camera that delivers mid-slot should wake the compositor immediately.
    // Use Quartz here so the timing measures scheduler delay without GPU warmup.
    func testCameraOnlyCaptureWakesLiveCompositor() throws {
        let compositor = FrameCompositor(metalDevice: nil)
        var config = CompositorConfig()
        config.mode = .cameraOnly
        config.width = 16
        config.height = 16
        config.fps = 2
        config.isStreaming = true
        config.isPreviewPaused = true
        let firstFrame = DispatchSemaphore(value: 0), newFrame = DispatchSemaphore(value: 0)
        compositor.onEncodedVideoFrame = { frame in
            let white = frame.pointer.load(as: UInt8.self) == 255
            frame.recycle()
            (white ? newFrame : firstFrame).signal()
        }
        let white = try solidCameraFrame(white: true)
        compositor.updateConfig(config)
        compositor.start()
        defer { compositor.stop() }
        XCTAssertEqual(firstFrame.wait(timeout: .now() + 2), .success)
        Thread.sleep(forTimeInterval: 0.20)
        compositor.updateCameraFrame(white)
        XCTAssertEqual(newFrame.wait(timeout: .now() + 0.18), .success,
                       "The new camera frame waited for the next 500 ms polling interval")
    }

    func testCameraCaptureSchedulingBenchmark() throws {
        guard ProcessInfo.processInfo.environment["STREAMSHADOWS_MOTION_BENCHMARK"] == "1" else {
            throw XCTSkip("Set STREAMSHADOWS_MOTION_BENCHMARK=1 to measure compositor wake latency.")
        }
        let compositor = FrameCompositor(metalDevice: nil)
        let white = try solidCameraFrame(white: true), black = try solidCameraFrame(white: false)
        let whiteReady = DispatchSemaphore(value: 0), blackReady = DispatchSemaphore(value: 0)
        var config = CompositorConfig()
        config.width = 16
        config.height = 16
        config.mode = .cameraOnly
        config.isStreaming = true
        config.isPreviewPaused = true
        compositor.onEncodedVideoFrame = { frame in
            let white = frame.pointer.load(as: UInt8.self) == 255
            frame.recycle()
            (white ? whiteReady : blackReady).signal()
        }
        compositor.updateCameraFrame(black)
        compositor.updateConfig(config)
        compositor.start()
        defer { compositor.stop() }
        var samples: [Double] = []
        for i in 0..<20 {
            let toWhite = i.isMultiple(of: 2)
            let prior = toWhite ? blackReady : whiteReady
            let next = toWhite ? whiteReady : blackReady
            // Synchronize to a repeated output frame, then deliver mid-slot.
            XCTAssertEqual(prior.wait(timeout: .now() + 1), .success)
            XCTAssertEqual(prior.wait(timeout: .now() + 1), .success)
            Thread.sleep(forTimeInterval: 0.016)
            let start = DispatchTime.now().uptimeNanoseconds
            compositor.updateCameraFrame(toWhite ? white : black)
            XCTAssertEqual(next.wait(timeout: .now() + 1), .success)
            samples.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
        }
        samples.sort()
        print(String(format: "CAMERA dispatch_to_composite_30fps_ms median=%.2f p95=%.2f samples=%d",
                     (samples[9] + samples[10]) / 2, samples[18], samples.count))
    }

    private func solidCameraFrame(white: Bool) throws -> CVPixelBuffer {
        var pixel: CVPixelBuffer?
        XCTAssertEqual(CVPixelBufferCreate(nil, 16, 16, kCVPixelFormatType_32BGRA, nil, &pixel), kCVReturnSuccess)
        let buffer = try XCTUnwrap(pixel)
        CVPixelBufferLockBaseAddress(buffer, [])
        let p = try XCTUnwrap(CVPixelBufferGetBaseAddress(buffer))
        for y in 0..<16 {
            let row = p.advanced(by: y * CVPixelBufferGetBytesPerRow(buffer)).assumingMemoryBound(to: UInt32.self)
            row.initialize(repeating: white ? 0xffffffff : 0xff000000, count: 16)
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        return buffer
    }

    func testCameraPlacementMatchesEncodedPixelsInEveryCornerAndOrientation() throws {
        let camera = try solidCameraFrame(white: true)
        for metal in [false, true] {
            for portrait in [false, true] {
                let width = portrait ? 180 : 320, height = portrait ? 320 : 180
                let canvas = CGSize(width: width, height: height)
                let picture = PreviewGuide.fittedRect(image: canvas, in: CGRect(x: 14, y: 7, width: 455, height: 392))
                let compositor = metal ? FrameCompositor() : FrameCompositor(metalDevice: nil)
                var config = CompositorConfig()
                config.width = width
                config.height = height
                config.mode = .screenWithCameraPiP
                config.isStreaming = true
                config.pipShape = .circle
                config.isPreviewPaused = true
                let detected = OSAllocatedUnfairLock(initialState: PiPPosition?.none)
                compositor.onEncodedVideoFrame = { frame in
                    defer { frame.recycle() }
                    let matches = PiPPosition.allCases.filter { corner in
                        let rect = corner.previewFrame(canvas: canvas, picture: picture, size: .medium, shape: .circle)
                        let x = Int((rect.midX - picture.minX) * canvas.width / picture.width)
                        let y = Int((rect.midY - picture.minY) * canvas.height / picture.height)
                        return frame.pointer.load(fromByteOffset: (y * width + x) * 4, as: UInt8.self) > 240
                    }
                    detected.withLock { $0 = matches.count == 1 ? matches[0] : nil }
                }
                compositor.updateConfig(config)
                compositor.updateCameraFrame(camera)
                compositor.start()
                defer { compositor.stop() }
                for corner in PiPPosition.allCases {
                    for shape in PiPShape.allCases {
                        for size in PiPSize.allCases {
                            let rect = corner.previewFrame(canvas: canvas, picture: picture, size: size, shape: shape)
                            XCTAssertTrue(picture.contains(rect))
                            XCTAssertEqual(PiPPosition.nearest(to: CGPoint(x: rect.midX, y: rect.midY), in: picture), corner)
                        }
                    }
                    config.pipPosition = corner
                    compositor.updateConfig(config)
                    XCTAssertTrue(eventually { detected.withLock { $0 } == corner }, "Corner \(corner), Metal \(metal), portrait \(portrait)")
                }
            }
        }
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

    func testIdlePreviewCoalescesEditsAndResumesOnLayerAndFrameChanges() throws {
        let compositor = FrameCompositor(metalDevice: nil)
        var config = CompositorConfig()
        config.width = 96
        config.height = 64
        config.performanceMode = true
        compositor.updateConfig(config)
        let previews = Counts()
        compositor.onPreviewFrame = { _ in previews.increment() }
        compositor.start()
        defer { compositor.stop() }
        XCTAssertTrue(eventually { previews.value == 1 })
        for _ in 0..<500 { compositor.setLayers([]) }
        XCTAssertTrue(eventually { previews.value == 2 })
        Thread.sleep(forTimeInterval: 0.2)
        XCTAssertEqual(previews.value, 2)
        config.fillScreen.toggle()
        compositor.updateConfig(config)
        XCTAssertTrue(eventually { previews.value == 3 })
        var pixel: CVPixelBuffer?
        XCTAssertEqual(CVPixelBufferCreate(nil, 96, 64, kCVPixelFormatType_32BGRA, nil, &pixel), kCVReturnSuccess)
        compositor.updateScreenFrame(try XCTUnwrap(pixel))
        XCTAssertTrue(eventually { previews.value == 4 })
        compositor.clearFrames()
        XCTAssertTrue(eventually { previews.value == 5 })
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

    private final class MixerTimeline: @unchecked Sendable {
        private let lock = NSLock()
        private var timeNs: UInt64 = 1_000_000_000
        private var slots: [UInt64] = []
        var captureSlots: [UInt64] { lock.withLock { slots } }
        private var frames: [Data] = []

        func makeMixer(micDelayMs: Int = 0, micMuted: Bool = false) -> AudioMixer {
            let mixer = AudioMixer(uptimeNanoseconds: { self.lock.withLock { self.timeNs } })
            var settings = AudioMixerSettings()
            settings.isStreaming = true
            settings.micDelayMs = micDelayMs
            settings.micAudioMuted = micMuted
            mixer.updateSettings(settings)
            mixer.onMixedPCMFrame = { _ = self.record($0) }
            mixer.onTimestampedPCMFrame = { _, captureNs in self.lock.withLock { self.slots.append(captureNs) } }
            return mixer
        }

        func advance(_ milliseconds: UInt64) {
            lock.withLock { timeNs += milliseconds * 1_000_000 }
        }

        func play(_ slots: Int, on mixer: AudioMixer) {
            for _ in 0..<slots {
                advance(20)
                mixer.mixOnce()
            }
        }

        func record(_ pcm: Data) -> Int {
            lock.withLock { frames.append(pcm); return frames.count }
        }

        var count: Int { lock.withLock { frames.count } }

        var audibleSlots: [Int] {
            lock.withLock {
                frames.enumerated().compactMap { index, pcm in
                    pcm.contains(where: { $0 != 0 }) ? index + 1 : nil
                }
            }
        }

        func firstSample(inSlot slot: Int) -> Int16? {
            lock.withLock {
                guard frames.indices.contains(slot - 1), frames[slot - 1].count >= 2 else { return nil }
                return frames[slot - 1].withUnsafeBytes { $0.loadUnaligned(as: Int16.self) }
            }
        }
    }

    private final class TestMonitor: AudioMonitorOutput {
        let output = OSAllocatedUnfairLock(initialState: (enabled: false, samples: [Float](), gain: Float(0), limit: true))
        func setEnabled(_ enabled: Bool, onFailure: (@Sendable () -> Void)?) { output.withLock { $0.enabled = enabled } }
        func play(interleavedStereo samples: [Float], gain: Float, limit: Bool) {
            output.withLock { $0.samples = samples; $0.gain = gain; $0.limit = limit }
        }
        func stop() { output.withLock { $0.enabled = false } }
    }

    func testOutgoingMonitorMatchesBroadcastAndEditingTracksRespectMutes() throws {
        let monitor = TestMonitor()
        let clock = OSAllocatedUnfairLock(initialState: UInt64(1_000_000_000))
        let mixer = AudioMixer(uptimeNanoseconds: { clock.withLock { $0 } }, monitor: monitor)
        let result = OSAllocatedUnfairLock(initialState: [Data]())
        mixer.onRecordingFrame = { pcm, _, stems in result.withLock { $0 = [pcm] + stems } }
        var settings = AudioMixerSettings()
        settings.isStreaming = true
        settings.mixMonitoringEnabled = true
        settings.separateAudio = true
        settings.systemAudioVolume = 0.7
        settings.micAudioVolume = 0.45
        settings.masterVolume = 0.8

        func sample() throws -> [Bool] {
            mixer.updateSettings(settings)
            mixer.appendSystemAudio(try tonePacket(amplitude: 0.3))
            mixer.appendMicAudio(try tonePacket(amplitude: 0.5))
            mixer.mixOnce()
            clock.withLock { $0 += 20_000_000 }
            let tracks = result.withLock { $0 }
            let pcm = try XCTUnwrap(tracks.first)
            let output = monitor.output.withLock { $0 }
            XCTAssertTrue(output.enabled)
            XCTAssertFalse(output.limit, "The master soft clip must only be applied once.")
            XCTAssertEqual(output.gain, 1)
            XCTAssertEqual(output.samples, pcm.withUnsafeBytes { $0.bindMemory(to: Int16.self).map { Float($0) / 32768 } })
            return tracks.map { $0.contains(where: { $0 != 0 }) }
        }
        XCTAssertEqual(try sample(), [true, true, true])
        settings.micAudioMuted = true
        XCTAssertEqual(try sample(), [true, true, false])
        settings.micAudioMuted = false
        settings.systemAudioMuted = true
        XCTAssertEqual(try sample(), [true, false, true])
        settings.masterMuted = true
        XCTAssertEqual(try sample(), [false, false, false])
        mixer.stop()
        XCTAssertFalse(monitor.output.withLock { $0.enabled })
    }

    func testMixerReportsIndividualCaptureSlotsAfterDelayedDelivery() {
        let timeline = MixerTimeline(), mixer = timeline.makeMixer()
        mixer.mixOnce()
        timeline.advance(60)
        mixer.mixOnce()
        timeline.advance(200)
        mixer.mixOnce()
        let milliseconds = timeline.captureSlots.map { $0 / 1_000_000 }
        XCTAssertEqual(milliseconds, [1000, 1020, 1040, 1060, 1220, 1240, 1260])
    }

    func testSilentMetersPublishOnceWhilePCMContinues() {
        let timeline = MixerTimeline(), meters = Counts()
        let mixer = timeline.makeMixer()
        mixer.onLevelsUpdated = { _ in meters.increment() }
        mixer.mixOnce()
        timeline.play(10, on: mixer)
        XCTAssertEqual(timeline.count, 11)
        XCTAssertEqual(meters.value, 1)
    }

    func testLiveMixerTimerDeliversContinuousMicrophoneInput() throws {
        let mixer = AudioMixer(), audible = Counts()
        let tone = try tonePacket()
        var settings = AudioMixerSettings()
        settings.isStreaming = true
        mixer.updateSettings(settings)
        mixer.onMixedPCMFrame = { pcm in
            if pcm.contains(where: { $0 != 0 }) { audible.increment() }
        }
        mixer.start()
        defer { mixer.stop() }
        let deadline = DispatchTime.now() + .seconds(5)
        while audible.value < 5 && DispatchTime.now() < deadline {
            mixer.appendMicAudio(tone)
            Thread.sleep(forTimeInterval: 0.020)
        }
        XCTAssertGreaterThanOrEqual(audible.value, 5)
    }

    func testMixerDiscontinuitySkipsExpiredSpeechAndAcceptsFreshInput() throws {
        let speech = try tonePacket(), silence = try tonePacket(amplitude: 0)
        for callbacksResumed in [false, true] {
            let timeline = MixerTimeline()
            let mixer = timeline.makeMixer()
            for _ in 0..<10 {
                mixer.appendMicAudio(speech)
                timeline.advance(20)
            }
            mixer.appendMicAudio(silence)
            timeline.advance(240)
            if callbacksResumed { mixer.appendMicAudio(silence) }
            mixer.mixOnce()
            XCTAssertEqual(timeline.count, 3)
            XCTAssertEqual(timeline.audibleSlots, [], "Expired samples replayed after the missed ticks")
            mixer.appendMicAudio(speech)
            timeline.play(2, on: mixer)
            XCTAssertEqual(timeline.audibleSlots, [4])
        }
    }

    func testInputArrivingBetweenRecoveryChunksDoesNotRepeatTheStall() throws {
        let silence = try tonePacket(amplitude: 0)
        nonisolated(unsafe) let tone = try tonePacket() // Immutable across the serial mixer callback.
        for microphone in [false, true] {
            for stallMs: UInt64 in [240, 400] {
                for nextTickMs: UInt64 in [20, 240] {
                    let timeline = MixerTimeline()
                    let mixer = timeline.makeMixer()
                    mixer.onMixedPCMFrame = { [weak mixer] pcm in
                        if timeline.record(pcm) == 1 {
                            if microphone { mixer?.appendMicAudio(tone) } else { mixer?.appendSystemAudio(tone) }
                        }
                    }
                    if microphone { mixer.appendMicAudio(silence) } else { mixer.appendSystemAudio(silence) }
                    timeline.advance(stallMs)
                    mixer.mixOnce()
                    XCTAssertEqual(timeline.count, 3)
                    XCTAssertEqual(timeline.audibleSlots, [])
                    timeline.advance(nextTickMs)
                    mixer.mixOnce()
                    if nextTickMs == 20 {
                        XCTAssertEqual(timeline.audibleSlots, [4], "The recovered input repeated the original gap")
                    } else {
                        XCTAssertEqual(timeline.count, 6)
                        XCTAssertEqual(timeline.audibleSlots, [], "The second stall must expire the single tone")
                        if microphone { mixer.appendMicAudio(tone) } else { mixer.appendSystemAudio(tone) }
                        timeline.play(1, on: mixer)
                        XCTAssertEqual(timeline.audibleSlots, [7])
                    }
                }
            }
        }
    }

    func testMixerStallPreservesFutureMicrophoneDelayAndFreshDesktopInput() throws {
        let timeline = MixerTimeline()
        let mixer = timeline.makeMixer(micDelayMs: 300)
        mixer.mixOnce()
        mixer.appendMicAudio(try tonePacket(amplitude: 0.5))
        timeline.play(1, on: mixer) // t=20 ms. The microphone tone is due at 320 ms.
        timeline.advance(100)
        mixer.appendSystemAudio(try tonePacket(amplitude: -0.25))
        mixer.mixOnce()
        XCTAssertEqual(timeline.count, 5)
        XCTAssertEqual(timeline.audibleSlots, [5])
        XCTAssertLessThan(try XCTUnwrap(timeline.firstSample(inSlot: 5)), 0)
        timeline.play(9, on: mixer) // t=300 ms.
        XCTAssertEqual(timeline.audibleSlots, [5])
        timeline.play(1, on: mixer)
        XCTAssertEqual(timeline.audibleSlots, [5, 15])
        XCTAssertGreaterThan(try XCTUnwrap(timeline.firstSample(inSlot: 15)), 0)
    }

    func testMutedMicrophoneDoesNotReplayIntoTheStreamAfterUnmute() throws {
        let timeline = MixerTimeline()
        let mixer = timeline.makeMixer(micDelayMs: 300, micMuted: true)
        let tone = try tonePacket()
        mixer.mixOnce()
        mixer.appendMicAudio(tone)
        timeline.play(3, on: mixer)
        var settings = AudioMixerSettings()
        settings.isStreaming = true
        settings.micDelayMs = 300
        mixer.updateSettings(settings)
        timeline.play(18, on: mixer)
        XCTAssertEqual(timeline.audibleSlots, [], "Muted input escaped the microphone delay")
        let freshSlot = timeline.count + 16 // One input tick plus the configured 15-slot delay.
        mixer.appendMicAudio(tone)
        timeline.play(17, on: mixer)
        XCTAssertEqual(timeline.audibleSlots, [freshSlot])
    }

    func testMicrophoneChangeDropsDelayedAudioAndAcceptsTheNewSource() throws {
        let timeline = MixerTimeline(), manager = CaptureManager()
        let mixer = timeline.makeMixer(micDelayMs: 300)
        manager.onMicAudioBuffer = { mixer.appendMicAudio($0) }
        let oldSession = AVCaptureSession(), oldOutput = AVCaptureAudioDataOutput()
        let oldConnection = AVCaptureConnection(inputPorts: [], output: oldOutput)
        manager.attachMicrophoneSession(oldSession, deviceID: "old", output: oldOutput)
        let cleared = expectation(description: "Microphone detach flushes its input")
        manager.onMicAudioEnded = {
            mixer.clearMicInput()
            cleared.fulfill()
        }
        let tone = try tonePacket()
        mixer.mixOnce()
        manager.captureOutput(oldOutput, didOutput: tone, from: oldConnection)
        timeline.play(2, on: mixer)
        NotificationCenter.default.post(name: AVCaptureSession.didStopRunningNotification, object: oldSession)
        wait(for: [cleared], timeout: 2)
        let newOutput = AVCaptureAudioDataOutput()
        let newConnection = AVCaptureConnection(inputPorts: [], output: newOutput)
        manager.attachMicrophoneSession(AVCaptureSession(), deviceID: "new", output: newOutput)
        manager.captureOutput(oldOutput, didOutput: tone, from: oldConnection)
        timeline.play(18, on: mixer)
        XCTAssertEqual(timeline.audibleSlots, [])
        let freshSlot = timeline.count + 16
        manager.captureOutput(newOutput, didOutput: tone, from: newConnection)
        timeline.play(17, on: mixer)
        XCTAssertEqual(timeline.audibleSlots, [freshSlot])
    }

    func testReplacingScreenCaptureDropsQueuedDesktopAudio() throws {
        let timeline = MixerTimeline()
        let mixer = timeline.makeMixer()
        let tone = try tonePacket()
        mixer.appendSystemAudio(tone)
        mixer.clearSystemInput()
        mixer.mixOnce()
        timeline.play(2, on: mixer)
        XCTAssertEqual(timeline.audibleSlots, [])
        mixer.appendSystemAudio(tone)
        timeline.play(2, on: mixer)
        XCTAssertEqual(timeline.audibleSlots, [4])
    }

    @MainActor
    func testLivePreviewStartsActiveAndManualPauseTogglesCleanly() throws {
        let suite = "streamshadows.preview.live.\(UUID().uuidString)"
        let defaults = TestStorage.makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        final class DummyKeychain: StreamKeyStorage {
            func loadStreamKey(for platform: StreamingPlatform) -> String { "" }
            func saveStreamKey(_ key: String, for platform: StreamingPlatform) -> OSStatus { errSecSuccess }
        }
        let vm = StreamViewModel(defaults: defaults, keychain: DummyKeychain(), serverKeychain: TestKeys(), browserKeychain: TestWidgetStore())
        XCTAssertFalse(vm.isPreviewManuallyPaused)
        vm.togglePreviewPaused()
        XCTAssertTrue(vm.isPreviewManuallyPaused)
        vm.togglePreviewPaused()
        XCTAssertFalse(vm.isPreviewManuallyPaused)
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
