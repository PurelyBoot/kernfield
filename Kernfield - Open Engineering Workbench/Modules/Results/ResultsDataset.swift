//
//  ResultsDataset.swift
//  Kernfield - Open Engineering Workbench
//
//  A finished CFD or FEM case as the Results module sees it: the volume, the
//  surface of the body and one or more states (load cases or mode shapes).
//

import Foundation
import simd

/// A finished case that can be opened.
struct ResultsSource: Identifiable, Hashable, Sendable {
    enum Kind: String, Sendable { case cfd, fem, heat }
    var kind: Kind
    var path: String
    var name: String
    var modifiedAt: Date
    var id: String { path }

    /// Cases with readable results in these folders and at these paths, newest first.
    static func find(roots: [URL], paths: [String]) -> [ResultsSource] {
        let files = FileManager.default
        var seen: Set<String> = []
        let folders = roots.flatMap { (try? files.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? [] }
            + paths.map { URL(fileURLWithPath: $0) }
        func date(_ url: URL) -> Date { (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast }
        /// Temperatures lie in a folder of their own inside the flow case.
        func heat(in folder: URL) -> ResultsSource? {
            let own = folder.appendingPathComponent(CFDHeatCaseWriter.folderName), result = own.appendingPathComponent(CFDHeatResult.fileName)
            guard files.fileExists(atPath: result.path), files.fileExists(atPath: own.appendingPathComponent("VTK/solid").path) else { return nil }
            return ResultsSource(kind: .heat, path: own.standardizedFileURL.path, name: L("\(folder.lastPathComponent) · temperature"), modifiedAt: date(result))
        }
        return folders.flatMap { folder -> [ResultsSource] in
            let path = folder.standardizedFileURL.path
            guard seen.insert(path).inserted else { return [] }
            if folder.lastPathComponent == CFDHeatCaseWriter.folderName, let own = heat(in: folder.deletingLastPathComponent()) { return [own] }
            let frd = folder.appendingPathComponent("\(CalculiXCaseBuilder.jobName).frd")
            let kind: Kind, marker: URL
            if files.fileExists(atPath: frd.path) {
                (kind, marker) = (.fem, frd)
            } else if files.fileExists(atPath: folder.appendingPathComponent("system/controlDict").path),
                      let surface = OpenFOAMSurfacePreviewPipeline.findPreferredSurfaceVTK(in: path) {
                (kind, marker) = (.cfd, surface)
            } else { return [heat(in: folder)].compactMap { $0 } }
            let own = ResultsSource(kind: kind, path: path, name: folder.lastPathComponent, modifiedAt: date(marker))
            return [own] + (kind == .cfd ? [heat(in: folder)].compactMap { $0 } : [])
        }
        .sorted { $0.modifiedAt > $1.modifiedAt }
    }
}

/// Triangles of a body with values at their corners.
struct FieldSurface: Sendable {
    var points: [SIMD3<Float>]
    var indices: [UInt32]

    var bounds: (low: SIMD3<Float>, high: SIMD3<Float>) {
        guard var low = points.first else { return (.zero, .zero) }
        var high = low
        for p in points { low = simd_min(low, p); high = simd_max(high, p) }
        return (low, high)
    }
}

/// One load case, one mode shape or the flow.
struct ResultsState: Sendable {
    var name: String
    /// Values at the points of the volume; empty without a volume.
    var volumeFields: [ResultsField] = []
    var surfaceFields: [ResultsField] = []
    /// Displacements [m] for a deformed drawing.
    var volumeShape: [SIMD3<Float>]?
    var surfaceShape: [SIMD3<Float>]?

    /// Everything the surface or the volume can show, in a fixed order.
    var fields: [ResultsField] { volumeFields + surfaceFields.filter { s in !volumeFields.contains { $0.id == s.id } } }
}

struct ResultsDataset: Sendable {
    /// Power [W] the flow has lost up to a position [mm] along its axis; filled with the vortex fields.
    var lostPower: [SIMD2<Double>] = []

    struct Flow: Equatable, Sendable {
        var direction: CFDFlowDirection
        var up: CFDUpDirection
        var speed: Double
        var density: Double
    }

    var source: ResultsSource
    var volume: FieldVolume?
    var surface: FieldSurface
    var states: [ResultsState]
    var flow: Flow?
    /// Mode shapes have no size of their own; only their form counts.
    var isModal = false
    var notes: [String] = []

    // MARK: Loading

    static func load(_ source: ResultsSource, onProgress: ((Double) -> Void)? = nil) throws -> ResultsDataset {
        switch source.kind {
        case .cfd: return try loadCFD(source, onProgress: onProgress)
        case .fem: return try loadFEM(source)
        case .heat: return try loadHeat(source, onProgress: onProgress)
        }
    }

    // MARK: CFD

    private static func loadCFD(_ source: ResultsSource, onProgress: ((Double) -> Void)?) throws -> ResultsDataset {
        guard let bodyURL = OpenFOAMSurfacePreviewPipeline.findPreferredSurfaceVTK(in: source.path) else {
            throw OpenFOAMSurfacePreviewError.noSurfaceVTK
        }
        let body = VTKPolyData.merged([try VTKLegacyPolyDataReader().read(from: bodyURL)]
            + OpenFOAMSurfacePreviewPipeline.rotatingPartSurfaceVTKs(besides: bodyURL).compactMap { try? VTKLegacyPolyDataReader().read(from: $0) })
        let meta = OpenFOAMStreamlinesPipeline.loadCaseMetadata(casePath: source.path)
        let direction = meta.flatMap { CFDFlowDirection(rawValue: $0.flowDirection) } ?? .plusX
        let up = (meta?.upDirection.flatMap(CFDUpDirection.init(rawValue:)) ?? .automatic(for: direction)).resolved(for: direction)
        let flow = Flow(direction: direction, up: up, speed: meta?.inletVelocity ?? 1, density: meta?.fluidDensity ?? 1.225)
        var state = ResultsState(name: L("Flow"))
        let surface = FieldSurface(points: body.points, indices: body.indices)
        if let p = body.pointScalars["p"], p.count == body.points.count { state.surfaceFields = pressureFields(p, flow: flow) }

        var dataset = ResultsDataset(source: source, volume: nil, surface: surface, states: [state], flow: flow)
        guard let volumeURL = OpenFOAMStreamlinesPipeline.findVolumeVTK(in: source.path) else {
            dataset.notes.append(L("The flow volume has not been exported for this case. Only the body can be shown."))
            return dataset
        }
        var scanner = VTKLegacyScanner(data: try Data(contentsOf: volumeURL, options: .mappedIfSafe))
        let document = VTKLegacyDocument.parse(&scanner, keepsCells: true, onProgress: onProgress)
        let volume = try FieldVolume(vtk: document)
        let count = volume.points.count
        func array(_ name: String, _ components: Int) -> [Float]? {
            document.pointArrays.first { $0.name == name && $0.components == components && $0.values.count == count * components }?.values
        }
        let p = array("p", 1)
        if let p { dataset.states[0].volumeFields += pressureFields(p, flow: flow) }
        if let u = array("U", 3) {
            let speed = (0..<count).map { simd_length(SIMD3(u[3 * $0], u[3 * $0 + 1], u[3 * $0 + 2])) }
            dataset.states[0].volumeFields.append(ResultsField(id: "speed", title: L("Velocity |U|"), unit: "m/s", values: speed))
            for (axis, name) in ["Ux", "Uy", "Uz"].enumerated() {
                let values = (0..<count).map { u[3 * $0 + axis] }
                dataset.states[0].volumeFields.append(ResultsField(id: name, title: L("Velocity \(name)"), unit: "m/s", values: values, style: .diverging))
            }
            if let p {
                let values = (0..<count).map { CFDPressureCoefficient.totalPressureCoefficient(kinematicPressure: p[$0], speed: speed[$0], inletVelocity: flow.speed) }
                dataset.states[0].volumeFields.append(ResultsField(id: "cpt", title: L("Total pressure Cp,tot"), unit: "", values: values, range: lossRange(values)))
            }
        }
        for name in ["k", "omega", "epsilon", "nut", "T"] {
            if let values = array(name, 1) { dataset.states[0].volumeFields.append(ResultsField(id: name, title: name, unit: "", values: values)) }
        }
        dataset.volume = volume
        return dataset
    }

    /// OpenFOAM writes p/ρ for incompressible flow.
    private static func pressureFields(_ p: [Float], flow: Flow) -> [ResultsField] {
        let cp = CFDPressureCoefficient.convert(kinematicPressure: p, inletVelocity: flow.speed)
        let half = min(CFDPressureCoefficient.robustDivergingHalfRange(values: cp, percentile: 0.99), 3)
        return [ResultsField(id: "cp", title: L("Pressure Cp"), unit: "", values: cp, style: .diverging, range: -half...half),
                ResultsField(id: "p", title: L("Pressure p"), unit: "Pa", values: p.map { $0 * Float(flow.density) }, style: .diverging)]
    }

    /// Free stream is 1; everything below is lost.
    private static func lossRange(_ values: [Float]) -> ClosedRange<Float> {
        let low = ResultsField.robustRange(values, style: .sequential).lowerBound
        return min(low, 0.5)...max(1.05, min(low, 0.5) + 0.1)
    }

    /// Vorticity and Q from the velocity gradient. Takes a moment on large
    /// meshes, so it is only worked out when asked for.
    mutating func addVortexFields() {
        guard let volume, !states.isEmpty, !states[0].volumeFields.contains(where: { $0.id == "Q" }) else { return }
        let u = ["Ux", "Uy", "Uz"].compactMap { id in states[0].volumeFields.first { $0.id == id }?.values }
        guard u.count == 3 else { return }
        let gradients = u.map { volume.gradient(of: $0) }
        let count = volume.points.count
        var q = [Float](repeating: 0, count: count), w = q
        for i in 0..<count {
            let (a, b, c) = (gradients[0][i], gradients[1][i], gradients[2][i])
            q[i] = -0.5 * (a.x * a.x + b.y * b.y + c.z * c.z) - a.y * b.x - a.z * c.x - b.z * c.y
            w[i] = simd_length(SIMD3(c.y - b.z, a.z - c.x, b.x - a.y))
        }
        states[0].volumeFields += [ResultsField(id: "vorticity", title: L("Vorticity |ω|"), unit: "1/s", values: w),
                                   ResultsField(id: "Q", title: L("Vortices (Q criterion)"), unit: "1/s²", values: q, style: .diverging)]
        addLosses(u, volume: volume)
    }

    /// Where the flow loses total pressure: −ρ·U·∇(p/ρ + ½U²), in watts per
    /// volume. Its integral up to a position is the power lost so far.
    private mutating func addLosses(_ u: [[Float]], volume: FieldVolume) {
        guard let flow, let p = states[0].volumeFields.first(where: { $0.id == "p" })?.values else { return }
        let density = Float(flow.density), count = volume.points.count
        let total = (0..<count).map { i in p[i] + 0.5 * density * (u[0][i] * u[0][i] + u[1][i] * u[1][i] + u[2][i] * u[2][i]) }
        let slopes = volume.weightedGradient(of: total)
        var loss = [Float](repeating: 0, count: count)
        let axis = flow.direction.axis, sign = Float(flow.direction.sign)
        let ends = volume.points.reduce(into: (Float.infinity, -Float.infinity)) { $0 = (min($0.0, sign * $1[axis]), max($0.1, sign * $1[axis])) }
        let bins = 80, step = max(ends.1 - ends.0, 1e-9) / Float(bins)
        var power = [Double](repeating: 0, count: bins)
        for i in 0..<count where slopes[i].w > 0 {
            let rate = -(u[0][i] * slopes[i].x + u[1][i] * slopes[i].y + u[2][i] * slopes[i].z)
            loss[i] = rate / slopes[i].w
            power[min(bins - 1, Int((sign * volume.points[i][axis] - ends.0) / step))] += Double(rate) / 24
        }
        // Cells at the wall lose thousands of times more per volume than the wake.
        // The scale ends where half of the power is lost at lower rates.
        let step2 = max(1, count / 200_000)
        let sample = stride(from: 0, to: count, by: step2).map { (rate: abs(loss[$0]), power: Double(abs(loss[$0]) * slopes[$0].w)) }.sorted { $0.rate < $1.rate }
        let half = sample.reduce(0) { $0 + $1.power } / 2
        var reached = 0.0
        let limit = max(sample.first { reached += $0.power; return reached >= half }?.rate ?? 1, 1e-9)
        states[0].volumeFields.append(ResultsField(id: "loss", title: L("Total pressure loss rate"), unit: "W/m³", values: loss, style: .diverging, range: -limit...limit))
        var sum = 0.0
        lostPower = power.enumerated().map { i, value in
            sum += value
            return SIMD2(Double(sign * (ends.0 + Float(i + 1) * step)) * 1000, sum)
        }
    }

    // MARK: Heat

    /// Fluid and body as one volume, so that a section shows the temperature through both.
    private static func loadHeat(_ source: ResultsSource, onProgress: ((Double) -> Void)?) throws -> ResultsDataset {
        let folder = URL(fileURLWithPath: source.path), casePath = folder.deletingLastPathComponent().path
        guard let result = CFDHeatResult.load(casePath: casePath) else { throw CFDHeatError.unavailable(L("The heat calculation left no readable result.")) }
        func files(_ path: String) -> [URL] {
            ((try? FileManager.default.contentsOfDirectory(at: folder.appendingPathComponent(path), includingPropertiesForKeys: nil)) ?? []).sorted { $0.path < $1.path }
        }
        func patches(_ region: String) -> [URL] {
            files("VTK/\(region)").filter(\.hasDirectoryPath).flatMap { files("VTK/\(region)/\($0.lastPathComponent)") }.filter { $0.pathExtension == "vtk" }
        }
        func body(_ region: String, where isWanted: (String) -> Bool) throws -> [VTKPolyData] {
            try patches(region).filter { isWanted($0.deletingLastPathComponent().lastPathComponent) }.map { try VTKLegacyPolyDataReader().read(from: $0) }
        }
        let inflow = Float(result.fluid.temperatureCelsius)
        // The fluid side of the wall has the finer mesh; dry faces exist in the body only.
        let wet = try body("fluid") { _ in true }
        let dry = try body("solid") { $0 == CFDHeatBody.outsidePatch }
        var points: [SIMD3<Float>] = [], indices: [UInt32] = [], wall: [Float] = [], flux: [Float] = []
        for (parts, sign) in [(wet, Float(1)), (dry, Float(-1))] {
            for part in parts {
                guard let t = part.pointScalars["T"], t.count == part.points.count else { continue }
                indices += part.indices.map { $0 + UInt32(points.count) }
                points += part.points
                wall += t.map { $0 - 273.15 }
                flux += part.pointScalars["wallHeatFlux"].flatMap { $0.count == t.count ? $0.map { $0 * sign } : nil } ?? .init(repeating: 0, count: t.count)
            }
        }
        var corners: [Int32] = [], starts: [Int32] = [0], all: [SIMD3<Float>] = [], values: [Float] = []
        for (k, region) in ["fluid", "solid"].enumerated() {
            guard let url = files("VTK/\(region)").last(where: { $0.pathExtension == "vtk" }) else { continue }
            var scanner = VTKLegacyScanner(data: try Data(contentsOf: url, options: .mappedIfSafe))
            let document = VTKLegacyDocument.parse(&scanner, keepsCells: true) { onProgress?((Double(k) + $0) / 2) }
            let part = try FieldVolume(vtk: document)
            guard let t = document.pointArrays.first(where: { $0.name == "T" && $0.components == 1 })?.values, t.count == part.points.count else { continue }
            corners += part.corners.map { $0 + Int32(all.count) }
            starts += part.starts.dropFirst().map { $0 + starts[starts.count - 1] }
            all += part.points
            values += t.map { $0 - 273.15 }
        }
        let meta = OpenFOAMStreamlinesPipeline.loadCaseMetadata(casePath: casePath)
        let direction = meta.flatMap { CFDFlowDirection(rawValue: $0.flowDirection) } ?? .plusX
        let up = (meta?.upDirection.flatMap(CFDUpDirection.init(rawValue:)) ?? .automatic(for: direction)).resolved(for: direction)
        var state = ResultsState(name: L("Temperature"))
        func temperature(_ values: [Float]) -> ResultsField { ResultsField(id: "T", title: L("Temperature"), unit: "°C", values: values) }
        if !values.isEmpty { state.volumeFields = [temperature(values)] }
        let coefficient = zip(flux, wall).map { abs($1 - inflow) > 0.01 ? $0 / ($1 - inflow) : 0 }
        state.surfaceFields = [temperature(wall),
                               ResultsField(id: "q", title: L("Heat flux from the body"), unit: "W/m²", values: flux),
                               ResultsField(id: "h", title: L("Heat transfer coefficient"), unit: "W/(m²·K)", values: coefficient)]
        return ResultsDataset(source: source, volume: all.isEmpty ? nil : FieldVolume(points: all, corners: corners, starts: starts),
                              surface: FieldSurface(points: points, indices: indices), states: [state],
                              flow: Flow(direction: direction, up: up, speed: result.velocity, density: result.fluid.density))
    }

    // MARK: FEM

    private static func loadFEM(_ source: ResultsSource) throws -> ResultsDataset {
        let folder = URL(fileURLWithPath: source.path)
        let deck = (try? String(contentsOf: folder.appendingPathComponent("\(CalculiXCaseBuilder.jobName).inp"), encoding: .utf8))?.uppercased() ?? ""
        if deck.contains("*BUCKLE") || deck.contains("*FREQUENCY") {
            let modal = deck.contains("*BUCKLE") ? try FEMModalResults.readBuckling(casePath: source.path)
                : try FEMModalResults.read(casePath: source.path, rigidBodyCutoffHz: 0.5)
            return loadModes(modal, source: source)
        }
        let reader = CalculiXResultsReader()
        let cases = try reader.readLoadCases(casePath: source.path)
        guard let first = cases.first?.results else { throw CalculiXResultsReaderError.frdMissing(source.path) }
        let points = first.nodes.map { SIMD3<Float>($0.position) }
        let volume = volume(points: points, elements: first.elements)
        var dataset = ResultsDataset(source: source, volume: volume, surface: FieldSurface(points: [], indices: []), states: [])

        // Voxel results are drawn on the smooth shape of the part, as in the FEM module.
        var body: (surface: FieldSurface, weights: [FEMVoxelSampler.Weights])?
        if let part = try? STLAnalyzer().parseSTL(at: folder.appendingPathComponent(CalculiXCaseBuilder.geometryFileName).path) {
            body = FEMResultDisplay.realSurface(part: part, positions: points, elements: first.elements)
        }
        var used: [Int] = []
        if let body {
            dataset.surface = body.surface
        } else {
            var newIndex: [Int: UInt32] = [:]
            var indices: [UInt32] = []
            for (a, b, c) in first.surfaceTriangles {
                for node in [a, b, c] {
                    if newIndex[node] == nil { newIndex[node] = UInt32(used.count); used.append(node) }
                    indices.append(newIndex[node]!)
                }
            }
            dataset.surface = FieldSurface(points: used.map { points[$0] }, indices: indices)
        }
        func onSurface(_ values: [Float]) -> [Float] {
            guard let body else { return used.map { values[$0] } }
            return body.weights.map { w in (0..<8).reduce(Float(0)) { $0 + w.values[$1] * values[Int(w.nodes[$1])] } }
        }
        func state(_ name: String, _ results: FEMNodalResults) -> ResultsState {
            let shapeSource = results.isEnvelope && results.envelopeShape.count == results.nodes.count ? results.envelopeShape : results.nodes.map(\.displacement)
            let shape = shapeSource.map { SIMD3<Float>($0) }
            var state = ResultsState(name: name, volumeFields: femFields(results), volumeShape: results.isEnvelope && results.envelopeShape.isEmpty ? nil : shape)
            state.surfaceFields = state.volumeFields.map { field in
                var f = field
                f.values = onSurface(field.values)
                return f
            }
            if state.volumeShape != nil {
                let axes = (0..<3).map { axis in onSurface(shape.map { $0[axis] }) }
                state.surfaceShape = axes[0].indices.map { SIMD3(axes[0][$0], axes[1][$0], axes[2][$0]) }
            }
            return state
        }
        if cases.count > 1 { dataset.states.append(state(L("Worst value of all load cases"), .envelope(cases.map(\.results)))) }
        dataset.states += cases.map { state($0.name.isEmpty ? L("Load case") : $0.name, $0.results) }
        if first.isDisplacementPathological { dataset.notes.append(L("The displacements are not plausible. The part may not be held firmly.")) }
        return dataset
    }

    /// Elements with their corner nodes; mid-side nodes do not change the picture.
    static func volume(points: [SIMD3<Float>], elements: [[Int32]]) -> FieldVolume? {
        var corners: [Int32] = [], starts: [Int32] = [0]
        for element in elements {
            switch element.count {
            case 4, 10: corners += element.prefix(4)
            case 6, 15: corners += element.prefix(6)
            case 8, 20: corners += element.prefix(8)
            default: continue
            }
            starts.append(Int32(corners.count))
        }
        return starts.count > 1 ? FieldVolume(points: points, corners: corners, starts: starts) : nil
    }

    private static func femFields(_ results: FEMNodalResults) -> [ResultsField] {
        let u = results.nodes.map { SIMD3<Float>($0.displacement) * 1000 }
        var fields: [ResultsField] = []
        if results.maxVonMises != nil {
            fields.append(ResultsField(id: "vonMises", title: L("von Mises"), unit: "MPa", values: results.nodes.map { Float(($0.vonMises ?? 0) / 1e6) }))
        }
        fields.append(ResultsField(id: "u", title: L("Displacement |u|"), unit: "mm", values: u.map(simd_length)))
        // An envelope mixes load cases, so its directions belong to no state.
        guard !results.isEnvelope else { return fields }
        for (axis, name) in ["ux", "uy", "uz"].enumerated() {
            fields.append(ResultsField(id: name, title: L("Displacement \(name)"), unit: "mm", values: u.map { $0[axis] }, style: .diverging))
        }
        if results.nodes.first?.stress != nil {
            let s = results.nodes.map { $0.stress ?? FEMStress() }
            let principal = s.map(\.principalFast)
            fields.append(ResultsField(id: "s1", title: L("Largest principal stress σ₁"), unit: "MPa", values: principal.map { Float($0.x / 1e6) }, style: .diverging))
            fields.append(ResultsField(id: "s3", title: L("Smallest principal stress σ₃"), unit: "MPa", values: principal.map { Float($0.z / 1e6) }, style: .diverging))
            let parts: [(String, String, KeyPath<FEMStress, Double>)] = [("sxx", "σxx", \.xx), ("syy", "σyy", \.yy), ("szz", "σzz", \.zz),
                                                                        ("sxy", "τxy", \.xy), ("syz", "τyz", \.yz), ("szx", "τzx", \.zx)]
            for (id, symbol, path) in parts {
                fields.append(ResultsField(id: id, title: L("Stress \(symbol)"), unit: "MPa", values: s.map { Float($0[keyPath: path] / 1e6) }, style: .diverging))
            }
        }
        return fields
    }

    private static func loadModes(_ modal: FEMModalResults, source: ResultsSource) -> ResultsDataset {
        let points = modal.positions.map { SIMD3<Float>($0) }
        let indices = modal.surfaceTriangles.flatMap { [UInt32($0.0), UInt32($0.1), UInt32($0.2)] }
        let states = modal.modes.map { mode -> ResultsState in
            let largest = mode.shape.map(simd_length).max() ?? 0
            let shape = mode.shape.map { SIMD3<Float>(largest > 0 ? $0 / largest : $0) }
            let name = modal.isBuckling ? String(format: L("Buckling shape %d · load factor %.3g"), mode.number, mode.frequencyHz)
                : String(format: L("Mode %d · %.4g Hz"), mode.number, mode.frequencyHz)
            return ResultsState(name: name, surfaceFields: [ResultsField(id: "shape", title: L("Relative motion"), unit: "", values: shape.map(simd_length), range: 0...1)],
                                surfaceShape: shape)
        }
        return ResultsDataset(source: source, volume: nil, surface: FieldSurface(points: points, indices: indices), states: states, isModal: true)
    }
}

extension FEMStress {
    /// Principal stresses in closed form, largest first; fast enough for every node.
    var principalFast: SIMD3<Double> {
        let mean = trace / 3
        let a = xx - mean, b = yy - mean, c = zz - mean
        let j2 = (a * a + b * b + c * c) / 2 + xy * xy + yz * yz + zx * zx
        guard j2 > 0 else { return SIMD3(repeating: mean) }
        let j3 = a * (b * c - yz * yz) - xy * (xy * c - yz * zx) + zx * (xy * yz - b * zx)
        let angle = acos(max(-1, min(1, 1.5 * 3.0.squareRoot() * j3 / (j2 * j2.squareRoot())))) / 3
        let radius = 2 * (j2 / 3).squareRoot()
        return SIMD3(mean + radius * cos(angle), mean + radius * cos(angle - 2 * .pi / 3), mean + radius * cos(angle + 2 * .pi / 3))
    }
}

/// Values at any point of a surface: the nearest triangle around the nearest corner.
struct FieldSurfaceSampler: Sendable {
    private let surface: FieldSurface
    private let low: SIMD3<Float>
    private let cell: Float
    private let dims: SIMD3<Int>
    private let first: [Int32]
    private let members: [Int32]
    private let triangleFirst: [Int32]
    private let triangles: [Int32]

    struct Location: Sendable {
        var corners: SIMD3<Int32>
        var weights: SIMD3<Float>
        var distance: Float
        func value(_ field: [Float]) -> Float {
            field[Int(corners.x)] * weights.x + field[Int(corners.y)] * weights.y + field[Int(corners.z)] * weights.z
        }
    }

    init?(_ surface: FieldSurface) {
        guard !surface.points.isEmpty, surface.indices.count >= 3 else { return nil }
        self.surface = surface
        let (low, high) = surface.bounds
        self.low = low
        let size = high - low
        let count = surface.points.count
        let cell = max(size.max() / max(1, min(160, Float(count).squareRoot() / 2)), 1e-9)
        self.cell = cell
        let dims = SIMD3(Int(size.x / cell) + 1, Int(size.y / cell) + 1, Int(size.z / cell) + 1)
        self.dims = dims
        let boxes = surface.points.map { p -> Int in
            let c = SIMD3<Int>((p - low) / cell)
            return min(c.x, dims.x - 1) + dims.x * (min(c.y, dims.y - 1) + dims.y * min(c.z, dims.z - 1))
        }
        (first, members) = Self.sorted(boxes, into: dims.x * dims.y * dims.z)
        let corners = surface.indices.map { Int($0) }
        let sorted = Self.sorted(corners, into: count)
        triangleFirst = sorted.0
        triangles = sorted.1.map { $0 / 3 }
    }

    private static func sorted(_ keys: [Int], into count: Int) -> ([Int32], [Int32]) {
        var first = [Int32](repeating: 0, count: count + 1)
        for key in keys { first[key + 1] += 1 }
        for i in 1..<first.count { first[i] += first[i - 1] }
        var next = first, members = [Int32](repeating: 0, count: keys.count)
        for (i, key) in keys.enumerated() { members[Int(next[key])] = Int32(i); next[key] += 1 }
        return (first, members)
    }

    func locate(_ p: SIMD3<Float>, within reach: Float) -> Location? {
        guard let corner = nearestCorner(p, within: reach) else { return nil }
        var best: Location?
        for t in triangles[Int(triangleFirst[corner])..<Int(triangleFirst[corner + 1])] {
            let i = SIMD3(Int32(surface.indices[3 * Int(t)]), Int32(surface.indices[3 * Int(t) + 1]), Int32(surface.indices[3 * Int(t) + 2]))
            let (weights, distance) = Self.closest(p, surface.points[Int(i.x)], surface.points[Int(i.y)], surface.points[Int(i.z)])
            if distance < best?.distance ?? .infinity { best = Location(corners: i, weights: weights, distance: distance) }
        }
        return best.flatMap { $0.distance <= reach ? $0 : nil }
    }

    private func nearestCorner(_ p: SIMD3<Float>, within reach: Float) -> Int? {
        let c = ((p - low) / cell).rounded(.down)
        guard c.x.isFinite, c.y.isFinite, c.z.isFinite, abs(c).max() < 1e6 else { return nil }
        let home = SIMD3<Int>(c)
        var best = Float.infinity, found: Int?
        // A corner can be a full triangle further away than the face itself.
        let rings = Int(reach / cell) + 4
        for ring in 0...rings {
            if found != nil, Float(ring - 1) * cell > best { break }
            for z in stride(from: max(0, home.z - ring), through: min(dims.z - 1, home.z + ring), by: 1) {
                for y in stride(from: max(0, home.y - ring), through: min(dims.y - 1, home.y + ring), by: 1) {
                    let onShell = abs(z - home.z) == ring || abs(y - home.y) == ring
                    for x in stride(from: home.x - ring, through: home.x + ring, by: onShell || ring == 0 ? 1 : 2 * ring) where x >= 0 && x < dims.x {
                        let box = x + dims.x * (y + dims.y * z)
                        for m in members[Int(first[box])..<Int(first[box + 1])] {
                            let d = simd_distance(surface.points[Int(m)], p)
                            if d < best { best = d; found = Int(m) }
                        }
                    }
                }
            }
        }
        return found
    }

    /// Closest point of a triangle as weights of its corners.
    static func closest(_ p: SIMD3<Float>, _ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>) -> (SIMD3<Float>, Float) {
        let ab = b - a, ac = c - a, ap = p - a
        let d1 = simd_dot(ab, ap), d2 = simd_dot(ac, ap)
        func result(_ w: SIMD3<Float>) -> (SIMD3<Float>, Float) { (w, simd_distance(p, a * w.x + b * w.y + c * w.z)) }
        if d1 <= 0, d2 <= 0 { return result(SIMD3(1, 0, 0)) }
        let bp = p - b, d3 = simd_dot(ab, bp), d4 = simd_dot(ac, bp)
        if d3 >= 0, d4 <= d3 { return result(SIMD3(0, 1, 0)) }
        let vc = d1 * d4 - d3 * d2
        if vc <= 0, d1 >= 0, d3 <= 0 { let v = d1 / (d1 - d3); return result(SIMD3(1 - v, v, 0)) }
        let cp = p - c, d5 = simd_dot(ab, cp), d6 = simd_dot(ac, cp)
        if d6 >= 0, d5 <= d6 { return result(SIMD3(0, 0, 1)) }
        let vb = d5 * d2 - d1 * d6
        if vb <= 0, d2 >= 0, d6 <= 0 { let w = d2 / (d2 - d6); return result(SIMD3(1 - w, 0, w)) }
        let va = d3 * d6 - d5 * d4
        if va <= 0, d4 - d3 >= 0, d5 - d6 >= 0 { let w = (d4 - d3) / ((d4 - d3) + (d5 - d6)); return result(SIMD3(0, 1 - w, w)) }
        let sum = va + vb + vc
        guard sum > 0 else { return result(SIMD3(1, 0, 0)) }
        return result(SIMD3(va / sum, vb / sum, vc / sum))
    }
}
