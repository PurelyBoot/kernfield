import AppKit
import SwiftUI

struct TorqueGraphDigitizerSheet: View {
    let image: NSImage
    let onApply: ([FormulaStudentTorquePoint]) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var rpmMin = 0.0
    @State private var rpmMax = 18_000.0
    @State private var torqueMin = 0.0
    @State private var torqueMax = 30.0
    @State private var plotLeft = 0.12
    @State private var plotRight = 0.96
    @State private var plotTop = 0.08
    @State private var plotBottom = 0.90
    @State private var selectedColor: NSColor?
    @State private var detectedPoints: [FormulaStudentTorquePoint] = []
    @State private var message = L("Set the plot bounds and click the torque trace to sample its color.")

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Digitize motor torque curve")
                .font(.title2.weight(.semibold))
            Text("Calibrate the plot rectangle and axis limits. Click a colored pixel on the curve; Kernfield follows that color across the image. Review the detected points before applying them.")
                .font(.callout)
                .foregroundStyle(.secondary)

            HStack(alignment: .top, spacing: 16) {
                GeometryReader { geometry in
                    let imageRect = fittedImageRect(imageSize: displayImageSize, container: geometry.size)
                    ZStack(alignment: .topLeading) {
                        Color.black.opacity(0.04)
                        Image(nsImage: image)
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: .fit)
                            .frame(width: imageRect.width, height: imageRect.height)
                            .position(x: imageRect.midX, y: imageRect.midY)
                        Rectangle()
                            .stroke(.red, style: StrokeStyle(lineWidth: 1.5, dash: [5, 3]))
                            .frame(width: imageRect.width * (plotRight - plotLeft), height: imageRect.height * (plotBottom - plotTop))
                            .position(x: imageRect.minX + imageRect.width * (plotLeft + plotRight) / 2, y: imageRect.minY + imageRect.height * (plotTop + plotBottom) / 2)
                        if let selectedColor {
                            Circle()
                                .fill(Color(nsColor: selectedColor))
                                .frame(width: 14, height: 14)
                                .overlay(Circle().stroke(.white, lineWidth: 2))
                                .position(x: imageRect.minX + imageRect.width * selectedSample.x, y: imageRect.minY + imageRect.height * selectedSample.y)
                        }
                    }
                    .contentShape(Rectangle())
                    .gesture(SpatialTapGesture().onEnded { value in
                        let p = normalizedImagePoint(value.location, imageRect: imageRect)
                        guard p.x >= 0, p.x <= 1, p.y >= 0, p.y <= 1,
                              let color = TorqueGraphImageDigitizer.color(at: p, in: image) else { return }
                        selectedSample = p
                        selectedColor = color
                        detectedPoints = []
                        message = L("Curve color sampled. Adjust plot bounds, then detect the curve.")
                    })
                }
                .frame(minWidth: 420, minHeight: 340)
                .clipped()

                Form {
                    Section("Axes") {
                        valueRow(L("RPM at left"), value: $rpmMin)
                        valueRow(L("RPM at right"), value: $rpmMax)
                        valueRow(L("Torque at bottom [Nm]"), value: $torqueMin)
                        valueRow(L("Torque at top [Nm]"), value: $torqueMax)
                    }
                    Section("Plot bounds · image fractions") {
                        valueRow(L("Left"), value: $plotLeft)
                        valueRow(L("Right"), value: $plotRight)
                        valueRow(L("Top"), value: $plotTop)
                        valueRow(L("Bottom"), value: $plotBottom)
                    }
                    Section("Curve color") {
                        HStack {
                            RoundedRectangle(cornerRadius: 3)
                            .fill(selectedColor.map { Color(nsColor: $0) } ?? .clear)
                                .frame(width: 22, height: 16)
                                .overlay(RoundedRectangle(cornerRadius: 3).stroke(.secondary.opacity(0.5)))
                            Text(selectedColor == nil ? "Click the curve in the image" : "Sample selected")
                                .font(.caption)
                        }
                        Button("Detect curve", systemImage: "wand.and.stars") { detectCurve() }
                            .disabled(selectedColor == nil || rpmMax <= rpmMin || torqueMax <= torqueMin)
                    }
                }
                .formStyle(.grouped)
                .frame(width: 280)
            }

            HStack {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(detectedPoints.isEmpty ? Color.secondary : Color.green)
                    .lineLimit(2)
                Spacer()
                if !detectedPoints.isEmpty {
                    Text("\(detectedPoints.count) points")
                        .font(.caption.monospacedDigit())
                }
            }

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Apply detected curve", systemImage: "checkmark") {
                    onApply(detectedPoints)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(detectedPoints.count < 4)
            }
        }
        .padding(20)
        .frame(minWidth: 850, minHeight: 580)
    }

    @State private var selectedSample = CGPoint(x: 0.5, y: 0.5)

    private var displayImageSize: CGSize {
        if image.size.width > 1, image.size.height > 1 { return image.size }
        if let representation = image.representations.first,
           representation.pixelsWide > 0, representation.pixelsHigh > 0 {
            return CGSize(width: representation.pixelsWide, height: representation.pixelsHigh)
        }
        return CGSize(width: 4, height: 3)
    }

    private func valueRow(_ title: String, value: Binding<Double>) -> some View {
        HStack {
            Text(title).font(.caption)
            Spacer(minLength: 4)
            TextField(title, value: value, format: .number.precision(.fractionLength(3)))
                .textFieldStyle(.roundedBorder)
                .frame(width: 84)
        }
    }

    private func detectCurve() {
        guard let selectedColor else { return }
        let bounds = TorqueGraphImageDigitizer.Bounds(left: plotLeft, right: plotRight, top: plotTop, bottom: plotBottom)
        let detected = TorqueGraphImageDigitizer.extract(
            image: image,
            sampledColor: selectedColor,
            bounds: bounds,
            rpmRange: rpmMin...rpmMax,
            torqueRange: torqueMin...torqueMax
        )
        detectedPoints = detected
        message = detected.count >= 4
            ? L("Detected \(detected.count) points. Check the axes and curve overlay, then apply.")
            : L("Too few curve pixels found. Click directly on a saturated curve line or refine the plot bounds.")
    }

    private func fittedImageRect(imageSize: CGSize, container: CGSize) -> CGRect {
        let size = CGSize(width: max(imageSize.width, 1), height: max(imageSize.height, 1))
        let scale = min(container.width / size.width, container.height / size.height)
        let width = size.width * scale, height = size.height * scale
        return CGRect(x: (container.width - width) / 2, y: (container.height - height) / 2, width: width, height: height)
    }

    private func normalizedImagePoint(_ point: CGPoint, imageRect: CGRect) -> CGPoint {
        CGPoint(x: (point.x - imageRect.minX) / imageRect.width, y: (point.y - imageRect.minY) / imageRect.height)
    }
}

