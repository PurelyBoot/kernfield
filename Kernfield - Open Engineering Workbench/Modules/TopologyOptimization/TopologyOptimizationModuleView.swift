//
//  TopologyOptimizationModuleView.swift
//  Kernfield - Open Engineering Workbench
//

import SwiftUI

extension TopologyOptimizationWorkbenchStep: CaseWorkflowStep {
    var stepIndex: Int { rawValue }
    var stepTitle: String { title }
    var stepSystemImage: String { "circle.grid.2x2" }
}

struct TopologyOptimizationModuleView: View {
    @Environment(WorkbenchModel.self) private var model
    @State private var preservePickEnabled = false
    @State private var selectedPreserveRegionID: UUID?
    @State private var hoveredPreserveRegionID: UUID?

    private var isSimple: Bool { model.experienceSettings.level.usesSimpleChoices }

    private var simpleModeNote: some View {
        CaseSimpleModeNote { model.experienceSettings.level = .advanced }
    }

    private var visiblePreserveTriangles: [Int] {
        guard let id = hoveredPreserveRegionID ?? selectedPreserveRegionID else { return [] }
        return model.topoSettings.preserveRegions.first(where: { $0.id == id })?.triangleIndices ?? []
    }

    var body: some View {
        @Bindable var model = model

        CaseWorkflowScaffold(
            steps: TopologyOptimizationWorkbenchStep.allCases,
            selection: $model.topoStep,
            status: { CaseStepCheck.status(of: topoChecks($0)) },
            footer: { step in
                let checks = topoChecks(step)
                return CaseStepFooterState(
                    canContinue: !checks.contains(where: { $0.state == .fail }),
                    hint: checks.first(where: { $0.state == .fail })?.detail
                )
            },
            checks: { topoChecks($0) },
            launchStep: .run,
            launchSummary: { topoLaunchSummary },
            openExternalInput: { model.openCaseInputOutsideModule($0) },
            header: { VStack(alignment: .leading, spacing: 4) {
                Text("Topo-Opt").font(.largeTitle.weight(.semibold))
                Text(isBionic ? L("Bionic structures along the load paths") : L("Stress-guided design proposal · validate with a new FEM solve")).font(.title3).foregroundStyle(.secondary)
            } },
            preview: { height in
                // The result page has its own, larger viewer; two of the same proposal only cost time.
                // The Run page shows the running shape itself, always open.
                if (model.topoStep != .results || model.topoOptimizationResult == nil) && !(isBionic && model.topoStep == .run) {
                    CaseWorkflowPreviewPanel(title: model.topoLiveShape == nil ? L("Design space") : L("Live preview"), systemImage: "cube.transparent", storageKey: "topo-case-preview") {
                        Text(model.topoStep.title).font(.caption).foregroundStyle(.secondary)
                    } content: {
                        if let shape = model.topoLiveShape {
                            TopologyLivePreview(shape: shape).frame(height: min(max(height * 0.45, 220), 460))
                        } else {
                            topoPreview(height: min(max(height * 0.32, 170), 320))
                        }
                    }
                }
            },
            content: { step in
                VStack(alignment: .leading, spacing: 16) {
                    if isBionic { FEMBaseClampNotice() }
                    topoContent(step, model: model)
                    CaseStepChecklist(checks: topoChecks(step))
                }
            }
        )
    }

    private var isBionic: Bool { model.topoSettings.geometryStyle == .bionic }

    /// Loads and supports the bionic run needs; it does not need a solved case.
    private var hasBionicBoundaryConditions: Bool {
        let cases = model.femSettings.includedLoadCases
        return cases.contains(where: \.hasForces) && cases.allSatisfy { !$0.surfaceSupports.isEmpty || $0.autoFixMinZ }
    }

    private func topoChecks(_ step: TopologyOptimizationWorkbenchStep) -> [CaseStepCheck] {
        if step == .results {
            return [CaseStepCheck(id: "result", title: L("Proposal"),
                                  detail: model.topoOptimizationResult == nil ? L("Run the proposal first.") : L("Proposal available; validate it with a new FEM solve."),
                                  state: model.topoOptimizationResult == nil ? .warning : .pass)]
        }
        let hasGeometry = !model.importedGeometryPath.isEmpty
        let hasFEM = model.femNodalResults != nil
        return [
            CaseStepCheck(id: "geometry", title: L("Design space"),
                          detail: hasGeometry ? L("Geometry available.") : L("Import geometry before running."),
                          state: hasGeometry || step == .setup ? .pass : .fail, focus: CaseExternalInput.geometry),
            isBionic
                ? CaseStepCheck(id: "fem", title: L("Loads and supports"),
                                detail: hasBionicBoundaryConditions ? L("Taken from the FEM setup.") : L("Define a load and a support in FEM → Setup. A FEM solve is not needed."),
                                state: hasBionicBoundaryConditions || step == .setup ? .pass : .fail, focus: CaseExternalInput.fem)
                : CaseStepCheck(id: "fem", title: L("FEM reference"),
                          detail: hasFEM ? L("FEM result available.") : L("Solve the original geometry in FEM first."),
                          state: hasFEM || step == .setup ? .pass : .fail, focus: CaseExternalInput.fem)
        ]
    }

