//
//  MissionPlanningModelTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//
//  Reference cases for the multi-stage mission model (docs/MISSION_PLANNING.md).
//

import XCTest
@testable import Kernfield___Open_Engineering_Workbench

final class MissionPlanningModelTests: XCTestCase {
    private let muEarth = 3.986004418e14

    func testTsiolkovskyIsExact() {
        // Mass ratio e gives Δv = ve exactly.
        let ve = 450 * 9.80665
        XCTAssertEqual(MissionPlanning.stageDeltaV(exhaustVelocityMps: ve, initialMassKg: exp(1) * 1000, finalMassKg: 1000),
                       ve, accuracy: 1e-9 * ve)
        // 120 t → 30 t at ve = 4412.9925 m/s: Δv = ve·ln 4 ≈ 6117.7 m/s.
        XCTAssertEqual(MissionPlanning.stageDeltaV(exhaustVelocityMps: ve, initialMassKg: 120_000, finalMassKg: 30_000),
                       ve * log(4), accuracy: 1e-6 * ve * log(4))
        // Degenerate inputs give 0, not NaN.
        XCTAssertEqual(MissionPlanning.stageDeltaV(exhaustVelocityMps: ve, initialMassKg: 10, finalMassKg: 10), 0)
        XCTAssertEqual(MissionPlanning.stageDeltaV(exhaustVelocityMps: ve, initialMassKg: 10, finalMassKg: 0), 0)
    }

    func testCircularSpeedAndRotationAssist() {
        // LEO at 200 km: v = √(µ/r) ≈ 7.784 km/s (standard value).
        XCTAssertEqual(OrbitMechanics.circularSpeed(mu: muEarth, radius: 6_378_137 + 200_000), 7783.8, accuracy: 1.0)
        // Equatorial rotation speed ≈ 465.1 m/s; at KSC latitude ≈ 408.3 m/s.
        XCTAssertEqual(CelestialBody.earth.surfaceRotationSpeed(latitudeDegrees: 0), 465.10, accuracy: 0.05)
        XCTAssertEqual(CelestialBody.earth.surfaceRotationSpeed(latitudeDegrees: 28.5729), 408.3, accuracy: 0.5)
        XCTAssertEqual(CelestialBody.moon.surfaceRotationSpeed(latitudeDegrees: 0), 4.63, accuracy: 0.01)
    }

    func testHohmannLeoToGeo() {
        // LEO 200 km → GEO: published total ≈ 3.9 km/s (≈ 2.46 + 1.48).
        let r1 = 6_378_137.0 + 200_000
        let r2 = 6_378_137.0 + 35_786_000
        let h = OrbitMechanics.hohmannDeltaV(mu: muEarth, from: r1, to: r2)
        XCTAssertEqual(h.dv1, 2456.6, accuracy: 30)
        XCTAssertEqual(h.dv2, 1478.0, accuracy: 30)
        XCTAssertEqual(h.total, 3934.6, accuracy: 60)
        XCTAssertEqual(h.dv1 + h.dv2, h.total, accuracy: 1e-9)
    }

    func testDepartureWithLunarC3() {
        // Lunar-type transfer C3 = −0.7 km²/s² from a 200 km parking orbit:
        // TLI burn ≈ 3.19 km/s (Apollo flew ≈ 3.1–3.2 km/s).
        let rPark = 6_378_137.0 + 200_000
        let dv = OrbitMechanics.departureDeltaV(mu: muEarth, parkingRadius: rPark, c3: -0.7e6)
        XCTAssertEqual(dv, 3192.4, accuracy: 20)
        // Mars-type C3 ≈ 11.6 km²/s² (v∞ ≈ 3.41 km/s) → ≈ 3.74 km/s from LEO.
        let dvMars = OrbitMechanics.departureDeltaV(mu: muEarth, parkingRadius: rPark, c3: 11.6e6)
        XCTAssertEqual(dvMars, 3739, accuracy: 30)
        // Below the escape limit the result is NaN and validation flags it.
        XCTAssertTrue(OrbitMechanics.departureDeltaV(mu: muEarth, parkingRadius: rPark, c3: -2 * muEarth / rPark - 1).isNaN)
    }

