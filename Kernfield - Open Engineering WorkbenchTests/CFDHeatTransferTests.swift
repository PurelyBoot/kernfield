//
//  CFDHeatTransferTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//

import XCTest
import simd
@testable import Kernfield___Open_Engineering_Workbench

final class CFDHeatTransferTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("KernfieldHeat-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: folder) }

    private typealias Triangle = STLIntegrity.Triangle

    private func box(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> [Triangle] { CFDZoneWriter.boxTriangles(min: a, max: b) }

    private func air(_ settings: CFDHeatSettings = .init()) -> CFDHeatFluid {
        CFDHeatFluid(kind: .air, temperatureCelsius: 20, density: 1.2, viscosity: 1.8e-5, settings: settings)
    }

    private func writer(_ settings: CFDHeatSettings = .init(), model: CFDTurbulenceModel = .kOmegaSST, pose: CFDBodyPose? = nil) -> CFDHeatCaseWriter {
        CFDHeatCaseWriter(settings: settings, fluid: air(settings), turbulenceModel: model, pose: pose)
    }

    // MARK: Body

    /// Square tube along X: 20 mm outside, 10 mm inside, 100 mm long.
    private func tube() -> (walls: [Triangle], caps: [(opening: CFDInternalFlowCaseRecord.Opening, triangles: [Triangle])]) {
        func quad(_ a: SIMD3<Double>, _ b: SIMD3<Double>, _ c: SIMD3<Double>, _ d: SIMD3<Double>) -> [Triangle] { [(a, b, c), (a, c, d)] }
        func ring(_ x: Double, _ r: Double) -> [SIMD3<Double>] { [SIMD3(x, -r, -r), SIMD3(x, r, -r), SIMD3(x, r, r), SIMD3(x, -r, r)] }
        let (o0, o1, i0, i1) = (ring(0, 10), ring(100, 10), ring(0, 5), ring(100, 5))
        var walls: [Triangle] = []
        for k in 0..<4 {
            let n = (k + 1) % 4
            walls += quad(o0[k], o1[k], o1[n], o0[n]).map { ($0.0, $0.2, $0.1) }
            walls += quad(i0[k], i1[k], i1[n], i0[n])
            walls += quad(o0[k], o0[n], i0[n], i0[k]).map { ($0.0, $0.2, $0.1) }
            walls += quad(o1[k], o1[n], i1[n], i1[k])
        }
        func opening(_ patch: String, _ inward: Double) -> CFDInternalFlowCaseRecord.Opening {
            .init(patch: patch, name: patch, role: inward > 0 ? .inlet : .outlet, value: 0, areaSquareMillimetres: 100, perimeterMillimetres: 40,
                  centre: .zero, inward: SIMD3(inward, 0, 0), seeds: [])
        }
        let caps = [(opening("opening1", 1), quad(i0[0], i0[1], i0[2], i0[3])), (opening("opening2", -1), quad(i1[0], i1[1], i1[2], i1[3]))]
        return (walls, caps)
    }

    func testDuctWallIsSplitAtTheRimsOfItsOpenings() {
        let (walls, caps) = tube()
        XCTAssertEqual(STLIntegrity.check(walls).openEdges, 0)
        let split = CFDHeatBody.splitDuct(walls: walls, caps: caps)
        XCTAssertEqual(split.wet.count, 8)
        XCTAssertEqual(split.dry.count, walls.count - 8)
        for t in split.wet { for p in [t.0, t.1, t.2] { XCTAssertEqual(max(abs(p.y), abs(p.z)), 5) } }
    }

    func testEveryPieceOfMaterialGetsAPointInside() {
        // A hollow box (cavity turned inside out) and a thin plate next to it.
        let cavity = box(SIMD3(10, 10, 10), SIMD3(90, 90, 90)).map { ($0.0, $0.2, $0.1) }
        let points = CFDHeatBody.insidePoints(of: box(.zero, SIMD3(100, 100, 100)) + cavity + box(SIMD3(200, 0, 0), SIMD3(300, 100, 2)))
        XCTAssertEqual(points.count, 2)
        guard points.count == 2 else { return }
        XCTAssertTrue((0..<3).contains { points[0][$0] < 10 || points[0][$0] > 90 }, "inside the wall, not in the cavity: \(points[0])")
        XCTAssertTrue(points[0].min() > 0 && points[0].max() < 100)
        XCTAssertTrue(points[1].x > 200 && points[1].x < 300 && points[1].z > 0 && points[1].z < 2, "\(points[1])")
    }

    func testWrongNormalsAreTurnedOutwards() {
        // Every other triangle reversed; cavity and a core inside the cavity.
        let mixed = (box(.zero, SIMD3(100, 100, 100)) + box(SIMD3(10, 10, 10), SIMD3(90, 90, 90)) + box(SIMD3(40, 40, 40), SIMD3(60, 60, 60)))
            .enumerated().map { $0.offset % 2 == 0 ? $0.element : ($0.element.0, $0.element.2, $0.element.1) }
        let fixed = CFDHeatBody.oriented(mixed)
        let volume = fixed.reduce(0.0) { $0 + simd_dot($1.0, simd_cross($1.1, $1.2)) / 6 }
        XCTAssertEqual(volume, 1e6 - 512_000 + 8_000, accuracy: 1e-3)
        XCTAssertEqual(CFDHeatBody.insidePoints(of: fixed).count, 2)
    }

    func testBodyNeedsAClosedSurface() throws {
        let stl = folder.appendingPathComponent("open.stl")
        try STLIntegrity.writeASCII(Array(box(.zero, SIMD3(10, 10, 10)).dropLast()), name: "vehicle", to: stl)
        XCTAssertThrowsError(try CFDHeatBody.make(stl: stl, openings: nil, bounds: nil))
        try STLIntegrity.writeASCII(box(.zero, SIMD3(100, 100, 4)), name: "vehicle", to: stl)
        let body = try CFDHeatBody.make(stl: stl, openings: nil, bounds: nil)
        XCTAssertEqual(body.volume, 40_000, accuracy: 1e-6)
        XCTAssertEqual(body.automaticCellSize, body.thickness / 4, accuracy: 1e-9)
    }

    // MARK: Case files

    private let boundary = """
    FoamFile { format ascii; class polyBoundaryMesh; }
    3
    (
        xmin
        {
            type            patch;
            nFaces          12;
            startFace       100;
        }
        vehicle
        {
            type            wall;
            inGroups        List<word> 1(wall);
            nFaces          24;
            startFace       112;
        }
        vehicle_rotor1
        {
            type            wall;
            nFaces          8;
            startFace       136;
        }
        ymin
        {
            type            symmetryPlane;
            nFaces          9;
            startFace       144;
        }
    )
    """

    func testCommonWallsAreCoupledAndNothingElse() throws {
        let patches = CFDMeshPatch.parse(boundary)
        XCTAssertEqual(patches.map(\.name), ["xmin", "vehicle", "vehicle_rotor1", "ymin"])
        let solid = [CFDMeshPatch(name: "vehicle", type: "wall", faces: 5), CFDMeshPatch(name: "vehicle_rotor1", type: "wall", faces: 0)]
        XCTAssertEqual(CFDHeatCaseWriter.couplings(flow: patches, solid: solid), ["vehicle"])
        let text = CFDHeatCaseWriter.coupledBoundary(boundary, patches: ["vehicle"], neighbour: "solid")
        XCTAssertEqual(CFDMeshPatch.parse(text).map(\.type), ["patch", "mappedWall", "wall", "symmetryPlane"])
        XCTAssertTrue(text.contains("neighbourPatch vehicle;"))
        XCTAssertEqual(CFDMeshPatch.parse(text).map(\.faces), patches.map(\.faces))

        let field = writer().fluidTemperatureText(patches, coupled: ["vehicle"])
        XCTAssertTrue(field.contains("ymin { type symmetryPlane; }"))
        XCTAssertTrue(field.contains("xmin { type inletOutlet; inletValue uniform 293.15;"))
        XCTAssertTrue(field.contains("vehicle { type coupledTemperature;"))
        XCTAssertTrue(field.contains("vehicle_rotor1 { type zeroGradient; }"))
    }

    func testSourcesMaterialsAndOutsideReachTheCase() {
        var s = CFDHeatSettings()
        s.sources = [CFDHeatSource(name: "A", kind: .power, value: 30),
                     CFDHeatSource(name: "B", isWholeBody: false, minimum: .zero, maximum: SIMD3(10, 20, 30), kind: .temperature, value: 80)]
        s.materialBoxes = [CFDHeatMaterialBox(minimum: .zero, maximum: SIMD3(5, 5, 5), conductivity: 0.3)]
        s.outsideCoefficient = 8
        let w = writer(s)
        XCTAssertTrue(w.sourcesText(kind: .power).contains("source1 { type heatSource; cellZone all; Q 30; }"))
        XCTAssertFalse(w.sourcesText(kind: .power).contains("source2"))
        XCTAssertTrue(w.sourcesText(kind: .temperature).contains("cellZone source2; mode uniform; temperature constant 353.15;"))
        XCTAssertTrue(w.solidPropertiesText().contains("material1 0.3;"))
        XCTAssertTrue(w.zonesText().contains("i (0.01 0 0); j (0 0.02 0); k (0 0 0.03);"), w.zonesText())
        let outside = [CFDMeshPatch(name: "vehicle", type: "wall", faces: 1), CFDMeshPatch(name: "outside", type: "wall", faces: 1), CFDMeshPatch(name: "cut", type: "patch", faces: 1)]
        let field = w.solidTemperatureText(outside, coupled: ["vehicle"])
        XCTAssertTrue(field.contains("outside { type externalTemperature; h uniform 8; Ta constant 293.15;"))
        XCTAssertTrue(field.contains("cut { type zeroGradient; }"))
        XCTAssertNil(s.validationMessage)
        s.sources[1].maximum.x = 0
        XCTAssertNotNil(s.validationMessage)
    }

    func testHalfModelTakesHalfOfTheHeat() throws {
        let body = try body(), bounds = (low: SIMD3<Double>(-500, 50, -500), high: SIMD3<Double>(500, 500, 500))
        let sources = [CFDHeatSource(kind: .power, value: 10),
                       CFDHeatSource(isWholeBody: false, minimum: SIMD3(0, 60, 0), maximum: SIMD3(10, 70, 10), value: 10),
                       CFDHeatSource(isWholeBody: false, minimum: SIMD3(0, 40, 0), maximum: SIMD3(10, 60, 10), value: 10)]
        XCTAssertEqual(CFDHeatCaseWriter.shares(sources, body: body, bounds: bounds, isHalfModel: true), [0.5, 1, 0.5])
        XCTAssertEqual(CFDHeatCaseWriter.shares(sources, body: body, bounds: bounds, isHalfModel: false), [1, 1, 1])
        var s = CFDHeatSettings()
        s.sources = sources
        var w = writer(s)
        w.shares = [0.5, 1, 0.5]
        XCTAssertTrue(w.sourcesText(kind: .power).contains("source1 { type heatSource; cellZone all; Q 5; }"))
    }

    func testFilesOfTheMeshStepAreReplacedUnderANewName() throws {
        let url = folder.appendingPathComponent("heat"), body = try body(), w = writer()
        try w.writeMeshCase(at: url, body: body, bounds: nil)
        let control = try String(contentsOf: url.appendingPathComponent("system/controlDict"), encoding: .utf8)
        try FileManager.default.createDirectory(at: url.appendingPathComponent("constant/solid/polyMesh"), withIntermediateDirectories: true)
        try w.writeCoupledCase(at: url, flowBoundary: boundary, solidBoundary: boundary)
        XCTAssertEqual(try String(contentsOf: url.appendingPathComponent("system/controlDict"), encoding: .utf8), control)
        for file in CFDHeatCaseWriter.replacements {
            XCTAssertTrue(FileManager.default.fileExists(atPath: url.appendingPathComponent(file + ".coupled").path), file)
        }
        let command = OpenFOAMHeatPipeline.solveCommand(bootstrap: "true", remoteHeat: "/a", time: "1", density: 1, inflowKelvin: 293, usesWorkingCopy: false)
        XCTAssertTrue(command.contains("system/controlDict; do mv -f"))
        // A failing decomposition must not leave the watcher running.
        let watcher = try XCTUnwrap(command.range(of: "kf_watch=$!")), failure = try XCTUnwrap(command.range(of: "exit 5"))
        XCTAssertLessThan(failure.lowerBound, watcher.lowerBound)
    }

    func testBoxesTurnWithTheBody() {
        var s = CFDHeatSettings()
        s.sources = [CFDHeatSource(isWholeBody: false, minimum: .zero, maximum: SIMD3(10, 10, 10))]
        var pose = CFDBodyPose(flowDirection: .plusX, upDirection: .plusZ)
        pose.yawDegrees = 90
        pose.centre = .zero
        let text = writer(s, pose: pose).zonesText()
        XCTAssertFalse(text.contains("i (0.01 0 0)"), text)
    }

    func testFluidProperties() {
        XCTAssertEqual(air().conductivity, 0.0257, accuracy: 0.0004)
        XCTAssertEqual(air().prandtl, 0.71, accuracy: 0.02)
        let water = CFDHeatFluid(kind: .water, temperatureCelsius: 20, density: 998, viscosity: 1.002e-3, settings: .init())
        XCTAssertEqual(water.conductivity, 0.598, accuracy: 0.006)
        XCTAssertEqual(water.prandtl, 7.0, accuracy: 0.15)
    }

    func testOlderProjectsOpenWithDefaultHeatSettings() throws {
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(CFDAnalysisSettings.standard)) as? [String: Any])
        XCTAssertNotNil(json["heat"])
        json["heat"] = nil
        let old = try JSONDecoder().decode(CFDAnalysisSettings.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertEqual(old.heat.conductivity, CFDHeatSettings().conductivity)
        XCTAssertEqual(old.heat.sources.count, 1)
    }

    // MARK: Scripts

    private func run(_ arguments: [String]) throws -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: arguments[0])
        process.arguments = Array(arguments.dropFirst())
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
    }

    func testRemoteCommandsAreValidShell() throws {
        for working in [true, false] {
            for command in [OpenFOAMHeatPipeline.meshCommand(bootstrap: "true", remoteHeat: "/a b/heat", usesWorkingCopy: working),
                            OpenFOAMHeatPipeline.solveCommand(bootstrap: "true", remoteHeat: "/a b/heat", time: "200", density: 1.2, inflowKelvin: 293.15, usesWorkingCopy: working)] {
                XCTAssertEqual(try run(["/bin/bash", "-n", "-c", command]), 0, command)
            }
        }
    }

    func testRunEndsOnlyWhenTheTemperatureStandsStill() throws {
        func settles(_ value: (Int) -> Double, count: Int = 200) throws -> Bool {
            let file = folder.appendingPathComponent("series.dat")
            try ("# Time value\n" + (1...count).map { "\($0) \(value($0))" }.joined(separator: "\n") + "\n").write(to: file, atomically: true, encoding: .utf8)
            return try run(["/usr/bin/awk", "-v", "w=40", "-v", "tol=0.0005", "-v", "c=2", "-v", "base=293.15", OpenFOAMHeatPipeline.settledAwk, file.path]) == 0
        }
        XCTAssertTrue(try settles { _ in 320 })
        let two = folder.appendingPathComponent("two.dat")
        try (1...200).map { "\($0) 45 body\n\($0) 5 rotor" }.joined(separator: "\n").write(to: two, atomically: true, encoding: .utf8)
        XCTAssertEqual(try run(["/usr/bin/awk", "-v", "w=40", "-v", "tol=0.002", "-v", "c=2", "-v", "base=0", OpenFOAMHeatPipeline.settledAwk, two.path]), 0)
        XCTAssertTrue(try settles { 320 - 20 * exp(-Double($0) / 15) })
        XCTAssertFalse(try settles { 300 + 0.05 * Double($0) })
        XCTAssertFalse(try settles({ _ in 320 }, count: 60), "too early to tell")
    }

    // MARK: Result

    private func body() throws -> CFDHeatBody {
        let stl = folder.appendingPathComponent("b.stl")
        try STLIntegrity.writeASCII(box(.zero, SIMD3(100, 100, 100)), name: "vehicle", to: stl)
        return try CFDHeatBody.make(stl: stl, openings: nil, bounds: nil)
    }

    func testMeshThatLeaksOrLosesWallsIsRefused() throws {
        let body = try body()
        func check(_ volume: String, cut: Int = 0, extra: String = "", _ settings: CFDHeatSettings = .init()) throws -> Int {
            try OpenFOAMHeatPipeline.checkMesh(log: "\n    cells:            1234\n    cut                 \(cut)\n\(extra) Total volume = \(volume).  Cell volumes OK.",
                                               body: body, heat: settings)
        }
        XCTAssertEqual(try check("0.000995"), 1234)
        XCTAssertThrowsError(try check("0.0021"))
        XCTAssertThrowsError(try check("0.0006"))
        XCTAssertEqual(try check("0.0006", cut: 40), 1234)
        var s = CFDHeatSettings()
        s.sources[0].isWholeBody = false
        XCTAssertThrowsError(try check("0.000995", extra: "cellZoneSet source1 now size 0\n", s))
        XCTAssertEqual(try check("0.000995", extra: "cellZoneSet source1 now size 7\n", s), 1234)
    }

    func testResultIsReadAndBalanced() throws {
        let heat = folder.appendingPathComponent("heat")
        func write(_ path: String, _ text: String) throws {
            let url = heat.appendingPathComponent("postProcessing/\(path)")
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
        }
        let steady = (0...100).map { "\($0) 313.15" }.joined(separator: "\n")
        try write("solid/bodyMean/0/volFieldValue.dat", "# Time\n" + steady)
        try write("solid/bodyMax/0/volFieldValue.dat", "# Time\n0 300\n100 323.15\n")
        try write("fluid/heatToFluid/0/wallHeatFlux.dat", "# Time patch min max Q q\n50 vehicle 1 2 3 4\n100 vehicle 1 2 9.9 4\n")
        try write("solid/heatFromSolid/0/wallHeatFlux.dat", "# Time patch min max Q q\n100 vehicle 1 2 -10 4\n")
        try write("fluid/wallMean_vehicle/0/surfaceFieldValue.dat", "# Region type : patch vehicle\n# Faces  : 10\n# Area   : 5.0e-02\n# Time\n100 312.15\n")
        var s = CFDHeatSettings()
        s.sources[0].value = 10
        let metadata = CaseMetadata.from(settings: CFDAnalysisSettings.standard.asSimulationSettings(), caseName: "x", stlPath: nil)
        let r = try CFDHeatResult.read(heat: heat, settings: s, fluid: air(), metadata: metadata, flowTime: "200", couplings: ["vehicle"], bodyCells: 5)
        XCTAssertEqual(r.bodyMaximum, 50, accuracy: 1e-9)
        XCTAssertEqual(r.imbalance, 0.01, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(r.coefficient), 9.9 / (0.05 * 19), accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(r.resistance), 30 / 9.9, accuracy: 1e-9)
        XCTAssertTrue(r.isReliable)
        try r.save(heat: heat)
        let loaded = try XCTUnwrap(CFDHeatResult.load(casePath: folder.path))
        XCTAssertEqual(loaded.bodyMean, r.bodyMean)
        XCTAssertEqual(loaded.settings, s)

        // The Results module offers it next to the flow, also when asked for it directly.
        try FileManager.default.createDirectory(at: heat.appendingPathComponent("VTK/solid"), withIntermediateDirectories: true)
        let found = ResultsSource.find(roots: [], paths: [heat.path])
        XCTAssertEqual(found.map(\.kind), [.heat])
        XCTAssertEqual(found.first?.path, heat.standardizedFileURL.path)
    }

    func testDomainBoundsComeFromTheMeshLog() throws {
        let b = try XCTUnwrap(OpenFOAMHeatPipeline.domainBounds(log: "  Overall domain bounding box (-1.5 -1 0) (2.5 1 1.25)\n"))
        XCTAssertEqual(b.low, SIMD3(-1500, -1000, 0))
        XCTAssertEqual(b.high, SIMD3(2500, 1000, 1250))
    }
}
