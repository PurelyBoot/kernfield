//
//  CalculiXResultsReader.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation
import simd

struct CalculiXSolveSummary: Equatable, Sendable {
    var jobName: String
    var frdPresent: Bool
    var datPresent: Bool
    var logPresent: Bool
    var datTail: String
    var statusLine: String
    var maxDisplacementMagnitude: Double?
    var displayDisplacementMagnitude: Double?
    var maxVonMises: Double?
    var displayVonMises: Double?
    /// Position of the actual maximum stress, in metres.
    var peakVonMisesPosition: SIMD3<Double>?
    var nodeCount: Int
    var surfaceTriangleCount: Int
}

struct FEMNodalResults: Sendable {
    struct Node: Equatable, Sendable {
        var id: Int
        var position: SIMD3<Double>
        var displacement: SIMD3<Double>
        var vonMises: Double?
        var stress: FEMStress? = nil
    }

    var nodes: [Node]
    /// Exterior surface triangles as indices into `nodes` (not CalculiX IDs).
    var surfaceTriangles: [(Int, Int, Int)]
    var maxDisplacementMagnitude: Double
    /// Robust colormap / deformation reference (95th percentile of |u|).
    var displayDisplacementMagnitude: Double
    var maxVonMises: Double?
    /// Robust stress legend (95th percentile).
    var displayVonMises: Double?
    /// True when median/p95 |u| is non-physical vs model size (singular / unconstrained).
    var isDisplacementPathological: Bool = false
    /// Largest equivalent plastic strain (PEEQ); nil without plasticity.
    var maxPlasticStrain: Double? = nil
    /// Share of the load reached by the last converged increment (1 = all).
    var loadFraction: Double? = nil
    /// 99.5th percentile of tension and compression along global x, y, z [Pa].
    var tensileStress: SIMD3<Double>? = nil
    var compressiveStress: SIMD3<Double>? = nil
    /// Volume elements as indices into `nodes`, for values inside the part.
    var elements: [[Int32]] = []
    /// Part number of each element (order of the materials in the deck).
    var elementBodies: [Int] = []
    /// Part number of each node; empty with a single part.
    var nodeBodies: [Int32] = []
    /// Worst value over several load cases; the nodal values never occur together.
    var isEnvelope = false
    /// Shape drawn for an envelope: the load case that moves most. Empty = undeformed.
    var envelopeShape: [SIMD3<Double>] = []
    /// Contact pressure per node [Pa], 0 away from contacts; empty without contact.
    var contactPressure: [Double] = []

    /// Display scale of the safety-factor field: values above are shown as "safe".
    static func safetyFactorDisplayMaximum(designSafetyFactor: Double) -> Double { max(3, designSafetyFactor * 2) }

    /// Surface mesh coloured by the chosen quantity. Stresses are shown in MPa and
    /// displacements in mm so the legend reads in engineering units.
    func meshData(quantity: ResultsColorQuantity, yieldStrengthPa: Double? = nil, designSafetyFactor: Double = 1.5,
                  nodeYields: [Double]? = nil) -> ResultsMeshData {
        nodeField(quantity: quantity, yieldStrengthPa: yieldStrengthPa, designSafetyFactor: designSafetyFactor,
                  nodeYields: nodeYields).withoutUnusedVertices()
    }

