import simd
import XCTest
@testable import Kernfield___Open_Engineering_Workbench

final class TopologyDesignLimitsTests: XCTestCase {
    private let size = SIMD3<Double>(80, 20, 40)

    private func settings() -> TopologyOptimizationSettings {
        var settings = TopologyOptimizationSettings.standard
        settings.maxIterations = 20
        settings.bionicMemberMillimetres = 8
        settings.bionicVolumeFraction = 0.35
        return settings
    }

    /// Clamped at x = 0; the tip carries `force` [N].
    private func beam(cells: SIMD3<Int>, cell: Double, force: SIMD3<Double>, elasticity: [Double]? = nil) -> VoxelHexSolver {
        let grid = VoxelHexGrid(nx: cells.x, ny: cells.y, nz: cells.z, dx: cell, dy: cell, dz: cell)
        var loads = VoxelHexLoads(grid: grid)
        for k in 0...cells.z { for j in 0...cells.y {
            let row = (k * (cells.y + 1) + j) * (cells.x + 1)
            for c in 0..<3 { loads.fixed[3 * row + c] = true }
            // Even pressure: corners carry a quarter, edges a half.
            let share = (j == 0 || j == cells.y ? 0.5 : 1) * (k == 0 || k == cells.z ? 0.5 : 1) / Double(cells.y * cells.z)
            for c in 0..<3 { loads.force[3 * (row + cells.x) + c] = force[c] * share }
        } }
        return VoxelHexSolver(grid: grid, poissonsRatio: 0, inMesh: [Bool](repeating: true, count: grid.elementCount), loads: loads, elasticity: elasticity)
    }

    private func nodeMass(_ solver: VoxelHexSolver, density: Double) -> [Double] {
        var mass = [Double](repeating: 0, count: solver.grid.dofCount / 3)
        let share = density * solver.grid.dx * solver.grid.dy * solver.grid.dz / 8
        for e in 0..<solver.grid.elementCount { for n in solver.grid.elementNodes(e) { mass[n] += share } }
        return mass
    }

    // MARK: Eigenvalues against beam theory

    func testNaturalFrequencyOfACantilever() throws {
        // 200 × 20 × 20 mm: f₁ = 1.875²/2π · √(EI/ρA) / L²
        let solver = beam(cells: SIMD3(40, 4, 4), cell: 0.005, force: [0, 0, -1])
        let e = 70e9, density = 2700.0, h = 0.02, length = 0.2
        let exact = 1.8751 * 1.8751 / (2 * .pi) * (e * h * h / (12 * density)).squareRoot() / (length * length)
        let moduli = [Double](repeating: e, count: solver.grid.elementCount)
        let found = try XCTUnwrap(VoxelEigenSolver.lowestFrequency(solver: solver, moduli: moduli, nodeMass: nodeMass(solver, density: density)))
        XCTAssertEqual(found, exact, accuracy: 0.05 * exact)
        // A heavy tip lowers it: m_eff = m_tip + 33/140 m.
        var mass = nodeMass(solver, density: density)
        let tip = 1.0, own = density * h * h * length
        let ends = mass.indices.filter { $0 % 41 == 40 }
        for n in ends { mass[n] += tip / Double(ends.count) }
        let loaded = (3 * e * pow(h, 4) / 12 / pow(length, 3) / (tip + 33 / 140 * own)).squareRoot() / (2 * .pi)
        XCTAssertEqual(try XCTUnwrap(VoxelEigenSolver.lowestFrequency(solver: solver, moduli: moduli, nodeMass: mass)), loaded, accuracy: 0.05 * loaded)
    }

    func testEulerBuckling() throws {
        // Fixed–free column: P = π² EI / 4 L²
        let e = 70e9, h = 0.02, length = 0.2
        let exact = Double.pi * .pi * e * pow(h, 4) / 12 / (4 * length * length)
        for (force, factor) in [(-1000.0, exact / 1000), (1000, .infinity)] {
            let solver = beam(cells: SIMD3(40, 4, 4), cell: 0.005, force: [force, 0, 0])
            let moduli = [Double](repeating: e, count: solver.grid.elementCount)
            let u = solver.solve(moduli: moduli, tolerance: 1e-8).displacement
            let found = try XCTUnwrap(VoxelEigenSolver.bucklingFactor(solver: solver, moduli: moduli, solid: [Bool](repeating: true, count: moduli.count),
                                                                      stress: solver.elementStress(u, moduli: moduli)))
            if factor.isFinite { XCTAssertEqual(found, factor, accuracy: 0.05 * factor) } else { XCTAssertGreaterThan(found, 20 * exact / 1000) }
        }
    }

