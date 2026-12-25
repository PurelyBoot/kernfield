import SwiftUI

struct AeroVariantsModule: WorkbenchModule {
    static let moduleID = "design.aeroVariants"
    let id = moduleID
    var title: String { L("Aero Variants") }
    var subtitle: String { L("Material edits → STL → CFD comparison") }
    let capabilities: Set<ModuleCapability> = [.geometry, .cfd, .optimization]
    var maturity: ModuleMaturity { .beta }

    func makeRootView() -> AnyView { AnyView(AeroVariantsModuleView()) }
}

extension WorkbenchModel {
    nonisolated static let aeroVariantsConfigurationKey = AeroVariantsModule.moduleID

    func createAeroVariantStudy() throws -> AeroVariantStudy {
        guard let fingerprint = activeGeometrySHA256, let box = geometryBoundingBox,
              !importedGeometryPath.isEmpty else {
            throw AeroVariantPipelineError.missingSTL
        }
        let solid = try aeroBaseSolid()
        let volume = Double(solid.solid.filter { $0 }.count) * solid.dx * solid.dy * solid.dz
        return AeroVariantStudy(
            name: project.name + " Aero",
            baseGeometryFingerprint: fingerprint,
            baseBounds: AeroBox(
                min: AeroVec3(x: box.minX, y: box.minY, z: box.minZ),
                max: AeroVec3(x: box.maxX, y: box.maxY, z: box.maxZ)),
            baseVolumeMm3: volume,
            densityKgM3: 2_700,
            variants: [AeroDesignVariant(name: L("Variant 1"))])
    }

    func aeroBaseSolid() throws -> VoxelSolid {
        if let solid = cachedImportedVoxelSolid { return solid.withoutPrintData }
        let mesh: STLMesh
        if let cachedImportedSTLMesh {
            mesh = cachedImportedSTLMesh
        } else {
            guard !importedGeometryPath.isEmpty else { throw AeroVariantPipelineError.missingSTL }
            mesh = try STLAnalyzer().parseSTL(at: importedGeometryPath)
            cachedImportedSTLMesh = mesh
        }
        return try AeroVariantGeometry.baseSolid(mesh: mesh,
            cellSizeMillimetres: max(0.2, femSettings.elementSizeMillimetres))
    }

    func prepareAeroVariants() throws {
        guard var study = aeroVariantStudy,
              study.baseGeometryFingerprint == activeGeometrySHA256 else {
            throw AeroVariantPipelineError.missingSTL
        }
        let base = try aeroBaseSolid()
        let workspace = caseWorkspace.workingRoot
            .appendingPathComponent("aero-\(project.id.uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        try AeroVariantPipeline.prepare(study: &study, base: base,
                                        workspace: workspace,
                                        macOpenFOAMPath: caseWorkspace.workingRoot.path)
        aeroVariantStudy = study
        optimizationStudy = AeroVariantPipeline.optimizationStudy(from: study)
        if projectBundleURL != nil { try saveProject() }
    }

    func refreshAeroVariantResults() throws {
        guard var study = aeroVariantStudy else { return }
        AeroVariantPipeline.ingestForceCoeffs(study: &study,
            settings: AeroVariantPipeline.cfdSettings(from: study, base: cfdSettings))
        aeroVariantStudy = study
        optimizationStudy = AeroVariantPipeline.optimizationStudy(from: study)
        if projectBundleURL != nil { try saveProject() }
    }
}

private struct AeroVariantsModuleView: View {
    @Environment(WorkbenchModel.self) private var model
    @State private var status = ""
    @State private var editName = ""
    @State private var editSize = 10.0
    @State private var editX = 0.0
    @State private var editY = 0.0
    @State private var editZ = 0.0
    @State private var editKind = AeroEditKind.add

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(L("Aero Variants"))
                    .font(.largeTitle.weight(.semibold))
                    .accessibilityIdentifier("aero.module.title")
                    .accessibilityAddTraits(.isHeader)
                Text(L("Create material edits, prepare a CFD case for each variant, then compare coefficients."))
                    .foregroundStyle(.secondary)

