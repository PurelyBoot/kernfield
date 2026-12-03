//
//  GenerativeDesignReferenceTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//
//  Reference cases of process-driven generative design (docs/VALIDATION.md):
//  the voxel FE solver against an independent C3D8 solver and beam theory,
//  the SIMP optimiser against top88, and each manufacturing filter against
//  the rule it encodes.
//

import XCTest
import simd
@testable import Kernfield___Open_Engineering_Workbench

final class GenerativeDesignReferenceTests: XCTestCase {
    // MARK: Voxel FE solver

    /// Cantilever L × b × h, clamped at x = 0, tip load on x = L (SI units).
    private func cantilever(nx: Int, ny: Int, nz: Int, length: Double = 0.1, width: Double = 0.01, height: Double = 0.01,
                            force: Double = -1000) -> (solver: VoxelHexSolver, tip: [Int]) {
        let grid = VoxelHexGrid(nx: nx, ny: ny, nz: nz, dx: length / Double(nx), dy: width / Double(ny), dz: height / Double(nz))
        var loads = VoxelHexLoads(grid: grid)
        var tip: [Int] = []
        for k in 0...nz {
            for j in 0...ny {
                for c in 0..<3 { loads.fixed[3 * grid.node(0, j, k) + c] = true }
                tip.append(grid.node(nx, j, k))
            }
        }
        for n in tip { loads.force[3 * n + 2] = force / Double(tip.count) }
        return (VoxelHexSolver(grid: grid, poissonsRatio: 0.3, inMesh: [Bool](repeating: true, count: grid.elementCount), loads: loads), tip)
    }

    /// The same brick mesh as a CalculiX C3D8 deck for `FEMReferenceHexSolver`.
    private func deck(for solver: VoxelHexSolver, youngsModulus: Double) -> String {
        let g = solver.grid
        var lines = ["*NODE"]
        for k in 0...g.nz { for j in 0...g.ny { for i in 0...g.nx {
            lines.append("\(g.node(i, j, k) + 1), \(Double(i) * g.dx), \(Double(j) * g.dy), \(Double(k) * g.dz)")
        } } }
        lines.append("*ELEMENT, TYPE=C3D8, ELSET=EALL")
        for e in 0..<g.elementCount { lines.append("\(e + 1), " + g.elementNodes(e).map { "\($0 + 1)" }.joined(separator: ", ")) }
        lines.append("*NSET, NSET=FIX")
        for n in 0..<g.nodeCount where solver.loads.fixed[3 * n] { lines.append("\(n + 1)") }
        lines.append("*MATERIAL, NAME=M")
        lines.append("*ELASTIC")
        lines.append("\(youngsModulus), \(solver.poissonsRatio)")
        lines.append("*STEP")
        lines.append("*STATIC")
        lines.append("*BOUNDARY")
        lines.append("FIX, 1, 3")
        lines.append("*CLOAD")
        for n in 0..<g.nodeCount { for c in 0..<3 where solver.loads.force[3 * n + c] != 0 { lines.append("\(n + 1), \(c + 1), \(solver.loads.force[3 * n + c])") } }
        lines.append("*END STEP")
        return lines.joined(separator: "\n")
    }

    /// Same mesh, same loads: displacements equal those of the independent C3D8 solver (Cholesky). Tolerance 1e-6 of max |u|.
    func testVoxelSolverMatchesReferenceHexSolver() throws {
        let (solver, _) = cantilever(nx: 12, ny: 3, nz: 4, height: 0.012)
        let e = 210e9
        let mine = solver.solve(moduli: [Double](repeating: e, count: solver.grid.elementCount), tolerance: 1e-12)
        let reference = try FEMReferenceHexSolver.solve(FEMReferenceDeck(inp: deck(for: solver, youngsModulus: e)))
        let maxU = reference.maxDisplacementMagnitude
        XCTAssertGreaterThan(maxU, 0)
        var worst = 0.0
        for node in reference.nodes {
            let n = node.id - 1
            let u = SIMD3(mine.displacement[3 * n], mine.displacement[3 * n + 1], mine.displacement[3 * n + 2])
            worst = max(worst, simd_length(u - node.displacement))
        }
        XCTAssertLessThanOrEqual(worst / maxU, 1e-6)
    }

