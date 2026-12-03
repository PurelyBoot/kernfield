
//
//  STLConverter.swift
//  Kernfield - Open Engineering Workbench
//
//  Created for the Kernfield project.
//

import Foundation

final class STLConverter {

    func writeOpenFOAMCompatibleASCIISTL(
        sourceURL: URL,
        destinationFolder: URL
    ) throws -> URL {

        let rawBaseName = sourceURL.deletingPathExtension().lastPathComponent
        let baseName = sanitizedSTLName(rawBaseName)
        let destinationURL = destinationFolder
            .appendingPathComponent("\(baseName)_ascii.stl")

        let data = try Data(contentsOf: sourceURL)

        if isLikelyBinarySTL(data) {
            try convertBinarySTLToASCII(
                data: data,
                name: baseName,
                destinationURL: destinationURL
            )
        } else {
            try normalizeASCIISTL(
                sourceURL: sourceURL,
                name: baseName,
                destinationURL: destinationURL
            )
        }

        return destinationURL
    }

    private func isLikelyBinarySTL(_ data: Data) -> Bool {
        guard data.count >= 84 else {
            return false
        }

        let triangleCount = readUInt32(from: data, at: 80)
        let expectedSize = 84 + Int(triangleCount) * 50

        return expectedSize == data.count
    }

    private func convertBinarySTLToASCII(
        data: Data,
        name: String,
        destinationURL: URL
    ) throws {
        guard data.count >= 84 else {
            throw NSError(domain: "STLConverter", code: 1, userInfo: [
                NSLocalizedDescriptionKey: L("The binary STL file is too small.")
            ])
        }

        let triangleCount = Int(readUInt32(from: data, at: 80))
        var output = "solid \(sanitizedSTLName(name))\n"

        for triangleIndex in 0..<triangleCount {
            let triangleOffset = 84 + triangleIndex * 50

            guard triangleOffset + 49 < data.count else {
                break
            }

            let normalX = readFloat32(from: data, at: triangleOffset)
            let normalY = readFloat32(from: data, at: triangleOffset + 4)
            let normalZ = readFloat32(from: data, at: triangleOffset + 8)

            output += "  facet normal \(formatFloat(normalX)) \(formatFloat(normalY)) \(formatFloat(normalZ))\n"
            output += "    outer loop\n"

            for vertexIndex in 0..<3 {
                let vertexOffset = triangleOffset + 12 + vertexIndex * 12

                let x = readFloat32(from: data, at: vertexOffset)
                let y = readFloat32(from: data, at: vertexOffset + 4)
                let z = readFloat32(from: data, at: vertexOffset + 8)

                output += "      vertex \(formatFloat(x)) \(formatFloat(y)) \(formatFloat(z))\n"
            }

            output += "    endloop\n"
            output += "  endfacet\n"
        }

        output += "endsolid \(sanitizedSTLName(name))\n"

        try output.write(
            to: destinationURL,
            atomically: true,
            encoding: .utf8
        )
    }

    private func normalizeASCIISTL(
        sourceURL: URL,
        name: String,
        destinationURL: URL
    ) throws {
        let content = try String(contentsOf: sourceURL, encoding: .utf8)
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)

        if trimmed.hasPrefix("solid ") {
            try content.write(
                to: destinationURL,
                atomically: true,
                encoding: .utf8
            )
        } else {
            let wrapped = "solid \(sanitizedSTLName(name))\n\(content)\nendsolid \(sanitizedSTLName(name))\n"

            try wrapped.write(
                to: destinationURL,
                atomically: true,
                encoding: .utf8
            )
        }
    }

    private func readUInt32(from data: Data, at offset: Int) -> UInt32 {
        guard offset + 3 < data.count else {
            return 0
        }

        let b0 = UInt32(data[offset])
        let b1 = UInt32(data[offset + 1]) << 8
        let b2 = UInt32(data[offset + 2]) << 16
        let b3 = UInt32(data[offset + 3]) << 24

        return b0 | b1 | b2 | b3
    }

    private func readFloat32(from data: Data, at offset: Int) -> Float {
        Float(bitPattern: readUInt32(from: data, at: offset))
    }

    private func formatFloat(_ value: Float) -> String {
        String(format: "%.7g", Double(value))
    }

    private func sanitizedSTLName(_ name: String) -> String {
        let allowedCharacters = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))

        let sanitizedScalars = name.unicodeScalars.map { scalar in
            allowedCharacters.contains(scalar) ? Character(scalar) : "_"
        }

        var sanitized = String(sanitizedScalars)
            .replacingOccurrences(of: "__+", with: "_", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "_"))

        if sanitized.isEmpty {
            sanitized = "KernfieldSTL"
        }

        let firstScalar = sanitized.unicodeScalars.first
        let startsWithLetterOrUnderscore = firstScalar.map {
            CharacterSet.letters.contains($0) || $0 == "_"
        } ?? false

        if !startsWithLetterOrUnderscore {
            sanitized = "stl_" + sanitized
        }

        return sanitized
    }
}