    /// Like `meshData`, but with all nodes in their order, also those inside the part.
    func nodeField(quantity: ResultsColorQuantity, yieldStrengthPa: Double? = nil, designSafetyFactor: Double = 1.5,
                   nodeYields: [Double]? = nil) -> ResultsMeshData {
        let vertices = nodes.map {
            SIMD3<Float>(Float($0.position.x), Float($0.position.y), Float($0.position.z))
        }

        let rawMags = nodes.map { simd_length($0.displacement) }
        let p99 = Self.percentile(rawMags, 0.99)
        let clampU = max(p99, displayDisplacementMagnitude, 1e-15)

        // Pathological solves: show the undeformed Benchy — scaled runaway u becomes a "football".
        let displacements: [SIMD3<Float>]
        if isDisplacementPathological || (isEnvelope && envelopeShape.count != nodes.count) {
            displacements = Array(repeating: .zero, count: nodes.count)
        } else {
            displacements = nodes.indices.map { index in
                let d = isEnvelope ? envelopeShape[index] : nodes[index].displacement
                let mag = simd_length(d)
                let clamped = mag > clampU && mag > 1e-30 ? d * (clampU / mag) : d
                return SIMD3<Float>(Float(clamped.x), Float(clamped.y), Float(clamped.z))
            }
        }

        let scalars: [Float]
        let minS: Float
        let maxS: Float
        var style = FieldColormapStyle.sequential
        switch quantity {
        case .vonMises:
            let rawVM = nodes.map { $0.vonMises ?? 0 }
            let displayVM = max(displayVonMises ?? Self.percentile(rawVM, 0.95), 1e-15)
            scalars = rawVM.map { Float(min($0, displayVM) / 1e6) }
            minS = 0
            maxS = Float(displayVM / 1e6)
        case .safetyFactor:
            let cap = Self.safetyFactorDisplayMaximum(designSafetyFactor: designSafetyFactor)
            let yield = max(yieldStrengthPa ?? 0, 0)
            scalars = nodes.enumerated().map { index, node in
                let yield = nodeYields?[index] ?? yield
                guard let stress = node.vonMises, stress > 0, yield > 0 else { return Float(cap) }
                return Float(min(cap, yield / stress))
            }
            minS = 0
            maxS = Float(cap)
            style = .safety
        case .displacementMagnitude, .pressure, .velocityMagnitude:
            if isDisplacementPathological {
                // Don't paint a 1e8 m legend on an undeformed mesh.
                scalars = Array(repeating: 0, count: nodes.count)
                minS = 0
                maxS = Float(max(displayDisplacementMagnitude, 1e-6) * 1e3)
            } else {
                let displayMax = max(displayDisplacementMagnitude, 1e-15)
                scalars = rawMags.map { Float(min($0, displayMax) * 1e3) }
                minS = 0
                maxS = Float(displayMax * 1e3)
            }
        }

        var indices: [UInt32] = []
        indices.reserveCapacity(surfaceTriangles.count * 3)
        for tri in surfaceTriangles {
            indices.append(contentsOf: [UInt32(tri.0), UInt32(tri.1), UInt32(tri.2)])
        }

        let label: String
        let unit: String
        switch quantity {
        case .vonMises:
            label = ResultsColorQuantity.vonMises.title
            unit = "MPa"
        case .safetyFactor:
            label = L("Safety factor (yield ÷ von Mises)")
            unit = L("≥ target is safe · red < 1 yields")
        default:
            label = ResultsColorQuantity.displacementMagnitude.title
            unit = "mm"
        }

        return ResultsMeshData(
            vertices: vertices,
            displacements: displacements,
            scalars: scalars,
            indices: indices,
            scalarLabel: label,
            scalarUnit: unit,
            minScalar: minS,
            maxScalar: maxS,
            colormapStyle: style
        )
    }

    static func percentile(_ values: [Double], _ p: Double) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        let clamped = min(1, max(0, p))
        let idx = Int((Double(sorted.count - 1) * clamped).rounded(.down))
        return sorted[min(idx, sorted.count - 1)]
    }
}

enum CalculiXResultsReaderError: LocalizedError, Equatable {
    case frdMissing(String)
    case unreadable
    case noNodes
    case noDisplacements
    case missingLoadCases(found: Int, expected: Int)

    var errorDescription: String? {
        switch self {
        case .frdMissing(let path):
            return L("CalculiX FRD not found at \(path).")
        case .unreadable:
            return L("Could not read CalculiX FRD.")
        case .noNodes:
            return L("FRD contains no nodes.")
        case .noDisplacements:
            return L("FRD contains no DISP block.")
        case .missingLoadCases(let found, let expected):
            return L("Only \(found) of \(expected) load cases were solved. Start the solver again.")
        }
    }
}