    /// The multigrid-preconditioned CG (large grids) agrees with the direct factorisation, also with SIMP-like stiffness contrast 1e-6. Tolerance 1e-5.
    func testMultigridSolveMatchesDirectSolveWithStiffnessContrast() throws {
        let (solver, _) = cantilever(nx: 48, ny: 10, nz: 10)
        XCTAssertGreaterThan(solver.freeDOFCount, VoxelHexSolver.directLimit, "grid must take the multigrid path")
        var generator = SplitMix64(seed: 7)
        let moduli = (0..<solver.grid.elementCount).map { e -> Double in
            let x = e % 48
            return x > 2 && x < 45 && generator.next() % 3 == 0 ? 210e9 * 1e-6 : 210e9
        }
        let iterative = solver.solve(moduli: moduli, tolerance: 1e-10)
        XCTAssertTrue(iterative.converged, "residual \(iterative.relativeResidual) after \(iterative.iterations)")
        XCTAssertLessThan(iterative.iterations, 600)
        let factor = try XCTUnwrap(solver.directFactor(moduli: moduli))
        var f = solver.loads.force
        for i in f.indices where solver.freeMask[i] == 0 { f[i] = 0 }
        let direct = factor.solve(f)
        let scale = direct.map(abs).max() ?? 1
        let worst = zip(direct, iterative.displacement).map { abs($0 - $1) }.max() ?? 0
        XCTAssertLessThanOrEqual(worst / scale, 1e-5)
    }

    /// Tip deflection of a slender cantilever (L/h = 10): Timoshenko beam w = FL³/3EI + FL/κGA. Tolerance 3 % (fully integrated bricks lock slightly).
    func testCantileverTipDeflectionMatchesBeamTheory() {
        let (solver, tip) = cantilever(nx: 80, ny: 8, nz: 8)
        let e = 210e9
        let solution = solver.solve(moduli: [Double](repeating: e, count: solver.grid.elementCount))
        XCTAssertTrue(solution.converged)
        let w = -tip.reduce(0) { $0 + solution.displacement[3 * $1 + 2] } / Double(tip.count)
        let length = 0.1, b = 0.01, h = 0.01, force = 1000.0
        let inertia = b * h * h * h / 12
        let shear = e / (2 * 1.3)
        let reference = force * length * length * length / (3 * e * inertia) + force * length / (5.0 / 6.0 * shear * b * h)
        XCTAssertLessThanOrEqual(abs(w - reference) / reference, 0.03, "w = \(w), Timoshenko \(reference)")
    }

    /// Uniaxial bar L × b × h (SI), symmetry supports on x = 0, y = 0, z = 0 and a
    /// consistent uniform traction on x = L: trilinear bricks reproduce the exact
    /// state σx = F/A, σ_vM = F/A in every element, δ = FL/(EA), lateral strain −ν·σ/E.
    /// Checks the stress recovery (Pa) and metre units of the solver. Tolerance 1e-6.
    func testUniaxialBarGivesExactStressAndElongation() {
        let nx = 6, ny = 2, nz = 3
        let length = 0.06, width = 0.01, height = 0.015, force = 9000.0, e = 70e9, nu = 0.33
        let grid = VoxelHexGrid(nx: nx, ny: ny, nz: nz, dx: length / Double(nx), dy: width / Double(ny), dz: height / Double(nz))
        var loads = VoxelHexLoads(grid: grid)
        for k in 0...nz { for j in 0...ny { for i in 0...nx {
            let n = grid.node(i, j, k)
            if i == 0 { loads.fixed[3 * n] = true }
            if j == 0 { loads.fixed[3 * n + 1] = true }
            if k == 0 { loads.fixed[3 * n + 2] = true }
            if i == nx {
                // Bilinear face: each node gets a quarter of every adjacent face patch.
                let faces = Double((j == 0 || j == ny ? 1 : 2) * (k == 0 || k == nz ? 1 : 2))
                loads.force[3 * n] = force / Double(ny * nz) * faces / 4
            }
        } } }
        let solver = VoxelHexSolver(grid: grid, poissonsRatio: nu, inMesh: [Bool](repeating: true, count: grid.elementCount), loads: loads)
        let moduli = [Double](repeating: e, count: grid.elementCount)
        let solution = solver.solve(moduli: moduli, tolerance: 1e-12)
        let sigma = force / (width * height)
        for vm in solver.elementVonMises(solution.displacement, moduli: moduli) {
            XCTAssertEqual(vm, sigma, accuracy: sigma * 1e-6)
        }
        let tip = solution.displacement[3 * grid.node(nx, ny, nz)]
        XCTAssertEqual(tip, force * length / (e * width * height), accuracy: abs(tip) * 1e-6)
        let lateral = solution.displacement[3 * grid.node(nx, ny, nz) + 1]
        XCTAssertEqual(lateral, -nu * sigma / e * width, accuracy: abs(lateral) * 1e-6)
    }

