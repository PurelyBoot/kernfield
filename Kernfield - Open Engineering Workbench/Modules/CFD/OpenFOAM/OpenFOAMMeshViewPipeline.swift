//
//  OpenFOAMMeshViewPipeline.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation
import simd

/// Which section of the volume mesh the Mesh page shows.
enum CFDMeshSection: String, CaseIterable, Identifiable, Sendable {
    /// Plane spanned by flow and vertical: the classic side view.
    case side
    /// Plane spanned by flow and span: seen from above.
    case top
    /// Plane normal to the flow, through the body.
    case front

    var id: String { rawValue }

    var title: String {
        switch self {
        case .side: return L("Side section")
        case .top: return L("Top section")
        case .front: return L("Front section")
        }
    }

    /// Axis index the cut plane is normal to.
    func normalAxis(_ axes: CFDPressureSection.Axes) -> Int {
        switch self {
        case .side: return axes.span
        case .top: return axes.vertical
        case .front: return axes.flow
        }
    }
}

/// Shows the snappyHexMesh result on the Mesh page: three cut planes through
/// the body centre, written by OpenFOAM's `surfaces` function object with
/// `interpolate false` (so every polygon is one cell section), plus the body
/// surface as meshed. Each cell section is drawn flat with its edges and
/// coloured by its size, which makes the refinement levels and the prism
/// layers visible.
enum OpenFOAMMeshViewPipeline {
    static let functionName = "kernfieldMeshCuts"
    static let dictPath = "system/kernfieldMeshCutsDict"
    static let outputDirectory = "postProcessing/kernfieldMeshView"
    static let logFileName = "log.kernfieldMeshView"

    /// Cut planes through `centre` (mesh units, metres).
    static func functionsDictText(centre: SIMD3<Double>, axes: CFDPressureSection.Axes) -> String {
        func vector(_ v: SIMD3<Double>) -> String {
            "(\(OpenFOAMNumberFormatting.formatOpenFOAMNumber(v.x)) \(OpenFOAMNumberFormatting.formatOpenFOAMNumber(v.y)) \(OpenFOAMNumberFormatting.formatOpenFOAMNumber(v.z)))"
        }
        let planes = CFDMeshSection.allCases.map { section -> String in
            var normal = SIMD3<Double>(repeating: 0)
            normal[section.normalAxis(axes)] = 1
            return "\(section.rawValue) { type cutPlane; planeType pointAndNormal; point \(vector(centre)); normal \(vector(normal)); interpolate false; }"
        }
        return "FoamFile { version 2.0; format ascii; class dictionary; object kernfieldMeshCutsDict; } "
            + "\(functionName) { type surfaces; libs (\"libsampling.so\"); surfaceFormat vtk; interpolationScheme cell; fields (p); "
            + "surfaces { \(planes.joined(separator: " ")) } }"
    }

    static func remoteCommand(bootstrap: String, remoteCase: String, centre: SIMD3<Double>, axes: CFDPressureSection.Axes) -> String {
        let log = logFileName
        return """
        \(bootstrap); \
        cd \(ShellQuoting.quote(remoteCase)) || exit 1; \
        rm -rf \(outputDirectory) postProcessing/\(functionName); mkdir -p \(outputDirectory); \
        printf '%s\\n' \(ShellQuoting.quote(functionsDictText(centre: centre, axes: axes))) >\(dictPath); \
        foamPostProcess -time 0 -dict \(dictPath) >\(log) 2>&1; \
        status=$?; \
        for s in \(CFDMeshSection.allCases.map(\.rawValue).joined(separator: " ")); do \
          f=$(find postProcessing/\(functionName) -name "$s.vtk" 2>/dev/null | sort | tail -n 1); \
          [ -n "$f" ] && mv "$f" \(outputDirectory)/"$s".vtk; \
        done; \
        rm -rf postProcessing/\(functionName); \
        ex=$(sed -n 's/^    \\([A-Za-z_][^ ]*\\)$/\\1/p' constant/polyMesh/boundary 2>/dev/null | grep -v '^vehicle' | tr '\\n' ' '); \
        foamToVTK -time 0 -noFunctionObjects -noInternal -allPatches -fields '()' -excludePatches "($ex)" >>\(log) 2>&1 || true; \
        b=$(find VTK/allPatches -name 'allPatches_0.vtk' 2>/dev/null | head -n 1); \
        [ -n "$b" ] && mv "$b" \(outputDirectory)/body.vtk; \
        echo "__KERNFIELD_EXIT__${status}"; tail -n 20 \(log) 2>/dev/null || true; exit $status
        """
    }

