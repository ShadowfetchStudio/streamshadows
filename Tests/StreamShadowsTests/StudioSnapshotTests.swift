import AppKit
import CoreVideo
import os
import ImageIO
import Security
import SwiftUI
import UniformTypeIdentifiers
import XCTest
@testable import StreamShadows

/// Regenerate the README screenshots with UPDATE_STUDIO_IMAGES=1 swift test --filter StudioSnapshotTests.
final class StudioSnapshotTests: XCTestCase {
    @MainActor
    func testStudioAppearancePersistsAcrossLaunches() throws {
        let suite = "StreamShadowsAppearance-\(UUID())"
        let defaults = TestStorage.makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = StreamViewModel(defaults: defaults, keychain: SampleKeys(), serverKeychain: TestKeys(), browserKeychain: TestWidgetStore())
        XCTAssertEqual(first.studioAppearance, .system)
        XCTAssertNil(first.studioAppearance.colorScheme)
        first.studioAppearance = .dark
        XCTAssertEqual(first.studioAppearance.colorScheme, .dark)

        let second = StreamViewModel(defaults: defaults, keychain: SampleKeys(), serverKeychain: TestKeys(), browserKeychain: TestWidgetStore())
        XCTAssertEqual(second.studioAppearance, .dark)
        second.studioAppearance = .light
        XCTAssertEqual(second.studioAppearance.colorScheme, .light)
    }

    @MainActor
    func testEditsFromAdjacentDestinationControlsPreserveEachOther() throws {
        let suite = "StreamShadowsControls-\(UUID())"
        let defaults = TestStorage.makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = StreamViewModel(defaults: defaults, keychain: SampleKeys(), serverKeychain: TestKeys(), browserKeychain: TestWidgetStore())
        let card = DestinationsPanel(viewModel: model, revealedKeys: .constant([]))
        let original = try XCTUnwrap(model.destinations.first { $0.platform == .youtube })
        // SwiftUI can deliver a second field edit before the card has rendered again.
        let server = card.destinationBinding(original, \.ingestURL)
        let key = card.destinationBinding(original, \.streamKey)
        let enabled = card.destinationBinding(original, \.isEnabled)
        server.wrappedValue = "rtmps://example.invalid/studio"
        key.wrappedValue = "fixture-key"
        enabled.wrappedValue = true

        let updated = try XCTUnwrap(model.destinations.first { $0.platform == .youtube })
        XCTAssertEqual(updated.ingestURL, "rtmps://example.invalid/studio")
        XCTAssertEqual(updated.streamKey, "fixture-key")
        XCTAssertTrue(updated.isReadyToStream)
        XCTAssertEqual(server.wrappedValue, updated.ingestURL)
        XCTAssertEqual(key.wrappedValue, updated.streamKey)
    }

    @MainActor
    func testNoOutputAndRecoveryAfterAllDestinationsStop() throws {
        let suite = "StreamShadowsRoutes-\(UUID())"
        let defaults = TestStorage.makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = StreamViewModel(defaults: defaults, keychain: SampleKeys(), serverKeychain: TestKeys(), browserKeychain: TestWidgetStore())
        model.streamState = .starting
        model.routes = [.youtube: .connecting, .kick: .connecting]
        XCTAssertFalse(model.hasNoLiveOutput)
        model.routeChanged(.youtube, state: .disconnected)
        model.routeChanged(.kick, state: .stopped)
        XCTAssertTrue(model.hasNoLiveOutput)
        model.routeChanged(.youtube, state: .sending)
        XCTAssertFalse(model.hasNoLiveOutput)
        XCTAssertTrue(model.failedDestinations.isEmpty)
        XCTAssertNil(model.statusBanner)
        model.streamState = .live(startedAt: Date())
        model.routeChanged(.youtube, state: .retrying(1))
        XCTAssertTrue(model.hasNoLiveOutput)
        XCTAssertEqual(model.studioSubtitle, "No output")
        XCTAssertTrue(model.stopMessage.contains("No destination"))
        XCTAssertFalse(model.stopMessage.contains("stop sending to"))
        XCTAssertFalse(model.streamMenuTitle(showDuration: true).contains("Live"))
        model.routeChanged(.youtube, state: .disconnected)
        model.clearRoutes()
        XCTAssertNil(model.statusBanner)
        XCTAssertTrue(model.routes.isEmpty)
        XCTAssertFalse(model.hasNoLiveOutput)
    }

