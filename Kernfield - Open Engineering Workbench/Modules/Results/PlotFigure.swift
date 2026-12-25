//
//  PlotFigure.swift
//  Kernfield - Open Engineering Workbench
//
//  Charts for reports and papers: one layout, drawn as SVG or as vector PDF.
//

import AppKit
import Foundation
import UniformTypeIdentifiers

struct PlotFigure: Equatable, Sendable {
    struct Series: Equatable, Sendable {
        var name: String
        var points: [SIMD2<Double>]
        var isDashed = false
    }
    struct Bar: Equatable, Sendable {
        var name: String
        var value: Double
    }

    var title: String
    var xLabel: String
    var yLabel: String
    /// Curves; a gap is a point whose y is not finite.
    var series: [Series] = []
    /// Horizontal bars instead of curves.
    var bars: [Bar] = []
    var isLogarithmic = false

    /// Categorical order of the reference palette, validated for colour vision deficiency on white.
    static let colors = ["#257de0", "#f47230", "#00b894", "#f2a600", "#ee7fac", "#008a17", "#6a4ce2", "#ec4647"]
    static let dashes: [[Double]] = [[], [6, 3], [2, 2], [8, 3, 2, 3]]

    // MARK: Layout

    fileprivate enum Anchor: String { case start, middle, end }
    fileprivate protocol Canvas {
        mutating func line(_ points: [SIMD2<Double>], color: String, width: Double, dash: [Double])
        mutating func rect(_ origin: SIMD2<Double>, _ size: SIMD2<Double>, color: String)
        mutating func text(_ string: String, at: SIMD2<Double>, size: Double, color: String, anchor: Anchor, bold: Bool, turned: Bool)
    }

    /// Round steps that cover a range with about `count` intervals.
    static func ticks(_ low: Double, _ high: Double, count: Int = 6) -> [Double] {
        guard high > low, low.isFinite, high.isFinite else { return [low] }
        let raw = (high - low) / Double(max(count, 1)), power = pow(10, floor(log10(raw)))
        let step = [1, 2, 2.5, 5, 10].map { $0 * power }.first { $0 >= raw * 0.999 } ?? raw
        let first = (low / step - 1e-9).rounded(.up), last = (high / step + 1e-9).rounded(.down)
        guard last >= first else { return [low, high] }
        return stride(from: first, through: last, by: 1).map { $0 * step }
    }

    static func label(_ value: Double, step: Double) -> String {
        if value == 0 || abs(value) < abs(step) * 1e-6 { return "0" }
        if abs(value) >= 1e5 || abs(step) < 1e-4 { return String(format: "%.3g", value) }
        let digits = max(0, min(6, Int(ceil(-log10(abs(step)) - 1e-9)) + (abs(step * pow(10, ceil(-log10(abs(step))))).truncatingRemainder(dividingBy: 1) > 1e-6 ? 1 : 0)))
        return String(format: "%.\(digits)f", value)
    }

