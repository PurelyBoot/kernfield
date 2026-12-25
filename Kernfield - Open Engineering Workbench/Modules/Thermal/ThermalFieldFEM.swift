//
//  ThermalFieldFEM.swift
//  Kernfield - Open Engineering Workbench
//
//  Heat conduction on the FEM voxel mesh, solved by CalculiX: steady and
//  transient *HEAT TRANSFER (DC3D8) with fixed temperatures, heat flux,
//  convection (*FILM) and a volumetric source, optionally coupled to the
//  displacements for thermal stress (C3D8, *COUPLED TEMPERATURE-DISPLACEMENT).
//

import Foundation
import simd

struct ThermalFieldSettings: Codable, Equatable, Sendable {
    var materialID: UUID?
    var elementSizeMillimetres = 2.0
    /// Start temperature of a transient run and stress-free reference [°C].
    var initialTemperatureCelsius = 20.0
    /// Volumetric heat source q̇ [W/m³] in the whole part.
    var volumetricHeatWattsPerCubicMetre = 0.0
    /// Transient: number of stored temperature fields.
    var outputFrames = 20
    /// Couple the displacements and report thermal stress (needs a clamped surface).
    var computeThermalStress = false

    init() {}

    enum CodingKeys: String, CodingKey {
        case materialID, elementSizeMillimetres, initialTemperatureCelsius, volumetricHeatWattsPerCubicMetre, outputFrames, computeThermalStress
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        materialID = try c.decodeIfPresent(UUID.self, forKey: .materialID)
        elementSizeMillimetres = try c.decodeIfPresent(Double.self, forKey: .elementSizeMillimetres) ?? 2
        initialTemperatureCelsius = try c.decodeIfPresent(Double.self, forKey: .initialTemperatureCelsius) ?? 20
        volumetricHeatWattsPerCubicMetre = try c.decodeIfPresent(Double.self, forKey: .volumetricHeatWattsPerCubicMetre) ?? 0
        outputFrames = try c.decodeIfPresent(Int.self, forKey: .outputFrames) ?? 20
        computeThermalStress = try c.decodeIfPresent(Bool.self, forKey: .computeThermalStress) ?? false
    }
}

enum ThermalFieldError: LocalizedError {
    case notFieldMode
    case missingProperty(String, String)
    case noThermalCondition
    case noTemperatureReference
    case noClamp
    case unmatched(String)
    case invalidTime
    case noTemperatures

    var errorDescription: String? {
        switch self {
        case .notFieldMode: return L("Select a 3D field mode to run CalculiX heat transfer.")
        case .missingProperty(let material, let property):
            return L("\(material) has no \(property). Enter it in Materials or pick another material.")
        case .noThermalCondition: return L("Add at least one surface condition or a volumetric heat source.")
        case .noTemperatureReference:
            return L("A steady temperature field needs a fixed temperature or convection somewhere; otherwise the temperature is not determined.")
        case .noClamp: return L("Thermal stress needs at least one clamped surface.")
        case .unmatched(let name): return L("Surface “\(name)” matched no mesh faces — remesh or pick again.")
        case .invalidTime: return L("The transient run needs a positive duration and a time step no longer than the duration.")
        case .noTemperatures: return L("job.frd contains no temperature field (NDTEMP).")
        }
    }
}

/// Exterior element faces of a hex mesh with CalculiX face labels.
struct ThermalExteriorFace: Sendable {
    var element: Int
    /// CalculiX face number 1…6 of C3D8 / DC3D8.
    var face: Int
    var nodes: [Int]
    var area: Double
}

enum ThermalFieldDeck {
    /// C3D8 face numbering (CalculiX manual, 8-node brick), zero-based corners.
    static let hexFaces: [[Int]] = [[0, 1, 2, 3], [4, 7, 6, 5], [0, 4, 5, 1], [1, 5, 6, 2], [2, 6, 7, 3], [3, 7, 4, 0]]

    static func exteriorFaces(_ mesh: CalculiXMeshData) -> [ThermalExteriorFace] {
        let positions = Dictionary(uniqueKeysWithValues: mesh.nodes.map { ($0.id, SIMD3($0.x, $0.y, $0.z)) })
        var faces: [[Int]: (count: Int, face: ThermalExteriorFace)] = [:]
        for element in mesh.elements where element.nodeIDs.count == 8 {
            for (number, local) in hexFaces.enumerated() {
                let nodes = local.map { element.nodeIDs[$0] }
                let key = nodes.sorted()
                if let existing = faces[key] { faces[key] = (existing.count + 1, existing.face); continue }
                let p = nodes.compactMap { positions[$0] }
                let area = p.count == 4 ? simd_length(simd_cross(p[2] - p[0], p[3] - p[1])) / 2 : 0
                faces[key] = (1, ThermalExteriorFace(element: element.id, face: number + 1, nodes: nodes, area: area))
            }
        }
        return faces.values.filter { $0.count == 1 }.map(\.face).sorted { ($0.element, $0.face) < ($1.element, $1.face) }
    }