/// Post-solve CalculiX reader: file presence + FRD DISP / STRESS parsing for in-app viz.
struct CalculiXResultsReader {
    struct Loaded: Sendable {
        var summary: CalculiXSolveSummary
        /// The only case, or the worst value of all.
        var nodal: FEMNodalResults?
        /// Empty with a single case.
        var cases: [FEMLoadCaseResult] = []
    }

    /// Everything the result page needs, with one pass over the result file.
    func loadAll(casePath: String) -> Loaded {
        let cases = (try? readLoadCases(casePath: casePath)) ?? []
        let nodal = cases.isEmpty ? nil : FEMNodalResults.envelope(cases.map(\.results))
        return Loaded(summary: readSummary(casePath: casePath, results: nodal), nodal: nodal, cases: cases.count > 1 ? cases : [])
    }

    /// `results` spares reading a large file twice.
    func readSummary(casePath: String, jobName: String = CalculiXCaseBuilder.jobName, results known: FEMNodalResults? = nil) -> CalculiXSolveSummary {
        let caseURL = URL(fileURLWithPath: casePath)
        let frd = caseURL.appendingPathComponent("\(jobName).frd")
        let dat = caseURL.appendingPathComponent("\(jobName).dat")
        let log = caseURL.appendingPathComponent(CalculiXSolverPipeline.logFileName())

        let frdPresent = FileManager.default.fileExists(atPath: frd.path)
        let datPresent = FileManager.default.fileExists(atPath: dat.path)
        let logPresent = FileManager.default.fileExists(atPath: log.path)
        let datTail = datPresent
            ? OpenFOAMMeshPipeline.readLogTail(at: dat, maxBytes: 2_048).trimmingCharacters(in: .whitespacesAndNewlines)
            : ""

        var maxU: Double?
        var displayU: Double?
        var maxVM: Double?
        var displayVM: Double?
        var peakVMPosition: SIMD3<Double>?
        var nodeCount = 0
        var triCount = 0

        if frdPresent, let results = known ?? (try? readNodalResults(from: frd)) {
            maxU = results.maxDisplacementMagnitude
            displayU = results.displayDisplacementMagnitude
            maxVM = results.maxVonMises
            displayVM = results.displayVonMises
            if maxVM != nil {
                peakVMPosition = results.nodes.max { ($0.vonMises ?? -.infinity) < ($1.vonMises ?? -.infinity) }?.position
            }
            nodeCount = results.nodes.count
            triCount = results.surfaceTriangles.count
        }

        let statusLine: String
        if let displayU {
            if let displayVM {
                statusLine = String(
                    format: L("FRD loaded · typical |u| = %.4g m · typical von Mises = %.4g Pa · %d nodes"),
                    displayU, displayVM, nodeCount
                )
            } else {
                statusLine = String(
                    format: L("FRD loaded · typical |u| = %.4g m · %d nodes (no STRESS block)"),
                    displayU, nodeCount
                )
            }
        } else if frdPresent || datPresent {
            statusLine = L("Solve outputs present (\(jobName).frd\(frdPresent ? "" : " missing"), \(jobName).dat\(datPresent ? "" : " missing")).")
        } else if logPresent {
            statusLine = L("No .frd/.dat yet — check \(CalculiXSolverPipeline.logFileName()).")
        } else {
            statusLine = L("No CalculiX results found in case.")
        }

        return CalculiXSolveSummary(
            jobName: jobName,
            frdPresent: frdPresent,
            datPresent: datPresent,
            logPresent: logPresent,
            datTail: datTail,
            statusLine: statusLine,
            maxDisplacementMagnitude: maxU,
            displayDisplacementMagnitude: displayU,
            maxVonMises: maxVM,
            displayVonMises: displayVM,
            peakVonMisesPosition: peakVMPosition,
            nodeCount: nodeCount,
            surfaceTriangleCount: triCount
        )
    }

