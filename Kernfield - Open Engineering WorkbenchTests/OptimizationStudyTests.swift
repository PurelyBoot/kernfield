//
//  OptimizationStudyTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//

import XCTest
@testable import Kernfield___Open_Engineering_Workbench

final class OptimizationStudyTests: XCTestCase {
    private func study(_ sampling: OptimizationSampling, levels: Int = 3) -> OptimizationStudy {
        OptimizationStudy(
            name: "t",
            variables: [
                OptimizationVariable(parameterName: "span", lower: 100, upper: 300, levels: levels),
                OptimizationVariable(parameterName: "chord", lower: 20, upper: 40, levels: 2),
            ],
            objectives: [OptimizationObjective(metric: .mass, maximize: false), OptimizationObjective(metric: .cd, maximize: false)],
            sampling: sampling
        )
    }

    func testGridCoversEveryCombination() {
        var s = study(.grid)
        s.generateDesigns()
        XCTAssertEqual(s.designs.count, 6)
        XCTAssertEqual(Set(s.designs.map { $0.values["span"]! }), [100, 200, 300])
        XCTAssertEqual(Set(s.designs.map { $0.values["chord"]! }), [20, 40])
        XCTAssertEqual(s.designs.map(\.index), Array(1...6))
    }

    /// Two rows picking the same CAD parameter used to trap in
    /// Dictionary(uniqueKeysWithValues:). One parameter is one dimension.
    func testDuplicateParameterRowsDoNotCrashAndCountOnce() {
        var s = study(.grid)
        s.variables.append(OptimizationVariable(parameterName: "span", lower: 1, upper: 2, levels: 4))
        s.generateDesigns()
        XCTAssertEqual(s.variables.map(\.parameterName), ["span", "chord"])
        XCTAssertEqual(s.designs.count, 6)
        XCTAssertEqual(Set(s.designs.map { $0.values["span"]! }), [100, 200, 300])

        var lhs = study(.latinHypercube(count: 5, seed: 1))
        lhs.variables.append(OptimizationVariable(parameterName: "chord", lower: 0, upper: 1))
        lhs.generateDesigns()
        XCTAssertEqual(lhs.designs.count, 5)
        XCTAssertTrue(lhs.designs.allSatisfy { (20...40).contains($0.values["chord"]!) })
    }

    func testLatinHypercubeHitsEveryStratumAndIsReproducible() {
        var a = study(.latinHypercube(count: 10, seed: 7))
        var b = study(.latinHypercube(count: 10, seed: 7))
        a.generateDesigns(); b.generateDesigns()
        XCTAssertEqual(a.designs.map(\.values), b.designs.map(\.values))
        let strata = Set(a.designs.map { Int(($0.values["span"]! - 100) / 200 * 10) })
        XCTAssertEqual(strata.count, 10, "one sample per tenth of the range")
    }

    /// Bi-objective reference: points on y = 1/x are mutually non-dominated;
    /// points above the curve are dominated by it.
    func testParetoFrontOfAKnownSet() {
        var s = study(.grid)
        func design(_ i: Int, _ mass: Double, _ cd: Double, status: OptimizationDesign.Status = .done) -> OptimizationDesign {
            OptimizationDesign(index: i, values: [:], status: status, metrics: [.mass: mass, .cd: cd])
        }
        s.designs = [design(1, 1, 1), design(2, 2, 0.5), design(3, 4, 0.25), design(4, 2, 1), design(5, 3, 0.6), design(6, 0.5, 0.1, status: .failed)]
        XCTAssertEqual(s.paretoFront().map(\.index), [1, 2, 3])

        // A constraint removes the lightest design; the next one joins the front.
        s.constraints = [OptimizationConstraint(metric: .cd, isUpperBound: true, limit: 0.9)]
        XCTAssertEqual(s.paretoFront().map(\.index), [2, 3])

        // Maximising flips the direction.
        s.constraints = []
        s.objectives = [OptimizationObjective(metric: .mass, maximize: true), OptimizationObjective(metric: .cd, maximize: true)]
        // (2, 1) now dominates (1, 1), and (3, 0.6) dominates (2, 0.5).
        XCTAssertEqual(s.paretoFront().map(\.index), [3, 5, 4])
        XCTAssertTrue(s.csv().hasPrefix("design,status,feasible,pareto,span,chord"))
    }

    func testMetricDictionaryRoundTrips() throws {
        var s = study(.grid)
        s.generateDesigns()
        s.designs[0].metrics = [.mass: 1.5, .maxStress: 120]
        let decoded = try JSONDecoder().decode(OptimizationStudy.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(decoded.designs[0].metrics[.maxStress], 120)
        XCTAssertTrue(decoded.needsCFD)
        XCTAssertFalse(decoded.needsFEM)
    }

    /// 200 × 20 × 20 mm box: 80 cm³; the top face (z = 20) is found again after
    /// the box grows to 300 mm.
    func testVolumeAndFaceRemapOnAChangedBody() throws {
        func mesh(_ length: Double) throws -> STLMesh {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("opt-\(UUID().uuidString).stl")
            try STLIntegrity.writeASCII(TutorialSample.box(size: SIMD3(length, 20, 20)), name: "b", to: url)
            defer { try? FileManager.default.removeItem(at: url) }
            return try STLAnalyzer().parseSTL(at: url.path)
        }
        let short = try mesh(200)
        XCTAssertEqual(OptimizationGeometry.volume(of: short), 80_000, accuracy: 1)
        let top = FEMFaceRegion(triangleIndices: [0], normalX: 0, normalY: 0, normalZ: 1,
                                centroidX: 100, centroidY: 10, centroidZ: 20, area: 4000)
        let long = try mesh(300)
        let found = try XCTUnwrap(OptimizationGeometry.remap(top, onto: long))
        XCTAssertEqual(found.id, top.id)
        XCTAssertEqual(found.normalZ, 1, accuracy: 1e-6)
        XCTAssertEqual(found.area, 300 * 20, accuracy: 1)
        let missing = FEMFaceRegion(triangleIndices: [0], normalX: 0.7071, normalY: 0, normalZ: 0.7071,
                                    centroidX: 100, centroidY: 10, centroidZ: 20, area: 1)
        XCTAssertNil(OptimizationGeometry.remap(missing, onto: long), "a slanted face does not exist on a box")
    }
}