    /// Key facts shown in the launch summary above the Run page.
    private var topoLaunchSummary: [CaseLaunchSummaryItem<TopologyOptimizationWorkbenchStep>] {
        let settings = model.topoSettings
        return [
            CaseLaunchSummaryItem(id: "material", title: L("Material"), value: model.selectedFEMMaterial?.name ?? L("None"),
                                  systemImage: "square.stack.3d.up", step: .setup),
            CaseLaunchSummaryItem(id: "safety", title: L("Safety factor"),
                                  value: settings.safetyFactor.formatted(.number.precision(.fractionLength(0...2))),
                                  systemImage: "shield", step: .setup),
            isBionic
                ? CaseLaunchSummaryItem(id: "threshold", title: L("Material kept"),
                                        value: materialGoalText,
                                        systemImage: "leaf", step: .setup)
                : CaseLaunchSummaryItem(id: "threshold", title: L("Removal threshold"),
                                  value: settings.underutilizedThreshold.formatted(.percent.precision(.fractionLength(0))),
                                  systemImage: "scissors", step: .setup),
            CaseLaunchSummaryItem(id: "loadCases", title: L("Load cases"),
                                  value: (isBionic ? model.femSettings.includedLoadCases : model.femSettings.solvedLoadCases).map(\.name).joined(separator: ", "),
                                  systemImage: "arrow.down.to.line.compact", step: .setup),
            CaseLaunchSummaryItem(id: "preserve", title: L("Preserved faces"), value: "\(settings.preserveRegions.count)",
                                  systemImage: "lock", step: .designSpace)
        ]
    }

    private var materialGoalText: String {
        let settings = model.topoSettings
        func percent(_ value: Double) -> String { value.formatted(.percent.precision(.fractionLength(0))) }
        switch settings.goal {
        case .volume: return percent(settings.bionicVolumeFraction)
        case .lightest: return L("As little as possible")
        case .series: return "\(percent(settings.limits.seriesLow)) – \(percent(settings.limits.seriesHigh))"
        }
    }

    @ViewBuilder
    private func topoPreview(height: CGFloat) -> some View {
        if !model.importedGeometryPath.isEmpty {
            GeometryPreviewView(stlPath: model.importedGeometryPath,
                                facePickEnabled: preservePickEnabled && model.topoStep == .designSpace,
                                highlightedTriangleIndices: visiblePreserveTriangles,
                                vectorMarkers: model.femSettings.loadMarkers,
                                onTrianglePicked: handlePreservePick,
                                minimumViewportSize: CGSize(width: 240, height: height))
                .frame(height: height)
        } else {
            CaseWorkflowPreviewPlaceholder(text: L("Import geometry and solve FEM to inspect the design space here."),
                                           systemImage: "cube.transparent")
                .frame(height: height)
        }
    }

