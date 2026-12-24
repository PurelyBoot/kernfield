//
//  MultipleLoadCaseTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//
//  Several load cases in the FEM setup, the CalculiX deck, the results and
//  the topology optimiser.
//

import simd
import XCTest
@testable import Kernfield___Open_Engineering_Workbench

final class MultipleLoadCaseTests: XCTestCase {
    private let size = SIMD3<Double>(40, 40, 60)

    private func load(_ direction: FEMLoadDirection, _ newtons: Double) -> FEMSurfaceLoad {
        FEMSurfaceLoad(name: "Load", region: GenerativeTestBox.region(.maxZ, size: size), direction: direction, magnitude: newtons)
    }

    /// Fixed at the bottom, pushed sideways at the top in +X, −X and down.
    private func settings() -> FEMAnalysisSettings {
        var s = FEMAnalysisSettings.standard
        s.gravityMagnitude = 0
        s.autoFixMinZ = false
        s.surfaceSupports = [FEMSurfaceSupport(region: GenerativeTestBox.region(.minZ, size: size))]
        for (name, direction) in [("Right", FEMLoadDirection.plusX), ("Left", .minusX), ("Down", .minusZ)] {
            s.surfaceLoads = [load(direction, 100)]
            let item = s.currentLoadCase(named: name)
            s.loadCases.append(item)
            s.activeLoadCaseID = item.id
        }
        s.apply(s.loadCases[0])
        return s
    }

    // MARK: Selection

    func testAnEditIsSavedInTheShownCaseOnly() {
        let old = settings()
        var new = old
        new.surfaceLoads[0].magnitude = 777
        new.saveEdit(after: old)
        XCTAssertEqual(new.loadCases[0].surfaceLoads[0].magnitude, 777)
        XCTAssertEqual(new.loadCases[1], old.loadCases[1])
        XCTAssertEqual(new.loadCases[0].name, "Right")

        // Switching to another case must not write its loads into the first one.
        var switched = old
        switched.apply(old.loadCases[1])
        switched.saveEdit(after: old)
        XCTAssertEqual(switched.loadCases, old.loadCases)
    }

    @MainActor
    func testTheModelSavesEditsAtOnceAndDeletesCleanly() {
        let model = WorkbenchModel()
        model.femSettings = settings()
        model.femSettings.surfaceLoads[0].magnitude = 55
        XCTAssertEqual(model.femSettings.loadCases[0].surfaceLoads[0].magnitude, 55)
        let first = model.femSettings.loadCases[0].id
        model.deleteFEMLoadCase(first)
        XCTAssertEqual(model.femSettings.loadCases.map(\.name), ["Left", "Down"])
        XCTAssertEqual(model.femSettings.activeLoadCaseID, model.femSettings.loadCases[0].id)
        XCTAssertEqual(model.femSettings.surfaceLoads, model.femSettings.loadCases[0].surfaceLoads)
    }

    func testWhichCasesARunUses() {
        var s = settings()
        XCTAssertEqual(s.solvedLoadCases.map(\.name), ["Right", "Left", "Down"])
        s.loadCases[1].isIncluded = false
        XCTAssertEqual(s.solvedLoadCases.map(\.name), ["Right", "Down"])
        // Only the third is ticked while the first is on screen.
        s.loadCases[0].isIncluded = false
        XCTAssertEqual(s.solvedLoadCases.map(\.name), ["Down"])
        XCTAssertEqual(s.settingsOfSingleCase.surfaceLoads, s.loadCases[2].surfaceLoads)

        // An applied combination stands for itself.
        var combined = settings()
        combined.loadCombinations = [FEMLoadCombination(name: "Sum", terms: combined.loadCases.prefix(2).map { .init(loadCaseID: $0.id, factor: 1) })]
        combined.apply(combined.resolvedCombination(combined.loadCombinations[0])!)
        XCTAssertEqual(combined.includedLoadCases.count, 1)
        XCTAssertEqual(combined.includedLoadCases[0].surfaceLoads.count, 2)

        var modal = settings()
        modal.analysisKind = .modal
        XCTAssertNotNil(modal.severalLoadCasesProblem)
        XCTAssertEqual(modal.solvedLoadCases.count, 1)
        XCTAssertEqual(modal.includedLoadCases.count, 3, "the optimiser is not limited by the FEM analysis type")
    }