    private func draw<C: Canvas>(on canvas: inout C, size: SIMD2<Double>) {
        let ink = "#0b0b0b", soft = "#52514e", grid = "#e1e0d9"
        canvas.rect(.zero, size, color: "#ffffff")
        canvas.text(title, at: SIMD2(16, 24), size: 13, color: ink, anchor: .start, bold: true, turned: false)
        if !bars.isEmpty { drawBars(on: &canvas, size: size, ink: ink, soft: soft, grid: grid); return }
        let finite = series.map { $0.points.filter { $0.x.isFinite && $0.y.isFinite && (!isLogarithmic || $0.y > 0) } }
        let all = finite.flatMap { $0 }
        guard let first = all.first else { return }
        func y(_ v: Double) -> Double { isLogarithmic ? log10(v) : v }
        var low = SIMD2(first.x, y(first.y)), high = low
        for p in all { low = SIMD2(min(low.x, p.x), min(low.y, y(p.y))); high = SIMD2(max(high.x, p.x), max(high.y, y(p.y))) }
        if high.x <= low.x { high.x = low.x + 1 }
        if high.y - low.y < max(abs(high.y), 1e-12) * 1e-9 { low.y -= max(abs(low.y) * 0.05, 1e-9); high.y += max(abs(high.y) * 0.05, 1e-9) }
        let yTicks = isLogarithmic ? stride(from: floor(low.y), through: ceil(high.y), by: 1).map { $0 } : Self.ticks(low.y, high.y)
        let step = yTicks.count > 1 ? yTicks[1] - yTicks[0] : 1
        low.y = min(low.y, yTicks.first ?? low.y)
        high.y = max(high.y, yTicks.last ?? high.y)
        if !isLogarithmic { let pad = (high.y - low.y) * 0.03; low.y -= pad; high.y += pad }

        let hasLegend = series.count > 1
        let left = 74.0, right = size.x - 20, top = hasLegend ? 62.0 : 42.0, bottom = size.y - 50
        func place(_ p: SIMD2<Double>) -> SIMD2<Double> {
            SIMD2(left + (p.x - low.x) / (high.x - low.x) * (right - left), bottom - (p.y - low.y) / (high.y - low.y) * (bottom - top))
        }
        for t in yTicks where t >= low.y - 1e-12 && t <= high.y + 1e-12 {
            let at = place(SIMD2(low.x, t)).y
            canvas.line([SIMD2(left, at), SIMD2(right, at)], color: grid, width: 0.75, dash: [])
            let text = isLogarithmic ? String(format: "1e%.0f", t) : Self.label(t, step: step)
            canvas.text(text, at: SIMD2(left - 7, at + 3.5), size: 10, color: soft, anchor: .end, bold: false, turned: false)
        }
        let xTicks = Self.ticks(low.x, high.x), xStep = xTicks.count > 1 ? xTicks[1] - xTicks[0] : 1
        for t in xTicks {
            let at = place(SIMD2(t, low.y)).x
            canvas.line([SIMD2(at, bottom), SIMD2(at, bottom + 4)], color: soft, width: 0.75, dash: [])
            canvas.text(Self.label(t, step: xStep), at: SIMD2(at, bottom + 17), size: 10, color: soft, anchor: .middle, bold: false, turned: false)
        }
        canvas.line([SIMD2(left, bottom), SIMD2(right, bottom)], color: soft, width: 1, dash: [])
        canvas.text(xLabel, at: SIMD2((left + right) / 2, size.y - 14), size: 11, color: ink, anchor: .middle, bold: false, turned: false)
        canvas.text(yLabel, at: SIMD2(18, (top + bottom) / 2), size: 11, color: ink, anchor: .middle, bold: false, turned: true)

        for (k, s) in series.enumerated() {
            let color = Self.colors[k % Self.colors.count]
            let dash = s.isDashed ? Self.dashes[1] : Self.dashes[(k / Self.colors.count) % Self.dashes.count]
            var run: [SIMD2<Double>] = []
            for p in s.points + [SIMD2(.nan, .nan)] {
                if p.x.isFinite, p.y.isFinite, !isLogarithmic || p.y > 0 {
                    run.append(place(SIMD2(p.x, y(p.y))))
                } else {
                    if run.count > 1 { canvas.line(run, color: color, width: 2, dash: dash) }
                    run = []
                }
            }
        }
        if hasLegend {
            var x = left
            for (k, s) in series.enumerated() {
                let width = Self.textWidth(s.name, size: 10.5) + 42
                if x + width > right, x > left { break }
                canvas.line([SIMD2(x, 46), SIMD2(x + 18, 46)], color: Self.colors[k % Self.colors.count], width: 2, dash: s.isDashed ? Self.dashes[1] : [])
                canvas.text(s.name, at: SIMD2(x + 23, 49.5), size: 10.5, color: ink, anchor: .start, bold: false, turned: false)
                x += width
            }
        }
    }