    // MARK: SIMP against top88

    private func optimizeWithTop88Backend(_ problem: Top88Problem, volfrac: Double, rmin: Double) -> DensityOptimizationResult {
        let n = problem.nelx * problem.nely
        let all = [Bool](repeating: true, count: n)
        let parametrization = DensityParametrization(dims: SIMD3(problem.nelx, problem.nely, 1), spacing: SIMD3(1, 1, 1), designable: all,
                                                     passiveSolid: [Bool](repeating: false, count: n), chain: .free(projection: .none), filterRadius: rmin)
        var options = DensityOptimizationOptions(volumeFraction: volfrac, filterRadius: rmin)
        options.maxIterations = 1000
        return DensityOptimizer.run(parametrization: parametrization, evaluator: Top88Evaluator(problem), inMesh: all, options: options)
    }

    private func assertMatchesTop88(_ problem: Top88Problem, volfrac: Double, rmin: Double, file: StaticString = #filePath, line: UInt = #line) {
        let reference = problem.optimize(volfrac: volfrac, penal: 3, rmin: rmin)
        let mine = optimizeWithTop88Backend(problem, volfrac: volfrac, rmin: rmin)
        let compliance = mine.history.last!.compliance
        XCTAssertLessThanOrEqual(abs(compliance - reference.compliance) / reference.compliance, 0.005,
                                 "c = \(compliance), top88 \(reference.compliance)", file: file, line: line)
        var mean = 0.0, agree = 0
        for x in 0..<problem.nelx {
            for y in 0..<problem.nely {
                let a = mine.densities[y * problem.nelx + x], b = reference.xPhys[x * problem.nely + y]
                mean += abs(a - b)
                if (a > 0.5) == (b > 0.5) { agree += 1 }
            }
        }
        let count = Double(problem.nelx * problem.nely)
        XCTAssertLessThanOrEqual(mean / count, 0.01, "mean |Δρ|", file: file, line: line)
        XCTAssertGreaterThanOrEqual(Double(agree) / count, 0.98, "topology pattern", file: file, line: line)
        XCTAssertEqual(mine.history.last!.volumeFraction, volfrac, accuracy: 0.002, file: file, line: line)
        XCTAssertLessThanOrEqual(abs(mine.history.count - reference.loops), 5, "iterations", file: file, line: line)
    }

    /// MBB half-beam 60 × 20, V = 0.5, p = 3, rmin = 1.5, density filter: compliance 0.5 %, pattern 98 % of top88.
    func testMBBBeamMatchesTop88() {
        assertMatchesTop88(Top88Problem(nelx: 60, nely: 20, case: .mbb), volfrac: 0.5, rmin: 1.5)
    }

    /// Cantilever 40 × 20 with a tip load, V = 0.4, p = 3, rmin = 1.5: compliance 0.5 %, pattern 98 % of top88.
    func testCantileverMatchesTop88() {
        assertMatchesTop88(Top88Problem(nelx: 40, nely: 20, case: .cantilever), volfrac: 0.4, rmin: 1.5)
    }

