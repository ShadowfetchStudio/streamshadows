import SwiftUI

struct BitrateSparklineView: View {
    let samples: [Double]
    let targetKbps: Double
    let health: StreamHealthLevel

    private var strokeColor: Color {
        switch health {
        case .excellent: return StudioStyle.accent
        case .fair: return .orange
        case .poor: return .red
        }
    }

    var body: some View {
        Canvas { context, size in
            let maxVal = max(targetKbps * 1.25, (samples.max() ?? targetKbps) * 1.1, 500)
            let w = size.width
            let h = size.height
            let insetY: CGFloat = 2

            // Subtle target-bitrate reference line
            let targetY = h - insetY - CGFloat(min(1, max(0, targetKbps / maxVal))) * (h - insetY * 2)
            var refPath = Path()
            refPath.move(to: CGPoint(x: 0, y: targetY))
            refPath.addLine(to: CGPoint(x: w, y: targetY))
            context.stroke(
                refPath,
                with: .color(StudioStyle.border.opacity(0.7)),
                style: StrokeStyle(lineWidth: 0.75, dash: [2, 2])
            )

            guard !samples.isEmpty else { return }

            let points: [CGPoint]
            if samples.count == 1 {
                let y = h - insetY - CGFloat(min(1, max(0, samples[0] / maxVal))) * (h - insetY * 2)
                points = [CGPoint(x: 0, y: y), CGPoint(x: w, y: y)]
            } else {
                let step = w / CGFloat(samples.count - 1)
                points = samples.enumerated().map { idx, value in
                    let norm = min(1, max(0, value / maxVal))
                    let y = h - insetY - CGFloat(norm) * (h - insetY * 2)
                    return CGPoint(x: CGFloat(idx) * step, y: y)
                }
            }

            var line = Path()
            line.addLines(points)

            var fill = line
            fill.addLine(to: CGPoint(x: points.last!.x, y: h))
            fill.addLine(to: CGPoint(x: points.first!.x, y: h))
            fill.closeSubpath()

            context.fill(
                fill,
                with: .linearGradient(
                    Gradient(colors: [strokeColor.opacity(0.28), strokeColor.opacity(0.02)]),
                    startPoint: CGPoint(x: 0, y: 0),
                    endPoint: CGPoint(x: 0, y: h)
                )
            )
            context.stroke(
                line,
                with: .color(strokeColor),
                style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round)
            )

            if let last = points.last {
                let dotRect = CGRect(x: last.x - 2, y: last.y - 2, width: 4, height: 4)
                context.fill(Path(ellipseIn: dotRect), with: .color(strokeColor))
            }
        }
        .frame(width: 78, height: 18)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Live bitrate trend")
        .accessibilityValue("\(health.label), \(Int((samples.last ?? 0).rounded())) kbps")
    }
}