    struct Material: Sendable {
        var name: String
        var conductivity: Double
        var specificHeat: Double
        var density: Double
        var youngsModulus: Double
        var poissonsRatio: Double
        var expansion: Double
        /// Cards with one line per temperature; empty for constant values.
        var conductivityTable: [(celsius: Double, value: Double)] = []
        var specificHeatTable: [(celsius: Double, value: Double)] = []
    }

    private static func rows(_ table: [(celsius: Double, value: Double)], else constant: Double) -> [String] {
        table.isEmpty ? [String(format: "%.8g", constant)] : table.map { String(format: "%.8g, %.6g", $0.value, $0.celsius) }
    }

    static func material(_ material: EngineeringMaterial, transient: Bool, stress: Bool) throws -> Material {
        guard let k = material.thermalConductivityWPerMK, k > 0 else {
            throw ThermalFieldError.missingProperty(material.name, L("thermal conductivity k"))
        }
        let c = material.specificHeatJPerKgK ?? 0
        if transient, c <= 0 { throw ThermalFieldError.missingProperty(material.name, L("specific heat c")) }
        let alpha = material.thermalExpansionPerK ?? 0
        if stress, alpha <= 0 { throw ThermalFieldError.missingProperty(material.name, L("thermal expansion α")) }
        var out = Material(name: material.name, conductivity: k, specificHeat: c, density: material.densityKgM3,
                           youngsModulus: material.youngsModulusPa, poissonsRatio: material.poissonsRatio, expansion: alpha)
        let rows = (material.temperatureTable ?? []).sorted { $0.celsius < $1.celsius }
        out.conductivityTable = rows.compactMap { row in row.conductivityWPerMK.map { (row.celsius, $0) } }
        out.specificHeatTable = rows.compactMap { row in row.specificHeatJPerKgK.map { (row.celsius, $0) } }
        return out
    }