    /// The MBB beam on the 3-D voxel solver (one brick layer, free faces ≈ plane stress) reproduces the 2-D layout: 90 % of elements agree, compliance within 10 %.
    func testMBBBeamOnVoxelSolverReproducesThePlaneLayout() {
        let nelx = 60, nely = 20
        let problem = Top88Problem(nelx: nelx, nely: nely, case: .mbb)
        let reference = problem.optimize(volfrac: 0.5, penal: 3, rmin: 1.5)
        // Grid y runs upwards; top88 rows run downwards (ely = nely − 1 − y).
        let grid = VoxelHexGrid(nx: nelx, ny: nely, nz: 1, dx: 1, dy: 1, dz: 1)
        var loads = VoxelHexLoads(grid: grid)
        for j in 0...nely { for k in 0...1 { loads.fixed[3 * grid.node(0, j, k)] = true } }
        for k in 0...1 { loads.fixed[3 * grid.node(nelx, 0, k) + 1] = true }
        loads.fixed[3 * grid.node(nelx, 0, 0) + 2] = true
        for k in 0...1 { loads.force[3 * grid.node(0, nely, k) + 1] = -0.5 }
        let all = [Bool](repeating: true, count: grid.elementCount)
        let solver = VoxelHexSolver(grid: grid, poissonsRatio: 0.3, inMesh: all, loads: loads)
        let parametrization = DensityParametrization(dims: SIMD3(nelx, nely, 1), spacing: SIMD3(1, 1, 1), designable: all,
                                                     passiveSolid: [Bool](repeating: false, count: all.count), chain: .free(projection: .none), filterRadius: 1.5)
        var options = DensityOptimizationOptions(volumeFraction: 0.5, filterRadius: 1.5)
        options.maxIterations = 200
        let result = DensityOptimizer.run(parametrization: parametrization, evaluator: VoxelComplianceEvaluator(solver: solver, youngsModulus: 1, tolerance: 1e-9),
                                          inMesh: all, options: options)
        var agree = 0
        for x in 0..<nelx { for y in 0..<nely {
            let mine = result.densities[y * nelx + x] > 0.5
            let ref = reference.xPhys[x * nely + (nely - 1 - y)] > 0.5
            if mine == ref { agree += 1 }
        } }
        let fraction = Double(agree) / Double(nelx * nely)
        XCTAssertGreaterThanOrEqual(fraction, 0.9, "layout agreement")
        let c = result.history.last!.compliance
        XCTAssertLessThanOrEqual(abs(c - reference.compliance) / reference.compliance, 0.1, "c = \(c), top88 \(reference.compliance)")
    }

    // MARK: Adjoint sensitivities

    /// Every design chain (filter, Heaviside, overhang, accessibility, band chains) gives the finite-difference gradient. Tolerance 1e-5 relative.
    func testDesignChainGradientsMatchFiniteDifferences() {
        let dims = SIMD3(7, 5, 6)
        let n = dims.x * dims.y * dims.z
        var designable = [Bool](repeating: true, count: n)
        var passive = [Bool](repeating: false, count: n)
        passive[3] = true; designable[3] = false; designable[80] = false
        let cell = SIMD3<Double>(1, 1, 1)
        var generator = SplitMix64(seed: 3)
        func random() -> Double { Double(generator.next() % 10_000) / 10_000 }
        let weights = (0..<n).map { _ in 0.5 + random() }
        func check(_ name: String, _ chain: DesignChain, beta: Double) {
            let p = DensityParametrization(dims: dims, spacing: cell, designable: designable, passiveSolid: passive, chain: chain, filterRadius: 1.6)
            var x = p.initialVariables(volumeFraction: 0.5)
            for i in x.indices where p.upper[i] > p.lower[i] { x[i] = 0.05 + 0.9 * random() }
            func objective(_ x: [Double]) -> Double {
                let r = p.densities(x, beta: beta)
                return (0..<n).reduce(0) { $0 + weights[$1] * r[$1] * r[$1] }
            }
            let r = p.densities(x, beta: beta)
            let g = p.gradient(x, beta: beta, (0..<n).map { 2 * weights[$0] * r[$0] })
            var worst = 0.0, scale = 0.0
            for i in x.indices where p.upper[i] > p.lower[i] {
                var plus = x, minus = x
                plus[i] += 1e-6; minus[i] -= 1e-6
                let fd = (objective(plus) - objective(minus)) / 2e-6
                worst = max(worst, abs(fd - g[i])); scale = max(scale, abs(fd))
            }
            XCTAssertLessThanOrEqual(worst / scale, 1e-5, name)
        }
        check("filter + Heaviside", .free(projection: .none), beta: 4)
        check("overhang 45° +Z", .free(projection: .overhang(OverhangFilter(dims: dims, cell: cell, buildDirection: .plusZ, overhangAngleDegrees: 45, fixedSolid: passive))), beta: 2)
        check("overhang 30° −Y", .free(projection: .overhang(OverhangFilter(dims: dims, cell: cell, buildDirection: .minusY, overhangAngleDegrees: 30, fixedSolid: passive))), beta: 2)
        check("accessibility", .free(projection: .accessibility(AccessibilityFilter(dims: dims, directions: AccessibilityFilter.directions(mainAxis: .plusZ, approach: .hemisphere, coneHalfAngleDegrees: 60)))), beta: 2)
        for strategy in MillingPocketStrategy.allCases {
            let bands = MillingBandLayout(dims: dims, cell: cell, toolAxis: .minusX, strategy: strategy, floorMillimetres: 2, depthStepMillimetres: 2)
            check("bands \(strategy)", .bands(bands), beta: 3)
        }
    }

