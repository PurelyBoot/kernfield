//
//  FEMMechanicalTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//
//  Load spectra, stress paths, mesh studies, bolts, temperature and settings
//  of the mechanical-engineering FEM functions.
//

import simd
import XCTest
@testable import Kernfield___Open_Engineering_Workbench

final class FEMRainflowTests: XCTestCase {
    /// Example of ASTM E1049-85, section 5.4.4 (figure 6).
    func testStandardExample() {
        let cycles = FEMRainflow.cycles([-2, 1, -3, 5, -1, 3, -4, 4, -2])
        func count(_ range: Double) -> Double { cycles.filter { abs($0.range - range) < 1e-9 }.reduce(0) { $0 + $1.count } }
        XCTAssertEqual(count(3), 0.5)
        XCTAssertEqual(count(4), 1.5)
        XCTAssertEqual(count(6), 0.5)
        XCTAssertEqual(count(8), 1.0)
        XCTAssertEqual(count(9), 0.5)
        XCTAssertEqual(cycles.reduce(0) { $0 + $1.count }, 4)
    }

    func testConstantAmplitudeCountsEveryCycle() {
        let signal = (0...1000).map { $0 % 2 == 0 ? 0.0 : 10.0 }
        let cycles = FEMRainflow.cycles(signal)
        XCTAssertEqual(cycles.count, 1)
        XCTAssertEqual(cycles[0].count, 500)
        XCTAssertEqual(cycles[0].mean, 5)
    }

    func testLongRecordIsClassifiedWithoutLosingCyclesOrPeak() {
        var state: UInt64 = 7
        let signal = (0..<20_000).map { _ -> Double in
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Double(state >> 40) / 65536
        }
        let cycles = FEMRainflow.cycles(signal)
        XCTAssertLessThan(cycles.count, 3000)
        let count = cycles.reduce(0) { $0 + $1.count }
        XCTAssertEqual(count, Double(FEMRainflow.reversals(signal).count - 1) / 2, accuracy: 1e-6)
        XCTAssertEqual(cycles[0].range, signal.max()! - signal.min()!, accuracy: 1e-9)
    }

    func testGermanAndEnglishFiles() throws {
        let german = try FEMLoadTable(csv: "Zeit;Kraft\n0,0;0\n0,5;1000,5\n1,0;-200\n1,5;0\n")
        XCTAssertEqual(german.headers, ["Zeit", "Kraft"])
        XCTAssertEqual(german.timeColumn, 0)
        XCTAssertEqual(german.columns[1][1], 1000.5)
        let spectrum = try german.rainflowSpectrum(name: "Test", column: 1, reference: 1000.5)
        XCTAssertEqual(spectrum.durationSeconds, 1.5)
        XCTAssertEqual(spectrum.maximum, 1000.5)
        XCTAssertEqual(spectrum.blocks[0].amplitudeFactor, 1200.5 / 2 / 1000.5, accuracy: 1e-12)
        let english = try FEMLoadTable(csv: "# comment\ntime,force\n0,1.5\n1,2.5\nbad,x\n2,0.5\n")
        XCTAssertEqual(english.columns[1], [1.5, 2.5, 0.5])
        XCTAssertEqual(english.skippedRows, 1)
        XCTAssertThrowsError(try FEMLoadTable(csv: "a;b\nx;y"))
        XCTAssertThrowsError(try english.rainflowSpectrum(name: "", column: 1, reference: 0))
    }

    func testCountedSpectrum() throws {
        let table = try FEMLoadTable(csv: "amplitude;mean;cycles\n100;50;1000\n200;0;10\n")
        let s = try table.blockSpectrum(name: "K", amplitude: 0, mean: 1, cycles: 2, reference: 100)
        XCTAssertEqual(s.totalCycles, 1010)
        XCTAssertEqual(s.blocks.map(\.amplitudeFactor), [2, 1])
        XCTAssertEqual(s.blocks.map(\.meanFactor), [0, 0.5])
    }
}

final class FEMMinerRuleTests: XCTestCase {
    private func curve(_ rule: FEMMinerRule) -> FEMSNCurve {
        var c = FEMSNCurve(ultimatePa: 600e6, fatigueStrengthPa: 300e6, fatigueCycles: 1e6, lowCycleFraction: 0.9, hasEnduranceLimit: true)
        c.minerRule = rule
        return c
    }