    private func twoStagePlan() -> MissionPlan {
        let booster = MissionStage(
            id: "s1", name: "Booster", engine: .raptor3, engineCount: 9,
            propellantMassKg: 1_800_000, dryMassKg: 150_000,
            referenceAreaM2: 70, dragCoefficient: 0.35, burnTimeSeconds: nil)
        let upper = MissionStage(
            id: "s2", name: "Upper", engine: .rs25, engineCount: 2,
            propellantMassKg: 450_000, dryMassKg: 40_000,
            referenceAreaM2: 20, dragCoefficient: 0.3, burnTimeSeconds: nil)
        return MissionPlan(
            name: "LEO demo", bodyId: "earth", launchSiteId: "ksc",
            target: OrbitTarget(kind: .circular, bodyId: "earth",
                                periapsisAltitudeMetres: 200_000, apoapsisAltitudeMetres: 200_000,
                                parkingOrbitAltitudeMetres: 200_000, c3Metres2PerS2: 0),
            payloadMassKg: 20_000, stages: [booster, upper],
            launchAzimuthDegrees: 90, pitchOverSeconds: 60)
    }

    func testTwoStagePlanMassChainAndDeltaV() {
        let a = MissionPlanning.analyze(twoStagePlan())
        XCTAssertTrue(a.issues.isEmpty, "unexpected issues: \(a.issues)")
        XCTAssertTrue(a.isFeasible)
        // Mass chain: upper stage m0 = payload + dry + propellant.
        XCTAssertEqual(a.stages[1].initialMassKg, 510_000, accuracy: 1e-6)
        XCTAssertEqual(a.stages[1].finalMassKg, 60_000, accuracy: 1e-6)
        XCTAssertEqual(a.stages[0].initialMassKg, 2_460_000, accuracy: 1e-6)
        XCTAssertEqual(a.stages[0].finalMassKg, 660_000, accuracy: 1e-6)
        // Booster uses sea-level Isp, upper stage vacuum Isp.
        XCTAssertEqual(a.stages[0].exhaustVelocityMps, MissionEngine.raptor3.ispSeaLevelSeconds * 9.80665, accuracy: 1e-9)
        XCTAssertEqual(a.stages[1].exhaustVelocityMps, MissionEngine.rs25.ispVacuumSeconds * 9.80665, accuracy: 1e-9)
        XCTAssertEqual(a.stages[0].deltaVMps, a.stages[0].exhaustVelocityMps * log(2_460_000 / 660_000), accuracy: 1e-6)
        XCTAssertEqual(a.stages[1].deltaVMps, a.stages[1].exhaustVelocityMps * log(510_000 / 60_000), accuracy: 1e-6)
        // Rotation assist at KSC, due east.
        XCTAssertEqual(a.rotationAssistMps, 408.3, accuracy: 0.5)
        // Ideal Δv to 200 km circular minus assist.
        XCTAssertEqual(a.idealDeltaVMps, 7783.8 - 408.3, accuracy: 1.5)
        // Gravity loss: pitch-over window of 60 s at surface gravity.
        XCTAssertEqual(a.gravityLossMps, 9.80665 * 60, accuracy: 1.0)
        // Required Δv for a realistic two-stage LEO mission lands in the
        // published band (ideal 7.4 km/s + losses ≈ 8–10 km/s).
        XCTAssertGreaterThan(a.requiredDeltaVMps, 7_800)
        XCTAssertLessThan(a.requiredDeltaVMps, 10_000)
        XCTAssertEqual(a.availableDeltaVMps, a.stages[0].deltaVMps + a.stages[1].deltaVMps, accuracy: 1e-9)
        XCTAssertEqual(a.marginMps, a.availableDeltaVMps - a.requiredDeltaVMps, accuracy: 1e-9)
        XCTAssertGreaterThan(a.marginMps, 0)
    }

