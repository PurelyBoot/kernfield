//
//  CalculiXFRDBlocks.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation
import simd

/// All result blocks of an ASCII job.frd in file order (one per output step or
/// eigenmode), for readers that need more than the last displacement field:
/// eigenmodes, temperature histories.
struct CalculiXFRDBlocks: Sendable {
    struct Block: Sendable {
        /// Block name, e.g. DISP, STRESS, NDTEMP.
        var name: String
        /// Step value of the preceding `100C` header: time, or frequency for eigenmodes.
        var value: Double
        var values: [Int: [Double]]
    }

    var positions: [Int: SIMD3<Double>] = [:]
    var elements: [(type: Int, nodes: [Int])] = []
    var blocks: [Block] = []

    func blocks(named name: String) -> [Block] { blocks.filter { $0.name == name } }

    /// Node IDs in ascending order with positions and exterior surface triangles.
    func surface() -> (ids: [Int], positions: [SIMD3<Double>], triangles: [(Int, Int, Int)]) {
        let ids = positions.keys.sorted()
        let index = Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($1, $0) })
        return (ids, ids.map { positions[$0]! }, CalculiXResultsReader.extractSurfaceTriangles(elements: elements, idToIndex: index))
    }

    init(text: String) {
        let lines = text.split(whereSeparator: \.isNewline).map(String.init)
        var stepValue = 0.0
        var index = 0
        while index < lines.count {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("2C") {
                index += 1
                while index < lines.count, !lines[index].trimmingCharacters(in: .whitespaces).hasPrefix("-3") {
                    if let row = CalculiXResultsReader.parseFRDFloatRow(lines[index], valueCount: 3) {
                        positions[row.id] = SIMD3(row.values[0], row.values[1], row.values[2])
                    }
                    index += 1
                }
            } else if trimmed.hasPrefix("3C") {
                index += 1
                var type = 0
                var nodes: [Int] = []
                while index < lines.count {
                    let row = lines[index].trimmingCharacters(in: .whitespaces)
                    if row.hasPrefix("-3") { break }
                    let tokens = CalculiXResultsReader.tokens(row)
                    if row.hasPrefix("-1") {
                        if !nodes.isEmpty { elements.append((type, nodes)); nodes = [] }
                        type = tokens.count >= 3 ? Int(tokens[2]) ?? 0 : 0
                    } else if row.hasPrefix("-2") {
                        nodes.append(contentsOf: tokens.dropFirst().compactMap { Int($0) })
                    }
                    index += 1
                }
                if !nodes.isEmpty { elements.append((type, nodes)) }
            } else if trimmed.hasPrefix("100C") {
                stepValue = Self.headerValue(line) ?? stepValue
            } else if trimmed.hasPrefix("-4") {
                let tokens = CalculiXResultsReader.tokens(trimmed)
                let name = tokens.count > 1 ? tokens[1].uppercased() : ""
                let components = tokens.count > 2 ? Int(tokens[2]) ?? 1 : 1
                index += 1
                var descriptors = 0
                while index < lines.count, lines[index].trimmingCharacters(in: .whitespaces).hasPrefix("-5") {
                    // The "ALL" descriptor of vector blocks has no column of its own.
                    if !lines[index].uppercased().contains("ALL") { descriptors += 1 }
                    index += 1
                }
                let count = max(1, descriptors == 0 ? components : descriptors)
                var values: [Int: [Double]] = [:]
                while index < lines.count {
                    let row = lines[index]
                    if row.trimmingCharacters(in: .whitespaces).hasPrefix("-3") { break }
                    if let parsed = CalculiXResultsReader.parseFRDFloatRow(row, valueCount: count) {
                        values[parsed.id] = parsed.values
                    }
                    index += 1
                }
                blocks.append(Block(name: name, value: stepValue, values: values))
            }
            index += 1
        }
    }

    /// `1X,'100','C',6A1,E12.5,…`: the value follows the six-character set name.
    static func headerValue(_ line: String) -> Double? {
        guard let range = line.range(of: "100C") else { return nil }
        let rest = line[range.upperBound...]
        guard rest.count >= 18 else {
            return CalculiXResultsReader.tokens(String(rest)).dropFirst().first.flatMap(Double.init)
        }
        let start = rest.index(rest.startIndex, offsetBy: 6)
        let end = rest.index(start, offsetBy: 12)
        return Double(rest[start..<end].trimmingCharacters(in: .whitespaces))
    }
}

