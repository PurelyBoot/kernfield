import XCTest
@testable import Kernfield___Open_Engineering_Workbench

@MainActor
final class AnalysisProvenanceTests: XCTestCase {
    private var root: URL!
    private var defaultsSuiteName: String!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defaultsSuiteName = TemporaryDefaults.makeSuiteName("analysisProvenance")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
        TemporaryDefaults.remove(suiteName: defaultsSuiteName)
    }

    private func makeModel() -> WorkbenchModel {
        let settings = ComputeSettings(defaults: UserDefaults(suiteName: defaultsSuiteName)!)
        settings.archivePath = root.appendingPathComponent("archive", isDirectory: true).path
        settings.macPath = settings.archivePath
        settings.remotePath = "/home/ubuntu/Kernfield-tests"
        return WorkbenchModel(computeSettings: settings, workingRootOverride: root.appendingPathComponent("working"))
    }

    private func model() throws -> WorkbenchModel {
        let model = makeModel()
        model.disposeGeometryFile = { try FileManager.default.removeItem(at: $0) }
        try model.createProject(named: "Provenance", in: root)
        return model
    }

    private func importPart(_ name: String, into model: WorkbenchModel) throws -> GeometryReference {
        let bundle = try XCTUnwrap(model.projectBundleURL)
        let source = root.appendingPathComponent(name + ".stl")
        try """
        solid part
        facet normal 0 0 1
        outer loop
        vertex 0 0 0
        vertex 1 0 0
        vertex 0 1 0
        endloop
        endfacet
        endsolid part
        """.write(to: source, atomically: true, encoding: .utf8)
        let imported = try GeometryImportService().importSTL(from: source, intoProjectBundle: bundle)
        model.applyImportedGeometry(imported, projectBundleURL: bundle)
        return try XCTUnwrap(model.activeGeometryReference)
    }

    func testGeometrySwitchRestoresDraftsAndNeverLoadsOtherGeometryCase() throws {
        let model = try model()
        let a = try importPart("A", into: model)
        model.cfdSettings.inletVelocity = 17
        model.femSettings.elementSizeMillimetres = 2.5
        let caseA = try CaseDirectoryAllocator.create(in: root, name: "case-A")
        try "mesh".write(to: caseA.appendingPathComponent("mesh.msh"), atomically: true, encoding: .utf8)
        model.project.recordAnalysisCase(moduleID: "fem.calculix", name: "A", caseDirectoryPath: caseA.path, geometryID: a.id)
        model.calculiXCasePath = caseA.path
        model.topoDensityField = [1]
        let b = try importPart("B", into: model)
        XCTAssertTrue(model.calculiXCasePath.isEmpty)
        XCTAssertNil(model.topoDensityField)
        model.cfdSettings.inletVelocity = 42
        model.activateGeometryReference(a)
        XCTAssertEqual(model.activeGeometryReference?.id, a.id)
        // Archived cases are viewed in place; they are copied into the local
        // work folder only when a compute step needs them.
        let restoredCase = model.calculiXCasePath
        XCTAssertEqual(restoredCase, caseA.path)
        XCTAssertFalse(model.caseWorkspace.containsWorkingCase(restoredCase))
        XCTAssertTrue(FileManager.default.fileExists(atPath: URL(fileURLWithPath: restoredCase).appendingPathComponent("mesh.msh").path))
        XCTAssertEqual(model.cfdSettings.inletVelocity, 17)
        XCTAssertEqual(model.femSettings.elementSizeMillimetres, 2.5)
        model.activateGeometryReference(b)
        XCTAssertTrue(model.calculiXCasePath.isEmpty)
        XCTAssertEqual(model.cfdSettings.inletVelocity, 42)
        let reopened = makeModel()
        try reopened.openProject(at: XCTUnwrap(model.projectBundleURL))
        XCTAssertEqual(reopened.activeGeometryReference?.id, b.id)
        XCTAssertTrue(reopened.calculiXCasePath.isEmpty)
        XCTAssertEqual(reopened.cfdSettings.inletVelocity, 42)
    }

    func testFailedGeometryLoadKeepsCurrentGeometryAndCase() throws {
        let model = try model()
        let a = try importPart("A", into: model)
        let bad = GeometryReference(displayName: "Bad", relativePath: "missing.stl")
        model.project.geometryReferences.append(bad)
        model.activateGeometryReference(bad)
        XCTAssertEqual(model.activeGeometryReference?.id, a.id)
        XCTAssertEqual(model.project.activeGeometryID, a.id)
        XCTAssertTrue(model.statusMessage.contains("Missing"))
    }

    func testGeometryCannotChangeDuringComputation() throws {
        let model = try model()
        let a = try importPart("A", into: model)
        _ = try importPart("B", into: model)
        let currentID = model.activeGeometryReference?.id
        model.isComputeBusy = true
        model.activateGeometryReference(a)
        model.removeGeometryReference(a)
        XCTAssertEqual(model.activeGeometryReference?.id, currentID)
        XCTAssertEqual(model.project.geometryReferences.count, 2)
    }

    func testLegacyCasesAreNotGuessedAcrossMultipleGeometries() {
        let a = GeometryReference(displayName: "A", relativePath: "a.stl")
        let b = GeometryReference(displayName: "B", relativePath: "b.stl")
        var project = EngineeringProject(name: "Legacy", geometryReferences: [a, b])
        project.recordAnalysisCase(moduleID: "fem.calculix", name: "Unknown", caseDirectoryPath: "/tmp/unknown")
        XCTAssertNil(project.analysisForGeometry(moduleID: "fem.calculix", geometryID: a.id))
        project.geometryReferences = [a]
        XCTAssertNotNil(project.analysisForGeometry(moduleID: "fem.calculix", geometryID: a.id))
    }

    func testSourceAndSettingsMismatchInvalidateResultProvenance() throws {
        let model = try model()
        let geometry = try importPart("A", into: model)
        model.ensureFEMMaterialSelection()
        model.project.recordAnalysisCase(moduleID: "fem.calculix", name: "A", caseDirectoryPath: root.path, geometryID: geometry.id)
        model.calculiXCasePath = root.path
        model.project.analyses[0].geometrySHA256 = model.activeGeometrySHA256
        let inputs = try model.currentInputConfiguration(moduleID: "fem.calculix")
        model.project.analyses[0].resultConfiguration = inputs
        XCTAssertNil(model.resultInputWarning(moduleID: "fem.calculix"))
        model.femSettings.gravityMagnitude += 1
        XCTAssertNotNil(model.resultInputWarning(moduleID: "fem.calculix"))
        model.femSettings.gravityMagnitude -= 1
        XCTAssertNil(model.resultInputWarning(moduleID: "fem.calculix"))
        try "changed".write(toFile: model.importedGeometryPath, atomically: true, encoding: .utf8)
        XCTAssertFalse(model.verifyCaseGeometry(moduleID: "fem.calculix"))
        XCTAssertNotNil(model.resultInputWarning(moduleID: "fem.calculix"))
        // A second attempt must not bless a changed file while retaining stale voxel data.
        XCTAssertFalse(model.verifyCaseGeometry(moduleID: "fem.calculix"))
    }

    func testRemeshInvalidatesPreviouslySolvedConfiguration() throws {
        let model = try model()
        let geometry = try importPart("A", into: model)
        model.project.recordAnalysisCase(moduleID: "fem.calculix", name: "A", caseDirectoryPath: root.path, geometryID: geometry.id)
        model.project.analyses[0].resultConfiguration = try model.currentInputConfiguration(moduleID: "fem.calculix")
        try model.recordPreparedInputs(moduleID: "fem.calculix")
        XCTAssertNil(model.project.analyses[0].resultConfiguration)
        XCTAssertEqual(model.project.analyses[0].status, .ready)
    }

    func testCaseDirectoriesPreserveExistingFilesAndAllocateVersions() throws {
        let first = try CaseDirectoryAllocator.create(in: root, name: "sample")
        let results = first.appendingPathComponent("job.frd")
        try "original results".write(to: results, atomically: true, encoding: .utf8)
        let second = try CaseDirectoryAllocator.create(in: root, name: "sample")
        XCTAssertEqual(first.lastPathComponent, "sample")
        XCTAssertEqual(second.lastPathComponent, "sample_v001")
        XCTAssertEqual(try String(contentsOf: results, encoding: .utf8), "original results")
    }

    func testGeometryFingerprintIsContentBased() throws {
        let a = root.appendingPathComponent("a.stl"), b = root.appendingPathComponent("b.stl")
        try Data("abc".utf8).write(to: a)
        try FileManager.default.copyItem(at: a, to: b)
        XCTAssertEqual(try GeometryFingerprint.sha256(at: a), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        XCTAssertEqual(try GeometryFingerprint.sha256(at: a), try GeometryFingerprint.sha256(at: b))
    }
}