    // MARK: Manufacturing filters

    private func randomVariables(_ p: DensityParametrization, seed: UInt64) -> [Double] {
        var generator = SplitMix64(seed: seed)
        var x = p.initialVariables(volumeFraction: 0.5)
        for i in x.indices where p.upper[i] > p.lower[i] { x[i] = Double(generator.next() % 1000) / 1000 }
        return x
    }

    /// Extrusion (through pockets): the density field is constant along the tool axis in every column. Exact.
    func testExtrusionFilterGivesAnExtrudableField() {
        let dims = SIMD3(9, 7, 6)
        let n = dims.x * dims.y * dims.z
        let all = [Bool](repeating: true, count: n)
        for axis in GridAxisDirection.allCases {
            let bands = MillingBandLayout(dims: dims, cell: SIMD3(1, 1, 1), toolAxis: axis, strategy: .throughPockets, floorMillimetres: 0, depthStepMillimetres: 1)
            let p = DensityParametrization(dims: dims, spacing: SIMD3(1, 1, 1), designable: all, passiveSolid: [Bool](repeating: false, count: n), chain: .bands(bands), filterRadius: 2)
            let rho = p.densities(randomVariables(p, seed: 11), beta: 4)
            let layout = bands.layout
            for v in 0..<layout.columnDims.y {
                for u in 0..<layout.columnDims.x {
                    let first = rho[layout.element(layer: 0, u: u, v: v)]
                    for layer in 1..<layout.layerCount {
                        XCTAssertEqual(rho[layout.element(layer: layer, u: u, v: v)], first, "\(axis) column (\(u), \(v))")
                    }
                }
            }
        }
    }

    /// Casting chain (pockets with floor, stepped pockets): density never increases towards the tool, so no void lies below material. Exact.
    func testCastingChainHasNoUndercuts() {
        let dims = SIMD3(6, 5, 12)
        let n = dims.x * dims.y * dims.z
        let all = [Bool](repeating: true, count: n)
        for strategy in [MillingPocketStrategy.pocketsWithFloor, .steppedPockets] {
            for axis in [GridAxisDirection.plusZ, .minusZ] {
                let bands = MillingBandLayout(dims: dims, cell: SIMD3(1, 1, 1), toolAxis: axis, strategy: strategy, floorMillimetres: 2, depthStepMillimetres: 3)
                let p = DensityParametrization(dims: dims, spacing: SIMD3(1, 1, 1), designable: all, passiveSolid: [Bool](repeating: false, count: n), chain: .bands(bands), filterRadius: 1.5)
                let rho = p.densities(randomVariables(p, seed: 5), beta: 2)
                let layout = bands.layout
                for v in 0..<layout.columnDims.y {
                    for u in 0..<layout.columnDims.x {
                        for layer in 1..<layout.layerCount {
                            XCTAssertLessThanOrEqual(rho[layout.element(layer: layer, u: u, v: v)], rho[layout.element(layer: layer - 1, u: u, v: v)] + 1e-12)
                        }
                        // Floor layers stay solid.
                        XCTAssertEqual(rho[layout.element(layer: 0, u: u, v: v)], 1)
                    }
                }
                // Binary result is reachable along the tool axis.
                let solid = rho.map { $0 >= 0.5 }
                XCTAssertTrue(AccessibilityFilter(dims: dims, directions: [axis.vector]).inaccessibleVoids(solid, consider: all).isEmpty)
            }
        }
    }

    /// Overhang stencil follows the angle on cubic cells: 45° → 5 supports (one-cell steps along the axes), 30° → 9, 60° → 1.
    func testOverhangStencilFollowsTheSelfSupportingAngle() {
        let dims = SIMD3(4, 4, 4)
        let none = [Bool](repeating: false, count: 64)
        XCTAssertEqual(OverhangFilter(dims: dims, cell: SIMD3(1, 1, 1), buildDirection: .plusZ, overhangAngleDegrees: 45, fixedSolid: none).stencil.count, 5)
        XCTAssertEqual(OverhangFilter(dims: dims, cell: SIMD3(1, 1, 1), buildDirection: .plusZ, overhangAngleDegrees: 30, fixedSolid: none).stencil.count, 9)
        XCTAssertEqual(OverhangFilter(dims: dims, cell: SIMD3(1, 1, 1), buildDirection: .plusZ, overhangAngleDegrees: 60, fixedSolid: none).stencil.count, 1)
    }