    /// Writes job.inp for the thermal field into the case folder (mesh.msh from the voxel case).
    @discardableResult
    static func write(casePath: String, settings: ThermalAnalysisSettings, material: EngineeringMaterial, stlMesh: STLMesh) throws -> URL {
        let caseURL = URL(fileURLWithPath: casePath)
        let mesh = try CalculiXInpWriter.parseMSH2(at: caseURL.appendingPathComponent(CalculiXVoxelMesher.meshFileName))
        let text = try inp(mesh: mesh, settings: settings, material: material, stlMesh: stlMesh)
        let url = caseURL.appendingPathComponent("\(CalculiXCaseBuilder.jobName).inp")
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    static func inp(mesh: CalculiXMeshData, settings: ThermalAnalysisSettings, material source: EngineeringMaterial, stlMesh: STLMesh) throws -> String {
        guard settings.mode.isField else { throw ThermalFieldError.notFieldMode }
        guard !mesh.nodes.isEmpty, !mesh.elements.isEmpty else { throw CalculiXInpWriterError.emptyMesh }
        let field = settings.field
        let transient = settings.mode == .transientField
        let stress = field.computeThermalStress
        let material = try material(source, transient: transient, stress: stress)
        let conditions = settings.surfaceConditions
        let thermal = conditions.filter { $0.kind != .clamped }
        guard !thermal.isEmpty || field.volumetricHeatWattsPerCubicMetre != 0 else { throw ThermalFieldError.noThermalCondition }
        if !transient, !thermal.contains(where: { $0.kind == .fixedTemperature || $0.kind == .convection }) {
            throw ThermalFieldError.noTemperatureReference
        }
        if stress, !conditions.contains(where: { $0.kind == .clamped }) { throw ThermalFieldError.noClamp }
        if transient {
            guard settings.durationSeconds > 0, settings.timeStepSeconds > 0,
                  settings.timeStepSeconds <= settings.durationSeconds else { throw ThermalFieldError.invalidTime }
        }

        let tolerances = CalculiXInpWriter.regionTolerances(mesh: mesh, elementSizeMillimetres: field.elementSizeMillimetres)
        let exterior = FEMRegionNodeMapper.exteriorNodeIDs(in: mesh)
        let faces = exteriorFaces(mesh)

        var lines = ["** Kernfield CalculiX heat transfer (generated)", "** Units: m, W, °C, kg, s", "*HEADING",
                     "Kernfield thermal field — \(material.name)", "*NODE"]
        for node in mesh.nodes.sorted(by: { $0.id < $1.id }) {
            lines.append(String(format: "%d, %.8g, %.8g, %.8g", node.id, node.x, node.y, node.z))
        }
        lines.append("*ELEMENT, TYPE=\(stress ? "C3D8" : "DC3D8"), ELSET=Eall")
        for element in mesh.elements.sorted(by: { $0.id < $1.id }) {
            lines.append("\(element.id), " + element.nodeIDs.map(String.init).joined(separator: ", "))
        }
        lines.append("*NSET, NSET=Nall")
        lines.append(contentsOf: chunked(mesh.nodes.map(\.id).sorted()))

        var boundary: [String] = []
        var fluxes: [Int: Double] = [:]
        var films: [String] = []
        for (index, condition) in conditions.enumerated() {
            if condition.kind == .clamped && !stress { continue }
            let nodes = CalculiXInpWriter.regionNodeIDs(mesh: mesh, region: condition.region, stlMesh: stlMesh,
                                                        exteriorNodes: exterior, tolerances: tolerances)
            let nodeSet = Set(nodes)
            let picked = faces.filter { $0.nodes.allSatisfy(nodeSet.contains) }
            switch condition.kind {
            case .fixedTemperature, .clamped:
                guard !nodes.isEmpty else { throw ThermalFieldError.unmatched(condition.name) }
                let name = "Nsurf\(index + 1)"
                lines.append("*NSET, NSET=\(name)")
                lines.append(contentsOf: chunked(nodes))
                boundary.append(condition.kind == .clamped ? "\(name), 1, 3"
                                : String(format: "%@, 11, 11, %.8g", name, condition.fixedTemperatureCelsius))
            case .heatFlux:
                guard !picked.isEmpty else { throw ThermalFieldError.unmatched(condition.name) }
                // Uniform flux on a bilinear face: a quarter of q·A on each corner.
                for face in picked {
                    for node in face.nodes { fluxes[node, default: 0] += condition.heatFluxWattsPerSquareMetre * face.area / 4 }
                }
            case .convection:
                guard !picked.isEmpty else { throw ThermalFieldError.unmatched(condition.name) }
                for face in picked {
                    films.append(String(format: "%d, F%d, %.8g, %.8g", face.element, face.face,
                                        condition.ambientTemperatureCelsius, condition.filmCoefficientWattsPerSquareMetreKelvin))
                }
            }
        }

        lines += ["*MATERIAL, NAME=Mat1", "*CONDUCTIVITY"] + rows(material.conductivityTable, else: material.conductivity)
        if material.specificHeat > 0 { lines += ["*SPECIFIC HEAT"] + rows(material.specificHeatTable, else: material.specificHeat) }
        lines += ["*DENSITY", String(format: "%.8g", material.density)]
        if stress {
            lines += ["*ELASTIC", String(format: "%.8g, %.8g", material.youngsModulus, material.poissonsRatio),
                      String(format: "*EXPANSION, ZERO=%.8g", field.initialTemperatureCelsius),
                      String(format: "%.8g", material.expansion)]
        }
        lines.append("*SOLID SECTION, ELSET=Eall, MATERIAL=Mat1")
        lines += ["*INITIAL CONDITIONS, TYPE=TEMPERATURE", String(format: "Nall, %.8g", field.initialTemperatureCelsius)]
        if !boundary.isEmpty { lines.append("*BOUNDARY"); lines += boundary }

        let keyword = stress ? "*COUPLED TEMPERATURE-DISPLACEMENT" : "*HEAT TRANSFER"
        var frequency = 1
        if transient {
            let increments = Int((settings.durationSeconds / settings.timeStepSeconds).rounded(.up))
            frequency = max(1, increments / max(1, field.outputFrames))
            lines += ["*STEP, INC=\(max(100, increments + 10))", "\(keyword), DIRECT",
                      String(format: "%.8g, %.8g", settings.timeStepSeconds, settings.durationSeconds)]
        } else {
            lines += ["*STEP", "\(keyword), STEADY STATE", "1., 1."]
        }
        if field.volumetricHeatWattsPerCubicMetre != 0 {
            lines += ["*DFLUX", String(format: "Eall, BF, %.8g", field.volumetricHeatWattsPerCubicMetre)]
        }
        if !fluxes.isEmpty {
            lines.append("*CFLUX")
            for (node, value) in fluxes.sorted(by: { $0.key < $1.key }) { lines.append(String(format: "%d, 11, %.8g", node, value)) }
        }
        if !films.isEmpty { lines.append("*FILM"); lines += films }
        lines.append(transient ? "*NODE FILE, FREQUENCY=\(frequency)" : "*NODE FILE")
        lines.append(stress ? "NT, U" : "NT")
        if stress {
            lines.append(transient ? "*EL FILE, FREQUENCY=\(frequency)" : "*EL FILE")
            lines.append("S")
        }
        lines += ["*END STEP", ""]
        return lines.joined(separator: "\n")
    }

    private static func chunked(_ ids: [Int]) -> [String] {
        stride(from: 0, to: ids.count, by: 16).map { ids[$0..<min($0 + 16, ids.count)].map(String.init).joined(separator: ", ") }
    }
}

/// Temperature field (and optional thermal stress) read from job.frd.
struct ThermalFieldResult: Sendable {
    struct Frame: Sendable, Equatable {
        var timeSeconds: Double
        var temperatures: [Double]
    }