                if let study = model.aeroVariantStudy {
                    if study.baseGeometryFingerprint != model.activeGeometrySHA256 {
                        Label(L("The source geometry changed. Start a new study for this geometry."), systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                        Button(L("New study"), action: newStudy)
                            .accessibilityIdentifier("aero.newStudy")
                    } else {
                        studyEditor(study)
                    }
                } else {
                    Text(L("Import or create an STL body to start a variant study."))
                    Button(L("New study"), action: newStudy)
                        .disabled(model.activeGeometrySHA256 == nil)
                        .accessibilityIdentifier("aero.newStudy")
                }
                if !status.isEmpty {
                    Text(status).font(.caption).textSelection(.enabled)
                        .accessibilityIdentifier("aero.status")
                }
            }
            .padding(20)
            .frame(maxWidth: 950, alignment: .leading)
        }
        .accessibilityIdentifier("aero.module.root")
    }

    @ViewBuilder
    private func studyEditor(_ study: AeroVariantStudy) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                TextField(L("Study name"), text: field(\.name))
                    .accessibilityIdentifier("aero.study.name")
                Button(L("Add variant")) {
                    model.aeroVariantStudy?.variants.append(AeroDesignVariant(name: L("Variant \(study.variants.count + 1)")))
                    persist()
                }
                .accessibilityIdentifier("aero.addVariant")
            }
            HStack {
                numeric(L("Material density kg/m³"), keyPath: \.densityKgM3)
                Menu(L("From Materials")) {
                    ForEach(MaterialCategory.allCases) { category in
                        Menu(category.title) {
                            ForEach(model.availableMaterials.filter { $0.category == category }) { material in
                                Button(material.name) {
                                    model.aeroVariantStudy?.densityKgM3 = material.densityKgM3
                                    model.aeroVariantStudy?.results = []
                                    persist()
                                }
                            }
                        }
                    }
                }
                .fixedSize()
                numeric(L("Flow m/s"), keyPath: \.flowVelocityMps)
                numeric(L("Air density kg/m³"), keyPath: \.flowDensityKgM3)
                numeric(L("Angle of attack °"), keyPath: \.angleOfAttackDegrees)
            }
            ForEach(study.variants) { variant in
                GroupBox(variant.name) {
                    VStack(alignment: .leading, spacing: 8) {
                        TextField(L("Variant name"), text: variantName(variant.id))
                            .accessibilityIdentifier("aero.variant.name.\(variant.id.uuidString)")
                        ForEach(variant.edits) { edit in
                            HStack {
                                Text(edit.kind == .add ? L("Add") : L("Remove"))
                                Text(edit.name)
                                Spacer()
                                Button(L("Delete"), role: .destructive) {
                                    mutate(variant.id) { $0.edits.removeAll { $0.id == edit.id } }
                                }
                                .accessibilityLabel("\(L("Delete")) \(edit.name)")
                            }
                        }
                        HStack {
                            TextField(L("Edit name"), text: $editName)
                                .accessibilityIdentifier("aero.edit.name")
                            Picker(L("Operation"), selection: $editKind) {
                                Text(L("Add")).tag(AeroEditKind.add)
                                Text(L("Remove")).tag(AeroEditKind.remove)
                            }.frame(width: 135)
                            .accessibilityIdentifier("aero.edit.kind")
                            TextField(L("Box size mm"), value: $editSize, format: .number).frame(width: 90)
                                .accessibilityIdentifier("aero.edit.size")
                            TextField("X", value: $editX, format: .number).frame(width: 65)
                                .accessibilityLabel(L("Edit centre X"))
                                .accessibilityIdentifier("aero.edit.x")
                            TextField("Y", value: $editY, format: .number).frame(width: 65)
                                .accessibilityLabel(L("Edit centre Y"))
                                .accessibilityIdentifier("aero.edit.y")
                            TextField("Z", value: $editZ, format: .number).frame(width: 65)
                                .accessibilityLabel(L("Edit centre Z"))
                                .accessibilityIdentifier("aero.edit.z")
                            Button(L("Add edit")) { addEdit(to: variant.id) }
                                .disabled(editSize <= 0 || !editSize.isFinite)
                                .accessibilityIdentifier("aero.addEdit")
                        }
                        if let evaluation = AeroVariantModel.evaluateAll(study).first(where: { $0.variantId == variant.id }) {
                            Text(L("Mass: \(evaluation.massKg.formatted()) kg · Δm: \(evaluation.massDeltaKg.formatted()) kg"))
                                .font(.caption)
                                .accessibilityIdentifier("aero.variant.mass.\(variant.id.uuidString)")
                            ForEach(evaluation.issues.indices, id: \.self) { i in
                                Text(evaluation.issues[i].message).font(.caption).foregroundStyle(.orange)
                            }
                        }
                        if let result = study.results.first(where: { $0.variantId == variant.id }) {
                            Text("CFD: \(result.status.rawValue) · Cd: \(result.cd.map { $0.formatted() } ?? "—") · Cl: \(result.cl.map { $0.formatted() } ?? "—")")
                                .accessibilityLabel("CFD \(result.status.rawValue), Cd \(result.cd.map { $0.formatted() } ?? "—"), Cl \(result.cl.map { $0.formatted() } ?? "—")")
                                .accessibilityIdentifier("aero.variant.result.\(variant.id.uuidString)")
                            if let path = result.cfdCasePath { Text(path).font(.caption2).textSelection(.enabled) }
                        }
                        Button(L("Delete variant"), role: .destructive) {
                            model.aeroVariantStudy?.variants.removeAll { $0.id == variant.id }
                            model.aeroVariantStudy?.results.removeAll { $0.variantId == variant.id }
                            persist()
                        }
                        .accessibilityIdentifier("aero.deleteVariant.\(variant.id.uuidString)")
                    }.padding(8)
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel("\(L("Variant")) \(variant.name)")
                .accessibilityIdentifier("aero.variant.\(variant.id.uuidString)")
            }
            HStack {
                Button(L("Prepare STL and CFD cases")) {
                    do { try model.prepareAeroVariants(); status = L("Variant cases prepared.") }
                    catch { status = error.localizedDescription }
                }.disabled(study.variants.isEmpty)
                .accessibilityIdentifier("aero.prepareCases")
                Button(L("Read CFD results")) {
                    do { try model.refreshAeroVariantResults(); status = L("CFD results refreshed.") }
                    catch { status = error.localizedDescription }
                }.disabled(study.results.isEmpty)
                .accessibilityIdentifier("aero.readResults")
                Button(L("Send to Optimization")) {
                    model.optimizationStudy = AeroVariantPipeline.optimizationStudy(from: study)
                    model.selection = .module("design.optimization")
                }
                .accessibilityIdentifier("aero.sendOptimization")
            }
        }
    }

    private func field(_ keyPath: WritableKeyPath<AeroVariantStudy, String>) -> Binding<String> {
        Binding(get: { model.aeroVariantStudy?[keyPath: keyPath] ?? "" },
                set: { model.aeroVariantStudy?[keyPath: keyPath] = $0; persist() })
    }

    private func numeric(_ title: String, keyPath: WritableKeyPath<AeroVariantStudy, Double>) -> some View {
        TextField(title, value: Binding(
            get: { model.aeroVariantStudy?[keyPath: keyPath] ?? 0 },
                set: {
                    model.aeroVariantStudy?[keyPath: keyPath] = $0
                    model.aeroVariantStudy?.results = []
                    persist()
                }), format: .number)
        .frame(minWidth: 100)
    }

    private func variantName(_ id: UUID) -> Binding<String> {
        Binding(get: { model.aeroVariantStudy?.variants.first(where: { $0.id == id })?.name ?? "" },
                set: { name in mutate(id) { $0.name = name } })
    }

    private func mutate(_ id: UUID, _ action: (inout AeroDesignVariant) -> Void) {
        guard let index = model.aeroVariantStudy?.variants.firstIndex(where: { $0.id == id }) else { return }
        action(&model.aeroVariantStudy!.variants[index])
        model.aeroVariantStudy?.results = []
        persist()
    }

    private func addEdit(to id: UUID) {
        let edit = AeroMaterialEdit(name: editName.isEmpty ? L("Box edit") : editName,
            kind: editKind, shape: .box(sizeMm: AeroVec3(x: editSize, y: editSize, z: editSize)),
            centerMm: AeroVec3(x: editX, y: editY, z: editZ))
        mutate(id) { $0.edits.append(edit) }
        editName = ""
    }

    private func newStudy() {
        do { model.aeroVariantStudy = try model.createAeroVariantStudy(); persist(); status = "" }
        catch { status = error.localizedDescription }
    }

    private func persist() {
        guard model.projectBundleURL != nil else { return }
        do { try model.saveProject() } catch { status = error.localizedDescription }
    }
}
