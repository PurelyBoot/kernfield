import SwiftUI

struct RocketPlumeFieldView: View {
    let plume: RocketPlumeSketch2D
    @State private var quantity: RocketPlumeQuantity = .velocity

    static func color(_ t: Double) -> Color {
        Color(hue: 0.67 * (1 - min(1, max(0, t))), saturation: 0.95, brightness: 0.95)
    }

    var body: some View {
        let values = plume.samples.map { Double($0.value(quantity)) }
        let lower = values.min() ?? 0
        let upper = max(lower + 1e-6, values.max() ?? 1)
        VStack(alignment: .leading, spacing: 8) {
            Picker("Color by", selection: $quantity) {
                ForEach(RocketPlumeQuantity.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 360)
            Canvas { context, size in
                let dx = size.width / CGFloat(max(1, plume.columns - 1))
                let dy = size.height / CGFloat(max(1, 2 * (plume.rows - 1)))
                for sample in plume.samples {
                    let x = CGFloat(sample.x / plume.maximumX) * size.width
                    let offset = CGFloat(sample.r / plume.maximumRadius) * size.height / 2
                    let t = (Double(sample.value(quantity)) - lower) / (upper - lower)
                    let color = Self.color(t)
                    context.fill(Path(CGRect(x: x, y: size.height / 2 - offset - dy, width: dx + 1, height: dy + 1)), with: .color(color))
                    context.fill(Path(CGRect(x: x, y: size.height / 2 + offset, width: dx + 1, height: dy + 1)), with: .color(color))
                }
                var axis = Path()
                axis.move(to: CGPoint(x: 0, y: size.height / 2))
                axis.addLine(to: CGPoint(x: size.width, y: size.height / 2))
                context.stroke(axis, with: .color(.white.opacity(0.35)), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
            }
            .accessibilityElement()
            .accessibilityLabel(L("Exhaust plume field"))
            .accessibilityAddTraits(.isImage)
            .frame(height: 200)
            .background(Color(red: 0.035, green: 0.055, blue: 0.09))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            RocketFieldLegend(scale: RocketFieldScale(lower: lower, upper: upper, unit: quantity.unit), color: Self.color)
            Text(String(format: L("Exit at left · axial length %.2f m · mirrored radial section"), plume.maximumX))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}