    func testInputsCompareEqualWhicheverCaseIsShown() throws {
        let a = settings()
        var b = a
        b.apply(b.loadCases[2])
        XCTAssertEqual(a.comparableForSolve, b.comparableForSolve)
        b.loadCases[1].weight = 3
        b.loadCases[1].name = "Renamed"
        XCTAssertEqual(a.comparableForSolve, b.comparableForSolve, "weight and name do not change the FEM solution")
        b.loadCases[1].surfaceLoads[0].magnitude = 5
        XCTAssertNotEqual(a.comparableForSolve, b.comparableForSolve)

        // Projects without load cases keep the signature of earlier versions.
        var plain = FEMAnalysisSettings.standard
        plain.surfaceLoads = [load(.minusZ, 5)]
        XCTAssertEqual(plain.comparableForSolve, plain)
        let json = String(decoding: try JSONEncoder().encode(a), as: UTF8.self)
        XCTAssertFalse(json.contains("isExcluded"))
        XCTAssertFalse(json.contains("optimizationWeight"))
    }

    func testReadinessNamesTheCaseWithoutSupport() {
        var s = settings()
        func check(_ id: String) -> FEMValidationCheck {
            FEMValidation.readiness(hasGeometry: true, material: FEMReferenceProblem.material, settings: s, hasCase: true).first { $0.id == id }!
        }
        XCTAssertEqual(check("supports").state, .pass)
        XCTAssertTrue(check("loads").detail.contains("Down"))
        s.loadCases[1].surfaceSupports = []
        XCTAssertEqual(check("supports").state, .fail)
        XCTAssertTrue(check("supports").detail.contains("Left"))
    }

    // MARK: Deck

    private func deck(_ s: FEMAnalysisSettings) throws -> (text: String, cases: [FEMSolvedCases.Entry]) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("KernfieldCases-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try CalculiXVoxelMesher.writeMSH2(mesh: Self.hexMesh, to: folder.appendingPathComponent(CalculiXVoxelMesher.meshFileName))
        let stl = folder.appendingPathComponent("part.stl")
        try STLMeshPrep.writeBinarySTL(mesh: GenerativeTestBox.mesh(size: size), to: stl)
        let job = try CalculiXInpWriter().writeJob(casePath: folder.path, material: FEMReferenceProblem.material, settings: s, stlPath: stl.path)
        return (try String(contentsOf: job, encoding: .utf8), FEMSolvedCases.read(casePath: folder.path))
    }

    /// 2 × 2 × 3 bricks of 20 mm in metres.
    private static let hexMesh: CalculiXMeshData = {
        func id(_ x: Int, _ y: Int, _ z: Int) -> Int { 1 + x + 3 * y + 9 * z }
        var mesh = CalculiXMeshData(nodes: [], elements: [], elementType: "C3D8")
        for z in 0...3 { for y in 0...2 { for x in 0...2 {
            mesh.nodes.append(.init(id: id(x, y, z), x: Double(x) * 0.02, y: Double(y) * 0.02, z: Double(z) * 0.02))
        } } }
        for z in 0..<3 { for y in 0..<2 { for x in 0..<2 {
            let bottom = [id(x, y, z), id(x + 1, y, z), id(x + 1, y + 1, z), id(x, y + 1, z)]
            mesh.elements.append(.init(id: mesh.elements.count + 1, nodeIDs: bottom + bottom.map { $0 + 9 }))
        } } }
        return mesh
    }()