    struct Section: Equatable, Sendable {
        var mesh: ResultsMeshData
        var cellCount: Int
        var smallestCellMillimetres: Double
        var largestCellMillimetres: Double
    }

    /// One flat-shaded cell per polygon, coloured by its refinement level
    /// (log₂ of the size ratio to the largest cell, size = √area), with the
    /// polygon outlines as edges.
    static func section(from poly: VTKPolyData) -> Section? {
        guard !poly.polygons.isEmpty else { return nil }
        var vertices: [SIMD3<Float>] = []
        var scalars: [Float] = []
        var indices: [UInt32] = []
        var edges: [UInt32] = []
        vertices.reserveCapacity(poly.polygons.count * 5)
        var sizes: [Double] = []
        sizes.reserveCapacity(poly.polygons.count)
        for polygon in poly.polygons {
            let corners = polygon.compactMap { Int($0) < poly.points.count ? poly.points[Int($0)] : nil }
            guard corners.count >= 3 else { continue }
            var normal = SIMD3<Float>(repeating: 0)
            for i in 1..<(corners.count - 1) {
                normal += simd_cross(corners[i] - corners[0], corners[i + 1] - corners[0])
            }
            let size = Double(simd_length(normal) / 2).squareRoot() * 1000
            sizes.append(size)
            let base = UInt32(vertices.count)
            vertices += corners
            scalars += Array(repeating: Float(size), count: corners.count)
            for i in 1..<(corners.count - 1) {
                indices += [base, base + UInt32(i), base + UInt32(i + 1)]
            }
            for i in 0..<corners.count {
                edges += [base + UInt32(i), base + UInt32((i + 1) % corners.count)]
            }
        }
        guard let smallest = sizes.min(), let largest = sizes.max() else { return nil }
        // Octree levels halve the cell size, so log₂ shows them as even steps.
        let levels = scalars.map { Float(log2(Double(largest) / max(Double($0), 1e-9))) }
        var mesh = ResultsMeshData(
            vertices: vertices, displacements: nil, scalars: levels, indices: indices,
            scalarLabel: L("Refinement level"), scalarUnit: "",
            minScalar: 0, maxScalar: max(levels.max() ?? 0, 1)
        )
        mesh.edgeIndices = edges
        return Section(mesh: mesh, cellCount: sizes.count, smallestCellMillimetres: smallest, largestCellMillimetres: largest)
    }

    /// Body (clay) with the chosen section; nil until the view was prepared.
    static func readView(casePath: String, section: CFDMeshSection) -> (mesh: ResultsMeshData, section: Section)? {
        let root = URL(fileURLWithPath: casePath).appendingPathComponent(outputDirectory, isDirectory: true)
        guard let poly = try? VTKLegacyPolyDataReader(keepsPolygons: true).read(from: root.appendingPathComponent("\(section.rawValue).vtk")),
              let cut = Self.section(from: poly) else { return nil }
        guard var body = (try? VTKLegacyPolyDataReader().read(from: root.appendingPathComponent("body.vtk")))?
            .meshData(preferredScalar: .pressure) else { return (cut.mesh, cut) }
        body.claySurface = true
        body.shellOpacity = 1
        body.overlayMeshes = [cut.mesh]
        return (body, cut)
    }

    static func isPrepared(casePath: String) -> Bool {
        FileManager.default.fileExists(atPath: URL(fileURLWithPath: casePath)
            .appendingPathComponent(outputDirectory).appendingPathComponent("\(CFDMeshSection.side.rawValue).vtk").path)
    }

    /// Body centre in metres from the snappy STL bounds (the STL is in mm).
    static func bodyCentreMetres(casePath: String) -> SIMD3<Double>? {
        let folder = URL(fileURLWithPath: casePath).appendingPathComponent("constant/triSurface", isDirectory: true)
        guard let stl = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil))?
            .first(where: { $0.pathExtension.lowercased() == "stl" }),
              let box = try? STLAnalyzer().analyzeSTL(at: stl.path) else { return nil }
        return SIMD3((box.minX + box.maxX) / 2, (box.minY + box.maxY) / 2, (box.minZ + box.maxZ) / 2) / 1000
    }
}
