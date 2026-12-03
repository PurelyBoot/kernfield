import SwiftUI

/// Live projection of the same meridional samples exported for CAD.
struct RocketNozzleSchematicView: View {
    let settings: RocketEngineSettings
    var performance: RocketPerformanceResult? = nil

    var body: some View {
        let contour = RocketNozzleContourBuilder.build(settings: settings, performance: performance,
                                                        kind: settings.nozzleContourKind)
        Canvas { context, size in
            let points = contour.points
            guard let first = points.first, let last = points.last,
                  let throat = points.min(by: { $0.rMillimetres < $1.rMillimetres }) else { return }
            let maxRadius = points.map(\.rMillimetres).max() ?? 1
            let length = max(1, last.xMillimetres - first.xMillimetres)
            let scale = min((size.width - 70) / CGFloat(length), (size.height - 60) / CGFloat(2 * maxRadius))
            let mid = size.height * 0.49
            func upper(_ point: RocketNozzlePoint) -> CGPoint {
                CGPoint(x: 18 + CGFloat(point.xMillimetres - first.xMillimetres) * scale,
                        y: mid - CGFloat(point.rMillimetres) * scale)
            }
            func lower(_ point: RocketNozzlePoint) -> CGPoint {
                CGPoint(x: 18 + CGFloat(point.xMillimetres - first.xMillimetres) * scale,
                        y: mid + CGFloat(point.rMillimetres) * scale)
            }
            var wall = Path(), fill = Path()
            wall.move(to: upper(first)); fill.move(to: upper(first))
            for point in points.dropFirst() { wall.addLine(to: upper(point)); fill.addLine(to: upper(point)) }
            for point in points.reversed() { fill.addLine(to: lower(point)) }
            fill.closeSubpath()
            context.fill(fill, with: .color(.teal.opacity(0.14)))
            context.stroke(wall, with: .color(.primary), lineWidth: 2)
            var bottom = Path(); bottom.move(to: lower(first))
            for point in points.dropFirst() { bottom.addLine(to: lower(point)) }
            context.stroke(bottom, with: .color(.primary), lineWidth: 2)
            var axis = Path(); axis.move(to: CGPoint(x: 14, y: mid))
            axis.addLine(to: CGPoint(x: upper(last).x + 8, y: mid))
            context.stroke(axis, with: .color(.secondary.opacity(0.5)), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
            var throatTick = Path(); throatTick.move(to: upper(throat)); throatTick.addLine(to: lower(throat))
            context.stroke(throatTick, with: .color(.orange), lineWidth: 1.5)
            var exitTick = Path(); exitTick.move(to: upper(last)); exitTick.addLine(to: lower(last))
            context.stroke(exitTick, with: .color(.cyan), lineWidth: 1.5)
            context.draw(Text("Dt").font(.caption2).foregroundStyle(.orange), at: CGPoint(x: upper(throat).x + 11, y: mid))
            context.draw(Text("De").font(.caption2).foregroundStyle(.cyan), at: CGPoint(x: upper(last).x + 13, y: mid))
            let caption = Text(String(format: "Dt %.1f mm · ε %.2f · De %.1f mm · L %.3f m",
                                      2 * contour.throatRadiusMillimetres,
                                      performance?.expansionRatio ?? settings.expansionRatio,
                                      2 * contour.exitRadiusMillimetres,
                                      contour.lengthMillimetres / 1_000))
                .font(.caption2.monospaced()).foregroundStyle(.secondary)
            context.draw(caption, at: CGPoint(x: size.width / 2, y: size.height - 10), anchor: .center)
        }
        .accessibilityLabel("Rocket chamber and actual sampled nozzle wall contour")
    }
}
