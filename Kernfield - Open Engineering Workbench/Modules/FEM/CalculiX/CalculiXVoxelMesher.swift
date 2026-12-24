//
//  CalculiXVoxelMesher.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation

enum CalculiXVoxelMesherError: LocalizedError {
    case emptySolid

    var errorDescription: String? {
        switch self {
        case .emptySolid:
            return L("Voxel solid is empty — cannot build a volume mesh.")
        }
    }
}

/// Builds a first-order hex mesh (MSH2 / C3D8) directly from a filled voxel solid.
/// One hex per solid voxel — avoids tet-split Jacobian failures in CalculiX.
enum CalculiXVoxelMesher {
    static let meshFileName = "mesh.msh"
    /// Stiffness and density of the part numbers in the mesh of a printed part.
    static let printLevelsFileName = "kernfield-print.json"

    /// Writes gmsh MSH 2.2 with hex8 elements. Coordinates are scaled to metres
    /// (`millimetresToMetres`, default 0.001) to match CalculiX / Kernfield units.
    @discardableResult
    static func writeMSH2(
        solid: VoxelSolid,
        to url: URL,
        millimetresToMetres: Double = 0.001
    ) throws -> CalculiXMeshData {
        let mesh = try meshData(solid: solid, millimetresToMetres: millimetresToMetres)
        try writeMSH2(mesh: mesh, to: url)
        let levels = url.deletingLastPathComponent().appendingPathComponent(printLevelsFileName)
        if let fill = solid.validPrintData {
            try JSONEncoder().encode(fill.levels).write(to: levels, options: .atomic)
        } else {
            try? FileManager.default.removeItem(at: levels)
        }
        return mesh
    }

    static func printLevels(casePath: String) -> [PrintedFill.Level]? {
        let url = URL(fileURLWithPath: casePath).appendingPathComponent(printLevelsFileName)
        return (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode([PrintedFill.Level].self, from: $0) }
    }

    static func meshData(
        solid: VoxelSolid,
        millimetresToMetres: Double = 0.001
    ) throws -> CalculiXMeshData {
        guard solid.solidCellCount > 0 else { throw CalculiXVoxelMesherError.emptySolid }

        let nx = solid.nx, ny = solid.ny, nz = solid.nz
        let strideY = nx + 1
        let strideZ = (nx + 1) * (ny + 1)
        func cornerKey(_ i: Int, _ j: Int, _ k: Int) -> Int { k * strideZ + j * strideY + i }

        var usedCorners = Set<Int>()
        for z in 0..<nz {
            for y in 0..<ny {
                for x in 0..<nx where solid.solid[solid.index(x, y, z)] {
                    for dk in 0...1 {
                        for dj in 0...1 {
                            for di in 0...1 {
                                usedCorners.insert(cornerKey(x + di, y + dj, z + dk))
                            }
                        }
                    }
                }
            }
        }

        var nodes: [CalculiXMeshData.Node] = []
        nodes.reserveCapacity(usedCorners.count)
        var cornerToNodeID: [Int: Int] = [:]
        cornerToNodeID.reserveCapacity(usedCorners.count)
        var nextID = 1
        let scale = millimetresToMetres
        for key in usedCorners.sorted() {
            let k = key / strideZ
            let rem = key % strideZ
            let j = rem / strideY
            let i = rem % strideY
            let x = (solid.minX + Double(i) * solid.dx) * scale
            let y = (solid.minY + Double(j) * solid.dy) * scale
            let z = (solid.minZ + Double(k) * solid.dz) * scale
            nodes.append(.init(id: nextID, x: x, y: y, z: z))
            cornerToNodeID[key] = nextID
            nextID += 1
        }

        func nodeID(_ i: Int, _ j: Int, _ k: Int) -> Int {
            cornerToNodeID[cornerKey(i, j, k)]!
        }

        var elements: [CalculiXMeshData.Element] = []
        elements.reserveCapacity(solid.solidCellCount)
        var elemID = 1
        let levels = solid.validPrintData?.cells

        // CalculiX / gmsh hex8: bottom CCW then top CCW (right-handed → positive Jacobian).
        for z in 0..<nz {
            for y in 0..<ny {
                for x in 0..<nx where solid.solid[solid.index(x, y, z)] {
                    let hex = [
                        nodeID(x, y, z),
                        nodeID(x + 1, y, z),
                        nodeID(x + 1, y + 1, z),
                        nodeID(x, y + 1, z),
                        nodeID(x, y, z + 1),
                        nodeID(x + 1, y, z + 1),
                        nodeID(x + 1, y + 1, z + 1),
                        nodeID(x, y + 1, z + 1)
                    ]
                    let level = levels.map { Int($0[$0.startIndex + solid.index(x, y, z)]) } ?? 1
                    elements.append(.init(id: elemID, nodeIDs: hex, body: max(level, 1)))
                    elemID += 1
                }
            }
        }

        if levels != nil {
            // Element sets of the deck are written part by part.
            elements.sort { ($0.body, $0.id) < ($1.body, $1.id) }
            for i in elements.indices { elements[i].id = i + 1 }
        }
        return CalculiXMeshData(nodes: nodes, elements: elements, elementType: "C3D8")
    }

    static func writeMSH2(mesh: CalculiXMeshData, to url: URL) throws {
        var lines: [String] = []
        lines.reserveCapacity(mesh.nodes.count + mesh.elements.count + 16)
        lines.append("$MeshFormat")
        lines.append("2.2 0 8")
        lines.append("$EndMeshFormat")
        lines.append("$Nodes")
        lines.append(String(mesh.nodes.count))
        for n in mesh.nodes {
            lines.append(
                "\(n.id) \(OpenFOAMNumberFormatting.formatOpenFOAMNumber(n.x)) \(OpenFOAMNumberFormatting.formatOpenFOAMNumber(n.y)) \(OpenFOAMNumberFormatting.formatOpenFOAMNumber(n.z))"
            )
        }
        lines.append("$EndNodes")
        lines.append("$Elements")
        lines.append(String(mesh.elements.count))
        // type 5 = hex8; 2 tags: physical + elementary
        let gmshType = mesh.elementType == "C3D8" ? 5 : 4
        for e in mesh.elements {
            let nodes = e.nodeIDs.map(String.init).joined(separator: " ")
            lines.append("\(e.id) \(gmshType) 2 \(e.body) \(e.body) \(nodes)")
        }
        lines.append("$EndElements")
        try lines.joined(separator: "\n").appending("\n").write(to: url, atomically: true, encoding: .utf8)
    }
}
