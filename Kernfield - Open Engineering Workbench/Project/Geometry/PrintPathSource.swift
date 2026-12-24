//
//  PrintPathSource.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation
import simd

/// The print file behind a reconstructed part and where it lies on the part.
struct PrintPathSource: Equatable, Hashable, Sendable {
    /// Work mesh the paths belong to.
    var stlPath: String
    var toolpathPath: String

    /// Position on the part, stored beside the work mesh.
    private struct Record: Codable {
        /// Columns of the rotation, then the shift [mm].
        var placement: [Double]
    }

    static func sidecarURL(forSTL url: URL) -> URL { url.deletingPathExtension().appendingPathExtension("printpaths.json") }

    static func write(_ placement: PrintPlacement, nextToSTL url: URL) throws {
        let r = placement.rotation, t = placement.translation
        let values = [r.columns.0, r.columns.1, r.columns.2, t].flatMap { [$0.x, $0.y, $0.z] }
        try JSONEncoder().encode(Record(placement: values)).write(to: sidecarURL(forSTL: url), options: .atomic)
    }

    private static func placement(forSTL url: URL) -> PrintPlacement? {
        guard let data = try? Data(contentsOf: sidecarURL(forSTL: url)), let v = try? JSONDecoder().decode(Record.self, from: data).placement,
              v.count == 12, v.allSatisfy(\.isFinite) else { return nil }
        return PrintPlacement(rotation: simd_double3x3(SIMD3(v[0], v[1], v[2]), SIMD3(v[3], v[4], v[5]), SIMD3(v[6], v[7], v[8])),
                              translation: SIMD3(v[9], v[10], v[11]))
    }

    static func read(_ url: URL) throws -> PrintToolpath {
        guard url.pathExtension.lowercased() == "bgcode" else {
            return PrintToolpathParser.parse(gcode: try String(contentsOf: url, encoding: .utf8))
        }
        let decoded = try BgcodeDecoder.decode(fileAt: url)
        return PrintToolpathParser.parse(gcode: decoded.gcodeASCII, metadata: decoded.metadata)
    }

    struct Loaded: Sendable {
        /// Beads of the part only, without support, skirt and purge lines.
        var path: PrintToolpath
        var placement: PrintPlacement
    }

    func load() throws -> Loaded {
        var path = try Self.read(URL(fileURLWithPath: toolpathPath))
        path.segments = try GCodeToolpathReconstructor.partSegments(path).segments
        let stl = URL(fileURLWithPath: stlPath)
        if let placement = Self.placement(forSTL: stl) { return Loaded(path: path, placement: placement) }

        // Imported before the position was stored: on the print bed, or found again on the work mesh.
        let shell = try STLAnalyzer().parseSTL(at: stlPath), box = shell.boundingBox
        let own = GCodeToolpathReconstructor.bounds(path.segments, PrintPlacement())
        let onBed = max(simd_reduce_max(simd_abs(own.low - SIMD3(box.minX, box.minY, box.minZ))),
                        simd_reduce_max(simd_abs(own.high - SIMD3(box.maxX, box.maxY, box.maxZ)))) < 1
        var placement = PrintPlacement()
        if !onBed {
            guard let found = try GCodeToolpathReconstructor.reconstruct(path: path, design: shell).alignment else { throw PrintPathError.unknownPosition }
            placement = found.placement
        }
        try? Self.write(placement, nextToSTL: stl)
        return Loaded(path: path, placement: placement)
    }
}

enum PrintPathError: LocalizedError {
    case unknownPosition
    case tilted
    case tooLarge(Int)

    var errorDescription: String? {
        switch self {
        case .unknownPosition:
            return L("The position of the print paths on this part is not known. Import the print file again.")
        case .tilted:
            return L("The print lines can only be meshed when the layers lie across a main axis of the part. Use averaged cells instead.")
        case .tooLarge(let cells):
            return L("A mesh of every print line would need a grid of \(cells.formatted()) cells. Use two layers per element or averaged cells.")
        }
    }
}