    func testSmallEigenproblem() throws {
        let modes = try XCTUnwrap(VoxelEigenSolver.generalisedModes([[2, 1], [1, 2]], [[2, 0], [0, 1]]))
        // det(B − μA) = 2μ² − 6μ + 3
        XCTAssertEqual(modes.values[0], (6 + 12.0.squareRoot()) / 4, accuracy: 1e-10)
        XCTAssertEqual(modes.values[1], (6 - 12.0.squareRoot()) / 4, accuracy: 1e-10)
    }

    // MARK: Print

    func testLayeredMaterial() {
        let same = VoxelHexElement.layeredElasticity(ratio: 1, axis: 2, poissonsRatio: 0.35)
        for (a, b) in zip(same, VoxelHexElement.elasticity(youngsModulus: 1, poissonsRatio: 0.35)) { XCTAssertEqual(a, b, accuracy: 1e-12) }
        // Pulled across the layers the bar stretches by 1/ratio.
        for (axis, expected) in [(0, 1 / 0.6), (2, 1.0)] {
            let solver = beam(cells: SIMD3(8, 2, 2), cell: 0.005, force: [100, 0, 0], elasticity: VoxelHexElement.layeredElasticity(ratio: 0.6, axis: axis, poissonsRatio: 0))
            let u = solver.solve(moduli: [Double](repeating: 1e9, count: 32), tolerance: 1e-10).displacement
            XCTAssertEqual(u[3 * 8], expected * 100 * 0.04 / (1e-4 * 1e9), accuracy: 1e-9)
        }
    }

    func testSkinAndInfill() {
        var print = TopologyPrintSettings()
        print.nozzleMillimetres = 0.4; print.perimeters = 2; print.infillPercent = 25
        XCTAssertEqual(print.minimumWallMillimetres, 1.8, accuracy: 1e-12)
        let dims = SIMD3(10, 10, 10)
        let inside = print.factors(solid: [Bool](repeating: true, count: 1000), dims: dims, cell: [1.8, 1.8, 1.8])
        let core = 5 * 100 + 5 * 10 + 5, face = 5 * 100 + 5 * 10, corner = 0
        XCTAssertEqual(inside.density[core], 0.25, accuracy: 1e-12)
        XCTAssertEqual(inside.stiffness[core], pow(0.25, 1.5), accuracy: 1e-12)
        XCTAssertEqual(inside.density[face], 0.5 + 0.5 * 0.25, accuracy: 1e-12)
        XCTAssertEqual(inside.density[corner], 1, accuracy: 1e-12)
        print.infillPercent = 100
        XCTAssertTrue(print.factors(solid: [Bool](repeating: true, count: 1000), dims: dims, cell: [1.8, 1.8, 1.8]).stiffness.allSatisfy { abs($0 - 1) < 1e-12 })
    }

    func testThinWallsAreFoundAndThickened() {
        let dims = SIMD3(12, 12, 12)
        var solid = [Bool](repeating: false, count: 1728)
        let all = [Bool](repeating: true, count: 1728), none = [Bool](repeating: false, count: 1728)
        // A block with a wall of one cell standing on it.
        for z in 0..<12 { for y in 0..<12 { for x in 0..<12 where z < 4 || x == 6 { solid[(z * 12 + y) * 12 + x] = true } } }
        XCTAssertEqual(TopologyMinimumWall.cells(wall: 2.7, cell: 1), 3)
        XCTAssertEqual(TopologyMinimumWall.cells(wall: 0.9, cell: 1), 1)
        XCTAssertFalse(TopologyMinimumWall.thinCells(solid, passive: none, count: 2, dims: dims).isEmpty)
        XCTAssertTrue(TopologyMinimumWall.thinCells(solid, passive: all, count: 2, dims: dims).isEmpty)
        let thick = TopologyMinimumWall.thickened(solid, passive: none, inMesh: all, count: 2, dims: dims)
        XCTAssertTrue(TopologyMinimumWall.thinCells(thick, passive: none, count: 2, dims: dims).isEmpty)
        XCTAssertTrue(zip(solid, thick).allSatisfy { !$0 || $1 })
        // It never leaves the design space.
        XCTAssertEqual(TopologyMinimumWall.thickened(solid, passive: none, inMesh: solid, count: 2, dims: dims), solid)
    }

    // MARK: Tilted loads

