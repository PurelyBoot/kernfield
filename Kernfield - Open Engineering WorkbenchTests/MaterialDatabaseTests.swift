//
//  MaterialDatabaseTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//

import XCTest
@testable import Kernfield___Open_Engineering_Workbench

@MainActor
final class MaterialDatabaseTests: XCTestCase {
    private func steel() -> EngineeringMaterial {
        EngineeringMaterial(name: "Test steel", category: .metals, family: "Steel", densityKgM3: 7850, youngsModulusPa: 210e9, poissonsRatio: 0.3,
                            yieldStrengthPa: 400e6, ultimateTensileStrengthPa: 600e6)
    }

    // MARK: Catalog

    func testCatalogEntriesAndStatesAreConsistentAndHaveSources() {
        let all = MaterialCatalog.selectable
        XCTAssertEqual(Set(all.map(\.id)).count, all.count)
        XCTAssertEqual(MaterialCatalog.all.flatMap(\.withStates), all)
        for material in all {
            XCTAssertEqual(material.problems, [], material.name)
            for property in MaterialProperty.allCases where material[property] != nil {
                XCTAssertFalse(material.origin(property)?.source.isEmpty ?? true, "\(material.name) \(property.title)")
            }
            if material.isAnisotropic { XCTAssertNotNil(FEMMaterialCards.orthotropicConstants(material), material.name) }
        }
    }

    func testCatalogStateReplacesStrengthAndKeepsStiffness() throws {
        let base = try XCTUnwrap(MaterialCatalog.material(catalogID: "metal.steel.42crmo4"))
        let thick = try XCTUnwrap(MaterialCatalog.material(catalogID: "metal.steel.42crmo4#qt40-100"))
        XCTAssertEqual(thick.yieldStrengthPa, 650e6)
        XCTAssertEqual(thick.ultimateTensileStrengthPa, 900e6)
        XCTAssertEqual(thick.youngsModulusPa, base.youngsModulusPa)
        XCTAssertEqual(thick.baseMaterialID, base.id)
        XCTAssertTrue(thick.origin(.yieldStrength)?.basis.isLowerBound == true)
        XCTAssertNil(thick.strengthBasisHint)
    }

    func testStateWithOtherStrengthDropsMeasuredDataOfTheBase() {
        var m = steel()
        m.fatigueStrengthPa = 250e6; m.fatigueStrengthCycles = 1e6; m.hardnessHV = 180
        m.stressLifeReference = MaterialReferenceCurve(state: "a", source: "b", points: [.init(x: 1e4, stressPa: 400e6), .init(x: 1e6, stressPa: 250e6)])
        m.states = [MaterialState(name: "hard", values: [MaterialValueRecord(property: .yieldStrength, value: 900e6, basis: .minimum, source: "s"),
                                                         MaterialValueRecord(property: .tensileStrength, value: 1000e6, basis: .minimum, source: "s")]),
                    MaterialState(name: "coated", values: [MaterialValueRecord(property: .conductivity, value: 40, basis: .typical, source: "s")])]
        let states = m.withStates
        XCTAssertEqual(states.count, 3)
        XCTAssertNil(states[1].fatigueStrengthPa); XCTAssertNil(states[1].stressLifeReference); XCTAssertNil(states[1].hardnessHV)
        XCTAssertEqual(states[2].fatigueStrengthPa, 250e6)
        XCTAssertNotNil(states[2].stressLifeReference)
    }

    // MARK: Values