    /// Total force per direction in every step, resolving node sets.
    private func forces(_ deck: String) -> [SIMD3<Double>] {
        var sets: [String: Int] = [:], result: [SIMD3<Double>] = [], set = "", isLoad = false
        for line in deck.split(separator: "\n").map(String.init) {
            if line.hasPrefix("*") {
                if line.hasPrefix("*STEP") { result.append(.zero) }
                set = line.hasPrefix("*NSET, NSET=") ? String(line.dropFirst(12)) : ""
                if !line.hasPrefix("**") { isLoad = line.hasPrefix("*CLOAD") }
            } else if !set.isEmpty {
                sets[set, default: 0] += line.split(separator: ",").filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.count
            } else if isLoad, !result.isEmpty {
                let parts = line.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                result[result.count - 1][Int(parts[1])! - 1] += Double(parts[2])! * Double(sets[parts[0]] ?? 1)
            }
        }
        return result
    }

    func testEveryCaseIsItsOwnStepWithOnlyItsLoads() throws {
        let (text, cases) = try deck(settings())
        XCTAssertEqual(cases.map(\.name), ["Right", "Left", "Down"])
        let totals = forces(text)
        XCTAssertEqual(totals.count, 3)
        for (total, expected) in zip(totals, [SIMD3(100.0, 0, 0), SIMD3(-100.0, 0, 0), SIMD3(0, 0, -100.0)]) {
            XCTAssertLessThan(simd_length(total - expected), 1e-3)
        }
        XCTAssertEqual(text.components(separatedBy: "*CLOAD, OP=NEW").count - 1, 2)
        XCTAssertEqual(text.components(separatedBy: "*DLOAD, OP=NEW").count - 1, 2)
        XCTAssertFalse(text.contains("*BOUNDARY, OP=NEW"), "equal supports stay as they are")
    }

    func testDifferentSupportsAndMissingLoads() throws {
        var s = settings()
        s.loadCases[1].surfaceSupports = [FEMSurfaceSupport(region: GenerativeTestBox.region(.minX, size: size))]
        s.loadCases[2].surfaceLoads = []
        let (text, _) = try deck(s)
        // Case 2 sets its own supports, case 3 goes back to those of the model.
        XCTAssertEqual(text.components(separatedBy: "*BOUNDARY, OP=NEW").count - 1, 2)
        XCTAssertLessThan(simd_length(forces(text)[2]), 1e-12, "no load may remain from the case before")
    }

    func testOneTickedCaseGivesTheSameDeckAsBefore() throws {
        var plain = settings()
        plain.apply(plain.loadCases[2])
        plain.loadCases = []
        plain.activeLoadCaseID = nil
        var ticked = settings()
        ticked.loadCases[0].isIncluded = false
        ticked.loadCases[1].isIncluded = false
        XCTAssertEqual(try deck(ticked).text, try deck(plain).text)
    }

    // MARK: Results

    private func frd(steps: [(u: Double, s: Double)]) -> String {
        var text = """
            1Cjob
            2C
         -1         1 0.00000E+00 0.00000E+00 0.00000E+00
         -1         2 1.00000E+00 0.00000E+00 0.00000E+00
         -1         3 0.00000E+00 1.00000E+00 0.00000E+00
         -1         4 0.00000E+00 0.00000E+00 1.00000E+00
         -3
            3C
         -1         1    3    0    0
         -2         1         2         3         4
         -3

        """
        for (index, step) in steps.enumerated() {
            // Node 1 is governed by the first case, node 2 by the last.
            let a = String(format: "% .5E", step.s), b = String(format: "% .5E", 100 - step.s), u = String(format: "% .5E", step.u)
            text += """
                1PSTEP                         \(index + 1)           1           \(index + 1)
              100CL  101 \(Double(index + 1))           4                     0    1           1
             -4  DISP        4    1
             -5  D1          1    2    1    0
             -1         1\(u) 0.00000E+00 0.00000E+00
             -1         2 0.00000E+00 0.00000E+00 0.00000E+00
             -1         3 0.00000E+00 0.00000E+00 0.00000E+00
             -1         4 0.00000E+00 0.00000E+00 0.00000E+00
             -3
             -4  STRESS      6    1
             -5  SXX         1    4    1    1
             -1         1\(a) 0.00000E+00 0.00000E+00 0.00000E+00 0.00000E+00 0.00000E+00
             -1         2\(b) 0.00000E+00 0.00000E+00 0.00000E+00 0.00000E+00 0.00000E+00
             -1         3 0.00000E+00 0.00000E+00 0.00000E+00 0.00000E+00 0.00000E+00 0.00000E+00
             -1         4 0.00000E+00 0.00000E+00 0.00000E+00 0.00000E+00 0.00000E+00 0.00000E+00
             -3

            """
        }
        return text + "    9999\n"
    }

