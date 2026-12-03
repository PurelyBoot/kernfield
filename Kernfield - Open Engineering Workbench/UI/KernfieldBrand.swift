// Kernfield's field-and-core mark, drawn as vectors at every UI size.
import SwiftUI

enum KernfieldPalette {
    static let teal = Color(red: 0.17, green: 0.83, blue: 0.70)
    static let blue = Color(red: 0.29, green: 0.62, blue: 0.94)
    static let amber = Color(red: 1.00, green: 0.72, blue: 0.31)

    static func sidebar(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.075, green: 0.105, blue: 0.145)
            : Color(red: 0.925, green: 0.955, blue: 0.965)
    }

    static func workspace(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.105, green: 0.125, blue: 0.155)
            : Color(red: 0.975, green: 0.985, blue: 0.99)
    }
}

struct KernfieldBrandMark: View {
    var body: some View {
        Canvas { context, size in
            let s = min(size.width, size.height)
            let x = (size.width - s) / 2
            let y = (size.height - s) / 2
            let rect = CGRect(x: x, y: y, width: s, height: s)
            context.fill(
                Path(roundedRect: rect, cornerRadius: s * 0.23),
                with: .color(Color(red: 0.07, green: 0.12, blue: 0.18))
            )

            func point(_ px: CGFloat, _ py: CGFloat) -> CGPoint {
                CGPoint(x: x + px * s, y: y + py * s)
            }

            var field = Path()
            field.move(to: point(0.50, 0.14))
            field.addLines([
                point(0.79, 0.31), point(0.79, 0.69), point(0.50, 0.86),
                point(0.21, 0.69), point(0.21, 0.31), point(0.50, 0.14)
            ])
            context.stroke(field, with: .color(KernfieldPalette.blue.opacity(0.78)), style: StrokeStyle(lineWidth: s * 0.035, lineJoin: .round))

            var stem = Path()
            stem.move(to: point(0.38, 0.30))
            stem.addLine(to: point(0.38, 0.70))
            context.stroke(stem, with: .color(.white), style: StrokeStyle(lineWidth: s * 0.085, lineCap: .round))

            var arms = Path()
            arms.move(to: point(0.39, 0.51))
            arms.addLine(to: point(0.64, 0.30))
            arms.move(to: point(0.43, 0.49))
            arms.addLine(to: point(0.65, 0.70))
            context.stroke(arms, with: .color(KernfieldPalette.teal), style: StrokeStyle(lineWidth: s * 0.078, lineCap: .round, lineJoin: .round))

            context.fill(Path(ellipseIn: CGRect(x: x + s * 0.74, y: y + s * 0.16, width: s * 0.085, height: s * 0.085)), with: .color(KernfieldPalette.amber))
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityLabel("Kernfield")
    }
}