    @MainActor
    func testGenerateStudioScreenshots() async throws {
        let suite = "StreamShadowsSnapshots-\(UUID())"
        let defaults = TestStorage.makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = StreamViewModel(defaults: defaults, keychain: SampleKeys(), serverKeychain: TestKeys(), browserKeychain: TestWidgetStore())
        let display = DisplayOption(id: 1, name: "Game Display", width: 1920, height: 1080, isMain: true)
        model.displays = [display]
        model.selectedDisplayID = display.id
        model.hasScreenPermission = true
        model.hasMicPermission = true
        model.hasCameraPermission = true
        model.captured.displayID = display.id
        model.captured.hasScreenFrame = true
        model.microphones = [CaptureDeviceOption(id: "sample-mic", name: "Studio Microphone")]
        model.selectedMicID = model.microphones.first?.id
        model.cameras = [CaptureDeviceOption(id: "sample-camera", name: "Studio Camera")]
        model.selectedCameraID = model.cameras.first?.id
        model.detectedFFmpegPath = "/opt/homebrew/bin/ffmpeg"
        model.recordingDirectoryPath = "/Users/studio/Movies/StreamShadows"
        model.qualityPreset = .p1080_60
        model.addDestination(.kick)
        model.destinations = StreamingPlatform.allCases.map {
            StreamDestinationConfig(
                platform: $0,
                isEnabled: $0 == .youtube || $0 == .kick,
                streamKey: ($0 == .youtube || $0 == .kick) ? "example" : ""
            )
        }
        model.micAudioVolume = 0.86
        model.systemAudioVolume = 0.72
        model.meterDisplay.value = AudioLevels(systemPeak: 0.38, micPeak: 0.55, masterPeak: 0.63)
        model.previewDisplay.value = try mountainLakeFrame()
        let output = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("docs/images")
        if ProcessInfo.processInfo.environment["UPDATE_STUDIO_IMAGES"] == "1" {
            try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        }

        model.streamState = .live(startedAt: Date(timeIntervalSince1970: 0))
        model.routes = [.youtube: .sending, .kick: .sending]
        model.activeSceneID = "gameplay"
        model.latencyMode = .ultraLow
        model.elapsedTimeText = "00:12:48"
        model.telemetry.fps = "60"
        model.telemetry.bitrate = "6000 kbps"
        model.telemetry.speed = "1.00x"
        model.telemetry.framesSent = 46080
        model.telemetry.pipelineLatencyMs = 4.0
        model.telemetry.sendDelayMs = 118
        model.telemetry.liveBitrateKbps = 6000
        model.bitrateHistory = [
            5840, 5920, 6010, 5980, 6040, 5950, 6020, 6080, 5990, 6010,
            5960, 6050, 6010, 5990, 6030, 6000, 5980, 6020, 6040, 6000
        ]
        try await render(model, tab: .sources, appearance: .dark, size: CGSize(width: 1220, height: 780),
                         to: output.appendingPathComponent("studio-dark.png"))
        model.showsCommands = true
        try await render(model, tab: .sources, appearance: .light, size: CGSize(width: 1000, height: 680),
                         to: output.appendingPathComponent("studio-actions.png"))
        model.showsCommands = false
        model.isFocusPreview = true
        model.selectedGuides = [.thirds, .safeArea, .vertical]
        model.guidesVisible = true
        try await render(model, tab: .sources, appearance: .dark, size: CGSize(width: 1220, height: 780),
                         to: output.appendingPathComponent("studio-focus.png"))
        model.isFocusPreview = false
        model.guidesVisible = false
        model.mixerCollapsed = true
        model.micAudioMuted = true
        try await render(model, tab: .sources, appearance: .light, size: CGSize(width: 900, height: 640),
                         to: output.appendingPathComponent("studio-mixer.png"))
        model.micAudioMuted = false
        model.mixerCollapsed = false
        // A congested uplink: congestion control lowered the bitrate to keep the delay bounded.
        model.clearRoutes()
        let multipleDestinations = model.destinations
        model.destinations = multipleDestinations.map { destination in
            var updated = destination
            updated.isEnabled = destination.platform == .youtube
            return updated
        }
        model.recordTelemetry(model.telemetry, second: 0)
        model.telemetry.bitrate = "4180 kbps"
        model.telemetry.sendDelayMs = 286
        model.telemetry.liveBitrateKbps = 4200
        for second in 0..<60 {
            var stats = model.telemetry
            let burst = max(0, 1 - abs(Double(second - 42)) / 7)
            stats.sendPace = 1 + 0.12 * burst
            stats.socketBacklogMs = 30 + Double(second * 17 % 33) + 230 * burst
            stats.peakBacklogMs = (stats.socketBacklogMs ?? 0) + 14
            stats.networkJitterMs = 12
            model.recordTelemetry(stats, second: second)
        }
        model.bitrateHistory = [
            6010, 5980, 6040, 5950, 5210, 4620, 4210, 4180, 4230, 4190,
            4170, 4200, 4220, 4180, 4210, 4190, 4200, 4170, 4210, 4180
        ]
        try await render(model, tab: .output, appearance: .dark, size: CGSize(width: 1220, height: 780),
                         to: output.appendingPathComponent("studio-uplink-limited.png"))
        model.recordingState = .paused(accumulated: 42, fileURL: output.appendingPathComponent("sample.mp4"))
        model.recordingElapsedText = "00:00:42"
        model.recordingFileSizeText = "82 MB"
        model.telemetry.droppedFrames = 12
        try await render(model, tab: .output, appearance: .dark, size: CGSize(width: 900, height: 640),
                         to: output.appendingPathComponent("studio-compact.png"))
        model.recordingState = .idle
        model.streamState = .idle
        try await render(model, tab: .output, appearance: .dark, size: CGSize(width: 1220, height: 780),
                         to: output.appendingPathComponent("studio-output.png"))
        model.destinations = multipleDestinations
        try await render(model, tab: .destinations, appearance: .light, size: CGSize(width: 900, height: 640),
                         to: output.appendingPathComponent("studio-light.png"))
        model.streamState = .live(startedAt: Date(timeIntervalSince1970: 0))
        model.routeChanged(.youtube, state: .sending)
        model.routeChanged(.kick, state: .disconnected)
        try await render(model, tab: .destinations, appearance: .dark, size: CGSize(width: 1220, height: 780),
                         to: output.appendingPathComponent("studio-disconnected.png"))
        model.routeChanged(.kick, state: .stopped)
        model.routeChanged(.youtube, state: .disconnected)
        model.recordingState = .paused(accumulated: 42, fileURL: output.appendingPathComponent("sample.mp4"))
        model.recordingFileSizeText = "82 MB"
        let replay = ReplayBuffer(seconds: 60)
        replay.append(.fixture(timestamp: 0), preamble: Data([1]))
        replay.append(.fixture(timestamp: 28_000), preamble: Data([1]))
        model.replayBuffer = replay
        model.replayActive = true
        let scheduled = Date(timeIntervalSince1970: 1_799_942_400)
        model.schedule = RecordingSchedule(start: scheduled, end: scheduled.addingTimeInterval(3600))
        try await render(model, tab: .destinations, appearance: .dark, size: CGSize(width: 900, height: 640),
                         to: output.appendingPathComponent("studio-no-output.png"))
        model.clearRoutes()
        model.streamState = .reconnecting(attempt: 9, givesUpAt: nil)
        model.displays = [DisplayOption(id: 1, name: "Extended Display — Studio production monitor", width: 1920, height: 1080, isMain: true)]
        model.microphones = [CaptureDeviceOption(id: "sample-mic", name: "Studio Microphone with an extended input channel name")]
        model.audioDuckingAmount = 0.5
        model.meterDisplay.value = AudioLevels(systemPeak: 0.19, micPeak: 0.8, masterPeak: 0.84, isDucking: true)
        model.isPreviewManuallyPaused = true
        model.statusBanner = "Reconnecting to your destinations. You can still save a replay on this Mac."
        try await render(model, tab: .sources, appearance: .light, size: CGSize(width: 900, height: 640),
                         to: output.appendingPathComponent("studio-reconnecting.png"))
        model.statusBanner = nil
        model.isPreviewManuallyPaused = false
        model.displays = [display]
        model.microphones = [CaptureDeviceOption(id: "sample-mic", name: "Studio Microphone")]
        model.audioDuckingAmount = 0
        model.meterDisplay.value = AudioLevels(systemPeak: 0.38, micPeak: 0.55, masterPeak: 0.63)
        model.recordingState = .idle
        model.streamState = .idle
        model.statusBanner = nil
        model.studioTool = .recording
        try await render(model, tab: .output, appearance: .dark, size: StudioTools.size,
                         to: output.appendingPathComponent("studio-recording.png"))
        model.schedule = nil
        model.replayActive = false
        model.replayBuffer = nil
        model.studioTool = nil
        model.runQuickAction(.destination(.kick))
        try await render(model, tab: .destinations, appearance: .light, size: CGSize(width: 900, height: 640),
                         to: output.appendingPathComponent("studio-connection.png"))
        XCTAssertNil(model.destinationRequest)
        model.saveProfile(named: "Game night")
        model.qualityPreset = .vertical1080
        model.fillScreen = true
        model.destinations = multipleDestinations.map { destination in
            var updated = destination
            updated.isEnabled = destination.platform == .youtube
            return updated
        }
        model.saveProfile(named: "Vertical video")
        model.previewDisplay.value = try XCTUnwrap(mountainLakeFrame(portrait: true).cropping(to: CGRect(x: 438, y: 0, width: 405, height: 720)))
        try await render(model, tab: .output, appearance: .dark, size: CGSize(width: 1220, height: 780),
                         to: output.appendingPathComponent("studio-portrait.png"))
        let folder = TestStorage.root.appendingPathComponent(UUID().uuidString).appendingPathComponent("StreamShadows")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        for (index, name) in ["Game night.mov", "Replay_StreamShadows_2026-12-07_18-40-00-000.mp4",
                              "Studio rehearsal.mkv", ".streamshadows-\(UUID()).mp4"].enumerated() {
            let file = folder.appendingPathComponent(name)
            FileManager.default.createFile(atPath: file.path, contents: Data())
            let handle = try FileHandle(forWritingTo: file)
            try handle.truncate(atOffset: UInt64(4 + index) * 1_000_000)
            try handle.close()
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_796_687_400 - Double(index * 7200))],
                                                  ofItemAtPath: file.path)
        }
        let previousDirectory = model.recordingDirectoryPath
        model.recordingDirectoryPath = folder.path
        model.studioTool = .library
        try await render(model, tab: .output, appearance: .light, size: StudioTools.size,
                         to: output.appendingPathComponent("studio-library.png"))
        model.recordingDirectoryPath = previousDirectory

        model.studioTool = .profiles
        try await render(model, tab: .output, appearance: .light, size: StudioTools.size,
                         to: output.appendingPathComponent("studio-profiles.png"))
        model.previewDisplay.value = try mountainLakeFrame()
        model.destinations = multipleDestinations
        model.qualityPreset = .p1080_60
        model.fillScreen = false
        // The earlier window render installed a Settings scene callback. It
        // clears studioTool before an offscreen render can select its pane.
        model.openSettingsHandler = nil
        for tool in [StudioTool.preflight, .performance, .shortcuts, .workspace] {
            model.studioTool = tool
            XCTAssertEqual(model.studioTool, tool)
            let size = SettingsTab(tool: tool).map { CGSize(width: 560, height: $0 == .shortcuts ? 760 : 520) } ?? StudioTools.size
            try await render(model, tab: .sources, appearance: .dark, size: size,
                             to: output.appendingPathComponent("studio-\(tool.rawValue.lowercased()).png"))
        }
        model.studioTool = nil
        model.sourceMode = .screenWithCameraPiP
        model.activeSceneID = "gameplay_cam"
        model.pipShape = .circle
        model.captured.cameraID = model.selectedCameraID
        model.captured.hasCameraFrame = true
        model.previewDisplay.value = try await cameraSample()
        try await render(model, tab: .sources, appearance: .dark, size: CGSize(width: 1220, height: 836),
                         to: output.appendingPathComponent("studio-camera.png"))
        model.sourceMode = .screenOnly
        model.activeSceneID = "gameplay"
        model.pipShape = .rounded
        model.captured.cameraID = nil
        model.captured.hasCameraFrame = false
        model.screenTargetMode = .window
        model.windows = [
            WindowOption(id: 10, bundleIdentifier: "test.studio", processID: 999001, appName: "Mountain Lake",
                         title: "Early morning", width: 1920, height: 1080),
            WindowOption(id: 11, bundleIdentifier: "test.editor", processID: 999002, appName: "Editor",
                         title: "Session notes", width: 1280, height: 960, isOnScreen: false)
        ]
        model.selectWindow(10)
        model.captured.window = model.selectedWindow
        model.previewDisplay.value = try mountainLakeFrame()
        try await render(model, tab: .sources, appearance: .light, size: CGSize(width: 900, height: 640),
                         to: output.appendingPathComponent("studio-window.png"))
        model.screenTargetMode = .display
        model.selectWindow(nil)
        model.windows = []
        model.captured.window = nil
        model.previewDisplay.value = nil
        model.meterDisplay.value = AudioLevels()
        model.captured.hasScreenFrame = false
        model.displays = []
        model.selectedDisplayID = nil
        model.activeSceneID = nil
        model.hasScreenPermission = false
        model.hasMicPermission = false
        model.hasCameraPermission = false
        model.microphones = []
        model.destinations = StreamingPlatform.allCases.map { StreamDestinationConfig(platform: $0) }
        try await render(model, tab: .sources, appearance: .light, size: CGSize(width: 900, height: 640),
                         to: output.appendingPathComponent("studio-setup.png"))

        model.isPreviewManuallyPaused = true
        model.statusBanner = "Your previous display is unavailable. Check the new source before restarting."
        model.streamState = .error("The stream stopped sending frames. Confirm the server address and check connection settings before trying again.")
        model.recordingState = .error("The recording drive disconnected. Select the recording folder in Output and recover a copy from Library.")
        try await render(model, tab: .sources, appearance: .light, size: CGSize(width: 900, height: 640),
                         to: output.appendingPathComponent("studio-recovery.png"))
        model.isPreviewManuallyPaused = false
        model.dismissRecordingError()
        model.dismissStreamError()
        model.dismissStatusBanner()
        model.studioTool = .preflight
        try await render(model, tab: .sources, appearance: .light, size: StudioTools.size,
                         to: output.appendingPathComponent("studio-review.png"))
        model.studioTool = nil
        model.destinations = [.init(platform: .youtube, isEnabled: true)]
        model.destinationRequest = .youtube
        try await render(model, tab: .destinations, appearance: .dark, size: CGSize(width: 900, height: 640),
                         to: output.appendingPathComponent("studio-guided.png"))
        model.destinationRequest = nil
        model.destinations = StreamingPlatform.allCases.map { StreamDestinationConfig(platform: $0) }
        // Exercise the actual compositor on a synthetic title card, without device
        // discovery, Keychain reads, a broadcast or a recording.
        model.tryPracticeSlate()
        model.layers.insert(StudioLayer(kind: .text, content: "GAME NIGHT", width: 0.21, x: 0.5, y: 0.31, textStyle: .blue), at: 0)
        for _ in 0..<100 where model.layers.contains(where: { model.layerRenderer.imageSize(for: $0.id) == nil }) {
            try await Task.sleep(for: .milliseconds(20))
        }
        model.startMediaPipeline()
        for _ in 0..<100 where model.previewDisplay.value == nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertNotNil(model.previewDisplay.value)
        try await render(model, tab: .sources, appearance: .dark, size: CGSize(width: 1220, height: 780),
                         to: output.appendingPathComponent("studio-slate.png"))
        model.studioTool = .scenes
        try await render(model, tab: .sources, appearance: .dark, size: StudioTools.size,
                         to: output.appendingPathComponent("studio-scenes.png"))
        await model.shutdown()
    }

    @MainActor
    private func render(_ model: StreamViewModel, tab: InspectorTab, appearance: ColorScheme,
                        size: CGSize, to url: URL) async throws {
        _ = NSApplication.shared
        let bounds = CGRect(origin: .zero, size: size)
        model.inspectorTab = tab
        let root: AnyView
        if let tool = model.studioTool, let settings = SettingsTab(tool: tool) {
            root = AnyView(SettingsPane(model: model, tab: settings))
        } else if model.studioTool != nil {
            root = AnyView(StudioTools(model: model))
        } else {
            root = AnyView(ContentView(viewModel: model))
        }
        let content = root
            .frame(width: size.width, height: size.height)
            .environment(\.colorScheme, appearance)
            .environment(\.controlActiveState, .key)
        let hosting = NSHostingView(rootView: content)
        let window = NSWindow(contentRect: bounds, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: appearance == .dark ? .darkAqua : .aqua)
        window.contentView = hosting
        defer {
            window.contentView = nil
            window.close()
        }
        hosting.frame = bounds
        hosting.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(200))
        hosting.displayIfNeeded()
        let bitmap = try XCTUnwrap(hosting.bitmapImageRepForCachingDisplay(in: bounds))
        hosting.cacheDisplay(in: bounds, to: bitmap)
        let image = try XCTUnwrap(bitmap.cgImage)
        if ProcessInfo.processInfo.environment["UPDATE_STUDIO_IMAGES"] != "1" {
            let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil), url.lastPathComponent)
            let expected = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
            try compare(image, with: expected, size: size, title: url.lastPathComponent)
            return
        }
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        let filters = IMAGEIO_PNG_FILTER_NONE | IMAGEIO_PNG_FILTER_SUB | IMAGEIO_PNG_FILTER_UP
            | IMAGEIO_PNG_FILTER_AVG | IMAGEIO_PNG_FILTER_PAETH
        let settings = [kCGImagePropertyPNGDictionary: [kCGImagePropertyPNGCompressionFilter: filters]]
        CGImageDestinationAddImage(destination, image, settings as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination), "Could not save \(url.lastPathComponent)")
    }

    // Normalize backing scale and compare local contrast as well as whole-window
    // drift. Subsampling tolerates font antialiasing and minor OS glyph changes.
    private func compare(_ actual: CGImage, with expected: CGImage, size: CGSize, title: String) throws {
        let width = Int(size.width / 3), height = Int(size.height / 3)
        func rgb(_ image: CGImage) throws -> [UInt8] {
            let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return Array(UnsafeBufferPointer(start: try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self),
                                             count: width * height * 4))
        }
        let a = try rgb(actual), b = try rgb(expected)
        var changed = 0, worst = 0.0
        for row in 0..<4 {
            for column in 0..<4 {
                var local = 0, total = 0
                for y in (row * height / 4)..<((row + 1) * height / 4) {
                    for x in (column * width / 4)..<((column + 1) * width / 4) {
                        let i = (y * width + x) * 4
                        if (0..<3).contains(where: { abs(Int(a[i+$0]) - Int(b[i+$0])) > 36 }) { local += 1 }
                        total += 1
                    }
                }
                changed += local
                worst = max(worst, Double(local) / Double(total))
            }
        }
        XCTAssertLessThan(Double(changed) / Double(width * height), 0.022, "\(title) changed substantially")
        XCTAssertLessThan(worst, 0.13, "\(title) has a changed region")
    }

    private struct SampleKeys: StreamKeyStorage {
        func loadStreamKey(for platform: StreamingPlatform) -> String { "" }
        func saveStreamKey(_ key: String, for platform: StreamingPlatform) -> OSStatus { errSecSuccess }
    }

    /// A deterministic, original sample frame; it has no dependency on a game, device or media library.
    @MainActor
    private func cameraSample() async throws -> CGImage {
        func buffer(_ image: CGImage, avatar: Bool) throws -> CVPixelBuffer {
            var result: CVPixelBuffer?
            let width = image.width, height = image.height
            XCTAssertEqual(CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, nil, &result), kCVReturnSuccess)
            let pixel = try XCTUnwrap(result)
            CVPixelBufferLockBaseAddress(pixel, [])
            defer { CVPixelBufferUnlockBaseAddress(pixel, []) }
            let context = try XCTUnwrap(CGContext(data: CVPixelBufferGetBaseAddress(pixel), width: width, height: height,
                                                  bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(pixel),
                                                  space: CGColorSpaceCreateDeviceRGB(),
                                                  bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue))
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            if avatar {
                context.scaleBy(x: CGFloat(width), y: CGFloat(height))
                context.setFillColor(gray: 1, alpha: 0.86)
                context.fillEllipse(in: CGRect(x: 0.335, y: 0.47, width: 0.33, height: 0.33))
                context.fillEllipse(in: CGRect(x: 0.125, y: -0.23, width: 0.75, height: 0.64))
            }
            return pixel
        }
        let compositor = FrameCompositor()
        let frame = OSAllocatedUnfairLock(initialState: CGImage?.none)
        var config = CompositorConfig()
        config.mode = .screenWithCameraPiP
        config.pipShape = .circle
        compositor.updateConfig(config)
        compositor.updateScreenFrame(try buffer(mountainLakeFrame(), avatar: false))
        compositor.updateCameraFrame(try buffer(XCTUnwrap(SlateBackground.dusk.image), avatar: true))
        compositor.onPreviewFrame = { image in frame.withLock { $0 = image } }
        compositor.start()
        defer { compositor.stop() }
        for _ in 0..<100 where frame.withLock({ $0 == nil }) {
            try await Task.sleep(for: .milliseconds(20))
        }
        return try XCTUnwrap(frame.withLock { $0 })
    }

    private func mountainLakeFrame(portrait: Bool = false) throws -> CGImage {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = try XCTUnwrap(CGContext(data: nil, width: 1280, height: 720, bitsPerComponent: 8,
                                          bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        func color(_ rgb: UInt32) -> CGColor {
            CGColor(srgbRed: CGFloat(rgb >> 16 & 255) / 255,
                    green: CGFloat(rgb >> 8 & 255) / 255,
                    blue: CGFloat(rgb & 255) / 255, alpha: 1)
        }
        func gradient(_ top: UInt32, _ bottom: UInt32, from: CGFloat, to: CGFloat) {
            let fill = CGGradient(colorsSpace: space, colors: [color(top), color(bottom)] as CFArray, locations: nil)!
            ctx.drawLinearGradient(fill, start: CGPoint(x: 0, y: from), end: CGPoint(x: 0, y: to),
                                   options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        }
        func polygon(_ points: [CGPoint], _ fill: UInt32) {
            ctx.setFillColor(color(fill))
            ctx.beginPath()
            ctx.addLines(between: points)
            ctx.closePath()
            ctx.fillPath()
        }
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
        var seed: UInt64 = 295
        func unit() -> CGFloat {
            seed = seed &* 6364136223846793005 &+ 1
            return CGFloat(seed >> 40) / 16777216
        }
        gradient(0x294961, 0xFFC293, from: 720, to: 337)
        // Wisps catch the last light over the alpine ridgeline.
        for _ in 0..<24 {
            let x = unit() * 1280
            let y = 455 + unit() * 165
            let width = 20 + unit() * 95
            ctx.setFillColor(color(0xF7CFB2).copy(alpha: 0.03 + unit() * 0.10)!)
            ctx.fillEllipse(in: CGRect(x: x, y: y, width: width, height: 1 + unit() * 2))
        }
        ctx.setFillColor(color(0xFFDCAC))
        ctx.fillEllipse(in: CGRect(x: portrait ? 652 : 832, y: 410, width: 106, height: 106))

        // Silhouettes descend toward the right-hand gap in the valley.
        func ridge(_ heights: [CGFloat], jaggedness: CGFloat, fill: UInt32) {
            var path = [point(0, 0)]
            let step = 1280 / CGFloat(heights.count - 1)
            for (index, height) in heights.dropLast().enumerated() {
                for segment in 0..<12 {
                    let t = CGFloat(segment) / 12
                    path.append(point(step * (CGFloat(index) + t),
                                      height * (1 - t) + heights[index + 1] * t + unit() * jaggedness))
                }
            }
            path += [point(1280, heights.last!), point(1280, 0)]
            polygon(path, fill)
        }
        ridge([391, 420, 396, 460, 428, 436, 389, 418, 383, 409, 372, 410, 401], jaggedness: 8, fill: 0xBD9898)
        ridge([419, 462, 438, 510, 448, 423, 444, 378, 349, 371, 385, 352, 386], jaggedness: 15, fill: 0x8C808F)
        ridge([460, 490, 450, 418, 391, 374, 388, 340, 317, 323, 364, 384, 406], jaggedness: 10, fill: 0x566977)
        ridge([397, 369, 352, 372, 331, 315, 333, 295, 301, 314, 333, 351, 392], jaggedness: 10, fill: 0x344F5A)
        ctx.saveGState()
        ctx.clip(to: CGRect(x: 0, y: 0, width: 1280, height: 280))
        gradient(0xA3948F, 0x355461, from: 280, to: 0)
        ctx.restoreGState()
        // Low-angle highlights soften and lengthen toward the near shore.
        for _ in 0..<430 {
            let y = 20 + unit() * 258
            let distance = 1 - y / 280
            let x = 915 + (unit() - 0.5) * (330 + distance * 530)
            ctx.setFillColor(color(0xECC5A6).copy(alpha: 0.12 + unit() * 0.26)!)
            ctx.fill(CGRect(x: x, y: y, width: 2 + unit() * (6 + distance * 30), height: 0.5 + distance))
        }

        func pine(x: CGFloat, y: CGFloat, height: CGFloat, fill: UInt32) {
            let width = height * 0.19
            ctx.setFillColor(color(fill))
            ctx.fill(CGRect(x: x - height * 0.012, y: y, width: height * 0.024, height: height * 0.6))
            for level in 0..<4 {
                let base = y + height * (0.09 + 0.17 * CGFloat(level))
                let spread = width * (1 - 0.19 * CGFloat(level))
                polygon([point(x - spread, base), point(x, base + height * (0.52 - 0.07 * CGFloat(level))),
                         point(x + spread, base)], fill)
            }
        }
        func bank(_ anchor: CGFloat, _ extent: CGFloat, _ low: CGFloat, _ high: CGFloat, _ fill: UInt32) {
            var outline = [point(anchor, low)]
            for index in 0...100 {
                let t = CGFloat(index) / 100
                let x = anchor + extent * t
                let y = low + pow(t, 1.45) * (high - low)
                outline.append(point(x, y))
                pine(x: x, y: y - 3, height: 4 + (14 + 63 * t) * (0.3 + unit()), fill: fill)
            }
            for index in (1...75).reversed() {
                let t = CGFloat(index) / 75
                let shore = low - (high - low) * (0.6 * t + 0.28 * t * t)
                let bends = sin(t * 9.5) * sin(t * .pi) * min(18, (high - low) * 0.15)
                outline.append(point(anchor + extent * t, shore + bends + unit() * t * 1.6))
            }
            polygon(outline, fill)
        }
        bank(630, -630, 273, 366, 0x294650)
        bank(910, 370, 275, 313, 0x3E555E)
        // A fire lookout makes the foreground readable at thumbnail size.
        let tower = color(0x1C353E)
        ctx.setStrokeColor(tower)
        ctx.setLineWidth(3)
        for (a, b) in [(point(282, 308), point(289, 363)), (point(312, 308), point(307, 363)),
                       (point(284, 319), point(307, 350)), (point(312, 319), point(288, 350))] {
            ctx.strokeLineSegments(between: [a, b])
        }
        ctx.setFillColor(tower)
        ctx.fill(CGRect(x: 283, y: 359, width: 30, height: 17))
        ctx.setFillColor(color(0xF6C799))
        ctx.fill(CGRect(x: 287, y: 365, width: 7, height: 6))
        ctx.fill(CGRect(x: 296, y: 365, width: 8, height: 6))
        polygon([point(278, 376), point(298, 386), point(318, 376)], 0x1C353E)
        bank(485, -485, 133, 272, 0x193740)
        bank(1035, 245, 82, 207, 0x23414A)
        bank(188, -188, 46, 141, 0x112932)
        pine(x: 58, y: 132, height: 216, fill: 0x112932)
        pine(x: 1174, y: 102, height: 135, fill: 0x1C353E)
        // A quiet navigation compass identifies the image as a game feed.
        ctx.setStrokeColor(color(0xFFF3DB).copy(alpha: 0.82)!)
        ctx.setLineWidth(1.5)
        for index in -6...6 where index != 0 {
            let x = 640 + CGFloat(index) * 16
            let height: CGFloat = index.isMultiple(of: 3) ? 8 : 4
            ctx.strokeLineSegments(between: [point(x, 681), point(x, 681 - height)])
        }
        polygon([point(635, 681), point(645, 681), point(640, 674)], 0xFFF3DB)
        return try XCTUnwrap(ctx.makeImage())
    }
}
