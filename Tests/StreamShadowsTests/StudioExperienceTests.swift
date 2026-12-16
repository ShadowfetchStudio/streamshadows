import AppKit
import ImageIO
import Security
import SwiftUI
import XCTest
@testable import StreamShadows

final class StudioExperienceTests: XCTestCase {
    func testOnlySuccessfulRescanCanClearLibraryScanError() {
        XCTAssertFalse(LibraryIssue.scan("Access denied").canDismiss)
        XCTAssertTrue(LibraryIssue.action("Rename failed").canDismiss)
    }

    private struct EmptyKeys: StreamKeyStorage, WidgetAddressStorage {
        func loadStreamKey(for platform: StreamingPlatform) -> String { "" }
        func saveStreamKey(_ key: String, for platform: StreamingPlatform) -> OSStatus { errSecSuccess }
        func load(account: String) -> String { "" }
        func save(_ key: String, account: String) -> OSStatus { errSecSuccess }
        func delete(account: String) -> OSStatus { errSecSuccess }
    }

    @MainActor
    private func studio(_ defaults: UserDefaults) -> StreamViewModel {
        StreamViewModel(defaults: defaults, keychain: EmptyKeys(), serverKeychain: EmptyKeys(), browserKeychain: EmptyKeys())
    }

    @MainActor
    func testFocusRestoresLayoutAndGuidesPersistInLocalSettings() throws {
        let suite = "Studio-Layout-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = studio(defaults)
        XCTAssertTrue(model.inspectorVisible)
        XCTAssertTrue(model.visibleGuides.isEmpty)
        model.runQuickAction(.guide(.safeArea))
        model.toggleGuide(.thirds)
        XCTAssertEqual(model.visibleGuides, [.safeArea, .thirds])
        model.runQuickAction(.guides)
        XCTAssertTrue(model.visibleGuides.isEmpty)
        model.runQuickAction(.guides)
        model.toggleGuide(.safeArea)
        model.toggleGuide(.thirds)
        XCTAssertTrue(model.visibleGuides.isEmpty)
        model.guidesVisible = true
        XCTAssertEqual(model.visibleGuides, [.thirds])
        model.toggleGuide(.vertical)
        model.toggleMixer()
        model.toggleInspector()
        model.runQuickAction(.focus)
        XCTAssertTrue(model.isFocusPreview)
        let restored = studio(defaults)
        XCTAssertTrue(restored.mixerCollapsed)
        XCTAssertFalse(restored.inspectorVisible)
        XCTAssertFalse(restored.isFocusPreview)
        XCTAssertEqual(restored.visibleGuides, [.vertical, .thirds])
        restored.isFocusPreview = true
        restored.runQuickAction(.output(.engine))
        XCTAssertTrue(restored.inspectorVisible)
        XCTAssertEqual(restored.inspectorTab, .output)
        XCTAssertEqual(restored.outputSection, .engine)
        restored.runQuickAction(.resetLayout)
        XCTAssertFalse(restored.mixerCollapsed)
        XCTAssertEqual(restored.inspectorTab, .sources)
        XCTAssertFalse(restored.guidesVisible)
        XCTAssertFalse(restored.isEncodingActive)
    }

    func testPreviewOverlaysRespectLetterboxAndPortraitPadding() {
        let bounds = CGRect(x: 10, y: 20, width: 640, height: 640)
        let landscape = PreviewGuide.fittedRect(image: CGSize(width: 1920, height: 1080), in: bounds)
        XCTAssertEqual(landscape, CGRect(x: 10, y: 160, width: 640, height: 360))
        let portrait = PreviewGuide.fittedRect(image: CGSize(width: 9, height: 16), in: landscape)
        XCTAssertEqual(portrait, CGRect(x: 228.75, y: 160, width: 202.5, height: 360))
        XCTAssertEqual(PreviewGuide.fittedRect(image: .zero, in: bounds), .zero)
        XCTAssertEqual(PreviewGuide.fittedRect(image: CGSize(width: 9, height: 16), in: .zero), .zero)
    }

    func testPreviewPNGContainsOnlyTheCapturedPixels() throws {
        let url = TestStorage.root.appendingPathComponent("\(UUID()).png")
        defer { try? FileManager.default.removeItem(at: url) }
        let context = try XCTUnwrap(CGContext(data: nil, width: 160, height: 90, bitsPerComponent: 8, bytesPerRow: 640,
                                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 160, height: 90))
        let frame = try XCTUnwrap(context.makeImage())
        try PreviewExporter.write(frame, to: url)
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        let restored = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertEqual(restored.width, 160)
        XCTAssertEqual(restored.height, 90)
        context.clear(CGRect(x: 0, y: 0, width: 160, height: 90))
        context.draw(restored, in: CGRect(x: 0, y: 0, width: 160, height: 90))
        let pixels = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        XCTAssertTrue((0..<(160 * 90)).allSatisfy { i in
            pixels[i * 4] == 255 && pixels[i * 4 + 1] == 0 && pixels[i * 4 + 2] == 0
        })
        XCTAssertThrowsError(try PreviewExporter.write(frame, to: url.appendingPathExtension("mov")))
    }

