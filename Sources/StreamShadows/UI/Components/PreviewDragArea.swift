import SwiftUI

/// Track in window coordinates so a moving layer cannot change its own drag
/// distance. Keep mouse handling local to the preview, including after a resize.
struct PreviewDragArea: NSViewRepresentable {
    var minimumDistance: CGFloat = 2
    var moved: (CGPoint, CGSize) -> Void
    var ended: (CGPoint?) -> Void
    var camera: StreamViewModel? = nil

    func makeNSView(context: Context) -> Handle { Handle() }
    func updateNSView(_ view: Handle, context: Context) { view.owner = self }

    final class Handle: NSView {
        var owner: PreviewDragArea?
        private var start: CGPoint?
        private var dragging = false
        override var isFlipped: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }

        override func menu(for event: NSEvent) -> NSMenu? {
            guard let model = owner?.camera else { return nil }
            let menu = NSMenu(title: "Camera")
            func option(_ title: String, _ value: Any, selected: Bool) {
                let item = menu.addItem(withTitle: title, action: #selector(apply(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = value
                item.state = selected ? .on : .off
            }
            for corner in PiPPosition.allCases { option(corner.title, corner, selected: corner == model.pipPosition) }
            menu.addItem(.separator())
            for size in PiPSize.allCases { option(size.title, size, selected: size == model.pipSize) }
            menu.addItem(.separator())
            for shape in PiPShape.allCases { option(shape.title, shape, selected: shape == model.pipShape) }
            menu.addItem(.separator())
            option("Mirror Camera", !model.mirrorCamera, selected: model.mirrorCamera)
            return menu
        }

        @objc private func apply(_ sender: NSMenuItem) {
            guard let model = owner?.camera, model.sourceMode == .screenWithCameraPiP else { return }
            switch sender.representedObject {
            case let corner as PiPPosition: model.pipPosition = corner
            case let size as PiPSize: model.pipSize = size
            case let shape as PiPShape: model.pipShape = shape
            case let mirror as Bool: model.mirrorCamera = mirror
            default: break
            }
        }

        override func mouseDown(with event: NSEvent) {
            start = event.locationInWindow
            dragging = false
        }

        override func mouseDragged(with event: NSEvent) {
            guard let start, let owner else { return }
            let delta = CGSize(width: event.locationInWindow.x - start.x, height: start.y - event.locationInWindow.y)
            guard dragging || hypot(delta.width, delta.height) >= owner.minimumDistance else { return }
            dragging = true
            owner.moved(convert(event.locationInWindow, from: nil), delta)
        }

        override func mouseUp(with event: NSEvent) {
            guard start != nil else { return }
            if dragging { owner?.ended(convert(event.locationInWindow, from: nil)) }
            start = nil
            dragging = false
        }

        override func cancelOperation(_ sender: Any?) {
            if dragging { owner?.ended(nil) }
            start = nil
            dragging = false
        }
    }
}
