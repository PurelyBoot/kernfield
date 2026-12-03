//
//  AeroVariantModelTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//
//  Reference cases for the aerodynamic material add/remove variant model
//  (docs/AERO_VARIANTS.md).
//

import XCTest
@testable import Kernfield___Open_Engineering_Workbench

final class AeroVariantModelTests: XCTestCase {
    private func baseStudy() -> AeroVariantStudy {
        AeroVariantStudy(
            name: "Bracket variants",
            baseGeometryFingerprint: String(repeating: "ab", count: 32),
            baseBounds: AeroBox(min: AeroVec3(x: 0, y: 0, z: 0),
                                max: AeroVec3(x: 100, y: 100, z: 20)),
            baseVolumeMm3: 200_000, // 100 × 100 × 20 mm
            densityKgM3: 2700) // aluminium
    }

    func testShapeVolumesAndBounds() {
        XCTAssertEqual(AeroEditShape.box(sizeMm: AeroVec3(x: 10, y: 20, z: 30)).volumeMm3, 6000, accuracy: 1e-12)
        let cyl = AeroEditShape.cylinder(axis: .z, radiusMm: 10, lengthMm: 40)
        XCTAssertEqual(cyl.volumeMm3, .pi * 100 * 40, accuracy: 1e-9)
        // Cylinder along z: bounds are 2r × 2r in the xy-plane, length along z.
        let b = cyl.bounds(center: AeroVec3(x: 50, y: 50, z: 10))
        XCTAssertEqual(b.min, AeroVec3(x: 40, y: 40, z: -10))
        XCTAssertEqual(b.max, AeroVec3(x: 60, y: 60, z: 30))
        let bx = AeroEditShape.cylinder(axis: .x, radiusMm: 10, lengthMm: 40)
            .bounds(center: AeroVec3(x: 50, y: 50, z: 10))
        XCTAssertEqual(bx.min, AeroVec3(x: 30, y: 40, z: 0))
        XCTAssertEqual(bx.max, AeroVec3(x: 70, y: 60, z: 20))
        // Volume is axis-invariant.
        for axis in AeroEditAxis.allCases {
            XCTAssertEqual(AeroEditShape.cylinder(axis: axis, radiusMm: 5, lengthMm: 12).volumeMm3,
                           .pi * 25 * 12, accuracy: 1e-9)
        }
    }

    func testVariantEvaluationMassAndVolume() {
        var study = baseStudy()
        let variant = AeroDesignVariant(
            name: "lightened + fairing",
            edits: [
                AeroMaterialEdit(name: "pocket", kind: .remove,
                                 shape: .cylinder(axis: .z, radiusMm: 10, lengthMm: 10),
                                 centerMm: AeroVec3(x: 50, y: 50, z: 10)),
                AeroMaterialEdit(name: "cap", kind: .add,
                                 shape: .box(sizeMm: AeroVec3(x: 10, y: 10, z: 10)),
                                 centerMm: AeroVec3(x: 50, y: 50, z: 25)),
            ])
        study.variants = [variant]

        XCTAssertEqual(variant.removedVolumeMm3, .pi * 100 * 10, accuracy: 1e-9)
        XCTAssertEqual(variant.addedVolumeMm3, 1000, accuracy: 1e-12)

        let e = AeroVariantModel.evaluate(variant, study: study)
        XCTAssertTrue(e.issues.isEmpty, "unexpected issues: \(e.issues)")
        XCTAssertEqual(e.volumeMm3, 200_000 - .pi * 1000 + 1000, accuracy: 1e-6)
        XCTAssertEqual(e.massDeltaKg, (1000 - .pi * 1000) * 1e-9 * 2700, accuracy: 1e-12)
        XCTAssertEqual(e.massKg, e.volumeMm3 * 1e-9 * 2700, accuracy: 1e-15)
        XCTAssertEqual(e.removedFraction, .pi * 1000 / 200_000, accuracy: 1e-12)
        // Base mass sanity: 200 cm³ of aluminium ≈ 0.54 kg.
        XCTAssertEqual(study.baseVolumeMm3 * 1e-9 * study.densityKgM3, 0.54, accuracy: 1e-12)
    }