    @MainActor
    func testPracticeSlateRequiresNoCaptureAndDoesNotLoadCustomLayers() throws {
        let suite = "Studio-Practice-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = studio(defaults)
        let old = try XCTUnwrap(model.scenes.firstIndex { $0.id == "starting" })
        model.scenes[old].layers = [StudioLayer(kind: .browser, content: "")]
        model.scenes[old].micAudioMuted = false
        model.streamState = .starting
        model.isPreviewManuallyPaused = true
        model.tryPracticeSlate()
        XCTAssertTrue(model.isPreviewManuallyPaused)
        XCTAssertNil(model.activeSceneID)
        model.streamState = .idle
        model.tryPracticeSlate()
        XCTAssertFalse(model.isPreviewManuallyPaused)
        XCTAssertNotEqual(model.activeSceneID, "starting")
        XCTAssertEqual(model.layers.map(\.kind), [.text])
        XCTAssertEqual(model.layers.first?.content, "Starting Soon")
        XCTAssertTrue(model.systemAudioMuted && model.micAudioMuted)
        XCTAssertFalse(model.isEncodingActive || model.hasCameraPermission || model.hasScreenPermission)
        XCTAssertNil(model.captureSetupIssue)
        XCTAssertFalse(model.hasSceneEdits)
    }

    @MainActor
    func testStudioNoticesKeepErrorsVisibleAndIgnoreStaleDismissals() throws {
        let suite = "Studio-Notices-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = studio(defaults)
        model.statusBanner = "Settings saved."
        model.recordingState = .error("The recording drive is full.")
        model.streamState = .error("Connection interrupted.")
        XCTAssertEqual(model.studioNotices.map(\.id), [.stream, .recording, .update])
        let old = try XCTUnwrap(model.studioNotices.first)
        model.streamState = .error("The destination is offline.")
        model.dismiss(old)
        XCTAssertEqual(model.studioNotices.first?.message, "The destination is offline.")
        model.dismiss(model.studioNotices[1])
        XCTAssertEqual(model.studioNotices.map(\.id), [.stream, .update])
        for notice in model.studioNotices { model.dismiss(notice) }
        XCTAssertTrue(model.studioNotices.isEmpty)
        XCTAssertEqual(model.streamState, .idle)
        XCTAssertEqual(model.recordingState, .idle)
    }

    @MainActor
    func testSceneOrderKeepsBindingsAcrossCopiesRemovalAndRelaunch() throws {
        let suite = "Studio-Order-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = studio(defaults)
        model.applyScene(at: 0)
        model.saveProfile(named: "Live")
        model.duplicateScene("gameplay")
        let copy = model.scenes[1]
        XCTAssertNotEqual(copy.id, "gameplay")
        XCTAssertEqual(model.activeSceneID, "gameplay")
        model.renameScene(copy.id, to: "  Café  ")
        model.moveScene(copy.id, by: -1)
        model.moveScene(copy.id, by: -1)
        XCTAssertEqual(model.scenes.first?.name, "Café")
        model.applyScene(at: 0)
        XCTAssertEqual(model.previousSceneID, "gameplay")
        model.micAudioMuted.toggle()
        XCTAssertTrue(model.hasSceneEdits)
        model.saveCurrentLayoutToScene(copy.id)
        let reopened = studio(defaults)
        XCTAssertEqual(reopened.scenes.first?.id, copy.id)
        XCTAssertEqual(reopened.activeSceneID, copy.id)
        XCTAssertTrue(reopened.micAudioMuted)
        XCTAssertFalse(reopened.hasSceneEdits)
        let profile = try XCTUnwrap(reopened.profiles.first)
        XCTAssertEqual(profile.sceneID, "gameplay")
        reopened.applyProfile(profile)
        XCTAssertEqual(reopened.activeSceneID, "gameplay")
        reopened.removeScene("gameplay")
        XCTAssertNil(reopened.profiles.first?.sceneID)
        XCTAssertNil(reopened.activeSceneID)
        for scene in reopened.scenes { reopened.removeScene(scene.id) }
        XCTAssertEqual(reopened.scenes.count, 1)
    }

