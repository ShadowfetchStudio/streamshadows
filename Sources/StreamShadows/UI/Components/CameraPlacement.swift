import SwiftUI

extension PiPPosition {
    // Use the compositor's pixel rounding, then flip from Core Image's lower-left
    // coordinates into the displayed, aspect-fit preview in SwiftUI points.
    func previewFrame(canvas: CGSize, picture: CGRect, size: PiPSize, shape: PiPShape) -> CGRect {
        guard canvas.width > 0, canvas.height > 0, !picture.isEmpty else { return .zero }
        let frame = FrameCompositor.pipFrame(canvasWidth: canvas.width, canvasHeight: canvas.height,
                                             position: self, size: size, shape: shape)
        let xScale = picture.width / canvas.width, yScale = picture.height / canvas.height
        return CGRect(x: picture.minX + frame.minX * xScale, y: picture.maxY - frame.maxY * yScale,
                      width: frame.width * xScale, height: frame.height * yScale)
    }

    static func nearest(to point: CGPoint, in picture: CGRect) -> PiPPosition {
        if point.y < picture.midY { return point.x < picture.midX ? .topLeft : .topRight }
        return point.x < picture.midX ? .bottomLeft : .bottomRight
    }
}

/// The live camera stays put while dragging. Only a single, committed corner
/// change reaches the encoder, so an exploratory drag never crosses the stream.
struct CameraPlacement: View {
    @ObservedObject var model: StreamViewModel
    let image: CGSize
    @State private var dropPoint: CGPoint?
    @State private var hovering = false

    var body: some View {
        GeometryReader { bounds in
            let picture = PreviewGuide.fittedRect(image: image, in: CGRect(origin: .zero, size: bounds.size))
            let current = frame(model.pipPosition, in: picture)
            if let dropPoint, picture.contains(dropPoint) {
                let corner = PiPPosition.nearest(to: dropPoint, in: picture)
                let target = frame(corner, in: picture)
                outline(target, highlighted: true)
                    .overlay {
                        Image(systemName: "video.fill").foregroundStyle(.white)
                            .padding(6).background(.black.opacity(0.65), in: Circle())
                    }
                    .position(x: target.midX, y: target.midY)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
            outline(current, highlighted: hovering && dropPoint == nil)
                .overlay {
                    PreviewDragArea(minimumDistance: 5, moved: { local, _ in
                        dropPoint = CGPoint(x: current.minX + local.x, y: current.minY + local.y)
                    }, ended: { local in
                        dropPoint = nil
                        guard let local else { return }
                        let point = CGPoint(x: current.minX + local.x, y: current.minY + local.y)
                        if picture.contains(point) { model.pipPosition = .nearest(to: point, in: picture) }
                    }, camera: model)
                }
                .onHover { hovering = $0 }
                .help("Drag to a corner or right-click for camera settings")
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Camera overlay")
                .accessibilityValue(model.pipPosition.title)
                .accessibilityActions {
                    ForEach(PiPPosition.allCases) { corner in
                        Button("Move camera to \(corner.title)") { model.pipPosition = corner }
                    }
                }
                .position(x: current.midX, y: current.midY)
        }
        .onDisappear { dropPoint = nil }
    }

    private func frame(_ position: PiPPosition, in picture: CGRect) -> CGRect {
        let preset = model.qualityPreset
        return position.previewFrame(canvas: CGSize(width: preset.width, height: preset.height),
                                     picture: picture, size: model.pipSize, shape: model.pipShape)
    }

    private func outline(_ frame: CGRect, highlighted: Bool) -> some View {
        let radius: CGFloat = switch model.pipShape {
        case .circle: frame.width / 2
        case .rounded: min(frame.width * 22 / (CGFloat(model.qualityPreset.width) * model.pipSize.widthFraction),
                            frame.height * 0.14)
        case .rectangle: 0
        }
        let shape = RoundedRectangle(cornerRadius: radius, style: .circular)
        return shape.fill(StudioStyle.accent.opacity(highlighted && dropPoint != nil ? 0.32 : 0))
            .overlay(shape.strokeBorder(Color.white, lineWidth: 2))
            .overlay(shape.stroke(StudioStyle.accent, lineWidth: 2))
            .opacity(highlighted ? 1 : 0)
            .frame(width: frame.width, height: frame.height)
            .background(Color.clear)
    }
}

struct CameraControls: View {
    @ObservedObject var model: StreamViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("Picture in Picture").font(.callout.weight(.semibold))
            HStack(spacing: 5) {
                ForEach(PiPPosition.allCases) { position in
                    let selected = model.pipPosition == position
                    Button { model.pipPosition = position } label: {
                        ZStack {
                            RoundedRectangle(cornerRadius: 4).strokeBorder(lineWidth: 1.4)
                            RoundedRectangle(cornerRadius: 1.5)
                                .frame(width: 9, height: 6)
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment(position))
                                .padding(3)
                        }
                        .frame(width: 28, height: 19)
                        .foregroundStyle(selected ? Color.white : .primary)
                        .frame(maxWidth: .infinity, minHeight: 32)
                        .background(selected ? StudioStyle.startButton : StudioStyle.surfaceSubtle, in: RoundedRectangle(cornerRadius: 8))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(position.title).accessibilityLabel("Camera at \(position.title)")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            Picker("Size", selection: $model.pipSize) {
                ForEach(PiPSize.allCases) { Text($0.title).tag($0) }
            }
            Picker("Shape", selection: $model.pipShape) {
                ForEach(PiPShape.allCases) { Text($0.title).tag($0) }
            }
            Text("Drag the camera to a corner in the preview. Right-click it to change size or shape.")
                .font(.caption).foregroundStyle(StudioStyle.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
        }
        .pickerStyle(.segmented)
    }

    private func alignment(_ corner: PiPPosition) -> Alignment {
        switch corner {
        case .topLeft: .topLeading
        case .topRight: .topTrailing
        case .bottomLeft: .bottomLeading
        case .bottomRight: .bottomTrailing
        }
    }
}