    var nodeIDs: [Int]
    var positions: [SIMD3<Double>]
    var surfaceTriangles: [(Int, Int, Int)]
    var frames: [Frame]
    /// Thermal-stress run: displacement and von Mises of the last frame.
    var stress: FEMNodalResults?
    var notes: String

    var final: Frame { frames[frames.count - 1] }
    var minimumCelsius: Double { final.temperatures.min() ?? 0 }
    var maximumCelsius: Double { final.temperatures.max() ?? 0 }

    init(nodeIDs: [Int], positions: [SIMD3<Double>], surfaceTriangles: [(Int, Int, Int)], frames: [Frame],
         stress: FEMNodalResults?, notes: String) {
        self.nodeIDs = nodeIDs
        self.positions = positions
        self.surfaceTriangles = surfaceTriangles
        self.frames = frames
        self.stress = stress
        self.notes = notes
    }

    init(frd: CalculiXFRDBlocks, stress: FEMNodalResults?, notes: String) throws {
        let surface = frd.surface()
        nodeIDs = surface.ids
        positions = surface.positions
        surfaceTriangles = surface.triangles
        frames = frd.blocks(named: "NDTEMP").map { block in
            Frame(timeSeconds: block.value, temperatures: surface.ids.map { block.values[$0]?.first ?? .nan })
        }
        guard !frames.isEmpty, !nodeIDs.isEmpty else { throw ThermalFieldError.noTemperatures }
        self.stress = stress
        self.notes = notes
    }

    static func read(casePath: String, withStress: Bool, notes: String) throws -> ThermalFieldResult {
        let frdURL = URL(fileURLWithPath: casePath).appendingPathComponent("\(CalculiXCaseBuilder.jobName).frd")
        guard FileManager.default.fileExists(atPath: frdURL.path) else { throw CalculiXResultsReaderError.frdMissing(frdURL.path) }
        let text = try String(contentsOf: frdURL, encoding: .utf8)
        let stress = withStress ? try? CalculiXResultsReader().parseFRD(text) : nil
        return try ThermalFieldResult(frd: CalculiXFRDBlocks(text: text), stress: stress, notes: notes)
    }

    /// Mean temperature of the nodes that satisfy `where` in the given frame.
    func meanTemperature(frame: Int? = nil, where include: (SIMD3<Double>) -> Bool) -> Double? {
        let values = frames[frame ?? frames.count - 1].temperatures
        let picked = positions.indices.filter { include(positions[$0]) }.map { values[$0] }.filter(\.isFinite)
        return picked.isEmpty ? nil : picked.reduce(0, +) / Double(picked.count)
    }

    func meshData(frame: Int? = nil) -> ResultsMeshData {
        let values = frames[frame ?? frames.count - 1].temperatures
        let finite = values.filter(\.isFinite)
        return ResultsMeshData(
            vertices: positions.map { SIMD3<Float>(Float($0.x), Float($0.y), Float($0.z)) },
            displacements: nil,
            scalars: values.map { Float($0.isFinite ? $0 : 0) },
            indices: surfaceTriangles.flatMap { [UInt32($0.0), UInt32($0.1), UInt32($0.2)] },
            scalarLabel: L("Temperature"), scalarUnit: "°C",
            minScalar: Float(finite.min() ?? 0), maxScalar: Float(finite.max() ?? 0)
        )
    }

