//
//  ThermalModuleView.swift
//  Kernfield - Open Engineering Workbench
//

import Charts
import SwiftUI

extension ThermalWorkbenchStep: CaseWorkflowStep {
    var stepIndex: Int { rawValue }
    var stepTitle: String { title }
    var stepSystemImage: String { "circle.grid.2x2" }
}

struct ThermalModuleView: View {
    @Environment(WorkbenchModel.self) private var model
    @State private var isPickingSurface = false
    @State private var surfaceConditionKind: ThermalSurfaceConditionKind = .heatFlux
    @State private var selectedSurfaceBodyID: UUID?
    @State private var highlightedSurfaceTriangles: [Int] = []

    private var isSimple: Bool { model.experienceSettings.level.usesSimpleChoices }

    private var simpleModeNote: some View {
        CaseSimpleModeNote { model.experienceSettings.level = .advanced }
    }

    var body: some View {
        @Bindable var model = model

        CaseWorkflowScaffold(
            steps: ThermalWorkbenchStep.allCases,
            selection: $model.thermalStep,
            status: { CaseStepCheck.status(of: thermalChecks($0)) },
            footer: { step in
                let checks = thermalChecks(step)
                return CaseStepFooterState(
                    canContinue: !checks.contains(where: { $0.state == .fail }),
                    hint: checks.first(where: { $0.state == .fail })?.detail
                )
            },
            // The model-scope note is always shown on the step; it is not an input to fix.
            checks: { thermalChecks($0).filter { $0.id != "model" } },
            launchStep: .run,
            launchSummary: { thermalLaunchSummary },
            header: { VStack(alignment: .leading, spacing: 4) {
                Text("Thermal").font(.largeTitle.weight(.semibold))
                Text("Lumped multi-body networks and 3D heat conduction with CalculiX").font(.title3).foregroundStyle(.secondary)
            } },
            preview: { height in
                CaseWorkflowPreviewPanel(title: L("Thermal"), systemImage: "thermometer.medium", storageKey: "thermal-case-preview") {
                    Text(model.thermalStep.title).font(.caption).foregroundStyle(.secondary)
                } content: {
                    thermalPreview(height: min(max(height * 0.32, 170), 320))
                }
            },
            content: { step in
                VStack(alignment: .leading, spacing: 16) {
                    stepContent(step, model: model)
                    CaseStepChecklist(checks: thermalChecks(step))
                }
            }
        )
        .onChange(of: model.thermalSettings) { _, _ in
            model.thermalResult = nil
            model.thermalResultsMesh = nil
            model.thermalFieldResult = nil
            model.refreshThermalFieldMesh()
            model.thermalStatusText = L("Settings changed. Run the thermal network again.")
        }
    }

    private func thermalChecks(_ step: ThermalWorkbenchStep) -> [CaseStepCheck] {
        let checks = Self.validationChecks(model.thermalSettings, for: step)
        if step == .setup {
            var setupChecks = [CaseStepCheck(id: "mode", title: L("Analysis mode"),
                                             detail: model.thermalSettings.mode.title,
                                             state: model.thermalSettings.mode == .conjugateCFD ? .fail : .pass)]
            if let time = checks.first(where: { $0.id == "time" }) {
                setupChecks.append(CaseStepCheck(id: time.id, title: time.title, detail: time.detail,
                                                 state: time.state == .fail ? .fail : .pass,
                                                 focus: "time"))
            }
            return setupChecks
        }
        if step == .results {
            // Not run yet is "open", not a warning.
            guard model.thermalResult != nil || model.thermalFieldResult != nil else { return [] }
            return [CaseStepCheck(id: "result", title: L("Result"), detail: L("Result available."), state: .pass)]
        }
        var mapped = checks.map { check in
            let state: CaseStepCheck.State
            switch check.state {
            case .pass: state = .pass
            case .warning: state = .warning
            case .fail: state = .fail
            }
            return CaseStepCheck(id: check.id, title: check.title, detail: check.detail, state: state,
                                 focus: Self.inputAnchor(forCheckID: check.id, isField: model.thermalSettings.mode.isField))
        }
        if model.thermalSettings.mode.isField {
            mapped.insert(CaseStepCheck(id: "geometry", title: L("Geometry"),
                                        detail: model.importedGeometryPath.isEmpty
                                            ? L("Import geometry for the 3D thermal field.") : L("Geometry available."),
                                        state: model.importedGeometryPath.isEmpty ? .fail : .pass), at: 0)
        }
        return mapped
    }