    /// Overhang filter: a floating block is not printable (ξ → 0), a block on the plate is; after the printability sweep no element violates the angle. Exact.
    func testOverhangFilterLeavesNoElementBeyondTheAngle() {
        let dims = SIMD3(10, 8, 9)
        let n = dims.x * dims.y * dims.z
        let none = [Bool](repeating: false, count: n)
        for direction in GridAxisDirection.allCases {
            let filter = OverhangFilter(dims: dims, cell: SIMD3(1, 1, 1), buildDirection: direction, overhangAngleDegrees: 45, fixedSolid: none)
            let layout = filter.layout
            // A block resting on the plate and a block floating three layers above it.
            var rho = [Double](repeating: 0, count: n)
            for layer in 0..<3 { for v in 0..<3 { for u in 0..<3 { rho[layout.element(layer: layer, u: u, v: v)] = 1 } } }
            for layer in 6..<8 { for v in 4..<6 { for u in 5..<7 { rho[layout.element(layer: layer, u: u, v: v)] = 1 } } }
            let printed = filter.apply(rho)
            XCTAssertGreaterThan(printed[layout.element(layer: 2, u: 1, v: 1)], 0.95, "\(direction)")
            XCTAssertLessThan(printed[layout.element(layer: 7, u: 5, v: 4)], 0.05, "\(direction)")

            var generator = SplitMix64(seed: UInt64(17 + 3 * direction.axis + (direction.sign > 0 ? 1 : 0)))
            let random = (0..<n).map { _ in generator.next() % 3 != 0 }
            let swept = filter.printableSweep(random)
            XCTAssertTrue(filter.unsupportedElements(swept).isEmpty, "\(direction)")
            XCTAssertFalse(filter.unsupportedElements(random).isEmpty)
        }
    }

    /// Accessibility on known geometry: a closed cavity is never reachable; a vertical hole is reachable from +Z; a side tunnel
    /// off its bottom needs a horizontal tool direction. Exact voxel counts.
    func testAccessibilityOnKnownGeometry() {
        let dims = SIMD3(10, 10, 10)
        func index(_ x: Int, _ y: Int, _ z: Int) -> Int { (z * 10 + y) * 10 + x }
        var solid = [Bool](repeating: true, count: 1000)
        // Closed cavity 2 × 2 × 2.
        for z in 2..<4 { for y in 2..<4 { for x in 2..<4 { solid[index(x, y, z)] = false } } }
        // Blind hole 2 × 2 from the top down to z = 5.
        for z in 5..<10 { for y in 6..<8 { for x in 6..<8 { solid[index(x, y, z)] = false } } }
        // Tunnel at z = 5, y 6..<8, from the hole towards +X face (x 8..<10, open at x = 9 side).
        for x in 8..<10 { for y in 6..<8 { solid[index(x, y, 5)] = false } }
        let all = [Bool](repeating: true, count: 1000)
        let vertical = AccessibilityFilter(dims: dims, directions: AccessibilityFilter.directions(mainAxis: .plusZ, approach: .cone, coneHalfAngleDegrees: 0))
        XCTAssertEqual(vertical.directions, [SIMD3(0, 0, 1)])
        let hiddenVertical = Set(vertical.inaccessibleVoids(solid, consider: all))
        XCTAssertEqual(hiddenVertical.count, 8 + 4, "cavity + tunnel")
        XCTAssertTrue(hiddenVertical.contains(index(9, 6, 5)))
        let hemisphere = AccessibilityFilter(dims: dims, directions: AccessibilityFilter.directions(mainAxis: .plusZ, approach: .hemisphere, coneHalfAngleDegrees: 0))
        XCTAssertEqual(hemisphere.directions.count, 17)
        let hiddenHemisphere = Set(hemisphere.inaccessibleVoids(solid, consider: all))
        XCTAssertEqual(hiddenHemisphere.count, 8, "only the closed cavity")
        XCTAssertTrue(hiddenHemisphere.contains(index(2, 2, 2)))
    }

