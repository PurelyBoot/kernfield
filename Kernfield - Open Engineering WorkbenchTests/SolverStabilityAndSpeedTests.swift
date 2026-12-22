//
//  SolverStabilityAndSpeedTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//
//  Generated OpenFOAM/CalculiX inputs that make runs converge faster and
//  survive bad starts: SIMPLEC with a potential-flow start and a robust
//  fallback, capped linear-solver iterations, cell-based MPI rank count and
//  CalculiX per-phase threads.
//

import XCTest
@testable import Kernfield___Open_Engineering_Workbench

final class SolverStabilityAndSpeedTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("KernfieldSolverSpeed-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func makeCase(_ solver: SolverType) throws -> URL {
        let stl = root.appendingPathComponent("body.stl")
        try """
        solid body
          facet normal 0 0 1
            outer loop
              vertex 0 0 0
              vertex 1 0 0
              vertex 0 1 0
            endloop
          endfacet
        endsolid body
        """.write(to: stl, atomically: true, encoding: .utf8)
        var settings = CFDAnalysisSettings.standard.asSimulationSettings()
        settings.solver = solver
        settings.turbulenceModel = solver == .icoFoam ? "Laminar" : "kOmegaSST"
        settings.simulationEndTime = 100
        settings.writeInterval = 10
        return try CaseBuilder().createCase(
            caseName: solver.rawValue, macOpenFOAMPath: root.path,
            stlPath: stl.path, settings: settings,
            domain: ComputationalDomain(minX: -2, maxX: 3, minY: -2, maxY: 3, minZ: -2, maxZ: 3)
        )
    }

    private func read(_ folder: URL, _ path: String) throws -> String {
        try String(contentsOf: folder.appendingPathComponent(path), encoding: .utf8)
    }

    // MARK: - CFD case files

    func testSteadyCaseUsesSIMPLECWithPotentialStartAndRobustFallback() throws {
        let folder = try makeCase(.simpleFoam)
        let solution = try read(folder, "system/fvSolution")
        XCTAssertTrue(solution.contains("consistent yes;"), solution)
        XCTAssertTrue(solution.contains("nNonOrthogonalCorrectors 0;"), solution)
        XCTAssertTrue(solution.contains("equations { U 0.8; k 0.7; omega 0.7; epsilon 0.7; nuTilda 0.7; }"), solution)
        XCTAssertFalse(solution.contains("fields { p"), "SIMPLEC needs no pressure under-relaxation")
        XCTAssertTrue(solution.contains("\npotentialFlow\n"), "the solver script runs potentialFoam only when this dictionary exists")
        XCTAssertTrue(solution.contains("    Phi\n"), "potentialFoam looks up a solver for Phi")
        XCTAssertTrue(solution.contains("p 1e-3;"), solution)
        XCTAssertTrue(solution.contains("maxIter         \(CaseBuilder.pressureMaxIterations);"))
        XCTAssertTrue(solution.contains("maxIter         \(CaseBuilder.transportMaxIterations);"))
        XCTAssertFalse(solution.contains("maxIter         1000"))

        let robust = try read(folder, "system/\(CaseBuilder.robustFvSolutionFileName)")
        XCTAssertTrue(robust.contains("consistent no;"))
        XCTAssertTrue(robust.contains("fields { p 0.2; }"))
        XCTAssertTrue(robust.contains("equations { U 0.3; k 0.3; omega 0.3; epsilon 0.3; nuTilda 0.3; }"))
        XCTAssertTrue(robust.contains("nNonOrthogonalCorrectors 1;"))
        XCTAssertFalse(robust.contains("potentialFlow"), "the fallback starts from the uniform field, as before")
        XCTAssertTrue(robust.contains("maxIter         \(CaseBuilder.pressureMaxIterations);"))

        let schemes = try read(folder, "system/fvSchemes")
        XCTAssertTrue(schemes.contains("default         Gauss linear limited corrected 0.33;"), schemes)
        XCTAssertTrue(schemes.contains("grad(U)         cellLimited Gauss linear 1;"))
        XCTAssertTrue(schemes.contains("grad(omega)     cellLimited Gauss linear 1;"))
        XCTAssertTrue(schemes.contains("div(phi,U)      bounded Gauss linearUpwind grad(U);"), schemes)
        XCTAssertTrue(schemes.contains("div(phi,k)      bounded Gauss upwind;"), "turbulence stays first order")
        let robustSchemes = try read(folder, "system/\(CaseBuilder.robustFvSchemesFileName)")
        XCTAssertTrue(robustSchemes.contains("div(phi,U)      bounded Gauss upwind;"), robustSchemes)

        let convergence = try read(folder, "system/\(CaseBuilder.forceConvergenceFileName)")
        XCTAssertTrue(convergence.contains("window \(CaseBuilder.forceConvergenceWindow)\n"))
        XCTAssertTrue(convergence.contains("minIterations \(CaseBuilder.forceConvergenceMinIterations)\n"))
        XCTAssertTrue(convergence.contains("tolerance 0.005\n"))
    }

    func testTransientCasesHaveNoPotentialStartButARobustFallbackAndCappedFinalSolves() throws {
        for solver in [SolverType.pimpleFoam, .icoFoam] {
            let folder = try makeCase(solver)
            let solution = try read(folder, "system/fvSolution")
            XCTAssertFalse(solution.contains("potentialFlow"), solver.rawValue)
            XCTAssertFalse(solution.contains("Phi"), solver.rawValue)
            XCTAssertFalse(FileManager.default.fileExists(
                atPath: folder.appendingPathComponent("system/\(CaseBuilder.forceConvergenceFileName)").path),
                "transient forces oscillate; no settled-force stop")
            let robust = try read(folder, "system/\(CaseBuilder.robustFvSolutionFileName)")
            XCTAssertTrue(robust.contains(solver == .pimpleFoam ? "nOuterCorrectors 3;" : "nCorrectors 3;"), robust)
            XCTAssertTrue(robust.contains("nNonOrthogonalCorrectors 2;"))
            XCTAssertTrue(try read(folder, "system/\(CaseBuilder.robustFvSchemesFileName)").contains("div(phi,U)       Gauss upwind;"))
            XCTAssertTrue(try read(folder, "system/fvSchemes").contains("div(phi,U)       Gauss upwind;"),
                          "transient U stays first order")
            XCTAssertTrue(solution.range(
                of: #"pFinal\s*\{\s*solver\s+GAMG;\s*tolerance\s+1e-6;\s*relTol\s+0;\s*smoother\s+GaussSeidel;\s*maxIter\s+200;"#,
                options: .regularExpression) != nil, solution)
            let schemes = try read(folder, "system/fvSchemes")
            XCTAssertTrue(schemes.contains("limited corrected 0.5;"))
            XCTAssertTrue(schemes.contains("grad(U)         cellLimited Gauss linear 1;"))
        }
    }

    // MARK: - Divergence fallback

    private func makeDivergedCase(withFallback: Bool, log: String) throws -> URL {
        let folder = root.appendingPathComponent("diverged-\(UUID().uuidString)")
        let fm = FileManager.default
        for dir in ["system", "0", "10", "20", "processor0/0", "postProcessing/forceCoeffs1/0"] {
            try fm.createDirectory(at: folder.appendingPathComponent(dir), withIntermediateDirectories: true)
        }
        try "fast".write(to: folder.appendingPathComponent("system/fvSolution"), atomically: true, encoding: .utf8)
        if withFallback {
            try "robust".write(to: folder.appendingPathComponent("system/\(CaseBuilder.robustFvSolutionFileName)"),
                               atomically: true, encoding: .utf8)
        }
        try "uniform".write(to: folder.appendingPathComponent("0/U"), atomically: true, encoding: .utf8)
        try log.write(to: folder.appendingPathComponent("log.simpleFoam"), atomically: true, encoding: .utf8)
        return folder
    }

    private let nanLog = """
    Time = 1s
    GAMG:  Solving for p, Initial residual = 1, Final residual = nan, No Iterations 200
    """

    func testDivergedSteadyRunSwapsInRobustSettingsOnceAndClearsResults() throws {
        let folder = try makeDivergedCase(withFallback: true, log: nanLog)
        let fm = FileManager.default
        XCTAssertTrue(OpenFOAMSolverPipeline.prepareRobustRestart(casePath: folder.path, solver: "simpleFoam"))
        XCTAssertEqual(try read(folder, "system/fvSolution"), "robust")
        XCTAssertEqual(try read(folder, "system/fvSolution.kernfield-fast"), "fast")
        XCTAssertFalse(fm.fileExists(atPath: folder.appendingPathComponent("system/\(CaseBuilder.robustFvSolutionFileName)").path))
        for removed in ["10", "20", "processor0", "postProcessing/forceCoeffs1", "log.simpleFoam"] {
            XCTAssertFalse(fm.fileExists(atPath: folder.appendingPathComponent(removed).path), removed)
        }
        XCTAssertEqual(try read(folder, "0/U"), "uniform", "initial fields stay")
        XCTAssertEqual(try read(folder, "log.simpleFoam.diverged"), nanLog)

        // The fallback is consumed: a second divergence is reported, not retried.
        try nanLog.write(to: folder.appendingPathComponent("log.simpleFoam"), atomically: true, encoding: .utf8)
        XCTAssertFalse(OpenFOAMSolverPipeline.prepareRobustRestart(casePath: folder.path, solver: "simpleFoam"))
    }

    func testDivergedTransientRunHalvesCourantAndSwapsSchemes() throws {
        let folder = try makeDivergedCase(withFallback: true, log: "Courant Number mean: 0.1 max: nan\n")
        try "log".write(to: folder.appendingPathComponent("log.pimpleFoam"), atomically: true, encoding: .utf8)
        try "Courant Number mean: 0.1 max: nan\n".write(to: folder.appendingPathComponent("log.pimpleFoam"), atomically: true, encoding: .utf8)
        try "fast schemes".write(to: folder.appendingPathComponent("system/fvSchemes"), atomically: true, encoding: .utf8)
        try "robust schemes".write(to: folder.appendingPathComponent("system/\(CaseBuilder.robustFvSchemesFileName)"),
                                   atomically: true, encoding: .utf8)
        try "adjustTimeStep  yes;\nmaxCo           1;\nmaxDeltaT       1e-05;\n"
            .write(to: folder.appendingPathComponent("system/controlDict"), atomically: true, encoding: .utf8)
        let frames = folder.appendingPathComponent(OpenFOAMVortexPipeline.outputDirectory)
        try FileManager.default.createDirectory(at: frames, withIntermediateDirectories: true)

        XCTAssertTrue(OpenFOAMSolverPipeline.prepareRobustRestart(casePath: folder.path, solver: "pimpleFoam"))
        XCTAssertEqual(try read(folder, "system/fvSchemes"), "robust schemes")
        XCTAssertEqual(try read(folder, "system/fvSchemes.kernfield-fast"), "fast schemes")
        XCTAssertTrue(try read(folder, "system/controlDict").contains("maxCo           0.5;"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: frames.path))
    }

    func testHalvedMaxCourantOnlyTouchesMaxCo() {
        XCTAssertNil(OpenFOAMSolverPipeline.halvedMaxCourant(inControlDict: "stopAt endTime;\n"))
        XCTAssertEqual(OpenFOAMSolverPipeline.halvedMaxCourant(inControlDict: "maxCo           0.8;\nmaxDeltaT 1;"),
                       "maxCo           0.4;\nmaxDeltaT 1;")
    }

    func testNoRestartWithoutDivergenceOrWithoutFallback() throws {
        let healthy = try makeDivergedCase(withFallback: true, log: "Time = 1s\nGAMG:  Solving for p, Initial residual = 1, Final residual = 0.01, No Iterations 4\n")
        XCTAssertFalse(OpenFOAMSolverPipeline.prepareRobustRestart(casePath: healthy.path, solver: "simpleFoam"))
        XCTAssertEqual(try read(healthy, "system/fvSolution"), "fast")
        XCTAssertTrue(FileManager.default.fileExists(atPath: healthy.appendingPathComponent("10").path))

        let boxChannel = try makeDivergedCase(withFallback: false, log: nanLog)
        XCTAssertFalse(OpenFOAMSolverPipeline.prepareRobustRestart(casePath: boxChannel.path, solver: "simpleFoam"))
        XCTAssertEqual(try read(boxChannel, "system/fvSolution"), "fast")
    }

    // MARK: - Solver script

    private func solverCommand(continuing: Bool) -> String {
        OpenFOAMSolverPipeline.remoteSolverCommand(
            bootstrap: "source /opt/openfoam13/etc/bashrc",
            solver: "simpleFoam",
            remoteCase: "/home/ubuntu/Kernfield-mac/case",
            logFileName: "log.simpleFoam",
            pidFileName: ".kernfield.simpleFoam.pid",
            continuing: continuing
        )
    }

    func testFreshRunInitialisesWithPotentialFoamAndRestoresUniformField() {
        let command = solverCommand(continuing: false)
        XCTAssertTrue(command.contains("grep -q '^potentialFlow' system/fvSolution"))
        XCTAssertTrue(command.contains("mpirun -np \"$ranks\" potentialFoam -parallel"))
        XCTAssertTrue(command.contains("cp -p 0/U 0/U.kernfield-uniform; potentialFoam"))
        XCTAssertTrue(command.contains("mv -f 0/U.kernfield-uniform 0/U; rm -f 0/phi 0/Phi;"))
        // potentialFoam runs after decomposition and before the solver.
        let decompose = command.range(of: "decomposePar -time 0 -force >")!.lowerBound
        let potential = command.range(of: "potentialFoam -parallel")!.lowerBound
        let solve = command.range(of: "stdbuf -oL -eL simpleFoam -parallel")!.lowerBound
        XCTAssertLessThan(decompose, potential)
        XCTAssertLessThan(potential, solve)
    }

    func testContinuedRunKeepsItsFieldsWithoutPotentialFoam() {
        XCTAssertFalse(solverCommand(continuing: true).contains("potentialFoam"))
    }

    func testRanksAreCappedByMeshCells() {
        let command = solverCommand(continuing: false)
        XCTAssertTrue(command.contains("log.checkMesh"))
        XCTAssertTrue(command.contains("kf_cells / \(OpenFOAMSolverPipeline.minimumCellsPerRank)"))
        XCTAssertEqual(OpenFOAMSolverPipeline.recommendedParallelRanks(availableCores: 12, cells: 50_000), 2)
        XCTAssertEqual(OpenFOAMSolverPipeline.recommendedParallelRanks(availableCores: 12, cells: 10_000), 1)
        XCTAssertEqual(OpenFOAMSolverPipeline.recommendedParallelRanks(availableCores: 12, cells: 472_466), 10)
        XCTAssertEqual(OpenFOAMSolverPipeline.recommendedParallelRanks(availableCores: 12, cells: nil), 10)
    }

    // MARK: - Settled-force stop

    private func forceFile(_ values: [(Double, Double)]) -> String {
        var text = "# Force coefficients\n# magUInf     : 1.000000e+01\n# Time        \tCm            \tCd            \tCl            \tCl(f)         \tCl(r)\n"
        for (index, value) in values.enumerated() {
            text += "\(index + 1)            \t1.0e-01\t\(value.0)\t\(value.1)\t0\t0\n"
        }
        return text
    }

    /// Runs the watcher's awk program on a force file (exit 0 = settled).
    private func awkSettled(_ text: String, window: Int = 100, minIterations: Int = 200, tolerance: Double = 0.005) throws -> Bool {
        let file = root.appendingPathComponent("forceCoeffs-\(UUID().uuidString).dat")
        try text.write(to: file, atomically: true, encoding: .utf8)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/awk")
        process.arguments = ["-v", "w=\(window)", "-v", "n=\(minIterations)", "-v", "tol=\(tolerance)",
                             OpenFOAMSolverPipeline.forceConvergenceAwk, file.path]
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus == 0
    }

    func testForceConvergenceCriterion() throws {
        // Decaying oscillation: settled once the last 100 iterations stay in ±0.25 %.
        let settled = (0..<400).map { i -> (Double, Double) in
            let decay = exp(-Double(i) / 30)
            return (0.35 + 0.2 * decay * sin(Double(i)), -0.08 + 0.1 * decay * cos(Double(i)))
        }
        XCTAssertTrue(try awkSettled(forceFile(settled)))
        XCTAssertFalse(try awkSettled(forceFile(Array(settled.prefix(150)))), "fewer than minIterations rows")
        let drifting = (0..<400).map { i in (0.35 + 0.0005 * Double(i), -0.08) }
        XCTAssertFalse(try awkSettled(forceFile(drifting)), "Cd still drifting")
        let liftOscillates = (0..<400).map { i in (0.35, 0.05 * sin(Double(i) / 3)) }
        XCTAssertFalse(try awkSettled(forceFile(liftOscillates)), "Cl must settle too")
        XCTAssertFalse(try awkSettled("# no header\n1 2 3\n"))
    }

    /// The body forces settle long before the flow through a radiator does
    /// (reference case cfd.radiator: 9.2 instead of 8 m/s when stopped early).
    func testMonitoredValuesHoldTheRunOpen() throws {
        func settled(_ rows: [String]) throws -> Bool {
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("monitor-\(UUID().uuidString).dat")
            defer { try? FileManager.default.removeItem(at: file) }
            try ("# Time\tvolAverage(U)\n" + rows.joined(separator: "\n") + "\n").write(to: file, atomically: true, encoding: .utf8)
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/awk")
            process.arguments = ["-v", "w=100", "-v", "tol=0.005", OpenFOAMSolverPipeline.monitorConvergenceAwk, file.path]
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus == 0
        }
        let times = Array(stride(from: 0, through: 400, by: 10))
        XCTAssertTrue(try settled(times.map { "\($0) (\(8 + 2 * exp(-Double($0) / 40)) 1e-6 -1e-6)" }))
        XCTAssertFalse(try settled(times.map { "\($0) (\(8 + 2 * exp(-Double($0) / 490)) 1e-6 -1e-6)" }), "core flow still falling")
        XCTAssertFalse(try settled(["0 (8 0 0)", "50 (8 0 0)"]), "shorter than the window")
        XCTAssertTrue(try settled(times.map { "\($0) 0.0" }), "fixed outlet pressure")
        let command = solverCommand(continuing: false)
        XCTAssertTrue(command.contains("postProcessing/coreFlow_*/*/*.dat"))
        XCTAssertFalse(OpenFOAMSolverPipeline.monitorConvergenceAwk.contains("'"), "the program is passed in single quotes")
    }

    func testWatcherRunsOnlyForFreshRunsAndRestoresStopAt() {
        let fresh = solverCommand(continuing: false)
        XCTAssertTrue(fresh.contains("system/\(CaseBuilder.forceConvergenceFileName)"))
        XCTAssertTrue(fresh.contains("stopAt          writeNow;"))
        XCTAssertTrue(fresh.contains("s/^stopAt[[:space:]]*writeNow;/stopAt          endTime;/"))
        let start = fresh.range(of: "kf_watch=''")!.lowerBound
        let solve = fresh.range(of: "stdbuf -oL -eL simpleFoam")!.lowerBound
        let stop = fresh.range(of: "kill \"$kf_watch\"")!.lowerBound
        XCTAssertLessThan(start, solve)
        XCTAssertLessThan(solve, stop)
        XCTAssertFalse(solverCommand(continuing: true).contains("kf_watch"))
    }

    func testSettledIterationIsReadFromTheConvergenceLog() throws {
        let folder = root.appendingPathComponent("settled")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        XCTAssertNil(OpenFOAMSolverPipeline.settledIteration(casePath: folder.path))
        try "Kernfield: Cd and Cl settled within 0.005 over the last 100 iterations at iteration 412; stopping.\n"
            .write(to: folder.appendingPathComponent(OpenFOAMSolverPipeline.convergenceLogFileName), atomically: true, encoding: .utf8)
        XCTAssertEqual(OpenFOAMSolverPipeline.settledIteration(casePath: folder.path), 412)
    }

    func testContinuedParallelRunReusesAMatchingDecomposition() {
        let continued = solverCommand(continuing: true)
        XCTAssertTrue(continued.contains("decomposePar -fields -latestTime"))
        XCTAssertTrue(continued.contains("processor0/constant/polyMesh/owner -nt constant/polyMesh/owner"))
        XCTAssertTrue(continued.contains("|| decomposePar -latestTime -force"), "falls back to a full decomposition")
        XCTAssertFalse(solverCommand(continuing: false).contains("-fields"))
    }

    // MARK: - Mesh cleanup

    func testMeshCleanupKeepsTheFlowRegionAndRenumbers() {
        let command = OpenFOAMMeshPipeline.remoteMeshStepCommand(
            bootstrap: "source /opt/openfoam13/etc/bashrc",
            tool: OpenFOAMMeshPipeline.cleanupStepLabel,
            command: OpenFOAMMeshPipeline.meshCleanupCommand,
            remoteCase: "/home/ubuntu/Kernfield-mac/case",
            logFileName: "log.meshCleanup"
        )
        XCTAssertFalse(command.contains("command -v meshCleanup"), "not a binary")
        XCTAssertTrue(command.contains("source regionToCell; insidePoints ((%s))"))
        XCTAssertTrue(command.contains("locationInMesh"))
        XCTAssertTrue(command.contains("subsetMesh -cellSet kernfieldFluid"))
        XCTAssertTrue(command.contains("renumberMesh -noFunctionObjects"))
        XCTAssertTrue(command.contains("\"$kf_kept\" -lt \"$kf_total\""), "subset only when cells are actually removed")
        XCTAssertTrue(command.contains(">'log.meshCleanup' 2>&1"))
    }

    // MARK: - CalculiX

    func testCalculiXCommandSetsThreadsForEveryPhase() {
        let command = CalculiXSolverPipeline.remoteSolverCommand(
            remoteCase: "/home/ubuntu/Kernfield-mac/case_fem",
            jobName: "job",
            logFileName: "log.ccx",
            pidFileName: ".kernfield.ccx.pid",
            solverThreads: 6
        )
        for variable in ["NUMBER_OF_CPUS", "CCX_NPROC_STIFFNESS", "CCX_NPROC_RESULTS", "CCX_NPROC_EQUATION_SOLVER"] {
            XCTAssertTrue(command.contains("\(variable)=\"$requested_threads\""), variable)
        }
        // Thread variables are exported before ccx starts.
        let export = command.range(of: "CCX_NPROC_STIFFNESS")!.lowerBound
        let start = command.range(of: "stdbuf -oL -eL ccx")!.lowerBound
        XCTAssertLessThan(export, start)
        // PaStiX/PARDISO only when ccx links them, and only for direct steps.
        XCTAssertTrue(command.contains("grep -qi pastix"))
        XCTAssertTrue(command.contains("s/^\\*STATIC[[:space:]]*$/*STATIC, SOLVER=$kf_direct/"))
        XCTAssertLessThan(command.range(of: "kf_direct=PASTIX")!.lowerBound, start)
        XCTAssertLessThan(command.range(of: "OpenMP thread(s)")!.lowerBound, command.range(of: "kf_direct=PASTIX")!.lowerBound,
                          "the log is started before the solver note is appended")
        // Multithreaded SPOOLES gives wrong results on arm64; the override has
        // to come after the general export and before the start.
        let single = command.range(of: "export CCX_NPROC_EQUATION_SOLVER=1;")!.lowerBound
        XCTAssertTrue(command.contains("aarch64|arm64)"))
        XCTAssertLessThan(export, single)
        XCTAssertLessThan(single, start)
    }

    /// Real CalculiX 2.x result (Kernfield VM, 17 Dec 2026): steel cantilever
    /// 100 × 10 × 10 mm, 20 × 2 × 2 C3D8I bricks, 100 N tip load. Beam theory
    /// gives 0.1905 mm; C3D8 on the same mesh gave 0.1668 mm (−12 %).
    func testIncompatibleModeCantileverMatchesBeamTheoryAndReadsBack() throws {
        let frd = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/CalculiX/cantilever-c3d8i.frd")
        let results = try CalculiXResultsReader().readNodalResults(from: frd)
        XCTAssertEqual(results.nodes.count, 189, "no internal incompatible-mode nodes in the output")
        let force = 100.0, length = 0.1, youngsModulus = 210e9
        let secondMoment: Double = 0.01 * pow(0.01, 3) / 12
        let beamTheory: Double = force * pow(length, 3) / (3 * youngsModulus * secondMoment)
        let tip = results.nodes.map { -$0.displacement.z }.max() ?? 0
        XCTAssertEqual(tip, beamTheory, accuracy: 0.01 * beamTheory)
    }

    private func brickMesh(nodes: Int, elements: Int) -> CalculiXMeshData {
        CalculiXMeshData(
            nodes: (1...nodes).map { .init(id: $0, x: Double($0), y: 0, z: 0) },
            elements: (1...elements).map { .init(id: $0, nodeIDs: Array(1...8)) },
            elementType: "C3D8"
        )
    }

    func testDirectSolverLimitFollowsVMMemory() {
        XCTAssertEqual(CalculiXInpWriter.directSolverEquationLimit(memoryGiB: nil), 750_000)
        XCTAssertEqual(CalculiXInpWriter.directSolverEquationLimit(memoryGiB: 24), 750_000)
        XCTAssertEqual(CalculiXInpWriter.directSolverEquationLimit(memoryGiB: 8), 250_000)
        XCTAssertEqual(CalculiXInpWriter.staticStepKeyword(nodeCount: 100_000, memoryGiB: 8), "*STATIC, SOLVER=ITERATIVE SCALING")
        XCTAssertEqual(CalculiXInpWriter.staticStepKeyword(nodeCount: 400_000, memoryGiB: 64), "*STATIC")
    }

    func testIncompatibleModeBricksWhileTheyFitTheDirectSolver() {
        let small = brickMesh(nodes: 2_000, elements: 1_500)
        XCTAssertEqual(CalculiXInpWriter.solveElementType(for: small, memoryGiB: 24), "C3D8I")
        XCTAssertEqual(CalculiXInpWriter.equationCount(elementType: "C3D8I", mesh: small), 3 * 2_000 + 9 * 1_500)
        XCTAssertEqual(CalculiXInpWriter.solveElementType(for: small, memoryGiB: 24, incompatibleModes: false), "C3D8")
        // 60k nodes / 50k elements = 630k equations: C3D8I on 24 GiB, not on 8 GiB.
        let medium = brickMesh(nodes: 60_000, elements: 50_000)
        XCTAssertEqual(CalculiXInpWriter.solveElementType(for: medium, memoryGiB: 24), "C3D8I")
        XCTAssertEqual(CalculiXInpWriter.solveElementType(for: medium, memoryGiB: 8), "C3D8")
        var tets = small
        tets.elementType = "C3D4"
        XCTAssertEqual(CalculiXInpWriter.solveElementType(for: tets, memoryGiB: 24), "C3D4")

        let deck = CalculiXInpWriter.inpContents(
            mesh: small, material: FEMReferenceProblem.material,
            gravityMagnitude: 9.81, fixedSets: [(name: "Nfix", nodeIDs: [1], restraint: .fixed)], memoryGiB: 24)
        XCTAssertTrue(deck.contains("*ELEMENT, TYPE=C3D8I, ELSET=Eall"))
        XCTAssertTrue(deck.contains("\n*STATIC\n"))
    }
}
