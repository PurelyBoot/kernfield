//
//  FEMLiveSolverTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//
//  STEP → Gmsh → CalculiX in the real compute environment against closed
//  solutions. Needs the Multipass VM and runs only when asked for:
//  TEST_RUNNER_KERNFIELD_LIVE_FEM=<Mac mount path> xcodebuild test …
//

import simd
import XCTest
@testable import Kernfield___Open_Engineering_Workbench

@MainActor
final class FEMLiveSolverTests: XCTestCase {
    private struct Part {
        var settings: ComputeSettings
        var backend: MultipassComputeBackend
        var step: URL
        var stl: URL
        var mesh: STLMesh
    }

    private struct Solved {
        var results: FEMNodalResults
        var couplings: FEMCouplingResults
        var parts: FEMMeshAssembly
        var caseURL: URL
    }

    private let steel = FEMReferenceProblem.material

    /// Builds the part with Gmsh's OpenCASCADE kernel in the VM.
    private func part(_ name: String, _ geo: String) async throws -> Part {
        guard let mount = ProcessInfo.processInfo.environment["KERNFIELD_LIVE_FEM"] else { throw XCTSkip("KERNFIELD_LIVE_FEM is not set") }
        // Own defaults suite: the app's settings stay untouched.
        let settings = ComputeSettings(defaults: try XCTUnwrap(UserDefaults(suiteName: "KernfieldLiveFEM")))
        settings.provider = .multipass
        settings.macPath = mount
        settings.remotePath = ProcessInfo.processInfo.environment["KERNFIELD_LIVE_REMOTE"] ?? "/home/ubuntu/Kernfield-mac"
        let backend = MultipassComputeBackend(settings: settings)
        await backend.refreshStatus()
        let folder = URL(fileURLWithPath: mount).appendingPathComponent("kflive/\(name)")
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try ("SetFactory(\"OpenCASCADE\");\n" + geo + "\nMesh.MeshSizeFromCurvature = 60;\nMesh.Binary = 0;\n")
            .write(to: folder.appendingPathComponent("part.geo"), atomically: true, encoding: .utf8)
        let remote = settings.remotePath + "/kflive/\(name)"
        let result = try await backend.exec("cd '\(remote)' && gmsh part.geo -0 -o part.step >log 2>&1 && gmsh part.geo -2 -o part.stl >>log 2>&1", workingDirectory: nil)
        XCTAssertTrue(result.succeeded, result.standardOutput)
        let stl = folder.appendingPathComponent("part.stl")
        return Part(settings: settings, backend: backend, step: folder.appendingPathComponent("part.step"), stl: stl,
                    mesh: try STLAnalyzer().parseSTL(at: stl.path))
    }

    /// Triangles by centre and normal, as if picked.
    private func pick(_ part: Part, _ test: (SIMD3<Double>, SIMD3<Double>) -> Bool) throws -> FEMFaceRegion {
        let indices = (0..<part.mesh.triangleCount).filter { t in
            let v = STLFaceClusterer.triangleVertices(mesh: part.mesh, triangle: t)
            let a = SIMD3(v.0.0, v.0.1, v.0.2), b = SIMD3(v.1.0, v.1.1, v.1.2), c = SIMD3(v.2.0, v.2.1, v.2.2)
            return test((a + b + c) / 3, simd_normalize(simd_cross(b - a, c - a)))
        }
        return try XCTUnwrap(STLFaceClusterer.region(from: part.mesh, triangleIndices: indices), "nothing picked")
    }

    private func base(size: Double) -> FEMAnalysisSettings {
        var s = FEMAnalysisSettings.standard
        s.meshMethod = .tetrahedral
        s.elementOrder = .second
        s.elementSizeMillimetres = size
        s.gravityMagnitude = 0
        s.autoFixMinZ = false
        return s
    }

