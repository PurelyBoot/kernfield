import simd
import XCTest
@testable import Kernfield___Open_Engineering_Workbench

/// Import STEP → edit in CAD → choose the mesh quality → work mesh.
@MainActor
final class STEPInCADTests: XCTestCase {
    private var folder: URL!
    private var bundle: URL!

    override func setUp() async throws {
        try requireGmsh()
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("KernfieldSTEPInCAD-\(UUID().uuidString)")
        bundle = folder.appendingPathComponent("p.kernfield")
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
    }

    override func tearDown() async throws { if let folder { try? FileManager.default.removeItem(at: folder) } }

    /// 100 × 50 × 20 box and, 200 mm away, a cylinder Ø 30 × 50.
    private func twoPartSTEP() throws -> URL {
        var cylinder = CADFeature.primitive(.cylinder)
        cylinder.parameters["x"] = 200
        var document = CADPartDocument.standard
        document.features = [CADFeature.primitive(.box), cylinder]
        let url = folder.appendingPathComponent("two parts.step")
        try OpenCASCADEBRepService.exportSTEP(document: document, projectBundleURL: nil, to: url, schema: .ap214)
        return url
    }

    private func volume(_ body: CADBRepPreview.Body) -> Double {
        var sum = 0.0
        for i in stride(from: 0, to: body.positions.count, by: 3) {
            let a = SIMD3<Double>(body.positions[i]), b = SIMD3<Double>(body.positions[i + 1]), c = SIMD3<Double>(body.positions[i + 2])
            sum += simd_dot(a, simd_cross(b, c)) / 6
        }
        return abs(sum)
    }

    func testEverySolidBecomesItsOwnBody() throws {
        let features = try STEPForCAD.prepare(
            masterURL: twoPartSTEP(), bundleURL: bundle, displayName: "two parts", selection: nil,
            partNames: ["Plate", "Pin"], unitScale: 1
        )
        XCTAssertEqual(features.map(\.name), ["Plate", "Pin"])
        var document = CADPartDocument.standard
        document.features = features
        var preview = try OpenCASCADEBRepService.evaluatePreview(document: document, projectBundleURL: bundle)
        XCTAssertEqual(preview.bodies.count, 2)
        XCTAssertEqual(volume(try XCTUnwrap(preview.bodies.first { $0.featureID == features[0].id })), 100_000, accuracy: 1)

        // Suppressing one leaves only the other, also in the exported STEP.
        document.features[0].isEnabled = false
        preview = try OpenCASCADEBRepService.evaluatePreview(document: document, projectBundleURL: bundle)
        XCTAssertEqual(preview.bodies.map(\.featureID), [features[1].id])
        let out = folder.appendingPathComponent("pin.step")
        try OpenCASCADEBRepService.exportSTEP(document: document, projectBundleURL: bundle, to: out, schema: .ap214)
        XCTAssertEqual(try OpenCASCADEBRepService.cacheImportedBodies(stepURL: out), 1)
    }

    func testScaleKeepsPlanesAndWorksWithoutTheCache() throws {
        let features = try STEPForCAD.prepare(
            masterURL: twoPartSTEP(), bundleURL: bundle, displayName: "scaled", selection: nil, partNames: [], unitScale: 10
        )
        var document = CADPartDocument.standard
        document.features = [features[0]]
        for useCache in [true, false] {
            if !useCache {
                let step = bundle.appendingPathComponent(try XCTUnwrap(features[0].sourcePath))
                try FileManager.default.removeItem(at: OpenCASCADEBRepService.bodyCacheURL(for: step))
            }
            let preview = try OpenCASCADEBRepService.evaluatePreview(document: document, projectBundleURL: bundle)
            XCTAssertEqual(volume(preview.bodies[0]), 1e8, accuracy: 1e3)
            XCTAssertEqual(preview.edges.count, 12)
            XCTAssertTrue(preview.faces.allSatisfy { $0.reference.workplane != nil }, "faces stay flat and can carry a sketch")
        }
    }

    func testManyBodiesStayOneFeature() {
        let one = STEPForCAD.features(count: STEPForCAD.maximumSeparateBodies + 1, displayName: "car", partNames: [], path: "p", unitScale: 1)
        XCTAssertEqual(one.count, 1)
        XCTAssertNil(one[0].parameters["solid"])
        let numbered = STEPForCAD.features(count: 2, displayName: "car", partNames: ["1", "Hub"], path: "p", unitScale: 1)
        XCTAssertNotEqual(numbered[0].name, "1")
        XCTAssertEqual(numbered[1].name, "Hub")
    }

