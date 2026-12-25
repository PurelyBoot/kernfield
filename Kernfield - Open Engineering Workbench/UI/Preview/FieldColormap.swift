//
//  FieldColormap.swift
//  Kernfield - Open Engineering Workbench
//

import AppKit
import Foundation
import SwiftUI

enum FieldColormapStyle: String, Sendable {
    /// Turbo-like continuous map (FEM, |U|).
    case sequential
    /// Blue → white → red, centered at 0 (Cp / signed fields).
    case diverging
    /// Red (critical, low) → yellow → green (safe, high) for safety factors.
    case safety
}

enum FieldColormap {
    /// 512 colours of a style as RGB. Building an `NSColor` for every vertex is slow.
    static func table(style: FieldColormapStyle) -> [SIMD3<Float>] {
        (0..<512).map { i in
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            color(normalized: Float(i) / 511, style: style).getRed(&r, green: &g, blue: &b, alpha: &a)
            return SIMD3(Float(r), Float(g), Float(b))
        }
    }

    static func lookup(_ t: Float, in table: [SIMD3<Float>]) -> SIMD3<Float> {
        // No value here, e.g. where two compared results do not overlap.
        guard t.isFinite else { return SIMD3(repeating: 0.62) }
        return table[Int((max(0, min(1, t)) * Float(table.count - 1)).rounded())]
    }

    static func color(normalized t: Float, style: FieldColormapStyle = .sequential) -> NSColor {
        switch style {
        case .sequential:
            return sequential(normalized: t)
        case .diverging:
            return diverging(normalized: t)
        case .safety:
            return safety(normalized: t)
        }
    }

    /// 0 = red, 1/3 = orange-yellow, 2/3 = yellow-green, 1 = green.
    private static func safety(normalized t: Float) -> NSColor {
        let x = max(0, min(1, Double(t)))
        let stops: [(Double, (Double, Double, Double))] = [
            (0.0, (0.80, 0.10, 0.12)), (0.33, (0.98, 0.55, 0.10)),
            (0.5, (0.98, 0.86, 0.20)), (0.75, (0.55, 0.82, 0.30)), (1.0, (0.13, 0.62, 0.36))
        ]
        for (lower, upper) in zip(stops, stops.dropFirst()) where x <= upper.0 {
            let u = (x - lower.0) / (upper.0 - lower.0)
            return NSColor(calibratedRed: lower.1.0 + (upper.1.0 - lower.1.0) * u,
                           green: lower.1.1 + (upper.1.1 - lower.1.1) * u,
                           blue: lower.1.2 + (upper.1.2 - lower.1.2) * u, alpha: 1)
        }
        return NSColor(calibratedRed: 0.13, green: 0.62, blue: 0.36, alpha: 1)
    }

    /// Map value into 0…1. For diverging, pass a 0-centered half-range via min/max = ±half.
    static func normalized(_ value: Float, min: Float, max: Float) -> Float {
        let span = max - min
        guard span > 1e-30 else { return 0.5 }
        return (value - min) / span
    }

    private static func sequential(normalized t: Float) -> NSColor {
        let x = max(0, min(1, Double(t)))
        let r: Double
        let g: Double
        let b: Double
        switch x {
        case ..<0.25:
            let u = x / 0.25
            r = 0.15 + 0.05 * u
            g = 0.25 + 0.55 * u
            b = 0.85 + 0.1 * u
        case ..<0.5:
            let u = (x - 0.25) / 0.25
            r = 0.2 + 0.2 * u
            g = 0.8 + 0.15 * u
            b = 0.95 - 0.7 * u
        case ..<0.75:
            let u = (x - 0.5) / 0.25
            r = 0.4 + 0.55 * u
            g = 0.95 - 0.15 * u
            b = 0.25 - 0.2 * u
        default:
            let u = (x - 0.75) / 0.25
            r = 0.95 + 0.05 * u
            g = 0.8 - 0.65 * u
            b = 0.05
        }
        return NSColor(calibratedRed: r, green: g, blue: b, alpha: 1)
    }

    /// 0 = deep blue (negative), 0.5 = white, 1 = deep red (positive).
    private static func diverging(normalized t: Float) -> NSColor {
        let x = max(0, min(1, Double(t)))
        if x < 0.5 {
            let u = x / 0.5
            // blue → white
            let r = 0.08 + 0.92 * u
            let g = 0.22 + 0.78 * u
            let b = 0.55 + 0.45 * u
            return NSColor(calibratedRed: r, green: g, blue: b, alpha: 1)
        } else {
            let u = (x - 0.5) / 0.5
            // white → red
            let r = 1.0
            let g = 1.0 - 0.78 * u
            let b = 1.0 - 0.88 * u
            return NSColor(calibratedRed: r, green: g, blue: b, alpha: 1)
        }
    }
}

struct FieldLegendView: View {
    let title: String
    let minValue: Float
    let maxValue: Float
    let unit: String
    var style: FieldColormapStyle = .sequential
    /// When set, show a centered 0 tick (Cp).
    var showZeroTick: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.caption.weight(.semibold))
            HStack(spacing: 0) {
                ForEach(0..<48, id: \.self) { i in
                    Rectangle()
                        .fill(Color(nsColor: FieldColormap.color(normalized: Float(i) / 47, style: style)))
                }
            }
            .frame(height: 12)
            .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))

            HStack {
                Text(format(minValue))
                Spacer()
                if showZeroTick, minValue < 0, maxValue > 0 {
                    Text("0")
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                Text(format(maxValue))
            }
            .font(.caption2.monospaced())
            .foregroundStyle(.secondary)

            if !unit.isEmpty {
                Text(unit)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(.regularMaterial)
        )
    }

    private func format(_ value: Float) -> String {
        let absv = abs(Double(value))
        if absv >= 1e4 || (absv > 0 && absv < 1e-2) {
            return String(format: "%.2e", value)
        }
        return String(format: "%.3g", value)
    }
}
