//
//  CFDPressureSection.swift
//  Kernfield - Open Engineering Workbench
//

import Charts
import SwiftUI
import simd

/// Pressure coefficient along a section of the body: the surface (colored by
/// Cp) is cut with a plane normal to the span axis, and every crossing edge
/// gives one point. x/c runs from the leading edge (0) to the trailing edge (1)
/// along the flow; upper and lower surface are told apart by the facet normal.
struct CFDPressureSection: Equatable, Sendable {
    struct Point: Equatable, Sendable {
        var chordFraction: Double
        var cp: Double
        var isUpper: Bool
    }

    var points: [Point]
    /// Position of the cut along the span axis, in metres.
    var spanPosition: Double
    var chordMetres: Double

    struct Axes: Equatable, Sendable {
        var flow: Int
        var flowSign: Double
        var vertical: Int
        /// +1 when up points along +`vertical`, -1 when against it.
        var verticalSign: Double = 1
        var span: Int

        /// Vertical follows `upDirection` (default: Z, or Y when the flow runs along Z).
        init(flowDirection: CFDFlowDirection, upDirection: CFDUpDirection? = nil) {
            let up = (upDirection ?? .automatic(for: flowDirection)).resolved(for: flowDirection)
            flow = flowDirection.axis
            flowSign = flowDirection.sign
            vertical = up.axis
            verticalSign = up.sign
            span = 3 - flow - vertical
        }
    }

    /// `spanFraction` 0…1 across the body's span extent.
    static func compute(
        mesh: ResultsMeshData, flowDirection: CFDFlowDirection, upDirection: CFDUpDirection? = nil, spanFraction: Double
    ) -> CFDPressureSection? {
        let axes = Axes(flowDirection: flowDirection, upDirection: upDirection)
        guard mesh.scalars.count == mesh.vertices.count, mesh.indices.count >= 3 else { return nil }
        let spans = mesh.vertices.map { Double($0[axes.span]) }
        guard let low = spans.min(), let high = spans.max(), high > low else { return nil }
        // Stay just inside the tips, where a cut would only graze the caps.
        let margin = (high - low) * 1e-3
        let cut = low + margin + (high - low - 2 * margin) * min(max(spanFraction, 0), 1)

        var raw: [(flow: Double, cp: Double, upper: Bool)] = []
        for t in stride(from: 0, to: mesh.indices.count - 2, by: 3) {
            let ids = (0..<3).map { Int(mesh.indices[t + $0]) }
            guard ids.allSatisfy({ $0 < mesh.vertices.count }) else { continue }
            let p = ids.map { SIMD3<Double>(mesh.vertices[$0]) }
            let normal = simd_cross(p[1] - p[0], p[2] - p[0])
            for (a, b) in [(0, 1), (1, 2), (2, 0)] {
                let sa = p[a][axes.span] - cut, sb = p[b][axes.span] - cut
                guard (sa < 0) != (sb < 0), sa != sb else { continue }
                let w = sa / (sa - sb)
                let point = p[a] + (p[b] - p[a]) * w
                let cp = Double(mesh.scalars[ids[a]]) * (1 - w) + Double(mesh.scalars[ids[b]]) * w
                raw.append((point[axes.flow] * axes.flowSign, cp, normal[axes.vertical] * axes.verticalSign > 0))
            }
        }
        guard let lead = raw.map(\.flow).min(), let trail = raw.map(\.flow).max(), trail > lead else { return nil }
        let chord = trail - lead
        let points = raw
            .map { Point(chordFraction: ($0.flow - lead) / chord, cp: $0.cp, isUpper: $0.upper) }
            .sorted { $0.chordFraction < $1.chordFraction }
        return CFDPressureSection(points: points, spanPosition: cut, chordMetres: chord)
    }
}

struct CFDPressureSectionView: View {
    let mesh: ResultsMeshData
    let flowDirection: CFDFlowDirection
    var upDirection: CFDUpDirection? = nil
    @State private var spanFraction = 0.5

    var body: some View {
        let section = CFDPressureSection.compute(mesh: mesh, flowDirection: flowDirection, upDirection: upDirection, spanFraction: spanFraction)
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Span position")
                Slider(value: $spanFraction, in: 0...1)
                Text(String(format: "%.0f %%", spanFraction * 100))
                    .font(.caption.monospaced())
                    .frame(width: 44, alignment: .trailing)
            }
            if let section, !section.points.isEmpty {
                Chart(Array(section.points.enumerated()), id: \.offset) { _, point in
                    PointMark(x: .value("x/c", point.chordFraction), y: .value("Cp", point.cp))
                        .symbolSize(10)
                        .foregroundStyle(by: .value(L("Surface"), point.isUpper ? L("Upper") : L("Lower")))
                }
                // Aerodynamic convention: suction (negative Cp) points up.
                .chartYScale(domain: .automatic(includesZero: true, reversed: true))
                .chartXAxisLabel("x/c")
                .chartYAxisLabel("Cp")
                .frame(height: 220)
                Text(L("Cut at \(String(format: "%.3f", section.spanPosition)) m along the span · local chord \(String(format: "%.3f", section.chordMetres)) m. Cp = (p − p∞) / (½ρU∞²); the y axis is inverted so suction points up."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text("No surface crossing at this span position.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