    func testSlopesBelowTheLimit() {
        let k = -1 / curve(.original).b
        XCTAssertTrue(curve(.original).cycles(atAmplitude: 150e6).isInfinite)
        XCTAssertEqual(curve(.elementary).cycles(atAmplitude: 150e6), 1e6 * pow(2, k), accuracy: 1e6 * pow(2, k) * 1e-6)
        XCTAssertEqual(curve(.haibach).cycles(atAmplitude: 150e6), 1e6 * pow(2, 2 * k - 1), accuracy: 1e6 * pow(2, 2 * k - 1) * 1e-6)
    }

    func testTableForLargeMeshesIsCloseAndConservative() {
        let blocks = (1...60).map { FEMFatigueBlock(name: "", amplitudeFactor: Double($0) / 40, meanFactor: 0.1, cycles: 100) }
        let stresses = (0..<6000).map { Double($0) * 6e4 }
        let c = curve(.haibach)
        let fast = FEMFatigue.damage(stresses: stresses, blocks: blocks, curve: c, correction: .goodman)
        for i in stride(from: 500, to: 6000, by: 371) {
            let exact = FEMFatigue.damage(stress: stresses[i], blocks: blocks, curve: c, correction: .goodman)
            XCTAssertGreaterThanOrEqual(fast[i], exact * (1 - 1e-9))
            XCTAssertLessThan(fast[i], exact * 1.06)
        }
    }
}

final class FEMStressFieldTests: XCTestCase {
    /// Tetrahedra of a 100 × 10 × 10 mm bar with a linear bending stress σx = z·c.
    private func bar(quadratic: Bool = false) -> FEMNodalResults {
        var nodes: [FEMNodalResults.Node] = [], index: [SIMD3<Int>: Int] = [:], elements: [[Int32]] = []
        func node(_ k: SIMD3<Int>) -> Int {
            if let i = index[k] { return i }
            let p = SIMD3(Double(k.x) * 0.005, Double(k.y) * 0.005, Double(k.z) * 0.005)
            var stress = FEMStress()
            stress.xx = (p.z - 0.005) * 2e10
            nodes.append(.init(id: nodes.count + 1, position: p, displacement: SIMD3(p.x * 0.01, 0, 0), vonMises: stress.vonMises, stress: stress))
            index[k] = nodes.count - 1
            return nodes.count - 1
        }
        let corners = [SIMD3(0, 0, 0), SIMD3(1, 0, 0), SIMD3(1, 1, 0), SIMD3(0, 1, 0), SIMD3(0, 0, 1), SIMD3(1, 0, 1), SIMD3(1, 1, 1), SIMD3(0, 1, 1)]
        for x in 0..<20 { for y in 0..<2 { for z in 0..<2 {
            for t in [[0, 1, 2, 6], [0, 2, 3, 6], [0, 3, 7, 6], [0, 7, 4, 6], [0, 4, 5, 6], [0, 5, 1, 6]] {
                elements.append(t.map { Int32(node(corners[$0] &+ SIMD3(x, y, z))) })
            }
        } } }
        var results = FEMNodalResults(nodes: nodes, surfaceTriangles: [], maxDisplacementMagnitude: 0.001, displayDisplacementMagnitude: 0.001,
                                      maxVonMises: 1e8, displayVonMises: 1e8)
        results.elements = elements
        results.elementBodies = [Int](repeating: 1, count: elements.count)
        return results
    }

    func testPathValuesAndLinearisedBending() throws {
        let samples = FEMStressPath.samples(bar(), points: [SIMD3(50, 5, 0), SIMD3(50, 5, 10)], count: 101)
        XCTAssertEqual(samples.count, 101)
        XCTAssertEqual(try XCTUnwrap(samples[25].value(.xx)), -50, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(samples[100].value(.xx)), 100, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(samples[50].value(.displacement)), 0.5, accuracy: 1e-9)
        let line = try XCTUnwrap(FEMStressPath.linearised(samples))
        XCTAssertEqual(line.membrane, 0, accuracy: 1)
        XCTAssertEqual(line.membranePlusBendingStart, 100e6, accuracy: 1e3)
        XCTAssertEqual(line.membranePlusBendingEnd, 100e6, accuracy: 1e3)
        XCTAssertEqual(FEMStressPath.csv(samples).split(separator: "\n").count, 102)
    }