    func readNodalResults(casePath: String, jobName: String = CalculiXCaseBuilder.jobName) throws -> FEMNodalResults {
        let frd = URL(fileURLWithPath: casePath).appendingPathComponent("\(jobName).frd")
        guard FileManager.default.fileExists(atPath: frd.path) else {
            throw CalculiXResultsReaderError.frdMissing(frd.path)
        }
        return try readNodalResults(from: frd)
    }

    /// With several solved load cases the worst value of each node.
    func readNodalResults(from frdURL: URL) throws -> FEMNodalResults {
        let folder = frdURL.deletingLastPathComponent().path
        if FEMSolvedCases.read(casePath: folder).count > 1 {
            let cases = try readLoadCases(casePath: folder, jobName: frdURL.deletingPathExtension().lastPathComponent)
            return FEMNodalResults.envelope(cases.map(\.results))
        }
        let text = try String(contentsOf: frdURL, encoding: .utf8)
        return try parseFRD(text, printLevels: CalculiXVoxelMesher.printLevels(casePath: frdURL.deletingLastPathComponent().path))
    }

    /// Results of every solved load case; one unnamed entry for a deck with a single case.
    func readLoadCases(casePath: String, jobName: String = CalculiXCaseBuilder.jobName) throws -> [FEMLoadCaseResult] {
        let names = FEMSolvedCases.read(casePath: casePath)
        guard names.count > 1 else { return [.init(id: UUID(), name: "", results: try readNodalResults(casePath: casePath, jobName: jobName))] }
        let frd = URL(fileURLWithPath: casePath).appendingPathComponent("\(jobName).frd")
        guard FileManager.default.fileExists(atPath: frd.path) else { throw CalculiXResultsReaderError.frdMissing(frd.path) }
        let text = try String(contentsOf: frd, encoding: .utf8)
        let steps = try parseFRDSteps(text, printLevels: CalculiXVoxelMesher.printLevels(casePath: casePath), separatesSteps: true)
        // A cancelled run leaves fewer steps than cases; half a set must not pass as the worst case.
        guard steps.count == names.count else { throw CalculiXResultsReaderError.missingLoadCases(found: steps.count, expected: names.count) }
        return zip(names, steps).map { .init(id: $0.id, name: $0.name, results: $1) }
    }

    func parseFRD(_ text: String, printLevels: [PrintedFill.Level]? = nil) throws -> FEMNodalResults {
        try parseFRDSteps(text, printLevels: printLevels, separatesSteps: false)[0]
    }

    /// Values of one analysis step.
    private struct StepValues {
        var displacements: [Int: SIMD3<Double>] = [:]
        var stresses: [Int: (sxx: Double, syy: Double, szz: Double, sxy: Double, syz: Double, szx: Double)] = [:]
        var plastic: [Int: Double] = [:]
        var pressures: [Int: Double] = [:]
        var value: Double?
        var number = 1
    }

