//
//  FutureModulesScaffoldTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//

import XCTest
@testable import Kernfield___Open_Engineering_Workbench

final class FutureModulesScaffoldTests: XCTestCase {
    func testDefaultRegistryIncludesThermalAndRocket() {
        let registry = ModuleRegistry.makeDefault()
        XCTAssertGreaterThanOrEqual(registry.modules.count, 5)
        XCTAssertEqual(registry.module(id: "thermal.lumped")?.title, "Thermal")
        XCTAssertEqual(registry.module(id: "propulsion.liquidRocket")?.title, "Rocket")
        XCTAssertTrue(registry.availableModules.count >= 5)
    }

    func testThermalNetworkMovesTowardEquilibrium() throws {
        var settings = ThermalAnalysisSettings.standard
        settings.mode = .steadyLumped
        let result = try ThermalNetworkSolver.run(settings: settings)
        XCTAssertEqual(result.temperaturesCelsius.count, settings.bodies.count)
        let temps = settings.bodies.compactMap { result.temperaturesCelsius[$0.id] }
        XCTAssertFalse(temps.isEmpty)
        // Couplings should reduce the initial hot/cold gap.
        let hot0 = settings.bodies[0].temperatureCelsius
        let cold0 = settings.bodies[1].temperatureCelsius
        let hot1 = result.temperaturesCelsius[settings.bodies[0].id]!
        let cold1 = result.temperaturesCelsius[settings.bodies[1].id]!
        XCTAssertLessThan(abs(hot1 - cold1), abs(hot0 - cold0))
    }

    func testRocketIdealPerformancePositiveThrust() {
        let result = RocketIdealPerformance.evaluate(settings: .standard)
        XCTAssertGreaterThan(result.thrustNewtons, 0)
        XCTAssertGreaterThan(result.ispVacuumSeconds, result.ispSeaLevelSeconds - 1)
        XCTAssertGreaterThan(result.massFlowKgS, 0)
        let plume = RocketNozzleFlow2D.sketch(performance: result, settings: .standard)
        XCTAssertFalse(plume.samples.isEmpty)
        let contour = RocketNozzleContourBuilder.build(
            settings: .standard,
            performance: result,
            kind: .parabolicBell
        )
        XCTAssertGreaterThan(contour.points.count, 10)
        XCTAssertGreaterThan(contour.exitRadiusMillimetres, contour.throatRadiusMillimetres)
        let csv = RocketNozzleContourBuilder.csv(contour: contour)
        XCTAssertTrue(csv.contains("x_mm,r_mm"))
        let scad = RocketNozzleContourBuilder.openSCAD(contour: contour)
        XCTAssertTrue(scad.contains("rotate_extrude"))
        let stl = RocketNozzleSTLWriter.asciiSTL(contour: contour, circumferentialSegments: 16)
        XCTAssertTrue(stl.contains("solid"))
        XCTAssertTrue(stl.contains("facet normal"))
        XCTAssertGreaterThan(stl.components(separatedBy: "facet normal").count, 20)
    }

    func testTopoPreserveRegionsRoundTrip() throws {
        var settings = TopologyOptimizationSettings.standard
        let region = FEMFaceRegion(
            triangleIndices: [1, 2, 3],
            normalX: 0, normalY: 1, normalZ: 0,
            centroidX: 1, centroidY: 2, centroidZ: 3,
            area: 12
        )
        settings.preserveRegions = [region]
        let data = try JSONEncoder().encode(settings)
        let loaded = try JSONDecoder().decode(TopologyOptimizationSettings.self, from: data)
        XCTAssertEqual(loaded.preserveRegions.count, 1)
        XCTAssertEqual(loaded.preserveRegions.first?.triangleIndices, [1, 2, 3])
    }

    func testCFDSettingsDecodeAddsOpeningsDefaults() throws {
        let legacy = """
        {"solver":"simpleFoam","inletVelocity":20,"cellSizeMillimetres":40,"flowDirection":"+X","turbulenceModel":"kOmegaSST","fluid":"Air","temperatureCelsius":15,"fluidDensity":1.2,"dynamicViscosity":1.8e-5,"characteristicLengthMetres":0.1,"groundMode":"Free stream","groundVelocity":20,"endTimeOrIterations":100,"writeInterval":20}
        """.data(using: .utf8)!
        let settings = try JSONDecoder().decode(CFDAnalysisSettings.self, from: legacy)
        XCTAssertEqual(settings.flowConfiguration, .external)
        XCTAssertTrue(settings.openings.isEmpty)
    }

    func testFEMAnalysisKindAndMomentsRoundTrip() throws {
        var settings = FEMAnalysisSettings.standard
        settings.analysisKind = .modal
        settings.modalModeCount = 8
        let region = FEMFaceRegion(
            triangleIndices: [0],
            normalX: 0, normalY: 0, normalZ: 1,
            centroidX: 0, centroidY: 0, centroidZ: 0,
            area: 1
        )
        settings.surfaceMoments = [FEMSurfaceMoment(region: region, magnitudeNewtonMetres: 12)]
        let data = try JSONEncoder().encode(settings)
        let loaded = try JSONDecoder().decode(FEMAnalysisSettings.self, from: data)
        XCTAssertEqual(loaded.analysisKind, .modal)
        XCTAssertEqual(loaded.modalModeCount, 8)
        XCTAssertEqual(loaded.surfaceMoments.count, 1)
        XCTAssertEqual(loaded.surfaceMoments.first?.magnitudeNewtonMetres ?? -1, 12, accuracy: 1e-9)
    }

    func testRoughnessRaRzToSandGrain() {
        let ra = CFDBodyPart(roughnessKind: .ra, roughnessValue: 1.6) // µm
        XCTAssertEqual(ra.sandGrainHeightMetres, 1.6e-6 * 2, accuracy: 1e-12)
        let rz = CFDBodyPart(roughnessKind: .rz, roughnessValue: 6.3)
        XCTAssertEqual(rz.sandGrainHeightMetres, 6.3e-6 / 2.5, accuracy: 1e-12)
    }
}