    func testOneRecordIsActiveAndEditingKeepsItInStep() {
        var m = steel()
        m.add(MaterialValueRecord(property: .yieldStrength, value: 420e6, basis: .mean, source: "test", standardDeviation: 9e6, sampleCount: 5))
        m.add(MaterialValueRecord(property: .yieldStrength, value: 390e6, basis: .characteristic, source: "test"))
        XCTAssertEqual(m.yieldStrengthPa, 390e6)
        XCTAssertEqual(m.records(.yieldStrength).filter(\.isActive).count, 1)
        m.activate(record: m.records(.yieldStrength).first { $0.basis == .mean }!.id)
        XCTAssertEqual(m.yieldStrengthPa, 420e6)
        XCTAssertNotNil(m.strengthBasisHint)
        m.set(.yieldStrength, 430e6)
        XCTAssertEqual(m.origin(.yieldStrength)?.value, 430e6)
        XCTAssertNil(m.origin(.yieldStrength)?.standardDeviation)
        m.set(.density, nil)
        XCTAssertEqual(m.densityKgM3, 7850)
    }

    func testSourcesAndPricesDoNotChangeTheSolverInput() {
        var m = steel()
        let before = m.solverInputs
        m.setOrigin(.yieldStrength, basis: .minimum, source: "EN"); m.pricePerKg = 2; m.hardnessHV = 200
        XCTAssertEqual(m.solverInputs, before)
        m.yieldStrengthPa = 401e6
        XCTAssertNotEqual(m.solverInputs, before)
    }

    func testOldMaterialFileStillLoadsAndNewOneSurvivesCoding() throws {
        let old = #"{"id":"A1000001-0000-4000-8000-0000000000AA","name":"Old","category":"metals","family":"Steel","densityKgM3":7850,"youngsModulusPa":2.1e11,"poissonsRatio":0.3,"isAnisotropic":false}"#
        XCTAssertNil(try JSONDecoder().decode(EngineeringMaterial.self, from: Data(old.utf8)).values)
        var m = steel()
        m.setOrigin(.density, basis: .measured, source: "scale")
        m.temperatureTable = [.init(celsius: 20, youngsModulusPa: 210e9)]
        m.states = [MaterialState(name: "x")]
        m.shearModulusDirectionalPa = DirectionalScalars(v1: 1, v2: 2, v3: 3)
        XCTAssertEqual(try JSONDecoder().decode(EngineeringMaterial.self, from: JSONEncoder().encode(m)), m)
    }

    // MARK: Temperature and stiffness

    func testTemperatureTableReachesFEMAndHeatConduction() throws {
        var m = steel()
        m.thermalConductivityWPerMK = 50; m.specificHeatJPerKgK = 460; m.thermalExpansionPerK = 12e-6
        m.temperatureTable = [.init(celsius: 20, youngsModulusPa: 210e9, yieldStrengthPa: 400e6, conductivityWPerMK: 50),
                              .init(celsius: 200, youngsModulusPa: 190e9, conductivityWPerMK: 44),
                              .init(celsius: 400, youngsModulusPa: 170e9, yieldStrengthPa: 300e6)]
        XCTAssertEqual(try XCTUnwrap(m.tabulated(.yieldStrength, at: 210)), 350e6, accuracy: 1)
        XCTAssertEqual(m.tabulated(.youngsModulus, at: 900), 170e9)
        XCTAssertNil(m.tabulated(.specificHeat, at: 100))
        let rows = try XCTUnwrap(FEMTemperatureSettings.ownTable(m))
        XCTAssertEqual(rows.count, 3)
        XCTAssertEqual(try XCTUnwrap(rows[1].yieldStrengthPa), 400e6 - 100e6 * 180 / 380, accuracy: 1)
        var t = FEMTemperatureSettings()
        t.isEnabled = true; t.source = .material
        XCTAssertEqual(t.points(for: m).map(\.celsius), [20, 200, 400])
    }

