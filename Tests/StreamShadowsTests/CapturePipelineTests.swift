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

    func testMixerDiscontinuitySkipsExpiredSpeechAndAcceptsFreshInput() throws {
        for callbacksResumed in [false, true] {
            let mixer = AudioMixer()
            var settings = AudioMixerSettings()
            settings.isStreaming = true
            mixer.updateSettings(settings)
            let audible = Counts(), packets = Counts()
            mixer.onMixedPCMFrame = { data in
                if data.contains(where: { $0 != 0 }) { audible.increment() }
                packets.increment()
            }
            let speech = try tonePacket()
            let silence = try tonePacket(amplitude: 0)
            // A busy mix queue misses 240 ms while the capture callback continues feeding it.
            for _ in 0..<10 { mixer.appendMicAudio(speech) }
            mixer.appendMicAudio(silence)
            Thread.sleep(forTimeInterval: 0.24)
            if callbacksResumed { mixer.appendMicAudio(silence) }
            mixer.start()
            defer { mixer.stop() }
            XCTAssertTrue(eventually { packets.value >= 2 })
            XCTAssertEqual(audible.value, 0, "Expired samples were played with current timestamps")
            mixer.appendMicAudio(speech)
            XCTAssertTrue(eventually { audible.value > 0 })
        }
    }

    // The serial mixer callback owns these fields until it signals completion at slot five.
    private final class RecoveryWindow: @unchecked Sendable {
        let tone: CMSampleBuffer
        let complete = DispatchSemaphore(value: 0)
        private(set) var heardSlot: Int?
        private(set) var latencyMs = 0.0
        private(set) var longestGapMs = 0.0
        private var slot = 0
        private var injectedAt: UInt64 = 0
        private var previous: UInt64 = 0

        init(tone: CMSampleBuffer) { self.tone = tone }

        func observe(_ pcm: Data, append: (CMSampleBuffer) -> Void) {
            guard slot < 5 else { return }
            slot += 1
            let now = DispatchTime.now().uptimeNanoseconds
            if slot == 1 {
                // Insert the real capture packet while the mixer is between recovery chunks.
                // Doing this inline avoids pausing the mix queue for a second thread.
                injectedAt = now
                append(tone)
            } else {
                longestGapMs = max(longestGapMs, Double(now - previous) / 1e6)
                if heardSlot == nil && pcm.contains(where: { $0 != 0 }) {
                    heardSlot = slot
                    latencyMs = Double(now - injectedAt) / 1e6
                }
            }
            previous = now
            if slot == 5 { complete.signal() }
        }
    }

    func testInputArrivingBetweenRecoveryChunksDoesNotRepeatTheStall() throws {
        let silence = try tonePacket(amplitude: 0), tone = try tonePacket()
        for microphone in [false, true] {
            let source = microphone ? "mic" : "desktop"
            for stallMs in [240, 400] {
                for attempt in 1...4 {
                    let mixer = AudioMixer()
                    var settings = AudioMixerSettings()
                    settings.isStreaming = true
                    mixer.updateSettings(settings)
                    let window = RecoveryWindow(tone: tone)
                    mixer.onMixedPCMFrame = { [weak mixer] pcm in
                        guard let mixer else { return }
                        window.observe(pcm) { packet in
                            if microphone { mixer.appendMicAudio(packet) } else { mixer.appendSystemAudio(packet) }
                        }
                    }
                    if microphone { mixer.appendMicAudio(silence) } else { mixer.appendSystemAudio(silence) }
                    Thread.sleep(forTimeInterval: Double(stallMs) / 1_000)
                    mixer.start()
                    defer { mixer.stop() }
                    guard window.complete.wait(timeout: .now() + 5) == .success else {
                        return XCTFail("Mixer did not emit five slots for \(source), stall \(stallMs) ms")
                    }
                    if let slot = window.heardSlot {
                        XCTAssertLessThanOrEqual(slot, 5)
                        print(String(format: "RECOVERED_INPUT source=%@ stall_ms=%d slot=%d latency_ms=%.2f",
                                     source, stallMs, slot, window.latencyMs))
                        break
                    }
                    // A second stall of three chunk periods can legitimately expire this
                    // one-packet tone. Only repeat if callback timestamps show that happened.
                    if window.longestGapMs >= 60 && attempt < 4 {
                        print("RECOVERY_SECOND_STALL source=\(source) gap_ms=\(window.longestGapMs)")
                        continue
                    }
                    XCTFail("Fresh \(source) audio missing in first five slots after \(stallMs) ms recovery; longest callback gap \(window.longestGapMs) ms")
                    break
                }
            }
        }
    }

    func testMixerStallPreservesFutureMicrophoneDelayAndFreshDesktopInput() throws {
        let mixer = AudioMixer()
        var settings = AudioMixerSettings()
        settings.isStreaming = true
        settings.micDelayMs = 300
        mixer.updateSettings(settings)
        let waitForCapture = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        let packets = Counts(), heard = Counts()
        mixer.onMixedPCMFrame = { data in
            packets.increment()
            if data.contains(where: { $0 != 0 }) { heard.increment() }
            if packets.value == 2 || packets.value == 3 {
                waitForCapture.signal()
                _ = release.wait(timeout: .now() + 2)
            }
        }
        let tone = try tonePacket()
        mixer.start()
        defer { release.signal(); mixer.stop() }
        XCTAssertEqual(waitForCapture.wait(timeout: .now() + 2), .success)
        mixer.appendMicAudio(tone)
        release.signal()
        // The microphone sample is now in its 300 ms delay line. A missed 100 ms of
        // mixer deadlines must preserve its future playout and the newly arrived desktop packet.
        XCTAssertEqual(waitForCapture.wait(timeout: .now() + 2), .success)
        Thread.sleep(forTimeInterval: 0.10)
        mixer.appendSystemAudio(tone)
        release.signal()
        XCTAssertTrue(eventually { heard.value >= 2 }, "Expected the fresh desktop packet and the delayed microphone packet")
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

    @MainActor
    func testLivePreviewStartsActiveAndManualPauseTogglesCleanly() throws {
        let suite = "streamshadows.preview.live.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        final class DummyKeychain: StreamKeyStorage {
            func loadStreamKey(for platform: StreamingPlatform) -> String { "" }
            func saveStreamKey(_ key: String, for platform: StreamingPlatform) -> OSStatus { errSecSuccess }
        }
        let vm = StreamViewModel(defaults: defaults, keychain: DummyKeychain())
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
