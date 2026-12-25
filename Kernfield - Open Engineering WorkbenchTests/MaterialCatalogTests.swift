//
//  MaterialCatalogTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//

import XCTest
@testable import Kernfield___Open_Engineering_Workbench

final class MaterialCatalogTests: XCTestCase {
    func testReferenceCurvesRequireSourceStateAndOrderedPhysicalPoints() {
        let valid = MaterialReferenceCurve(
            state: "tested T6", source: "Test report 123",
            points: [.init(x: 0, stressPa: 0), .init(x: 0.01, stressPa: 250e6)]
        )
        XCTAssertTrue(valid.isUsable(kind: .stressStrain))
        XCTAssertFalse(valid.isUsable(kind: .stressLife))

        var missingSource = valid
        missingSource.source = "  "
        XCTAssertFalse(missingSource.isUsable(kind: .stressStrain))

        var reversed = valid
        reversed.points[1].x = 0
        XCTAssertFalse(reversed.isUsable(kind: .stressStrain))
    }

    func testCatalogDoesNotInventReferenceCurvesFromStrengthScalars() {
        for material in MaterialCatalog.all {
            if let curve = material.stressStrainReference {
                XCTAssertTrue(curve.isUsable(kind: .stressStrain), material.name)
            }
            if let curve = material.stressLifeReference {
                XCTAssertTrue(curve.isUsable(kind: .stressLife), material.name)
            }
        }
        let steel = MaterialCatalog.material(catalogID: "metal.steel.s235")
        XCTAssertNil(steel?.stressStrainReference)
        XCTAssertNil(steel?.stressLifeReference)
    }

    func testBundleCatalogLoadsExpectedEntries() {
        XCTAssertGreaterThanOrEqual(MaterialCatalog.all.count, 30)
        XCTAssertNotNil(MaterialCatalog.material(catalogID: "metal.aluminium.6061-t6"))
        XCTAssertNotNil(MaterialCatalog.material(catalogID: "fff.pla"))
        XCTAssertNotNil(MaterialCatalog.material(catalogID: "composite.cfrp.ud"))

        let steel = MaterialCatalog.material(catalogID: "metal.steel.s235")
        XCTAssertEqual(steel?.family, "Steel")
        XCTAssertEqual(steel?.name, "Steel S235")

        XCTAssertEqual(MaterialCategory.metals.title, "Metals")
        XCTAssertEqual(MaterialCategory.plasticsConventional.title, "Plastics · conventional")
        XCTAssertEqual(MaterialCategory.composites.title, "Composites")
    }

    func testCatalogURLResolvesInAppBundle() {
        let url = MaterialCatalog.catalogURL()
        XCTAssertNotNil(url, "Expected Resources/Materials/catalog.json in the app bundle")
        guard let url else { return }
        XCTAssertTrue(url.path.hasSuffix("catalog.json"))
    }

    func testDecodeCatalogJSONRoundTripFixture() throws {
        let fixture = """
        {
          "version": 1,
          "materials": [
            {
              "id": "A1000001-0000-4000-8000-000000000011",
              "catalogID": "metal.aluminium.6061-t6",
              "name": "Aluminium 6061-T6",
              "category": "metals",
              "family": "Aluminium",
              "densityKgM3": 2700,
              "youngsModulusPa": 6.89e10,
              "poissonsRatio": 0.33,
              "isAnisotropic": false
            }
          ]
        }
        """
        let materials = try MaterialCatalog.decodeCatalog(data: Data(fixture.utf8))
        XCTAssertEqual(materials.count, 1)
        XCTAssertEqual(materials[0].catalogID, "metal.aluminium.6061-t6")
        XCTAssertEqual(materials[0].family, "Aluminium")
        XCTAssertEqual(materials[0].youngsModulusPa, 6.89e10, accuracy: 1)
    }

    func testLoadFromDiskURL() throws {
        guard let url = MaterialCatalog.catalogURL() else {
            return XCTFail("catalog.json missing from bundle")
        }
        let materials = try MaterialCatalog.load(from: url)
        XCTAssertEqual(materials.count, MaterialCatalog.all.count)
        XCTAssertTrue(materials.contains { $0.catalogID == "metal.copper.pure" && $0.name == "Copper (pure)" })
        XCTAssertTrue(materials.contains { $0.family == "Brass" })
        XCTAssertTrue(materials.contains { $0.family == "Conventional" })
        XCTAssertTrue(materials.contains { $0.family == "GFRP" })
        XCTAssertFalse(materials.contains { $0.family == "Stahl" })
        XCTAssertFalse(materials.contains { $0.category.title.contains("Metalle") })
    }

    func testEmptyCatalogThrows() {
        let empty = Data(#"{"version":1,"materials":[]}"#.utf8)
        XCTAssertThrowsError(try MaterialCatalog.decodeCatalog(data: empty))
    }

    func testStableCatalogIDsUnchanged() {
        let expected = [
            "metal.copper.pure",
            "metal.bronze.cusn12",
            "metal.brass.cuzn37",
            "metal.aluminium.6061-t1",
            "metal.aluminium.6061-t6",
            "metal.aluminium.7075-t6",
            "metal.aluminium.5457",
            "metal.aluminium.6082-t6",
            "metal.steel.s235",
            "metal.steel.s355",
            "metal.steel.docol-r8",
            "metal.steel.42crmo4",
            "metal.steel.1.4301",
            "metal.steel.1.4401",
            "metal.magnesium.az31b",
            "metal.magnesium.az91",
            "metal.titanium.ti6al4v",
            "plastic.peek",
            "plastic.abs",
            "plastic.pc",
            "plastic.pmma",
            "plastic.pa6",
            "plastic.pom",
            "fff.pla",
            "fff.petg",
            "fff.asa",
            "fff.abs",
            "fff.pc-cf",
            "fff.pp-cf",
            "fff.pp",
            "fff.pa6",
            "fff.tpu95a",
            "composite.cfrp.ud",
            "composite.cfrp.qi",
            "composite.gfrp.ud",
            "composite.gfrp.mat"
        ]
        let ids = Set(MaterialCatalog.all.compactMap(\.catalogID))
        for key in expected {
            XCTAssertTrue(ids.contains(key), "Missing catalogID \(key)")
        }
        XCTAssertEqual(ids.count, expected.count)
    }
}