    /// With `separatesSteps` one result per step, otherwise the last value of every node.
    func parseFRDSteps(_ text: String, printLevels: [PrintedFill.Level]? = nil, separatesSteps: Bool) throws -> [FEMNodalResults] {
        let lines = text.split(whereSeparator: \.isNewline).map(String.init)

        var positions: [Int: SIMD3<Double>] = [:]
        var elements: [(type: Int, nodes: [Int])] = []
        var bodies: [Int] = []
        var steps = [StepValues()]
        var current = 0

        var index = 0
        while index < lines.count {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.hasPrefix("100C") { steps[current].value = CalculiXFRDBlocks.headerValue(line) ?? steps[current].value }
            if trimmed.hasPrefix("1PSTEP") {
                let number = Self.tokens(trimmed).last.flatMap { Int($0) } ?? steps[current].number
                if separatesSteps, number != steps[current].number, !steps[current].displacements.isEmpty {
                    steps.append(StepValues())
                    current += 1
                }
                steps[current].number = number
            }
            if trimmed.hasPrefix("2C") || line.contains("    2C") {
                index += 1
                while index < lines.count {
                    let row = lines[index]
                    let rowTrim = row.trimmingCharacters(in: .whitespaces)
                    if rowTrim.hasPrefix("-3") { break }
                    if rowTrim.hasPrefix("-1") {
                        if let parsed = Self.parseFRDFloatRow(row, valueCount: 3) {
                            positions[parsed.id] = SIMD3(parsed.values[0], parsed.values[1], parsed.values[2])
                        }
                    }
                    index += 1
                }
            } else if trimmed.hasPrefix("3C") || line.contains("    3C") {
                index += 1
                var currentType = 0
                var currentBody = 1
                var currentNodes: [Int] = []
                while index < lines.count {
                    let row = lines[index]
                    let rowTrim = row.trimmingCharacters(in: .whitespaces)
                    if rowTrim.hasPrefix("-3") { break }
                    if rowTrim.hasPrefix("-1") {
                        if !currentNodes.isEmpty {
                            elements.append((currentType, currentNodes))
                            bodies.append(currentBody)
                            currentNodes = []
                        }
                        let tokens = Self.tokens(rowTrim)
                        // -1  elemId  type  group  material
                        if tokens.count >= 3, let type = Int(tokens[2]) {
                            currentType = type
                            currentBody = tokens.count >= 5 ? Int(tokens[4]) ?? 1 : 1
                        }
                    } else if rowTrim.hasPrefix("-2") {
                        let tokens = Self.tokens(rowTrim)
                        for token in tokens.dropFirst() {
                            if let nid = Int(token) {
                                currentNodes.append(nid)
                            }
                        }
                    }
                    index += 1
                }
                if !currentNodes.isEmpty {
                    elements.append((currentType, currentNodes))
                    bodies.append(currentBody)
                }
            } else if let block = Self.parseResultHeader(trimmed) ?? Self.parseResultHeader(line) {
                index += 1
                // Skip -5 component descriptors until -1 data rows.
                while index < lines.count {
                    let peek = lines[index].trimmingCharacters(in: .whitespaces)
                    if peek.hasPrefix("-5") {
                        index += 1
                        continue
                    }
                    break
                }
                while index < lines.count {
                    let row = lines[index]
                    let rowTrim = row.trimmingCharacters(in: .whitespaces)
                    if rowTrim.hasPrefix("-3") { break }
                    if rowTrim.hasPrefix("-1") {
                        switch block {
                        case .disp:
                            if let parsed = Self.parseFRDFloatRow(row, valueCount: 3) {
                                steps[current].displacements[parsed.id] = SIMD3(
                                    parsed.values[0], parsed.values[1], parsed.values[2]
                                )
                            }
                        case .stress:
                            if let parsed = Self.parseFRDFloatRow(row, valueCount: 6) {
                                steps[current].stresses[parsed.id] = (
                                    sxx: parsed.values[0], syy: parsed.values[1], szz: parsed.values[2],
                                    sxy: parsed.values[3], syz: parsed.values[4], szx: parsed.values[5]
                                )
                            }
                        case .plasticStrain:
                            if let parsed = Self.parseFRDFloatRow(row, valueCount: 1) { steps[current].plastic[parsed.id] = parsed.values[0] }
                        case .contact:
                            // COPEN, CSLIP1, CSLIP2, CPRESS, CSHEAR1, CSHEAR2
                            if let parsed = Self.parseFRDFloatRow(row, valueCount: 6) { steps[current].pressures[parsed.id] = max(0, parsed.values[3]) }
                        case .other:
                            break
                        }
                    }
                    index += 1
                }
            }
            index += 1
        }

        guard !positions.isEmpty else { throw CalculiXResultsReaderError.noNodes }
        guard !steps.contains(where: \.displacements.isEmpty) else { throw CalculiXResultsReaderError.noDisplacements }

        // Auxiliary nodes of bolts and bearings belong to no volume element.
        let inElements = Set(elements.flatMap(\.nodes))
        let sortedIDs = (inElements.isEmpty ? positions.keys.sorted() : positions.keys.filter(inElements.contains).sorted())
        var idToIndex: [Int: Int] = [:]
        idToIndex.reserveCapacity(sortedIDs.count)

        // Factor from the smeared stress of a cell to the stress in the plastic.
        var plasticFactor: [Int: Double] = [:]
        if let printLevels, let highest = bodies.max(), highest <= printLevels.count {
            // Cells of a printed part are smeared: walls or infill plus air. The plastic in
            // them carries the stress divided by the relative strength of the cell.
            var sums: [Int: (stiffness: Double, count: Double)] = [:]
            for (element, body) in zip(elements, bodies) {
                let stiffness = printLevels[max(body, 1) - 1].stiffness
                for id in element.nodes { let old = sums[id] ?? (0, 0); sums[id] = (old.stiffness + stiffness, old.count + 1) }
            }
            for (id, sum) in sums where sum.stiffness > 0 {
                plasticFactor[id] = sum.count / sum.stiffness
            }
            bodies = [Int](repeating: 1, count: bodies.count)
        }

        for (idx, id) in sortedIDs.enumerated() { idToIndex[id] = idx }
        let surface = Self.extractSurfaceTriangles(elements: elements, idToIndex: idToIndex)
        let indexedElements = elements.compactMap { element -> [Int32]? in
            let indices = element.nodes.compactMap { idToIndex[$0].map(Int32.init) }
            return indices.count == element.nodes.count ? indices : nil
        }

        func result(of step: StepValues) -> FEMNodalResults {
            let displacements = step.displacements
            var stresses = step.stresses
            for (id, f) in plasticFactor {
                guard let s = stresses[id] else { continue }
                stresses[id] = (sxx: s.sxx * f, syy: s.syy * f, szz: s.szz * f, sxy: s.sxy * f, syz: s.syz * f, szx: s.szx * f)
            }
            var nodes: [FEMNodalResults.Node] = []
            nodes.reserveCapacity(sortedIDs.count)
            var maxU = 0.0
            var maxVM: Double?

            for id in sortedIDs {
                let position = positions[id]!
                let disp = displacements[id] ?? .zero
                let mag = simd_length(disp)
                maxU = max(maxU, mag)

                var vm: Double?
                if let s = stresses[id] {
                    vm = Self.vonMises(
                        sxx: s.sxx, syy: s.syy, szz: s.szz,
                        sxy: s.sxy, syz: s.syz, szx: s.szx
                    )
                    maxVM = max(maxVM ?? vm!, vm!)
                }

                nodes.append(
                    FEMNodalResults.Node(
                        id: id,
                        position: position,
                        displacement: disp,
                        vonMises: vm,
                        stress: stresses[id].map { FEMStress(xx: $0.sxx, yy: $0.syy, zz: $0.szz, xy: $0.sxy, yz: $0.syz, zx: $0.szx) }
                    )
                )
            }

            let allMags = nodes.map { simd_length($0.displacement) }
            let p50 = FEMNodalResults.percentile(allMags, 0.50)
            let p95 = max(FEMNodalResults.percentile(allMags, 0.95), 1e-15)
            let vmValues = nodes.compactMap(\.vonMises)
            let displayVM = vmValues.isEmpty ? nil : max(FEMNodalResults.percentile(vmValues, 0.95), 1e-15)

            let xs = nodes.map(\.position.x)
            let ys = nodes.map(\.position.y)
            let zs = nodes.map(\.position.z)
            let extent = max(
                (xs.max() ?? 0) - (xs.min() ?? 0),
                (ys.max() ?? 0) - (ys.min() ?? 0),
                (zs.max() ?? 0) - (zs.min() ?? 0),
                1e-6
            )
            // Flag only clearly non-physical solves (singular / unconstrained), not soft-plastic mm-scale motion.
            let pathological = p95 > max(extent * 0.8, 0.25)
                || p50 > max(extent * 0.4, 0.1)

            func component(_ pick: (SIMD3<Double>) -> Double) -> Double {
                max(0, FEMNodalResults.percentile(stresses.values.map { pick(SIMD3($0.sxx, $0.syy, $0.szz)) }, 0.995))
            }
            var nodeBodies: [Int32] = []
            if Set(bodies).count > 1 {
                nodeBodies = [Int32](repeating: 1, count: nodes.count)
                for (element, body) in zip(elements, bodies) {
                    for id in element.nodes { if let index = idToIndex[id] { nodeBodies[index] = Int32(body) } }
                }
            }
            return FEMNodalResults(
                nodes: nodes,
                surfaceTriangles: surface,
                maxDisplacementMagnitude: maxU,
                displayDisplacementMagnitude: p95,
                maxVonMises: maxVM,
                displayVonMises: displayVM,
                isDisplacementPathological: pathological,
                maxPlasticStrain: step.plastic.values.max(),
                // Total time counts the preload step too.
                loadFraction: step.value.map { $0 - Double(step.number - 1) },
                tensileStress: stresses.isEmpty ? nil : SIMD3(component { $0.x }, component { $0.y }, component { $0.z }),
                compressiveStress: stresses.isEmpty ? nil : SIMD3(component { -$0.x }, component { -$0.y }, component { -$0.z }),
                elements: indexedElements,
                elementBodies: bodies,
                nodeBodies: nodeBodies,
                contactPressure: step.pressures.isEmpty ? [] : sortedIDs.map { step.pressures[$0] ?? 0 }
            )
        }
        return steps.map(result)
    }