    private func solve(_ name: String, _ part: Part, _ settings: FEMAnalysisSettings, material: EngineeringMaterial? = nil,
                       usesSTL: Bool = false) async throws -> Solved {
        let material = material ?? steel
        let adapter = CalculiXSolverAdapter(compute: part.backend, computeSettings: part.settings)
        let url = try adapter.prepareCase(caseName: "kflive_\(name)", stlPath: part.stl.path, settings: settings, material: material, boundingBox: nil)
        try await adapter.mesh(casePath: url.path, material: material, settings: settings, sourceSTLPath: part.stl.path,
                               tetSource: usesSTL ? nil : FEMTetGeometrySource(stepPath: part.step.path, unitScale: 1)) { _, _ in }
        try await adapter.runSolver(casePath: url.path) { _, _ in }
        let results = try adapter.loadNodalResults(casePath: url.path)
        print("[live] \(name): \(results.nodes.count) nodes, peak \((results.maxVonMises ?? 0) / 1e6) MPa")
        return Solved(results: results, couplings: FEMCouplingResults.load(casePath: url.path, results: results) ?? .init(),
                      parts: try XCTUnwrap(FEMMeshAssembly.load(casePath: url.path)), caseURL: url)
    }

    private func expect(_ label: String, _ value: Double, _ expected: Double, _ tolerance: Double, line: UInt = #line) {
        print(String(format: "[live] %@: %.6g (expected %.6g, %+.2f %%)", label, value, expected, (value / expected - 1) * 100))
        XCTAssertEqual(value, expected, accuracy: abs(expected) * tolerance, label, line: line)
    }

    private func radius(_ p: SIMD3<Double>) -> Double { (p.x * p.x + p.y * p.y).squareRoot() }

    /// Every step of a deck with several load cases must equal the case solved alone.
    func testLoadCasesInOneRunMatchSingleRuns() async throws {
        let part = try await part("cases", "Box(1)={0,0,0, 40,40,60};")
        let bottom = try pick(part) { _, n in n.z < -0.9 }, side = try pick(part) { _, n in n.x < -0.9 }, top = try pick(part) { _, n in n.z > 0.9 }
        for method in [FEMMeshMethod.tetrahedral, .voxel] {
            var s = base(size: method == .voxel ? 5 : 10)
            s.meshMethod = method
            if method == .voxel { s.elementOrder = .first }
            func add(_ name: String, _ support: FEMFaceRegion, loads: [FEMSurfaceLoad], gravity: Double = 0, torque: Double = 0, speed: Double = 0) {
                var item = FEMLoadCase(name: name, gravityMagnitude: gravity, autoFixMinZ: false, surfaceSupports: [FEMSurfaceSupport(region: support)])
                item.surfaceLoads = loads
                if torque != 0 { item.surfaceMoments = [FEMSurfaceMoment(region: top, magnitudeNewtonMetres: torque)] }
                if speed != 0 { item.rotation = FEMRotationLoad(revolutionsPerMinute: speed) }
                s.loadCases.append(item)
            }
            add("Down and gravity", bottom, loads: [FEMSurfaceLoad(region: top, direction: .minusZ, magnitude: 5000)], gravity: 9.81)
            add("Sideways", bottom, loads: [FEMSurfaceLoad(region: top, direction: .plusX, magnitude: 2000)])
            add("Torque and speed", bottom, loads: [], torque: 30, speed: 20_000)
            // The conforming mesh keeps one set of supports per run.
            if method == .voxel { add("Held at the side", side, loads: [FEMSurfaceLoad(region: top, direction: .plusY, magnitude: 800)]) }
            add("Back at the bottom", bottom, loads: [FEMSurfaceLoad(region: top, direction: .minusY, magnitude: 900)])
            s.apply(s.loadCases[0])

            // Gmsh numbers its nodes differently in every run, so all decks share one mesh.
            let adapter = CalculiXSolverAdapter(compute: part.backend, computeSettings: part.settings)
            let url = try adapter.prepareCase(caseName: "kflive_cases", stlPath: part.stl.path, settings: s, material: steel, boundingBox: nil)
            try await adapter.mesh(casePath: url.path, material: steel, settings: s, sourceSTLPath: part.stl.path,
                                   tetSource: FEMTetGeometrySource(stepPath: part.step.path, unitScale: 1)) { _, _ in }
            try await adapter.runSolver(casePath: url.path) { _, _ in }
            let together = CalculiXResultsReader().loadAll(casePath: url.path)
            XCTAssertEqual(together.cases.count, s.loadCases.count)
            for (index, item) in s.loadCases.enumerated() where index < together.cases.count {
                var alone = s.applying(item)
                alone.loadCases = []
                alone.activeLoadCaseID = nil
                _ = try CalculiXInpWriter().writeJob(casePath: url.path, material: steel, settings: alone, stlPath: part.stl.path)
                try await adapter.runSolver(casePath: url.path) { _, _ in }
                let single = try CalculiXResultsReader().readNodalResults(casePath: url.path)
                let joint = together.cases[index].results
                XCTAssertEqual(joint.nodes.count, single.nodes.count)
                let largest = single.maxDisplacementMagnitude, peak = single.maxVonMises ?? 0
                let du = zip(joint.nodes, single.nodes).map { simd_length($0.displacement - $1.displacement) }.max() ?? .infinity
                let ds = zip(joint.nodes, single.nodes).map { abs(($0.vonMises ?? 0) - ($1.vonMises ?? 0)) }.max() ?? .infinity
                print(String(format: "[live] %@ %@: peak %.5g MPa, difference u %.2e, stress %.2e of the maximum", method.rawValue, item.name, peak / 1e6, du / largest, ds / peak))
                XCTAssertGreaterThan(largest, 0)
                XCTAssertLessThan(du, 1e-3 * largest, item.name)
                XCTAssertLessThan(ds, 1e-3 * peak, item.name)
            }
        }
    }