    /// Minimum cutter radius: opening the void with the cutter disk rounds every inside corner, fills slots narrower than the cutter, and is idempotent (no corner left that the cutter cannot reach). Exact.
    func testMinimumToolRadiusOpening() {
        let dims = SIMD3(30, 20, 1)
        let disk = VoxelMorphology.ball(radius: 3, cell: SIMD3(1, 1, 1), dims: dims)
        var void = [Bool](repeating: false, count: 600)
        func index(_ x: Int, _ y: Int) -> Int { y * 30 + x }
        for y in 4..<16 { for x in 4..<16 { void[index(x, y)] = true } }      // 12 × 12 pocket
        for y in 4..<16 { for x in 20..<22 { void[index(x, y)] = true } }     // 2-wide slot, cutter Ø 6
        let opened = VoxelMorphology.open(void, dims: dims, offsets: disk, outside: false)
        XCTAssertTrue(zip(opened, void).allSatisfy { !$0 || $1 }, "opening only removes void")
        XCTAssertEqual(VoxelMorphology.open(opened, dims: dims, offsets: disk, outside: false), opened, "idempotent")
        for corner in [index(4, 4), index(15, 4), index(4, 15), index(15, 15)] { XCTAssertFalse(opened[corner], "corner filled") }
        XCTAssertTrue(opened[index(10, 4)], "straight wall stays")
        XCTAssertTrue(opened[index(10, 10)])
        XCTAssertFalse((4..<16).contains { y in opened[index(20, y)] || opened[index(21, y)] }, "slot narrower than the cutter is filled")
    }

    /// Escape holes: a part with a large closed cavity leaves the SLM rules with no trapped powder. Exact.
    func testSLMPostProcessDrainsEveryCavity() throws {
        let size = SIMD3<Double>(24, 24, 24)
        var settings = GenerativeDesignSettings()
        settings.process = .laserPowderBed
        settings.escapeHoleDiameterMillimetres = 2
        let domain = try GenerativeDesignDomain.build(input: GenerativeTestBox.cantilever(size: size, cell: 2), settings: settings)
        // Box cavity with a pyramid roof that narrows one cell per layer (self-supporting at 45°).
        var densities = [Double](repeating: 1, count: domain.grid.elementCount)
        for e in densities.indices {
            let x = e % 12, y = (e / 12) % 12, z = e / 144
            let half: Double = z >= 2 && z <= 5 ? 3 : (z == 6 ? 2 : (z == 7 ? 1 : 0))
            if abs(Double(x) - 5.5) < half, abs(Double(y) - 5.5) < half { densities[e] = 0 }
        }
        XCTAssertFalse(VoxelMorphology.enclosedVoids(densities.map { $0 > 0.5 }, dims: domain.dims).isEmpty)
        let overhang = OverhangFilter(dims: domain.dims, cell: domain.cellMillimetres, buildDirection: .plusZ, overhangAngleDegrees: 45, fixedSolid: domain.passiveSolid)
        let post = GenerativeDesignPostProcess.laserPowderBed(domain: domain, densities: densities, settings: settings, overhang: overhang)
        XCTAssertTrue(VoxelMorphology.enclosedVoids(post.solid, dims: domain.dims).isEmpty)
        let powder = try XCTUnwrap(post.checks.first { $0.id == "powder" })
        XCTAssertTrue(powder.passed, powder.detail)
        XCTAssertTrue(post.checks.first { $0.id == "overhang" }?.passed ?? false)
        // The cavity was drained, not filled.
        XCTAssertGreaterThan(post.solid.filter { !$0 }.count, 100)
    }

    // MARK: Settings

    func testSettingsRoundTrip() throws {
        var settings = GenerativeDesignSettings()
        settings.process = .milling5Axis
        settings.keepOutBoxes = [GenerativeKeepOutBox(name: "Bolt", minMillimetres: [1, 2, 3], maxMillimetres: [4, 5, 6])]
        settings.pocketStrategy = .steppedPockets
        settings.latticeInfill = true
        let data = try JSONEncoder().encode(settings)
        XCTAssertEqual(try JSONDecoder().decode(GenerativeDesignSettings.self, from: data), settings)
        // Older/partial projects fall back to defaults.
        XCTAssertEqual(try JSONDecoder().decode(GenerativeDesignSettings.self, from: Data("{}".utf8)), GenerativeDesignSettings())
    }
}

/// Deterministic generator for reproducible test fields.
struct SplitMix64: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
