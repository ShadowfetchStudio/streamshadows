import SwiftUI

/// Reserve glass for navigation and floating controls. A solid surface keeps labels
/// legible with Reduce Transparency, Increase Contrast, or an older macOS SDK.
struct ControlSurface<S: Shape>: ViewModifier {
    let shape: S
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *), !opaque, contrast != .increased {
            content
                .background { Color.clear.glassEffect(.regular, in: shape) }
                .background(StudioStyle.surface.opacity(0.82), in: shape)
                .overlay(shape.stroke(StudioStyle.border.opacity(0.65), lineWidth: 0.7).allowsHitTesting(false))
        } else {
            fallback(content)
        }
        #else
        fallback(content)
        #endif
    }

    private func fallback(_ content: Content) -> some View {
        content.background(StudioStyle.surface, in: shape)
            .overlay(shape.stroke(contrast == .increased ? Color.primary : StudioStyle.border, lineWidth: 1)
                .allowsHitTesting(false))
    }
}

struct StudioIconButton: View {
    let title: String
    let symbol: String
    var selected = false
    var shortcut: String?
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.body.weight(.medium))
                .foregroundStyle(selected ? StudioStyle.accentInk : Color.primary)
                .frame(width: 32, height: 30)
                .background(selected ? StudioStyle.accent.opacity(0.16) : Color.primary.opacity(hovering ? 0.09 : 0),
                            in: RoundedRectangle(cornerRadius: 9))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .opacity(enabled ? 1 : 0.45)
        .help(title + (shortcut.map { " (\($0))" } ?? ""))
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct StudioSearchField: View {
    let prompt: String
    let label: String
    @Binding var query: String
    @FocusState private var searching: Bool

    var body: some View {
        HStack(spacing: 7) {
            Button { searching = true } label: {
                Image(systemName: "magnifyingglass").foregroundStyle(StudioStyle.secondaryInk)
            }
            .buttonStyle(.plain).keyboardShortcut("f").help("\(label) (⌘F)")
            .accessibilityLabel(label)
            TextField("", text: $query, prompt: Text(prompt).foregroundColor(StudioStyle.secondaryInk))
                .textFieldStyle(.plain).focused($searching).accessibilityLabel(label)
            if !query.isEmpty {
                Button { query = ""; searching = true } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(StudioStyle.secondaryInk)
                }
                .buttonStyle(.plain).accessibilityLabel("Clear search")
            } else if !searching {
                KeyCap(text: "⌘F")
            }
        }
        .padding(.horizontal, 9).frame(height: 30)
        .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8).strokeBorder(searching ? StudioStyle.accentInk : StudioStyle.border,
                                                          lineWidth: searching ? 2 : 1)
                .allowsHitTesting(false)
        }
    }
}

struct KeyCap: View {
    let text: String
    var body: some View {
        Text(text).font(.system(.subheadline, design: .rounded).weight(.medium))
            .foregroundStyle(StudioStyle.secondaryInk)
            .padding(.horizontal, 5).frame(height: 18)
            .background(.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 5))
            .fixedSize().accessibilityHidden(true)
    }
}

struct PreviewGrid: View {
    let guides: Set<PreviewGuide>
    let image: CGSize
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Canvas { context, size in
            var area = PreviewGuide.fittedRect(image: image, in: CGRect(origin: .zero, size: size))
            guard !area.isEmpty else { return }
            context.clip(to: Path(area))
            if guides.contains(.vertical) {
                let portrait = PreviewGuide.fittedRect(image: CGSize(width: 9, height: 16), in: area)
                var shade = Path(area)
                shade.addRect(portrait)
                context.fill(shade, with: .color(.black.opacity(0.45)), style: FillStyle(eoFill: true))
                context.stroke(Path(portrait), with: .color(.white), lineWidth: 2)
                area = portrait
            }
            if guides.contains(.thirds) {
                var grid = Path()
                for step in [CGFloat(1) / 3, CGFloat(2) / 3] {
                    let x = area.minX + area.width * step
                    let y = area.minY + area.height * step
                    grid.move(to: CGPoint(x: x, y: area.minY))
                    grid.addLine(to: CGPoint(x: x, y: area.maxY))
                    grid.move(to: CGPoint(x: area.minX, y: y))
                    grid.addLine(to: CGPoint(x: area.maxX, y: y))
                }
                context.stroke(grid, with: .color(.black.opacity(0.42)), lineWidth: 2)
                context.stroke(grid, with: .color(.white.opacity(contrast == .increased ? 1 : 0.76)), lineWidth: 1)
            }
            if guides.contains(.safeArea) {
                let safe = Path(area.insetBy(dx: area.width * 0.10, dy: area.height * 0.10))
                context.stroke(safe, with: .color(.black.opacity(0.6)), lineWidth: 2)
                context.stroke(safe, with: .color(.white), style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
            }
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}