    @MainActor
    func testQuickActionsFindScenesAndToolsWithoutIndexingSecretsOrStartingOutput() throws {
        let suite = "Studio-Search-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = studio(defaults)
        model.destinations = [.init(platform: .youtube, isEnabled: true, streamKey: "private-fixture")]
        model.layers = [StudioLayer(kind: .text, content: "private-fixture")]
        model.renameScene("gameplay", to: "Café")
        let list = model.quickActions
        XCTAssertEqual(Set(list.map(\.id)).count, list.count)
        XCTAssertEqual(QuickAction.matches(" scene   CAFE ", in: list).first?.id, .scene("gameplay"))
        XCTAssertEqual(QuickAction.matches("test encoder", in: list).first?.id, .tool(.preflight))
        XCTAssertEqual(QuickAction.matches("ffmpeg", in: list).first?.id, .output(.engine))
        XCTAssertTrue(QuickAction.matches("private-fixture", in: list).isEmpty)
        model.showsCommands = true
        model.runQuickAction(try XCTUnwrap(QuickAction.matches("go live", in: list).first).id)
        XCTAssertEqual(model.studioTool, .preflight)
        XCTAssertFalse(model.showsCommands)
        XCTAssertFalse(model.isEncodingActive)
        model.studioTool = nil
        model.removeScene("gameplay")
        model.runQuickAction(.scene("gameplay"))
        XCTAssertNil(model.activeSceneID)
    }

    @MainActor
    func testDestinationSearchFindsExactPlatformsWithoutSilentlyEnablingThem() throws {
        let suite = "Studio-Platform-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = studio(defaults)
        let commands = model.quickActions
        for platform in StreamingPlatform.allCases {
            XCTAssertEqual(QuickAction.matches(platform.displayName, in: commands).first?.id, .destination(platform))
            XCTAssertEqual(QuickAction.matches(platform.rawValue, in: commands).first?.id, .destination(platform))
        }
        XCTAssertTrue(model.addablePlatforms.contains(.kick))
        model.isFocusPreview = true
        model.runQuickAction(.destination(.kick))
        model.runQuickAction(.destination(.kick))
        XCTAssertEqual(model.destinationRequest, .kick)
        XCTAssertEqual(model.inspectorTab, .destinations)
        XCTAssertTrue(model.inspectorVisible)
        XCTAssertEqual(model.visiblePlatforms.filter { $0 == .kick }.count, 1)
        XCTAssertTrue(model.readyDestinations.isEmpty)
        XCTAssertFalse(try XCTUnwrap(model.visibleDestinations.first { $0.platform == .kick }).isEnabled)
        model.streamState = .starting
        let locked = model.quickActions
        XCTAssertEqual(QuickAction.matches("kick", in: locked).first?.id, .inspector(.destinations))
        XCTAssertFalse(locked.contains { if case .destination = $0.id { true } else { false } })
        model.runQuickAction(.destination(.instagram))
        XCTAssertFalse(model.visiblePlatforms.contains(.instagram))
        XCTAssertEqual(model.destinationRequest, .kick)
    }

    @MainActor
    func testOrientationRemembersBothPresetsAndLocksDuringOutput() throws {
        let suite = "Studio-Orientation-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = studio(defaults)
        model.qualityPreset = .p1440_60
        model.selectOrientation(portrait: true)
        XCTAssertEqual(model.qualityPreset, .vertical1080_60)
        model.qualityPreset = .vertical720
        model.selectOrientation(portrait: false)
        XCTAssertEqual(model.qualityPreset, .p1440_60)
        model.qualityPreset = .p720_60
        model.selectOrientation(portrait: true)
        XCTAssertEqual(model.qualityPreset, .vertical720)
        model.replayActive = true
        model.selectOrientation(portrait: false)
        XCTAssertEqual(model.qualityPreset, .vertical720)
        model.replayActive = false
        model.streamState = .starting
        model.selectOrientation(portrait: false)
        XCTAssertEqual(model.qualityPreset, .vertical720)
        model.streamState = .idle
        model.selectOrientation(portrait: false)
        XCTAssertEqual(model.qualityPreset, .p720_60)
        XCTAssertEqual(studio(defaults).qualityPreset, .p720_60)
    }

    @MainActor
    func testCommandFieldHandlesArrowReturnFilterAndEscape() async throws {
        _ = NSApplication.shared
        let suite = "Studio-Keyboard-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = studio(defaults)
        let frame = CGRect(x: 0, y: 0, width: 900, height: 640)
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.contentView = nil; window.close() }

        func searchField(_ view: NSView) -> NSTextField? {
            if let field = view as? NSTextField, field.isEditable { return field }
            return view.subviews.lazy.compactMap(searchField).first
        }

