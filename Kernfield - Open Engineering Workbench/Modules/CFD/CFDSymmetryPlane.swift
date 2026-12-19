//
//  CFDSymmetryPlane.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation
import simd

/// Half-model external flow: the wind tunnel is cut at the body's mid-plane
/// (normal to the span axis, i.e. the plane spanned by flow and lift) and that
/// face becomes an OpenFOAM `symmetryPlane`. Only the +span half is meshed and
/// solved, so a run needs roughly half the cells and time.
///
/// Valid only for a mirror-symmetric body in symmetric flow (no yaw, no side
/// wind). The time-averaged forces of a steady case are then exact; side
/// force, rolling and yawing moments are zero by construction, and transient
/// runs cannot shed vortices across the plane (asymmetric wakes are lost).
///
/// Coefficients stay those of the full body: the case is written with half
/// the reference area (the solved surface is half the body), and absolute
/// forces are scaled back with the full area when they are read.
enum CFDSymmetryPlane {
    /// Domain face that becomes the symmetry plane: the low face of the span
    /// axis (normal to flow and up), so it is always parallel to the flow.
    static func patchName(flowDirection: CFDFlowDirection, upDirection: CFDUpDirection? = nil) -> String {
        ["xmin", "ymin", "zmin"][CFDPressureSection.Axes(flowDirection: flowDirection, upDirection: upDirection).span]
    }

    /// Span coordinate (mm) of the body's mid-plane.
    static func position(
        of body: STLBoundingBox, flowDirection: CFDFlowDirection, upDirection: CFDUpDirection? = nil
    ) -> Double {
        switch CFDPressureSection.Axes(flowDirection: flowDirection, upDirection: upDirection).span {
        case 0: return (body.minX + body.maxX) / 2
        case 1: return (body.minY + body.maxY) / 2
        default: return (body.minZ + body.maxZ) / 2
        }
    }

    /// Keeps the +span half of `domain`, cut at the body's mid-plane.
    static func halfDomain(
        _ domain: ComputationalDomain, body: STLBoundingBox, flowDirection: CFDFlowDirection,
        upDirection: CFDUpDirection? = nil
    ) -> ComputationalDomain {
        let cut = position(of: body, flowDirection: flowDirection, upDirection: upDirection)
        var half = domain
        switch CFDPressureSection.Axes(flowDirection: flowDirection, upDirection: upDirection).span {
        case 0: if cut > half.minX, cut < half.maxX { half.minX = cut }
        case 1: if cut > half.minY, cut < half.maxY { half.minY = cut }
        default: if cut > half.minZ, cut < half.maxZ { half.minZ = cut }
        }
        return half
    }

    /// Patch that a created case solves as a symmetry plane, read from its
    /// blockMeshDict (the case files, not the current settings, decide how
    /// its forces were normalised).
    static func patch(ofCaseAt caseURL: URL) -> String? {
        let url = caseURL.appendingPathComponent("system/blockMeshDict")
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return patch(inBlockMeshDict: text)
    }

    /// Comment line in the blockMeshDict of a half-model case. Far-field
    /// faces may be symmetry planes too; only this marker halves Aref.
    static func halfModelMarker(_ patch: String) -> String {
        "// Kernfield half model: symmetry plane \(patch)"
    }

    static func patch(inBlockMeshDict text: String) -> String? {
        let pattern = #"//\s*Kernfield half model: symmetry plane (\w+)"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[range])
    }

    /// Area factor between the Aref a case was written with and the full-body
    /// reference area: 0.5 for a half model, 1 otherwise.
    static func referenceAreaFactor(ofCaseAt caseURL: URL) -> Double {
        patch(ofCaseAt: caseURL) == nil ? 1 : 0.5
    }
}

/// How close the body comes to mirror symmetry about its mid-plane. A quick
/// surface test, not a proof: area, mean distance to the plane and the
/// flow/lift centroid of each half are compared (triangles crossing the
/// plane are split at it).
struct CFDSymmetryAssessment: Equatable, Sendable {
    /// Largest relative deviation between the two halves (0 = symmetric).
    var deviation: Double

    static let tolerance = 0.02

    var isSymmetric: Bool { deviation <= Self.tolerance }

    var message: String {
        let percent = String(format: "%.1f %%", deviation * 100)
        return isSymmetric
            ? L("The geometry is mirror-symmetric about its mid-plane (halves differ by \(percent)). Half the domain gives the full-body Cd and Cl.")
            : L("The two halves of the geometry differ by \(percent). A symmetry plane would mirror the solved half, so Cd and Cl would describe a different body. Use the full domain for this geometry.")
    }