    func testResultsPerCaseAndWorstValue() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("KernfieldCases-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try frd(steps: [(0.001, 80), (-0.003, 30)]).write(to: folder.appendingPathComponent("job.frd"), atomically: true, encoding: .utf8)
        try FEMSolvedCases.write([FEMLoadCase(name: "A"), FEMLoadCase(name: "B")], casePath: folder.path)

        let loaded = CalculiXResultsReader().loadAll(casePath: folder.path)
        XCTAssertEqual(loaded.cases.map(\.name), ["A", "B"])
        XCTAssertEqual(loaded.cases[0].results.nodes[0].vonMises ?? 0, 80, accuracy: 1e-6)
        XCTAssertEqual(loaded.cases[1].results.nodes[0].vonMises ?? 0, 30, accuracy: 1e-6)
        let worst = try XCTUnwrap(loaded.nodal)
        XCTAssertTrue(worst.isEnvelope)
        XCTAssertEqual(worst.nodes[0].vonMises ?? 0, 80, accuracy: 1e-6)
        XCTAssertEqual(worst.nodes[1].vonMises ?? 0, 70, accuracy: 1e-6)
        XCTAssertEqual(worst.maxDisplacementMagnitude, 0.003, accuracy: 1e-9)
        XCTAssertEqual(loaded.summary.maxVonMises ?? 0, 80, accuracy: 1e-6)

        // Two of three cases is an unfinished run, not a result.
        try FEMSolvedCases.write([FEMLoadCase(name: "A"), FEMLoadCase(name: "B"), FEMLoadCase(name: "C")], casePath: folder.path)
        XCTAssertNil(CalculiXResultsReader().loadAll(casePath: folder.path).nodal)
        // A later single-case deck in the same folder reads as before.
        try FEMSolvedCases.write([FEMLoadCase(name: "A")], casePath: folder.path)
        XCTAssertTrue(CalculiXResultsReader().loadAll(casePath: folder.path).cases.isEmpty)
    }

    // MARK: Optimiser

    private func column(_ forces: [SIMD3<Double>], weights: [Double] = []) -> GenerativeDesignInput {
        var input = GenerativeDesignInput(designSpace: GenerativeTestBox.solid(size: size, cell: 5), stlMesh: GenerativeTestBox.mesh(size: size),
                                          youngsModulusPa: 70e9, poissonsRatio: 0.33, densityKgM3: 2700, yieldStrengthPa: 250e6)
        let support = GenerativeDesignInput.Support(name: "Base", region: GenerativeTestBox.region(.minZ, size: size), normalOnly: false)
        input.loadCases = forces.enumerated().map { index, force in
            .init(name: "Case \(index + 1)", weight: weights.isEmpty ? 1 : weights[index],
                  loads: [.init(name: "Load", region: GenerativeTestBox.region(.maxZ, size: size), force: force, radiusMillimetres: nil)], supports: [support])
        }
        return input
    }

    private func optimise(_ input: GenerativeDesignInput, symmetry: TopologySymmetry = .none) throws -> TopologyOptimizationResult {
        var s = TopologyOptimizationSettings.standard
        s.bionicStructure = .loadPaths
        s.maxIterations = 25
        s.bionicVolumeFraction = 0.35
        s.bionicSymmetry = symmetry
        return try TopologyBionicOptimizer.run(input: input, settings: s)
    }