    func testPathOutsideTheMaterialHasNoValue() {
        let samples = FEMStressPath.samples(bar(), points: [SIMD3(50, 5, -10), SIMD3(50, 5, 20)], count: 31)
        XCTAssertNil(samples[0].value(.vonMises))
        XCTAssertNotNil(samples[15].value(.vonMises))
        XCTAssertNil(FEMStressPath.linearised(samples))
        XCTAssertNil(FEMStressPath.value(bar(), at: SIMD3(50, 5, 40)))
    }

    func testPathWithCornersMeasuresAlongTheLine() throws {
        let samples = FEMStressPath.samples(bar(), points: [SIMD3(10, 5, 5), SIMD3(90, 5, 5), SIMD3(90, 5, 10)], count: 86)
        XCTAssertEqual(try XCTUnwrap(samples.last).distance, 85, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(samples[80].value(.alongPath)), 0, accuracy: 1e-6)
    }

    func testStressInvariants() {
        var s = FEMStress(xx: -100, yy: 0, zz: 0)
        XCTAssertEqual(s.signedVonMises, -100, accuracy: 1e-9)
        s = FEMStress(xy: 50)
        XCTAssertEqual(s.principal.x, 50, accuracy: 1e-9)
        XCTAssertEqual(s.principal.z, -50, accuracy: 1e-9)
        XCTAssertEqual(s.vonMises, 50 * 3.0.squareRoot(), accuracy: 1e-9)
    }

    func testErrorEstimateAsksForSmallerElementsWhereTheErrorIs() throws {
        let material = FEMReferenceProblem.material
        let input = FEMErrorEstimate.Input(results: bar(), material: material, targetPercent: 2, maximumNodes: 100_000,
                                           minimumSizeMillimetres: 0.1, maximumSizeMillimetres: 5)
        let estimate = try XCTUnwrap(FEMErrorEstimate.estimate(input))
        XCTAssertGreaterThan(estimate.relativeErrorPercent, 2)
        XCTAssertTrue(estimate.nodalSizesMillimetres.values.allSatisfy { $0 >= 0.1 && $0 <= 5 })
        XCTAssertGreaterThan(estimate.predictedNodes, bar().nodes.count)
        var voxel = bar()
        voxel.elements = [[0, 1, 2, 3, 4, 5, 6, 7]]
        XCTAssertNil(FEMErrorEstimate.estimate(.init(results: voxel, material: material, targetPercent: 2, maximumNodes: 1000,
                                                     minimumSizeMillimetres: 1, maximumSizeMillimetres: 5)))
    }
}

final class FEMConvergenceStudyTests: XCTestCase {
    private func study(_ values: [(Double, Int, Double)]) -> FEMConvergenceStudy {
        FEMConvergenceStudy(levels: values.map { size, nodes, value in
            var level = FEMConvergenceStudy.Level(elementSizeMillimetres: size)
            level.status = .done; level.nodeCount = nodes; level.maxDisplacementMillimetres = value
            return level
        })
    }

    func testRichardsonFindsTheLimitOfASecondOrderSeries() throws {
        let s = study([(4, 1000, 1 - 0.16), (2, 8000, 1 - 0.04), (1, 64000, 1 - 0.01)])
        let r = try XCTUnwrap(s.richardson(.displacement))
        XCTAssertEqual(try XCTUnwrap(r.extrapolated), 1, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(s.lastChangePercent(.displacement)), 0.03 / 0.99 * 100, accuracy: 1e-9)
        XCTAssertNil(s.richardson(.probeVonMises))
    }

    func testSuggestedLevelsAndFile() {
        let s = FEMConvergenceStudy.suggested(elementSize: 3)
        XCTAssertEqual(s.levels.map(\.elementSizeMillimetres), [4.5, 3, 2])
        XCTAssertEqual(s.csv.split(separator: "\n").count, 4)
    }
}