    // MARK: Cases

    private let disc = "Cylinder(1)={0,0,0, 0,0,10, 100}; Cylinder(2)={0,0,0, 0,0,10, 20}; BooleanDifference{Volume{1};Delete;}{Volume{2};Delete;}"

    /// Rotating disc held only by a bearing in its bore.
    func testRotatingDiscOnBearing() async throws {
        let part = try await part("disc", disc)
        var s = base(size: 8)
        var bearing = FEMBearing(name: "Bore", region: try pick(part) { p, n in abs(n.z) < 0.1 && self.radius(p) < 25 })
        bearing.resistsTilting = true
        bearing.locksRotation = true
        s.bearings = [bearing]
        s.rotation = FEMRotationLoad(revolutionsPerMinute: 10_000)
        let bore = s.bearings[0].region
        s.tetMesh.refinements = [FEMMeshRefinement(name: "Bore", region: bore, sizeMillimetres: 3, transitionMillimetres: 15)]
        let solved = try await solve("disc", part, s)
        let w = 10_000 * 2 * Double.pi / 60, nu = 0.3, a = 0.02, b = 0.1, rho = 7850.0
        func hoop(_ r: Double) -> Double {
            let k: Double = rho * w * w * (3 + nu) / 8
            return k * (a * a + b * b + a * a * b * b / (r * r) - (1 + 3 * nu) / (3 + nu) * r * r)
        }
        let path = FEMStressPath.samples(solved.results, points: [SIMD3(20.2, 0, 5), SIMD3(99, 0, 5)], count: 80)
        XCTAssertTrue(path.allSatisfy { $0.stress != nil })
        expect("hoop near bore", try XCTUnwrap(path.first?.stress?.yy), hoop(0.0202), 0.03)
        expect("hoop at r = 60", try XCTUnwrap(path.min { abs($0.position.x - 60) < abs($1.position.x - 60) }?.stress?.yy), hoop(0.06), 0.02)
        XCTAssertLessThan(try XCTUnwrap(solved.couplings.bearings.first).radialForce, 50)
        let estimate = try XCTUnwrap(FEMErrorEstimate.estimate(.init(results: solved.results, material: steel, targetPercent: 0.1, maximumNodes: 100_000,
                                                                      minimumSizeMillimetres: 0.5, maximumSizeMillimetres: 8)))
        print("[live] disc error estimate \(estimate.relativeErrorPercent) %, next \(estimate.predictedNodes) nodes")
        XCTAssertLessThan(estimate.relativeErrorPercent, 10)
        // Size field round trip: the next mesh follows the estimate.
        var adapted = s
        adapted.tetMesh.refinements = []
        let mesh = try CalculiXInpWriter.parseMSH2(at: solved.caseURL.appendingPathComponent(CalculiXVoxelMesher.meshFileName))
        try GmshTetMesh.sizeField(mesh: mesh, sizesMillimetres: estimate.nodalSizesMillimetres)
            .write(to: solved.caseURL.appendingPathComponent(GmshTetMesh.sizeFieldFileName), atomically: true, encoding: .utf8)
        try await CalculiXSolverAdapter(compute: part.backend, computeSettings: part.settings)
            .mesh(casePath: solved.caseURL.path, material: steel, settings: adapted, sourceSTLPath: part.stl.path, usesSizeField: true) { _, _ in }
        let next = try CalculiXInpWriter.parseMSH2(at: solved.caseURL.appendingPathComponent(CalculiXVoxelMesher.meshFileName))
        print("[live] adapted mesh: \(mesh.nodes.count) → \(next.nodes.count) nodes, predicted \(estimate.predictedNodes)")
        XCTAssertNotEqual(next.nodes.count, mesh.nodes.count)
        XCTAssertLessThan(abs(log(Double(next.nodes.count) / Double(estimate.predictedNodes))), log(2.5))
    }