    private func agreement(_ result: TopologyOptimizationResult, axis: Int) -> Double {
        let dims = SIMD3(result.solid.nx, result.solid.ny, result.solid.nz)
        return VoxelMirror.agreement(result.densities.map { $0 > 0.5 }, partners: VoxelMirror.partners(dims: dims, axis: axis, inMesh: result.solid.solid))
    }

    /// Opposite loads would cancel if they were added; solved one by one they shape both sides alike.
    func testOppositeLoadsDoNotCancelAndGiveASymmetricPart() throws {
        let skewed = SIMD3<Double>(300, 0, -300), mirrored = SIMD3<Double>(-300, 0, -300)
        let single = try optimise(column([skewed]))
        let both = try optimise(column([skewed, mirrored]))
        XCTAssertGreaterThan(agreement(both, axis: 0), 0.97)
        XCTAssertLessThan(agreement(single, axis: 0), 0.9)
        let cases = try XCTUnwrap(both.bionic?.cases)
        XCTAssertEqual(cases.count, 2)
        XCTAssertEqual(cases[0].relativeStiffness, cases[1].relativeStiffness, accuracy: 0.03 * cases[0].relativeStiffness)
        XCTAssertEqual(both.bionic?.relativeStiffness ?? 0, cases.map(\.relativeStiffness).min() ?? 1, accuracy: 1e-12)
        XCTAssertEqual(both.bionic?.designStressPa ?? 0, cases.map(\.designStressPa).max() ?? 1, accuracy: 1e-6)
    }

    func testForcedSymmetryWithAOneSidedLoad() throws {
        let result = try optimise(column([[300, 0, -300]]), symmetry: .x)
        XCTAssertEqual(agreement(result, axis: 0), 1, accuracy: 1e-12)
        XCTAssertEqual(result.bionic?.symmetry, .x)
    }

    /// One case in the list must give what the plain loads gave before.
    func testASingleCaseMatchesTheFormerInput() throws {
        var plain = column([])
        plain.loads = [.init(name: "Load", region: GenerativeTestBox.region(.maxZ, size: size), force: [300, 0, -300], radiusMillimetres: nil)]
        plain.supports = [.init(name: "Base", region: GenerativeTestBox.region(.minZ, size: size), normalOnly: false)]
        XCTAssertEqual(try optimise(plain).densities, try optimise(column([[300, 0, -300]])).densities)
    }

    /// The gradient of the weighted sum against finite differences.
    func testWeightedSensitivities() throws {
        let input = column([[300, 0, 0], [0, 500, -100]], weights: [1, 3])
        let domain = try GenerativeDesignDomain.build(input: input, settings: .standard)
        let solver = VoxelLoadCaseSolver(domain: domain, poissonsRatio: 0.33)
        let factors = VoxelLoadCaseSolver.factors(weights: [1, 3], baseline: [2, 8])
        XCTAssertEqual(factors[1] / factors[0], 3.0 * 2 / 8, accuracy: 1e-12)
        XCTAssertEqual(VoxelLoadCaseSolver.factors(weights: [2], baseline: [5]), [1])
        var moduli = domain.inMesh.map { $0 ? 0.5 : 0 }
        func value() -> (compliance: Double, energies: [Double]) {
            LoadCaseComplianceEvaluator(solver: solver, youngsModulus: 70e9, factors: factors, tolerance: 1e-11).evaluate(moduli: moduli)
        }
        let energies = value().energies
        let element = try XCTUnwrap(moduli.indices.filter { moduli[$0] > 0 }.max { energies[$0] < energies[$1] })
        moduli[element] = 0.501
        let above = value().compliance
        moduli[element] = 0.499
        XCTAssertEqual((above - value().compliance) / 0.002, -energies[element], accuracy: 1e-3 * energies[element])
    }
}
