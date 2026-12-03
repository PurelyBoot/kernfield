//
//  MissionPlanningPersistenceTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//
//  Mission plans survive save → project switch → open, and the reopened plan
//  recomputes to the same Δv budget (docs/MISSION_PLANNING.md).
//

import XCTest
@testable import Kernfield___Open_Engineering_Workbench

@MainActor
final class MissionPlanningPersistenceTests: XCTestCase {
    /// Three-stage plan from an own launch site with an own engine.
    private func threeStageSettings() -> MissionPlanningSettings {
        var settings = MissionPlanningSettings.standard
        let site = settings.addCustomSite(name: "Andøya", bodyId: "earth", latitudeDegrees: 69.2943,
                                          longitudeDegrees: 16.0206, altitudeMetres: 10)
        var kick = MissionEngine.merlin1D
        kick.thrustVacuumNewtons = 60_000
        kick.thrustSeaLevelNewtons = 45_000
        kick.ispVacuumSeconds = 340
        kick.ispSeaLevelSeconds = 280
        kick.dryMassKg = 60
        let ownEngine = settings.addCustomEngine(copying: kick, name: "Kick motor")

        var plan = MissionPlan.twoStageLEOExample
        plan.name = "Three-stage polar"
        plan.launchSiteId = site.id
        plan.launchAzimuthDegrees = 0 // polar: no rotation assist
        plan.payloadMassKg = 2_000
        plan.stages.append(MissionStage(
            id: "s3", name: "Kick", engine: ownEngine, engineCount: 1,
            propellantMassKg: 4_000, dryMassKg: 500,
            referenceAreaM2: 2, dragCoefficient: 0.3, burnTimeSeconds: nil))
        settings.addPlan(plan)
        return settings
    }

    func testCustomSiteResolvesAndThreeStagePlanIsAnalysed() throws {
        let settings = threeStageSettings()
        let plan = try XCTUnwrap(settings.activePlan)
        XCTAssertNil(LaunchSite.named(plan.launchSiteId), "custom site must not be a preset")
        let a = settings.analyze(plan)
        XCTAssertFalse(a.issues.contains { $0.message.contains("Unknown launch site") }, "\(a.issues)")
        XCTAssertEqual(a.stages.count, 3)
        // Azimuth 0° (north): sin 0 = 0 → no rotation assist.
        XCTAssertEqual(a.rotationAssistMps, 0, accuracy: 1e-9)
        // Mass chain: kick stage m0 = payload + dry + propellant.
        XCTAssertEqual(a.stages[2].initialMassKg, 6_500, accuracy: 1e-9)
        XCTAssertEqual(a.stages[1].finalMassKg, 40_000 + 6_500, accuracy: 1e-9)
        XCTAssertEqual(a.stages[2].exhaustVelocityMps, 340 * MissionConstants.g0, accuracy: 1e-9)
        XCTAssertEqual(a.availableDeltaVMps, a.stages.map(\.deltaVMps).reduce(0, +), accuracy: 1e-9)
    }

    func testPlansSurviveSaveSwitchAndOpen() throws {
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: parent) }
        let model = WorkbenchModel()
        try model.createProject(named: "Mission A", in: parent)
        let firstURL = try XCTUnwrap(model.projectBundleURL)
        XCTAssertEqual(model.missionPlanningSettings, .standard)

        let settings = threeStageSettings()
        model.missionPlanningSettings = settings
        let before = settings.analyze(try XCTUnwrap(settings.activePlan))
        try model.saveProject()

        try model.createProject(named: "Mission B", in: parent)
        XCTAssertEqual(model.missionPlanningSettings, .standard, "a new project starts with the example only")

        try model.openProject(at: firstURL)
        XCTAssertEqual(model.missionPlanningSettings, settings)
        let reopened = try XCTUnwrap(model.missionPlanningSettings.activePlan)
        XCTAssertEqual(reopened.stages.count, 3)
        XCTAssertEqual(reopened.stages[2].engine.name, "Kick motor")
        let after = model.missionPlanningSettings.analyze(reopened)
        XCTAssertEqual(after, before, "reopened plan must recompute to the identical budget")

        // Editing after reopening recomputes: more payload → less Δv.
        var heavier = reopened
        heavier.payloadMassKg += 1_000
        XCTAssertLessThan(model.missionPlanningSettings.analyze(heavier).availableDeltaVMps, after.availableDeltaVMps)
    }

    func testTolerantDecodingAndActiveIndexClamp() throws {
        let empty = try JSONDecoder().decode(MissionPlanningSettings.self, from: Data("{}".utf8))
        XCTAssertTrue(empty.plans.isEmpty)
        XCTAssertNil(empty.activePlan)

        var settings = MissionPlanningSettings.standard
        settings.activePlanIndex = 7
        XCTAssertEqual(settings.clampedActiveIndex, 0)
        settings.removeActivePlan()
        XCTAssertNil(settings.activePlan)
    }
}