    /// Hub on hollow shaft, 40 µm interference: Lamé. The friction in the joint,
    /// which Lamé leaves out, lowers the hoop stress of the hub by about 2 %.
    func testPressFit() async throws { try await pressFit("press") }
    /// Turned seam and swapped part order: the result must not depend on the mesh.
    func testPressFitTurnedSeam() async throws { try await pressFit("pressturned", hubFirst: true, seam: 0.63) }
    /// Shaft longer than the hub; Lamé holds only roughly there.
    func testPressFitLongShaft() async throws { try await pressFit("presslong", shaftLength: 30, tolerance: 0.2) }

    private func pressFit(_ name: String, hubFirst: Bool = false, seam: Double = 0, shaftLength: Double = 20, tolerance: Double = 0.05) async throws {
        let shaft = "Cylinder(1)={0,0,0, 0,0,\(shaftLength), 20}; Cylinder(2)={0,0,0, 0,0,\(shaftLength), 10}; BooleanDifference(\(hubFirst ? 6 : 5))={Volume{1};Delete;}{Volume{2};Delete;};"
        let hub = "Cylinder(3)={0,0,0, 0,0,20, 40}; Cylinder(4)={0,0,0, 0,0,20, 20}; BooleanDifference(\(hubFirst ? 5 : 6))={Volume{3};Delete;}{Volume{4};Delete;}; Rotate{{0,0,1},{0,0,0},\(seam)}{Volume{\(hubFirst ? 5 : 6)};}"
        let part = try await part(name, hubFirst ? hub + "\n" + shaft : shaft + "\n" + hub)
        var s = base(size: 5)
        s.contact.isEnabled = true
        s.contact.pairs = [FEMContactPairSetting(bodyA: 1, bodyB: 2, kind: .frictional, friction: 0.12, interferenceMillimetres: 0.04)]
        s.surfaceSupports = [FEMSurfaceSupport(name: "Plane", region: try pick(part) { p, n in n.z < -0.9 && p.z < 0.01 }, restraint: .fixedNormal)]
        var bearing = FEMBearing(name: "Bore", region: try pick(part) { p, n in abs(n.z) < 0.1 && self.radius(p) < 11 }, kind: .floating)
        bearing.locksRotation = true
        s.bearings = [bearing]
        let solved = try await solve(name, part, s)
        XCTAssertEqual(solved.parts.bodies.count, 2)
        XCTAssertEqual(solved.parts.contacts.count, 1)
        // u_hub + u_shaft = U/2 at r = 20 mm, plane stress, same material.
        let e = 210e9, nu = 0.3, r = 0.02
        let outer = (pow(0.04, 2) + r * r) / (pow(0.04, 2) - r * r) + nu
        let inner = (r * r + pow(0.01, 2)) / (r * r - pow(0.01, 2)) - nu
        let p = 20e-6 / (r / e * (outer + inner))
        let contact = try XCTUnwrap(solved.couplings.contacts.first)
        expect("contact force", contact.normalForce, p * 2 * .pi * r * 0.02, tolerance)
        let path = FEMStressPath.samples(solved.results, points: [SIMD3(39.8, 0, 10), SIMD3(39.9, 0, 10)], count: 2)
        expect("hub outer hoop", try XCTUnwrap(path.first?.stress?.yy), 2 * p * r * r / (0.0016 - r * r), tolerance)
    }

