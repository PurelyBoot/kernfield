//
//  ResultsVideoOverlay.swift
//  Kernfield - Open Engineering Workbench
//

import AppKit

/// Drawn on every frame of a time-series video: the colour scale of the
/// shown field (right edge) and, for CFD, a small inlet-speed-over-time chart
/// with the current instant marked (top left), so the viewer sees when the
/// air flows how fast.
enum ResultsVideoOverlay {
    struct Legend {
        var label: String
        var unit: String
        var minimum: Float
        var maximum: Float
        var style: FieldColormapStyle
    }

    static func legend(of frame: ResultsMeshData) -> Legend {
        let source = frame.legendSource
        return Legend(label: source.scalarLabel, unit: source.scalarUnit,
                      minimum: source.minScalar, maximum: source.maxScalar, style: source.colormapStyle)
    }

    /// Draws into the current graphics context (call between lockFocus/unlockFocus).
    static func draw(
        in size: NSSize, legend: Legend?, inflow: CFDInflowHistory?, time: Double, timeRange: ClosedRange<Double>
    ) {
        let unit = min(size.width, size.height)
        if let legend { drawLegend(legend, in: size, unit: unit) }
        if let inflow, !inflow.points.isEmpty { drawInflowChart(inflow, in: size, unit: unit, time: time, timeRange: timeRange) }
    }

    private static func panel(_ rect: NSRect, unit: CGFloat) {
        NSColor(calibratedWhite: 1, alpha: 0.8).setFill()
        NSBezierPath(roundedRect: rect, xRadius: unit * 0.012, yRadius: unit * 0.012).fill()
    }