    // MARK: - Parsing helpers

    private enum ResultBlock {
        case disp
        case stress
        case plasticStrain
        case contact
        case other
    }

    private static func parseResultHeader(_ line: String) -> ResultBlock? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("-4") else { return nil }
        let upper = trimmed.uppercased()
        if upper.contains("DISP") { return .disp }
        if upper.contains("STRESS") { return .stress }
        if tokens(trimmed).dropFirst().first?.uppercased() == "PE" { return .plasticStrain }
        if upper.contains("CONTACT") { return .contact }
        return .other
    }

    /// CalculiX ASCII FRD uses fixed columns: `-1` + `%10d` + N×`%12.5E` (often no spaces).
    static func parseFRDFloatRow(_ line: String, valueCount: Int) -> (id: Int, values: [Double])? {
        guard let marker = line.range(of: "-1") else { return nil }
        let rest = line[marker.upperBound...]
        guard rest.count >= 10 + valueCount * 12 else {
            return parseFRDFloatRowWhitespace(line, valueCount: valueCount)
        }
        let idField = rest.prefix(10).trimmingCharacters(in: .whitespaces)
        guard let id = Int(idField) else {
            return parseFRDFloatRowWhitespace(line, valueCount: valueCount)
        }
        var values: [Double] = []
        values.reserveCapacity(valueCount)
        var cursor = rest.index(rest.startIndex, offsetBy: 10)
        for _ in 0..<valueCount {
            guard cursor < rest.endIndex else {
                return parseFRDFloatRowWhitespace(line, valueCount: valueCount)
            }
            let end = rest.index(cursor, offsetBy: 12, limitedBy: rest.endIndex) ?? rest.endIndex
            let field = rest[cursor..<end].trimmingCharacters(in: .whitespaces)
            guard let value = Double(field) else {
                return parseFRDFloatRowWhitespace(line, valueCount: valueCount)
            }
            values.append(value)
            cursor = end
        }
        return (id, values)
    }

    private static func parseFRDFloatRowWhitespace(
        _ line: String,
        valueCount: Int
    ) -> (id: Int, values: [Double])? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("-1") else { return nil }
        let parts = tokens(trimmed)
        guard parts.count >= 2 + valueCount, let id = Int(parts[1]) else { return nil }
        let values = parts.dropFirst(2).prefix(valueCount).compactMap(Double.init)
        guard values.count == valueCount else { return nil }
        return (id, Array(values))
    }

    static func tokens(_ line: String) -> [String] {
        line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
    }

    static func vonMises(
        sxx: Double, syy: Double, szz: Double,
        sxy: Double, syz: Double, szx: Double
    ) -> Double {
        let term1 = (sxx - syy) * (sxx - syy)
        let term2 = (syy - szz) * (syy - szz)
        let term3 = (szz - sxx) * (szz - sxx)
        let shear = 3.0 * (sxy * sxy + syz * syz + szx * szx)
        return sqrt(0.5 * (term1 + term2 + term3) + shear)
    }

    /// Exterior faces of volume elements.
    static func extractSurfaceTriangles(
        elements: [(type: Int, nodes: [Int])],
        idToIndex: [Int: Int]
    ) -> [(Int, Int, Int)] {
        // Count shared quads (hex) / tris (tet) so mismatched diagonals cannot leak interior faces.
        var quadCount: [String: Int] = [:]
        var quadOrient: [String: (Int, Int, Int, Int)] = [:]
        var triCount: [String: Int] = [:]
        var triOrient: [String: (Int, Int, Int)] = [:]

        func addQuad(_ a: Int, _ b: Int, _ c: Int, _ d: Int) {
            let key = [a, b, c, d].sorted().map(String.init).joined(separator: ",")
            quadCount[key, default: 0] += 1
            if quadOrient[key] == nil { quadOrient[key] = (a, b, c, d) }
        }
        func addTri(_ a: Int, _ b: Int, _ c: Int) {
            let key = [a, b, c].sorted().map(String.init).joined(separator: ",")
            triCount[key, default: 0] += 1
            if triOrient[key] == nil { triOrient[key] = (a, b, c) }
        }

        for element in elements {
            let corners = cornerNodes(type: element.type, nodes: element.nodes)
            if corners.count >= 8 {
                let q = corners
                addQuad(q[0], q[1], q[2], q[3]) // bottom
                addQuad(q[4], q[5], q[6], q[7]) // top
                addQuad(q[0], q[1], q[5], q[4]) // -Y
                addQuad(q[1], q[2], q[6], q[5]) // +X
                addQuad(q[2], q[3], q[7], q[6]) // +Y
                addQuad(q[3], q[0], q[4], q[7]) // -X
            } else if corners.count >= 4 {
                addTri(corners[0], corners[2], corners[1])
                addTri(corners[0], corners[1], corners[3])
                addTri(corners[1], corners[2], corners[3])
                addTri(corners[0], corners[3], corners[2])
            }
        }

        var triangles: [(Int, Int, Int)] = []
        for (key, count) in quadCount where count == 1 {
            guard let (a, b, c, d) = quadOrient[key],
                  let ia = idToIndex[a], let ib = idToIndex[b],
                  let ic = idToIndex[c], let id = idToIndex[d] else { continue }
            triangles.append((ia, ib, ic))
            triangles.append((ia, ic, id))
        }
        for (key, count) in triCount where count == 1 {
            guard let (a, b, c) = triOrient[key],
                  let ia = idToIndex[a], let ib = idToIndex[b], let ic = idToIndex[c] else {
                continue
            }
            triangles.append((ia, ib, ic))
        }
        return triangles
    }

    /// FRD element type codes: 1 = hex8, 3 = tet4, 4 = tet10. Prefer node count.
    private static func cornerNodes(type: Int, nodes: [Int]) -> [Int] {
        if nodes.count == 10 { return Array(nodes.prefix(4)) }
        if nodes.count >= 8 { return Array(nodes.prefix(8)) }
        switch type {
        case 1:
            return Array(nodes.prefix(min(8, nodes.count)))
        case 3, 4:
            return Array(nodes.prefix(min(4, nodes.count)))
        default:
            if nodes.count >= 4 { return Array(nodes.prefix(4)) }
            return nodes
        }
    }
}