    /// The four variants come from two extra solves; they must equal their own solves.
    func testTiltedLoadsMatchTheirOwnSolves() throws {
        let input = GenerativeTestBox.cantilever(size: size, cell: 10, force: [0, 0, -500])
        let tilted = TopologyLoadTilt.expanded(input, degrees: 10)
        XCTAssertEqual(tilted.input.loadCases.count, 3)
        let domain = try GenerativeDesignDomain.build(input: tilted.input, settings: .standard)
        let solver = VoxelLoadCaseSolver(domain: domain, poissonsRatio: 0.33, sideways: tilted.sideways)
        XCTAssertEqual(solver.cases.count, 5)
        XCTAssertEqual(solver.cases.map(\.weight).reduce(0, +), 1, accuracy: 1e-12)
        let moduli = domain.inMesh.map { $0 ? 70e9 : 0 }
        let solutions = solver.solve(moduli: moduli, tolerance: 1e-10)
        var directions: [SIMD3<Double>] = []
        for (index, item) in solver.cases.enumerated() {
            var sum = SIMD3<Double>.zero
            for i in item.loads.force.indices { sum[i % 3] += item.loads.force[i] }
            directions.append(sum)
            var direct = input
            direct.loads[0].force = sum
            let own = VoxelLoadCaseSolver(domain: try GenerativeDesignDomain.build(input: direct, settings: .standard), poissonsRatio: 0.33)
                .solve(moduli: moduli, tolerance: 1e-10)
            XCTAssertEqual(own[0].compliance, solutions[index].compliance, accuracy: 1e-6 * own[0].compliance)
            if index > 0 { XCTAssertEqual(acos(simd_dot(simd_normalize(sum), [0, 0, -1])) * 180 / .pi, 10, accuracy: 1e-6) }
        }
        XCTAssertLessThan(simd_length(directions[1] + directions[2] - 2 * directions[0]), 1e-6)
        // A warm start gives the same answer.
        let again = solver.solve(moduli: moduli, initial: solutions, tolerance: 1e-10)
        for (a, b) in zip(again, solutions) { XCTAssertEqual(a.compliance, b.compliance, accuracy: 1e-6 * b.compliance) }
        XCTAssertTrue(TopologyLoadTilt.expanded(input, degrees: 0).sideways.isEmpty)
    }

    // MARK: Search

    /// The search must end near a sharp limit, from either side.
    func testSearchClosesInOnTheLimit() {
        for (limit, start) in [(0.23, 0.35), (0.23, 0.08), (0.6, 0.3), (0.04, 0.3), (0.12, 0.7)] {
            var tooLight: Double?, holds: Double?, target: Double? = start, steps = 0
            while let volume = target, steps < TopologyBionicOptimizer.maxSearchSteps {
                steps += 1
                if volume >= limit { holds = min(holds ?? 1, volume) } else { tooLight = max(tooLight ?? 0, volume) }
                target = TopologyBionicOptimizer.nextVolume(tooLight: tooLight, holds: holds, utilisation: (limit / volume) * (limit / volume))
            }
            XCTAssertNotNil(holds)
            XCTAssertLessThan(holds ?? 1, max(0.0501, limit * 1.12), "\(limit) from \(start)")
        }
        XCTAssertNil(TopologyBionicOptimizer.nextVolume(tooLight: 0.9, holds: nil, utilisation: 3))
    }

    func testLightestPartKeepsTheLimits() throws {
        let input = GenerativeTestBox.cantilever(size: size, cell: 5, force: [0, 0, -200])
        var wanted = settings()
        let reference = try TopologyBionicOptimizer.run(input: input, settings: wanted)
        let summary = try XCTUnwrap(reference.bionic)
        XCTAssertEqual(summary.limits.map(\.limit), [.stress])
        // Allow half of what the 35 % part moves: more material is needed.
        wanted.goal = .lightest
        wanted.limits.maxDisplacementMillimetres = summary.maxDisplacementMetres * 500
        let outcome = try TopologyBionicOptimizer.explore(input: input, settings: wanted)
        let found = try XCTUnwrap(outcome.result.bionic)
        XCTAssertTrue(found.keepsLimits)
        XCTAssertLessThanOrEqual(found.maxDisplacementMetres * 1000, wanted.limits.maxDisplacementMillimetres)
        XCTAssertGreaterThan(found.massKilograms, summary.massKilograms)
        XCTAssertGreaterThan(outcome.results.count, 1)
        XCTAssertLessThanOrEqual(outcome.results.count, TopologyBionicOptimizer.maxSearchSteps)
        XCTAssertEqual(outcome.results.map { $0.bionic!.massKilograms }, outcome.results.map { $0.bionic!.massKilograms }.sorted())
        for other in outcome.results where other.bionic!.keepsLimits { XCTAssertGreaterThanOrEqual(other.bionic!.massKilograms, found.massKilograms) }
        XCTAssertEqual(found.massKilograms, outcome.result.volumeFractionAchieved * 80 * 20 * 40e-9 * 2700, accuracy: 1e-9)
        // What the solid block cannot do is said before the search.
        wanted.limits.maxDisplacementMillimetres = 1e-7
        XCTAssertThrowsError(try TopologyBionicOptimizer.explore(input: input, settings: wanted)) {
            guard case TopologyOptimizationError.limitOutOfReach = $0 else { return XCTFail("\($0)") }
        }
    }