    func testDirectionalConstantsAndImpossibleMaterial() throws {
        var m = steel()
        m.isAnisotropic = true
        m.youngsModulusDirectionalPa = DirectionalScalars(v1: 135e9, v2: 10e9, v3: 10e9)
        m.shearModulusDirectionalPa = DirectionalScalars(v1: 5e9, v2: 5e9, v3: 3.5e9)
        m.poissonsRatioDirectional = DirectionalScalars(v1: 0.3, v2: 0.3, v3: 0.4)
        let c = try XCTUnwrap(FEMMaterialCards.orthotropicConstants(m))
        XCTAssertEqual(c.g12, 5e9); XCTAssertEqual(c.g23, 3.5e9); XCTAssertEqual(c.nu23, 0.4)
        m.poissonsRatioDirectional = DirectionalScalars(v1: 0.3, v2: 0.3, v3: 1.2)
        XCTAssertNil(FEMMaterialCards.orthotropicConstants(m))
        XCTAssertFalse(m.problems.isEmpty)
    }

    func testPrintedPartScalesTheNewValuesToo() {
        var m = steel()
        m.shearStrengthPa = 200e6
        m.temperatureTable = [.init(celsius: 60, youngsModulusPa: 100e9, conductivityWPerMK: 30)]
        m.setOrigin(.yieldStrength, basis: .minimum, source: "EN")
        let half = m.scaled(stiffness: 0.5, density: 0.5)
        XCTAssertEqual(half.shearStrengthPa, 100e6)
        XCTAssertEqual(half.temperatureTable?.first?.youngsModulusPa, 50e9)
        XCTAssertNil(half.origin(.yieldStrength))
    }

    // MARK: Fatigue

    func testFatigueFollowsTheMeasuredCurve() throws {
        var m = steel()
        m.stressLifeReference = MaterialReferenceCurve(state: "polished", source: "report", points: [
            .init(x: 1e4, stressPa: 400e6), .init(x: 1e5, stressPa: 320e6), .init(x: 2e6, stressPa: 260e6)])
        let curve = try FEMSNCurve(material: m)
        XCTAssertFalse(curve.isEstimated)
        for p in m.stressLifeReference!.points {
            XCTAssertEqual(curve.strength(atCycles: p.x), p.stressPa, accuracy: 1)
        }
        XCTAssertEqual(curve.cycles(atAmplitude: 320e6), 1e5, accuracy: 1)
        XCTAssertEqual(curve.cycles(atAmplitude: (400e6 * 320e6).squareRoot()), pow(10, 4.5), accuracy: 1)
        XCTAssertEqual(curve.cycles(atAmplitude: 250e6), .infinity)
        // Extended above the first point, and scaled by the Marin factor.
        XCTAssertLessThan(curve.cycles(atAmplitude: 450e6), 1e4)
        XCTAssertEqual(try FEMSNCurve(material: m, marinFactor: 0.8).strength(atCycles: 1e5), 256e6, accuracy: 1)
        m.family = "Aluminium"
        XCTAssertGreaterThan(try FEMSNCurve(material: m).cycles(atAmplitude: 250e6), 2e6)
        XCTAssertLessThan(try FEMSNCurve(material: m).cycles(atAmplitude: 250e6), .infinity)
    }

    // MARK: Tensile tests

    /// Elastic line with slack at the foot, then a power law through Rp0.2 up to Rm, fracture as a load drop.
    private func csv(e: Double = 70_000, rp: Double = 250, rm: Double = 310, slack: Double = 0.0004, separator: String = ";", decimalComma: Bool = true, area: Double = 50) -> String {
        var lines = ["Prüfprotokoll", "Dehnung [%]\(separator)Kraft [N]"]
        func add(_ strain: Double, _ stress: Double) {
            let text = String(format: "%.6f|%.4f", (strain + slack) * 100, stress * area)
            lines.append((decimalComma ? text.replacingOccurrences(of: ".", with: ",") : text).replacingOccurrences(of: "|", with: separator))
        }
        let n = log(0.002 / 0.00002) / log(rp / (0.8 * rp))
        for i in 0...200 { let s = rp * Double(i) / 200; add(s / e + 0.002 * pow(s / rp, n), s) }
        let start = rp / e + 0.002
        for i in 1...200 { let f = Double(i) / 200; add(start + 0.08 * f, rp + (rm - rp) * (1 - pow(1 - f, 2))) }
        add(start + 0.0801, 0.02 * rm); add(start + 0.0802, 0)
        return lines.joined(separator: "\r\n")
    }

