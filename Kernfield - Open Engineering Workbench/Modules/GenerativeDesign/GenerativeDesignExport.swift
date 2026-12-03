//
//  GenerativeDesignExport.swift
//  Kernfield - Open Engineering Workbench
//
//  Surfaces of a generative design result: the prismatic 3-axis part, the
//  smooth freeform surface of 5-axis and SLM parts, STL and 3MF files.
//

import Foundation
import simd

enum GenerativeDesignExport {
    /// The part's design domain (design space plus preserved faces) as voxels.
    static func domainSolid(_ result: GenerativeDesignResult) -> VoxelSolid {
        result.domain.voxelSolid(result.domain.inMesh)
    }

    static func prismaticPart(_ result: GenerativeDesignResult) -> PrismaticPart {
        PrismaticContours.build(solid: result.solid, domain: result.domain, toolAxis: result.settings.toolAxis,
                                cutterRadius: result.settings.toolDiameterMillimetres / 2)
    }

    /// Closed surface for STL/3MF/FEM: smooth for 5-axis and SLM, exact voxel faces for 3-axis
    /// (its exact prismatic B-rep comes from the CAD feature tree).
    static func surfaceMesh(_ result: GenerativeDesignResult) throws -> STLMesh {
        let solid = TopologyResultExport.keptSolid(designSpace: domainSolid(result), densities: result.solid.map { $0 ? 1 : 0 })
        switch result.process {
        case .milling3Axis:
            return try TopologyResultExport.exportShellMesh(from: solid)
        case .milling5Axis, .laserPowderBed:
            return try TopologySmoothSurface.build(from: solid, original: domainSolid(result), smoothing: .strong).mesh
        }
    }

    /// Display mesh coloured by the von Mises stress of the final part.
    static func previewMesh(_ result: GenerativeDesignResult) throws -> ResultsMeshData {
        let vertices: [SIMD3<Float>]
        let indices: [UInt32]
        if result.process == .milling3Axis {
            let mesh = PrismaticContours.previewMesh(prismaticPart(result))
            if mesh.indices.isEmpty {
                let shell = try surfaceMesh(result)
                vertices = stride(from: 0, to: shell.vertices.count, by: 3).map { SIMD3(shell.vertices[$0], shell.vertices[$0 + 1], shell.vertices[$0 + 2]) }
                indices = shell.indices
            } else {
                vertices = mesh.vertices
                indices = mesh.indices
            }
        } else {
            let shell = try surfaceMesh(result)
            vertices = stride(from: 0, to: shell.vertices.count, by: 3).map { SIMD3(shell.vertices[$0], shell.vertices[$0 + 1], shell.vertices[$0 + 2]) }
            indices = shell.indices
        }
        let domain = result.domain
        let dims = domain.dims
        var scalars = [Float](repeating: 0, count: vertices.count)
        for (k, v) in vertices.enumerated() {
            let p = (SIMD3<Double>(v) - domain.originMillimetres) / domain.cellMillimetres
            let base = SIMD3<Int>(Int(floor(p.x)), Int(floor(p.y)), Int(floor(p.z)))
            var best: Float = 0
            for dz in -1...0 { for dy in -1...0 { for dx in -1...0 {
                let c = base &+ SIMD3(dx, dy, dz)
                guard c.x >= 0, c.y >= 0, c.z >= 0, c.x < dims.x, c.y < dims.y, c.z < dims.z else { continue }
                let e = domain.grid.element(c.x, c.y, c.z)
                if result.solid[e] { best = max(best, result.elementVonMises[e]) }
            } } }
            scalars[k] = best / 1e6
        }
        let maximum = max(scalars.max() ?? 1, 1e-6)
        return ResultsMeshData(vertices: vertices, displacements: nil, scalars: scalars, indices: indices,
                               scalarLabel: L("von Mises (voxel solver)"), scalarUnit: "MPa", minScalar: 0, maxScalar: maximum,
                               colormapStyle: .sequential)
    }

    // MARK: 3MF