    static func evaluate(
        mesh: STLMesh, flowDirection: CFDFlowDirection, upDirection: CFDUpDirection? = nil
    ) -> CFDSymmetryAssessment? {
        let axes = CFDPressureSection.Axes(flowDirection: flowDirection, upDirection: upDirection)
        let box = mesh.boundingBox
        let low = SIMD3(box.minX, box.minY, box.minZ), high = SIMD3(box.maxX, box.maxY, box.maxZ)
        let size = simd_max(high - low, SIMD3(repeating: 1e-9))
        let plane = (low[axes.span] + high[axes.span]) / 2
        guard mesh.indices.count >= 3, mesh.vertices.count >= 9 else { return nil }

        struct Half { var area = 0.0; var distance = 0.0; var flow = 0.0; var vertical = 0.0 }
        var halves = [Half(), Half()]
        func vertex(_ index: UInt32) -> SIMD3<Double> {
            let i = Int(index) * 3
            return SIMD3(Double(mesh.vertices[i]), Double(mesh.vertices[i + 1]), Double(mesh.vertices[i + 2]))
        }
        func add(_ a: SIMD3<Double>, _ b: SIMD3<Double>, _ c: SIMD3<Double>, side: Int, share: Double = 1) {
            let area = simd_length(simd_cross(b - a, c - a)) / 2 * share
            guard area > 0, area.isFinite else { return }
            let centre = (a + b + c) / 3
            halves[side].area += area
            halves[side].distance += area * abs(centre[axes.span] - plane)
            halves[side].flow += area * centre[axes.flow]
            halves[side].vertical += area * centre[axes.vertical]
        }
        /// Part of a polygon on one side of the plane (Sutherland–Hodgman).
        func clip(_ polygon: [SIMD3<Double>], keepAbove: Bool) -> [SIMD3<Double>] {
            func inside(_ p: SIMD3<Double>) -> Bool { keepAbove ? p[axes.span] >= plane : p[axes.span] <= plane }
            var result: [SIMD3<Double>] = []
            for i in polygon.indices {
                let current = polygon[i], next = polygon[(i + 1) % polygon.count]
                if inside(current) { result.append(current) }
                if inside(current) != inside(next) {
                    let t = (plane - current[axes.span]) / (next[axes.span] - current[axes.span])
                    result.append(current + t * (next - current))
                }
            }
            return result
        }
        let tolerance = 1e-9 * size[axes.span]
        let vertexCount = UInt32(mesh.vertices.count / 3)
        for t in stride(from: 0, to: mesh.indices.count - 2, by: 3) {
            let ids = (mesh.indices[t], mesh.indices[t + 1], mesh.indices[t + 2])
            guard ids.0 < vertexCount, ids.1 < vertexCount, ids.2 < vertexCount else { continue }
            let triangle = [vertex(ids.0), vertex(ids.1), vertex(ids.2)]
            let offsets = triangle.map { $0[axes.span] - plane }
            if offsets.allSatisfy({ abs($0) <= tolerance }) {
                // Lies in the plane: belongs to both halves equally.
                add(triangle[0], triangle[1], triangle[2], side: 0, share: 0.5)
                add(triangle[0], triangle[1], triangle[2], side: 1, share: 0.5)
                continue
            }
            // Triangles crossing the plane are split exactly at it, so a
            // coarse CAD triangulation does not bias either half.
            for (side, above) in [(0, false), (1, true)] {
                let part = clip(triangle, keepAbove: above)
                guard part.count >= 3 else { continue }
                for k in 1..<(part.count - 1) { add(part[0], part[k], part[k + 1], side: side) }
            }
        }
        let total = halves[0].area + halves[1].area
        guard total > 0, halves[0].area > 0, halves[1].area > 0 else {
            return CFDSymmetryAssessment(deviation: 1)
        }
        func mean(_ keyPath: KeyPath<Half, Double>, _ side: Int) -> Double { halves[side][keyPath: keyPath] / halves[side].area }
        let deviations = [
            abs(halves[0].area - halves[1].area) / total,
            abs(mean(\.distance, 0) - mean(\.distance, 1)) / size[axes.span],
            abs(mean(\.flow, 0) - mean(\.flow, 1)) / size[axes.flow],
            abs(mean(\.vertical, 0) - mean(\.vertical, 1)) / size[axes.vertical],
        ]
        return CFDSymmetryAssessment(deviation: deviations.max() ?? 0)
    }
}
