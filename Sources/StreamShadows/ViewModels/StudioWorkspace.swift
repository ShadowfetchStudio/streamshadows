import AppKit
import ImageIO
import UniformTypeIdentifiers

enum PreviewGuide: String, Identifiable, CaseIterable, Sendable {
    case thirds, safeArea, vertical
    var id: Self { self }

    var title: String {
        switch self {
        case .thirds: "Rule of Thirds"
        case .safeArea: "Title Safe Area (10%)"
        case .vertical: "Vertical Frame (9:16)"
        }
    }

    var symbol: String {
        switch self {
        case .thirds: "grid"
        case .safeArea: "rectangle.dashed"
        case .vertical: "rectangle.portrait"
        }
    }

    /// Align overlays and layer handles with the aspect-fit image, excluding letterboxing.
    static func fittedRect(image: CGSize, in bounds: CGRect) -> CGRect {
        guard image.width > 0, image.height > 0, bounds.width > 0, bounds.height > 0 else { return .zero }
        let scale = min(bounds.width / image.width, bounds.height / image.height)
        let size = CGSize(width: image.width * scale, height: image.height * scale)
        return CGRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2,
                      width: size.width, height: size.height)
    }
}

extension StreamViewModel {
    var inspectorVisible: Bool { !isFocusPreview && !inspectorHidden }
    var visibleGuides: Set<PreviewGuide> { guidesVisible ? selectedGuides : [] }

    func openInspector(_ tab: InspectorTab) {
        if tab == .output { outputSection = .top; outputRequest += 1 }
        inspectorTab = tab
        isFocusPreview = false
        inspectorHidden = false
        studioTool = nil
    }

    func openOutput(_ section: OutputSection) {
        openInspector(.output)
        outputSection = section
    }

    func toggleInspector() {
        if isFocusPreview { openInspector(inspectorTab) }
        else { inspectorHidden.toggle() }
    }

    func toggleMixer() {
        if isFocusPreview {
            isFocusPreview = false
            mixerCollapsed = false
        } else {
            mixerCollapsed.toggle()
        }
    }

    func toggleGuide(_ guide: PreviewGuide) {
        if !guidesVisible {
            selectedGuides = [guide]
            guidesVisible = true
        } else if !selectedGuides.contains(guide) {
            selectedGuides.insert(guide)
        } else if selectedGuides.count == 1 {
            // Keep the last layout ready for the keyboard shortcut.
            guidesVisible = false
        } else {
            selectedGuides.remove(guide)
        }
    }

    /// Freeze the exact preview before opening the panel. Guides are a SwiftUI overlay
    /// and never enter the composited image, the PNG, the replay or either encoder.
    func exportPreview() {
        guard !savingPreview, !shuttingDown else { return }
        guard captureSetupIssue == nil, let frame = previewDisplay.value else {
            statusBanner = "Wait for a preview frame before saving a snapshot."
            return
        }
        let panel = NSSavePanel()
        panel.title = "Save Preview Frame"
        panel.nameFieldStringValue = "StreamShadows \(Date.now.formatted(.iso8601).replacingOccurrences(of: ":", with: "-")).png"
        panel.message = "\(frame.width) × \(frame.height) PNG · Includes layers and excludes preview guides."
        panel.allowedContentTypes = [.png]
        panel.canCreateDirectories = true
        savingPreview = true
        Task {
            defer { savingPreview = false }
            let result: NSApplication.ModalResponse
            if let window = NSApp.keyWindow {
                result = await panel.beginSheetModal(for: window)
            } else {
                result = await panel.begin()
            }
            guard result == .OK, let url = panel.url else { return }
            do {
                try await Task.detached(priority: .userInitiated) {
                    try PreviewExporter.write(frame, to: url)
                }.value
                statusBanner = "Saved \(url.lastPathComponent)."
            } catch {
                statusBanner = "Couldn’t save the preview. \(error.localizedDescription)"
            }
        }
    }
}

enum PreviewExporter {
    static func write(_ image: CGImage, to url: URL) throws {
        let buffer = NSMutableData()
        guard url.pathExtension.lowercased() == "png",
              let target = CGImageDestinationCreateWithData(buffer, UTType.png.identifier as CFString, 1, nil)
        else { throw CocoaError(.fileWriteInvalidFileName) }
        CGImageDestinationAddImage(target, image, nil)
        guard CGImageDestinationFinalize(target) else { throw CocoaError(.fileWriteUnknown) }
        try (buffer as Data).write(to: url, options: .atomic)
    }
}