    func testAllLimitsOfAPrintedPart() throws {
        var input = GenerativeTestBox.cantilever(size: size, cell: 5, force: [0, 0, -200])
        input.layerStiffnessRatio = 0.7
        input.layerStrengthRatio = 0.5
        var wanted = settings()
        wanted.bionicEnforceStress = false
        let solid = try TopologyBionicOptimizer.run(input: input, settings: wanted)
        wanted.limits.loadTiltDegrees = 10
        wanted.limits.minFrequencyHz = 10
        wanted.limits.minBucklingFactor = 2
        wanted.limits.print = TopologyPrintSettings()
        wanted.limits.print?.layerAxis = 0
        let result = try TopologyBionicOptimizer.run(input: input, settings: wanted)
        let printed = try XCTUnwrap(result.bionic)
        XCTAssertEqual(printed.limits.map(\.limit), [.stress, .frequency, .buckling])
        XCTAssertTrue(printed.limits.allSatisfy { $0.value > 0 && $0.value.isFinite })
        XCTAssertEqual(printed.cases.count, 1, "tilted variants are not listed on their own")
        XCTAssertGreaterThan(printed.designStressPa, 1.5 * solid.bionic!.designStressPa, "layers stand across the bending stress")
        XCTAssertLessThan(printed.massKilograms, result.volumeFractionAchieved * 80 * 20 * 40e-9 * 2700)
        XCTAssertTrue(printed.isWallBelowCell)
    }

    func testSeriesShowsMassAgainstStiffness() throws {
        var wanted = settings()
        wanted.goal = .series
        wanted.maxIterations = 60
        wanted.limits.seriesLow = 0.2
        wanted.limits.seriesHigh = 0.6
        let outcome = try TopologyBionicOptimizer.explore(input: GenerativeTestBox.cantilever(size: size, cell: 5, force: [0, 0, -200]), settings: wanted)
        // At the smallest volume this coarse grid may not connect the part; that must be said.
        if outcome.results.count < 5 { XCTAssertTrue(outcome.result.notes.contains("20 %"), outcome.result.notes) }
        XCTAssertGreaterThanOrEqual(outcome.results.count, 4)
        let stiffness = outcome.results.map { $0.bionic!.relativeStiffness }
        XCTAssertEqual(stiffness, stiffness.sorted())
        XCTAssertEqual(outcome.chosen, 0, "the lightest part that holds")
    }

    /// The original is shown as the part itself, fine enough to carry the colours.
    func testOriginalIsShownOnTheExactPart() throws {
        let result = try TopologyBionicOptimizer.run(input: GenerativeTestBox.cantilever(size: size, cell: 5, force: [0, 0, -200]), settings: settings())
        let part = GenerativeTestBox.mesh(size: size)
        let shown = try TopologyOptimizationPipeline.previewSurface(from: result, smoothing: .strong, original: true, part: part).mesh
        XCTAssertGreaterThan(shown.triangleCount, 500)
        for v in shown.vertices {
            let onFace = (0..<3).contains { abs(v[$0]) < 1e-3 || abs(v[$0] - Float(size[$0])) < 1e-3 }
            XCTAssertTrue(onFace)
        }
        XCTAssertGreaterThan(shown.scalars.max() ?? 0, 0)
        // A foreign part is not used.
        let other = try TopologyOptimizationPipeline.previewSurface(from: result, smoothing: .strong, original: true, part: GenerativeTestBox.mesh(size: size * 2)).mesh
        XCTAssertEqual(other.bounds.max.x, 80, accuracy: 1)
    }

    func testSettingsAreStoredAndOldProjectsOpen() throws {
        var changed = TopologyOptimizationSettings.standard
        changed.goal = .lightest
        changed.limits.maxDisplacementMillimetres = 0.4
        changed.limits.print = TopologyPrintSettings(layerAxis: 1, nozzleMillimetres: 0.6, perimeters: 4, infillPercent: 40)
        XCTAssertEqual(try JSONDecoder().decode(TopologyOptimizationSettings.self, from: JSONEncoder().encode(changed)), changed)
        let old = try JSONDecoder().decode(TopologyOptimizationSettings.self, from: Data(#"{"geometryStyle":"bionic"}"#.utf8))
        XCTAssertEqual(old.goal, .volume)
        XCTAssertEqual(old.limits, TopologyDesignLimits())
    }
}
