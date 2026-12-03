import XCTest
@testable import Kernfield___Open_Engineering_Workbench

final class GearSizingTests: XCTestCase {
    func testDefaultPlanetarySetupProducesSuggestions() {
        let result = GearSizing.search(.standard)
        XCTAssertFalse(result.candidates.isEmpty, result.message)
    }

    func testPlanetaryWillisRatios() {
        // Sun input, ring fixed, carrier output: i = 1 + zR/zS.
        XCTAssertEqual(GearSizing.planetaryRatio(sun: 20, ring: 60, input: .sun, output: .carrier)!, 4, accuracy: 1e-12)
        // Carrier input, ring fixed, sun output: inverse of the previous relation.
        XCTAssertEqual(GearSizing.planetaryRatio(sun: 20, ring: 60, input: .carrier, output: .sun)!, 0.25, accuracy: 1e-12)
    }

    func testFSFixedCarrierCompoundRatioAndGeometry() {
        // Same planet-centre radius on both meshes: 18 + 24 = 66 - 24.
        let ratio = GearSizing.fixedCarrierCompoundRatio(sun: 18, firstPlanet: 24, secondPlanet: 24, ring: 66)
        XCTAssertEqual(ratio!, -66.0 / 18.0, accuracy: 1e-12)
        var settings = GearSizingSettings.standard
        settings.kind = .fsCompoundFixedCarrier
        settings.stages = 1
        settings.targetRatio = abs(ratio!)
        settings.minimumTeeth = 18
        settings.maximumTeeth = 80
        settings.ratioTolerancePercent = 0.01
        let result = GearSizing.search(settings)
        XCTAssertFalse(result.candidates.isEmpty, result.message)
        let stage = try! XCTUnwrap(result.candidates.first?.stages.first)
        XCTAssertEqual(stage.ring, stage.z1 + stage.z2 + (stage.z3 ?? 0))
        XCTAssertNotNil(stage.d3MM)
    }

    func testCompoundPlanetarySupportsEverySunRingCarrierConnection() {
        let sunToRing = GearSizing.compoundPlanetaryRatio(sun: 18, firstPlanet: 24, secondPlanet: 24, ring: 66, input: .sun, output: .ring)
        let ringToSun = GearSizing.compoundPlanetaryRatio(sun: 18, firstPlanet: 24, secondPlanet: 24, ring: 66, input: .ring, output: .sun)
        let ringToCarrier = GearSizing.compoundPlanetaryRatio(sun: 18, firstPlanet: 24, secondPlanet: 24, ring: 66, input: .ring, output: .carrier)
        XCTAssertEqual(sunToRing!, -66.0 / 18.0, accuracy: 1e-12)
        XCTAssertEqual(sunToRing! * ringToSun!, 1, accuracy: 1e-12)
        XCTAssertEqual(ringToCarrier!, 1 + 18.0 / 66.0, accuracy: 1e-12)
        XCTAssertNil(GearSizing.compoundPlanetaryRatio(sun: 18, firstPlanet: 24, secondPlanet: 24, ring: 66, input: .sun, output: .sun))
    }

    func testPlanetarySuggestionsMeetAssemblyConditions() {
        var settings = GearSizingSettings.standard
        settings.kind = .planetary
        settings.stages = 1
        settings.targetRatio = 4
        settings.minimumTeeth = 16
        settings.maximumTeeth = 80
        settings.planetCount = 3
        settings.ratioTolerancePercent = 0.01
        let result = GearSizing.search(settings)
        XCTAssertFalse(result.candidates.isEmpty, result.message)
        for candidate in result.candidates {
            let stage = try! XCTUnwrap(candidate.stages.first)
            let ring = try! XCTUnwrap(stage.ring)
            XCTAssertEqual(ring, stage.z1 + 2 * stage.z2)
            XCTAssertEqual((stage.z1 + ring) % settings.planetCount, 0)
            XCTAssertGreaterThan(stage.planetClearanceMM ?? 0, 0)
            XCTAssertEqual(abs(candidate.ratio), settings.targetRatio, accuracy: 1e-9)
        }
    }

    func testCylindricalCSVIncludesManualKISSsoftInputs() {
        var settings = GearSizingSettings.standard
        settings.kind = .cylindrical
        settings.stages = 1
        settings.targetRatio = 2
        settings.minimumTeeth = 20
        settings.maximumTeeth = 50
        settings.ratioTolerancePercent = 0.001
        let result = GearSizing.search(settings)
        XCTAssertFalse(result.candidates.isEmpty)
        let csv = GearSizing.csv(result.candidates, settings: settings)
        XCTAssertTrue(csv.contains("mn_mm"))
        XCTAssertTrue(csv.contains("alpha_n_deg"))
        XCTAssertTrue(csv.contains("x1"))
    }
}
