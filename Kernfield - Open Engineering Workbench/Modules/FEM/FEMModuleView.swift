//
//  FEMModuleView.swift
//  Kernfield - Open Engineering Workbench
//
//  FEM case workflow on the shared CaseWorkflow layout (UI/CaseWorkflow.swift):
//  Geometry → Loads & supports → Analysis & material → Mesh → Solve → Results,
//  with the part, picked loads/supports or the deformed result pinned above.
//

import Charts
import SwiftUI
import simd

struct FEMModuleView: View {
    @Environment(WorkbenchModel.self) private var model

    /// Remembered sub-step while the model-wide step is `.setup`.
    @AppStorage("fem.caseStep.setupSubstep") private var setupSubstep = FEMCaseStep.geometry.rawValue
    /// Shared with the preview panel: picking needs the viewport, so it opens on pick.
    @AppStorage("fem.stepPreview.expanded") private var previewExpanded = true
    @State private var facePickMode: FacePickMode = .none
    @State private var highlightedTriangles: [Int] = []
    @State private var draftRegion: FEMFaceRegion?
    /// Flat face picked for a bearing: offers a fixed support instead.
    @State private var flatBearingRegion: FEMFaceRegion?
    /// Seat under the bolt head while the thread is picked.
    @State private var boltHeadRegion: FEMFaceRegion?
    /// After ✓ in `.faces` mode: which load the collected faces get.
    @State private var showsLoadTypeChooser = false
    @State private var loadEditor: LoadEditorState?
    @State private var supportEditor: SupportEditorState?
    @State private var momentEditor: MomentEditorState?
    @State private var coordinateSystemEditor: CoordinateSystemEditorState?
    /// Moment whose sheet is closed while its axis is clicked in the view.
    @State private var momentAwaitingAxis: PendingMomentAxis?
    /// B-rep faces of the active STEP work mesh; nil when the part is STL or
    /// was tessellated before face mapping worked.
    @State private var faceCatalog: STEPFaceCatalog?
    @State private var faceCatalogPath = ""
    /// STL fallback: edge angle at which a face pick stops growing [°].
    @AppStorage("fem.pick.featureAngle") private var pickFeatureAngle = STLFaceClusterer.fallbackFeatureAngleDegrees
    /// STL fallback: follow curved faces (shaft seats) or stay on a plane.
    @AppStorage("fem.pick.followsCurvature") private var pickFollowsCurvature = true

    private enum FacePickMode {
        case none
        /// Collect faces first, choose the load type after confirming.
        case faces
        case load
        case pointLoad
        case support
        case moment
        case coordinateSystem
        /// One click on a face sets the axis of the moment being edited.
        case momentAxis
        case bearing
        /// Face under the head, then thread or nut face.
        case boltHead
        case boltThread
        case refinement
        /// Points on the surface for the stress path and the mesh study.
        case pathPoints
        case probePoint

        var isPoint: Bool { self == .pointLoad || self == .pathPoints || self == .probePoint }

        /// Clicks add or remove faces until the selection is confirmed with ✓.
        var collectsFaces: Bool {
            switch self {
            case .faces, .load, .support, .moment, .bearing, .boltHead, .boltThread, .refinement: return true
            case .none, .pointLoad, .coordinateSystem, .momentAxis, .pathPoints, .probePoint: return false
            }
        }
    }

    private var caseStep: Binding<FEMCaseStep> {
        Binding(
            get: { FEMCaseStep.resolve(model.femStep, setupSubstep: setupSubstep) },
            set: { step in
                if step.isSetupStep { setupSubstep = step.rawValue }
                model.femStep = step.workbenchStep
            }
        )
    }

    var body: some View {
        let context = model.femCaseWorkflowContext

        CaseWorkflowScaffold(
            steps: FEMCaseStep.allCases,
            selection: caseStep,
            status: { context.status(for: $0) },
            footer: { context.footer(for: $0) },
            willNavigate: { from, to in
                if from.isSetupStep { model.persistFEMSettingsToManifest() }
                if to != from || to != .loads { cancelPick(reopensMoment: false) }
            },
            checks: { context.checks(for: $0) },
            launchStep: .solve,
            launchSummary: { femLaunchSummary },
            header: { header },
            preview: { height in previewPanel(availableHeight: height, context: context) },
            content: { step in stepContent(step, context: context) }
        )
        .onAppear {
            model.restoreModuleGeometrySelection("fem.calculix")
            model.ensureFEMMaterialSelection()
        }
        .onChange(of: facePickMode) { _, mode in
            if mode != .none, !previewExpanded {
                withAnimation(CaseWorkflowMotion.panel) { previewExpanded = true }
            }
        }
        .alert("This face is flat", isPresented: Binding(get: { flatBearingRegion != nil }, set: { if !$0 { flatBearingRegion = nil } }),
               presenting: flatBearingRegion) { region in
            Button("Add fixed support") {
                upsertSupport(FEMSurfaceSupport(region: region))
                cancelPick()
            }
            Button("Pick another face", role: .cancel) { startPick(.bearing) }
        } message: { _ in
            Text("A bearing needs a cylindrical seat, such as a shaft or a bore. A fixed support holds a flat face, such as a bolted flange.")
        }
        .sheet(item: $loadEditor) { state in
            SurfaceLoadEditorSheet(state: state, coordinateSystems: model.femSettings.coordinateSystems,
                                   fittedSystem: fittedSystem(for: state.draft.region)) { load, newSystem in
                if let newSystem { upsertCoordinateSystem(newSystem) }
                upsertLoad(load)
                loadEditor = nil
                facePickMode = .none
                draftRegion = nil
                highlightedTriangles = []
            } onCancel: {
                loadEditor = nil
            }
        }
        .sheet(item: $supportEditor) { state in
            SurfaceSupportEditorSheet(state: state) { support in
                upsertSupport(support)
                supportEditor = nil
                facePickMode = .none
                draftRegion = nil
                highlightedTriangles = []
            } onCancel: {
                supportEditor = nil
            }
        }
        .sheet(item: $momentEditor) { state in
            SurfaceMomentEditorSheet(state: state, coordinateSystems: model.femSettings.coordinateSystems,
                                     fittedSystem: fittedSystem(for: state.draft.region),
                                     revolutionCoverage: revolutionCoverage(for: state.draft.region)) { moment, newSystem in
                if let newSystem { upsertCoordinateSystem(newSystem) }
                upsertMoment(moment)
                momentEditor = nil
                facePickMode = .none
                draftRegion = nil
                highlightedTriangles = []
            } onPickAxis: { moment in
                beginMomentAxisPick(moment, isNew: state.isNew)
            } onCancel: {
                momentEditor = nil
            }
        }
        .sheet(item: $coordinateSystemEditor) { state in
            CoordinateSystemEditorSheet(state: state) { system in
                upsertCoordinateSystem(system)
                coordinateSystemEditor = nil
                facePickMode = .none
                draftRegion = nil
                highlightedTriangles = []
            } onCancel: {
                coordinateSystemEditor = nil
            }
        }
        .task(id: model.importedGeometryPath) { await loadFaceCatalog(for: model.importedGeometryPath) }
    }

    /// Reads the STEP face sidecar off the main thread (it hashes the work mesh).
    private func loadFaceCatalog(for path: String) async {
        guard !path.isEmpty else {
            faceCatalog = nil
            faceCatalogPath = ""
            return
        }
        let catalog = await Task.detached(priority: .utility) {
            try? STEPFaceCatalog.load(forSTL: URL(fileURLWithPath: path))
        }.value
        guard model.importedGeometryPath == path else { return }
        faceCatalog = catalog ?? nil
        faceCatalogPath = path
    }

    /// Share of a full revolution the faces cover around their fitted cylinder
    /// axis; nil when they are not part of a cylinder.
    private func revolutionCoverage(for region: FEMFaceRegion) -> Double? {
        guard let mesh = model.cachedImportedSTLMesh, region.triangleIndices.count >= 3,
              let cylinder = FEMCylinderFit.fit(mesh: mesh, triangleIndices: region.triangleIndices),
              cylinder.isCylinder else { return nil }
        return cylinder.angularCoverage(mesh: mesh, triangleIndices: region.triangleIndices)
    }

    /// Closes the moment sheet and waits for one click on the part.
    private func beginMomentAxisPick(_ moment: FEMSurfaceMoment, isNew: Bool) {
        momentAwaitingAxis = PendingMomentAxis(moment: moment, isNew: isNew)
        momentEditor = nil
        draftRegion = nil
        highlightedTriangles = moment.region.triangleIndices
        facePickMode = .momentAxis
        model.statusMessage = L("Click a cylinder face (shaft, bore) to use its axis, or a flat face for its normal.")
    }

    /// Back to the moment sheet, with the clicked axis when there is one.
    private func finishMomentAxisPick(_ axis: FEMPickedAxis?) {
        guard var pending = momentAwaitingAxis else { return }
        momentAwaitingAxis = nil
        facePickMode = .none
        highlightedTriangles = []
        if let axis {
            pending.moment.coordinateSystemID = nil
            pending.moment.axisX = axis.direction.x
            pending.moment.axisY = axis.direction.y
            pending.moment.axisZ = axis.direction.z
            pending.moment.axisOrigin = axis.point
            pending.moment.axisRadiusMillimetres = axis.radiusMillimetres
        }
        momentEditor = .resume(pending.moment, isNew: pending.isNew, token: UUID())
    }