final class FEMAssemblySettingsTests: XCTestCase {
    func testBoltPreloadAndTorqueMatchHandCalculation() {
        let m10 = FEMThreadSize.named("M10")
        XCTAssertEqual(m10.stressArea, 58, accuracy: 0.1)
        // By hand: 0.9·640·58.0/√(1 + 3·(1.5·9.026/8.593·(0.0529 + 0.1386))²).
        XCTAssertEqual(FEMBolt.assemblyPreload(m10, boltClass: .c8_8, friction: 0.12), 29_600, accuracy: 60)
        let region = FEMFaceRegion.testFace
        let bolt = FEMBolt(name: "", headRegion: region, threadRegion: region, threadName: "M10", preloadNewtons: 27_300)
        // 27.3 kN · (0.16·1.5 + 0.58·9.026·0.12 + 6.75·0.12) mm.
        XCTAssertEqual(bolt.tighteningTorque, 45.8, accuracy: 0.1)
    }

    func testTemperatureValues() throws {
        let steel = FEMReferenceProblem.material
        var t = FEMTemperatureSettings()
        t.isEnabled = true
        t.source = .table
        t.table = [.init(celsius: 200, youngsModulusPa: 180e9, yieldStrengthPa: 200e6, thermalExpansionPerK: 12e-6),
                   .init(celsius: 20, youngsModulusPa: 210e9, yieldStrengthPa: 300e6, thermalExpansionPerK: 11e-6)]
        t.operatingCelsius = 110
        let hot = t.effectiveMaterial(steel)
        XCTAssertEqual(hot.youngsModulusPa, 195e9, accuracy: 1)
        XCTAssertEqual(try XCTUnwrap(hot.yieldStrengthPa), 250e6, accuracy: 1)
        XCTAssertFalse(t.isExtrapolated(steel))
        t.operatingCelsius = 400
        XCTAssertTrue(t.isExtrapolated(steel))
        t.table[1].celsius = 200
        XCTAssertNotNil(t.problem(material: steel))
    }

    func testOldProjectsEncodeUnchangedAndNewFieldsSurvive() throws {
        let encoder = JSONEncoder()
        let plain = try XCTUnwrap(String(data: encoder.encode(FEMAnalysisSettings.standard), encoding: .utf8))
        for key in ["meshMethod", "tetMesh", "contact", "bodies", "bolts", "bearings", "rotation", "temperature", "spectrum"] {
            XCTAssertFalse(plain.contains("\"\(key)\""), key)
        }
        var s = FEMAnalysisSettings.standard
        s.meshMethod = .tetrahedral
        s.tetMesh.refinements = [.init(name: "R", region: .testFace, target: .outline, sizeMillimetres: 0.5, transitionMillimetres: 3)]
        s.contact.isEnabled = true
        s.contact.pairs = [.init(bodyA: 1, bodyB: 2, kind: .frictional, interferenceMillimetres: 0.03)]
        s.bolts = [.init(name: "B", headRegion: .testFace, threadRegion: .testFace)]
        s.bearings = [.init(name: "L", region: .testFace, kind: .floating)]
        s.rotation = .init(revolutionsPerMinute: 3000)
        s.temperature.isEnabled = true
        s.fatigue.spectrum = .init(name: "S", cycles: [.init(range: 2, mean: 0, count: 3)], referenceValue: 1, minimum: -1, maximum: 1, sampleCount: 4)
        XCTAssertEqual(try JSONDecoder().decode(FEMAnalysisSettings.self, from: encoder.encode(s)), s)
    }

    func testReadinessNamesMissingRequirements() {
        var s = FEMAnalysisSettings.standard
        s.autoFixMinZ = false
        s.bearings = [.init(name: "L", region: .testFace)]
        let material = FEMReferenceProblem.material
        func state(_ id: String) -> FEMValidationCheck.State? {
            FEMValidation.readiness(hasGeometry: true, material: material, settings: s, hasCase: true).first { $0.id == id }?.state
        }
        XCTAssertEqual(state("supports"), .fail, "voxel mesh")
        s.meshMethod = .tetrahedral
        XCTAssertEqual(state("supports"), .pass)
        s.bolts = [.init(name: "B", headRegion: .testFace, threadRegion: .testFace, preloadNewtons: 0)]
        XCTAssertEqual(state("loads"), .fail)
        s.bolts = []
        s.gravityMagnitude = 0
        XCTAssertEqual(state("loads"), .warning)
        s.rotation = .init(revolutionsPerMinute: 100)
        XCTAssertEqual(state("loads"), .pass)
        s.rotation?.axisZ = 0
        XCTAssertEqual(state("loads"), .fail)
    }