private enum TorqueGraphImageDigitizer {
    struct Bounds {
        var left: Double
        var right: Double
        var top: Double
        var bottom: Double
    }

    static func color(at point: CGPoint, in image: NSImage) -> NSColor? {
        guard let bitmap = bitmap(image) else { return nil }
        let x = min(bitmap.pixelsWide - 1, max(0, Int(point.x * CGFloat(bitmap.pixelsWide))))
        let yTop = min(bitmap.pixelsHigh - 1, max(0, Int(point.y * CGFloat(bitmap.pixelsHigh))))
        return bitmap.colorAt(x: x, y: bitmap.pixelsHigh - yTop - 1)?.usingColorSpace(.deviceRGB)
    }

    static func extract(
        image: NSImage,
        sampledColor: NSColor,
        bounds: Bounds,
        rpmRange: ClosedRange<Double>,
        torqueRange: ClosedRange<Double>
    ) -> [FormulaStudentTorquePoint] {
        guard let bitmap = bitmap(image), bounds.left < bounds.right, bounds.top < bounds.bottom,
              let target = components(sampledColor), target.saturation > 0.18 else { return [] }
        let width = bitmap.pixelsWide, height = bitmap.pixelsHigh
        let x0 = min(width - 1, max(0, Int(bounds.left * Double(width))))
        let x1 = min(width - 1, max(x0 + 1, Int(bounds.right * Double(width))))
        let y0 = min(height - 1, max(0, Int(bounds.top * Double(height))))
        let y1 = min(height - 1, max(y0 + 1, Int(bounds.bottom * Double(height))))
        let strideX = max(1, (x1 - x0) / 600)
        var raw: [(x: Double, y: Double)] = []
        for x in Swift.stride(from: x0, through: x1, by: strideX) {
            var ys: [Int] = []
            for yTop in y0...y1 {
                guard let color = bitmap.colorAt(x: x, y: height - yTop - 1)?.usingColorSpace(.deviceRGB),
                      let c = components(color), c.saturation > 0.18 else { continue }
                let distance = hypot(hypot(c.red - target.red, c.green - target.green), c.blue - target.blue)
                if distance < 0.30 { ys.append(yTop) }
            }
            guard !ys.isEmpty else { continue }
            ys.sort()
            raw.append((Double(x), Double(ys[ys.count / 2])))
        }
        guard raw.count >= 12 else { return [] }

        // Bin by horizontal position to suppress small grid/anti-aliasing fragments.
        let desiredCount = min(48, max(12, raw.count / 3))
        var result: [FormulaStudentTorquePoint] = []
        for bin in 0..<desiredCount {
            let lower = Double(x0) + Double(x1 - x0) * Double(bin) / Double(desiredCount)
            let upper = Double(x0) + Double(x1 - x0) * Double(bin + 1) / Double(desiredCount)
            let values = raw.filter { $0.x >= lower && $0.x < upper }
            guard !values.isEmpty else { continue }
            let x = values.map(\.x).reduce(0, +) / Double(values.count)
            let y = values.map(\.y).sorted()[values.count / 2]
            let xFraction = (x - Double(x0)) / Double(max(1, x1 - x0))
            let yFraction = 1 - (y - Double(y0)) / Double(max(1, y1 - y0))
            result.append(.init(
                rpm: rpmRange.lowerBound + xFraction * (rpmRange.upperBound - rpmRange.lowerBound),
                torqueNm: torqueRange.lowerBound + yFraction * (torqueRange.upperBound - torqueRange.lowerBound)
            ))
        }
        return result
    }

    private static func bitmap(_ image: NSImage) -> NSBitmapImageRep? {
        var rect = CGRect(origin: .zero, size: image.size)
        guard let cgImage = image.cgImage(forProposedRect: &rect, context: nil, hints: nil) else { return nil }
        return NSBitmapImageRep(cgImage: cgImage)
    }

    private static func components(_ color: NSColor) -> (red: Double, green: Double, blue: Double, saturation: Double)? {
        guard let c = color.usingColorSpace(.deviceRGB) else { return nil }
        let maxC = max(c.redComponent, c.greenComponent, c.blueComponent)
        let minC = min(c.redComponent, c.greenComponent, c.blueComponent)
        let saturation = maxC > 0 ? (maxC - minC) / maxC : 0
        return (Double(c.redComponent), Double(c.greenComponent), Double(c.blueComponent), Double(saturation))
    }
}