    /// The fitted system offered by the moment and load editors for a pick.
    private func fittedSystem(for region: FEMFaceRegion) -> FEMCoordinateSystem? {
        guard let mesh = model.cachedImportedSTLMesh, region.triangleIndices.count >= 3 else { return nil }
        let system = FEMCoordinateSystem.fitted(
            to: region, mesh: mesh,
            name: String(format: L("CS %d"), model.femSettings.coordinateSystems.count + 1))
        return system.kind == .cylindrical ? system : nil
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("FEM")
                .font(.largeTitle.weight(.semibold))
            Text(verbatim: "CalculiX · \(model.femSettings.analysisKind.title)")
                .font(.title3)
                .foregroundStyle(.secondary)
        }
    }

    /// Basic mode: large choice buttons, details hidden, stored values kept.
    private var isSimple: Bool { model.experienceSettings.level.usesSimpleChoices }

    private var simpleModeNote: some View {
        CaseSimpleModeNote { model.experienceSettings.level = .advanced }
    }

    private func cancelPick(reopensMoment: Bool = true) {
        if facePickMode == .momentAxis, momentAwaitingAxis != nil {
            if reopensMoment {
                finishMomentAxisPick(nil)
                return
            }
            momentAwaitingAxis = nil
        }
        facePickMode = .none
        draftRegion = nil
        boltHeadRegion = nil
        highlightedTriangles = []
        showsLoadTypeChooser = false
    }

    private func startPick(_ mode: FacePickMode) {
        facePickMode = mode
        draftRegion = nil
        boltHeadRegion = nil
        highlightedTriangles = []
    }

    private func addBearing(_ region: FEMFaceRegion) {
        if FEMBearing(name: "", region: region).hasFlatSeat {
            flatBearingRegion = region
            return
        }
        let count = model.femSettings.bearings.count + 1
        // Fixed-floating arrangement: only one bearing holds the axial force.
        let kind: FEMBearing.Kind = model.femSettings.bearings.contains { $0.kind == .fixed } ? .floating : .fixed
        model.femSettings.bearings.append(FEMBearing(name: L("Bearing \(count)"), region: region, kind: kind))
        model.persistFEMSettingsToManifest()
        cancelPick()
    }

    private func addBolt(head: FEMFaceRegion, thread: FEMFaceRegion) {
        let count = model.femSettings.bolts.count + 1
        var bolt = FEMBolt(name: L("Bolt \(count)"), headRegion: head, threadRegion: thread)
        if let previous = model.femSettings.bolts.last {
            bolt.threadName = previous.threadName
            bolt.boltClass = previous.boltClass
            bolt.friction = previous.friction
            bolt.preloadNewtons = previous.preloadNewtons
        } else {
            bolt.preloadNewtons = FEMBolt.assemblyPreload(bolt.thread, boltClass: bolt.boltClass, friction: bolt.friction).rounded()
        }
        model.femSettings.bolts.append(bolt)
        model.persistFEMSettingsToManifest()
        cancelPick()
    }

    private func addRefinement(_ region: FEMFaceRegion) {
        let size = model.femSettings.elementSizeMillimetres
        let count = model.femSettings.tetMesh.refinements.count + 1
        model.femSettings.tetMesh.refinements.append(FEMMeshRefinement(
            name: L("Refinement \(count)"), region: region, sizeMillimetres: size / 3, transitionMillimetres: size * 3))
        model.persistFEMSettingsToManifest()
        cancelPick()
    }

    /// Clicked surface point [mm] for the path or the probe.
    private func addPoint(_ point: SIMD3<Double>) {
        if facePickMode == .probePoint {
            if model.femConvergenceStudy == nil {
                model.femConvergenceStudy = .suggested(elementSize: model.femSettings.elementSizeMillimetres)
            }
            model.femConvergenceStudy?.probe = [point.x, point.y, point.z]
            cancelPick()
        } else {
            model.femPathPoints.append(point)
        }
    }

    /// ✓ on a collected selection: open the editor of the chosen load type,
    /// or ask for the type when the faces were picked first.
    private func confirmSelection() {
        guard let region = draftRegion else { return }
        if facePickMode == .faces {
            showsLoadTypeChooser = true
        } else {
            openEditor(for: facePickMode, region: region)
        }
    }

    private func chooseLoadType(_ type: FaceLoadType) {
        guard let region = draftRegion else { return }
        showsLoadTypeChooser = false
        switch type {
        case .force: loadEditor = .create(region)
        case .pressure: loadEditor = .createPressure(region)
        case .moment: momentEditor = .create(region)
        case .support: supportEditor = .create(region)
        case .coordinateSystem: openEditor(for: .coordinateSystem, region: region)
        }
    }

    // MARK: Pinned preview

    private func previewPanel(availableHeight: CGFloat, context: FEMCaseWorkflowContext) -> some View {
        let step = caseStep.wrappedValue
        let showsResult = step == .results && facePickMode != .pathPoints && model.femResultsMesh.map { !$0.vertices.isEmpty } == true
        let share = showsResult ? 0.42 : 0.34
        let height = min(showsResult ? 380 : 320, max(150, availableHeight * share))
        return CaseWorkflowPreviewPanel(
            title: showsResult ? L("Result preview") : (facePickMode != .none ? L("Pick on the part") : L("Model preview")),
            systemImage: showsResult ? "waveform.path.ecg.rectangle" : "cube.transparent",
            storageKey: "fem.stepPreview.expanded"
        ) {
            FEMPreviewSummaryRow()
        } content: {
            previewContent(step: step, showsResult: showsResult)
                .frame(height: height)
                .animation(CaseWorkflowMotion.panel, value: showsResult)
        }
    }

    @ViewBuilder
    private func previewContent(step: FEMCaseStep, showsResult: Bool) -> some View {
        @Bindable var model = model
        if showsResult, let mesh = model.femDisplayMesh ?? model.femResultsMesh {
            ResultsPreviewView(
                mesh: mesh,
                deformationScale: Binding(
                    get: { model.femDeformationScale },
                    set: { model.femDeformationScale = $0 }
                ),
                deformationExaggeration: $model.femDeformationExaggeration,
                showDeformationSlider: true,
                exportBaseName: "fem-\(URL(fileURLWithPath: model.calculiXCasePath).lastPathComponent)",
                exportDirectoryURL: model.femExportsDirectoryURL,
                showExtremaLabels: model.showFieldExtremaLabels,
                minimumViewportSize: CGSize(width: 240, height: 150),
                section: $model.femSection
            )
            .transition(.opacity)
        } else if model.importedGeometryPath.isEmpty {
            CaseWorkflowPreviewPlaceholder(
                text: L("No geometry loaded. Import or choose a part to see it here while you add loads, supports and the mesh."),
                actionTitle: L("Open Geometry"),
                action: { model.selection = .geometry }
            )
        } else {
            GeometryPreviewView(
                stlPath: model.importedGeometryPath,
                domain: nil,
                flowDirection: .plusX,
                inletVelocity: 0,
                facePickEnabled: facePickMode != .none,
                highlightedTriangleIndices: highlightedTriangles,
                vectorMarkers: step == .geometry ? [] : model.femSettings.loadMarkers,
                onTrianglePicked: { handleTrianglePick($0, extendsSelection: PreviewSCNView.lastPickModifiers.contains(.shift)) },
                onTriangleHit: { triangle, point in
                    handleTrianglePick(triangle, hitPoint: point,
                                       extendsSelection: PreviewSCNView.lastPickModifiers.contains(.shift))
                },
                minimumViewportSize: CGSize(width: 240, height: 150)
            )
            .overlay(alignment: .bottomLeading) { previewBadge(step: step).padding(10) }
            .help(L("Orbit with trackpad or mouse. In step Loads & supports, pick faces or points here."))
        }
    }

    @ViewBuilder
    private func previewBadge(step: FEMCaseStep) -> some View {
        if facePickMode.collectsFaces {
            faceSelectionBar
                .transition(.move(edge: .bottom).combined(with: .opacity))
        } else if facePickMode != .none {
            HStack(spacing: 8) {
                CaseWorkflowPreviewBadge(text: pickModeHint, systemImage: "hand.point.up.left", tint: .orange)
                if let draftRegion, !facePickMode.isPoint, facePickMode != .momentAxis {
                    Button(String(format: L("Continue with %@"), selectionLabel(draftRegion))) {
                        openEditor(for: facePickMode, region: draftRegion)
                    }
                    .controlSize(.small)
                    .buttonStyle(.borderedProminent)
                }
                Button(facePickMode == .pathPoints && model.femPathPoints.count >= 2 ? L("Done") : L("Cancel pick")) { cancelPick() }
                    .controlSize(.small)
            }
            .transition(.move(edge: .bottom).combined(with: .opacity))
        } else if step == .mesh, let estimate = model.femElementEstimate {
            CaseWorkflowPreviewBadge(
                text: L("Element \(estimate.effectiveCellMillimetres.formatted(.number.precision(.fractionLength(2)))) mm · ca. \(estimate.elementsText) elements"),
                systemImage: "square.grid.3x3",
                tint: estimate.level.color
            )
            .transition(.opacity)
        } else if step == .solve, model.isFEMSimulationRunning {
            CaseWorkflowPreviewBadge(
                text: model.femSolverConvergence == nil ? L("Solving") : L("Solving · \(ComputeProgressETA.percentLabel(model.computeProgress))"),
                systemImage: "gearshape.2",
                tint: .accentColor
            )
            .transition(.opacity)
        }
    }

    /// Floating bar while faces are collected: count, ✓ (Return) and ✕ (Esc).
    /// In `.faces` mode ✓ asks for the load type in a popover.
    private var faceSelectionBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "hand.point.up.left")
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 1) {
                Text(draftRegion.map { String(format: L("%@ selected"), selectionLabel($0)) } ?? L("No face selected"))
                    .font(.callout.weight(.semibold))
                    .monospacedDigit()
                Text(facePickMode == .boltHead
                     ? L("Bolt, step 1 of 2: click the face under the head, then ✓.")
                     : facePickMode == .boltThread
                     ? L("Bolt, step 2 of 2: click the threaded bore or the nut face, then ✓.")
                     : facePickMode == .faces
                     ? L("Click faces to add them, click again to remove. ✓ then choose the load.")
                     : L("Click faces to add them, click again to remove. ✓ when done."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if draftRegion != nil {
                Button(L("Clear"), systemImage: "arrow.uturn.backward") {
                    draftRegion = nil
                    highlightedTriangles = []
                    showsLoadTypeChooser = false
                }
                .labelStyle(.iconOnly)
                .help(L("Clear the selection and keep picking"))
            }
            Button(L("Cancel"), systemImage: "xmark") { cancelPick() }
                .labelStyle(.iconOnly)
                .keyboardShortcut(.cancelAction)
                .help(L("Cancel picking (Esc)"))
            Button {
                confirmSelection()
            } label: {
                Label(L("Confirm"), systemImage: "checkmark")
                    .font(.body.weight(.bold))
                    .padding(.horizontal, 6)
            }
            .buttonStyle(.borderedProminent)
            .tint(.green)
            .keyboardShortcut(.defaultAction)
            .disabled(draftRegion == nil)
            .help(L("Confirm the selection (Return)"))
            .accessibilityIdentifier("fem.faceSelection.confirm")
            .popover(isPresented: $showsLoadTypeChooser, arrowEdge: .top) {
                loadTypeChooser
            }
        }
        .controlSize(.large)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.green.opacity(draftRegion == nil ? 0 : 0.6), lineWidth: 1.5))
        .shadow(color: .black.opacity(0.15), radius: 6, y: 2)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("Face selection"))
    }

    private var loadTypeChooser: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(draftRegion.map { String(format: L("What acts on the %@?"), selectionLabel($0)) } ?? "")
                .font(.headline)
                .padding(.bottom, 4)
            ForEach(FaceLoadType.allCases) { type in
                Button {
                    chooseLoadType(type)
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: type.systemImage)
                            .font(.title3)
                            .frame(width: 28)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(type.title).font(.body.weight(.medium))
                            Text(type.detail).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                    .padding(.vertical, 4)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("fem.faceSelection.type.\(String(describing: type))")
            }
        }
        .padding(14)
        .frame(width: 330)
    }

    // MARK: Steps

    @ViewBuilder
    private func stepContent(_ step: FEMCaseStep, context: FEMCaseWorkflowContext) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            switch step {
            case .geometry: geometryPage(model: model)
            case .loads: loadsPage(model: model)
            case .analysis: analysisPage(model: model)
            case .mesh: meshPage(model: model)
            case .solve: solvePage(model: model)
            case .results: resultsPage(model: model)
            }
            CaseStepChecklist(checks: context.checks(for: step))
        }
    }

    private func geometryPage(model: WorkbenchModel) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Choose the part to analyse. The preview above stays visible in every step, so you can watch loads, supports, the mesh and the result appear on it.")
                .foregroundStyle(.secondary)
            if model.importedGeometryPath.isEmpty {
                HStack {
                    Text("Import geometry in the Geometry sidebar tab first.")
                        .foregroundStyle(.orange)
                    Button("Open Geometry") { model.selection = .geometry }
                }
            }
            AnalysisGeometryPicker(moduleID: "fem.calculix")
                .caseInputAnchor("geometry")
            if !model.importedGeometryPath.isEmpty {
                GroupBox("Geometry") {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(URL(fileURLWithPath: model.importedGeometryPath).lastPathComponent)
                            .font(.body.monospaced())
                        if let box = model.geometryBoundingBox {
                            Text(box.sizeDescriptionMillimetres)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 4)
                }
            }
        }
    }

    private func loadsPage(model: WorkbenchModel) -> some View {
        if isSimple { return AnyView(simpleLoadsPage(model: model)) }
        return AnyView(detailedLoadsPage(model: model))
    }

    private func simpleLoadsPage(model: WorkbenchModel) -> some View {
        VStack(alignment: .leading, spacing: 20) {
            simpleModeNote
            CaseChoiceGrid(
                title: L("Self-weight"),
                options: FEMGravityChoice.allCases.map {
                    CaseChoiceOption(value: $0, title: $0.title, detail: $0.detail, systemImage: $0.systemImage)
                },
                selection: Binding(
                    get: { FEMGravityChoice.matching(gravityMagnitude: model.femSettings.gravityMagnitude) },
                    set: { model.femSettings.gravityMagnitude = $0.apply(to: model.femSettings.gravityMagnitude) }
                )
            )
            .disabled(model.importedGeometryPath.isEmpty)
            FEMLoadCaseBox(allowsCombinations: false)
            loadsAndSupportsBox(model: model, simple: true)
                .caseInputAnchor("loadsAndSupports")
        }
    }

    private func detailedLoadsPage(model: WorkbenchModel) -> some View {
        @Bindable var model = model

        return VStack(alignment: .leading, spacing: 16) {
            FEMLoadCaseBox()

            GroupBox("Gravity & base") {
                Form {
                        LabeledContent {
                            TextField(
                                "Gravity",
                                value: $model.femSettings.gravityMagnitude,
                                format: .number.precision(.fractionLength(2))
                            )
                            .labelsHidden()
                            .frame(maxWidth: 120)
                        } label: {
                            FieldInfoLabel(
                                title: L("Gravity g [m/s²]"),
                                info: L("Body-load magnitude in −Z (self-weight). Set 0 to disable gravity and rely only on surface loads.")
                            )
                        }
                        Toggle("Auto-fix min-Z nodes", isOn: $model.femSettings.autoFixMinZ)
                            .fieldInfo(L("Pins the lowest layer of nodes (base plate) so the model cannot fly off under gravity. Turn off if you define custom supports instead."))
                }
                .formStyle(.columns)
                .padding(.vertical, 4)
            }
            .disabled(model.importedGeometryPath.isEmpty)

            loadsAndSupportsBox(model: model, simple: false)
                .caseInputAnchor("loadsAndSupports")
            FEMMachineElementsBox(isPicking: facePickMode != .none, onPickBearing: { startPick(.bearing) },
                                  onPickBolt: { startPick(.boltHead) }, onShow: { highlightedTriangles = $0 })
            FEMCFDPressureBox()
        }
    }

    private func analysisPage(model: WorkbenchModel) -> some View {
        if isSimple { return AnyView(simpleAnalysisPage(model: model)) }
        return AnyView(detailedAnalysisPage(model: model))
    }

    private func simpleAnalysisPage(model: WorkbenchModel) -> some View {
        @Bindable var model = model
        let currentCatalogID = model.selectedFEMMaterial?.catalogID
        let matchedMaterial = FEMSimpleMaterialChoice.matching(catalogID: currentCatalogID)

        return VStack(alignment: .leading, spacing: 20) {
            simpleModeNote
            CaseChoiceGrid(
                title: L("What do you want to know?"),
                options: FEMAnalysisKind.simpleChoices,
                selection: $model.femSettings.analysisKind
            )
            .caseInputAnchor("analysis")
            CaseChoiceGrid(
                title: L("What is the part made of?"),
                options: FEMSimpleMaterialChoice.allCases.map {
                    CaseChoiceOption(value: $0, title: $0.title, detail: $0.detail, systemImage: $0.systemImage,
                                     isAvailable: MaterialCatalog.material(catalogID: $0.catalogID) != nil)
                },
                selection: Binding<FEMSimpleMaterialChoice?>(
                    get: { matchedMaterial },
                    set: { choice in
                        guard let choice, let material = MaterialCatalog.material(catalogID: choice.catalogID) else { return }
                        model.femSettings.materialID = material.id
                    }
                )
            )
            .caseInputAnchor("material")
            if matchedMaterial == nil, let material = model.selectedFEMMaterial {
                Label(L("Current material: \(material.name). Pick a button above to replace it."), systemImage: "info.circle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .onAppear { model.ensureFEMMaterialSelection() }
    }

    private func detailedAnalysisPage(model: WorkbenchModel) -> some View {
        @Bindable var model = model

        return VStack(alignment: .leading, spacing: 16) {
            GroupBox("Analysis") {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Structural analysis on the VM. Choose the analysis type, the material and the solver resources.")
                        .foregroundStyle(.secondary)
                    Form {
                        LabeledContent {
                            Picker("Backend", selection: $model.femSettings.backend) {
                                ForEach(FEMSolverBackend.allCases) { Text($0.rawValue).tag($0) }
                            }
                            .labelsHidden()
                        } label: {
                            FieldInfoLabel(
                                title: L("Backend"),
                                info: L("Solver of the analysis. CalculiX (ccx) runs in the Multipass VM.")
                            )
                        }
                        LabeledContent {
                            Picker("Analysis", selection: $model.femSettings.analysisKind) {
                                ForEach(FEMAnalysisKind.allCases) { Text($0.title).tag($0) }
                            }
                            .labelsHidden()
                        } label: {
                            FieldInfoLabel(
                                title: L("Analysis type"),
                                info: L("Static (linear, large deformation, plasticity), modal (CalculiX *FREQUENCY) and linear buckling (*BUCKLE). Transient dynamics is reserved.")
                            )
                        }
                        if model.femSettings.analysisKind == .modal {
                            LabeledContent("Modes") {
                                TextField("n", value: $model.femSettings.modalModeCount, format: .number)
                                    .frame(maxWidth: 80)
                            }
                            Toggle(isOn: $model.femSettings.modalExcludeRigidBodyModes) {
                                FieldInfoLabel(title: L("Exclude rigid-body modes"), info: L("For a part without supports: the six rigid-body modes near 0 Hz are left out, so the list starts with the first elastic mode."))
                            }
                            Text("Loads are ignored in a modal analysis; supports define the boundary conditions.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        if model.femSettings.analysisKind == .dynamicTransient {
                            LabeledContent("Duration [s]") {
                                TextField("t", value: $model.femSettings.dynamicDurationSeconds, format: .number)
                                    .frame(maxWidth: 100)
                            }
                            Text("Transient dynamics not wired yet — settings are stored.")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                        LabeledContent {
                            Picker("Material", selection: $model.femSettings.materialID) {
                                Text("Select material…").tag(Optional<UUID>.none)
                                ForEach(MaterialCategory.allCases) { category in
                                    Section(category.title) {
                                        ForEach(model.availableMaterials.filter { $0.category == category }) { material in
                                            Text(material.name).tag(Optional(material.id))
                                        }
                                    }
                                }
                            }
                            .labelsHidden()
                        } label: {
                            FieldInfoLabel(
                                title: L("Material"),
                                info: L("Elastic properties (E, ν, ρ) written into the CalculiX deck. Manage the catalog in the Materials sidebar.")
                            )
                        }
                        LabeledContent {
                            TextField("Threads", value: $model.femSettings.solverThreads, format: .number)
                                .labelsHidden()
                                .frame(maxWidth: 120)
                        } label: {
                            FieldInfoLabel(
                                title: L("CalculiX threads"),
                                info: L("0 selects all available VM cores minus two. A positive value is capped at the VM core count. On Apple silicon the direct solver itself always uses one core, because its multithreaded version is unreliable there; assembly and result recovery use all threads.")
                            )
                        }
                    }
                    .formStyle(.columns)
                    FEMNonlinearSettingsEditor()

                    if let printed = model.printedPartSummary {
                        Label(printed, systemImage: "printer").font(.callout)
                    }
                    if let material = model.selectedFEMMaterial {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(material.elasticSummary)
                                .font(.callout.monospaced())
                                .foregroundStyle(.secondary)
                            Text(material.strengthSummary)
                                .font(.callout.monospaced())
                                .foregroundStyle(.secondary)
                            if let hint = material.strengthBasisHint { Label(hint, systemImage: "info.circle").font(.caption).foregroundStyle(.secondary) }
                            Button("Open Materials library", systemImage: "cylinder.split.1x2") {
                                model.selection = .materials
                            }
                            .buttonStyle(.link)
                        }
                        FEMMaterialReferenceCharts(material: material, peakVonMisesPa: nil)
                    } else {
                        Text("Choose a material from the Materials library.")
                            .foregroundStyle(.orange)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 4)
            }
            .caseInputAnchor("material")

            FEMTemperatureBox()

            GroupBox("Parameter studies") {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Studies are stored with the FEM setup. Each sample becomes a separate, traceable case when run.")
                                .font(.caption).foregroundStyle(.secondary)
                            ForEach($model.femSettings.parameterStudies) { $study in
                                HStack {
                                    TextField("Name", text: $study.name)
                                    Picker("Variable", selection: $study.parameter) {
                                        Text("Gravity").tag(FEMParameterKind.gravity)
                                        Text("Load scale").tag(FEMParameterKind.loadScale)
                                        Text("Element size").tag(FEMParameterKind.elementSize)
                                    }
                                    TextField("Start", value: $study.start, format: .number).frame(width: 70)
                                    TextField("End", value: $study.end, format: .number).frame(width: 70)
                                    TextField("n", value: $study.sampleCount, format: .number).frame(width: 45)
                                    Text("\(study.samples().count) variants").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            Button("Add study", systemImage: "plus") { model.addFEMParameterStudy() }.buttonStyle(.bordered)
                        }.padding(.vertical, 3)
                    }
        }
        .onAppear {
            model.ensureFEMMaterialSelection()
        }
    }

    /// Element size and order are edited in the Mesh step.
    @ViewBuilder
    private func meshSizeFields(model: WorkbenchModel) -> some View {
        @Bindable var model = model
        Form {
                        LabeledContent {
                            TextField(
                                "Element size",
                                value: $model.femSettings.elementSizeMillimetres,
                                format: .number.precision(.fractionLength(2))
                            )
                            .labelsHidden()
                            .frame(maxWidth: 120)
                        } label: {
                            FieldInfoLabel(
                                title: L("Element size [mm]"),
                                info: L("Edge length of the elements. For voxels it must be ≤ the thinnest feature (mast–jib junction, boom walls) or those parts vanish from the solid. Smaller = more elements and longer solves.")
                            )
                        }
                        LabeledContent {
                            Picker("Element order", selection: $model.femSettings.elementOrder) {
                                ForEach(FEMElementOrder.allCases) { Text(verbatim: $0.title).tag($0) }
                            }
                            .labelsHidden()
                        } label: {
                            FieldInfoLabel(
                                title: L("Element order"),
                                info: L("For tetrahedra: 2nd order has mid-side nodes on the curved surface and bends correctly. The voxel mesh always uses first-order hexahedra (C3D8I, or C3D8 on very large meshes).")
                            )
                        }
        }
        .formStyle(.columns)
        .disabled(model.isComputeBusy || model.isFEMSimulationRunning)
    }

    private func loadsAndSupportsBox(model: WorkbenchModel, simple: Bool) -> some View {
        GroupBox("Loads & supports") {
            VStack(alignment: .leading, spacing: 12) {
                Text("Select one or more faces in the preview, confirm with ✓, then choose the load and set direction and magnitude.")
                    .foregroundStyle(.secondary)

                FEMBaseClampNotice()

                if simple {
                    simplePickTiles(model: model)
                }

                HStack(spacing: 14) {
                    Label("\(model.femSettings.surfaceLoads.count) loads", systemImage: "arrow.down.right.and.arrow.up.left")
                    Label("\(model.femSettings.surfaceMoments.count) moments", systemImage: "rotate.3d")
                    Label("\(model.femSettings.surfaceSupports.count + (model.femSettings.autoFixMinZ ? 1 : 0)) supports", systemImage: "pin.fill")
                }
                .font(.caption)
                .foregroundStyle(.secondary)

                if !simple { HStack {
                    Button("Select faces…", systemImage: "checkmark.circle") {
                        facePickMode = .faces
                        draftRegion = nil
                        highlightedTriangles = []
                    }
                    .buttonStyle(.borderedProminent)
                    .fieldInfo(L("Click as many faces as you like (click again to remove), confirm with ✓ in the preview, then choose force, pressure, moment, support or coordinate system. The load acts on all selected faces."))
                    .disabled(model.importedGeometryPath.isEmpty || facePickMode != .none)

                    Button("Add surface load…", systemImage: "arrow.down.square") {
                        facePickMode = .load
                        draftRegion = nil
                        highlightedTriangles = []
                    }
                    .help("Add load")
                    .fieldInfo(L("Click a face in the preview, then set force direction and magnitude. Loads are mapped onto nearby voxel surface nodes."))
                    .disabled(model.importedGeometryPath.isEmpty || facePickMode != .none)

                    Button("Add point load…", systemImage: "arrow.down") {
                        facePickMode = .pointLoad
                        draftRegion = nil
                        highlightedTriangles = []
                    }
                    .fieldInfo(L("Click a point on the preview. The load acts on exterior mesh nodes within a small radius; a direction arrow marks it."))
                    .disabled(model.importedGeometryPath.isEmpty || facePickMode != .none)

                    Button("Add support…", systemImage: "pin") {
                        facePickMode = .support
                        draftRegion = nil
                        highlightedTriangles = []
                    }
                    .help("Add support")
                    .fieldInfo(L("Click a face to constrain selected DOFs (fixed support). Combined with optional min-Z auto-fix for the base."))
                    .disabled(model.importedGeometryPath.isEmpty || facePickMode != .none)

                    Button("Add moment…", systemImage: "arrow.clockwise.circle") {
                        facePickMode = .moment
                        draftRegion = nil
                        highlightedTriangles = []
                    }
                    .help("Add moment")
                    .fieldInfo(L("Pick a face, then enter torque [N·m] and axis, e.g. the axis of a shaft seat. Applied as distributed tangential forces or through a rigid coupling (solids have no rotational DOFs)."))
                    .disabled(model.importedGeometryPath.isEmpty || facePickMode != .none)

                    Button("Add coordinate system…", systemImage: "move.3d") {
                        facePickMode = .coordinateSystem
                        draftRegion = nil
                        highlightedTriangles = []
                    }
                    .fieldInfo(L("Pick a face: a cylinder face gives a cylindrical system on its axis (r, θ, z), any other face a Cartesian one with z′ along its normal. Loads and moments can then be entered in it."))
                    .disabled(model.importedGeometryPath.isEmpty || facePickMode != .none)
                    Spacer()
                } }

                facePickSourceNote(model: model)

                if model.femSettings.surfaceLoads.isEmpty
                    && model.femSettings.surfaceSupports.isEmpty
                    && model.femSettings.surfaceMoments.isEmpty {
                    Text("No loads, moments, or supports yet. Gravity\(model.femSettings.autoFixMinZ ? " + min-Z fix" : "") will still run.")
                        .foregroundStyle(.secondary)
                }

                ForEach(model.femSettings.surfaceLoads) { load in
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 8) {
                                Text(load.name).font(.body.weight(.medium))
                                Label(load.typeTitle, systemImage: load.typeSystemImage)
                                    .font(.caption.weight(.medium))
                                    .padding(.horizontal, 7).padding(.vertical, 2)
                                    .background(Color.red.opacity(0.14), in: Capsule())
                            }
                            Text(verbatim: "\(directionSummary(load)) · \(load.magnitudeKind.title) = \(load.magnitude.formatted(.number.precision(.significantDigits(3))))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(load.region.summaryLine)
                                .font(.caption2.monospaced())
                                .foregroundStyle(.tertiary)
                        }
                        Spacer()
                        Button("Show", systemImage: "eye") {
                            highlightedTriangles = load.region.triangleIndices
                        }
                        Button("Edit", systemImage: "pencil") {
                            loadEditor = .edit(load)
                            highlightedTriangles = load.region.triangleIndices
                        }
                        Button("Remove", role: .destructive) {
                            model.femSettings.surfaceLoads.removeAll { $0.id == load.id }
                            model.persistFEMSettingsToManifest()
                        }
                    }
                    Divider()
                }

                ForEach(model.femSettings.surfaceMoments) { moment in
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(moment.name).font(.body.weight(.medium))
                            Text(momentSummary(moment))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(moment.region.summaryLine)
                                .font(.caption2.monospaced())
                                .foregroundStyle(.tertiary)
                        }
                        Spacer()
                        Button("Show", systemImage: "eye") {
                            highlightedTriangles = moment.region.triangleIndices
                        }
                        Button("Edit", systemImage: "pencil") {
                            momentEditor = .edit(moment)
                            highlightedTriangles = moment.region.triangleIndices
                        }
                        Button("Remove", role: .destructive) {
                            model.femSettings.surfaceMoments.removeAll { $0.id == moment.id }
                            model.persistFEMSettingsToManifest()
                        }
                    }
                    Divider()
                }

                ForEach(model.femSettings.coordinateSystems) { system in
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(system.name).font(.body.weight(.medium))
                            Text(system.summary)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Edit", systemImage: "pencil") {
                            coordinateSystemEditor = .edit(system)
                        }
                        Button("Remove", role: .destructive) {
                            model.femSettings.coordinateSystems.removeAll { $0.id == system.id }
                            model.persistFEMSettingsToManifest()
                        }
                        .disabled(isCoordinateSystemInUse(system.id))
                        .help(isCoordinateSystemInUse(system.id) ? L("A load or moment uses this coordinate system.") : "")
                    }
                    Divider()
                }

                ForEach(model.femSettings.surfaceSupports) { support in
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(support.name).font(.body.weight(.medium))
                            Text(support.restraint.title)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(support.region.summaryLine)
                                .font(.caption2.monospaced())
                                .foregroundStyle(.tertiary)
                        }
                        Spacer()
                        Button("Show", systemImage: "eye") {
                            highlightedTriangles = support.region.triangleIndices
                        }
                        Button("Edit", systemImage: "pencil") {
                            supportEditor = .edit(support)
                            highlightedTriangles = support.region.triangleIndices
                        }
                        Button("Remove", role: .destructive) {
                            model.femSettings.surfaceSupports.removeAll { $0.id == support.id }
                            model.persistFEMSettingsToManifest()
                        }
                    }
                    if support.id != model.femSettings.surfaceSupports.last?.id {
                        Divider()
                    }
                }
            }
            .padding(.vertical, 4)
        }
    }

    /// Basic mode: the pick actions as large tiles; a tile stays highlighted while its pick is active.
    private func simplePickTiles(model: WorkbenchModel) -> some View {
        let disabled = model.importedGeometryPath.isEmpty
        return LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 12, alignment: .top)], alignment: .leading, spacing: 12) {
            pickTile(.support, title: L("Hold faces"), detail: L("Click the faces where the part is fixed, screwed or clamped, then confirm with ✓."), systemImage: "pin.fill")
            pickTile(.load, title: L("Push on faces"), detail: L("Click one or more faces, confirm with ✓ and enter the force, e.g. 100 N downwards."), systemImage: "arrow.down.square")
            pickTile(.pointLoad, title: L("Push at a point"), detail: L("Click a single spot, e.g. where a weight hangs."), systemImage: "arrow.down")
            if facePickMode != .none {
                CaseActionTile(title: L("Cancel picking"), detail: L("Leave pick mode without adding anything."), systemImage: "xmark.circle") {
                    cancelPick()
                }
                .transition(.opacity.combined(with: .scale(scale: 0.95)))
            }
        }
        .disabled(disabled)
        .animation(CaseWorkflowMotion.panel, value: facePickMode)
    }

    private func pickTile(_ mode: FacePickMode, title: String, detail: String, systemImage: String) -> some View {
        CaseActionTile(title: title, detail: detail, systemImage: systemImage, isActive: facePickMode == mode) {
            if facePickMode == mode {
                cancelPick()
            } else {
                facePickMode = mode
                draftRegion = nil
                highlightedTriangles = []
            }
        }
    }

    @MainActor
    private func handleTrianglePick(_ triangleIndex: Int, hitPoint: SIMD3<Float>? = nil, extendsSelection: Bool = false) {
        guard facePickMode != .none else { return }
        let path = model.importedGeometryPath
        guard !path.isEmpty else { return }
        let mode = facePickMode
        if mode == .pathPoints || mode == .probePoint {
            if let hitPoint { addPoint(SIMD3<Double>(hitPoint)) }
            return
        }
        let catalog = faceCatalogPath == path ? faceCatalog : nil
        let featureAngle = min(max(pickFeatureAngle, STLFaceClusterer.fallbackFeatureAngleRange.lowerBound),
                               STLFaceClusterer.fallbackFeatureAngleRange.upperBound)
        let followsCurvature = pickFollowsCurvature
        let collects = mode.collectsFaces
        let extends = collects || (extendsSelection && !mode.isPoint)
        let previous = draftRegion
        model.statusMessage = catalog == nil
            ? L("Clustering face… (large STLs can take a few seconds)")
            : L("Selecting CAD face…")
        Task.detached(priority: .userInitiated) {
            let mesh: STLMesh?
            let cached = await MainActor.run { model.cachedImportedSTLMesh }
            if let cached, cached.triangleCount > 0 {
                mesh = cached
            } else {
                mesh = try? STLAnalyzer().parseSTL(at: path)
                if let mesh {
                    await MainActor.run {
                        model.cachedImportedSTLMesh = mesh
                    }
                }
            }
            let picked: FEMFaceRegion? = mesh.flatMap { mesh in
                let cadFace = catalog?.face(containing: triangleIndex)
                if mode.isPoint {
                    var point = STLFaceClusterer.singleTriangleRegion(from: mesh, triangleIndex: triangleIndex, hitPoint: hitPoint)
                    point?.cadFaceReference = cadFace?.reference
                    return point
                }
                if let cadFace {
                    return STLFaceClusterer.region(from: mesh, triangleIndices: cadFace.triangleIndices,
                                                   cadFaceReference: cadFace.reference)
                }
                // STL (or unmapped STEP face): grow over the tessellation and
                // stop at edges sharper than the chosen angle.
                return STLFaceClusterer.region(
                    from: mesh,
                    seedTriangleIndex: triangleIndex,
                    angleDegrees: followsCurvature ? STLFaceClusterer.defaultAngleDegrees : featureAngle,
                    featureAngleDegrees: featureAngle,
                    maxTriangles: STLFaceClusterer.fullFaceMaxTriangles,
                    selection: followsCurvature ? .tangent : .planar
                )
            }
            let region: FEMFaceRegion? = extends && !collects
                ? mesh.flatMap { mesh in picked.flatMap { STLFaceClusterer.toggled($0, in: previous, mesh: mesh) } }
                : picked
            let pickedAxis: FEMPickedAxis? = mode == .momentAxis
                ? mesh.flatMap { mesh in picked.flatMap { FEMPickedAxis.fitted(to: $0, mesh: mesh) } }
                : nil
            await MainActor.run {
                guard facePickMode == mode else { return }
                guard let picked else {
                    model.statusMessage = L("Could not cluster a face at that pick.")
                    return
                }
                if mode == .momentAxis {
                    guard let pickedAxis else {
                        model.statusMessage = L("No axis found on that face. Click a cylinder face or a flat face.")
                        return
                    }
                    model.statusMessage = pickedAxis.radiusMillimetres.map {
                        String(format: L("Axis of a cylinder face, r ≈ %.3g mm."), $0)
                    } ?? L("Axis along the normal of a flat face.")
                    finishMomentAxisPick(pickedAxis)
                    return
                }
                if collects {
                    // Toggle against the selection as it is now, so quick
                    // successive clicks all count.
                    let current = mesh.flatMap { STLFaceClusterer.toggled(picked, in: draftRegion, mesh: $0) }
                    draftRegion = current
                    highlightedTriangles = current?.triangleIndices ?? []
                    showsLoadTypeChooser = false
                    model.statusMessage = current.map {
                        String(format: L("%@ selected · click more faces, click a face again to remove it, then confirm with ✓."), selectionLabel($0))
                    } ?? L("Selection is empty.")
                    return
                }
                draftRegion = region
                highlightedTriangles = region?.triangleIndices ?? []
                if extends {
                    model.statusMessage = region.map {
                        String(format: L("%@ selected · Shift-click to add or remove faces, then Continue."), selectionLabel($0))
                    } ?? L("Selection is empty.")
                    return
                }
                let capped = picked.triangleIndices.count >= STLFaceClusterer.fullFaceMaxTriangles
                model.statusMessage = picked.cadFaceReference != nil
                    ? L("CAD face selected · \(picked.triangleIndices.count) triangles.")
                    : capped
                        ? L("Surface reconstruction capped at \(picked.triangleIndices.count) triangles.")
                        : L("Reconstructed surface · \(picked.triangleIndices.count) triangles.")
                openEditor(for: mode, region: picked)
            }
        }
    }

    private func openEditor(for mode: FacePickMode, region: FEMFaceRegion) {
        switch mode {
        case .load:
            loadEditor = .create(region)
        case .pointLoad:
            loadEditor = .createPoint(region)
        case .support:
            supportEditor = .create(region)
        case .moment:
            momentEditor = .create(region)
        case .coordinateSystem:
            if let mesh = model.cachedImportedSTLMesh {
                coordinateSystemEditor = .create(FEMCoordinateSystem.fitted(
                    to: region, mesh: mesh,
                    name: String(format: L("CS %d"), model.femSettings.coordinateSystems.count + 1)))
            }
        case .faces:
            showsLoadTypeChooser = true
        case .bearing:
            addBearing(region)
        case .boltHead:
            boltHeadRegion = region
            draftRegion = nil
            highlightedTriangles = []
            facePickMode = .boltThread
        case .boltThread:
            if let boltHeadRegion { addBolt(head: boltHeadRegion, thread: region) } else { cancelPick() }
        case .refinement:
            addRefinement(region)
        case .none, .momentAxis, .pathPoints, .probePoint:
            break
        }
    }

    private func selectionLabel(_ region: FEMFaceRegion) -> String {
        switch region.cadFaceCount {
        case 0: return String(format: L("%d triangles"), region.triangleIndices.count)
        case 1: return L("1 CAD face")
        default: return String(format: L("%d CAD faces"), region.cadFaceCount)
        }
    }

    /// Which pick method is active, and the STL fallback settings.
    @ViewBuilder
    private func facePickSourceNote(model: WorkbenchModel) -> some View {
        let hasSTEPMaster = model.project.geometryReferences
            .first(where: { model.isActiveGeometryReference($0) })?.masterRelativePath != nil
        if let faceCatalog, faceCatalogPath == model.importedGeometryPath {
            Label(String(format: L("Picks select exact STEP faces (%d faces). Each click adds or removes a face."), faceCatalog.faces.count),
                  systemImage: "checkmark.seal")
                .font(.caption)
                .foregroundStyle(.secondary)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                if hasSTEPMaster {
                    HStack(alignment: .firstTextBaseline) {
                        Label(L("This STEP work mesh has no face map, so picks group triangles. Re-tessellate the STEP in Geometry to pick exact CAD faces."),
                              systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                        Button("Open Geometry") { model.selection = .geometry }
                            .controlSize(.small)
                    }
                    .font(.caption)
                }
                HStack(spacing: 12) {
                    Picker("Surface", selection: $pickFollowsCurvature) {
                        Text("Curved (follows tangent)").tag(true)
                        Text("Planar").tag(false)
                    }
                    .fixedSize()
                    LabeledContent {
                        HStack {
                            Slider(value: $pickFeatureAngle, in: STLFaceClusterer.fallbackFeatureAngleRange, step: 1)
                                .frame(maxWidth: 160)
                            Text(String(format: "%.0f°", pickFeatureAngle))
                                .monospacedDigit()
                                .frame(width: 36, alignment: .trailing)
                        }
                    } label: {
                        FieldInfoLabel(
                            title: L("Edge angle"),
                            info: L("A triangle pick grows across neighbouring triangles until the angle between them exceeds this value. Lower values stop at chamfers and grooves; further clicks add more faces.")
                        )
                    }
                }
                .font(.caption)
            }
        }
    }

    private func directionSummary(_ load: FEMSurfaceLoad) -> String {
        switch load.direction {
        case .components:
            let c = load.components
            return String(format: "(%.4g, %.4g, %.4g) %@", c.x, c.y, c.z, load.magnitudeKind == .forceNewtons ? "N" : "Pa")
        case .faceAngle:
            let angle = load.faceAngle ?? FEMFaceAngle()
            return String(format: L("%.3g° to the face, turned %.3g°"), angle.elevationDegrees, angle.turnDegrees)
        case .localSystem: break
        default: return load.direction.title
        }
        guard let system = model.femSettings.coordinateSystems.first(where: { $0.id == load.coordinateSystemID }) else {
            return L("missing coordinate system")
        }
        let c = load.localDirection
        let names = system.kind.axisNames
        return String(format: "%@ (%@=%.2g, %@=%.2g, %@=%.2g)", system.name, names[0], c.x, names[1], c.y, names[2], c.z)
    }

    private func momentSummary(_ moment: FEMSurfaceMoment) -> String {
        let application = (moment.application ?? .distributed).title
        guard let id = moment.coordinateSystemID else {
            let axis = moment.axisOrigin == nil ? moment.axisSummary : moment.axisSummary + " · " + L("clicked axis")
            return moment.application == nil ? axis : axis + " · " + application
        }
        guard let system = model.femSettings.coordinateSystems.first(where: { $0.id == id }) else {
            return L("missing coordinate system")
        }
        let axisName = system.kind == .cylindrical ? "z" : system.kind.axisNames[min(max(moment.localAxisIndex ?? 2, 0), 2)]
        return String(format: L("M = %.3g N·m about %@ of %@"), moment.magnitudeNewtonMetres, axisName, system.name) + " · " + application
    }

    private func isCoordinateSystemInUse(_ id: UUID) -> Bool {
        let settings = model.femSettings
        let cases = [settings.currentLoadCase(named: "")] + settings.loadCases
        return cases.contains { loadCase in
            loadCase.surfaceLoads.contains { $0.coordinateSystemID == id && $0.direction == .localSystem }
                || loadCase.surfaceMoments.contains { $0.coordinateSystemID == id }
        }
    }

    private func upsertCoordinateSystem(_ system: FEMCoordinateSystem) {
        if let index = model.femSettings.coordinateSystems.firstIndex(where: { $0.id == system.id }) {
            model.femSettings.coordinateSystems[index] = system
        } else {
            model.femSettings.coordinateSystems.append(system)
        }
        model.persistFEMSettingsToManifest()
    }

    private var pickModeHint: String {
        switch facePickMode {
        case .load: return L("Pick mode: click a face for a surface load. Orbit is paused.")
        case .pointLoad: return L("Pick mode: click a point for a local load. Orbit is paused.")
        case .support: return L("Pick mode: click a face for a support. Orbit is paused.")
        case .moment: return L("Pick mode: click a face for a surface moment. Orbit is paused.")
        case .coordinateSystem: return L("Pick mode: click a face to place a coordinate system. Orbit is paused.")
        case .faces: return L("Pick mode: click faces to select them, then confirm with ✓.")
        case .momentAxis: return L("Pick mode: click a cylinder face for its axis, or a flat face for its normal.")
        case .bearing, .boltHead, .boltThread, .refinement: return L("Pick mode: click faces to select them, then confirm with ✓.")
        case .pathPoints: return L("Click points on the part · \(model.femPathPoints.count) set")
        case .probePoint: return L("Click the point whose stress the study compares.")
        case .none: return ""
        }
    }

    private func upsertLoad(_ load: FEMSurfaceLoad) {
        if let index = model.femSettings.surfaceLoads.firstIndex(where: { $0.id == load.id }) {
            model.femSettings.surfaceLoads[index] = load
        } else {
            model.femSettings.surfaceLoads.append(load)
        }
        model.persistFEMSettingsToManifest()
    }

    private func upsertSupport(_ support: FEMSurfaceSupport) {
        if let index = model.femSettings.surfaceSupports.firstIndex(where: { $0.id == support.id }) {
            model.femSettings.surfaceSupports[index] = support
        } else {
            // The automatic base clamp only stands in for a missing support.
            if support.restraint == .fixed, model.femSettings.surfaceSupports.isEmpty, model.femSettings.autoFixMinZ {
                model.femSettings.autoFixMinZ = false
                model.statusMessage = L("Your support now holds the part; the automatic clamp of the lowest layer was switched off.")
            }
            model.femSettings.surfaceSupports.append(support)
        }
        model.persistFEMSettingsToManifest()
    }

    private func upsertMoment(_ moment: FEMSurfaceMoment) {
        if let index = model.femSettings.surfaceMoments.firstIndex(where: { $0.id == moment.id }) {
            model.femSettings.surfaceMoments[index] = moment
        } else {
            model.femSettings.surfaceMoments.append(moment)
        }
        model.persistFEMSettingsToManifest()
    }

    private func femAmpel(_ estimate: FEMElementEstimate) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Estimated FEM mesh effort")
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack(spacing: 10) {
                Circle()
                    .fill(estimate.level.color)
                    .frame(width: 14, height: 14)
                Text(estimate.level.title)
                    .fontWeight(.semibold)
                    .foregroundStyle(estimate.level.color)
                Text("· ca. \(estimate.elementsText) elements")
                    .font(.body.monospaced())
            }

            if model.femSettings.usesConformingMesh {
                Text("Element \(estimate.requestedCellMillimetres.formatted(.number.precision(.fractionLength(2)))) mm · tetrahedra without curvature and local refinement")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
            } else if model.femResolvesPrintLines {
                Text("Elements as wide as a print line (\(estimate.effectiveCellMillimetres.formatted(.number.precision(.fractionLength(2)))) mm)")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
            } else {
            Text(
                estimate.isCapped
                    ? "Requested \(estimate.requestedCellMillimetres.formatted(.number.precision(.fractionLength(2)))) mm → effective \(estimate.effectiveCellMillimetres.formatted(.number.precision(.fractionLength(2)))) mm (grid limit \(STLMeshPrep.femMaxGridCells.formatted(.number.notation(.compactName))) cells) · fill ≈ \(Int(FEMElementEstimate.organicFillFraction * 100))%"
                    : "Element \(estimate.requestedCellMillimetres.formatted(.number.precision(.fractionLength(2)))) mm · voxel fill ≈ \(Int(FEMElementEstimate.organicFillFraction * 100))%"
            )
            .font(.caption.monospaced())
            .foregroundStyle(.secondary)
            }

            Text(
                String(
                    format: L("Budget on this Mac: %.0f GB RAM, %d cores — %@"),
                    estimate.hardware.ramGigabytes,
                    estimate.hardware.processorCount,
                    estimate.budget.summary
                )
            )
            .font(.caption)
            .foregroundStyle(.secondary)

            if estimate.isCapped {
                Text("Very fine sizes are capped so the solid hex mesh stays solvable — recreate the case after changing element size.")
                    .font(.caption)
                    .foregroundStyle(.orange)
            } else if estimate.level == .orange || estimate.level == .red {
                Text("Fine voxels on a dense print can produce hundreds of thousands of hexes — expect long mesh/solve times.")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(estimate.level.color.opacity(0.08))
        )
    }

    private func meshPage(model: WorkbenchModel) -> some View {
        @Bindable var model = model

        return VStack(alignment: .leading, spacing: 16) {
            GroupBox("Mesh") {
                VStack(alignment: .leading, spacing: 12) {
                    if !isSimple {
                    Text("“Create case” prepares the folder, “Generate mesh” builds the volume mesh and the solver input. Voxels are cut on this Mac, tetrahedra are built by Gmsh in the VM.")
                        .foregroundStyle(.secondary)
                    }

                    if isSimple {
                        simpleModeNote
                        FEMPrintDetailEditor()
                        if !model.femResolvesPrintLines {
                        CaseChoiceGrid(
                            title: L("How fine should the mesh be?"),
                            options: FEMMeshFineness.allCases.map {
                                CaseChoiceOption(value: $0, title: $0.title, detail: $0.detail, systemImage: $0.systemImage,
                                                 badge: $0 == .medium ? L("Recommended") : nil)
                            },
                            selection: Binding<FEMMeshFineness?>(
                                get: { FEMMeshFineness.matching(elementSizeMillimetres: model.femSettings.elementSizeMillimetres, box: model.geometryBoundingBox) },
                                set: { if let fineness = $0 { model.femSettings.elementSizeMillimetres = fineness.elementSizeMillimetres(for: model.geometryBoundingBox) } }
                            ),
                            minimumWidth: 200
                        )
                        .disabled(model.isComputeBusy || model.isFEMSimulationRunning)
                        Text("Element size: \(model.femSettings.elementSizeMillimetres.formatted(.number.precision(.fractionLength(2)))) mm")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                    } else {
                    LabeledContent {
                        TextField("Case name", text: $model.calculiXCaseName)
                            .labelsHidden()
                            .disabled(model.isComputeBusy || model.isFEMSimulationRunning)
                    } label: {
                        FieldInfoLabel(
                            title: L("Case name"),
                            info: L("Folder name under the Mac mount for this FEM case (geometry, mesh.msh, job.inp, results).")
                        )
                    }

                    FEMMeshMethodEditor(isPicking: facePickMode != .none, onPickRefinement: { startPick(.refinement) },
                                        onShow: { highlightedTriangles = $0 })
                    FEMPrintDetailEditor()
                    if !model.femResolvesPrintLines { meshSizeFields(model: model) }
                    if !model.femSettings.usesConformingMesh, !model.femResolvesPrintLines {
                    Button("Refine voxel mesh 2×", systemImage: "square.grid.4x3.fill") {
                        model.femSettings.elementSizeMillimetres = max(
                            STLMeshPrep.minCellMillimetres,
                            model.femSettings.elementSizeMillimetres / 2
                        )
                    }
                    .fieldInfo(L("Halves the voxel edge length in all three directions. Create a new case to apply it; a full 2× refinement can produce roughly eight times as many elements."))
                    .disabled(model.isComputeBusy || model.isFEMSimulationRunning
                        || model.femSettings.elementSizeMillimetres <= STLMeshPrep.minCellMillimetres)
                    }
                    }
                    if let estimate = model.femElementEstimate {
                        femAmpel(estimate)
                    }
                    if !isSimple, !model.femSettings.usesConformingMesh, !model.femResolvesPrintLines {
                    Text("The voxel grid is refined as a whole. For local refinement use tetrahedra.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                    LabeledContent("Material", value: model.selectedFEMMaterial?.name ?? "—")
                    LabeledContent("Loads", value: "\(model.femSettings.surfaceLoads.count)")
                    LabeledContent("Supports", value: "\(model.femSettings.surfaceSupports.count + model.femSettings.bearings.count)\(model.femSettings.autoFixMinZ ? " + min-Z" : "")")
                    LabeledContent("Case", value: model.calculiXCasePath.isEmpty ? "—" : URL(fileURLWithPath: model.calculiXCasePath).lastPathComponent)

                    if model.isComputeBusy && model.femStep == .mesh {
                        VStack(alignment: .leading, spacing: 6) {
                            ProgressView(value: min(max(model.computeProgress, 0.01), 1.0)) {
                                Text(model.computeDetail.isEmpty ? L("Working…") : model.computeDetail)
                            }
                            Text(ComputeProgressETA.percentLabel(model.computeProgress))
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                        }
                    }

                    Text(model.femMeshStatusText)
                        .font(.caption)
                        .foregroundStyle(model.femMeshFailure == nil ? Color.secondary : Color.red)
                        .textSelection(.enabled)

                    if let quality = model.femMeshQualityReport {
                        Text(quality.summary)
                            .font(.caption)
                            .foregroundStyle(quality.level == .critical ? .red : quality.level == .warning ? .orange : .secondary)
                            .textSelection(.enabled)
                    }

                    HStack {
                        Button("Create case", systemImage: "folder.badge.plus") {
                            Task { await model.createCalculiXCase() }
                        }
                        .fieldInfo(L("Writes the case folder. With voxels it also builds the mesh; recreate the case after changing element size or geometry."))
                        .disabled(
                            model.isComputeBusy
                                || model.isFEMSimulationRunning
                                || model.importedGeometryPath.isEmpty
                                || model.selectedFEMMaterial == nil
                                || model.computeSettings.macPath.isEmpty
                                || model.femSettings.backend != .calculix
                        )

                        Button("Generate mesh", systemImage: "square.grid.3x3") {
                            Task { await model.runCalculiXMesh() }
                        }
                        .fieldInfo(L("Tetrahedra: runs Gmsh in the VM. Voxels: writes the solver input from the existing mesh. Needs Create case first."))
                        .disabled(model.isComputeBusy || model.isFEMSimulationRunning || model.calculiXCasePath.isEmpty)
                        .keyboardShortcut(.defaultAction)
                    }
                    .controlSize(isSimple ? .large : .regular)
                }
                .padding(.vertical, 4)
            }
            .caseInputAnchor("mesh")
            if !isSimple {
                FEMContactBox()
                FEMAdaptiveMeshBox()
                // The print lines fix the element size.
                if !model.femResolvesPrintLines { FEMConvergenceBox(isPicking: facePickMode != .none) { startPick(.probePoint) } }
            }
        }
    }

    /// Key facts shown in the launch summary above the Solve page.
    private var femLaunchSummary: [CaseLaunchSummaryItem<FEMCaseStep>] {
        let settings = model.femSettings
        let part = model.importedGeometryPath.isEmpty
            ? L("None") : URL(fileURLWithPath: model.importedGeometryPath).lastPathComponent
        var supports = "\(settings.surfaceSupports.count + settings.bearings.count)"
        if settings.autoFixMinZ { supports += " + " + L("fixed base") }
        var loads = "\(settings.surfaceLoads.count + settings.surfaceMoments.count)"
        if abs(settings.gravityMagnitude) > 1e-12 { loads += " + " + L("gravity") }
        if !settings.bolts.isEmpty { loads += " + " + L("\(settings.bolts.count) bolt(s)") }
        if settings.rotation != nil { loads += " + " + L("rotation") }
        if settings.temperature.isEnabled { loads += String(format: " + %.0f °C", settings.temperature.operatingCelsius) }
        let solved = settings.solvedLoadCases
        if solved.count > 1 {
            supports = L("\(solved.count) load cases")
            loads = solved.map(\.name).joined(separator: ", ")
        }
        let size = settings.elementSizeMillimetres.formatted(.number.precision(.fractionLength(0...2)))
        return [
            CaseLaunchSummaryItem(id: "part", title: L("Part"), value: part, systemImage: "cube", step: .geometry, anchor: "geometry"),
            CaseLaunchSummaryItem(id: "analysis", title: L("Analysis type"), value: settings.analysisKind.title,
                                  systemImage: settings.analysisKind.simpleSystemImage, step: .analysis, anchor: "analysis"),
            CaseLaunchSummaryItem(id: "material", title: L("Material"), value: model.selectedFEMMaterial?.name ?? L("None"),
                                  systemImage: "square.stack.3d.up", step: .analysis, anchor: "material"),
            CaseLaunchSummaryItem(id: "supports", title: L("Supports"), value: supports,
                                  systemImage: "pin", step: .loads, anchor: "loadsAndSupports"),
            CaseLaunchSummaryItem(id: "loads", title: L("Loads"), value: loads,
                                  systemImage: "arrow.down.to.line.compact", step: .loads, anchor: "loadsAndSupports"),
            CaseLaunchSummaryItem(id: "mesh", title: L("Element size"), value: "\(size) mm",
                                  systemImage: "square.grid.3x3", step: .mesh, anchor: "mesh")
        ]
    }

    private func solvePage(model: WorkbenchModel) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            GroupBox("Solve") {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Runs ccx in the VM. Progress comes from log.ccx on the shared mount; Cancel uses a PID file.")
                        .foregroundStyle(.secondary)

                    LabeledContent("Backend", value: model.femSettings.backend.rawValue)
                    LabeledContent("Compute VM", value: model.computeSettings.vmName)
                    LabeledContent("Case", value: model.calculiXCasePath.isEmpty ? "—" : URL(fileURLWithPath: model.calculiXCasePath).lastPathComponent)

                    if model.isFEMSimulationRunning || (model.isComputeBusy && model.femStep == .solve) {
                        VStack(alignment: .leading, spacing: 6) {
                            // Without iterations there is nothing to measure, so the bar only shows activity.
                            ProgressView(value: model.femSolverConvergence == nil ? nil : min(max(model.computeProgress, 0.01), 1.0)) {
                                Text(model.computeDetail.isEmpty ? L("Running…") : model.computeDetail)
                            }
                            .progressViewStyle(.linear)
                        }
                    }

                    if let convergence = model.femSolverConvergence {
                        CCXConvergenceView(convergence: convergence)
                    }

                    if let failure = model.femMeshFailure {
                        Text("Meshing failed: \(failure)")
                            .font(.caption)
                            .foregroundStyle(.red)
                            .textSelection(.enabled)
                    } else if !model.isFEMSimulationRunning {
                        Text(model.femSolveStatusText)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }

                    Text(model.estimateText(fem: true))
                        .font(.caption).foregroundStyle(.secondary)
                    LatestRunVerdict(model: model, moduleID: "fem.calculix")
                    HStack {
                        Button("Start solver", systemImage: "play.fill") {
                            Task { await model.runCalculiXSolver() }
                        }
                        .disabled(
                            model.calculiXCasePath.isEmpty
                                || model.isFEMSimulationRunning
                                || model.isComputeBusy
                                || model.femSettings.backend != .calculix
                        )
                        .keyboardShortcut(.defaultAction)

                        Button("Cancel") {
                            Task { await model.cancelCalculiXSolver() }
                        }
                        .disabled(!model.isFEMSimulationRunning && !(model.isComputeBusy && model.femStep == .solve))

                        Button("Refresh results", systemImage: "arrow.clockwise") {
                            model.loadCalculiXResults()
                        }
                        .disabled(model.calculiXCasePath.isEmpty || model.isFEMSimulationRunning)
                    }
                }
                .padding(.vertical, 4)
            }
        }
    }

    private func resultsPage(model: WorkbenchModel) -> some View {
        @Bindable var model = model

        return VStack(alignment: .leading, spacing: 16) {
            OutdatedResultNotes(notes: OutdatedResultCheck.femNotes(casePath: model.calculiXCasePath))
            FEMBaseClampNotice()
            FEMLoadCaseResultBox()
            if let modal = model.femModalResults, modal.isBuckling == (model.femSettings.analysisKind == .buckling) {
                FEMModalPanel(modal: modal)
            }
            if let assessment = model.femResultAssessment, model.femModalResults == nil {
                FEMResultDashboard(assessment: assessment)
            }
            if model.femModalResults == nil { FEMNonlinearResultPanel() }
            if let estimate = model.femErrorEstimate {
                Label(String(format: L("Estimated mesh error %.1f %% (energy norm)."), estimate.relativeErrorPercent),
                      systemImage: estimate.relativeErrorPercent <= 10 ? "checkmark.seal" : "exclamationmark.triangle")
                    .foregroundStyle(estimate.relativeErrorPercent <= 10 ? Color.secondary : Color.orange)
                    .fieldInfo(L("From the stress jumps between neighbouring elements. The adaptive mesh on the Mesh page reduces it where it matters."))
            }
            FEMCouplingResultsBox()
            if let material = model.selectedFEMMaterial {
                FEMMaterialReferenceCharts(material: material, peakVonMisesPa: model.femNodalResults?.maxVonMises)
            }
            if model.femResultsMesh != nil || model.femNodalResults != nil {
                GroupBox("Result display") {
                    VStack(alignment: .leading, spacing: 12) {
                        Picker("Color by", selection: $model.femColorQuantity) {
                            Text(ResultsColorQuantity.displacementMagnitude.title)
                                .tag(ResultsColorQuantity.displacementMagnitude)
                            Text(ResultsColorQuantity.vonMises.title)
                                .tag(ResultsColorQuantity.vonMises)
                                .disabled(model.femNodalResults?.maxVonMises == nil)
                            Text(ResultsColorQuantity.safetyFactor.title)
                                .tag(ResultsColorQuantity.safetyFactor)
                                .disabled(model.femNodalResults?.maxVonMises == nil || model.selectedFEMMaterial?.yieldStrengthPa == nil)
                        }
                        .pickerStyle(.segmented)
                        .fieldInfo(L("Scalar field painted on the surface: displacement magnitude |u| in mm, von Mises stress in MPa, or the safety factor yield ÷ von Mises (red below 1 yields, green is safe)."))
                        .onChange(of: model.femColorQuantity) { _, _ in
                            model.refreshFEMResultsMesh()
                        }

                        if let warning = model.femDisplacementWarning {
                            Text(warning)
                                .font(.caption)
                                .foregroundStyle(.orange)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        Toggle("Min / max labels", isOn: $model.showFieldExtremaLabels)
                            .fieldInfo(L("Billboard labels at the minimum and maximum samples of the current field on the preview mesh."))

                        if model.femHasVoxelResult {
                            Toggle("Show on the real part surface", isOn: $model.femShowsRealSurface)
                                .fieldInfo(L("Paints the results on the smooth geometry instead of the voxel steps. The calculation still uses the voxels, so stresses right at the surface stay approximate; a tetrahedral mesh is more accurate there."))
                            if let note = model.femSurfaceNote {
                                Text(note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            }
                        }

                        if let mesh = model.femResultsMesh, !mesh.vertices.isEmpty {
                            Label("The deformed result is shown in the preview above. Drag the slider there to scale the deformation.", systemImage: "arrow.up")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            Text("FRD parsed but no surface triangles were extracted. Check element types in the FRD.")
                                .foregroundStyle(.orange)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
            if model.femSettings.analysisKind == .staticLinear, model.femNodalResults?.maxVonMises != nil {
                FEMFatiguePanel()
            }
            if model.femNodalResults != nil, !model.calculiXCasePath.isEmpty {
                Button("Open in Results", systemImage: "square.split.2x1") { model.showInResults(casePath: model.calculiXCasePath) }
                    .help(L("Sections, iso-surfaces, probes and comparisons with other cases."))
            }
            if !isSimple { FEMStressPathBox(isPicking: facePickMode != .none) { startPick(.pathPoints) } }
            if !model.calculiXCasePath.isEmpty {
                ComputeTimingSummaryView(casePath: model.calculiXCasePath)
            }
            GroupBox("Validation") {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Check these conditions before using the result for a design decision. This is a plausibility review, not a certification.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    ForEach(model.femValidationChecks) { check in FEMCheckRow(check: check) }
                }
                .padding(.vertical, 4)
            }
            GroupBox("Detailed values") {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Displacement and stress from job.frd. Export PNG or a short deformation video from the preview above.")
                        .foregroundStyle(.secondary)

                    if let warning = model.resultInputWarning(moduleID: "fem.calculix") {
                        Label(warning, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                    }
                    if let summary = model.femResultsSummary {
                        LabeledContent("job.frd", value: summary.frdPresent ? L("present") : L("missing"))
                        LabeledContent("job.dat", value: summary.datPresent ? L("present") : L("missing"))
                        LabeledContent("log.ccx", value: summary.logPresent ? L("present") : L("missing"))
                        if let displayU = summary.displayDisplacementMagnitude ?? summary.maxDisplacementMagnitude {
                            LabeledContent("typical |u| (p95)", value: String(format: "%.4g m", displayU))
                        }
                        if let maxU = summary.maxDisplacementMagnitude,
                           let displayU = summary.displayDisplacementMagnitude,
                           maxU > displayU * 20 {
                            LabeledContent("raw max |u|", value: String(format: L("%.4g m (outliers)"), maxU))
                        }
                        if let displayVM = summary.displayVonMises ?? summary.maxVonMises {
                            LabeledContent("von Mises color scale (p95)", value: String(format: L("%.2f MPa"), displayVM / 1e6))
                        }
                        if let maxVM = summary.maxVonMises {
                            LabeledContent {
                                Text(String(format: L("%.2f MPa"), maxVM / 1e6))
                                    .foregroundStyle(model.femStressUtilization.map { $0 > 1.02 } == true ? Color.orange : Color.primary)
                            } label: {
                                FieldInfoLabel(
                                    title: L("Actual peak von Mises"),
                                    info: L("Highest FEM node stress. Topo-Opt compares this value with the allowable; the p95 color scale can be lower.")
                                )
                            }
                            if let position = summary.peakVonMisesPosition {
                                LabeledContent("Peak position (X, Y, Z)", value: String(format: "(%.1f, %.1f, %.1f) mm", position.x * 1e3, position.y * 1e3, position.z * 1e3))
                            }
                        }

                        if let yield = model.femEffectiveMaterial?.yieldStrengthPa, yield > 0 {
                            LabeledContent {
                                Text(String(format: L("%.1f MPa"), yield / 1e6))
                            } label: {
                                FieldInfoLabel(
                                    title: L("Yield Rp"),
                                    info: L("Material yield / proof stress from the FEM material. Residual safety = Rp ÷ peak von Mises.")
                                )
                            }
                            LabeledContent {
                                Text(String(format: "%.2f", model.topoSettings.safetyFactor))
                            } label: {
                                FieldInfoLabel(
                                    title: L("Design safety factor"),
                                    info: L("Target SF from Topo-Opt setup. Allowable stress = Rp / this value. After a verification solve you want residual SF ≥ design SF.")
                                )
                            }
                            let allowable = yield / max(model.topoSettings.safetyFactor, 0.1)
                            LabeledContent("Topo-Opt allowable", value: String(format: L("%.2f MPa"), allowable / 1e6))
                            if let maxVM = summary.maxVonMises, maxVM > allowable * 1.02 {
                                Label("The original FEM case exceeds the Topo-Opt limit at the peak; removing material is blocked.", systemImage: "exclamationmark.triangle")
                                    .foregroundStyle(.orange)
                            }
                            if let residual = model.femResidualSafetyFactor {
                                LabeledContent {
                                    Text(String(format: "%.2f", residual))
                                        .foregroundStyle(residual + 1e-9 >= model.topoSettings.safetyFactor ? Color.primary : Color.orange)
                                } label: {
                                    FieldInfoLabel(
                                        title: L("Residual safety factor"),
                                        info: L("Rp / actual peak von Mises from this solve. Below the design SF, the original part exceeds the Topo-Opt allowable.")
                                    )
                                }
                            }
                            if let util = model.femStressUtilization {
                                LabeledContent {
                                    Text(String(format: L("%.0f%% of allowable"), util * 100))
                                        .foregroundStyle(util <= 1.02 ? Color.primary : Color.orange)
                                } label: {
                                    FieldInfoLabel(
                                        title: L("Utilization"),
                                        info: L("Actual peak von Mises ÷ (Rp / design SF). Above 100% exceeds the Topo-Opt allowable. The color scale uses p95 and can hide local peaks.")
                                    )
                                }
                            }
                        } else {
                            Text("Select a material with yield strength to see residual safety factors.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        if summary.nodeCount > 0 {
                            LabeledContent("Surface mesh", value: L("\(summary.surfaceTriangleCount) tris · \(summary.nodeCount) nodes"))
                        }
                        Text(summary.statusLine)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        if !summary.datTail.isEmpty {
                            Text(summary.datTail)
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                    } else {
                        LabeledContent("Status", value: model.femSolveStatusText)
                    }

                    HStack {
                        Button("Refresh", systemImage: "arrow.clockwise") {
                            model.loadCalculiXResults()
                        }
                        .disabled(model.calculiXCasePath.isEmpty)

                        Button("Open in Finder", systemImage: "folder") {
                            model.openCalculiXCaseInFinder()
                        }
                        .disabled(model.calculiXCasePath.isEmpty)
                    }

                }
                .padding(.vertical, 4)
            }

            if !model.femStressHotspots.isEmpty || !model.femDisplacementHotspots.isEmpty {
                GroupBox("Critical hotspots") {
                    VStack(alignment: .leading, spacing: 10) {
                        hotspotList(L("von Mises stress"), hotspots: model.femStressHotspots, unitScale: 1e-6, unit: "MPa")
                        hotspotList(L("Displacement"), hotspots: model.femDisplacementHotspots, unitScale: 1e3, unit: "mm")
                        Button("Export hotspots CSV…", systemImage: "square.and.arrow.up") { model.exportFEMHotspotsCSV() }
                            .buttonStyle(.bordered)
                    }
                    .padding(.vertical, 3)
                }
            }

        }
        .onAppear {
            if model.femResultsSummary == nil, !model.calculiXCasePath.isEmpty {
                model.loadCalculiXResults()
            }
        }
    }

    @ViewBuilder
    private func hotspotList(_ title: String, hotspots: [FEMHotspot], unitScale: Double, unit: String) -> some View {
        if !hotspots.isEmpty {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.caption.weight(.semibold))
                ForEach(hotspots) { hotspot in
                    Text(String(format: L("Node %d · %.4g %@ · (%.3g, %.3g, %.3g) mm"), hotspot.nodeID, hotspot.value * unitScale, unit, hotspot.positionMetres.x * 1e3, hotspot.positionMetres.y * 1e3, hotspot.positionMetres.z * 1e3))
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

/// One-way CFD → FEM coupling: wall pressure of a CFD case as load.
private struct FEMCFDPressureBox: View {
    @Environment(WorkbenchModel.self) private var model
    @State private var fieldSummary = ""

    var body: some View {
        @Bindable var model = model
        GroupBox("CFD wall pressure") {
            VStack(alignment: .leading, spacing: 8) {
                Toggle(L("Apply the wall pressure of a CFD case"), isOn: Binding(
                    get: { model.femSettings.cfdPressureLoad != nil },
                    set: { enabled in
                        model.femSettings.cfdPressureLoad = enabled
                            ? FEMCFDPressureLoad(casePath: model.openFOAMCasePath, density: model.cfdSettings.fluidDensity)
                            : nil
                        fieldSummary = ""
                    }
                ))
                .disabled(model.openFOAMCasePath.isEmpty && model.femSettings.cfdPressureLoad == nil)
                if model.openFOAMCasePath.isEmpty && model.femSettings.cfdPressureLoad == nil {
                    Text(L("Solve a CFD case of the same geometry first.")).font(.caption).foregroundStyle(.secondary)
                }
                if let load = model.femSettings.cfdPressureLoad {
                    LabeledContent(L("CFD case"), value: URL(fileURLWithPath: load.casePath).lastPathComponent)
                    HStack {
                        Text(L("Density [kg/m³]")).font(.caption)
                        TextField("", value: binding(\.density), format: .number).frame(width: 80).textFieldStyle(.roundedBorder)
                        Toggle(L("Kinematic pressure (p/ρ)"), isOn: binding(\.pressureIsKinematic))
                    }
                    HStack {
                        Text(L("Load factor")).font(.caption)
                        TextField("", value: binding(\.scale), format: .number).frame(width: 60).textFieldStyle(.roundedBorder)
                        Text(L("Search distance [mm]")).font(.caption)
                        TextField("", value: binding(\.maxDistanceMillimetres), format: .number).frame(width: 60).textFieldStyle(.roundedBorder)
                    }
                    HStack {
                        Button(L("Read pressure field"), systemImage: "arrow.down.doc") { readField(load) }
                        if !load.casePath.isEmpty && load.casePath != model.openFOAMCasePath && !model.openFOAMCasePath.isEmpty {
                            Button(L("Use current CFD case"), systemImage: "wind") { model.femSettings.cfdPressureLoad?.casePath = model.openFOAMCasePath }
                        }
                    }
                    if !fieldSummary.isEmpty { Text(fieldSummary).font(.caption).foregroundStyle(.secondary) }
                    Text(L("Each exterior FEM face takes the pressure of the nearest CFD wall point and is loaded with p · A along its inward normal. Incompressible OpenFOAM solvers store p/ρ, so the density converts it to pascal. The resultant is written as a comment into job.inp."))
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.vertical, 4)
        }
    }

    private func binding<T>(_ keyPath: WritableKeyPath<FEMCFDPressureLoad, T>) -> Binding<T> {
        Binding(
            get: { model.femSettings.cfdPressureLoad![keyPath: keyPath] },
            set: { model.femSettings.cfdPressureLoad?[keyPath: keyPath] = $0 }
        )
    }

    private func readField(_ load: FEMCFDPressureLoad) {
        do {
            let field = try CFDPressureLoadMapper.readField(load)
            if let range = field.range {
                fieldSummary = String(format: L("%d wall samples · p from %.4g to %.4g Pa"), field.points.count, range.lowerBound, range.upperBound)
            }
        } catch {
            fieldSummary = error.localizedDescription
        }
    }
}

/// One pass / warning / fail line of a FEM checklist.
struct FEMCheckRow: View {
    let check: FEMValidationCheck
    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: check.state == .pass ? "checkmark.circle.fill" : check.state == .warning ? "exclamationmark.triangle.fill" : "xmark.octagon.fill")
                .foregroundStyle(check.state == .pass ? .green : check.state == .warning ? .orange : .red)
            VStack(alignment: .leading, spacing: 2) {
                Text(check.title).font(.caption.weight(.semibold))
                Text(check.detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Verdict banner and key figures at the top of the FEM results.
struct FEMResultDashboard: View {
    let assessment: FEMResultAssessment

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: icon).font(.title2).foregroundStyle(color)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.headline).foregroundStyle(color)
                    Text(assessment.headline).font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(12)
            .background(color.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
            HStack(spacing: 10) {
                tile(L("Min. safety factor"), value: assessment.minimumSafetyFactor.map { String(format: "%.2f", $0) } ?? "—",
                     detail: String(format: L("target %.2f"), assessment.designSafetyFactor), color: sfColor(assessment.minimumSafetyFactor))
                tile(L("SF away from peaks"), value: assessment.typicalSafetyFactor.map { String(format: "%.2f", $0) } ?? "—",
                     detail: L("yield ÷ p95 stress"), color: sfColor(assessment.typicalSafetyFactor))
                tile(L("Peak von Mises"), value: assessment.peakVonMisesPa.map { String(format: "%.1f MPa", $0 / 1e6) } ?? "—",
                     detail: assessment.typicalVonMisesPa.map { String(format: L("p95 %.1f MPa"), $0 / 1e6) } ?? "", color: .blue)
                tile(L("Max. displacement"), value: assessment.maxDisplacementMetres.map { String(format: "%.3g mm", $0 * 1e3) } ?? "—",
                     detail: L("magnitude |u|"), color: .purple)
            }
            ForEach(assessment.checks) { FEMCheckRow(check: $0) }
        }
    }

    private var color: Color {
        switch assessment.verdict {
        case .pass: return .green
        case .review: return .orange
        case .fail: return .red
        }
    }
    private var icon: String {
        switch assessment.verdict {
        case .pass: return "checkmark.seal.fill"
        case .review: return "exclamationmark.triangle.fill"
        case .fail: return "xmark.octagon.fill"
        }
    }
    private var title: String {
        switch assessment.verdict {
        case .pass: return L("Passes")
        case .review: return L("Review needed")
        case .fail: return L("Does not pass")
        }
    }
    private func sfColor(_ value: Double?) -> Color {
        guard let value else { return .secondary }
        return value >= assessment.designSafetyFactor ? .green : (value >= 1 ? .orange : .red)
    }
    private func tile(_ title: String, value: String, detail: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title3.weight(.semibold).monospacedDigit()).foregroundStyle(color)
            Text(detail).font(.caption2).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(color.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
    }
}

/// What a confirmed face selection becomes.
private enum FaceLoadType: CaseIterable, Identifiable {
    case force, pressure, moment, support, coordinateSystem

    var id: Self { self }

    var title: String {
        switch self {
        case .force: return L("Force")
        case .pressure: return L("Pressure")
        case .moment: return L("Moment")
        case .support: return L("Support")
        case .coordinateSystem: return L("Coordinate system")
        }
    }

    var detail: String {
        switch self {
        case .force: return L("Total force on all selected faces, in a direction or along their normals")
        case .pressure: return L("Pressure on all selected faces, each along its own normal")
        case .moment: return L("Torque about an axis, e.g. a shaft axis")
        case .support: return L("Fix the selected faces, fully or in some directions")
        case .coordinateSystem: return L("Fit a local system to the faces, e.g. a shaft axis")
        }
    }

    var systemImage: String {
        switch self {
        case .force: return "arrow.down.square"
        case .pressure: return "arrow.down.right.and.arrow.up.left"
        case .moment: return "arrow.clockwise.circle"
        case .support: return "pin"
        case .coordinateSystem: return "move.3d"
        }
    }
}

private enum LoadEditorState: Identifiable {
    case create(FEMFaceRegion)
    case createPressure(FEMFaceRegion)
    case createPoint(FEMFaceRegion)
    case edit(FEMSurfaceLoad)

    var id: String {
        switch self {
        case .create(let region): return "create-\(region.id.uuidString)"
        case .createPressure(let region): return "pressure-\(region.id.uuidString)"
        case .createPoint(let region): return "point-\(region.id.uuidString)"
        case .edit(let load): return load.id.uuidString
        }
    }

    var draft: FEMSurfaceLoad {
        switch self {
        case .create(let region):
            return FEMSurfaceLoad(region: region)
        case .createPressure(let region):
            return FEMSurfaceLoad(name: L("Pressure"), region: region, direction: .normalInward,
                                  magnitudeKind: .pressurePascals, magnitude: 100_000)
        case .createPoint(let region):
            return FEMSurfaceLoad(name: L("Point load"), region: region, magnitudeKind: .forceNewtons,
                                  applicationRadiusMillimetres: 2)
        case .edit(let load):
            return load
        }
    }
}

private enum SupportEditorState: Identifiable {
    case create(FEMFaceRegion)
    case edit(FEMSurfaceSupport)

    var id: String {
        switch self {
        case .create(let region): return "create-\(region.id.uuidString)"
        case .edit(let support): return support.id.uuidString
        }
    }

    var draft: FEMSurfaceSupport {
        switch self {
        case .create(let region):
            return FEMSurfaceSupport(region: region)
        case .edit(let support):
            return support
        }
    }
}

private enum MomentEditorState: Identifiable {
    case create(FEMFaceRegion)
    case edit(FEMSurfaceMoment)
    /// Back from clicking the axis in the view, with the draft as it was.
    case resume(FEMSurfaceMoment, isNew: Bool, token: UUID)

    var id: String {
        switch self {
        case .create(let region): return "create-\(region.id.uuidString)"
        case .edit(let moment): return moment.id.uuidString
        case .resume(_, _, let token): return "resume-\(token.uuidString)"
        }
    }

    var isNew: Bool {
        switch self {
        case .create: return true
        case .edit: return false
        case .resume(_, let isNew, _): return isNew
        }
    }

    var draft: FEMSurfaceMoment {
        switch self {
        case .create(let region):
            var moment = FEMSurfaceMoment(region: region)
            moment.application = .distributed
            return moment
        case .edit(let moment), .resume(let moment, _, _):
            return moment
        }
    }
}

private struct PendingMomentAxis {
    var moment: FEMSurfaceMoment
    var isNew: Bool
}

private enum CoordinateSystemEditorState: Identifiable {
    case create(FEMCoordinateSystem)
    case edit(FEMCoordinateSystem)

    var id: String {
        switch self {
        case .create(let system): return "create-\(system.id.uuidString)"
        case .edit(let system): return system.id.uuidString
        }
    }

    var draft: FEMCoordinateSystem {
        switch self {
        case .create(let system), .edit(let system): return system
        }
    }
}

/// Choice of coordinate system in the load and moment editors: an existing
/// one, or the cylinder axis fitted to the picked face (created on save).
private enum CoordinateSystemChoice: Hashable {
    case none
    case existing(UUID)
    case fittedFace
}

private struct SurfaceLoadEditorSheet: View {
    @State private var draft: FEMSurfaceLoad
    @State private var systemChoice: CoordinateSystemChoice
    let coordinateSystems: [FEMCoordinateSystem]
    let fittedSystem: FEMCoordinateSystem?
    let onSave: (FEMSurfaceLoad, FEMCoordinateSystem?) -> Void
    let onCancel: () -> Void

    init(state: LoadEditorState, coordinateSystems: [FEMCoordinateSystem], fittedSystem: FEMCoordinateSystem?,
         onSave: @escaping (FEMSurfaceLoad, FEMCoordinateSystem?) -> Void, onCancel: @escaping () -> Void) {
        let draft = state.draft
        _draft = State(initialValue: draft)
        self.coordinateSystems = coordinateSystems
        self.fittedSystem = fittedSystem
        if let id = draft.coordinateSystemID, coordinateSystems.contains(where: { $0.id == id }) {
            _systemChoice = State(initialValue: .existing(id))
        } else if let first = coordinateSystems.first {
            _systemChoice = State(initialValue: .existing(first.id))
        } else {
            _systemChoice = State(initialValue: fittedSystem == nil ? .none : .fittedFace)
        }
        self.onSave = onSave
        self.onCancel = onCancel
    }

    private var selectedSystem: FEMCoordinateSystem? {
        switch systemChoice {
        case .none: return nil
        case .existing(let id): return coordinateSystems.first { $0.id == id }
        case .fittedFace: return fittedSystem
        }
    }

    private var localAvailable: Bool { !coordinateSystems.isEmpty || fittedSystem != nil }

    /// A curved face has no single angle; it keeps the choice only if it was made before.
    private var availableDirections: [FEMLoadDirection] {
        FEMLoadDirection.allCases.filter {
            switch $0 {
            case .localSystem: return localAvailable
            case .faceAngle: return !draft.region.isCurved || draft.direction == .faceAngle
            default: return true
            }
        }
    }

    private func worldComponent(_ axis: Int) -> Binding<Double> {
        Binding(get: { draft.components[axis] }, set: { value in
            var c = draft.components
            c[axis] = value
            draft.components = c
        })
    }

    private var faceAngle: Binding<FEMFaceAngle> {
        Binding(get: { draft.faceAngle ?? FEMFaceAngle() }, set: { draft.faceAngle = $0 })
    }

    private func component(_ index: Int) -> Binding<Double> {
        Binding(
            get: { (draft.localComponents ?? [0, 1, 0])[index] },
            set: { value in
                var c = draft.localComponents ?? [0, 1, 0]
                c[index] = value
                draft.localComponents = c
            }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(draft.typeTitle)
                .font(.title2.weight(.semibold))
            Text(draft.region.summaryLine)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)

            Form {
                Picker("Load type", selection: Binding(get: { draft.isPointLoad }, set: { draft.setPointLoad($0) })) {
                    Text("Surface load").tag(false)
                    Text("Point load").tag(true)
                }
                .pickerStyle(.segmented)
                Text(draft.isPointLoad
                     ? L("Acts on a small spot around the picked point, or around the middle of a picked face.")
                     : L("Spread evenly over the whole picked face."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField("Name", text: $draft.name)
                Picker("Direction", selection: Binding(get: { draft.direction }, set: { draft.changeDirection(to: $0) })) {
                    ForEach(availableDirections) { Text($0.title).tag($0) }
                }
                if draft.direction == .components {
                    let unit = draft.magnitudeKind == .forceNewtons ? "N" : "Pa"
                    ForEach(0..<3, id: \.self) { axis in
                        TextField("F\(["x", "y", "z"][axis]) [\(unit)]", value: worldComponent(axis),
                                  format: .number.precision(.significantDigits(1...6)))
                    }
                    Text("Along the axes of the part, as shown in the 3D view.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if draft.direction == .faceAngle {
                    LabeledContent("Angle to the face [°]") {
                        HStack {
                            Slider(value: faceAngle.elevationDegrees, in: -90...90).frame(width: 150)
                            TextField("Angle to the face [°]", value: faceAngle.elevationDegrees, format: .number.precision(.fractionLength(0...2)))
                                .labelsHidden().frame(width: 60)
                        }
                    }
                    LabeledContent("Turned within the face [°]") {
                        HStack {
                            Slider(value: faceAngle.turnDegrees, in: -180...180).frame(width: 150)
                            TextField("Turned within the face [°]", value: faceAngle.turnDegrees, format: .number.precision(.fractionLength(0...2)))
                                .labelsHidden().frame(width: 60)
                        }
                    }
                    let reference = FEMFaceAngle.reference(normal: SIMD3(draft.region.normalX, draft.region.normalY, draft.region.normalZ)).axisName
                    Text("90° pushes straight in, 0° slides along the face, −90° pulls. Turned 0° points along \(reference) of the part.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if draft.direction == .localSystem {
                    Picker("Coordinate system", selection: $systemChoice) {
                        ForEach(coordinateSystems) { Text($0.name).tag(CoordinateSystemChoice.existing($0.id)) }
                        if fittedSystem != nil {
                            Text("Axis of the picked face (new)").tag(CoordinateSystemChoice.fittedFace)
                        }
                    }
                    if let system = selectedSystem {
                        Text(system.summary)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        let names = system.kind.axisNames
                        TextField(names[0], value: component(0), format: .number)
                        TextField(names[1], value: component(1), format: .number)
                        TextField(names[2], value: component(2), format: .number)
                        if system.kind == .cylindrical {
                            Text("Cylindrical directions turn with each node: θ = (0, 1, 0) is tangential around the axis everywhere on the face, r = (1, 0, 0) radial.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                if draft.applicationRadiusMillimetres == nil {
                    Picker("Magnitude", selection: $draft.magnitudeKind) {
                        ForEach(FEMLoadMagnitudeKind.allCases) { Text($0.title).tag($0) }
                    }
                } else {
                    TextField("Effective radius [mm]", value: Binding(
                        get: { draft.applicationRadiusMillimetres ?? 2 },
                        set: { draft.applicationRadiusMillimetres = max(0.1, $0) }
                    ), format: .number.precision(.fractionLength(2)))
                }
                if draft.direction == .components {
                    LabeledContent(draft.magnitudeKind == .forceNewtons ? L("Amount [N]") : L("Amount [Pa]")) {
                        Text(String(format: "%.5g", draft.magnitude)).monospacedDigit()
                    }
                } else {
                    TextField(
                        draft.magnitudeKind == .forceNewtons ? "Force [N]" : "Pressure [Pa]",
                        value: $draft.magnitude,
                        format: .number.precision(.significantDigits(4))
                    )
                }
            }
            .formStyle(.grouped)
            .frame(minWidth: 460)

            if draft.direction == .localSystem, selectedSystem?.kind == .cylindrical {
                Text(String(format: L("Total |F| = %.4g N, distributed by area over the face; each node's force follows its local direction."), draft.totalForceNewtons))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                let force = resolvedDraft().forceVectorNewtons(coordinateSystems: coordinateSystems + (fittedSystem.map { [$0] } ?? []))
                Text(String(format: L("Resultant ≈ (%.3g, %.3g, %.3g) N"), force.0, force.1, force.2))
                    .font(.callout.monospaced())
                    .foregroundStyle(.secondary)
            }

            HStack {
                Spacer()
                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button("Save", systemImage: "square.and.arrow.down") {
                    let newSystem = draft.direction == .localSystem && systemChoice == .fittedFace ? fittedSystem : nil
                    onSave(resolvedDraft(), newSystem)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                          || (draft.direction == .localSystem && selectedSystem == nil))
            }
        }
        .padding(24)
    }

    private func resolvedDraft() -> FEMSurfaceLoad {
        var load = draft
        if load.direction == .localSystem {
            load.coordinateSystemID = selectedSystem?.id
            if load.localComponents == nil { load.localComponents = [0, 1, 0] }
        } else {
            load.coordinateSystemID = nil
        }
        return load
    }
}

private struct SurfaceSupportEditorSheet: View {
    @State private var draft: FEMSurfaceSupport
    let onSave: (FEMSurfaceSupport) -> Void
    let onCancel: () -> Void

    init(state: SupportEditorState, onSave: @escaping (FEMSurfaceSupport) -> Void, onCancel: @escaping () -> Void) {
        _draft = State(initialValue: state.draft)
        self.onSave = onSave
        self.onCancel = onCancel
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Support")
                .font(.title2.weight(.semibold))
            Text(draft.region.summaryLine)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)

            Form {
                TextField("Name", text: $draft.name)
                Picker("Restraint", selection: $draft.restraint) {
                    ForEach(FEMSupportRestraint.allCases) { Text($0.title).tag($0) }
                }
            }
            .formStyle(.grouped)
            .frame(minWidth: 420)

            HStack {
                Spacer()
                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button("Save", systemImage: "square.and.arrow.down") { onSave(draft) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(24)
    }
}

/// Which axis a moment turns about.
private enum MomentAxisChoice: Hashable {
    /// A world vector through the centroid of the face nodes.
    case worldVector
    /// An axis clicked on the part (cylinder axis or face normal).
    case clicked
    /// The axis of the moment's own faces, saved as a new coordinate system.
    case fittedFace
    /// One axis of an existing coordinate system (0 = x′, 1 = y′, 2 = z′).
    case systemAxis(UUID, Int)
}

private struct SurfaceMomentEditorSheet: View {
    @State private var draft: FEMSurfaceMoment
    @State private var axisChoice: MomentAxisChoice
    let coordinateSystems: [FEMCoordinateSystem]
    let fittedSystem: FEMCoordinateSystem?
    let revolutionCoverage: Double?
    let onSave: (FEMSurfaceMoment, FEMCoordinateSystem?) -> Void
    let onPickAxis: (FEMSurfaceMoment) -> Void
    let onCancel: () -> Void

    init(state: MomentEditorState, coordinateSystems: [FEMCoordinateSystem], fittedSystem: FEMCoordinateSystem?,
         revolutionCoverage: Double?,
         onSave: @escaping (FEMSurfaceMoment, FEMCoordinateSystem?) -> Void,
         onPickAxis: @escaping (FEMSurfaceMoment) -> Void,
         onCancel: @escaping () -> Void) {
        let draft = state.draft
        _draft = State(initialValue: draft)
        self.coordinateSystems = coordinateSystems
        self.fittedSystem = fittedSystem
        self.revolutionCoverage = revolutionCoverage
        if let id = draft.coordinateSystemID, let system = coordinateSystems.first(where: { $0.id == id }) {
            let index = system.kind == .cylindrical ? 2 : min(max(draft.localAxisIndex ?? 2, 0), 2)
            _axisChoice = State(initialValue: .systemAxis(id, index))
        } else if draft.coordinateSystemID == nil, draft.axisOrigin != nil {
            _axisChoice = State(initialValue: .clicked)
        } else if draft.coordinateSystemID == nil, case .create = state, fittedSystem != nil {
            // A shaft seat: torque about its own axis is what is usually meant.
            _axisChoice = State(initialValue: .fittedFace)
        } else {
            _axisChoice = State(initialValue: .worldVector)
        }
        self.onSave = onSave
        self.onPickAxis = onPickAxis
        self.onCancel = onCancel
    }

    /// The draft with the chosen axis written into it.
    private func resolvedDraft() -> FEMSurfaceMoment {
        var moment = draft
        switch axisChoice {
        case .worldVector:
            moment.coordinateSystemID = nil
            moment.axisOrigin = nil
            moment.axisRadiusMillimetres = nil
        case .clicked:
            moment.coordinateSystemID = nil
        case .fittedFace:
            moment.coordinateSystemID = fittedSystem?.id
            moment.localAxisIndex = 2
            moment.axisOrigin = nil
            moment.axisRadiusMillimetres = nil
        case .systemAxis(let id, let index):
            moment.coordinateSystemID = id
            moment.localAxisIndex = index
            moment.axisOrigin = nil
            moment.axisRadiusMillimetres = nil
        }
        if moment.application == nil { moment.application = .distributed }
        return moment
    }

    private var axisSummary: String? {
        switch axisChoice {
        case .worldVector:
            return nil
        case .clicked:
            guard let o = draft.axisOrigin else { return nil }
            let radius = draft.axisRadiusMillimetres.map { String(format: L(" · r = %.3g mm"), $0) } ?? ""
            return String(format: L("Through (%.3g, %.3g, %.3g) mm · direction (%.3f, %.3f, %.3f)"),
                          o.x, o.y, o.z, draft.axisX, draft.axisY, draft.axisZ) + radius
        case .fittedFace:
            return fittedSystem?.summary
        case .systemAxis(let id, _):
            return coordinateSystems.first { $0.id == id }?.summary
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Surface moment")
                .font(.title2.weight(.semibold))
            Text(draft.region.summaryLine)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)

            Form {
                TextField("Name", text: $draft.name)
                TextField("Torque [N·m]", value: $draft.magnitudeNewtonMetres, format: .number.precision(.significantDigits(4)))
                Picker("Axis", selection: $axisChoice) {
                    if fittedSystem != nil {
                        Text("Axis of the picked face (new)").tag(MomentAxisChoice.fittedFace)
                    }
                    if draft.axisOrigin != nil {
                        Text("Axis clicked in the view").tag(MomentAxisChoice.clicked)
                    }
                    ForEach(coordinateSystems) { system in
                        if system.kind == .cylindrical {
                            Text(String(format: L("%@ · axis"), system.name)).tag(MomentAxisChoice.systemAxis(system.id, 2))
                        } else {
                            ForEach(0..<3, id: \.self) { index in
                                Text(String(format: L("%@ · %@ axis"), system.name, system.kind.axisNames[index]))
                                    .tag(MomentAxisChoice.systemAxis(system.id, index))
                            }
                        }
                    }
                    Text("Vector (world)").tag(MomentAxisChoice.worldVector)
                }
                Button("Pick axis in the view…", systemImage: "scope") {
                    onPickAxis(resolvedDraft())
                }
                .help(L("Closes this sheet; click a cylinder face (shaft, bore) for its axis or a flat face for its normal."))
                if let summary = axisSummary {
                    Text(summary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if axisChoice == .worldVector || axisChoice == .clicked {
                    TextField("Axis X", value: $draft.axisX, format: .number)
                    TextField("Axis Y", value: $draft.axisY, format: .number)
                    TextField("Axis Z", value: $draft.axisZ, format: .number)
                }
                if axisChoice == .worldVector {
                    Text("The axis passes through the centroid of the face.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Picker("Application", selection: Binding(
                    get: { draft.application ?? .distributed },
                    set: { draft.application = $0 }
                )) {
                    ForEach(FEMMomentApplication.allCases) { Text($0.title).tag($0) }
                }
            }
            .formStyle(.grouped)
            .frame(minWidth: 480)

            Text((draft.application ?? .distributed) == .distributed
                 ? "Tangential nodal forces proportional to area × distance from the axis; their moment about the axis equals the torque exactly."
                 : "The face is tied to a reference node on the axis (*RIGID BODY); the torque acts on its rotation node. The face cannot deform, like a press-fitted hub.")
                .font(.caption)
                .foregroundStyle(.secondary)

            if let coverage = revolutionCoverage, coverage < 0.9 {
                Label(String(format: L("These faces cover about %d° of the circumference (STEP splits a shaft seat into half shells). The torque acts as a pure couple without a net force. To load the whole seat, select both halves."),
                             Int((coverage * 360 / 5).rounded() * 5)),
                      systemImage: "info.circle")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            HStack {
                Spacer()
                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button("Save", systemImage: "square.and.arrow.down") {
                    onSave(resolvedDraft(), axisChoice == .fittedFace ? fittedSystem : nil)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                          || simd_length(SIMD3(draft.axisX, draft.axisY, draft.axisZ)) < 1e-12)
            }
        }
        .padding(24)
    }
}

private struct CoordinateSystemEditorSheet: View {
    @State private var draft: FEMCoordinateSystem
    let onSave: (FEMCoordinateSystem) -> Void
    let onCancel: () -> Void

    init(state: CoordinateSystemEditorState, onSave: @escaping (FEMCoordinateSystem) -> Void, onCancel: @escaping () -> Void) {
        _draft = State(initialValue: state.draft)
        self.onSave = onSave
        self.onCancel = onCancel
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Coordinate system")
                .font(.title2.weight(.semibold))
            if let radius = draft.fittedRadiusMillimetres {
                Text(String(format: L("Fitted to a cylinder face, r ≈ %.4g mm."), radius))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Form {
                TextField("Name", text: $draft.name)
                Picker("Type", selection: $draft.kind) {
                    ForEach(FEMCoordinateSystemKind.allCases) { Text($0.title).tag($0) }
                }
                Section("Origin [mm]") {
                    TextField("X", value: $draft.originX, format: .number)
                    TextField("Y", value: $draft.originY, format: .number)
                    TextField("Z", value: $draft.originZ, format: .number)
                }
                Section(draft.kind == .cylindrical ? "Axis direction (z)" : "z′ direction") {
                    TextField("X", value: $draft.axisX, format: .number)
                    TextField("Y", value: $draft.axisY, format: .number)
                    TextField("Z", value: $draft.axisZ, format: .number)
                }
                Section(draft.kind == .cylindrical ? "Reference direction (θ = 0)" : "x′ direction (projected ⊥ z′)") {
                    TextField("X", value: $draft.referenceX, format: .number)
                    TextField("Y", value: $draft.referenceY, format: .number)
                    TextField("Z", value: $draft.referenceZ, format: .number)
                }
            }
            .formStyle(.grouped)
            .frame(minWidth: 420, minHeight: 420)

            HStack {
                Spacer()
                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button("Save", systemImage: "square.and.arrow.down") { onSave(draft) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                              || simd_length(SIMD3(draft.axisX, draft.axisY, draft.axisZ)) < 1e-12)
            }
        }
        .padding(24)
    }
}

/// Compact case summary in the header of the pinned FEM preview.
struct FEMPreviewSummaryRow: View {
    @Environment(WorkbenchModel.self) private var model

    var body: some View {
        let settings = model.femSettings
        let supports = settings.surfaceSupports.count + (settings.autoFixMinZ ? 1 : 0)
        HStack(spacing: 6) {
            chip(L("\(settings.surfaceLoads.count + settings.surfaceMoments.count) loads"), systemImage: "arrow.down", active: !settings.surfaceLoads.isEmpty || !settings.surfaceMoments.isEmpty)
            chip(L("\(supports) supports"), systemImage: "pin.fill", active: supports > 0)
            chip(model.selectedFEMMaterial?.name ?? L("No material"), systemImage: "cylinder.split.1x2", active: model.selectedFEMMaterial != nil)
            if let estimate = model.femElementEstimate {
                chip(L("ca. \(estimate.elementsText) elements"), systemImage: "square.grid.3x3", active: !model.calculiXCasePath.isEmpty)
            }
            if model.femResultsSummary?.frdPresent == true || model.femModalResults != nil {
                chip(L("Result"), systemImage: "checkmark.seal.fill", active: true)
                    .transition(.scale.combined(with: .opacity))
            }
        }
        .animation(CaseWorkflowMotion.panel, value: model.femResultsSummary?.frdPresent)
    }

    private func chip(_ text: String, systemImage: String, active: Bool) -> some View {
        Label(text, systemImage: systemImage)
            .font(.caption)
            .lineLimit(1)
            .foregroundStyle(active ? Color.primary : Color.secondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Capsule().fill(active ? Color.accentColor.opacity(0.12) : Color.secondary.opacity(0.08)))
    }
}

/// Reference test curves are deliberately separate from the linear-elastic FEM result.
/// Catalog strength values and the Shigley estimate cannot stand in for measured points.
private struct FEMMaterialReferenceCharts: View {
    let material: EngineeringMaterial
    let peakVonMisesPa: Double?

    private var tensile: MaterialReferenceCurve? {
        guard let curve = material.stressStrainReference, curve.isUsable(kind: .stressStrain) else { return nil }
        return curve
    }

    private var fatigue: MaterialReferenceCurve? {
        guard let curve = material.stressLifeReference, curve.isUsable(kind: .stressLife) else { return nil }
        return curve
    }

    var body: some View {
        GroupBox("Material reference diagrams") {
            VStack(alignment: .leading, spacing: 16) {
                Text(material.name).font(.headline)
                if let peakVonMisesPa, peakVonMisesPa.isFinite {
                    Text(String(format: "FEM peak von Mises: %.1f MPa (linear-elastic result)", peakVonMisesPa / 1e6))
                        .font(.callout.monospaced())
                } else {
                    Text("No FEM stress result available for comparison.")
                        .font(.caption).foregroundStyle(.secondary)
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("Engineering stress–strain").font(.subheadline.bold())
                    if let tensile {
                        Chart {
                            ForEach(tensile.points.indices, id: \.self) { index in
                                let point = tensile.points[index]
                                LineMark(x: .value("Total strain [%]", point.x * 100),
                                         y: .value("Engineering stress [MPa]", point.stressPa / 1e6))
                                    .foregroundStyle(.blue)
                                    .interpolationMethod(.linear)
                            }
                            if let peakVonMisesPa, peakVonMisesPa.isFinite {
                                RuleMark(y: .value("FEM von Mises [MPa]", peakVonMisesPa / 1e6))
                                    .foregroundStyle(.orange)
                                    .lineStyle(StrokeStyle(dash: [5, 4]))
                            }
                        }
                        .chartXAxisLabel("Total engineering strain [%]")
                        .chartYAxisLabel("Engineering stress [MPa]")
                        .frame(height: 190)
                        referenceCaption(tensile)
                        Text("Orange line: FEM von Mises stress only. It does not determine local plastic strain or a uniaxial tensile state.")
                            .font(.caption).foregroundStyle(.secondary)
                    } else {
                        missingCurve("No sourced stress–strain curve for this material and state.")
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("Wöhler diagram (S–N, R = −1)").font(.subheadline.bold())
                    if let fatigue {
                        Chart {
                            ForEach(fatigue.points.indices, id: \.self) { index in
                                let point = fatigue.points[index]
                                LineMark(x: .value("Cycles N", point.x),
                                         y: .value("Stress amplitude [MPa]", point.stressPa / 1e6))
                                    .foregroundStyle(.purple)
                                    .interpolationMethod(.linear)
                            }
                        }
                        .chartXScale(type: .log)
                        .chartXAxisLabel("Cycles N (log)")
                        .chartYAxisLabel("Stress amplitude [MPa]")
                        .frame(height: 190)
                        referenceCaption(fatigue)
                        Text("FEM von Mises peak is not a cyclic stress amplitude. No life is inferred from this static result.")
                            .font(.caption).foregroundStyle(.secondary)
                    } else {
                        missingCurve("No sourced Wöhler curve for this material and state. A single fatigue strength or estimated model is not a reference curve.")
                    }
                }
            }
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func referenceCaption(_ curve: MaterialReferenceCurve) -> some View {
        Text("Reference data · state: \(curve.state) · source: \(curve.source)")
            .font(.caption).foregroundStyle(.secondary)
            .textSelection(.enabled)
    }

    private func missingCurve(_ message: String) -> some View {
        Label(message, systemImage: "chart.xyaxis.line")
            .font(.caption).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
