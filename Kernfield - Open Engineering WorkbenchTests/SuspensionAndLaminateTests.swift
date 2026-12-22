//
//  SuspensionAndLaminateTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//

import XCTest
import simd
@testable import Kernfield___Open_Engineering_Workbench

final class SuspensionTests: XCTestCase {
    func testLinkLengthsStayConstantOverTravel() throws {
        let s = SuspensionSettings()
        let k = try SuspensionSolver.kinematics(s)
        XCTAssertGreaterThanOrEqual(k.poses.last!.travel, 30)
        XCTAssertLessThanOrEqual(k.poses.first!.travel, -30)
        let pairs: [(KeyPath<SuspensionHardpoints, SIMD3<Double>>, KeyPath<SuspensionHardpoints, SIMD3<Double>>)] = [
            (\.upperOuter, \.upperFront), (\.upperOuter, \.upperRear), (\.lowerOuter, \.lowerFront), (\.lowerOuter, \.lowerRear),
            (\.tieOuter, \.tieInner), (\.upperOuter, \.lowerOuter), (\.tieOuter, \.lowerOuter), (\.tieOuter, \.upperOuter),
            (\.wheelCentre, \.lowerOuter), (\.wheelCentre, \.upperOuter), (\.wheelCentre, \.tieOuter)
        ]
        for pose in k.poses {
            for (a, b) in pairs {
                XCTAssertEqual(simd_distance(pose.points[keyPath: a], pose.points[keyPath: b]),
                               simd_distance(s.points[keyPath: a], s.points[keyPath: b]), accuracy: 1e-5)
            }
        }
        XCTAssertGreaterThan(k.pushrodRatio, 0, "The pushrod is compressed in bump")
    }

    /// Equal, parallel, horizontal arms: a parallelogram without camber change
    /// and with the roll centre on the ground.
    func testParallelogramKeepsCamberAndRollCentreOnTheGround() throws {
        var s = SuspensionSettings()
        s.staticCamberDegrees = 0
        s.points.upperFront = [100, 200, 300]; s.points.upperRear = [-100, 200, 300]; s.points.upperOuter = [0, 550, 300]
        s.points.lowerFront = [100, 200, 130]; s.points.lowerRear = [-100, 200, 130]; s.points.lowerOuter = [0, 550, 130]
        s.points.tieInner = [80, 200, 200]; s.points.tieOuter = [80, 550, 200]
        let k = try SuspensionSolver.kinematics(s)
        for pose in k.poses {
            XCTAssertEqual(pose.camberDegrees, 0, accuracy: 1e-5)
            XCTAssertEqual(pose.toeInDegrees, 0, accuracy: 1e-5)
        }
        XCTAssertEqual(k.rollCentreHeight, 0, accuracy: 1e-3)
    }

    /// Arms that meet in one point: the roll centre lies on the line from the
    /// contact point through that instant centre.
    func testRollCentreFollowsTheInstantCentre() throws {
        var s = SuspensionSettings()
        s.staticCamberDegrees = 0
        s.points.wheelCentre = [0, 600, 228]
        let centre = SIMD2(-400.0, 100.0)
        func onLine(_ outer: SIMD2<Double>, y: Double) -> Double { outer.y + (centre.y - outer.y) * (outer.x - y) / (outer.x - centre.x) }
        let u = SIMD2(540.0, 320.0), l = SIMD2(560.0, 130.0), t = SIMD2(550.0, 200.0)
        s.points.upperOuter = [0, u.x, u.y]; s.points.lowerOuter = [0, l.x, l.y]; s.points.tieOuter = [70, t.x, t.y]
        s.points.upperFront = [100, 250, onLine(u, y: 250)]; s.points.upperRear = [-100, 250, onLine(u, y: 250)]
        s.points.lowerFront = [100, 200, onLine(l, y: 200)]; s.points.lowerRear = [-100, 200, onLine(l, y: 200)]
        s.points.tieInner = [70, 220, onLine(t, y: 220)]
        let k = try SuspensionSolver.kinematics(s)
        XCTAssertEqual(k.rollCentreHeight, 600 * centre.y / (600 - centre.x), accuracy: 0.05)
    }