    @ViewBuilder
    private func topoContent(_ step: TopologyOptimizationWorkbenchStep, model: WorkbenchModel) -> some View {
        switch step {
        case .setup: setupPage(model: model)
        case .designSpace: designSpacePage(model: model)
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
        let material = model.selectedFEMMaterial
        let matchedRemoval = TopologyRemovalChoice.matching(settings: model.topoSettings)

        return VStack(alignment: .leading, spacing: 20) {
            simpleModeNote
            CaseChoiceGrid(
                title: L("What should the structure look like?"),
                options: TopologyGeometryStyle.simpleChoices,
                selection: $model.topoSettings.geometryStyle
            )
            if isBionic { bionicControls(model: model) }
            CaseChoiceGrid(
                title: isBionic ? L("How much safety should remain?") : L("How boldly should material be removed?"),
                options: TopologyRemovalChoice.allCases.map {
                    CaseChoiceOption(value: $0, title: $0.title, detail: $0.detail, systemImage: $0.systemImage,
                                     badge: $0 == .balanced ? L("Recommended") : nil)
                },
                selection: Binding<TopologyRemovalChoice?>(
                    get: { matchedRemoval },
                    set: { if let choice = $0 { choice.apply(to: &model.topoSettings) } }
                )
            )
            if matchedRemoval == nil {
                Label(L("Custom safety factor \(model.topoSettings.safetyFactor.formatted(.number.precision(.fractionLength(1)))) is kept. Pick a button to replace it."),
                      systemImage: "info.circle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            if let material {
                Label(L("Material from FEM: \(material.name)"), systemImage: "cube")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                Label(L("Select a FEM material first (FEM → Setup)."), systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
            Text(L("Load and support faces from the FEM solve stay solid automatically."))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    /// Settings of the load-path optimisation, shared by both modes.
    private func bionicControls(model: WorkbenchModel) -> some View {
        @Bindable var model = model
        return VStack(alignment: .leading, spacing: 12) {
            TopologyGoalControls()
            VStack(alignment: .leading, spacing: 8) {
                FieldInfoLabel(title: L("Load cases"), info: L("Each ticked case from FEM is solved on its own in every iteration, and the stress limit must hold in each. Cases count equally unless you change the weight. The computing time grows with the number of cases."))
                if model.femSettings.loadCases.isEmpty {
                    Text("The loads from FEM act together as one case. Create load cases in FEM → Loads if they act at different times.")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    FEMLoadCaseTable(allowsEditing: false)
                    FEMLoadCaseNotice(forFEM: false)
                }
            }
            LabeledContent {
                Picker("Symmetry", selection: $model.topoSettings.bionicSymmetry) {
                    ForEach(TopologySymmetry.allCases) { Text($0.title).tag($0) }
                }
                .labelsHidden()
            } label: {
                FieldInfoLabel(title: L("Symmetry"), info: L("Forces both sides of the middle plane of the design space to be equal, even if the loads are not."))
            }
            LabeledContent {
                Picker("Structure", selection: $model.topoSettings.bionicStructure) {
                    ForEach(TopologyBionicStructure.allCases) { Text($0.title).tag($0) }
                }
                .labelsHidden()
            } label: {
                FieldInfoLabel(title: L("Structure"), info: L("Load paths gives the stiffest shape for the volume, often with thin webs. Bone structure limits the local density, so webs dissolve into a network of struts; it is clearly less stiff for the given loads but tolerates other load directions better."))
            }
            LabeledContent {
                HStack {
                    TextField("Thinnest member", value: $model.topoSettings.bionicMemberMillimetres, format: .number.precision(.fractionLength(0...1)))
                    Text("mm")
                }
                .frame(maxWidth: 140)
            } label: {
                FieldInfoLabel(title: L("Thinnest member"), info: L("Approximate minimum strut thickness. 0 chooses about 2.4 grid cells."))
            }
            LabeledContent {
                Picker("Resolution", selection: $model.topoSettings.bionicMaxElements) {
                    Text("Fast (15,000 elements)").tag(15_000)
                    Text("Normal (40,000 elements)").tag(40_000)
                    Text("Fine (100,000 elements)").tag(100_000)
                }
                .labelsHidden()
            } label: {
                FieldInfoLabel(title: L("Resolution"), info: L("Finer grids resolve thinner struts and take longer. The FEM element size is the finest possible grid."))
            }
        }
    }

    private func detailedSetupPage(model: WorkbenchModel) -> some View {
        if model.topoSettings.geometryStyle == .bionic { return AnyView(bionicSetupPage(model: model)) }
        return AnyView(peelSetupPage(model: model))
    }

    private func bionicSetupPage(model: WorkbenchModel) -> some View {
        @Bindable var model = model
        return GroupBox("Design goal") {
            VStack(alignment: .leading, spacing: 12) {
                Text("Finds the stiffest shape for an amount of material, or the lightest shape that keeps your limits. Every iteration solves the part again with the loads and supports from FEM, so struts and ribs grow where the forces run.")
                    .foregroundStyle(.secondary)
                LabeledContent {
                    Picker("Form", selection: $model.topoSettings.geometryStyle) {
                        ForEach(TopologyGeometryStyle.allCases) { Text($0.title).tag($0) }
                    }
                    .labelsHidden()
                } label: { Text("Structural style") }
                bionicControls(model: model)
                LabeledContent {
                    HStack {
                        Slider(value: $model.topoSettings.safetyFactor, in: 1.0...4.0, step: 0.1)
                        Text(String(format: "%.1f", model.topoSettings.safetyFactor))
                            .font(.caption.monospaced()).frame(width: 36, alignment: .trailing)
                    }
                } label: { Text("Safety factor") }
                LabeledContent {
                    Stepper(value: $model.topoSettings.maxIterations, in: 20...200, step: 10) {
                        Text("\(model.topoSettings.maxIterations)").monospacedDigit()
                    }
                    .frame(maxWidth: 200)
                } label: { Text("Maximum iterations") }
                if model.selectedFEMMaterial?.yieldStrengthPa == nil {
                    Text("Select a FEM material with yield strength first (FEM → Setup).").foregroundStyle(.orange)
                }
            }
            .padding(.vertical, 4)
        }
    }

    private func peelSetupPage(model: WorkbenchModel) -> some View {
        @Bindable var model = model
        let material = model.selectedFEMMaterial
        let yield = material?.yieldStrengthPa
        let allowable = yield.map { model.topoSettings.allowableStressPa(yieldStrengthPa: $0) }

        return VStack(alignment: .leading, spacing: 16) {
            GroupBox("Design goal") {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Propose removal of material with low stress in the original FEM solution. The proposal has not been structurally validated.")
                        .foregroundStyle(.secondary)

                    LabeledContent {
                        Text(TopologyObjective.stressLimitedWeight.title)
                    } label: {
                        FieldInfoLabel(
                            title: L("Objective"),
                            info: L("Uses the original FEM stress field to suggest material removal. Stress redistributes after geometry changes; this procedure does not enforce a stress limit on the new geometry.")
                        )
                    }

                    LabeledContent {
                        HStack {
                            Slider(value: $model.topoSettings.safetyFactor, in: 1.0...4.0, step: 0.1)
                            Text(String(format: "%.1f", model.topoSettings.safetyFactor))
                                .font(.caption.monospaced())
                                .frame(width: 36, alignment: .trailing)
                        }
                    } label: {
                        FieldInfoLabel(
                            title: L("Safety factor"),
                            info: L("Reference stress = yield strength ÷ safety factor. This sets a removal threshold in the original field; it does not establish a safety factor for the proposal.")
                        )
                    }

                    if let material {
                        LabeledContent {
                            Text(material.name)
                        } label: {
                            FieldInfoLabel(
                                title: L("Material"),
                                info: L("Taken from the FEM setup. Yield (Rp) from this material sets the stress limit together with the safety factor.")
                            )
                        }
                        if let yield {
                            LabeledContent {
                                Text(formatStress(yield))
                            } label: {
                                FieldInfoLabel(
                                    title: L("Yield Rp"),
                                    info: L("Material proof stress used to set the removal threshold. The proposal is not a plasticity analysis or a verified design.")
                                )
                            }
                            if let allowable {
                                LabeledContent {
                                    Text(formatStress(allowable))
                                } label: {
                                    FieldInfoLabel(
                                        title: L("Allowable σ"),
                                        info: L("Design stress limit = Rp / safety factor. Surface voxels well below this (see underutilized threshold) are candidates for removal.")
                                    )
                                }
                            }
                        } else {
                            Text("This material has no yield strength — pick one with Rp in Materials, or Topo-Opt cannot set an allowable stress.")
                                .foregroundStyle(.orange)
                        }
                    } else {
                        Text("Select a FEM material first (FEM → Setup). Loads and supports from that analysis drive the stress field.")
                            .foregroundStyle(.orange)
                    }

                    LabeledContent {
                        HStack {
                            Slider(value: $model.topoSettings.underutilizedThreshold, in: 0.05...0.6, step: 0.05)
                            Text(String(format: "%.0f%%", model.topoSettings.underutilizedThreshold * 100))
                                .font(.caption.monospaced())
                                .frame(width: 40, alignment: .trailing)
                        }
                    } label: {
                        FieldInfoLabel(
                            title: L("Underused below"),
                            info: L("Surface material whose von Mises is below this fraction of allowable stress may be peeled away. Example: 25% means only skin below 0.25 × (yield/SF) is removed. Higher thresholds make more original-field voxels eligible for removal.")
                        )
                    }

                    LabeledContent {
                        TextField(
                            "Filter",
                            value: $model.topoSettings.filterRadiusMillimetres,
                            format: .number.precision(.fractionLength(2))
                        )
                        .frame(maxWidth: 100)
                    } label: {
                        FieldInfoLabel(
                            title: L("Protective radius [mm]"),
                            info: L("A nearby high-stress voxel protects surface voxels from removal. Lattice styles always protect at least two voxel layers; larger values add more buffer. Freeform allows zero. A new FEM solve is still required.")
                        )
                    }
                    LabeledContent {
                        Picker("Form", selection: $model.topoSettings.geometryStyle) {
                            ForEach(TopologyGeometryStyle.allCases) { Text($0.title).tag($0) }
                        }
                        .labelsHidden()
                    } label: {
                        FieldInfoLabel(
                            title: L("Structural style"),
                            info: L("Triangular and circular structures keep struts at a minimum thickness. Openings become smaller in more highly loaded regions. Freeform only removes lightly loaded surfaces. Every variant then needs a new FEM check.")
                        )
                    }
                    if model.topoSettings.geometryStyle != .stressGuided {
                        LabeledContent {
                            HStack {
                                TextField("Minimum thickness", value: $model.topoSettings.latticeStrutMillimetres, format: .number.precision(.fractionLength(1)))
                                Text("mm")
                            }
                            .frame(maxWidth: 180)
                        } label: {
                            FieldInfoLabel(title: L("Minimum strut thickness"), info: L("The cell size is derived automatically from the strut thickness. For a robust export, at least two voxel layers should fit across a strut."))
                        }
                    }
                    Text("This is a binary surface-peel heuristic, not a SIMP or compliance optimizer. Saved legacy SIMP settings do not affect this run.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    LabeledContent {
                        Stepper(value: $model.topoSettings.maxIterations, in: 1...100, step: 1) {
                            Text("\(model.topoSettings.maxIterations) passes")
                                .monospacedDigit()
                        }
                        .frame(maxWidth: 200)
                    } label: {
                        FieldInfoLabel(title: L("Maximum peel passes"), info: L("Upper limit on conservative batches of surface removal. The algorithm can stop earlier when no eligible cells remain or protected load paths would separate."))
                    }
                }
                .padding(.vertical, 4)
            }

        }
    }

    private func designSpacePage(model: WorkbenchModel) -> some View {
        @Bindable var model = model
        return VStack(alignment: .leading, spacing: 16) {
            if isSimple { simpleModeNote }
            GroupBox("Design domain") {
                VStack(alignment: .leading, spacing: 12) {
                    if let solid = model.cachedImportedVoxelSolid {
                        if solid.validPrintData != nil {
                            Label("Printed part: the optimizer treats the whole envelope as solid plastic. Slice the new shape and import it again to check it as printed.", systemImage: "printer")
                                .font(.callout)
                        }
                        LabeledContent {
                            Text("Cached voxel solid (FEM case / bgcode)")
                        } label: {
                            FieldInfoLabel(
                                title: L("Source"),
                                info: L("Voxel occupancy used as the design space. Create a FEM case so the solid matches the mesh you solved; Topo-Opt maps that solve’s von Mises onto these cells.")
                            )
                        }
                        LabeledContent {
                            Text("\(solid.solidCellCount.formatted())")
                        } label: {
                            FieldInfoLabel(
                                title: L("Cells"),
                                info: L("Solid voxels in the design domain. After Topo-Opt, the kept fraction is reported as achieved mass ratio — not a user target.")
                            )
                        }
                        LabeledContent {
                            Text("\(solid.nx)×\(solid.ny)×\(solid.nz)")
                        } label: {
                            FieldInfoLabel(
                                title: L("Grid"),
                                info: L("Voxel grid resolution. Finer grids need a smaller FEM element size when the case was created.")
                            )
                        }
                        LabeledContent {
                            Text(String(format: "%.2f mm", solid.effectiveCellMillimetres))
                        } label: {
                            FieldInfoLabel(
                                title: L("Pitch"),
                                info: L("Edge length of one voxel. Features thinner than ~1–2× pitch may vanish — reduce FEM element size and recreate the case if needed.")
                            )
                        }
                    } else if !model.importedGeometryPath.isEmpty {
                        if !isBionic {
                            Text("Geometry is loaded, but no voxel solid is cached. Create a FEM case first.")
                                .foregroundStyle(.orange)
                        }
                    } else {
                        Text("Import geometry, create a FEM case, solve FEM, then return here.")
                            .foregroundStyle(.orange)
                    }

                    if isBionic {
                        Text("Load paths solves the part itself. It needs loads, supports and a material from FEM → Setup, but no FEM mesh or result.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else if model.femNodalResults?.maxVonMises == nil {
                        Text("No FEM von Mises field in memory — open FEM → Results (or re-solve) before running Topo-Opt.")
                            .foregroundStyle(.orange)
                    } else if let peak = model.femNodalResults?.maxVonMises {
                        Text("FEM peak von Mises \(formatStress(peak)) available for stress peel.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Text(model.topoStatusText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            }

            GroupBox("Preserve faces") {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Keep these surfaces as solid (in addition to FEM load/support faces). Click a patch — contiguous triangles stop at feature edges, like CAD faces on an STL.")
                        .foregroundStyle(.secondary)

                    if !model.importedGeometryPath.isEmpty {
                        if !isSimple {
                            GeometryPreviewView(
                                stlPath: model.importedGeometryPath,
                                domain: nil,
                                flowDirection: .plusX,
                                inletVelocity: 0,
                                facePickEnabled: preservePickEnabled,
                                highlightedTriangleIndices: visiblePreserveTriangles,
                                onTrianglePicked: handlePreservePick
                            )
                            .frame(minHeight: 280)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }

                        if isSimple {
                            CaseActionTile(
                                title: preservePickEnabled ? L("Cancel picking") : L("Keep an extra face"),
                                detail: preservePickEnabled
                                    ? L("Leave pick mode without adding another face.")
                                    : L("Click a face in the preview above so it stays solid during peel."),
                                systemImage: preservePickEnabled ? "xmark.circle" : "hand.point.up.left",
                                isActive: preservePickEnabled
                            ) {
                                preservePickEnabled.toggle()
                            }
                        } else {
                            Toggle("Pick preserve face", isOn: $preservePickEnabled)
                                .help("Orbit pauses while picking. Click a surface to freeze it during peel.")
                        }

                        if preservePickEnabled {
                            Text("Pick mode: click a face to keep. Orbit is paused.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        Text("Import geometry to pick preserve faces.")
                            .foregroundStyle(.orange)
                    }

                    if model.topoSettings.preserveRegions.isEmpty {
                        Text("No extra preserve faces yet. FEM load/support regions are still frozen automatically.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(Array(model.topoSettings.preserveRegions.enumerated()), id: \.element.id) { index, region in
                            HStack {
                                Button {
                                    selectedPreserveRegionID = region.id
                                } label: {
                                    HStack {
                                        Text("Preserve \(index + 1)")
                                        Text("· \(region.triangleIndices.count) tris · \(String(format: "%.1f", region.area)) mm²")
                                            .foregroundStyle(.secondary)
                                        Spacer()
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                Button("Remove", systemImage: "trash") {
                                    model.topoSettings.preserveRegions.removeAll { $0.id == region.id }
                                    if selectedPreserveRegionID == region.id { selectedPreserveRegionID = nil }
                                    if hoveredPreserveRegionID == region.id { hoveredPreserveRegionID = nil }
                                }
                            }
                            .padding(.vertical, 4)
                            .background(
                                (hoveredPreserveRegionID == region.id || selectedPreserveRegionID == region.id)
                                    ? Color.yellow.opacity(0.15) : Color.clear,
                                in: RoundedRectangle(cornerRadius: 6)
                            )
                            .onHover { hovering in
                                if hovering { hoveredPreserveRegionID = region.id }
                                else if hoveredPreserveRegionID == region.id { hoveredPreserveRegionID = nil }
                            }
                            if region.id != model.topoSettings.preserveRegions.last?.id {
                                Divider()
                            }
                        }
                    }
                }
                .padding(.vertical, 4)
            }

        }
    }

    private func handlePreservePick(_ triangleIndex: Int) {
        guard preservePickEnabled else { return }
        let path = model.importedGeometryPath
        guard !path.isEmpty else { return }
        model.statusMessage = L("Clustering preserve face…")
        Task.detached(priority: .userInitiated) {
            let mesh: STLMesh?
            let cached = await MainActor.run { model.cachedImportedSTLMesh }
            if let cached, cached.triangleCount > 0 {
                mesh = cached
            } else {
                mesh = try? STLAnalyzer().parseSTL(at: path)
                if let mesh {
                    await MainActor.run { model.cachedImportedSTLMesh = mesh }
                }
            }
            let region = mesh.flatMap {
                // Follow the whole smooth CAD face (cylinders, fillets, freeform)
                // up to its feature edges, not only a near-planar patch.
                STLFaceClusterer.region(
                    from: $0,
                    seedTriangleIndex: triangleIndex,
                    featureAngleDegrees: 35,
                    maxTriangles: STLFaceClusterer.fullFaceMaxTriangles,
                    selection: .tangent
                )
            }
            await MainActor.run {
                guard preservePickEnabled else { return }
                guard let region else {
                    model.statusMessage = L("Could not cluster a face at that pick.")
                    return
                }
                model.topoSettings.preserveRegions.append(region)
                selectedPreserveRegionID = region.id
                model.statusMessage = L("Preserve face · \(region.triangleIndices.count) triangles.")
                model.topoStatusText = L("\(model.topoSettings.preserveRegions.count) preserve face(s) — frozen with FEM BCs.")
            }
        }
    }

    private func runPage(model: WorkbenchModel) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            if isBionic {
                TopologyLivePanel(shape: model.topoLiveShape, points: model.topoLivePoints, isRunning: model.topoCancelFlag != nil,
                                  maximumIterations: max(10, model.topoSettings.maxIterations), height: 420) {
                    topoPreview(height: 420)
                }
            }
            GroupBox("Run") {
                VStack(alignment: .leading, spacing: 12) {
                    Text(isBionic ? L("Solves the part in every iteration and moves material to the load paths. Load, support and preserve faces stay solid. No FEM result is needed beforehand; check the finished shape in FEM. The preview above shows the part taking shape.") : L("Uses the original FEM von Mises field to remove underused surface cells. Load/support and selected preserve faces stay fixed. The modified geometry has no calculated stress or safety factor until you re-solve FEM."))
                        .foregroundStyle(.secondary)

                    if model.isComputeBusy {
                        ProgressView(value: min(max(model.computeProgress, 0.01), 1)) {
                            Text(model.computeDetail.isEmpty ? L("Working…") : model.computeDetail)
                        }
                        Text("\(Int(model.computeProgress * 100))%")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }

                    Text(model.topoStatusText)
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Button("Run topology optimization", systemImage: "play.fill") {
                        Task { await model.runTopologyOptimization() }
                    }
                    .fieldInfo(L("Maps FEM von Mises onto the design voxels and peels underused skin under the allowable stress (yield ÷ safety factor). Faces with loads/supports and Design-space preserve picks stay as passive material. Requires a successful FEM solve and a material with yield strength."))
                    .disabled(
                        model.isComputeBusy
                            || model.selectedFEMMaterial?.yieldStrengthPa == nil
                            || (isBionic
                                ? !hasBionicBoundaryConditions || model.importedGeometryPath.isEmpty
                                : model.cachedImportedVoxelSolid == nil || model.femNodalResults?.maxVonMises == nil)
                    )
                    .keyboardShortcut(.defaultAction)
                    if model.topoCancelFlag != nil {
                        Button("Stop", systemImage: "stop.fill", role: .cancel) { model.cancelBionicTopologyOptimization() }
                    }
                }
                .padding(.vertical, 4)
            }

        }
    }

    private func resultsPage(model: WorkbenchModel) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            GroupBox {
                VStack(alignment: .leading, spacing: 12) {
                    if let solved = model.topoSolvedSettings, solved != model.topoSettings || loadCasesChanged {
                        Label("Inputs changed since this proposal. Re-run Topo-Opt to update it.", systemImage: "exclamationmark.triangle")
                            .font(.callout)
                            .foregroundStyle(.orange)
                    }
                    if let result = model.topoOptimizationResult {
                        HStack(spacing: 10) {
                            resultMetric(L("Volume kept"), value: String(format: "%.0f%%", result.volumeFractionAchieved * 100), color: .teal)
                            resultMetric(L("Volume removed"), value: String(format: "%.0f%%", (1 - result.volumeFractionAchieved) * 100), color: .orange)
                            if let bionic = result.bionic {
                                resultMetric(L("Stiffness vs. full block"), value: String(format: "%.0f%%", bionic.relativeStiffness * 100), color: .blue)
                                resultMetric(L("Mass"), value: TopologyVariantChart.mass(bionic.massKilograms * 1000), color: .indigo)
                                resultMetric(L("Stress / allowable"), value: String(format: "%.0f%%", bionic.designStressPa / max(result.allowableStressPa, 1) * 100),
                                             color: bionic.meetsStressLimit ? .green : .red)
                            } else {
                                resultMetric(L("Peel passes"), value: "\(result.iterations)", color: .blue)
                            }
                        }
                        Text(result.bionic == nil
                             ? L("Colors show the ORIGINAL FEM stress divided by the reference allowable. They are not stresses of the modified shape.")
                             : L("Colors show the stress of the proposal from the voxel solver. Peaks directly at loads and supports are not part of the stress figure."))
                            .font(.caption)
                            .foregroundStyle(result.bionic == nil ? .orange : .secondary)
                        if let limits = result.bionic?.limits, limits.count > 1 { TopologyLimitTable(limits: limits) }
                        if let cases = result.bionic?.cases, cases.count > 1 { loadCaseTable(cases, allowable: result.allowableStressPa) }
                        Text(result.stopReason).font(.callout).foregroundStyle(.secondary)
                        Text("\(result.protectedCellCount.formatted()) protected cells · \(result.densities.filter { $0 < 0.5 }.count.formatted()) empty grid cells (including original void)")
                            .font(.caption).foregroundStyle(.secondary)
                        if result.volumeFractionAchieved >= 0.999999 {
                            Label("No material removed — the proposal is identical to the design domain.", systemImage: "info.circle")
                                .foregroundStyle(.orange)
                        }
                    }
                    if model.topoShownVariants.count > 1 {
                        TopologyVariantChart(runs: model.topoShownVariants, selected: model.topoSelectedRunID) { model.showTopologyRun($0) }
                    }
                    if let result = model.topoOptimizationResult {
                        TopologyComparisonPreview(result: result)
                            .id(result.id)
                    } else {
                        Text("No result yet — run the optimizer first.")
                            .foregroundStyle(.secondary)
                    }

                    Toggle("Min / max labels", isOn: Binding(
                        get: { model.showFieldExtremaLabels },
                        set: { model.showFieldExtremaLabels = $0 }
                    ))
                    .fieldInfo(L("Shows extrema of original FEM stress utilization sampled on the proposed surface. This is not a new solve."))

                    HStack {
                        Button("Export report CSV…", systemImage: "square.and.arrow.up") {
                            model.exportTopologyReportCSV()
                        }
                        .fieldInfo(L("Exports the settings, kept/removed cell counts and reference stress with an explicit validation status. The stresses come from the original FEM solve."))

                        Button("Export STL…", systemImage: "square.and.arrow.up") {
                            model.exportTopologySTL()
                        }
                        .fieldInfo(L("Writes the smoothed surface in millimetres into exports/. STL stores no unit: choose millimetres when importing it, or use 3MF. Run FEM again before manufacturing."))

                        Button("Export 3MF…", systemImage: "square.and.arrow.up") {
                            model.exportTopology3MF()
                        }
                        .fieldInfo(L("Same surface as the STL, but the file names its unit (millimetres). Slicers and CAD programs then open it in the right size."))

                        Button("Export STEP…", systemImage: "square.and.arrow.up") {
                            Task { await model.exportTopologySTEP() }
                        }
                        .disabled(model.isComputeBusy)
                        .fieldInfo(L("Writes a STEP solid that CAD programs open as a regular body and can cut. Curved areas become smooth spline faces, flat faces stay flat and round holes become exact cylinders. This takes some seconds."))

                        Button("Open in CAD", systemImage: "pencil.and.outline") {
                            Task { await model.sendTopologyResultToCAD() }
                        }
                        .disabled(model.isComputeBusy)
                        .fieldInfo(L("Takes the smoothed proposal into the CAD studio as an editable solid. Earlier bodies are suppressed; edit the result there and use Check in FEM."))

                        Button("Send to FEM for validation", systemImage: "cube") {
                            Task { await model.sendTopologyResultToFEM() }
                        }
                        .disabled(model.isComputeBusy)
                        .fieldInfo(L("Adds the smoothed STL under geometry/ and activates it. Check material, loads and supports on the new surface. Creating a new FEM case voxelizes this STL at the chosen element size; solve it to check stress."))
                        .keyboardShortcut(.defaultAction)
                    }

                    Text(model.topoStatusText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            } label: {
                FieldInfoLabel(
                    title: L("Geometry proposal"),
                    info: L("Binary kept/removed voxels based on the original stress field. Export STL/faceted STEP, or send the proposal to FEM for a new mesh and solve.")
                )
            }

            if !model.topoRunHistory.isEmpty {
                GroupBox {
                    runComparison(model: model)
                } label: {
                    FieldInfoLabel(
                        title: L("Compare runs"),
                        info: L("Every run of this session with its settings and material saving. After Send to FEM and a new solve, the verified safety factor of the modified shape appears here.")
                    )
                }
            }
        }
    }

    /// The proposal belongs to the loads it was computed with.
    private var loadCasesChanged: Bool {
        guard let solved = model.topoSolvedLoadCases else { return false }
        let now = isBionic ? model.femSettings.includedLoadCases : model.femSettings.solvedLoadCases
        guard now.count == solved.count else { return true }
        return !zip(now, solved).allSatisfy { $0.hasSameConditions(as: $1) && $0.weight == $1.weight }
    }

    private func loadCaseTable(_ cases: [TopologyLoadCaseSummary], allowable: Double) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 5) {
            GridRow { Text("Load case"); Text("Weight"); Text("Stiffness vs. full block"); Text("Stress / allowable"); Text("Largest displacement") }
                .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            Divider().gridCellUnsizedAxes(.horizontal)
            ForEach(cases) { item in
                GridRow {
                    Text(item.name)
                    Text(item.weight.formatted(.number.precision(.fractionLength(0...2))))
                    Text(String(format: "%.0f %%", item.relativeStiffness * 100))
                    Text(String(format: "%.0f %%", item.designStressPa / max(allowable, 1) * 100))
                        .foregroundStyle(item.designStressPa <= allowable ? Color.primary : Color.red)
                    Text(String(format: "%.3g mm", item.maxDisplacementMetres * 1000))
                }
                .monospacedDigit()
            }
        }
    }

    @ViewBuilder
    private func runComparison(model: WorkbenchModel) -> some View {
        let best = TopologyRunHistory.bestVerified(model.topoRunHistory)
        VStack(alignment: .leading, spacing: 8) {
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
                GridRow {
                    Text("Run"); Text("Settings"); Text("Removed"); Text("Mass"); Text("Passes"); Text("Verified SF (FEM)"); Text("")
                }
                .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Divider().gridCellUnsizedAxes(.horizontal)
                ForEach(model.topoRunHistory.reversed()) { run in
                    GridRow {
                        HStack(spacing: 4) {
                            if run.id == best?.id { Image(systemName: "star.fill").foregroundStyle(.yellow).help(L("Lightest verified run")) }
                            Text(run.title).fontWeight(run.id == model.topoSelectedRunID ? .semibold : .regular)
                        }
                        Text(run.settingsSummary).font(.caption).lineLimit(2)
                        Text(String(format: "%.0f %%", run.volumeRemovedFraction * 100)).monospacedDigit().foregroundStyle(.orange)
                        Text(run.keptMassKilograms.map { String(format: "%.3g kg", $0) } ?? "—").monospacedDigit()
                        Text("\(run.result.iterations)").monospacedDigit()
                        verificationLabel(run)
                        Button(run.id == model.topoSelectedRunID ? L("Shown") : L("Show")) { model.showTopologyRun(run.id) }
                            .disabled(run.id == model.topoSelectedRunID)
                            .controlSize(.small)
                    }
                }
            }
            Text("Proposals are not validated until the modified shape was solved again in FEM. Send the preferred run to FEM, solve it, and compare the verified safety factor against the target.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private func verificationLabel(_ run: TopologyRunRecord) -> some View {
        if let sf = run.verifiedSafetyFactor, let ratio = run.verificationRatio {
            Label(String(format: "%.2f", sf), systemImage: ratio >= 1 ? "checkmark.seal.fill" : "xmark.octagon.fill")
                .foregroundStyle(ratio >= 1 ? .green : .red)
        } else if run.sentGeometryRelativePath != nil {
            Label("Solve in FEM", systemImage: "hourglass").foregroundStyle(.secondary).font(.caption)
        } else {
            Text("not verified").font(.caption).foregroundStyle(.secondary)
        }
    }

    private func formatStress(_ pa: Double) -> String {
        if pa >= 1e6 {
            return String(format: L("%.1f MPa"), pa / 1e6)
        }
        if pa >= 1e3 {
            return String(format: L("%.1f kPa"), pa / 1e3)
        }
        return String(format: "%.3g Pa", pa)
    }

    private func resultMetric(_ title: String, value: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title2.weight(.semibold)).foregroundStyle(color)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(color.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
    }
}