    func testInterplanetaryTargetUsesParkingOrbitAndC3() {
        var plan = twoStagePlan()
        plan.target = OrbitTarget(kind: .interplanetary, bodyId: "earth",
                                  periapsisAltitudeMetres: 200_000, apoapsisAltitudeMetres: 200_000,
                                  parkingOrbitAltitudeMetres: 200_000, c3Metres2PerS2: -0.7e6,
                                  targetBodyId: "moon")
        let a = MissionPlanning.analyze(plan)
        XCTAssertTrue(a.issues.isEmpty, "unexpected issues: \(a.issues)")
        let expectedIdeal = 7783.8 + 3192.4 - 408.3
        XCTAssertEqual(a.idealDeltaVMps, expectedIdeal, accuracy: 25)
    }

    func testValidationGivesClearMessages() {
        var plan = twoStagePlan()
        plan.stages = []
        XCTAssertTrue(MissionPlanning.validate(plan, body: .earth, site: .kennedy)
            .contains { $0.severity == .error && $0.message.contains("at least one stage") })

        plan = twoStagePlan()
        plan.payloadMassKg = -1
        XCTAssertTrue(MissionPlanning.validate(plan, body: .earth, site: .kennedy)
            .contains { $0.severity == .error && $0.message.contains("Payload") })

        var badSite = LaunchSite.kennedy
        badSite.latitudeDegrees = 95
        XCTAssertTrue(MissionPlanning.validate(plan, body: .earth, site: badSite)
            .contains { $0.severity == .error && $0.message.contains("latitude") })

        plan.target = OrbitTarget(kind: .elliptical, bodyId: "earth",
                                  periapsisAltitudeMetres: 500_000, apoapsisAltitudeMetres: 200_000,
                                  parkingOrbitAltitudeMetres: 0, c3Metres2PerS2: 0)
        XCTAssertTrue(MissionPlanning.validate(plan, body: .earth, site: .kennedy)
            .contains { $0.severity == .error && $0.message.contains("apoapsis") })

        // C3 below the escape limit of the parking orbit.
        let rPark = CelestialBody.earth.equatorialRadiusMetres + 200_000
        plan.target = OrbitTarget(kind: .interplanetary, bodyId: "earth",
                                  periapsisAltitudeMetres: 200_000, apoapsisAltitudeMetres: 0,
                                  parkingOrbitAltitudeMetres: 200_000,
                                  c3Metres2PerS2: -2 * muEarth / rPark - 1)
        XCTAssertTrue(MissionPlanning.validate(plan, body: .earth, site: .kennedy)
            .contains { $0.severity == .error && $0.message.contains("C3") })

        // Structural warning for a very light stage.
        plan = twoStagePlan()
        plan.stages = [MissionStage(id: "s", name: "paper", engine: .merlin1D, engineCount: 1,
                                    propellantMassKg: 200, dryMassKg: 10,
                                    referenceAreaM2: 1, dragCoefficient: 0.5, burnTimeSeconds: nil)]
        plan.payloadMassKg = 0
        XCTAssertTrue(MissionPlanning.validate(plan, body: .earth, site: .kennedy)
            .contains { $0.severity == .warning && $0.message.contains("structural mass ratio") })

        // Infeasible mission: required Δv exceeds available Δv.
        let a = MissionPlanning.analyze(plan)
        XCTAssertFalse(a.isFeasible)
        XCTAssertTrue(a.issues.contains { $0.severity == .error && $0.message.contains("exceeds available") })

        // Unknown body / site produce errors, not a crash.
        plan.bodyId = "nibiru"
        let a2 = MissionPlanning.analyze(plan)
        XCTAssertTrue(a2.issues.contains { $0.severity == .error && $0.message.contains("Unknown celestial body") })
        XCTAssertTrue(a2.stages.isEmpty)
    }

    func testPlanRoundTripsThroughJSON() throws {
        let plan = twoStagePlan()
        let data = try JSONEncoder().encode(plan)
        let decoded = try JSONDecoder().decode(MissionPlan.self, from: data)
        XCTAssertEqual(plan, decoded)
    }
}