    func testLoadCombinationAddsCentrifugalForces() throws {
        var a = FEMLoadCase(name: "a"), b = FEMLoadCase(name: "b")
        a.rotation = .init(revolutionsPerMinute: 3000)
        b.rotation = .init(revolutionsPerMinute: 4000)
        var s = FEMAnalysisSettings.standard
        s.loadCases = [a, b]
        let sum = s.resolvedCombination(.init(name: "c", terms: [.init(loadCaseID: a.id, factor: 1), .init(loadCaseID: b.id, factor: 1)]))
        XCTAssertEqual(try XCTUnwrap(sum?.rotation).revolutionsPerMinute, 5000, accuracy: 1e-6)
    }

    func testGmshScript() {
        var settings = FEMTetMeshSettings()
        settings.refinements = [.init(name: "R", region: .testFace, sizeMillimetres: 0.5, transitionMillimetres: 4)]
        var input = GmshTetMesh.Input(stepUnitScale: 25.4, elementSizeMillimetres: 3, elementOrder: .second, settings: settings)
        input.refinementPoints = [[SIMD3(1, 2, 3)]]
        let merged = GmshTetMesh.script(input)
        XCTAssertTrue(merged.contains("Geometry.OCCScaling = 25.4;"))
        XCTAssertTrue(merged.contains("BooleanUnion"))
        XCTAssertTrue(merged.contains("Mesh.ElementOrder = 2;"))
        XCTAssertTrue(merged.contains("Background Field = 1000;"))
        input.keepsBodiesSeparate = true
        input.usesSizeField = true
        input.hasPressFit = true
        let separate = GmshTetMesh.script(input)
        XCTAssertFalse(separate.contains("BooleanUnion"))
        XCTAssertTrue(separate.contains("BooleanFragments"))
        XCTAssertTrue(separate.contains("Merge \"size.pos\";"))
        XCTAssertTrue(separate.contains("Mesh.MeshSizeFromCurvature = 36;"))
        input.stepUnitScale = nil
        XCTAssertTrue(GmshTetMesh.script(input).contains("ClassifySurfaces"))
    }

    func testTouchingPartsGetTheirOwnNodes() {
        typealias Mesh = CalculiXMeshData
        let nodes: [Mesh.Node] = (1...5).map { Mesh.Node(id: $0, x: Double($0), y: 0, z: 0) }
        let elements: [Mesh.Element] = [Mesh.Element(id: 1, nodeIDs: [1, 2, 3, 4], body: 2), Mesh.Element(id: 2, nodeIDs: [2, 3, 4, 5], body: 1)]
        let split = Mesh(nodes: nodes, elements: elements, elementType: "C3D4").separatingBodies()
        XCTAssertEqual(split.nodes.count, 8)
        XCTAssertEqual(split.elements[1].nodeIDs, [2, 3, 4, 5])
        XCTAssertTrue(Set(split.elements[0].nodeIDs).isDisjoint(with: split.elements[1].nodeIDs))
        XCTAssertEqual(split.nodes.filter { $0.x == 3 }.count, 2)
        let single = Mesh(nodes: nodes, elements: [elements[1]], elementType: "C3D4")
        XCTAssertEqual(single.separatingBodies(), single)
    }

    func testBoltAndBearingForcesFromPrintedDisplacements() {
        let dat = """

         displacements (vx,vy,vz) for set KFAUX and time  0.1000000E+01

               900  1.000000E-05  0.000000E+00  0.000000E+00

         displacements (vx,vy,vz) for set KFAUX and time  0.2000000E+01

               900  1.200000E-05  0.000000E+00  0.000000E+00
        """
        let tables = FEMCouplingResults.displacementTables(dat)
        XCTAssertEqual(tables.map(\.time), [1, 2])
        XCTAssertEqual(tables.last?.values[900], 1.2e-5)
    }
}

private extension FEMFaceRegion {
    static let testFace = FEMFaceRegion(id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!, triangleIndices: [0, 1],
                                        normalX: 0, normalY: 0, normalZ: 1, centroidX: 0, centroidY: 0, centroidZ: 0, area: 100)
}