    func testWheelLoadsBalanceTheVehicle() {
        var s = SuspensionSettings()
        var c = SuspensionLoadCase(name: "")
        var sum = 0.0
        for axle in SuspensionSettings.Axle.allCases {
            s.axle = axle
            for side in [1.0, -1.0] {
                // The right wheel is the left wheel of the mirrored bend.
                c.longitudinal = -0.8; c.lateral = 0.6 * side
                let load = SuspensionSolver.wheelLoad(s, c)
                XCTAssertFalse(load.lifted)
                sum += load.force.z
            }
        }
        XCTAssertEqual(sum, s.massKg * SuspensionSolver.gravity, accuracy: 1e-6)
        s.axle = .front
        XCTAssertGreaterThan(SuspensionSolver.wheelLoad(s, .init(name: "", lateral: -1)).force.z, SuspensionSolver.wheelLoad(s, .init(name: "", lateral: 1)).force.z)
        XCTAssertEqual(SuspensionSolver.wheelLoad(s, .init(name: "", longitudinal: 1)).force.x, 0, "Rear-wheel drive")
    }

    func testJointForcesHoldTheUprightInEquilibrium() throws {
        for arm in SuspensionSettings.Arm.allCases {
            var s = SuspensionSettings()
            s.pushrodArm = arm
            if arm == .upper { s.points.pushrodOuter = [0, 500, 310]; s.points.pushrodInner = [0, 250, 120] }
            let contact = SuspensionSolver.designPose(s).contact
            for item in s.loadCases {
                let f = try SuspensionSolver.forces(s, item)
                XCTAssertLessThan(simd_length(f.wheel + f.upperJoint + f.lowerJoint + f.tieRod), 1e-6)
                if item.longitudinal <= 0 {
                    let moment = simd_cross(contact, f.wheel) + simd_cross(s.points.upperOuter, f.upperJoint)
                        + simd_cross(s.points.lowerOuter, f.lowerJoint) + simd_cross(s.points.tieOuter, f.tieRod)
                    XCTAssertLessThan(simd_length(moment), 1e-3)
                }
                // Virtual work: the pushrod carries a vertical wheel load times its motion ratio.
                if item.longitudinal == 0, item.lateral == 0 {
                    let k = try SuspensionSolver.kinematics(s)
                    XCTAssertEqual(f.pushrodCompression * k.pushrodRatio, f.wheel.z, accuracy: 0.005 * f.wheel.z)
                }
            }
        }
    }

    func testFEMLoadCasesCarryTheJointForcesInPartAxes() throws {
        var s = SuspensionSettings()
        s.partForward = .minusY
        s.partUp = .plusZ // left = up × forward = +X
        let faces = (0..<3).map { FEMFaceRegion(triangleIndices: [$0], normalX: 0, normalY: 0, normalZ: 1, centroidX: 0, centroidY: 0, centroidZ: 0, area: 1) }
        let cases = try SuspensionSolver.femLoadCases(s, base: FEMLoadCase(gravityMagnitude: 0), upper: faces[0], lower: faces[1], tie: faces[2])
        XCTAssertEqual(cases.count, s.loadCases.count)
        for (item, loadCase) in zip(s.loadCases, cases) {
            let expected = try -SuspensionSolver.forces(s, item).wheel
            let total = loadCase.surfaceLoads.reduce(SIMD3<Double>.zero) { let f = $1.forceVectorNewtons(); return $0 + SIMD3(f.0, f.1, f.2) }
            XCTAssertEqual(total.x, expected.y, accuracy: 2)
            XCTAssertEqual(total.y, -expected.x, accuracy: 2)
            XCTAssertEqual(total.z, expected.z, accuracy: 2)
        }
        s.partForward = .plusZ
        XCTAssertThrowsError(try SuspensionSolver.femLoadCases(s, base: FEMLoadCase(), upper: faces[0], lower: faces[1], tie: faces[2]))
        XCTAssertThrowsError(try SuspensionSolver.femLoadCases(SuspensionSettings(), base: FEMLoadCase(), upper: nil, lower: faces[1], tie: faces[2]))
    }

    func testImpossibleTravelIsReported() {
        var s = SuspensionSettings()
        s.bumpTravel = 2_000
        XCTAssertThrowsError(try SuspensionSolver.kinematics(s))
    }
}

final class LaminateTests: XCTestCase {
    private func settings(_ angles: [Double], symmetric: Bool = false) -> LaminateSettings {
        var s = LaminateSettings()
        s.plies = angles.map { LaminatePly(materialID: "ud-carbon", angleDegrees: $0, thickness: 0.25) }
        s.symmetric = symmetric
        return s
    }

