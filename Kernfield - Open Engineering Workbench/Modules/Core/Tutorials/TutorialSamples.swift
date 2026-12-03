//
//  TutorialSamples.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation
import simd

/// Geometry the tutorials load into the project (ASCII STL in millimetres).
enum TutorialSample: String, CaseIterable, Sendable {
    /// NACA 2412 wing, chord 200 mm, span 600 mm; flow along +X, span along Y.
    case wing
    /// Square beam 200 × 20 × 20 mm along X for the FEM tutorial.
    case beam

    var fileName: String { "Kernfield-sample-\(rawValue).stl" }

    var title: String {
        switch self {
        case .wing: return L("Sample wing (NACA 2412)")
        case .beam: return L("Sample beam 200 × 20 × 20 mm")
        }
    }

    func triangles() -> [STLIntegrity.Triangle] {
        switch self {
        case .wing: return Self.wing(code: "2412", chord: 200, span: 600)
        case .beam: return Self.box(size: SIMD3(200, 20, 20))
        }
    }

    func write(to directory: URL) throws -> URL {
        let url = directory.appendingPathComponent(fileName)
        try STLIntegrity.writeASCII(triangles(), name: rawValue, to: url)
        return url
    }

    /// NACA 4-digit section (closed trailing edge, cosine spacing) in the x–z
    /// plane, extruded along y and capped. Outward normals.
    static func wing(code: String, chord: Double, span: Double, points: Int = 60) -> [STLIntegrity.Triangle] {
        let digits = code.compactMap { $0.wholeNumberValue }
        let m = Double(digits.count == 4 ? digits[0] : 0) / 100
        let p = Double(digits.count == 4 ? digits[1] : 0) / 10
        let t = Double(digits.count == 4 ? digits[2] * 10 + digits[3] : 12) / 100
        func section(_ x: Double) -> (upper: SIMD2<Double>, lower: SIMD2<Double>) {
            // Closed trailing edge: −0.1036 instead of −0.1015.
            let yt = 5 * t * (0.2969 * x.squareRoot() - 0.1260 * x - 0.3516 * x * x + 0.2843 * x * x * x - 0.1036 * x * x * x * x)
            var yc = 0.0, slope = 0.0
            if m > 0, p > 0 {
                if x < p {
                    yc = m / (p * p) * (2 * p * x - x * x)
                    slope = 2 * m / (p * p) * (p - x)
                } else {
                    yc = m / pow(1 - p, 2) * (1 - 2 * p + 2 * p * x - x * x)
                    slope = 2 * m / pow(1 - p, 2) * (p - x)
                }
            }
            let theta = atan(slope)
            return (SIMD2(x - yt * sin(theta), yc + yt * cos(theta)) * chord,
                    SIMD2(x + yt * sin(theta), yc - yt * cos(theta)) * chord)
        }
        let xs = (0...points).map { 0.5 * (1 - cos(Double.pi * Double($0) / Double(points))) }
        // Loop: upper surface TE → LE, then lower surface LE → TE (TE shared once).
        var loop = xs.reversed().map { section($0).upper }
        loop += xs.dropFirst().dropLast().map { section($0).lower }
        let y0 = -span / 2, y1 = span / 2
        func p3(_ q: SIMD2<Double>, _ y: Double) -> SIMD3<Double> { SIMD3(q.x, y, q.y) }

        var triangles: [STLIntegrity.Triangle] = []
        for i in loop.indices {
            let a = loop[i], b = loop[(i + 1) % loop.count]
            triangles.append((p3(a, y0), p3(b, y0), p3(b, y1)))
            triangles.append((p3(a, y0), p3(b, y1), p3(a, y1)))
        }
        // Caps: fan from a point on the camber line at 30 % chord.
        let hub = section(0.3)
        let centre = (hub.upper + hub.lower) / 2
        for i in loop.indices {
            let a = loop[i], b = loop[(i + 1) % loop.count]
            triangles.append((p3(centre, y0), p3(b, y0), p3(a, y0)))
            triangles.append((p3(centre, y1), p3(a, y1), p3(b, y1)))
        }
        return orientedOutward(triangles)
    }

    static func box(size: SIMD3<Double>) -> [STLIntegrity.Triangle] {
        let v = (0..<8).map { i in
            SIMD3<Double>(i & 1 == 0 ? 0 : size.x, i & 2 == 0 ? 0 : size.y, i & 4 == 0 ? 0 : size.z)
        }
        let faces = [[0, 2, 3, 1], [4, 5, 7, 6], [0, 1, 5, 4], [2, 6, 7, 3], [0, 4, 6, 2], [1, 3, 7, 5]]
        return faces.flatMap { f in [(v[f[0]], v[f[1]], v[f[2]]), (v[f[0]], v[f[2]], v[f[3]])] }
    }

    /// Flips every triangle when the enclosed signed volume is negative.
    static func orientedOutward(_ triangles: [STLIntegrity.Triangle]) -> [STLIntegrity.Triangle] {
        signedVolume(triangles) >= 0 ? triangles : triangles.map { ($0.0, $0.2, $0.1) }
    }

    static func signedVolume(_ triangles: [STLIntegrity.Triangle]) -> Double {
        triangles.reduce(0) { $0 + simd_dot($1.0, simd_cross($1.1, $1.2)) / 6 }
    }
}
