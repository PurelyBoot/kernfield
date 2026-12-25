//
//  OpenFOAMMeshQualityPipeline.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation

/// Finds the cells most likely to make a solve diverge and shows them on the
/// body before the solver runs.
///
/// checkMesh only fails a mesh for extreme cells; Test-17 V3 passed it ("Mesh
/// OK") and still diverged at step 13 from squeezed boundary-layer cells. The
/// thresholds here are therefore stricter than checkMesh's own.
///
/// The mesh files are evaluated on the Mac: checkMesh of OpenFOAM 13 cannot
/// write its quality measures per cell.
enum OpenFOAMMeshQualityPipeline {
    static let titles: [String] = [
        L("Skewness > 2"), L("Non-orthogonality > 60°"), L("Aspect ratio > 200 (squeezed layers)"), L("Volume jump to a neighbour > 50×")
    ]

    struct Report: Equatable, Sendable {
        /// Cell count per criterion, in `titles` order.
        var counts: [Int]
        var totalBadCells: Int

        var isClean: Bool { totalBadCells == 0 }

        var summary: String {
            if isClean { return L("No problem cells found.") }
            let parts = zip(OpenFOAMMeshQualityPipeline.titles, counts)
                .filter { $0.1 > 0 }
                .map { "\($0.0): \($0.1)" }
            return L("\(totalBadCells) problem cells (\(parts.joined(separator: "; "))). They are marked red on the body.")
        }
    }

    static func run(casePath: String) throws -> (report: Report, preview: ResultsMeshData?) {
        let mesh = try OpenFOAMPolyMesh.read(casePath: casePath)
        let (report, bad) = evaluate(mesh.quality())
        return (report, preview(mesh, bad: bad))
    }

    static func evaluate(_ q: OpenFOAMPolyMesh.Quality) -> (report: Report, bad: [Bool]) {
        var counts = [0, 0, 0, 0], bad = [Bool](repeating: false, count: q.skewness.count)
        for c in bad.indices {
            let hits = [q.skewness[c] > 2, q.nonOrthogonality[c] > 60, q.aspectRatio[c] > 200, q.volumeRatio[c] < 0.02]
            for i in 0..<4 where hits[i] { counts[i] += 1; bad[c] = true }
        }
        return (Report(counts: counts, totalBadCells: bad.count { $0 }), bad)
    }

    /// Body as a translucent clay shell with the problem cells as a red overlay.
    static func preview(_ mesh: OpenFOAMPolyMesh, bad: [Bool]) -> ResultsMeshData? {
        let label = L("Problem cells")
        func surface(_ faces: some Sequence<Int>, value: Float) -> ResultsMeshData {
            let s = mesh.surface(of: faces)
            return ResultsMeshData(vertices: s.vertices, displacements: nil, scalars: Array(repeating: value, count: s.vertices.count), indices: s.indices,
                                   scalarLabel: label, scalarUnit: "", minScalar: 0, maxScalar: 1)
        }
        var body = surface(mesh.patches.filter { $0.name.hasPrefix("vehicle") }.flatMap { $0.start..<($0.start + $0.count) }, value: 0)
        body.claySurface = true
        body.shellOpacity = 0.35
        // Faces between two problem cells are hidden inside.
        let red = surface((0..<mesh.faceCount).lazy.filter { f in
            let a = bad[Int(mesh.owner[f])]
            return f < mesh.neighbour.count ? a != bad[Int(mesh.neighbour[f])] : a
        }, value: 1)
        if red.vertices.isEmpty { return body.vertices.isEmpty ? nil : body }
        if body.vertices.isEmpty { return red }
        body.overlayMeshes = [red]
        return body
    }
}
