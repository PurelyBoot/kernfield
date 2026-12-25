//
//  CFDPartForcesTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//

import XCTest
import simd
@testable import Kernfield___Open_Engineering_Workbench

final class CFDPartForcesTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("KernfieldParts-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: folder) }

    /// Closed box as wall faces of the flow: normals point into the body.
    private func faces(min a: SIMD3<Double>, max b: SIMD3<Double>, pressure: (SIMD3<Double>) -> Double, shear: SIMD3<Double> = .zero) -> [CFDSurfaceLoads.Face] {
        CFDZoneWriter.boxTriangles(min: a, max: b).map { t in
            let centre = (t.0 + t.1 + t.2) / 3
            return .init(centre: centre, area: -simd_cross(t.1 - t.0, t.2 - t.0) / 2, pressure: pressure(centre), shear: shear)
        }
    }

    private func loads(_ faces: [CFDSurfaceLoads.Face], parts: [Int32], names: [String], mirror: Double = 1) -> CFDSurfaceLoads {
        CFDSurfaceLoads(faces: faces, partOfFace: parts, partNames: names, partSource: .bodies, hasFriction: true, density: 1.2, velocity: 10,
                        flow: .plusX, up: .plusZ, mirrorFactor: mirror, fileDate: nil)
    }

    // MARK: Forces

    func testPressureOnTheFrontFaceIsDragAndSuctionBelowIsDownforce() {
        // p/ρ = 50 on the upstream face of a 0.1 m cube, −30 on its bottom.
        let body = faces(min: SIMD3(1, 0, 0), max: SIMD3(1.1, 0.1, 0.1)) { $0.x < 1.0001 ? 50 : ($0.z < 0.0001 ? -30 : 0) }
        let b = loads(body, parts: .init(repeating: 0, count: 12), names: ["Body"]).breakdown(.init())
        XCTAssertEqual(b.drag(b.total), 50 * 1.2 * 0.01, accuracy: 1e-9)
        XCTAssertEqual(b.lift(b.total), -30 * 1.2 * 0.01, accuracy: 1e-9)
        XCTAssertEqual(b.side(b.total), 0, accuracy: 1e-12)
        XCTAssertEqual(try XCTUnwrap(b.centre(b.total).flow), 1050, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(b.centre(b.total).height), 50, accuracy: 1e-6)
        XCTAssertEqual(b.stations.last?.drag ?? 0, b.drag(b.total), accuracy: 1e-9)
    }

    func testFrictionPointsAgainstTheShearOpenFOAMWrites() {
        let body = faces(min: .zero, max: SIMD3(1, 1, 1), pressure: { _ in 0 }, shear: SIMD3(-0.5, 0, 0))
        let b = loads(body, parts: .init(repeating: 0, count: 12), names: ["Body"]).breakdown(.init())
        XCTAssertEqual(b.drag(b.total), 0.5 * 6 * 1.2, accuracy: 1e-9)
    }

    func testPartsAxlesAndHalfModelAddUp() throws {
        let front = faces(min: SIMD3(0, 0, 0.1), max: SIMD3(0.2, 1, 0.12)) { $0.z > 0.1199 ? 80 : 0 }
        let rear = faces(min: SIMD3(1.8, 0, 0.8), max: SIMD3(2, 1, 0.82)) { $0.z > 0.8199 ? 120 : ($0.x < 1.8001 ? 40 : 0) }
        let l = loads(front + rear, parts: .init(repeating: 0, count: 12) + .init(repeating: 1, count: 12), names: ["Front_Wing", "Heckfluegel_v3"])
        let b = l.breakdown(.init())
        XCTAssertEqual(Set(b.groups.map(\.name)), [CFDVehicleGroup.frontWing.title, CFDVehicleGroup.rearWing.title])
        let parts = try b.groups.map { try XCTUnwrap(b.axleLift($0.sum, frontAxle: 300, wheelbase: 1500, ground: 0)) }
        let whole = try XCTUnwrap(b.axleLift(b.total, frontAxle: 300, wheelbase: 1500, ground: 0))
        XCTAssertEqual(parts.map(\.front).reduce(0, +), whole.front, accuracy: 1e-9)
        XCTAssertEqual(whole.front + whole.rear, b.lift(b.total), accuracy: 1e-9)
        // The same number the aero map reports for the whole car.
        let area = 1.0, q = b.dynamicPressure
        let setup = CFDAeroMapSetup(frontAxleMillimetres: 300, wheelbaseMillimetres: 1500, groundMillimetres: 0, flowDirection: .plusX, upDirection: .plusZ)
        let balance = try XCTUnwrap(setup.frontBalance(cd: b.drag(b.total) / q / area, cl: b.lift(b.total) / q / area, momentLength: b.total.moment.y / q / area))
        XCTAssertEqual(balance, whole.front / b.lift(b.total), accuracy: 1e-9)
        // A rear wing behind the axle unloads the front one.
        let wing = try XCTUnwrap(b.groups.first { $0.name == CFDVehicleGroup.rearWing.title })
        XCTAssertGreaterThan(try XCTUnwrap(b.axleLift(wing.sum, frontAxle: 300, wheelbase: 1500, ground: 0)).front, 0)
        var half = l
        half.mirrorFactor = 2
        XCTAssertEqual(half.breakdown(.init()).lift(half.breakdown(.init()).total), 2 * b.lift(b.total), accuracy: 1e-9)
        XCTAssertEqual(b.csv(ground: 0, frontAxle: 300, wheelbase: 1500).split(separator: "\n").count, 4)
    }

    func testABoxTakesItsFacesFromTheBody() throws {
        let body = faces(min: .zero, max: SIMD3(1, 1, 1)) { $0.x < 0.0001 ? 10 : ($0.x > 0.9999 ? -5 : 0) }
        var settings = CFDForceBreakdownSettings()
        settings.regions = [CFDForceRegion(name: "Tail", minimum: SIMD3(990, -10, -10), maximum: SIMD3(1010, 1010, 1010))]
        let b = loads(body, parts: .init(repeating: 0, count: 12), names: ["Body"]).breakdown(settings)
        let tail = try XCTUnwrap(b.groups.first { $0.name == "Tail" })
        XCTAssertEqual(b.drag(tail.sum), 5 * 1.2, accuracy: 1e-9)
        XCTAssertEqual(b.drag(b.total), 15 * 1.2, accuracy: 1e-9)
    }

    func testNamesSuggestTheAssembly() {
        let expected: [(String, CFDVehicleGroup?)] = [
            ("FrontWing_Main", .frontWing), ("AERO_Frontfluegel_L", .frontWing), ("Heckflügel Endplatte", .rearWing), ("RW-Flap2", .rearWing),
            ("Unterboden", .floor), ("Diffusor_links", .diffuser), ("Rad_VL", .wheels), ("Rad2", .wheels), ("Tyre_18inch", .wheels),
            ("Radiator_Duct", .cooling), ("Monocoque", nil), ("Traeger", nil), ("Bracket", nil), ("Trimmblech", nil),
        ]
        for (name, group) in expected { XCTAssertEqual(CFDVehicleGroup.suggestion(for: name), group, name) }
    }

    // MARK: Parts

    func testNearestTriangleMatchesASearchThroughAll() throws {
        var random = SystemRandomNumberGenerator()
        func number() -> Float { Float.random(in: -1...1, using: &random) }
        let corners = (0..<600).flatMap { _ -> [SIMD3<Float>] in
            let c = SIMD3(number(), number(), number())
            return (0..<3).map { _ in c + 0.2 * SIMD3(number(), number(), number()) }
        }
        let tree = try XCTUnwrap(TriangleTree(corners))
        for _ in 0..<300 {
            let p = 1.5 * SIMD3(number(), number(), number())
            func distance(_ t: Int) -> Float { FieldSurfaceSampler.closest(p, corners[3 * t], corners[3 * t + 1], corners[3 * t + 2]).1 }
            let best = (0..<600).map(distance).min()!
            XCTAssertEqual(distance(try XCTUnwrap(tree.nearest(p))), best, accuracy: 1e-5)
        }
    }

    func testSeparateBodiesAreFoundLargestFirst() {
        let small = CFDZoneWriter.boxTriangles(min: SIMD3(5, 0, 0), max: SIMD3(6, 1, 1)), large = CFDZoneWriter.boxTriangles(min: .zero, max: SIMD3(3, 3, 3))
        let corners = (small + large).flatMap { [SIMD3<Float>($0.0), SIMD3<Float>($0.1), SIMD3<Float>($0.2)] }
        let (owner, count) = CFDBodyParts.connectedBodies(corners)
        XCTAssertEqual(count, 2)
        XCTAssertEqual(owner, [Int32](repeating: 1, count: 12) + [Int32](repeating: 0, count: 12))
    }

    func testPartNamesSurviveInTheDisplayFileAndOldFilesStillOpen() throws {
        let triangles = Data(count: 150)
        let url = folder.appendingPathComponent("a.stepdisplay")
        try STEPDisplaySurface(partOffsets: [0, 1, 3], triangles: triangles, partNames: ["Frontflügel", "Rad"]).write(to: url)
        let named = try XCTUnwrap(STEPDisplaySurface.read(url))
        XCTAssertEqual(named.partNames, ["Frontflügel", "Rad"])
        XCTAssertEqual(named.triangles, triangles)
        try STEPDisplaySurface(partOffsets: [0, 1, 3], triangles: triangles).write(to: url)
        XCTAssertEqual(try Data(contentsOf: url).prefix(8), Data("KFSD0001".utf8))
        XCTAssertEqual(try XCTUnwrap(STEPDisplaySurface.read(url)).partOffsets, [0, 1, 3])
    }

    // MARK: Moving wheels and radiators

    private func car(_ pose: CFDBodyPose) throws -> URL {
        // Body 200–1000 mm along X, 50 mm above the ground, and a wheel box standing on it.
        let body = CFDZoneWriter.boxTriangles(min: SIMD3(0, 0, 50), max: SIMD3(1000, 200, 250))
        let wheel = CFDZoneWriter.boxTriangles(min: SIMD3(100, 300, 0), max: SIMD3(300, 340, 200))
        let stl = folder.appendingPathComponent("car-\(UUID().uuidString.prefix(4)).stl")
        try STLIntegrity.writeASCII(body + wheel, name: "car", to: stl)
        var settings = CFDAnalysisSettings.standard
        settings.caseKind = .externalFlow
        var part = CFDRotatingPart()
        (part.region, part.axis, part.usesBodyCentre) = (.cylinder, .plusY, false)
        (part.originX, part.originY, part.originZ, part.radiusMillimetres, part.lengthMillimetres) = (200, 320, 100, 150, 60)
        settings.rotatingParts = [part]
        var core = CFDPorousZone()
        (core.minX, core.minY, core.minZ, core.maxX, core.maxY, core.maxZ) = (500, 210, 100, 540, 290, 200)
        settings.porousZones = [core]
        settings.refinementBoxes = [CFDRefinementBox(name: "Wake", minimum: SIMD3(1000, 0, 0), maximum: SIMD3(1500, 200, 300), level: 4)]
        var simulation = settings.asSimulationSettings()
        simulation.pose = pose
        return try CaseBuilder().createCase(caseName: "car", macOpenFOAMPath: folder.path, stlPath: stl.path, settings: simulation,
                                            boundingBox: STLAnalyzer().analyzeSTL(at: stl.path))
    }

    private func solids(_ url: URL) throws -> [String: (low: SIMD3<Double>, high: SIMD3<Double>)] {
        let folder = url.appendingPathComponent("constant/triSurface")
        let all = try STLIntegrity.readASCIISolids(folder.appendingPathComponent(CaseBuilder.preferredSTLFileName(in: folder)))
        return Dictionary(uniqueKeysWithValues: all.map { solid in
            let p = solid.triangles.flatMap { [$0.0, $0.1, $0.2] }
            return (solid.name, (p.reduce(p[0], simd_min), p.reduce(p[0], simd_max)))
        })
    }

    func testWheelsStayOnTheGroundWhileBodyAndRadiatorSink() throws {
        let url = try car(CFDBodyPose(heaveMillimetres: -20, flowDirection: .plusX, upDirection: .plusZ))
        let parts = try solids(url)
        XCTAssertEqual(try XCTUnwrap(parts["vehicle"]).low.z, 30, accuracy: 1e-3)
        XCTAssertEqual(try XCTUnwrap(parts["rotor1"]).low.z, 0, accuracy: 1e-3)
        let core = try STLIntegrity.readASCII(url.appendingPathComponent("constant/triSurface/porous1.stl")).flatMap { [$0.0.z, $0.1.z, $0.2.z] }
        XCTAssertEqual(try XCTUnwrap(core.min()), 80, accuracy: 1e-3)
        let u = try String(contentsOf: url.appendingPathComponent("0/U"), encoding: .utf8)
        XCTAssertTrue(u.contains("origin          (0.2 0.32 0.1)"), u)
        let mesh = try String(contentsOf: url.appendingPathComponent("system/snappyHexMeshDict"), encoding: .utf8)
        XCTAssertTrue(mesh.contains("min (1 0 -0.02);"), mesh)
        XCTAssertTrue(mesh.contains("level 4;"))
    }

    func testYawTurnsWheelAxisAndRadiatorWithTheCar() throws {
        let url = try car(CFDBodyPose(yawDegrees: 90, flowDirection: .plusX, upDirection: .plusZ))
        let entry = try XCTUnwrap(CFDRotationCaseRecord.load(caseURL: url)?.entries.first)
        XCTAssertLessThan(simd_distance(entry.axisVector, SIMD3(-1, 0, 0)), 1e-9)
        // The stored origin still belongs to the untouched body: a new tessellation is split with it.
        XCTAssertEqual(entry.origin, SIMD3(200, 320, 100))
        let zone = try XCTUnwrap(CFDZoneCaseRecord.load(casePath: url.path)?.porous.first)
        XCTAssertLessThan(simd_distance(try XCTUnwrap(zone.axis), SIMD3(0, 1, 0)), 1e-9)
        let result = CFDPorousZoneResult.evaluate(zone.zone, cellZone: "porous1", axis: zone.axis, meanVelocity: SIMD3(9, 3, 0), density: 1.2, airTemperatureCelsius: 20)
        XCTAssertEqual(result.velocity, 3, accuracy: 1e-9)
        let models = try String(contentsOf: url.appendingPathComponent("constant/fvModels"), encoding: .utf8)
        XCTAssertFalse(models.contains("e1      (1 0 0);"))
        // Body and wheel turn about the same point: the car stays in one piece.
        let parts = try solids(url)
        let body = try XCTUnwrap(parts["vehicle"]), wheel = try XCTUnwrap(parts["rotor1"])
        XCTAssertEqual(body.low.x - wheel.high.x, 100, accuracy: 1e-3)
    }

    // MARK: Mesh design

    func testLayersGiveTheTargetYPlusOnAFlatPlate() throws {
        var layers = CFDWallLayerSettings(mode: .targetYPlus, targetYPlus: 1)
        let nu = 1.5e-5
        let design = try XCTUnwrap(layers.design(velocity: 20, length: 3, kinematicViscosity: nu, cellSizeMillimetres: 40))
        // Re = 4·10⁶: Cf = 0.058·Re^-0.2 = 0.00277, u_τ = 0.745 m/s.
        XCTAssertEqual(design.firstHeight / 2 * 0.745 / nu, 1, accuracy: 0.01)
        XCTAssertGreaterThan(design.count, 7)
        XCTAssertEqual(design.total / design.surfaceCell, 0.3, accuracy: 0.05)
        let last = design.firstHeight * pow(design.expansion, Double(design.count - 1))
        XCTAssertLessThan(last, design.surfaceCell)
        // Measured twice the target: half the height next time.
        layers.correct(measuredYPlus: 2, of: layers)
        XCTAssertEqual(try XCTUnwrap(layers.design(velocity: 20, length: 3, kinematicViscosity: nu, cellSizeMillimetres: 40)).firstHeight, design.firstHeight / 2, accuracy: 1e-9)
        XCTAssertNil(CFDWallLayerSettings().design(velocity: 20, length: 3, kinematicViscosity: nu, cellSizeMillimetres: 40))
    }

    func testThinWingIsFoundInsideAnAssemblyAndTheBlockIsNot() throws {
        let wing = CFDZoneWriter.boxTriangles(min: SIMD3(0, 0, 0), max: SIMD3(250, 1000, 2)), block = CFDZoneWriter.boxTriangles(min: SIMD3(600, 0, 0), max: SIMD3(1200, 600, 400))
        let corners = (wing + block).flatMap { [SIMD3<Float>($0.0), SIMD3<Float>($0.1), SIMD3<Float>($0.2)] }
        let found = CFDThinPart.find(in: corners, limit: 7.5)
        XCTAssertEqual(found.count, 1)
        let part = try XCTUnwrap(found.first)
        XCTAssertEqual(part.thickness, 2, accuracy: 0.05)
        XCTAssertLessThan(part.maximum.x, 260)
        // 20 mm background, three cells across 2 mm: 0.67 mm = level 5.
        XCTAssertEqual(part.level(background: 20), 5)
        XCTAssertTrue(CFDThinPart.find(in: corners, limit: 1.5).isEmpty)
    }

    func testDraggingAHandleMovesOneFace() throws {
        let box = PreviewBox(id: UUID(), name: "", minimum: .zero, maximum: SIMD3(100, 100, 100))
        let moved = try XCTUnwrap(PreviewBoxLayer.moved(box, axis: 0, isMaximum: true, rayOrigin: SIMD3(150, 50, 500), rayDirection: SIMD3(0, 0, -1)))
        XCTAssertEqual(moved.maximum, SIMD3(150, 100, 100))
        XCTAssertEqual(moved.minimum, .zero)
        XCTAssertGreaterThan(try XCTUnwrap(PreviewBoxLayer.moved(box, axis: 0, isMaximum: true, rayOrigin: SIMD3(-300, 50, 500), rayDirection: SIMD3(0, 0, -1))).maximum.x, 0)
        XCTAssertNil(PreviewBoxLayer.moved(box, axis: 0, isMaximum: true, rayOrigin: .zero, rayDirection: SIMD3(1, 0, 0)))
    }

    func testNewSettingsSurviveSavingAndOldProjectsLoad() throws {
        var settings = CFDAnalysisSettings.standard
        settings.refinementBoxes = [CFDRefinementBox(name: "Gap", level: 5)]
        settings.wallLayers = CFDWallLayerSettings(mode: .targetYPlus, targetYPlus: 1, correction: 1.3)
        settings.forceBreakdown.groups = ["A": "B"]
        XCTAssertEqual(try JSONDecoder().decode(CFDAnalysisSettings.self, from: JSONEncoder().encode(settings)), settings)
        var old = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(settings)) as? [String: Any])
        for key in ["refinementBoxes", "wallLayers", "forceBreakdown"] { old[key] = nil }
        let loaded = try JSONDecoder().decode(CFDAnalysisSettings.self, from: JSONSerialization.data(withJSONObject: old))
        XCTAssertEqual(loaded.wallLayers, CFDWallLayerSettings())
    }

    func testStudiesForInflowAngleAndTurbulenceModels() {
        XCTAssertEqual(CFDStudy.parameter(.yaw, values: [0, 5], name: "y").jobs.map(\.yawDegrees), [0, 5])
        XCTAssertEqual(CFDStudy.turbulenceModels([.kOmegaSST, .kEpsilon], name: "t").jobs.compactMap(\.turbulenceModel), ["kOmegaSST", "kEpsilon"])
    }
}