        func open() async throws -> NSTextView {
            model.showsCommands = true
            let host = NSHostingView(rootView: QuickActionsPanel(model: model).frame(width: frame.width, height: frame.height))
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(100))
            let field = try XCTUnwrap(searchField(host))
            XCTAssertTrue(window.makeFirstResponder(field))
            return try XCTUnwrap(field.currentEditor() as? NSTextView)
        }

        let editor = try await open()
        editor.doCommand(by: #selector(NSResponder.moveDown(_:)))
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(model.studioTool, .performance)
        XCTAssertFalse(model.showsCommands)
        model.studioTool = nil

        let search = try await open()
        search.insertText("no such command", replacementRange: NSRange(location: 0, length: 0))
        search.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        XCTAssertNil(model.studioTool)
        XCTAssertTrue(model.showsCommands)
        search.insertText("folder", replacementRange: NSRange(location: 0, length: search.string.utf16.count))
        search.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(model.outputSection, .recording)
        XCTAssertFalse(model.showsCommands)

        let cancel = try await open()
        cancel.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        XCTAssertFalse(model.showsCommands)
        XCTAssertFalse(model.isEncodingActive)
    }

    @MainActor
    func testCameraDragCommitsOnlyOnDropInsideThePreview() async throws {
        _ = NSApplication.shared
        let suite = "Studio-Camera-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = studio(defaults)
        let frame = CGRect(x: 0, y: 0, width: 640, height: 480)
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.contentView = nil; window.close() }
        let canvas = CGSize(width: 1920, height: 1080)
        model.sourceMode = .screenWithCameraPiP
        let overlay = CameraPlacement(model: model, image: canvas)
        let host = NSHostingView(rootView: overlay.frame(width: frame.width, height: frame.height))
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(100))
        let picture = PreviewGuide.fittedRect(image: canvas, in: frame)
        func event(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: CGPoint(x: x, y: frame.height - y),
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        }
        for target in [CGPoint(x: 40, y: 20), CGPoint(x: 40, y: 100)] {
            let start = model.pipPosition.previewFrame(canvas: canvas, picture: picture, size: model.pipSize, shape: model.pipShape)
            let down = try event(.leftMouseDown, start.midX, start.midY)
            let handle = try XCTUnwrap(host.hitTest(down.locationInWindow) as? PreviewDragArea.Handle)
            handle.mouseDown(with: down)
            handle.mouseDragged(with: try event(.leftMouseDragged, target.x, target.y))
            try await Task.sleep(for: .milliseconds(50))
            XCTAssertEqual(model.pipPosition, .bottomRight)
            handle.mouseUp(with: try event(.leftMouseUp, target.x, target.y))
            try await Task.sleep(for: .milliseconds(50))
            XCTAssertEqual(model.pipPosition, picture.contains(target) ? .topLeft : .bottomRight)
            let menu = try XCTUnwrap(handle.menu(for: try event(.rightMouseDown, start.midX, start.midY)))
            let circle = try XCTUnwrap(menu.item(withTitle: "Circle"))
            menu.performActionForItem(at: menu.index(of: circle))
            XCTAssertEqual(model.pipShape, .circle)
        }
    }

    @MainActor
    func testLayerCanvasTracksMouseMovementWhileTheHandleMoves() async throws {
        _ = NSApplication.shared
        let suite = "Studio-Canvas-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = studio(defaults)
        model.sourceMode = .slate
        let backdrop = try XCTUnwrap(SlateBackground.aurora.image)
        model.previewDisplay.value = backdrop
        let path = TestStorage.root.appendingPathComponent("\(UUID()).png")
        defer { try? FileManager.default.removeItem(at: path) }
        try PreviewExporter.write(backdrop, to: path)
        let frame = CGRect(x: 0, y: 0, width: 640, height: 480)
        let canvas = PreviewGuide.fittedRect(image: CGSize(width: backdrop.width, height: backdrop.height), in: frame)
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.contentView = nil; window.close() }
        for layer in [StudioLayer(kind: .text, content: "Lower third", x: 0.25, y: 0.5),
                      StudioLayer(kind: .image, content: path.path, x: 0.25, y: 0.5)] {
            model.layers = [layer]
            for _ in 0..<100 where model.layerRenderer.imageSize(for: layer.id) == nil {
                try await Task.sleep(for: .milliseconds(10))
            }
            let size = try XCTUnwrap(model.layerRenderer.imageSize(for: layer.id))
            let editor = LayerCanvas(frame: model.previewDisplay, model: model, selection: layer.id)
            let host = NSHostingView(rootView: editor.frame(width: frame.width, height: frame.height))
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(100))
            for offset in [CGFloat(1), -1] {
                let rect = model.layers[0].previewRect(in: canvas, imageSize: size)
                func event(_ type: NSEvent.EventType, _ delta: CGFloat) throws -> NSEvent {
                    let point = CGPoint(x: rect.midX + delta, y: frame.height - rect.midY + delta)
                    return try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                        context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
                }
                let down = try event(.leftMouseDown, 0)
                let handle = try XCTUnwrap(host.hitTest(down.locationInWindow) as? PreviewDragArea.Handle)
                handle.mouseDown(with: down)
                for step in [12, 30, 45] {
                    let movement = CGFloat(step) * offset
                    handle.mouseDragged(with: try event(.leftMouseDragged, movement))
                    try await Task.sleep(for: .milliseconds(40))
                    let actual = model.layers[0].previewRect(in: canvas, imageSize: size)
                    XCTAssertEqual(actual.minX - rect.minX, movement, accuracy: 0.01)
                    XCTAssertEqual(actual.minY - rect.minY, -movement, accuracy: 0.01)
                }
                handle.mouseUp(with: try event(.leftMouseUp, 45 * offset))
                try await Task.sleep(for: .milliseconds(40))
            }
        }
    }

    func testLayerUndoGroupsContinuousEditsAndForgetsBrowserAndSceneChanges() throws {
        var history = LayerHistory()
        let title = StudioLayer(kind: .text, content: "Welcome", x: 1, y: 1)
        let original = LayerHistory.Artwork(sceneID: "one", layers: [title], background: .midnight)
        history.record(original)
        XCTAssertFalse(history.canUndo)
        var moved = original
        history.editingChanged(true, at: original)
        for step in 0...60 {
            moved.layers[0].x = 1 - Double(step) / 60
            history.record(moved)
        }
        XCTAssertFalse(history.canUndo)
        history.editingChanged(false, at: moved)
        XCTAssertEqual(history.step(back: true, from: moved), original)
        XCTAssertFalse(history.canUndo)
        XCTAssertTrue(history.canRedo)
        history.record(original)
        XCTAssertEqual(history.step(back: false, from: original), moved)
        var duplicated = moved
        let copy = try XCTUnwrap(moved.layers[0].duplicate())
        XCTAssertNotEqual(copy.id, title.id)
        XCTAssertEqual(copy.content, title.content)
        XCTAssertTrue((0...1).contains(copy.x) && (0...1).contains(copy.y))
        duplicated.layers.append(copy)
        history.record(duplicated)
        XCTAssertEqual(history.step(back: true, from: duplicated), moved)
        moved.background = .dusk
        history.record(moved)
        XCTAssertFalse(history.canRedo)
        let widget = StudioLayer(kind: .browser, content: "")
        XCTAssertNil(widget.duplicate())
        moved.layers.append(widget)
        history.record(moved)
        XCTAssertFalse(history.canUndo)
        moved.layers[0].textStyle = .paper
        history.record(moved)
        XCTAssertTrue(history.canUndo)
        moved.layers.removeLast()
        XCTAssertNil(history.step(back: true, from: moved)) // An edit arrived before onChange.
        history.record(moved)
        XCTAssertFalse(history.canUndo || history.canRedo)
        moved.layers[0].opacity = 0.8
        history.record(moved)
        XCTAssertTrue(history.canUndo)
        moved.sceneID = "two"
        history.record(moved)
        XCTAssertFalse(history.canUndo || history.canRedo)
    }

    func testLayerHistoryStaysBoundedAndCollapsesNoOpDrags() {
        var history = LayerHistory()
        var state = LayerHistory.Artwork(sceneID: nil, layers: [], background: .aurora)
        history.record(state)
        history.editingChanged(true, at: state)
        state.background = .ember
        history.record(state)
        state.background = .aurora
        history.editingChanged(false, at: state)
        XCTAssertFalse(history.canUndo)
        for _ in 0..<65 {
            state.layers.append(StudioLayer(kind: .image, content: "fixture"))
            history.record(state)
        }
        var count = 0
        while let next = history.step(back: true, from: state) {
            state = next
            count += 1
        }
        XCTAssertEqual(count, 50)
        XCTAssertEqual(state.layers.count, 15)
    }

    func testDraggingLayerUsesActualArtworkBoundsAndStaysOnCanvas() throws {
        var layer = StudioLayer(kind: .text, content: "Title", width: 0.32, x: 0.34, y: 0.65)
        let image = try XCTUnwrap(layer.staticImage())
        let artwork = CGSize(width: image.width, height: image.height)
        for size in [CGSize(width: 640, height: 360), CGSize(width: 180, height: 320)] {
            let canvas = CGRect(origin: CGPoint(x: 8, y: 11), size: size)
            let before = layer.previewRect(in: canvas, imageSize: artwork)
            let encoded = layer.rect(in: canvas, image: image)
            XCTAssertEqual(encoded.minY - canvas.minY, canvas.maxY - before.maxY, accuracy: 0.001)
            XCTAssertEqual(before.minX, encoded.minX, accuracy: 0.001)
            let start = CGPoint(x: layer.x, y: layer.y)
            layer.move(from: start, by: CGSize(width: 4, height: -8), in: size, rendered: before.size)
            let after = layer.previewRect(in: canvas, imageSize: artwork)
            XCTAssertEqual(after.minX - before.minX, 4, accuracy: 0.001)
            XCTAssertEqual(after.minY - before.minY, -8, accuracy: 0.001)
            layer.move(from: start, by: CGSize(width: 4000, height: -4000), in: size, rendered: before.size)
            XCTAssertEqual(layer.x, 1)
            XCTAssertEqual(layer.y, 0)
            layer.move(from: start, by: CGSize(width: 4, height: -8), in: size, rendered: size)
            XCTAssertEqual(layer.x, start.x)
            XCTAssertEqual(layer.y, start.y)
        }
    }

    @MainActor
    func testTitleEditsRenderAtomicallyAndLegacyStyleSurvivesRelaunch() async throws {
        let suite = "Studio-Title-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = studio(defaults)
        let index = try XCTUnwrap(model.scenes.firstIndex { $0.id == "starting" })
        model.scenes[index].slateBackground = nil
        model.scenes[index].layers?[0].textStyle = nil
        model.persistScenes()
        model.applyScene(at: index)
        XCTAssertEqual(model.slateBackground, .midnight)
        let id = try XCTUnwrap(model.layers.first?.id)
        for _ in 0..<100 where model.layerRenderer.imageSize(for: id) == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        let original = try XCTUnwrap(model.layerRenderer.imageSize(for: id))
        model.layers[0].content = "An updated broadcast title"
        XCTAssertEqual(model.layerRenderer.imageSize(for: id), original)
        model.layers[0].textStyle = .blue
        model.slateBackground = .ember
        XCTAssertTrue(model.hasSceneEdits)
        for _ in 0..<100 where model.layerRenderer.imageSize(for: id) == original {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertGreaterThan(try XCTUnwrap(model.layerRenderer.imageSize(for: id)).width, original.width)
        model.saveCurrentLayoutToScene("starting")
        let reloaded = studio(defaults)
        XCTAssertEqual(reloaded.layers.first?.textStyle, .blue)
        XCTAssertEqual(reloaded.slateBackground, .ember)
        XCTAssertFalse(reloaded.hasSceneEdits)
        model.layers[0].visible = false
        XCTAssertNil(model.layerRenderer.imageSize(for: id))
    }

    func testGradientSlatesReachBothCompositorsInBothOrientations() throws {
        XCTAssertNil(SlateBackground.midnight.image)
        for background in [SlateBackground.aurora, .dusk, .ember] {
            XCTAssertNotNil(background.image)
            for compositor in [FrameCompositor(metalDevice: nil), FrameCompositor()] {
                for portrait in [false, true] {
                    let frameReady = DispatchSemaphore(value: 0)
                    var config = CompositorConfig()
                    config.mode = .slate
                    config.slateBackground = background
                    config.width = portrait ? 180 : 320
                    config.height = portrait ? 320 : 180
                    config.isStreaming = true
                    compositor.updateConfig(config)
                    compositor.onEncodedVideoFrame = { buffer in
                        defer { buffer.recycle() }
                        guard buffer.byteCount == 180 * 320 * 4 else { return }
                        let bytes = buffer.pointer.assumingMemoryBound(to: UInt8.self)
                        let variation = (0..<3).reduce(0) { result, index in
                            result + abs(Int(bytes[index]) - Int(bytes[buffer.byteCount - 4 + index]))
                        }
                        if variation > 40 { frameReady.signal() }
                    }
                    compositor.start()
                    XCTAssertEqual(frameReady.wait(timeout: .now() + 2), .success, background.title)
                    compositor.stop()
                }
            }
        }
    }

    func testLibraryIndexFindsMultiwordNamesAndPartialIdentifiers() {
        let files = ["Clip 10 Feature.mp4", "Clip 2 Feature.mp4", ".streamshadows-abc.mkv"].map {
            RecordingItem(url: URL(fileURLWithPath: "/fixture/" + $0), size: 50, date: .distantPast, partial: $0.hasPrefix("."))
        }
        let index = LibraryIndex(files, order: .name)
        let clips = LibraryResults(index: index, filter: .init(query: "  MP4   feature ", order: .name))
        XCTAssertEqual(clips.visible, [files[1], files[0]])
        XCTAssertEqual(clips.previewURLs, [files[1].url, files[0].url])
        let recovery = LibraryResults(index: index, filter: .init(query: "ABC interrupted", order: .name))
        XCTAssertEqual(recovery.visible, [files[2]])
        XCTAssertTrue(recovery.previewURLs.isEmpty)
    }

    func testLibraryFiltersSortAndKeepInterruptedFilesVisible() {
        func item(_ name: String, _ size: Int64, _ date: Double, partial: Bool = false) -> RecordingItem {
            RecordingItem(url: TestStorage.root.appendingPathComponent(name), size: size,
                          date: Date(timeIntervalSince1970: date), partial: partial)
        }
        let replay = item("Replay_StreamShadows_sample.mp4", 300, 3)
        let interruption = item(".streamshadows-\(UUID()).mov", 60, 0, partial: true)
        let first = item("Game 10.mkv", 200, 1)
        let second = item("Game 2.mkv", 20, 2)
        let items = [first, interruption, second, replay]
        XCTAssertEqual(LibraryFilter().matches(items), [interruption, replay, second, first])
        XCTAssertEqual(LibraryFilter(kind: .replays).matches(items), [replay])
        XCTAssertEqual(LibraryFilter(kind: .interrupted).matches(items), [interruption])
        XCTAssertEqual(LibraryFilter(query: " MKV ", order: .name).matches(items), [second, first])
        XCTAssertEqual(LibraryFilter(kind: .takes, order: .largest).matches(items), [first, second])
        XCTAssertEqual(LibraryFilter(order: .oldest).matches(items), [interruption, first, second, replay])
        XCTAssertTrue(LibraryFilter(query: "MKV", kind: .replays).matches(items).isEmpty)
    }

    func testLibraryQuickLookFollowsVisibleOrderAndExcludesInterruptedTakes() {
        let folder = TestStorage.root
        let time = Date(timeIntervalSince1970: 100)
        let partial = RecordingItem(url: folder.appendingPathComponent(".streamshadows-\(UUID()).mov"),
                                    size: 6, date: time, partial: true)
        let clip = RecordingItem(url: folder.appendingPathComponent("Replay_StreamShadows_Demo.mp4"),
                                 size: 20, date: time, partial: false)
        let show = RecordingItem(url: folder.appendingPathComponent("A full show.mov"),
                                 size: 50, date: time, partial: false)
        let folderItems = [clip, partial, show]
        let all = LibraryResults(items: folderItems, filter: LibraryFilter(order: .name))
        XCTAssertEqual(all.visible.first, partial)
        XCTAssertEqual(all.previewURLs, [show.url, clip.url])
        XCTAssertEqual(all.totalBytes, 76)
        XCTAssertEqual(all.countLabel, "3 files")
        XCTAssertEqual(all.item(show.url), show)
        let subset = LibraryResults(items: folderItems, filter: LibraryFilter(kind: .replays))
        XCTAssertEqual(subset.previewURLs, [clip.url])
        XCTAssertNil(subset.item(show.url))
        XCTAssertEqual(subset.countLabel, "1 of 3 files")
        XCTAssertEqual(subset.totalBytes, 20)
        let brokenOnly = LibraryResults(items: [partial])
        XCTAssertTrue(brokenOnly.previewURLs.isEmpty)
        XCTAssertEqual(brokenOnly.countLabel, "1 file")
    }

    func testReplayCutKeepsKeyframeBeforeBoundaryAcrossTimestampWrap() {
        let buffer = ReplayBuffer(seconds: 60)
        let start = UInt32.max - 10_000
        for i in 0...16 {
            buffer.append(.fixture(timestamp: start &+ UInt32(i * 1000)), preamble: Data([1]))
        }
        buffer.append(.fixture(timestamp: start &+ 16_855, keyframe: false), preamble: Data([1]))
        let full = buffer.snapshot()
        XCTAssertEqual(full.duration, 16)
        let clip = full.last(seconds: 10)
        XCTAssertEqual(clip.duration, 10)
        XCTAssertEqual(clip.groups.first?.start, start &+ 6_000)
        XCTAssertEqual(clip.groups.last?.start, start &+ 16_000)
        XCTAssertEqual(full.last(seconds: 30).groups.count, full.groups.count)
        XCTAssertEqual(full.last(seconds: .max).groups.count, full.groups.count)
        XCTAssertEqual(buffer.snapshot().duration, full.duration)
    }

    @MainActor
    func testAutoStopCanBeCancelledWithoutStoppingTheCurrentRecording() throws {
        let suite = "Studio-AutoStop-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = studio(defaults)
        defer { model.cancelSchedule() }
        let now = Date()
        model.stopCurrentRecording(afterMinutes: 15, now: now)
        XCTAssertNil(model.schedule)
        model.recordingState = .paused(accumulated: 5, fileURL: TestStorage.root.appendingPathComponent("fixture.mov"))
        model.stopCurrentRecording(afterMinutes: 0, now: now)
        XCTAssertNil(model.schedule)
        model.stopCurrentRecording(afterMinutes: 15, now: now)
        let schedule = try XCTUnwrap(model.schedule)
        XCTAssertTrue(schedule.running)
        XCTAssertEqual(schedule.end, now.addingTimeInterval(900))
        XCTAssertEqual(schedule.action(now: now.addingTimeInterval(899)), .wait)
        XCTAssertEqual(schedule.action(now: schedule.end), .stop)
        model.stopCurrentRecording(afterMinutes: 5, now: now)
        XCTAssertEqual(model.schedule, schedule)
        model.cancelSchedule()
        XCTAssertNil(model.schedule)
        XCTAssertTrue(model.recordingState.isPaused)
        model.recordingState = .idle
    }

    @MainActor
    func testReviewBeforeLiveCannotBeBypassedByRepeatedShortcutAndDoesNotDelayStop() throws {
        let suite = "Studio-Review-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = studio(defaults)
        XCTAssertFalse(model.reviewBeforeLive)
        model.reviewBeforeLive = true
        let reloaded = studio(defaults)
        XCTAssertTrue(reloaded.reviewBeforeLive)
        var opened = 0
        reloaded.revealStudio = { opened += 1 }
        reloaded.toggleStream()
        reloaded.toggleStream()
        XCTAssertEqual(opened, 2)
        XCTAssertEqual(reloaded.streamState, .idle)
        XCTAssertEqual(reloaded.studioTool, .preflight)
        reloaded.studioTool = nil
        reloaded.streamState = .reconnecting(attempt: 1, givesUpAt: nil)
        reloaded.toggleStream()
        XCTAssertEqual(reloaded.streamState, .idle)
        XCTAssertNil(reloaded.studioTool)
        XCTAssertEqual(opened, 2)
    }

    @MainActor
    func testPreflightExplainsAndRoutesMissingSetup() throws {
        let suite = "Studio-Preflight-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = studio(defaults)
        model.detectedFFmpegPath = nil
        let issues = model.preflight
        XCTAssertEqual(issues.filter { $0.result == .blocked }.compactMap(\.destination), [.sources, .destinations, .engine])
        XCTAssertEqual(issues.first { $0.label == "Mixer" }?.result, .caution)
        model.isFocusPreview = true
        model.mixerCollapsed = true
        model.studioTool = .preflight
        model.reviewPreflightIssue(.mixer)
        XCTAssertFalse(model.isFocusPreview || model.mixerCollapsed)
        XCTAssertNil(model.studioTool)
        model.reviewPreflightIssue(.engine)
        XCTAssertEqual(model.outputSection, .engine)
        XCTAssertTrue(model.inspectorVisible)
        model.reviewPreflightIssue(.destinations)
        XCTAssertEqual(model.inspectorTab, .destinations)
        model.reviewPreflightIssue(.sources)
        XCTAssertEqual(model.inspectorTab, .sources)
        XCTAssertFalse(model.isEncodingActive)
    }

    @MainActor
    func testProfilesKeepFramingAndReplaySettingsAndLoadOldProfileFormat() throws {
        let suite = "Studio-Profile-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = studio(defaults)
        model.applyScene(at: 0)
        model.qualityPreset = .vertical1080
        model.fillScreen = true
        model.replaySeconds = 90
        model.reconnectWindow = .fifteenMinutes
        model.saveProfile(named: "Vertical")
        let original = try XCTUnwrap(model.profiles.first)
        model.renameProfile(original.id, to: "  Shorts ")
        XCTAssertEqual(model.profiles.first?.name, "Shorts")
        model.fillScreen = false
        model.replaySeconds = 60
        model.reconnectWindow = .oneMinute
        model.applyProfile(original)
        XCTAssertTrue(model.fillScreen)
        XCTAssertEqual(model.replaySeconds, 90)
        XCTAssertEqual(model.reconnectWindow, .fifteenMinutes, "A profile restores how long Reconnect keeps trying")
        model.replaySeconds = 120
        model.saveProfile(named: "Highlights", replacing: original.id)
        XCTAssertEqual(model.profiles.count, 1)
        XCTAssertEqual(model.profiles.first?.id, original.id)
        XCTAssertEqual(model.profiles.first?.replaySeconds, 120)
        let data = try XCTUnwrap(defaults.data(forKey: "profiles"))
        var legacy = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        legacy[0].removeValue(forKey: "fillScreen")
        legacy[0].removeValue(forKey: "replaySeconds")
        legacy[0].removeValue(forKey: "reconnectWindow")
        defaults.set(try JSONSerialization.data(withJSONObject: legacy), forKey: "profiles")
        let restored = studio(defaults)
        let old = try XCTUnwrap(restored.profiles.first)
        XCTAssertNil(old.fillScreen)
        XCTAssertNil(old.replaySeconds)
        XCTAssertNil(old.reconnectWindow)
        restored.replaySeconds = 30
        restored.reconnectWindow = .untilStopped
        restored.applyProfile(old)
        XCTAssertEqual(restored.reconnectWindow, .untilStopped, "An old profile leaves the current window alone")
        legacy[0]["reconnectWindow"] = "a window from a newer version"
        defaults.set(try JSONSerialization.data(withJSONObject: legacy), forKey: "profiles")
        let newer = try XCTUnwrap(studio(defaults).profiles.first, "An unknown window must not drop the saved profiles")
        restored.applyProfile(newer)
        XCTAssertEqual(restored.reconnectWindow, .untilStopped)
        XCTAssertEqual(restored.qualityPreset, .vertical1080)
        XCTAssertFalse(restored.fillScreen)
        XCTAssertEqual(restored.replaySeconds, 30)
        XCTAssertFalse(restored.micMonitoringEnabled || restored.mixMonitoringEnabled)
    }

    func testLevelReadingsStayFiniteAtFullScaleAndSilenceIsExplicit() {
        XCTAssertEqual(MeterReading(amplitude: 1).label, "0 dB")
        XCTAssertEqual(MeterReading(amplitude: 0.5).label, "-6 dB")
        XCTAssertEqual(MeterReading(amplitude: 30).label, "0 dB")
        XCTAssertEqual(MeterReading(amplitude: 0.0001).label, "<−48 dB")
        for value: Float in [0, -2, .nan, .infinity] {
            XCTAssertEqual(MeterReading(amplitude: value).label, "−∞ dB")
        }
    }
}