/// Eigenfrequencies and mode shapes of a *FREQUENCY step.
struct FEMModalResults: Sendable {
    struct Mode: Sendable, Equatable {
        var number: Int
        var frequencyHz: Double
        /// Displacement per node (same order as `nodeIDs`), as written by CalculiX.
        var shape: [SIMD3<Double>]
    }

    var nodeIDs: [Int]
    var positions: [SIMD3<Double>]
    var surfaceTriangles: [(Int, Int, Int)]
    var modes: [Mode]
    /// Modes below the rigid-body cut-off that were left out.
    var excludedRigidBodyModes: Int
    /// Buckling shapes: `frequencyHz` is then the load factor.
    var isBuckling = false

    enum Failure: LocalizedError {
        case noModes, noBucklingFactors
        var errorDescription: String? { self == .noBucklingFactors ? L("CalculiX wrote no buckling factors. Check log.ccx; the part needs a load and supports.") : L("CalculiX wrote no eigenmodes. Check log.ccx: the part may be unsupported with rigid-body modes excluded and no elastic mode in range.") }
    }

    /// Eigenfrequency table of job.dat (cycles/time column).
    static func frequencies(dat text: String) -> [Int: Double] {
        var result: [Int: Double] = [:]
        var inTable = false
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = String(raw)
            if line.contains("E I G E N V A L U E   O U T P U T") { inTable = true; continue }
            if line.contains("P A R T I C I P A T I O N") || line.contains("E I G E N V A L U E   N U M B E R") { inTable = false }
            guard inTable else { continue }
            let tokens = CalculiXResultsReader.tokens(line.trimmingCharacters(in: .whitespaces))
            guard tokens.count >= 4, let mode = Int(tokens[0]), let hz = Double(tokens[3]) else { continue }
            result[mode] = hz
        }
        return result
    }

    init(frd: CalculiXFRDBlocks, dat: String?, rigidBodyCutoffHz: Double?) throws {
        let surface = frd.surface()
        nodeIDs = surface.ids
        positions = surface.positions
        surfaceTriangles = surface.triangles
        let table = dat.map(Self.frequencies) ?? [:]
        var modes: [Mode] = []
        for (offset, block) in frd.blocks(named: "DISP").enumerated() {
            let number = offset + 1
            let hz = table[number] ?? block.value
            let shape = nodeIDs.map { id -> SIMD3<Double> in
                guard let v = block.values[id], v.count >= 3 else { return .zero }
                return SIMD3(v[0], v[1], v[2])
            }
            modes.append(Mode(number: number, frequencyHz: hz, shape: shape))
        }
        let kept = rigidBodyCutoffHz.map { cutoff in modes.filter { $0.frequencyHz >= cutoff } } ?? modes
        excludedRigidBodyModes = modes.count - kept.count
        self.modes = kept
        guard !kept.isEmpty else { throw Failure.noModes }
    }

    static func read(casePath: String, rigidBodyCutoffHz: Double?) throws -> FEMModalResults {
        let folder = URL(fileURLWithPath: casePath)
        let frdURL = folder.appendingPathComponent("\(CalculiXCaseBuilder.jobName).frd")
        guard FileManager.default.fileExists(atPath: frdURL.path) else { throw CalculiXResultsReaderError.frdMissing(frdURL.path) }
        let dat = try? String(contentsOf: folder.appendingPathComponent("\(CalculiXCaseBuilder.jobName).dat"), encoding: .utf8)
        return try FEMModalResults(frd: CalculiXFRDBlocks(text: try String(contentsOf: frdURL, encoding: .utf8)),
                                   dat: dat, rigidBodyCutoffHz: rigidBodyCutoffHz)
    }

    /// One mode as nodal results, so the normal deformed-mesh preview can show it.
    func nodalResults(mode index: Int) -> FEMNodalResults {
        let mode = modes[max(0, min(index, modes.count - 1))]
        let nodes = nodeIDs.indices.map { i in
            FEMNodalResults.Node(id: nodeIDs[i], position: positions[i], displacement: mode.shape[i], vonMises: nil)
        }
        let magnitudes = mode.shape.map(simd_length)
        let maxU = magnitudes.max() ?? 0
        return FEMNodalResults(nodes: nodes, surfaceTriangles: surfaceTriangles, maxDisplacementMagnitude: maxU,
                               displayDisplacementMagnitude: max(maxU, 1e-15), maxVonMises: nil, displayVonMises: nil)
    }
}