    /// Two plates, one M8 with 10 kN, then 2 kN lifting force.
    func testBoltPreload() async throws {
        let part = try await part("bolt", """
        Box(1)={-20,-20,0, 40,40,12}; Cylinder(2)={0,0,0, 0,0,12, 3.4}; BooleanDifference(5)={Volume{1};Delete;}{Volume{2};Delete;};
        Box(3)={-20,-20,12, 40,40,12}; Cylinder(4)={0,0,12, 0,0,12, 4.5}; BooleanDifference(6)={Volume{3};Delete;}{Volume{4};Delete;};
        """)
        var s = base(size: 5)
        s.contact.isEnabled = true
        s.surfaceSupports = [FEMSurfaceSupport(name: "Base", region: try pick(part) { p, n in n.z < -0.9 && p.z < 0.01 }, restraint: .fixed)]
        let top = try pick(part) { p, n in n.z > 0.9 && p.z > 23.9 }
        s.bolts = [FEMBolt(name: "M8", headRegion: top, threadRegion: try pick(part) { p, n in abs(n.z) < 0.1 && self.radius(p) < 4 && p.z < 12 })]
        s.surfaceLoads = [FEMSurfaceLoad(name: "Lift", region: top, direction: .plusZ, magnitudeKind: .forceNewtons, magnitude: 2000)]
        let solved = try await solve("bolt", part, s)
        let bolt = try XCTUnwrap(solved.couplings.bolts.first)
        expect("tightened", bolt.assemblyForce, 10_000, 0.001)
        print("[live] bolt under load: \(bolt.workingForce)")
        XCTAssertGreaterThan(bolt.additionalForce, 20)
        XCTAssertLessThan(bolt.additionalForce, 1000)
        let contact = try XCTUnwrap(solved.couplings.contacts.first)
        expect("clamping force = bolt − load", contact.normalForce, bolt.workingForce - 2000, 0.05)
        XCTAssertEqual(try XCTUnwrap(solved.results.loadFraction), 1, accuracy: 1e-6)
    }

    /// Stepped shaft on a fixed and a floating bearing: reactions from statics.
    func testShaftOnBearings() async throws {
        let part = try await part("shaft", """
        Cylinder(1)={0,0,0, 20,0,0, 15}; Cylinder(2)={20,0,0, 260,0,0, 20}; Cylinder(3)={280,0,0, 20,0,0, 15};
        BooleanUnion{Volume{1};Delete;}{Volume{2,3};Delete;}
        """)
        var s = base(size: 8)
        func seat(_ low: Double, _ high: Double) throws -> FEMFaceRegion { try pick(part) { p, n in abs(n.x) < 0.1 && p.x > low && p.x < high } }
        var left = FEMBearing(name: "A", region: try seat(0, 20))
        left.locksRotation = true
        s.bearings = [left, FEMBearing(name: "B", region: try seat(280, 300), kind: .floating)]
        let end = try pick(part) { p, n in n.x > 0.9 && p.x > 299 }
        s.surfaceLoads = [FEMSurfaceLoad(name: "Radial", region: end, direction: .minusZ, magnitudeKind: .forceNewtons, magnitude: 1000),
                          FEMSurfaceLoad(name: "Thrust", region: end, direction: .plusX, magnitudeKind: .forceNewtons, magnitude: 300)]
        let solved = try await solve("shaft", part, s)
        XCTAssertEqual(solved.couplings.bearings.count, 2)
        expect("bearing A", solved.couplings.bearings[0].radialForce, 1000 * 10.0 / 280, 0.03)
        expect("bearing B", solved.couplings.bearings[1].radialForce, 1000 * 290.0 / 280, 0.01)
        expect("thrust", abs(solved.couplings.bearings[0].axial), 300, 0.01)
    }