    private func drawBars<C: Canvas>(on canvas: inout C, size: SIMD2<Double>, ink: String, soft: String, grid: String) {
        let names = bars.map { Self.textWidth($0.name, size: 11) }.max() ?? 0
        let left = min(size.x * 0.4, names + 30), right = size.x - 70, top = 42.0, bottom = size.y - 46
        let low = min(0, bars.map(\.value).min() ?? 0), high = max(0, bars.map(\.value).max() ?? 0)
        let span = high > low ? high - low : 1
        let from = low < 0 ? low - span * 0.12 : low, to = high > 0 ? high + span * 0.02 : high
        func x(_ v: Double) -> Double { left + (v - from) / max(to - from, 1e-30) * (right - left) }
        let ticks = Self.ticks(from, to, count: 5), step = ticks.count > 1 ? ticks[1] - ticks[0] : 1
        for t in ticks {
            canvas.line([SIMD2(x(t), top), SIMD2(x(t), bottom)], color: grid, width: 0.75, dash: [])
            canvas.text(Self.label(t, step: step), at: SIMD2(x(t), bottom + 15), size: 10, color: soft, anchor: .middle, bold: false, turned: false)
        }
        let row = (bottom - top) / Double(max(bars.count, 1)), height = min(22, row * 0.66)
        for (k, bar) in bars.enumerated() {
            let middle = top + row * (Double(k) + 0.5)
            canvas.rect(SIMD2(min(x(0), x(bar.value)), middle - height / 2), SIMD2(max(abs(x(bar.value) - x(0)), 0.5), height), color: Self.colors[0])
            canvas.text(bar.name, at: SIMD2(left - 10, middle + 4), size: 11, color: ink, anchor: .end, bold: false, turned: false)
            canvas.text(String(format: "%.3g", bar.value), at: SIMD2(x(bar.value) + (bar.value < 0 ? -5 : 5), middle + 3.5), size: 10, color: ink,
                        anchor: bar.value < 0 ? .end : .start, bold: false, turned: false)
        }
        canvas.line([SIMD2(x(0), top), SIMD2(x(0), bottom)], color: soft, width: 1, dash: [])
        canvas.text(xLabel, at: SIMD2((left + right) / 2, size.y - 12), size: 11, color: ink, anchor: .middle, bold: false, turned: false)
    }

