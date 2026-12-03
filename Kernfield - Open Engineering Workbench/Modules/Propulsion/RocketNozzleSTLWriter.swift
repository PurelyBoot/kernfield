//
//  RocketNozzleSTLWriter.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation

/// Revolves a meridional nozzle contour about +X into an ASCII STL (outer wall only).
enum RocketNozzleSTLWriter {
    static func asciiSTL(
        contour: RocketNozzleContour,
        name: String = "kernfield_nozzle",
        circumferentialSegments: Int = 48
    ) -> String {
        let nTheta = max(12, circumferentialSegments)
        let pts = contour.points
        guard pts.count >= 2 else {
            return "solid \(sanitize(name))\nendsolid \(sanitize(name))\n"
        }

        var facets: [String] = []
        facets.reserveCapacity((pts.count - 1) * nTheta * 2)

        for i in 0..<(pts.count - 1) {
            let x0 = pts[i].xMillimetres
            let r0 = max(pts[i].rMillimetres, 1e-6)
            let x1 = pts[i + 1].xMillimetres
            let r1 = max(pts[i + 1].rMillimetres, 1e-6)
            for j in 0..<nTheta {
                let a0 = Double(j) / Double(nTheta) * 2 * .pi
                let a1 = Double(j + 1) / Double(nTheta) * 2 * .pi
                let p00 = ringPoint(x: x0, r: r0, angle: a0)
                let p01 = ringPoint(x: x0, r: r0, angle: a1)
                let p10 = ringPoint(x: x1, r: r1, angle: a0)
                let p11 = ringPoint(x: x1, r: r1, angle: a1)
                // Two triangles for the quad (outward-ish normal via cross product).
                appendFacet(a: p00, b: p10, c: p11, into: &facets)
                appendFacet(a: p00, b: p11, c: p01, into: &facets)
            }
        }

        let solid = sanitize(name)
        return "solid \(solid)\n" + facets.joined() + "endsolid \(solid)\n"
    }

    private static func ringPoint(x: Double, r: Double, angle: Double) -> (Double, Double, Double) {
        (x, r * cos(angle), r * sin(angle))
    }

    private static func appendFacet(
        a: (Double, Double, Double),
        b: (Double, Double, Double),
        c: (Double, Double, Double),
        into facets: inout [String]
    ) {
        let ux = b.0 - a.0, uy = b.1 - a.1, uz = b.2 - a.2
        let vx = c.0 - a.0, vy = c.1 - a.1, vz = c.2 - a.2
        var nx = uy * vz - uz * vy
        var ny = uz * vx - ux * vz
        var nz = ux * vy - uy * vx
        let len = sqrt(nx * nx + ny * ny + nz * nz)
        if len > 1e-18 {
            nx /= len; ny /= len; nz /= len
        } else {
            nx = 0; ny = 0; nz = 1
        }
        facets.append(
            """
              facet normal \(fmt(nx)) \(fmt(ny)) \(fmt(nz))
                outer loop
                  vertex \(fmt(a.0)) \(fmt(a.1)) \(fmt(a.2))
                  vertex \(fmt(b.0)) \(fmt(b.1)) \(fmt(b.2))
                  vertex \(fmt(c.0)) \(fmt(c.1)) \(fmt(c.2))
                endloop
              endfacet

            """
        )
    }

    private static func fmt(_ v: Double) -> String {
        String(format: "%.6g", v)
    }

    private static func sanitize(_ raw: String) -> String {
        let filtered = raw.map { ch -> Character in
            ch.isLetter || ch.isNumber || ch == "_" || ch == "-" ? ch : "_"
        }
        let s = String(filtered)
        return s.isEmpty ? "kernfield_nozzle" : s
    }
}