    private static func attributes(_ size: CGFloat, bold: Bool = false) -> [NSAttributedString.Key: Any] {
        [.font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: bold ? .semibold : .regular),
         .foregroundColor: NSColor(calibratedWhite: 0.12, alpha: 1)]
    }

    private static func format(_ value: Double) -> String {
        let a = abs(value)
        if a == 0 { return "0" }
        if a >= 1000 || a < 0.01 { return String(format: "%.3g", value) }
        return String(format: a >= 100 ? "%.0f" : (a >= 10 ? "%.1f" : "%.2f"), value)
    }

    private static func drawLegend(_ legend: Legend, in size: NSSize, unit: CGFloat) {
        let font = max(11, unit * 0.028)
        let barWidth = unit * 0.03
        let barHeight = size.height * 0.5
        let labels = (0...4).map { i -> String in
            let t = Double(i) / 4
            return format(Double(legend.minimum) + (Double(legend.maximum) - Double(legend.minimum)) * t)
        }
        let labelWidth = labels.map { ($0 as NSString).size(withAttributes: attributes(font)).width }.max() ?? 0
        let title = legend.unit.isEmpty ? legend.label : "\(legend.label) [\(legend.unit)]"
        let titleSize = (title as NSString).size(withAttributes: attributes(font, bold: true))
        let pad = font * 0.6
        let contentWidth = max(barWidth + pad + labelWidth, titleSize.width)
        let panelRect = NSRect(
            x: size.width - contentWidth - 3 * pad,
            y: (size.height - barHeight) / 2 - 2 * pad,
            width: contentWidth + 2 * pad,
            height: barHeight + titleSize.height + 4 * pad)
        panel(panelRect, unit: unit)
        let barRect = NSRect(x: panelRect.minX + pad, y: panelRect.minY + 2 * pad, width: barWidth, height: barHeight)
        let steps = 64
        for i in 0..<steps {
            let t = Float(i) / Float(steps - 1)
            FieldColormap.color(normalized: t, style: legend.style).setFill()
            NSRect(x: barRect.minX, y: barRect.minY + barHeight * CGFloat(i) / CGFloat(steps),
                   width: barWidth, height: barHeight / CGFloat(steps) + 0.5).fill()
        }
        NSColor(calibratedWhite: 0.2, alpha: 1).setStroke()
        NSBezierPath(rect: barRect).stroke()
        for (i, text) in labels.enumerated() {
            let y = barRect.minY + barHeight * CGFloat(i) / 4
            let h = (text as NSString).size(withAttributes: attributes(font)).height
            (text as NSString).draw(at: NSPoint(x: barRect.maxX + pad, y: y - h / 2), withAttributes: attributes(font))
        }
        (title as NSString).draw(at: NSPoint(x: panelRect.minX + pad, y: barRect.maxY + pad), withAttributes: attributes(font, bold: true))
    }

    private static func drawInflowChart(
        _ inflow: CFDInflowHistory, in size: NSSize, unit: CGFloat, time: Double, timeRange: ClosedRange<Double>
    ) {
        let font = max(10, unit * 0.025)
        let pad = font * 0.6
        let width = max(size.width * 0.28, 180)
        let height = max(size.height * 0.2, 110)
        let panelRect = NSRect(x: pad * 1.5, y: size.height - height - pad * 1.5, width: width, height: height)
        panel(panelRect, unit: unit)

        let current = inflow.speed(at: time)
        let title = L("Inflow velocity") + String(format: "  %@ m/s", format(current))
        let titleHeight = (title as NSString).size(withAttributes: attributes(font, bold: true)).height
        (title as NSString).draw(at: NSPoint(x: panelRect.minX + pad, y: panelRect.maxY - pad - titleHeight),
                                 withAttributes: attributes(font, bold: true))

        let tMin = min(timeRange.lowerBound, 0)
        let tMax = max(timeRange.upperBound, inflow.rampEndTime, tMin + 1e-9)
        let vMax = max(inflow.maximumSpeed * 1.1, 1e-9)
        let axisLabel = format(inflow.maximumSpeed)
        let axisLabelWidth = (axisLabel as NSString).size(withAttributes: attributes(font * 0.85)).width
        let plot = NSRect(
            x: panelRect.minX + pad * 2 + axisLabelWidth,
            y: panelRect.minY + pad + font * 1.4,
            width: panelRect.width - pad * 3 - axisLabelWidth,
            height: panelRect.height - titleHeight - pad * 3 - font * 1.4)
        guard plot.width > 10, plot.height > 10 else { return }
        func point(_ t: Double, _ v: Double) -> NSPoint {
            NSPoint(x: plot.minX + plot.width * CGFloat((t - tMin) / (tMax - tMin)),
                    y: plot.minY + plot.height * CGFloat(v / vMax))
        }

        NSColor(calibratedWhite: 0.35, alpha: 1).setStroke()
        let axes = NSBezierPath()
        axes.move(to: NSPoint(x: plot.minX, y: plot.maxY))
        axes.line(to: NSPoint(x: plot.minX, y: plot.minY))
        axes.line(to: NSPoint(x: plot.maxX, y: plot.minY))
        axes.lineWidth = 1
        axes.stroke()

        // Prescribed curve over the whole run (faint), travelled part bold.
        var samples = [tMin] + inflow.points.map(\.time).filter { $0 > tMin && $0 < tMax } + [tMax]
        samples.sort()
        let full = NSBezierPath()
        full.move(to: point(samples[0], inflow.speed(at: samples[0])))
        for t in samples.dropFirst() { full.line(to: point(t, inflow.speed(at: t))) }
        full.lineWidth = max(1, unit * 0.003)
        NSColor.systemBlue.withAlphaComponent(0.3).setStroke()
        full.stroke()

        let clampedTime = min(max(time, tMin), tMax)
        let done = NSBezierPath()
        done.move(to: point(samples[0], inflow.speed(at: samples[0])))
        for t in samples.dropFirst() where t < clampedTime { done.line(to: point(t, inflow.speed(at: t))) }
        done.line(to: point(clampedTime, current))
        done.lineWidth = max(1.5, unit * 0.005)
        NSColor.systemBlue.setStroke()
        done.stroke()

        let marker = point(clampedTime, current)
        let r = max(3, unit * 0.008)
        NSColor.systemRed.setFill()
        NSBezierPath(ovalIn: NSRect(x: marker.x - r, y: marker.y - r, width: 2 * r, height: 2 * r)).fill()

        let small = attributes(font * 0.85)
        let topY = point(0, inflow.maximumSpeed).y
        (axisLabel as NSString).draw(at: NSPoint(x: panelRect.minX + pad, y: topY - font * 0.5), withAttributes: small)
        ("0" as NSString).draw(at: NSPoint(x: plot.minX - pad - ("0" as NSString).size(withAttributes: small).width, y: plot.minY - font * 0.5), withAttributes: small)
        let tLabel = "t [s]  0 … " + format(tMax)
        (tLabel as NSString).draw(at: NSPoint(x: plot.minX, y: panelRect.minY + pad * 0.6), withAttributes: small)
    }
}
