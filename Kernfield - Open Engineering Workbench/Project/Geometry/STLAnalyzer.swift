//
//  STLAnalyzer.swift
//  Kernfield - Open Engineering Workbench
//
//  Ported from OpenFOAMed STLAnalyzer (bounding box + mesh parse).
//

import Foundation

struct STLBoundingBox: Equatable, Sendable {
    let minX: Double
    let maxX: Double
    let minY: Double
    let maxY: Double
    let minZ: Double
    let maxZ: Double

    var length: Double { maxX - minX }
    var width: Double { maxY - minY }
    var height: Double { maxZ - minZ }

    /// Dimensions in millimetres if the STL is authored in mm (typical CAD export).
    var sizeDescriptionMillimetres: String {
        String(
            format: "L %.1f × W %.1f × H %.1f mm",
            length,
            width,
            height
        )
    }
}

struct STLMesh: Sendable {
    let boundingBox: STLBoundingBox
    let vertices: [Float]
    let indices: [UInt32]

    var triangleCount: Int { indices.count / 3 }
}

enum STLAnalyzerError: LocalizedError {
    case unreadable
    case emptyMesh

    var errorDescription: String? {
        switch self {
        case .unreadable: return L("Could not read STL file.")
        case .emptyMesh: return L("STL file contains no triangles.")
        }
    }
}

struct STLAnalyzer: Sendable {
    func analyzeSTL(at path: String) throws -> STLBoundingBox {
        try parseSTL(at: path).boundingBox
    }

    func parseSTL(at path: String) throws -> STLMesh {
        let data = try Data(contentsOf: URL(fileURLWithPath: path))

        if isLikelyBinarySTL(data) {
            return try parseBinarySTL(data: data)
        }

        let content = try String(contentsOfFile: path, encoding: .utf8)
        return try parseASCIISTL(content: content)
    }

    private func isLikelyBinarySTL(_ data: Data) -> Bool {
        guard data.count >= 84 else { return false }
        let triangleCount = readUInt32(from: data, at: 80)
        let expectedSize = 84 + Int(triangleCount) * 50
        return expectedSize == data.count
    }

    private func parseBinarySTL(data: Data) throws -> STLMesh {
        guard data.count >= 84 else { throw STLAnalyzerError.unreadable }

        let triangleCount = readUInt32(from: data, at: 80)
        guard triangleCount > 0 else { throw STLAnalyzerError.emptyMesh }

        var minX = Double.greatestFiniteMagnitude
        var minY = Double.greatestFiniteMagnitude
        var minZ = Double.greatestFiniteMagnitude
        var maxX = -Double.greatestFiniteMagnitude
        var maxY = -Double.greatestFiniteMagnitude
        var maxZ = -Double.greatestFiniteMagnitude

        var vertices: [Float] = []
        var indices: [UInt32] = []
        vertices.reserveCapacity(Int(triangleCount) * 9)
        indices.reserveCapacity(Int(triangleCount) * 3)

        for triangleIndex in 0..<Int(triangleCount) {
            let triangleOffset = 84 + triangleIndex * 50
            let baseIndex = UInt32(vertices.count / 3)

            for vertexIndex in 0..<3 {
                let vertexOffset = triangleOffset + 12 + vertexIndex * 12
                let x = Double(readFloat32(from: data, at: vertexOffset))
                let y = Double(readFloat32(from: data, at: vertexOffset + 4))
                let z = Double(readFloat32(from: data, at: vertexOffset + 8))

                minX = min(minX, x)
                minY = min(minY, y)
                minZ = min(minZ, z)
                maxX = max(maxX, x)
                maxY = max(maxY, y)
                maxZ = max(maxZ, z)

                vertices.append(contentsOf: [Float(x), Float(y), Float(z)])
            }

            indices.append(contentsOf: [baseIndex, baseIndex + 1, baseIndex + 2])
        }

        return STLMesh(
            boundingBox: STLBoundingBox(
                minX: minX, maxX: maxX,
                minY: minY, maxY: maxY,
                minZ: minZ, maxZ: maxZ
            ),
            vertices: vertices,
            indices: indices
        )
    }

    private func parseASCIISTL(content: String) throws -> STLMesh {
        var minX = Double.greatestFiniteMagnitude
        var minY = Double.greatestFiniteMagnitude
        var minZ = Double.greatestFiniteMagnitude
        var maxX = -Double.greatestFiniteMagnitude
        var maxY = -Double.greatestFiniteMagnitude
        var maxZ = -Double.greatestFiniteMagnitude

        var vertices: [Float] = []
        var indices: [UInt32] = []

        for line in content.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("vertex ") else { continue }
            let parts = trimmed.split(separator: " ")
            guard parts.count >= 4,
                  let x = Double(parts[1]),
                  let y = Double(parts[2]),
                  let z = Double(parts[3]) else { continue }

            minX = min(minX, x)
            minY = min(minY, y)
            minZ = min(minZ, z)
            maxX = max(maxX, x)
            maxY = max(maxY, y)
            maxZ = max(maxZ, z)

            let baseIndex = UInt32(vertices.count / 3)
            vertices.append(contentsOf: [Float(x), Float(y), Float(z)])
            if baseIndex % 3 == 2 {
                indices.append(contentsOf: [baseIndex - 2, baseIndex - 1, baseIndex])
            }
        }

        guard !indices.isEmpty else { throw STLAnalyzerError.emptyMesh }

        return STLMesh(
            boundingBox: STLBoundingBox(
                minX: minX, maxX: maxX,
                minY: minY, maxY: maxY,
                minZ: minZ, maxZ: maxZ
            ),
            vertices: vertices,
            indices: indices
        )
    }

    private func readUInt32(from data: Data, at offset: Int) -> UInt32 {
        guard offset + 3 < data.count else { return 0 }
        return UInt32(data[offset])
            | UInt32(data[offset + 1]) << 8
            | UInt32(data[offset + 2]) << 16
            | UInt32(data[offset + 3]) << 24
    }

    private func readFloat32(from data: Data, at offset: Int) -> Float {
        Float(bitPattern: readUInt32(from: data, at: offset))
    }
}