    func testEvaluatesModulusProofStressStrengthAndElongation() throws {
        for (separator, comma) in [(";", true), ("\t", false), (",", false)] {
            let table = try TensileTestTable.parse(csv(separator: separator, decimalComma: comma))
            XCTAssertEqual(table.headers.count, 2)
            var setup = TensileTestSetup.guess(for: table)
            XCTAssertEqual(setup.xKind, .strainPercent); XCTAssertEqual(setup.yKind, .newton)
            setup.areaSquareMillimetres = 50
            let r = try TensileTest.evaluate(table, setup: setup, name: "1")
            XCTAssertEqual(try XCTUnwrap(r.youngsModulusPa) / 1e9, 70, accuracy: 0.7)
            XCTAssertEqual(try XCTUnwrap(r.proofStrengthPa) / 1e6, 250, accuracy: 2)
            XCTAssertEqual(r.tensileStrengthPa / 1e6, 310, accuracy: 0.1)
            XCTAssertEqual(try XCTUnwrap(r.elongationPercent), 8.2 - 310.0 / 70_000 * 100 + 250.0 / 70_000 * 100, accuracy: 0.1)
            XCTAssertLessThan(r.curve.count, 200)
        }
        XCTAssertThrowsError(try TensileTestTable.parse("only text\nno numbers"))
    }

    func testCrossheadTravelGivesNoModulus() throws {
        let table = try TensileTestTable.parse(csv())
        var setup = TensileTestSetup.guess(for: table)
        setup.areaSquareMillimetres = 50; setup.xKind = .crossheadMillimetres; setup.gaugeLengthMillimetres = 100
        XCTAssertNil(try TensileTest.evaluate(table, setup: setup, name: "1").youngsModulusPa)
    }

    func testFractileMatchesEN1990AndSeriesFillsTheMaterial() throws {
        // k_n for unknown scatter, EN 1990 table D1.
        for (n, k) in [(3, 3.37), (4, 2.63), (5, 2.33), (6, 2.18), (10, 1.92), (20, 1.76)] {
            XCTAssertEqual(TensileTestSeries.Statistic.studentT95(freedom: n - 1) * (1 + 1 / Double(n)).squareRoot(), k, accuracy: 0.012)
        }
        let tests = try [300.0, 310, 320].map { rm -> TensileTestResult in
            let table = try TensileTestTable.parse(csv(rm: rm))
            var setup = TensileTestSetup.guess(for: table)
            setup.areaSquareMillimetres = 50
            return try TensileTest.evaluate(table, setup: setup, name: "\(rm)")
        }
        var m = MaterialEditorRequest.blank(in: .metals)
        m.name = "Own alloy"
        TensileTestSeries(tests: tests).apply(to: &m, state: "as built", source: "Test 1", designsWithFractile: true)
        XCTAssertEqual(try XCTUnwrap(m.ultimateTensileStrengthPa) / 1e6, 310 - 3.37 * 10, accuracy: 0.3)
        XCTAssertEqual(m.origin(.tensileStrength)?.basis, .characteristic)
        XCTAssertEqual(try XCTUnwrap(m.records(.tensileStrength).first { $0.basis == .mean }).value / 1e6, 310, accuracy: 0.2)
        XCTAssertEqual(m.stressStrainReference?.isUsable(kind: .stressStrain), true)
        XCTAssertEqual(m.tensileTests?.count, 3)
        XCTAssertNotNil(FEMMaterialCards.hardeningCurve(m))
        XCTAssertEqual(m.problems, [])
    }

    func testCurveTextAcceptsSpreadsheetFormats() {
        let (points, bad) = MaterialReferenceCurve.parse("0\t0\n0,2\t250,5\nx y\n1.5;300", xScale: 0.01)
        XCTAssertEqual(points.count, 3); XCTAssertEqual(bad, 1)
        XCTAssertEqual(points[1].x, 0.002, accuracy: 1e-12); XCTAssertEqual(points[1].stressPa, 250.5e6, accuracy: 1)
    }