    /// The way through the app: sheet → CAD → remove a part and cut → sheet → work mesh.
    func testImportEditAndMeshThroughTheModel() async throws {
        let model = WorkbenchModel(computeSettings: ComputeSettings(defaults: UserDefaults(suiteName: "KernfieldSTEPInCAD")!), workingRootOverride: folder)
        model.projectBundleURL = bundle
        model.cadDocument = .standard
        model.cadDocument.features = [CADFeature.primitive(.sphere)]
        model.startSTEPImport(from: try twoPartSTEP(), projectBundleURL: bundle)
        await idle(model)
        XCTAssertNotNil(model.pendingSTEPImport, model.stepImportFailure ?? "")
        let master = try XCTUnwrap(model.pendingSTEPImport?.masterURL)

        model.openPendingSTEPInCAD()
        await idle(model)
        XCTAssertNil(model.pendingSTEPImport, model.stepImportStatusText)
        XCTAssertFalse(model.isPresentingSTEPImportSheet)
        XCTAssertTrue(model.cadStudioRequested)
        XCTAssertFalse(FileManager.default.fileExists(atPath: master.path), "the draft copy is gone")
        XCTAssertTrue(model.project.geometryReferences.isEmpty, "nothing is tessellated yet")
        XCTAssertFalse(model.cadDocument.features[0].isEnabled)
        XCTAssertEqual(model.cadDocument.features.count, 3)

        // Remove the pin, cut a 20 × 50 × 20 slot out of the plate.
        model.cadDocument.features.removeLast()
        var tool = CADFeature.primitive(.box)
        tool.parameters["length"] = 20
        var cut = CADFeature.primitive(.boolean)
        cut.parameters["operation"] = 1
        cut.sourceFeatureID = model.cadDocument.features[1].id
        cut.secondaryFeatureID = tool.id
        model.cadDocument.features += [tool, cut]
        model.meshCADPart()
        await idle(model)
        let pending = try XCTUnwrap(model.pendingSTEPImport, model.stepImportFailure ?? "")
        XCTAssertTrue(pending.isFromCAD)
        XCTAssertEqual(pending.unitScale, 1)
        model.confirmPendingSTEPImport()
        await idle(model)
        XCTAssertNil(model.pendingSTEPImport, model.stepImportStatusText)
        XCTAssertTrue(model.cadStudioCloseRequested)
        let reference = try XCTUnwrap(model.project.geometryReferences.last)
        let mesh = try STLAnalyzer().parseSTL(at: bundle.appendingPathComponent(reference.relativePath).path)
        XCTAssertEqual(mesh.boundingBox.length, 100, accuracy: 0.01)
        XCTAssertEqual(mesh.boundingBox.height, 20, accuracy: 0.01)
        XCTAssertNotNil(reference.masterRelativePath)
        let faces = try XCTUnwrap(STEPFaceCatalog.load(forSTL: bundle.appendingPathComponent(reference.relativePath)))
        XCTAssertEqual(faces.faces.count, 12, "two blocks, six CAD faces each")

        // An existing part can be edited too.
        model.editGeometryInCAD(reference)
        await idle(model)
        XCTAssertEqual(model.cadDocument.features.filter { $0.isEnabled && $0.kind == .importedBody }.count, 2)
        XCTAssertEqual(model.project.geometryReferences.count, 1)
    }

    private func idle(_ model: WorkbenchModel) async {
        for _ in 0..<1200 where model.stepImportJob != nil { try? await Task.sleep(for: .milliseconds(50)) }
    }

    /// Real files: names must sit on the right bodies. KERNFIELD_STEP_CHECK=a.stp:b.stp
    func testRealFiles() throws {
        let paths = (ProcessInfo.processInfo.environment["KERNFIELD_STEP_CHECK"] ?? "").split(separator: ":").map(String.init)
        try XCTSkipIf(paths.isEmpty, "KERNFIELD_STEP_CHECK is not set")
        for path in paths {
            let url = URL(fileURLWithPath: path)
            let stl = folder.appendingPathComponent("\(url.lastPathComponent).stl")
            let structure = try OCCSTEPTessellator.readStructure(masterURL: url, previewSTL: stl)
            var start = Date()
            let features = try STEPForCAD.prepare(
                masterURL: url, bundleURL: bundle, displayName: url.deletingPathExtension().lastPathComponent,
                selection: nil, partNames: structure.parts.map(\.name), unitScale: 1
            )
            let prepared = Date().timeIntervalSince(start)
            var document = CADPartDocument.standard
            document.features = features
            start = Date()
            let preview = try OpenCASCADEBRepService.evaluatePreview(document: document, projectBundleURL: bundle)
            let evaluated = Date().timeIntervalSince(start)
            var matched = 0
            if features.count == structure.partCount {
                let mesh = try STLAnalyzer().parseSTL(at: stl.path)
                let offsets = structure.partTriangleOffsets
                for (index, feature) in features.enumerated() {
                    var low = SIMD3<Double>(repeating: .infinity), high = -low
                    for triangle in offsets[index]..<offsets[index + 1] {
                        let v = STLFaceClusterer.triangleVertices(mesh: mesh, triangle: triangle)
                        for p in [SIMD3(v.0.0, v.0.1, v.0.2), SIMD3(v.1.0, v.1.1, v.1.2), SIMD3(v.2.0, v.2.1, v.2.2)] { low = simd_min(low, p); high = simd_max(high, p) }
                    }
                    guard let body = preview.bodies.first(where: { $0.featureID == feature.id }) else { continue }
                    let points = body.positions.map { SIMD3<Double>($0) }
                    let centre = (points.reduce(points[0], simd_min) + points.reduce(points[0], simd_max)) / 2
                    if simd_distance(centre, (low + high) / 2) < 0.05 * simd_distance(low, high) + 0.2 { matched += 1 }
                }
            }
            print("[cad] solids \(features.count) parts \(structure.partCount) bodies \(preview.bodies.count) matched \(matched) prepare \(prepared) s evaluate \(evaluated) s")
        }
    }
}