    /// Node table: position in mm, temperature per stored time (and von Mises of the last).
    func csv() -> String {
        let times = frames.map { String(format: "T_%gs [°C]", $0.timeSeconds) }
        var header = ["node", "x [mm]", "y [mm]", "z [mm]"] + times
        if stress != nil { header.append("von Mises [MPa]") }
        let mises = stress.map { Dictionary(uniqueKeysWithValues: $0.nodes.map { ($0.id, $0.vonMises ?? 0) }) }
        var rows = [header.joined(separator: ",")]
        for i in nodeIDs.indices {
            var row = [String(nodeIDs[i])] + [positions[i].x, positions[i].y, positions[i].z].map { String(format: "%.4f", $0 * 1000) }
            row += frames.map { String(format: "%.6g", $0.temperatures[i]) }
            if let mises { row.append(String(format: "%.6g", (mises[nodeIDs[i]] ?? 0) / 1e6)) }
            rows.append(row.joined(separator: ","))
        }
        return rows.joined(separator: "\n") + "\n"
    }
}

/// Builds the voxel case, writes the heat-transfer deck, runs ccx and reads the field.
enum ThermalFieldRunner {
    /// Case folder with mesh and job.inp; nothing is solved yet.
    static func prepare(caseName: String, macRoot: String, stlPath: String, settings: ThermalAnalysisSettings,
                        material: EngineeringMaterial) throws -> URL {
        var femSettings = FEMAnalysisSettings.standard
        femSettings.elementSizeMillimetres = settings.field.elementSizeMillimetres
        femSettings.gravityMagnitude = 0
        femSettings.autoFixMinZ = false
        let caseURL = try CalculiXCaseBuilder().createCase(
            caseName: caseName, macRoot: macRoot, stlPath: stlPath, settings: femSettings,
            material: material, boundingBox: try STLAnalyzer().analyzeSTL(at: stlPath)
        )
        try ThermalFieldDeck.write(casePath: caseURL.path, settings: settings, material: material,
                                   stlMesh: try STLAnalyzer().parseSTL(at: stlPath))
        return caseURL
    }

    static func notes(_ settings: ThermalAnalysisSettings) -> String {
        var parts = [settings.mode == .transientField
                     ? String(format: L("Transient heat conduction, CalculiX DC3D8 voxel mesh, Δt = %.3g s, %.3g s."), settings.timeStepSeconds, settings.durationSeconds)
                     : L("Steady heat conduction, CalculiX DC3D8 voxel mesh.")]
        if settings.field.computeThermalStress { parts.append(L("Coupled thermal stress (C3D8).")) }
        parts.append(L("Curved faces are stair-stepped on the voxel mesh."))
        return parts.joined(separator: " ")
    }

    @MainActor
    static func run(model: WorkbenchModel, caseName: String, stlPath: String, settings: ThermalAnalysisSettings,
                    material: EngineeringMaterial, keepCase: Bool,
                    onCase: @MainActor (String) throws -> Void = { _ in },
                    onProgress: @escaping @MainActor (String, Double) -> Void = { _, _ in }) async throws -> (ThermalFieldResult, URL) {
        onProgress(L("Building voxel mesh and heat-transfer deck…"), 0.1)
        let caseURL = try prepare(caseName: caseName, macRoot: model.computeSettings.macPath, stlPath: stlPath,
                                  settings: settings, material: material)
        do {
            if !model.computeBackend.status.isReady { try await model.computeBackend.start() }
            try onCase(caseURL.path)
            let adapter = CalculiXSolverAdapter(compute: model.computeBackend, computeSettings: model.computeSettings)
            try await adapter.runSolver(casePath: caseURL.path) { message, progress in onProgress(message, 0.2 + progress * 0.7) }
            onProgress(L("Reading temperature field…"), 0.95)
            let path = caseURL.path
            let withStress = settings.field.computeThermalStress
            let note = notes(settings)
            let result = try await Task.detached(priority: .userInitiated) {
                try ThermalFieldResult.read(casePath: path, withStress: withStress, notes: note)
            }.value
            if !keepCase { try? FileManager.default.removeItem(at: caseURL) }
            return (result, caseURL)
        } catch {
            if !keepCase { try? FileManager.default.removeItem(at: caseURL) }
            throw error
        }
    }
}