    static func validationChecks(_ settings: ThermalAnalysisSettings, for step: ThermalWorkbenchStep) -> [ThermalValidationCheck] {
        let checks = ThermalValidation.checks(settings)
        switch step {
        case .setup: return settings.mode.isTransient ? checks.filter { $0.id == "time" } : []
        case .network: return checks.filter { $0.id != "time" }
        case .run, .results: return checks
        }
    }

    /// Input box that fixes a validation item (see `caseInputAnchor`).
    static func inputAnchor(forCheckID id: String, isField: Bool) -> String {
        switch id {
        case "surfaces", "inputs", "stress": return "surfaces"
        case "anchoring": return isField ? "surfaces" : "bodies"
        case "constraints", "bodies": return "bodies"
        case "time": return "time"
        default: return id
        }
    }

    /// Key facts shown in the launch summary above the Run page.
    private var thermalLaunchSummary: [CaseLaunchSummaryItem<ThermalWorkbenchStep>] {
        let settings = model.thermalSettings
        var items: [CaseLaunchSummaryItem<ThermalWorkbenchStep>] = [
            CaseLaunchSummaryItem(id: "mode", title: L("Analysis mode"), value: settings.mode.title,
                                  systemImage: "thermometer.medium", step: .setup, anchor: "mode"),
            CaseLaunchSummaryItem(id: "ambient", title: L("Surrounding air"),
                                  value: "\(settings.ambientCelsius.formatted(.number.precision(.fractionLength(0...1)))) °C",
                                  systemImage: "wind", step: .setup, anchor: "mode")
        ]
        if settings.mode.isField {
            items.append(CaseLaunchSummaryItem(id: "material", title: L("Material"),
                                               value: model.selectedThermalFieldMaterial?.name ?? L("None"),
                                               systemImage: "square.stack.3d.up", step: .network, anchor: "material"))
        } else {
            items.append(CaseLaunchSummaryItem(id: "bodies", title: L("Thermal bodies"), value: "\(settings.bodies.count)",
                                               systemImage: "circle.grid.2x2", step: .network, anchor: "bodies"))
        }
        items.append(CaseLaunchSummaryItem(id: "surfaces", title: L("Surface conditions"), value: "\(settings.surfaceConditions.count)",
                                           systemImage: "square.on.square.dashed", step: .network, anchor: "surfaces"))
        if settings.mode.isTransient {
            items.append(CaseLaunchSummaryItem(id: "time", title: L("Duration"),
                                               value: "\(settings.durationSeconds.formatted(.number.precision(.fractionLength(0...1)))) s",
                                               systemImage: "timer", step: .setup, anchor: "time"))
        }
        return items
    }

    @ViewBuilder
    private func thermalPreview(height: CGFloat) -> some View {
        if !model.importedGeometryPath.isEmpty {
            GeometryPreviewView(stlPath: model.importedGeometryPath,
                                facePickEnabled: isPickingSurface,
                                highlightedTriangleIndices: highlightedSurfaceTriangles,
                                onTrianglePicked: { handleSurfacePick($0, model: model) },
                                minimumViewportSize: CGSize(width: 240, height: height))
                .frame(height: height)
        } else {
            CaseWorkflowPreviewPlaceholder(text: L("Add geometry for a 3D preview. Lumped networks can also be configured without geometry."),
                                           systemImage: "thermometer.medium")
                .frame(height: height)
        }
    }

    @ViewBuilder
    private func stepContent(_ step: ThermalWorkbenchStep, model: WorkbenchModel) -> some View {
        switch step {
        case .setup: setupPage(model: model)
        case .network: networkPage(model: model)
        case .run: runPage(model: model)
        case .results: resultsPage(model: model)
        }
    }