    private static func textWidth(_ string: String, size: Double) -> Double {
        Double((string as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: size)]).width)
    }

    // MARK: SVG

    private struct SVGCanvas: Canvas {
        var body = ""
        private func n(_ v: Double) -> String { String(format: "%.2f", v) }
        private func escaped(_ s: String) -> String {
            s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
        }
        mutating func line(_ points: [SIMD2<Double>], color: String, width: Double, dash: [Double]) {
            let path = points.map { "\(n($0.x)),\(n($0.y))" }.joined(separator: " ")
            let pattern = dash.isEmpty ? "" : " stroke-dasharray=\"\(dash.map(n).joined(separator: " "))\""
            body += "<polyline points=\"\(path)\" fill=\"none\" stroke=\"\(color)\" stroke-width=\"\(n(width))\" stroke-linejoin=\"round\"\(pattern)/>\n"
        }
        mutating func rect(_ origin: SIMD2<Double>, _ size: SIMD2<Double>, color: String) {
            body += "<rect x=\"\(n(origin.x))\" y=\"\(n(origin.y))\" width=\"\(n(size.x))\" height=\"\(n(size.y))\" fill=\"\(color)\"/>\n"
        }
        mutating func text(_ string: String, at: SIMD2<Double>, size: Double, color: String, anchor: Anchor, bold: Bool, turned: Bool) {
            let turn = turned ? " transform=\"rotate(-90 \(n(at.x)) \(n(at.y)))\"" : ""
            body += "<text x=\"\(n(at.x))\" y=\"\(n(at.y))\" font-size=\"\(n(size))\" fill=\"\(color)\" text-anchor=\"\(anchor.rawValue)\"\(bold ? " font-weight=\"600\"" : "")\(turn)>\(escaped(string))</text>\n"
        }
    }

    func svg(size: SIMD2<Double> = SIMD2(640, 400)) -> String {
        var canvas = SVGCanvas()
        draw(on: &canvas, size: size)
        return "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"\(Int(size.x))\" height=\"\(Int(size.y))\" viewBox=\"0 0 \(Int(size.x)) \(Int(size.y))\" font-family=\"Helvetica Neue, Helvetica, Arial, sans-serif\">\n"
            + canvas.body + "</svg>\n"
    }

    // MARK: PDF

    private struct PDFCanvas: Canvas {
        let context: CGContext
        let height: Double
        private func color(_ hex: String) -> CGColor {
            let v = UInt32(hex.dropFirst(), radix: 16) ?? 0
            return CGColor(srgbRed: Double(v >> 16 & 255) / 255, green: Double(v >> 8 & 255) / 255, blue: Double(v & 255) / 255, alpha: 1)
        }
        private func point(_ p: SIMD2<Double>) -> CGPoint { CGPoint(x: p.x, y: height - p.y) }
        mutating func line(_ points: [SIMD2<Double>], color: String, width: Double, dash: [Double]) {
            guard let first = points.first else { return }
            context.setStrokeColor(self.color(color))
            context.setLineWidth(width)
            context.setLineJoin(.round)
            context.setLineDash(phase: 0, lengths: dash.map { CGFloat($0) })
            context.move(to: point(first))
            for p in points.dropFirst() { context.addLine(to: point(p)) }
            context.strokePath()
        }
        mutating func rect(_ origin: SIMD2<Double>, _ size: SIMD2<Double>, color: String) {
            context.setFillColor(self.color(color))
            context.fill(CGRect(x: origin.x, y: height - origin.y - size.y, width: size.x, height: size.y))
        }
        mutating func text(_ string: String, at: SIMD2<Double>, size: Double, color: String, anchor: Anchor, bold: Bool, turned: Bool) {
            let font = NSFont.systemFont(ofSize: size, weight: bold ? .semibold : .regular)
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: string, attributes: [.font: font, NSAttributedString.Key(kCTForegroundColorAttributeName as String): self.color(color)]))
            let width = CTLineGetTypographicBounds(line, nil, nil, nil)
            context.saveGState()
            context.translateBy(x: at.x, y: height - at.y)
            if turned { context.rotate(by: .pi / 2) }
            context.textPosition = CGPoint(x: anchor == .start ? 0 : anchor == .middle ? -width / 2 : -width, y: 0)
            CTLineDraw(line, context)
            context.restoreGState()
        }
    }

    func pdf(size: SIMD2<Double> = SIMD2(640, 400)) -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: size.x, height: size.y)
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: &box, [kCGPDFContextTitle: title, kCGPDFContextCreator: "Kernfield"] as CFDictionary) else { return Data() }
        context.beginPDFPage(nil)
        var canvas = PDFCanvas(context: context, height: size.y)
        draw(on: &canvas, size: size)
        context.endPDFPage()
        context.closePDF()
        return data as Data
    }

    // MARK: CSV and saving

    var csv: String {
        func clean(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
        if !bars.isEmpty { return ([clean(yLabel.isEmpty ? title : yLabel) + "," + clean(xLabel)] + bars.map { clean($0.name) + "," + String($0.value) }).joined(separator: "\n") + "\n" }
        var rows = [clean(L("Curve")) + "," + clean(xLabel) + "," + clean(yLabel)]
        for s in series { for p in s.points where p.y.isFinite { rows.append(clean(s.name) + ",\(p.x),\(p.y)") } }
        return rows.joined(separator: "\n") + "\n"
    }

    enum Format: String, CaseIterable, Identifiable {
        case pdf, svg, csv
        var id: String { rawValue }
        var type: UTType { self == .pdf ? .pdf : self == .svg ? .svg : .commaSeparatedText }
    }

    func data(_ format: Format) -> Data {
        switch format {
        case .pdf: return pdf()
        case .svg: return Data(svg().utf8)
        case .csv: return Data(csv.utf8)
        }
    }
}