    func testSinglePlyReturnsItsOwnConstants() throws {
        let r = try LaminateSolver.solve(settings([0, 0, 0, 0]))
        XCTAssertEqual(r.ex, 135_000, accuracy: 1e-3)
        XCTAssertEqual(r.ey, 10_000, accuracy: 1e-3)
        XCTAssertEqual(r.gxy, 5_000, accuracy: 1e-3)
        XCTAssertEqual(r.nuxy, 0.3, accuracy: 1e-9)
        XCTAssertEqual(r.flexuralEx, 135_000, accuracy: 1e-3)
        XCTAssertEqual(r.plies[0].stress[0], 100, accuracy: 1e-6)
        XCTAssertEqual(r.plies[0].maxStressReserve, 15, accuracy: 1e-6)
        XCTAssertEqual(r.plies[0].tsaiWuReserve, 15, accuracy: 1e-6)
        XCTAssertTrue(r.isSymmetric)
    }

    /// Off-axis modulus: 1/Ex = c⁴/E1 + s⁴/E2 + (1/G12 − 2ν12/E1)·s²c².
    func testOffAxisModulusMatchesTheClosedForm() throws {
        for degrees in [15.0, 30, 45, 70] {
            let r = try LaminateSolver.solve(settings([degrees]))
            let c = cos(degrees * .pi / 180), s = sin(degrees * .pi / 180)
            let inverse = pow(c, 4) / 135_000 + pow(s, 4) / 10_000 + (1 / 5_000 - 0.6 / 135_000) * s * s * c * c
            XCTAssertEqual(r.ex, 1 / inverse, accuracy: 1e-3)
        }
    }

    /// A quasi-isotropic layup is isotropic in its plane: G = E / 2(1 + ν).
    func testQuasiIsotropicLayup() throws {
        let r = try LaminateSolver.solve(settings([0, 45, -45, 90], symmetric: true))
        XCTAssertEqual(r.ex, r.ey, accuracy: 1e-6 * r.ex)
        XCTAssertEqual(r.gxy, r.ex / (2 * (1 + r.nuxy)), accuracy: 1e-6 * r.gxy)
        XCTAssertTrue(r.isSymmetric)
        XCTAssertEqual(r.firstPlyFailure?.angleDegrees, 90, "The ply across the load cracks first")
    }

    func testUnsymmetricLayupCouplesAndIsRefusedByTheFEM() throws {
        let s = settings([0, 90])
        XCTAssertFalse(try LaminateSolver.solve(s).isSymmetric)
        XCTAssertThrowsError(try LaminateSolver.femMaterial(s)) { XCTAssertEqual($0 as? LaminateError, .unsymmetric) }
        XCTAssertThrowsError(try LaminateSolver.femMaterial(settings([45, -45], symmetric: true))) { XCTAssertEqual($0 as? LaminateError, .poisson) }
    }

    /// Sandwich in bending: the faces carry it at their distance from the middle.
    func testSandwichBendingStiffness() throws {
        var s = LaminateSettings()
        s.plies = [LaminatePly(materialID: "fabric-carbon", angleDegrees: 0, thickness: 0.5), LaminatePly(materialID: "core-pvc", angleDegrees: 0, thickness: 10)]
        s.symmetric = true
        let r = try LaminateSolver.solve(s)
        XCTAssertEqual(r.thickness, 21, accuracy: 1e-9)
        let outer = 21.0 * 21 * 21, inner = 20.0 * 20 * 20
        let faces: Double = 70_000 * (outer - inner) / 12, core: Double = 80 * inner / 12
        XCTAssertEqual(r.flexuralEx * outer / 12, faces + core, accuracy: 0.005 * faces)
    }

    func testFEMMaterialKeepsTheInPlaneStiffness() throws {
        let s = settings([0, 45, -45, 90], symmetric: true)
        let r = try LaminateSolver.solve(s), material = try LaminateSolver.femMaterial(s)
        let constants = try XCTUnwrap(FEMMaterialCards.orthotropicConstants(material))
        XCTAssertEqual(constants.e1, r.ex * 1e6, accuracy: 1)
        XCTAssertEqual(constants.g12, r.gxy * 1e6, accuracy: 1)
        XCTAssertEqual(constants.nu12, r.nuxy, accuracy: 1e-9)
        XCTAssertEqual(constants.e3, 10_000e6, accuracy: 1)
        XCTAssertEqual(material.densityKgM3, 1_600, accuracy: 1e-6)
    }

    func testInvalidInputIsNamed() {
        var s = settings([0])
        s.plies[0].thickness = 0
        XCTAssertThrowsError(try LaminateSolver.solve(s))
        s = settings([0]); s.plies[0].materialID = "missing"
        XCTAssertThrowsError(try LaminateSolver.solve(s))
    }
}
