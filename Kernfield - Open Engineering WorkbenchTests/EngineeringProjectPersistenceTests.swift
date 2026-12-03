//
//  EngineeringProjectPersistenceTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//

import XCTest
@testable import Kernfield___Open_Engineering_Workbench

final class EngineeringProjectPersistenceTests: XCTestCase {
    private var temporaryDirectory: URL!
    private var store: ProjectStore!

    override func setUpWithError() throws {
        temporaryDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("KernfieldTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
        store = ProjectStore()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: temporaryDirectory)
        temporaryDirectory = nil
        store = nil
    }

    func testCreateSaveAndReloadRoundTrip() throws {
        var created = try store.createNew(named: "Upright Study", at: temporaryDirectory)
        XCTAssertTrue(created.bundleURL.pathExtension == ProjectStore.bundleExtension)

        created.project.geometryReferences.append(
            GeometryReference(
                displayName: "upright_work.stl",
                relativePath: "geometry/upright_work.stl",
                formatHint: "step",
                masterRelativePath: "geometry/upright.step"
            )
        )
        let printReference = GeometryReference(
            displayName: "upright_print.stl",
            relativePath: "geometry/upright_print.stl",
            formatHint: "bgcode",
            voxelRelativePath: "geometry/upright_print.voxels.json"
        )
        created.project.geometryReferences.append(printReference)
        created.project.cfdGeometryID = printReference.id
        created.project.femGeometryID = created.project.geometryReferences[0].id
        created.project.customMaterials.append(
            EngineeringMaterial(
                name: "Al 7075 custom blend",
                category: .metals,
                family: "Aluminium",
                densityKgM3: 2810,
                youngsModulusPa: 71.7e9,
                poissonsRatio: 0.33,
                yieldStrengthPa: 500e6,
                ultimateTensileStrengthPa: 570e6
            )
        )
        created.project.analyses.append(
            AnalysisRecord(
                name: "External aero",
                moduleID: "cfd.openfoam",
                status: .completed,
                caseDirectoryPath: "/Users/test/Kernfield/DemoCase"
            )
        )

        try store.save(created.project, to: created.bundleURL)
        let loaded = try store.load(from: created.bundleURL)

        XCTAssertEqual(loaded.name, "Upright Study")
        XCTAssertEqual(loaded.geometryReferences.count, 2)
        XCTAssertEqual(loaded.geometryReferences.first?.displayName, "upright_work.stl")
        XCTAssertEqual(loaded.geometryReferences.first?.masterRelativePath, "geometry/upright.step")
        XCTAssertEqual(loaded.cfdGeometryID, printReference.id)
        XCTAssertEqual(loaded.femGeometryID, created.project.geometryReferences[0].id)
        XCTAssertTrue(loaded.customMaterials.contains(where: { $0.name == "Al 7075 custom blend" }))
        XCTAssertTrue(loaded.materials.contains(where: { $0.catalogID == "metal.aluminium.6061-t6" }))
        XCTAssertEqual(loaded.analyses.first?.moduleID, "cfd.openfoam")
        XCTAssertEqual(loaded.analysisCasePath(moduleID: "cfd.openfoam"), "/Users/test/Kernfield/DemoCase")
        XCTAssertEqual(loaded.id, created.project.id)
    }

    func testRecordAnalysisCasePreservesOtherCasePaths() {
        var project = EngineeringProject.blank(named: "Benchy")
        project.recordAnalysisCase(
            moduleID: "cfd.openfoam",
            name: "Benchy_cfd",
            caseDirectoryPath: "/tmp/a",
            status: .ready
        )
        project.recordAnalysisCase(
            moduleID: "cfd.openfoam",
            name: "Benchy_cfd",
            caseDirectoryPath: "/tmp/b",
            status: .completed
        )
        XCTAssertEqual(project.analyses.count, 2)
        XCTAssertEqual(project.analysisCasePath(moduleID: "cfd.openfoam"), "/tmp/b")
        XCTAssertEqual(project.analyses.first?.status, .ready)
        XCTAssertEqual(project.analyses.last?.status, .completed)
        let id = project.analyses.last?.id
        project.recordAnalysisCase(moduleID: "cfd.openfoam", name: "Updated B", caseDirectoryPath: "/tmp/b", status: .failed)
        XCTAssertEqual(project.analyses.count, 2)
        XCTAssertEqual(project.analyses.last?.id, id)
        XCTAssertEqual(project.analyses.last?.status, .failed)
    }

    func testAnalysisCasePathFallsBackToNotes() {
        var project = EngineeringProject.blank(named: "Legacy")
        project.analyses.append(
            AnalysisRecord(
                name: "old",
                moduleID: "cfd.openfoam",
                status: .completed,
                notes: "/Users/example/Kernfield/Test-07_3dbenchy"
            )
        )
        XCTAssertEqual(
            project.analysisCasePath(moduleID: "cfd.openfoam"),
            "/Users/example/Kernfield/Test-07_3dbenchy"
        )
    }

    func testCreateCannotOverwriteExistingProject() throws {
        let created = try store.createNew(named: "Existing", at: temporaryDirectory)
        XCTAssertThrowsError(try store.createNew(named: "Existing", at: temporaryDirectory))
        XCTAssertEqual(try store.load(from: created.bundleURL).id, created.project.id)
    }

    func testSchemaMigrationAndUnknownModuleConfigurationRoundTrip() throws {
        let project = EngineeringProject.blank(named: "Legacy")
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(project)) as? [String: Any])
        json.removeValue(forKey: "schemaVersion")
        json.removeValue(forKey: "moduleConfigurations")
        var loaded = try JSONDecoder().decode(EngineeringProject.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertEqual(loaded.schemaVersion, EngineeringProject.currentSchemaVersion)
        XCTAssertTrue(loaded.moduleConfigurations.isEmpty)
        loaded.moduleConfigurations["future.module"] = try ProjectModuleConfiguration(["label": "kept"])
        let reloaded = try JSONDecoder().decode(EngineeringProject.self, from: JSONEncoder().encode(loaded))
        XCTAssertEqual(try reloaded.moduleConfigurations["future.module"]?.decode([String: String].self), ["label": "kept"])
        json["schemaVersion"] = 999
        XCTAssertThrowsError(try JSONDecoder().decode(EngineeringProject.self, from: JSONSerialization.data(withJSONObject: json)))
    }

    func testLoadMissingBundleThrows() {
        let missing = temporaryDirectory.appendingPathComponent("missing.kernfield")
        XCTAssertThrowsError(try store.load(from: missing)) { error in
            guard let storeError = error as? ProjectStoreError,
                  case .bundleNotFound = storeError else {
                return XCTFail("Expected bundleNotFound, got \(error)")
            }
        }
    }

    func testMaterialCatalogHasExpectedFamilies() {
        XCTAssertFalse(MaterialCatalog.all.isEmpty)
        XCTAssertTrue(MaterialCatalog.all.contains { $0.family == "Aluminium" })
        XCTAssertTrue(MaterialCatalog.all.contains { $0.family == "Steel" })
        XCTAssertTrue(MaterialCatalog.all.contains { $0.category == .plasticsFFF && $0.name.contains("PLA") })
        XCTAssertTrue(MaterialCatalog.all.contains { $0.category == .composites && $0.isAnisotropic })
    }
}