    private func setupPage(model: WorkbenchModel) -> some View {
        if isSimple { return AnyView(simpleSetupPage(model: model)) }
        return AnyView(detailedSetupPage(model: model))
    }

    private func simpleSetupPage(model: WorkbenchModel) -> some View {
        @Bindable var model = model
        return VStack(alignment: .leading, spacing: 20) {
            simpleModeNote
            geometryPartsBox(model: model, compact: true)
            CaseChoiceGrid(
                title: L("What kind of thermal study?"),
                options: ThermalAnalysisMode.simpleChoices,
                selection: $model.thermalSettings.mode
            )
            .caseInputAnchor("mode")
            CaseChoiceGrid(
                title: L("Surrounding air"),
                options: ThermalAmbientChoice.allCases.map {
                    CaseChoiceOption(value: $0, title: $0.title, detail: $0.detail, systemImage: $0.systemImage,
                                     badge: $0 == .room ? L("Recommended") : nil)
                },
                selection: Binding<ThermalAmbientChoice?>(
                    get: { ThermalAmbientChoice.matching(celsius: model.thermalSettings.ambientCelsius) },
                    set: { if let choice = $0 { model.thermalSettings.ambientCelsius = choice.celsius } }
                )
            )
            if ThermalAmbientChoice.matching(celsius: model.thermalSettings.ambientCelsius) == nil {
                Label(L("Custom ambient \(model.thermalSettings.ambientCelsius.formatted(.number.precision(.fractionLength(1)))) °C is kept. Pick a button to replace it."),
                      systemImage: "info.circle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            if model.thermalSettings.mode.isTransient {
                Text(L("Transient duration uses the saved \(model.thermalSettings.durationSeconds.formatted(.number.precision(.fractionLength(0)))) s · Δt \(model.thermalSettings.timeStepSeconds.formatted(.number.precision(.fractionLength(2)))) s."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .caseInputAnchor("time")
            }
        }
    }

    private func detailedSetupPage(model: WorkbenchModel) -> some View {
        @Bindable var model = model
        return VStack(alignment: .leading, spacing: 16) {
            geometryPartsBox(model: model, compact: false)

            GroupBox("Analysis mode") {
                VStack(alignment: .leading, spacing: 12) {
                    Picker("Mode", selection: $model.thermalSettings.mode) {
                        ForEach(ThermalAnalysisMode.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.radioGroup)
                    .fieldInfo(L("Lumped nodes exchange heat through UA conductances. Conjugate CFD will couple OpenFOAM chtMultiRegion later."))

                    LabeledContent {
                        TextField("Ambient", value: $model.thermalSettings.ambientCelsius, format: .number)
                            .frame(maxWidth: 100)
                    } label: {
                        FieldInfoLabel(title: L("Ambient [°C]"), info: L("Ambient temperature for each body’s explicit ambient conductance. Set that conductance to zero for an insulated body."))
                    }
                    if model.thermalSettings.mode.isTransient {
                        LabeledContent {
                            TextField("t", value: $model.thermalSettings.durationSeconds, format: .number)
                                .frame(maxWidth: 100)
                        } label: {
                            FieldInfoLabel(title: L("Duration [s]"), info: L("How long the transient lumped integration runs."))
                        }
                        LabeledContent {
                            TextField("dt", value: $model.thermalSettings.timeStepSeconds, format: .number)
                                .frame(maxWidth: 100)
                        } label: {
                            FieldInfoLabel(title: "Δt [s]", info: L("Maximum backward Euler time step. Smaller steps improve time accuracy; the last step ends at the requested duration."))
                        }
                        .caseInputAnchor("time")
                    }
                }
                .padding(.vertical, 4)
            }
            .caseInputAnchor("mode")
        }
    }

    private func geometryPartsBox(model: WorkbenchModel, compact: Bool) -> some View {
        GroupBox("Geometry parts") {
            VStack(alignment: .leading, spacing: 10) {
                if !compact {
                    Text("Import multiple STLs into the project, then assign each thermal body to a part name on the Network step.")
                        .foregroundStyle(.secondary)
                }

                if model.projectBundleURL == nil {
                    Text("Create or open a project first.")
                        .foregroundStyle(.orange)
                } else if model.project.geometryReferences.isEmpty {
                    Text("No parts in this project yet.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(model.project.geometryReferences) { ref in
                        HStack {
                            Text(ref.displayName).font(.body.monospaced())
                            Spacer()
                            if model.isActiveGeometryReference(ref) {
                                Text("Active")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.tint)
                            } else {
                                Button("Activate", systemImage: "checkmark.circle") {
                                    model.activateGeometryReference(ref)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(compact ? .large : .small)
                                .help("Activate part")
                            }
                        }
                    }
                }

                HStack {
                    Button("Add geometry…") {
                        model.importGeometry()
                    }
                    .help("Add part")
                    .disabled(model.projectBundleURL == nil)
                    .controlSize(compact ? .large : .regular)
                    .fieldInfo(L("Adds another STL/toolpath into the shared project geometry list (same as Geometry sidebar). Thermal bodies can each point at a different part."))

                    Button("Open Geometry hub", systemImage: "square.stack.3d.up") {
                        model.selection = .geometry
                    }
                    .help("Manage parts")
                    .controlSize(compact ? .large : .regular)
                }
                .buttonStyle(.bordered)
            }
            .padding(.vertical, 4)
        }
    }

    private func networkPage(model: WorkbenchModel) -> some View {
        @Bindable var model = model
        return VStack(alignment: .leading, spacing: 16) {
            if isSimple { simpleModeNote }
            if model.thermalSettings.mode.isField {
                fieldSetup(model: model)
                    .caseInputAnchor("material")
            } else {
            GroupBox("Bodies / media") {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Each body is a thermal node (solid part, fluid volume, or interface). Link geometry names when available.")
                        .foregroundStyle(.secondary)
                    ForEach($model.thermalSettings.bodies) { $body in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                TextField("Name", text: $body.name)
                                Picker("Medium", selection: $body.medium) {
                                    ForEach(ThermalMediumKind.allCases) { Text($0.title).tag($0) }
                                }
                                .frame(maxWidth: 160)
                                Button("Remove", role: .destructive) {
                                    let id = body.id
                                    model.thermalSettings.bodies.removeAll { $0.id == id }
                                    model.thermalSettings.couplings.removeAll {
                                        $0.fromBodyID == id || $0.toBodyID == id
                                    }
                                }
                            }
                            HStack {
                                TextField("T₀ [°C]", value: $body.temperatureCelsius, format: .number)
                                    .frame(maxWidth: 100)
                                TextField("C [J/K]", value: $body.thermalCapacityJK, format: .number)
                                    .frame(maxWidth: 120)
                                if !model.project.geometryReferences.isEmpty {
                                    Picker("Geometry", selection: Binding(
                                        get: { body.geometryDisplayName ?? "" },
                                        set: { body.geometryDisplayName = $0.isEmpty ? nil : $0 }
                                    )) {
                                        Text("—").tag("")
                                        ForEach(model.project.geometryReferences) { ref in
                                            Text(ref.displayName).tag(ref.displayName)
                                        }
                                    }
                                    .frame(maxWidth: 220)
                                }
                            }
                            HStack {
                                LabeledContent("Heat [W]") {
                                    TextField("Heat", value: $body.heatInputWatts, format: .number)
                                        .frame(width: 90)
                                }
                                LabeledContent("Ambient UA [W/K]") {
                                    TextField("Ambient UA", value: $body.ambientConductanceWK, format: .number)
                                        .frame(width: 90)
                                }
                            }
                            Toggle("Fixed temperature", isOn: Binding(
                                get: { body.fixedTemperatureCelsius != nil },
                                set: { body.fixedTemperatureCelsius = $0 ? body.temperatureCelsius : nil }
                            ))
                            if body.fixedTemperatureCelsius != nil {
                                LabeledContent("Fixed T [°C]") {
                                    TextField("Fixed T", value: Binding(
                                        get: { body.fixedTemperatureCelsius ?? body.temperatureCelsius },
                                        set: { body.fixedTemperatureCelsius = $0 }
                                    ), format: .number)
                                    .frame(width: 100)
                                }
                            }
                        }
                        Divider()
                    }
                    Button("Add body") {
                        model.thermalSettings.bodies.append(ThermalBody(name: L("Body \(model.thermalSettings.bodies.count + 1)")))
                    }
                    .help("Add body")
                }
                .padding(.vertical, 4)
            }
            .caseInputAnchor("bodies")

            GroupBox("Couplings (UA)") {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach($model.thermalSettings.couplings) { $coupling in
                        HStack {
                            TextField("Name", text: $coupling.name)
                            Picker("From", selection: $coupling.fromBodyID) {
                                ForEach(model.thermalSettings.bodies) { Text($0.name).tag($0.id) }
                            }
                            Picker("To", selection: $coupling.toBodyID) {
                                ForEach(model.thermalSettings.bodies) { Text($0.name).tag($0.id) }
                            }
                            TextField("UA [W/K]", value: $coupling.conductanceWK, format: .number)
                                .frame(maxWidth: 100)
                            Button("Remove", role: .destructive) {
                                let id = coupling.id
                                model.thermalSettings.couplings.removeAll { $0.id == id }
                            }
                            .help("Remove link")
                        }
                    }
                    Button("Add coupling") {
                        guard let a = model.thermalSettings.bodies.first,
                              let b = model.thermalSettings.bodies.dropFirst().first ?? model.thermalSettings.bodies.first
                        else { return }
                        model.thermalSettings.couplings.append(
                            ThermalCoupling(fromBodyID: a.id, toBodyID: b.id)
                        )
                    }
                    .help("Add link")
                    .disabled(model.thermalSettings.bodies.count < 2)
                }
                .padding(.vertical, 4)
            }

            }

            surfaceConditionsPage(model: model)
                .caseInputAnchor("surfaces")

        }
    }