    /// Minimal 3MF package (core spec 1.x): one mesh object in millimetres.
    static func threeMFData(mesh: STLMesh, name: String) throws -> Data {
        let welded = weld(mesh)
        var model = """
        <?xml version="1.0" encoding="UTF-8"?>
        <model unit="millimeter" xml:lang="en-US" xmlns="http://schemas.microsoft.com/3dmanufacturing/core/2015/02">
        <metadata name="Title">\(escapeXML(name))</metadata>
        <metadata name="Application">Kernfield</metadata>
        <resources><object id="1" type="model" name="\(escapeXML(name))"><mesh><vertices>

        """
        for v in welded.vertices { model += String(format: "<vertex x=\"%.5f\" y=\"%.5f\" z=\"%.5f\"/>\n", v.x, v.y, v.z) }
        model += "</vertices><triangles>\n"
        for t in welded.triangles { model += "<triangle v1=\"\(t.x)\" v2=\"\(t.y)\" v3=\"\(t.z)\"/>\n" }
        model += "</triangles></mesh></object></resources><build><item objectid=\"1\"/></build></model>\n"
        let contentTypes = """
        <?xml version="1.0" encoding="UTF-8"?>
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="model" ContentType="application/vnd.ms-package.3dmanufacturing-3dmodel+xml"/></Types>
        """
        let relationships = """
        <?xml version="1.0" encoding="UTF-8"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Target="/3D/3dmodel.model" Id="rel0" Type="http://schemas.microsoft.com/3dmanufacturing/2013/01/3dmodel"/></Relationships>
        """
        return try ScriptModulePackage.zip([
            ScriptModulePackageFile(path: "[Content_Types].xml", data: Data(contentTypes.utf8), isExecutable: false),
            ScriptModulePackageFile(path: "_rels/.rels", data: Data(relationships.utf8), isExecutable: false),
            ScriptModulePackageFile(path: "3D/3dmodel.model", data: Data(model.utf8), isExecutable: false),
        ])
    }

    /// Shared vertices (3MF needs an indexed, watertight mesh).
    static func weld(_ mesh: STLMesh, tolerance: Float = 1e-4) -> (vertices: [SIMD3<Float>], triangles: [SIMD3<UInt32>]) {
        var map: [SIMD3<Int32>: UInt32] = [:]
        var vertices: [SIMD3<Float>] = []
        var remap = [UInt32](repeating: 0, count: mesh.vertices.count / 3)
        for i in 0..<(mesh.vertices.count / 3) {
            let p = SIMD3(mesh.vertices[3 * i], mesh.vertices[3 * i + 1], mesh.vertices[3 * i + 2])
            let key = SIMD3<Int32>((p / tolerance).rounded(.toNearestOrAwayFromZero))
            if let existing = map[key] { remap[i] = existing; continue }
            map[key] = UInt32(vertices.count)
            remap[i] = UInt32(vertices.count)
            vertices.append(p)
        }
        var triangles: [SIMD3<UInt32>] = []
        for t in 0..<mesh.triangleCount {
            let a = remap[Int(mesh.indices[3 * t])], b = remap[Int(mesh.indices[3 * t + 1])], c = remap[Int(mesh.indices[3 * t + 2])]
            if a != b && b != c && a != c { triangles.append(SIMD3(a, b, c)) }
        }
        return (vertices, triangles)
    }

    private static func escapeXML(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    // MARK: Report

    static func reportCSV(_ result: GenerativeDesignResult) -> String {
        var lines = ["key,value"]
        func add(_ key: String, _ value: String) { lines.append("\(key),\(value.replacingOccurrences(of: ",", with: ";"))") }
        add("process", result.process.rawValue)
        add("volume_fraction_target", String(format: "%.4f", result.settings.volumeFraction))
        add("solid_fraction", String(format: "%.4f", result.solidFraction))
        add("mass_kg", String(format: "%.6g", result.massKilograms))
        add("design_space_mass_kg", String(format: "%.6g", result.baselineMassKilograms))
        add("compliance_J", String(format: "%.6g", result.compliance))
        add("design_space_compliance_J", String(format: "%.6g", result.baselineCompliance))
        add("relative_stiffness", String(format: "%.4f", result.relativeStiffness))
        add("max_displacement_mm", String(format: "%.6g", result.maxDisplacementMetres * 1000))
        add("peak_von_mises_MPa", String(format: "%.4g", result.peakVonMisesPa / 1e6))
        add("cell_mm", String(format: "%.3f", result.domain.cellMillimetres.max()))
        add("iterations", "\(result.history.count)")
        for check in result.checks { add("rule_\(check.id)", (check.passed ? "pass: " : "FAIL: ") + check.detail) }
        lines.append("")
        lines.append("iteration,compliance_J,volume_fraction,change,beta")
        for h in result.history { lines.append(String(format: "%d,%.8g,%.5f,%.5f,%.2f", h.iteration, h.compliance, h.volumeFraction, h.change, h.beta)) }
        return lines.joined(separator: "\n") + "\n"
    }
}
