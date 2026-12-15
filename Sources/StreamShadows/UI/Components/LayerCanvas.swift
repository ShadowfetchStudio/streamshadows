import SwiftUI

/// Handle geometry tracks the already composited preview. Dragging edits only the
/// selected layer's normalized position, independent of zoom and letterboxing.
struct LayerCanvas: View {
    @ObservedObject var frame: DisplayValue<CGImage?>
    @ObservedObject var model: StreamViewModel
    let selection: UUID?
    var editingChanged: (Bool) -> Void = { _ in }
    @State private var dragStart: CGPoint?

    var body: some View {
        GeometryReader { bounds in
            ZStack {
                StudioStyle.monitor
                if let image = frame.value, model.captureSetupIssue == nil {
                    let size = CGSize(width: image.width, height: image.height)
                    let canvas = PreviewGuide.fittedRect(image: size, in: CGRect(origin: .zero, size: bounds.size))
                    PreviewLayerView(image: image, accessibilityLabel: "Scene preview")
                    if model.isPreviewManuallyPaused {
                        Button("Resume Preview", action: model.togglePreviewPaused)
                            .buttonStyle(.borderedProminent).tint(StudioStyle.startButton)
                    } else {
                        if model.guidesVisible { PreviewGrid(guides: model.visibleGuides, image: size) }
                        if let selected = model.layers.first(where: { $0.id == selection && $0.visible }),
                           let imageSize = model.layerRenderer.imageSize(for: selected.id) {
                            handles(for: selected, imageSize: imageSize, canvas: canvas)
                        }
                    }
                } else {
                    Label("Waiting for preview", systemImage: "film").foregroundStyle(.white.opacity(0.8))
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 11))
        }
        .onChange(of: selection) { endDrag() }
        .onDisappear { endDrag() }
    }

    private func endDrag() {
        guard dragStart != nil else { return }
        dragStart = nil
        editingChanged(false)
    }

    private func handles(for layer: StudioLayer, imageSize: CGSize, canvas: CGRect) -> some View {
        let rect = layer.previewRect(in: canvas, imageSize: imageSize)
        return ZStack {
            Rectangle().strokeBorder(Color.black.opacity(0.5), lineWidth: 2)
            Rectangle().strokeBorder(.white, lineWidth: 1)
            ForEach(0..<4, id: \.self) { index in
                Circle().fill(.white).frame(width: 6, height: 6)
                    .shadow(radius: 1)
                    .position(x: index.isMultiple(of: 2) ? 0 : rect.width, y: index < 2 ? 0 : rect.height)
            }
        }
        .frame(width: rect.width, height: rect.height)
        .frame(minWidth: 24, minHeight: 24)
        .overlay {
            PreviewDragArea(moved: { _, delta in
                guard let index = model.layers.firstIndex(where: { $0.id == layer.id }) else { return }
                if dragStart == nil { editingChanged(true) }
                let start = dragStart ?? CGPoint(x: layer.x, y: layer.y)
                dragStart = start
                var moved = model.layers[index]
                moved.move(from: start, by: delta, in: canvas.size, rendered: rect.size)
                if model.layers[index] != moved { model.layers[index] = moved }
            }, ended: { _ in endDrag() })
        }
        .position(x: rect.midX, y: rect.midY)
        .help("Drag to reposition the layer")
        .accessibilityHidden(true)
    }
}