    // MARK: Library

    func testLibraryKeepsCollectionsAndNeverOverwritesAnUnreadableFile() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("materials-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("library.json")
        let library = MaterialLibrary(url: url)
        let a = library.addCollection(named: "A"), b = library.addCollection(named: "B")
        var m = steel()
        library.upsert(m, in: a)
        m.yieldStrengthPa = 500e6
        library.upsert(m, in: b)
        XCTAssertEqual(library.materials.count, 1)
        XCTAssertEqual(MaterialLibrary(url: url).collection(of: m.id)?.name, "B")

        let file = folder.appendingPathComponent("b.kfmaterials")
        try library.export(b, to: file)
        let other = MaterialLibrary(url: nil)
        XCTAssertEqual(try other.importCollections(from: file), [b])
        try other.importCollections(from: file)
        XCTAssertEqual(other.materials, [m])

        try Data("broken".utf8).write(to: url)
        let damaged = MaterialLibrary(url: url)
        XCTAssertNotNil(damaged.problem)
        damaged.addCollection(named: "C")
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "broken")
    }

    func testProjectCarriesTheLibraryMaterialsItUses() throws {
        let model = WorkbenchModel()
        let collection = model.materialLibrary.addCollection(named: "Shop")
        var used = steel()
        used.states = [MaterialState(name: "HT", values: [MaterialValueRecord(property: .yieldStrength, value: 700e6, basis: .minimum, source: "s"),
                                                          MaterialValueRecord(property: .tensileStrength, value: 800e6, basis: .minimum, source: "s")])]
        var unused = steel(); unused.name = "Unused"
        model.saveMaterial(used, in: .collection(collection)); model.saveMaterial(unused, in: .collection(collection))
        model.femSettings.materialID = used.states![0].id
        XCTAssertEqual(model.selectedFEMMaterial?.yieldStrengthPa, 700e6)
        XCTAssertEqual(model.usesOfMaterial(used), ["FEM"])
        model.linkUsedMaterials()
        XCTAssertEqual(model.project.linkedMaterials.map(\.id), [used.id])
        let data = try JSONEncoder().encode(model.project)
        let project = try JSONDecoder().decode(EngineeringProject.self, from: data)

        // Another Mac without this library.
        let other = WorkbenchModel()
        other.project = project
        other.femSettings.materialID = used.states![0].id
        XCTAssertEqual(other.selectedFEMMaterial?.yieldStrengthPa, 700e6)
        XCTAssertEqual(other.place(ofMaterial: used.id), .project)
        XCTAssertEqual(Set(model.availableMaterials.map(\.id)).count, model.availableMaterials.count)

        // Moving into the project keeps the choice.
        model.saveMaterial(used, in: .project)
        XCTAssertTrue(model.materialLibrary.collection(of: used.id) == nil)
        XCTAssertEqual(model.selectedFEMMaterial?.yieldStrengthPa, 700e6)
        XCTAssertEqual(Set(model.availableMaterials.map(\.id)).count, model.availableMaterials.count)
        model.deleteMaterial(used.id)
        XCTAssertNotEqual(model.femSettings.materialID, used.states![0].id)
    }

    // MARK: Other modules

    func testGearAndLaminateTakeLibraryValues() throws {
        var m = steel()
        XCTAssertNil(GearLibraryMaterial(m)); XCTAssertNil(PlyMaterial(m))
        m.gearContactLimitPa = 1400e6; m.gearBendingLimitPa = 450e6
        var load = GearLoadSettings()
        load.libraryMaterial = GearLibraryMaterial(m)
        XCTAssertEqual(load.contactLimit, 1400); XCTAssertEqual(load.bendingLimit, 450)
        XCTAssertEqual(try JSONDecoder().decode(GearLoadSettings.self, from: JSONEncoder().encode(load)), load)

        let ud = try XCTUnwrap(MaterialCatalog.material(catalogID: "composite.cfrp.ud").flatMap(PlyMaterial.init))
        XCTAssertEqual(ud.e1, 135_000); XCTAssertEqual(ud.g12, 5_000); XCTAssertEqual(ud.s, 70)
    }

    // MARK: Selection

    func testSelectionRanksByIndexAndSeparatesMissingData() throws {
        var light = steel(); light.name = "Light"; light.densityKgM3 = 2700; light.yieldStrengthPa = 300e6
        var weak = steel(); weak.name = "Weak"; weak.yieldStrengthPa = 100e6
        var unknown = steel(); unknown.name = "Unknown"; unknown.yieldStrengthPa = nil
        let heavy = steel()
        var s = MaterialSelection(requirements: [MaterialRequirement(property: .yieldStrength, value: 200e6)])
        let r = s.evaluate([weak, heavy, unknown, light])
        XCTAssertEqual(r.candidates.map(\.material.name), ["Light", "Test steel"])
        XCTAssertEqual(r.candidates[1].relative, (400.0 / 7850) / (300.0 / 2700), accuracy: 1e-9)
        XCTAssertEqual(r.rejected.first { $0.material.name == "Unknown" }?.isMissingData, true)
        XCTAssertEqual(r.rejected.first { $0.material.name == "Weak" }?.isMissingData, false)
        s.needsLowerBounds = true
        XCTAssertTrue(s.evaluate([heavy]).candidates.isEmpty)

        // On the guide line the index is constant.
        for goal in MaterialObjective.allCases where goal != .cheapStrongTie {
            var m = heavy; m.thermalConductivityWPerMK = 50; m.thermalExpansionPerK = 12e-6
            var rule = MaterialSelection(); rule.objective = goal
            let axes = goal.axes
            let line = try XCTUnwrap(rule.guide(through: m, x: axes.x, y: axes.y, xRange: m[axes.x]! / 2...m[axes.x]! * 2))
            func index(_ x: Double, _ y: Double) -> Double { var c = m; c[axes.x] = x; c[axes.y] = y; return goal.factors.reduce(1) { $0 * pow(c[$1.property]!, $1.exponent) } }
            XCTAssertEqual(index(line[0].x, line[0].y) / index(line[1].x, line[1].y), 1, accuracy: 1e-9, goal.rawValue)
        }
    }

    func testHotStrengthDecidesAtOperatingTemperature() throws {
        let s235 = try XCTUnwrap(MaterialCatalog.material(catalogID: "metal.steel.s235"))
        let cold = try XCTUnwrap(MaterialSelection.value(.yieldStrength, of: s235, at: 20)).value
        let hot = try XCTUnwrap(MaterialSelection.value(.yieldStrength, of: s235, at: 600))
        XCTAssertTrue(hot.isAtTemperature)
        // Proportional limit of EN 1993-1-2, as in the FEM.
        XCTAssertEqual(hot.value / cold, 0.18, accuracy: 0.001)
        var s = MaterialSelection(); s.operatingCelsius = 120
        let pla = try XCTUnwrap(MaterialCatalog.material(catalogID: "fff.pla"))
        XCTAssertEqual(s.evaluate([pla]).rejected.count, 1)
    }

    func testClassOutlineEnclosesItsPoints() {
        let points = AshbyChart.points(MaterialCatalog.all.filter { $0.category == .metals }, x: .density, y: .yieldStrength)
        let hull = AshbyChart.hull(points)
        XCTAssertEqual(hull.first, hull.last)
        XCTAssertEqual(hull.map(\.x).min()!, points.map(\.x).min()!, accuracy: 1e-6)
        XCTAssertEqual(hull.map(\.y).max()!, points.map(\.y).max()!, accuracy: 1e-6)
    }
}