    @ViewBuilder
    private func surfaceConditionsPage(model: WorkbenchModel) -> some View {
        @Bindable var model = model
        GroupBox("Surface conditions") {
            VStack(alignment: .leading, spacing: 10) {
                Text(model.thermalSettings.mode.isField
                     ? L("Pick a surface for heat flux, convection or a prescribed temperature; with thermal stress also the clamped surfaces. Faces without a condition are insulated.")
                     : L("Pick a reconstructed STL surface for heat flux, convection, or a prescribed temperature. This lumped model still assigns one uniform temperature to its whole body."))
                    .foregroundStyle(.secondary)

                if !model.importedGeometryPath.isEmpty, !model.thermalSettings.bodies.isEmpty {
                    HStack {
                        if !model.thermalSettings.mode.isField {
                            Picker("Apply to", selection: $selectedSurfaceBodyID) {
                                Text("Select body").tag(Optional<UUID>.none)
                                ForEach(model.thermalSettings.bodies) { body in
                                    Text(body.name).tag(Optional(body.id))
                                }
                            }
                        }
                        Picker("Condition", selection: $surfaceConditionKind) {
                            ForEach(ThermalSurfaceConditionKind.allCases.filter { $0 != .clamped || model.thermalSettings.mode.isField }) { kind in
                                Text(kind.title).tag(kind)
                            }
                        }
                        Button(isPickingSurface ? "Cancel pick" : "Pick surface") {
                            if isPickingSurface {
                                isPickingSurface = false
                                highlightedSurfaceTriangles = []
                            } else if surfaceBodyID(model) != nil {
                                isPickingSurface = true
                            }
                        }
                        .buttonStyle(.bordered)
                        .disabled(!isPickingSurface && surfaceBodyID(model) == nil)
                    }
                    GeometryPreviewView(
                        stlPath: model.importedGeometryPath,
                        facePickEnabled: isPickingSurface,
                        highlightedTriangleIndices: highlightedSurfaceTriangles,
                        onTrianglePicked: { triangle in handleSurfacePick(triangle, model: model) }
                    )
                    .frame(height: 260)
                    if isPickingSurface {
                        Text("Click a triangle. Kernfield follows connected tangent triangles up to a feature edge and selects the reconstructed surface.")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                } else {
                    Text("Activate an imported geometry and add a thermal body to pick a surface.")
                        .foregroundStyle(.secondary)
                }

                ForEach($model.thermalSettings.surfaceConditions) { $condition in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            TextField("Name", text: $condition.name)
                            if !model.thermalSettings.mode.isField {
                                Picker("Body", selection: $condition.bodyID) {
                                    ForEach(model.thermalSettings.bodies) { Text($0.name).tag($0.id) }
                                }
                            }
                            Text(String(format: "%.4g m²", condition.areaSquareMetres))
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                            Button("Remove", role: .destructive) {
                                let id = condition.id
                                model.thermalSettings.surfaceConditions.removeAll { $0.id == id }
                            }
                        }
                        switch condition.kind {
                        case .heatFlux:
                            LabeledContent("Heat flux [W/m²]") { TextField("q", value: $condition.heatFluxWattsPerSquareMetre, format: .number).frame(width: 110) }
                        case .convection:
                            HStack {
                                LabeledContent("h [W/(m²·K)]") { TextField("h", value: $condition.filmCoefficientWattsPerSquareMetreKelvin, format: .number).frame(width: 100) }
                                LabeledContent("Ambient [°C]") { TextField("T∞", value: $condition.ambientTemperatureCelsius, format: .number).frame(width: 100) }
                            }
                        case .fixedTemperature:
                            LabeledContent("Fixed T [°C]") { TextField("T", value: $condition.fixedTemperatureCelsius, format: .number).frame(width: 100) }
                        case .clamped:
                            Text("Holds the surface in place for the thermal-stress run (3D field only).")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Divider()
                }
            }
            .padding(.vertical, 4)
        }
    }

    @MainActor
    private func handleSurfacePick(_ triangleIndex: Int, model: WorkbenchModel) {
        guard isPickingSurface, let bodyID = surfaceBodyID(model) else { return }
        let path = model.importedGeometryPath
        let kind = surfaceConditionKind
        Task.detached(priority: .userInitiated) {
            let mesh: STLMesh?
            let cached = await MainActor.run { model.cachedImportedSTLMesh }
            if let cached, cached.triangleCount > 0 {
                mesh = cached
            } else {
                mesh = try? STLAnalyzer().parseSTL(at: path)
            }
            let region = mesh.flatMap {
                STLFaceClusterer.region(from: $0, seedTriangleIndex: triangleIndex,
                                        maxTriangles: STLFaceClusterer.fullFaceMaxTriangles, selection: .tangent)
            }
            await MainActor.run {
                guard isPickingSurface, let region else { return }
                highlightedSurfaceTriangles = region.triangleIndices
                model.thermalSettings.surfaceConditions.append(ThermalSurfaceCondition(
                    name: kind.title,
                    bodyID: bodyID,
                    geometryID: model.activeGeometryReference?.id,
                    region: region,
                    kind: kind,
                    ambientTemperatureCelsius: model.thermalSettings.ambientCelsius
                ))
                isPickingSurface = false
            }
        }
    }

    /// The 3D field has no lumped bodies; its conditions keep the first body as owner.
    private func surfaceBodyID(_ model: WorkbenchModel) -> UUID? {
        model.thermalSettings.mode.isField ? model.thermalSettings.bodies.first?.id : selectedSurfaceBodyID
    }

    private func fieldSetup(model: WorkbenchModel) -> some View {
        @Bindable var model = model
        return GroupBox("Material and mesh") {
            VStack(alignment: .leading, spacing: 10) {
                Text("CalculiX solves heat conduction on the same voxel hex mesh as FEM. Conductivity, specific heat and expansion come from the material.")
                    .foregroundStyle(.secondary)
                Picker("Material", selection: $model.thermalSettings.field.materialID) {
                    Text("Select material…").tag(Optional<UUID>.none)
                    ForEach(model.availableMaterials.filter { $0.thermalConductivityWPerMK != nil }) { material in
                        Text(material.name).tag(Optional(material.id))
                    }
                }
                .frame(maxWidth: 360)
                if let material = model.selectedThermalFieldMaterial {
                    Text(String(format: "k = %.3g W/(m·K) · c = %.0f J/(kg·K) · ρ = %.0f kg/m³ · α = %.3g·10⁻⁶/K",
                                material.thermalConductivityWPerMK ?? 0, material.specificHeatJPerKgK ?? 0,
                                material.densityKgM3, (material.thermalExpansionPerK ?? 0) * 1e6))
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }
                LabeledContent {
                    TextField("h", value: $model.thermalSettings.field.elementSizeMillimetres, format: .number).frame(width: 90)
                } label: {
                    FieldInfoLabel(title: L("Element size [mm]"), info: L("Voxel cell size. Use at least three cells across the thinnest wall."))
                }
                LabeledContent {
                    TextField("T₀", value: $model.thermalSettings.field.initialTemperatureCelsius, format: .number).frame(width: 90)
                } label: {
                    FieldInfoLabel(title: L("Start / reference temperature [°C]"), info: L("Initial temperature of a transient run and the stress-free temperature for thermal stress."))
                }
                LabeledContent {
                    TextField("q̇", value: $model.thermalSettings.field.volumetricHeatWattsPerCubicMetre, format: .number).frame(width: 120)
                } label: {
                    FieldInfoLabel(title: L("Volumetric heat source [W/m³]"), info: L("Heat generated uniformly in the whole part, e.g. electrical losses. Zero for none."))
                }
                if model.thermalSettings.mode == .transientField {
                    LabeledContent {
                        TextField("n", value: $model.thermalSettings.field.outputFrames, format: .number).frame(width: 90)
                    } label: {
                        FieldInfoLabel(title: L("Stored time steps"), info: L("How many temperature fields of the transient run are kept for the time slider and the CSV export."))
                    }
                }
                Toggle(isOn: $model.thermalSettings.field.computeThermalStress) {
                    FieldInfoLabel(title: L("Thermal stress"), info: L("Couples the displacements (C3D8) and reports von Mises stress from restrained thermal expansion. Needs at least one clamped surface."))
                }
            }
            .padding(.vertical, 4)
        }
    }

    /// The launch summary above lists missing inputs with a jump to each; the
    /// step checklist below keeps the full validation incl. the model scope.
    private func runPage(model: WorkbenchModel) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(model.thermalStatusText)
                .foregroundStyle(.secondary)
            if model.thermalSettings.mode.isField {
                Button("Run 3D thermal field (CalculiX)", systemImage: "play.fill") {
                    Task { await model.runThermalField() }
                }
                .buttonStyle(.borderedProminent)
                .disabled(model.isComputeBusy || model.thermalValidationChecks.contains { $0.state == .fail })
                .help("Solve temperature field")
                .fieldInfo(L("Builds the voxel mesh, writes a CalculiX *HEAT TRANSFER deck and solves it in the compute environment."))
                if model.isThermalFieldRunning {
                    ProgressView(value: model.computeProgress)
                        .frame(maxWidth: 360)
                }
            } else {
                Button("Run lumped thermal network", systemImage: "play.fill") {
                    model.runThermalNetwork()
                }
                .buttonStyle(.borderedProminent)
                .disabled(model.thermalSettings.mode == .conjugateCFD || model.thermalValidationChecks.contains { $0.state == .fail })
                .help("Solve network")
                .fieldInfo(L("Solves the conductance network on-device. For temperature gradients inside a part, use a 3D field mode."))
            }
        }
    }

    @ViewBuilder
    private func fieldResults(model: WorkbenchModel, result: ThermalFieldResult) -> some View {
        @Bindable var model = model
        GroupBox("Temperature field") {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 24) {
                    LabeledContent("T min", value: String(format: "%.2f °C", result.minimumCelsius))
                    LabeledContent("T max", value: String(format: "%.2f °C", result.maximumCelsius))
                    if let peak = result.stress?.maxVonMises {
                        LabeledContent(L("Peak von Mises"), value: String(format: "%.1f MPa", peak / 1e6))
                    }
                }
                if result.frames.count > 1 {
                    let frame = result.frames[max(0, min(model.thermalFieldFrame, result.frames.count - 1))]
                    HStack {
                        Text(String(format: L("t = %.4g s"), frame.timeSeconds))
                            .monospacedDigit()
                            .frame(width: 110, alignment: .leading)
                        Slider(value: Binding(
                            get: { Double(model.thermalFieldFrame) },
                            set: { model.thermalFieldFrame = Int($0.rounded()); model.refreshThermalFieldMesh() }
                        ), in: 0...Double(result.frames.count - 1), step: 1)
                        .accessibilityLabel(L("Time step"))
                    }
                    Chart {
                        ForEach(Array(result.frames.enumerated()), id: \.offset) { _, sample in
                            LineMark(x: .value(L("Time [s]"), sample.timeSeconds), y: .value("T max", sample.temperatures.filter(\.isFinite).max() ?? 0))
                                .foregroundStyle(by: .value(L("Series"), L("Maximum")))
                            LineMark(x: .value(L("Time [s]"), sample.timeSeconds), y: .value("T min", sample.temperatures.filter(\.isFinite).min() ?? 0))
                                .foregroundStyle(by: .value(L("Series"), L("Minimum")))
                        }
                    }
                    .chartXAxisLabel(L("Time [s]"))
                    .chartYAxisLabel("T [°C]")
                    .frame(height: 180)
                    .accessibilityLabel(L("Minimum and maximum temperature over time"))
                }
                if let mesh = model.thermalFieldMesh, !mesh.vertices.isEmpty {
                    ResultsPreviewView(mesh: mesh, deformationScale: .constant(0), showDeformationSlider: false,
                                       exportBaseName: "thermal-field", exportDirectoryURL: model.exportsDirectoryURL(for: .thermal))
                        .frame(minHeight: 320)
                }
                if let stress = model.thermalStressMesh, !stress.vertices.isEmpty {
                    Text("Thermal stress (von Mises)").font(.headline)
                    ResultsPreviewView(mesh: stress, deformationScale: .constant(0), showDeformationSlider: false,
                                       exportBaseName: "thermal-stress", exportDirectoryURL: model.exportsDirectoryURL(for: .thermal))
                        .frame(minHeight: 280)
                }
                Text(result.notes)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("Export temperature field CSV…", systemImage: "square.and.arrow.up") { model.exportThermalFieldCSV() }
                    .buttonStyle(.bordered)
            }
            .padding(.vertical, 4)
        }
    }

    private func resultsPage(model: WorkbenchModel) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            if model.thermalSettings.mode.isField, let field = model.thermalFieldResult {
                fieldResults(model: model, result: field)
            } else if let result = model.thermalResult {
                GroupBox("Body temperatures") {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Each body has one uniform temperature. Spatial temperature gradients and flow fields are not calculated by this model.")
                            .foregroundStyle(.secondary)
                        ForEach(model.thermalSettings.bodies) { body in
                            if let temperature = result.temperaturesCelsius[body.id] {
                                LabeledContent(body.name, value: String(format: "%.3f °C", temperature))
                            }
                        }
                        if result.history.count > 1 {
                            Chart {
                                ForEach(model.thermalSettings.bodies) { body in
                                    ForEach(Array(result.history.enumerated()), id: \.offset) { _, sample in
                                        if let t = sample.temperaturesCelsius[body.id] {
                                            LineMark(x: .value(L("Time [s]"), sample.timeSeconds), y: .value("T [°C]", t))
                                                .foregroundStyle(by: .value(L("Body"), body.name))
                                        }
                                    }
                                }
                            }
                            .chartXAxisLabel(L("Time [s]"))
                            .chartYAxisLabel("T [°C]")
                            .frame(height: 220)
                            .accessibilityLabel(L("Temperature over time for each body"))
                        }
                        Text(result.notes)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Button("Export temperatures CSV…", systemImage: "square.and.arrow.up") { model.exportThermalResultCSV() }
                            .buttonStyle(.bordered)
                    }
                    .padding(.vertical, 4)
                }
            } else {
                Text("No result yet. Run the network with the current settings.")
                    .foregroundStyle(.secondary)
            }
        }
    }
}