    func testValidationGivesClearMessages() {
        var study = baseStudy()

        // Zero/negative dimensions.
        let bad = AeroDesignVariant(name: "bad", edits: [
            AeroMaterialEdit(name: "neg", kind: .remove,
                             shape: .box(sizeMm: AeroVec3(x: -5, y: 10, z: 10)),
                             centerMm: AeroVec3(x: 50, y: 50, z: 10)),
        ])
        XCTAssertTrue(AeroVariantModel.validate(bad, study: study)
            .contains { $0.severity == .error && $0.message.contains("no volume") })

        // Removal outside the base body.
        let outside = AeroDesignVariant(name: "outside", edits: [
            AeroMaterialEdit(name: "air", kind: .remove,
                             shape: .cylinder(axis: .z, radiusMm: 10, lengthMm: 10),
                             centerMm: AeroVec3(x: 500, y: 500, z: 10)),
        ])
        XCTAssertTrue(AeroVariantModel.validate(outside, study: study)
            .contains { $0.severity == .error && $0.message.contains("outside the base body") })

        // Overlapping edits warn.
        let overlap = AeroDesignVariant(name: "overlap", edits: [
            AeroMaterialEdit(name: "a", kind: .remove,
                             shape: .box(sizeMm: AeroVec3(x: 20, y: 20, z: 20)),
                             centerMm: AeroVec3(x: 50, y: 50, z: 10)),
            AeroMaterialEdit(name: "b", kind: .remove,
                             shape: .box(sizeMm: AeroVec3(x: 20, y: 20, z: 20)),
                             centerMm: AeroVec3(x: 55, y: 50, z: 10)),
        ])
        XCTAssertTrue(AeroVariantModel.validate(overlap, study: study)
            .contains { $0.severity == .warning && $0.message.contains("overlap") })

        // More than 50 % removed warns (structural), but stays valid.
        let hog = AeroDesignVariant(name: "hog", edits: [
            AeroMaterialEdit(name: "big", kind: .remove,
                             shape: .cylinder(axis: .z, radiusMm: 50, lengthMm: 20),
                             centerMm: AeroVec3(x: 50, y: 50, z: 10)),
        ])
        let hogIssues = AeroVariantModel.validate(hog, study: study)
        XCTAssertTrue(hogIssues.contains { $0.severity == .warning && $0.message.contains("50 %") })
        XCTAssertFalse(hogIssues.contains { $0.severity == .error })

        // Removing nearly everything is an error.
        let wipe = AeroDesignVariant(name: "wipe", edits: [
            AeroMaterialEdit(name: "all", kind: .remove,
                             shape: .box(sizeMm: AeroVec3(x: 100, y: 100, z: 21)),
                             centerMm: AeroVec3(x: 50, y: 50, z: 10.5)),
        ])
        XCTAssertTrue(AeroVariantModel.validate(wipe, study: study)
            .contains { $0.severity == .error && $0.message.contains("nearly all") })
    }

    func testRankingByMassDelta() {
        var study = baseStudy()
        let lighter = AeroDesignVariant(name: "cut", edits: [
            AeroMaterialEdit(name: "c", kind: .remove,
                             shape: .box(sizeMm: AeroVec3(x: 10, y: 10, z: 10)),
                             centerMm: AeroVec3(x: 50, y: 50, z: 10)),
        ])
        let heavier = AeroDesignVariant(name: "boss", edits: [
            AeroMaterialEdit(name: "b", kind: .add,
                             shape: .box(sizeMm: AeroVec3(x: 10, y: 10, z: 10)),
                             centerMm: AeroVec3(x: 50, y: 50, z: 25)),
        ])
        study.variants = [heavier, lighter]
        let ranked = AeroVariantModel.rankedByMassDelta(AeroVariantModel.evaluateAll(study))
        XCTAssertEqual(ranked.map { $0.variantName }, ["cut", "boss"])
        XCTAssertLessThan(ranked[0].massDeltaKg, 0)
        XCTAssertGreaterThan(ranked[1].massDeltaKg, 0)
    }

    func testStudyRoundTripsThroughJSON() throws {
        var study = baseStudy()
        study.variants = [AeroDesignVariant(name: "v1", edits: [
            AeroMaterialEdit(name: "p", kind: .remove,
                             shape: .cylinder(axis: .z, radiusMm: 10, lengthMm: 10),
                             centerMm: AeroVec3(x: 50, y: 50, z: 10)),
        ])]
        study.results = [AeroVariantResult(variantId: study.variants[0].id, status: .done,
                                          cfdCasePath: "/tmp/case", cd: 0.42, cl: 0.01,
                                          dragForceNewtons: 210)]
        let data = try JSONEncoder().encode(study)
        let decoded = try JSONDecoder().decode(AeroVariantStudy.self, from: data)
        XCTAssertEqual(study, decoded)
    }
}