    /// Bar between two fixed planes, heated to 300 °C with Eurocode factors: σ = −E(T)·α·ΔT.
    func testTemperatureDependentMaterial() async throws {
        let part = try await part("bar", "Box(1)={0,0,0, 60,20,20};")
        var s = base(size: 8)
        s.surfaceSupports = try [(0, 0.0), (0, 60.0), (1, 0.0), (2, 0.0)].map { axis, value in
            FEMSurfaceSupport(name: "Plane \(axis) \(value)", region: try pick(part) { p, _ in abs(p[axis] - value) < 1e-3 }, restraint: .fixedNormal)
        }
        s.temperature.isEnabled = true
        s.temperature.operatingCelsius = 300
        var material = steel
        material.thermalExpansionPerK = 12e-6
        let solved = try await solve("bar", part, s, material: material)
        expect("blocked expansion", try XCTUnwrap(solved.results.maxVonMises), 0.8 * 210e9 * 12e-6 * 280, 0.005)
    }

    /// Faceted STL only: surfaces are rebuilt from the triangles.
    func testCantileverFromSTL() async throws {
        let part = try await part("beam", "Box(1)={0,-10,-10, 200,20,20};")
        var s = base(size: 8)
        s.surfaceSupports = [FEMSurfaceSupport(name: "Clamp", region: try pick(part) { p, _ in p.x < 0.01 }, restraint: .fixed)]
        s.surfaceLoads = [FEMSurfaceLoad(name: "End", region: try pick(part) { p, _ in p.x > 199.9 }, direction: .minusZ, magnitudeKind: .forceNewtons, magnitude: 1000)]
        let solved = try await solve("beam", part, s, usesSTL: true)
        let expected = try XCTUnwrap(FEMReferenceProblem.all.first { $0.id == "fem.cantilever.deflection" }).expected
        let tip = solved.results.nodes.filter { abs($0.position.x - 0.2) < 1e-6 }.map { -$0.displacement.z * 1000 }
        expect("tip deflection", tip.reduce(0, +) / Double(tip.count), expected, 0.01)
    }

    /// Two bonded halves vibrate like one bar.
    func testBondedAssemblyModal() async throws {
        let part = try await part("bonded", "Box(1)={0,-10,-5, 200,20,10}; Box(2)={200,-10,-5, 200,20,10};")
        var s = base(size: 7)
        s.contact.isEnabled = true
        s.contact.defaultKind = .bonded
        s.analysisKind = .modal
        s.modalModeCount = 3
        s.surfaceSupports = [FEMSurfaceSupport(name: "Clamp", region: try pick(part) { p, n in p.x < 0.01 && n.x < -0.9 }, restraint: .fixed)]
        let solved = try await solve("bonded", part, s)
        let modal = try FEMModalResults.read(casePath: solved.caseURL.path, rigidBodyCutoffHz: nil)
        let expected = try XCTUnwrap(FEMReferenceProblem.all.first { $0.id == "fem.modal.cantilever1" }).expected
        expect("first frequency", try XCTUnwrap(modal.modes.first).frequencyHz, expected, 0.02)
    }
}
