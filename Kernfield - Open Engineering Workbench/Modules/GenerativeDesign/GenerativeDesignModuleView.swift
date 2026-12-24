//
//  GenerativeDesignModuleView.swift
//  Kernfield - Open Engineering Workbench
//

import Charts
import SwiftUI

extension GenerativeDesignWorkbenchStep: CaseWorkflowStep {
    var stepIndex: Int { rawValue }
    var stepTitle: String { title }
    var stepSystemImage: String { "circle.grid.2x2" }
}

struct GenerativeDesignModuleView: View {
    @Environment(WorkbenchModel.self) private var model

    var body: some View {
        let state = model.generativeDesign
        CaseWorkflowScaffold(
            steps: GenerativeDesignWorkbenchStep.allCases,
            selection: Binding(get: { state.step }, set: { state.step = $0 }),
            status: { CaseStepCheck.status(of: generativeChecks($0)) },
            footer: { step in
                let checks = generativeChecks(step)
                return CaseStepFooterState(
                    canContinue: !checks.contains(where: { $0.state == .fail }),
                    hint: checks.first(where: { $0.state == .fail })?.detail
                )
            },
            checks: { generativeChecks($0) },
            launchStep: .run,
            launchSummary: { generativeLaunchSummary },
            openExternalInput: { model.openCaseInputOutsideModule($0) },
            header: { VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text("Generative Design").font(.largeTitle.weight(.semibold))
                    ModuleMaturityBadge(maturity: .beta)
                }
                Text("Topology optimisation with manufacturing rules").font(.title3).foregroundStyle(.secondary)
            } },
            preview: { height in
                CaseWorkflowPreviewPanel(title: L("Manufacturing preview"), systemImage: "hammer", storageKey: "generative-case-preview") {
                    Text(state.step.title).font(.caption).foregroundStyle(.secondary)
                } content: {
                    generativePreview(height: min(max(height * 0.32, 170), 320))
                }
            },
            content: { step in
                VStack(alignment: .leading, spacing: 16) {
                    generativeContent(step, state: state)
                    CaseStepChecklist(checks: generativeChecks(step))
                }
            }
        )
    }
    private func generativeChecks(_ step: GenerativeDesignWorkbenchStep) -> [CaseStepCheck] {
        let hasGeometry = !model.importedGeometryPath.isEmpty
        if step == .results {
            return [CaseStepCheck(id: "result", title: L("Proposal"),
                                  detail: model.generativeDesign.selectedResult == nil ? L("Run the optimizer first.") : L("Proposal available; check it with FEM."),
                                  state: model.generativeDesign.selectedResult == nil ? .warning : .pass)]
        }
        let fem = model.femSettings
        let hasMaterial = model.selectedFEMMaterial != nil
        let cases = fem.includedLoadCases
        let hasLoads = cases.contains(where: \.hasForces)
        let hasSupports = cases.allSatisfy { !$0.surfaceSupports.isEmpty || $0.autoFixMinZ }
        return [
            CaseStepCheck(id: "geometry", title: L("Design space"),
                          detail: hasGeometry ? L("Geometry available.") : L("Import geometry before running."),
                          state: hasGeometry || step == .process ? .pass : .fail, focus: CaseExternalInput.geometry),
            CaseStepCheck(id: "fem", title: L("FEM setup"),
                          detail: hasMaterial && hasLoads && hasSupports
                              ? L("Material, loads and supports are configured.")
                              : L("Configure FEM material, loads and supports first."),
                          state: hasMaterial && hasLoads && hasSupports || step == .process ? .pass : .fail,
                          focus: CaseExternalInput.fem)
        ]
    }

    /// Key facts shown in the launch summary above the Run page.
    private var generativeLaunchSummary: [CaseLaunchSummaryItem<GenerativeDesignWorkbenchStep>] {
        let settings = model.generativeDesign.settings
        let fem = model.femSettings
        return [
            CaseLaunchSummaryItem(id: "process", title: L("Manufacturing process"), value: settings.process.title,
                                  systemImage: "hammer", step: .process),
            CaseLaunchSummaryItem(id: "volume", title: L("Material to keep"),
                                  value: settings.volumeFraction.formatted(.percent.precision(.fractionLength(0))),
                                  systemImage: "cube.transparent", step: .problem),
            CaseLaunchSummaryItem(id: "material", title: L("Material"), value: model.selectedFEMMaterial?.name ?? L("None"),
                                  systemImage: "square.stack.3d.up", step: .problem, anchor: CaseExternalInput.fem),
            CaseLaunchSummaryItem(id: "loads", title: L("Loads & supports"),
                                  value: "\(fem.surfaceLoads.count + fem.surfaceMoments.count) / \(fem.surfaceSupports.count)",
                                  systemImage: "arrow.down.to.line.compact", step: .problem, anchor: CaseExternalInput.fem)
        ]
    }

    @ViewBuilder
    private func generativePreview(height: CGFloat) -> some View {
        if model.generativeDesign.step == .results, let mesh = model.generativeDesign.previewMesh {
            ResultsPreviewView(mesh: mesh, deformationScale: .constant(0),
                               showDeformationSlider: false,
                               minimumViewportSize: CGSize(width: 240, height: height))
                .frame(height: height)
        } else if !model.importedGeometryPath.isEmpty {
            GeometryPreviewView(stlPath: model.importedGeometryPath,
                                minimumViewportSize: CGSize(width: 240, height: height))
                .frame(height: height)
                .overlay(alignment: .bottomLeading) {
                    CaseWorkflowPreviewBadge(text: model.generativeDesign.settings.process.title,
                                             systemImage: "hammer").padding(10)
                }
        } else {
            CaseWorkflowPreviewPlaceholder(text: L("Import a design space to preview the manufacturing case."),
                                           systemImage: "hammer")
                .frame(height: height)
        }
    }

    @ViewBuilder
    private func generativeContent(_ step: GenerativeDesignWorkbenchStep, state: GenerativeDesignState) -> some View {
        switch step {
        case .process: GenerativeProcessPage(state: state)
        case .problem: GenerativeProblemPage(state: state)
        case .run: GenerativeRunPage(state: state)
        case .results: GenerativeResultsPage(state: state)
        }
    }
}

// MARK: - Process

private struct GenerativeProcessPage: View {
    @Environment(WorkbenchModel.self) private var model
    @Bindable var state: GenerativeDesignState

    private var isSimple: Bool { model.experienceSettings.level.usesSimpleChoices }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if isSimple {
                CaseSimpleModeNote { model.experienceSettings.level = .advanced }
                CaseChoiceGrid(
                    title: L("How will the part be made?"),
                    options: ManufacturingProcess.simpleChoices,
                    selection: $state.settings.process,
                    minimumWidth: 240
                )
                GroupBox("Design goal") {
                    simpleGoalParameters
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(ManufacturingProcess.allCases) { process in
                        processCard(process)
                    }
                }
                GroupBox("Process parameters") {
                    VStack(alignment: .leading, spacing: 12) {
                        switch state.settings.process {
                        case .milling3Axis: milling3AxisParameters
                        case .milling5Axis: milling5AxisParameters
                        case .laserPowderBed: powderBedParameters
                        }
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                GroupBox("Rules this process enforces") {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(Array(state.settings.process.rules(state.settings).enumerated()), id: \.offset) { _, rule in
                            VStack(alignment: .leading, spacing: 2) {
                                Label(rule.title, systemImage: "checkmark.seal")
                                    .font(.callout.weight(.medium))
                                Text(rule.why)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                GroupBox("Design goal") {
                    goalParameters
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private var simpleGoalParameters: some View {
        VStack(alignment: .leading, spacing: 12) {
            CaseChoiceGrid(
                title: L("How much material should stay?"),
                options: [
                    CaseChoiceOption(value: 0.2, title: L("Light"), detail: L("Keep about 20 % of the design space."), systemImage: "scalemass"),
                    CaseChoiceOption(value: 0.3, title: L("Balanced"), detail: L("Keep about 30 % – usual first pick."), systemImage: "scalemass.fill",
                                     badge: L("Recommended")),
                    CaseChoiceOption(value: 0.5, title: L("Solid"), detail: L("Keep about 50 % – safer, heavier."), systemImage: "cube.fill")
                ],
                selection: Binding(
                    get: {
                        [0.2, 0.3, 0.5].first { abs($0 - state.settings.volumeFraction) < 0.03 }
                    },
                    set: { if let value = $0 { state.settings.volumeFraction = value } }
                )
            )
            if [0.2, 0.3, 0.5].allSatisfy({ abs($0 - state.settings.volumeFraction) >= 0.03 }) {
                Label(L("Custom keep share \(Int(state.settings.volumeFraction * 100)) % is kept."), systemImage: "info.circle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Text(L("Tool sizes, build direction and iteration limits use sensible defaults until you open all settings."))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func processCard(_ process: ManufacturingProcess) -> some View {
        let selected = state.settings.process == process
        return Button {
            state.settings.process = process
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                Label(process.title, systemImage: process.systemImage)
                    .font(.headline)
                Text(process.explanation)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(12)
            .frame(maxWidth: .infinity, minHeight: 190, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: 10).fill(selected ? Color.accentColor.opacity(0.12) : Color.secondary.opacity(0.06)))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(selected ? Color.accentColor : Color.secondary.opacity(0.25), lineWidth: selected ? 2 : 1))
            .contentShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func millimetres(_ title: String, info: String, value: Binding<Double>, range: ClosedRange<Double>) -> some View {
        LabeledContent {
            HStack {
                TextField(title, value: value, format: .number.precision(.fractionLength(1)))
                    .frame(maxWidth: 90)
                    .onSubmit { value.wrappedValue = min(range.upperBound, max(range.lowerBound, value.wrappedValue)) }
                Text("mm").foregroundStyle(.secondary)
            }
        } label: {
            FieldInfoLabel(title: title, info: info)
        }
    }

    private func axisPicker(_ title: String, info: String, selection: Binding<GridAxisDirection>) -> some View {
        LabeledContent {
            Picker(title, selection: selection) {
                ForEach(GridAxisDirection.allCases) { Text(verbatim: $0.title).tag($0) }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .frame(maxWidth: 320)
        } label: {
            FieldInfoLabel(title: title, info: info)
        }
    }

    @ViewBuilder private var milling3AxisParameters: some View {
        Toggle(isOn: $state.settings.autoToolAxis) {
            FieldInfoLabel(title: L("Pick the tool axis automatically"),
                           info: L("Uses the thinnest direction of the design space, approached from its + side – the usual set-up for plate-like parts."))
        }
        if !state.settings.autoToolAxis {
            axisPicker(L("Tool axis (spindle side)"), info: L("The side the cutter comes from. Pockets open towards it."), selection: $state.settings.toolAxis)
        }
        millimetres(L("Cutter diameter"), info: L("Inside corners get at least this radius ÷ 2; slots narrower than the cutter are filled."),
                    value: $state.settings.toolDiameterMillimetres, range: 0.5...100)
        LabeledContent {
            Picker("Strategy", selection: $state.settings.pocketStrategy) {
                ForEach(MillingPocketStrategy.allCases) { Text($0.title).tag($0) }
            }
            .labelsHidden()
            .frame(maxWidth: 260)
        } label: {
            FieldInfoLabel(title: L("Pocket strategy"), info: state.settings.pocketStrategy.explanation)
        }
        if state.settings.pocketStrategy != .throughPockets {
            millimetres(state.settings.pocketStrategy == .bothSides ? L("Web thickness") : L("Floor thickness"),
                        info: L("Solid material that stays at the bottom of every pocket (or in the middle for both sides)."),
                        value: $state.settings.floorThicknessMillimetres, range: 0...500)
        }
        if state.settings.pocketStrategy == .steppedPockets {
            millimetres(L("Depth step"), info: L("Pocket floors lie at multiples of this step, so the CAM programme needs few depth levels."),
                        value: $state.settings.depthStepMillimetres, range: 0.5...500)
        }
    }

    @ViewBuilder private var milling5AxisParameters: some View {
        axisPicker(L("Main tool axis"), info: L("Direction from the fixture towards the spindle. The part is clamped on the opposite side."), selection: $state.settings.mainAxis)
        LabeledContent {
            Picker("Directions", selection: $state.settings.approachSet) {
                ForEach(MillingApproachSet.allCases) { Text($0.title).tag($0) }
            }
            .labelsHidden()
            .frame(maxWidth: 260)
        } label: {
            FieldInfoLabel(title: L("Allowed tool directions"), info: L("A cone limits the tilt of the spindle; the hemisphere allows every direction above the fixture plane."))
        }
        if state.settings.approachSet == .cone {
            LabeledContent {
                HStack {
                    Slider(value: $state.settings.coneHalfAngleDegrees, in: 0...90, step: 5)
                    Text(String(format: "%.0f°", state.settings.coneHalfAngleDegrees)).font(.caption.monospaced()).frame(width: 40)
                }
                .frame(maxWidth: 320)
            } label: {
                FieldInfoLabel(title: L("Cone half-angle"), info: L("Largest tilt of the tool from the main axis. Directions are sampled on the voxel grid (0°, 45°, 54.7°, 90°)."))
            }
        }
        millimetres(L("Ball end mill diameter"), info: L("Smallest concave radius the tool can leave; tighter regions are filled."),
                    value: $state.settings.ballToolDiameterMillimetres, range: 0.5...100)
    }

    @ViewBuilder private var powderBedParameters: some View {
        axisPicker(L("Build direction"), info: L("Direction in which layers are added; the build plate lies on the opposite side."), selection: $state.settings.buildDirection)
        LabeledContent {
            HStack {
                Slider(value: $state.settings.overhangAngleDegrees, in: 20...70, step: 5)
                Text(String(format: "%.0f°", state.settings.overhangAngleDegrees)).font(.caption.monospaced()).frame(width: 40)
            }
            .frame(maxWidth: 320)
        } label: {
            FieldInfoLabel(title: L("Self-supporting angle"), info: L("Minimum angle between a downward-facing surface and the build plate. 45° is typical for Ti-6Al-4V and AlSi10Mg."))
        }
        millimetres(L("Minimum wall"), info: L("Thinnest wall or strut the machine prints reliably."), value: $state.settings.minWallMillimetres, range: 0.1...50)
        millimetres(L("Escape hole diameter"), info: L("Closed cavities get a hole of this diameter so the powder can be removed."), value: $state.settings.escapeHoleDiameterMillimetres, range: 0.5...20)
        Toggle(isOn: $state.settings.latticeInfill) {
            FieldInfoLabel(title: L("Gyroid lattice infill (experimental)"), info: L("Replaces thick solid regions with a gyroid sheet. Not part of the stiffness optimisation; check the result in FEM."))
        }
        if state.settings.latticeInfill {
            millimetres(L("Lattice cell"), info: L("Period of the gyroid."), value: $state.settings.latticeCellMillimetres, range: 2...100)
        }
    }

    @ViewBuilder private var goalParameters: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Minimise compliance (maximise stiffness) for the FEM loads with a limited amount of material.")
                .foregroundStyle(.secondary)
            LabeledContent {
                HStack {
                    Slider(value: $state.settings.volumeFraction, in: 0.05...0.9, step: 0.05)
                    Text(String(format: "%.0f%%", state.settings.volumeFraction * 100)).font(.caption.monospaced()).frame(width: 44)
                }
                .frame(maxWidth: 320)
            } label: {
                FieldInfoLabel(title: L("Material to keep"), info: L("Target volume as a share of the design space (without preserved faces). 30 % means about 70 % mass reduction."))
            }
            LabeledContent {
                Stepper(value: $state.settings.maxIterations, in: 10...300, step: 10) {
                    Text("\(state.settings.maxIterations)").monospacedDigit()
                }
            } label: {
                FieldInfoLabel(title: L("Maximum iterations"), info: L("The run stops earlier when the design changes by less than 1 % per iteration."))
            }
            LabeledContent {
                Picker("Resolution", selection: $state.settings.maxElements) {
                    Text("Coarse (8k)").tag(8_000)
                    Text("Medium (30k)").tag(30_000)
                    Text("Fine (80k)").tag(80_000)
                }
                .labelsHidden()
                .frame(maxWidth: 200)
            } label: {
                FieldInfoLabel(title: L("Resolution"), info: L("Upper bound of voxel elements. The FEM voxel grid is coarsened by whole factors to stay below it."))
            }
            DisclosureGroup("Advanced") {
                VStack(alignment: .leading, spacing: 10) {
                    LabeledContent {
                        HStack {
                            Slider(value: $state.settings.penalty, in: 1...5, step: 0.5)
                            Text(String(format: "%.1f", state.settings.penalty)).font(.caption.monospaced()).frame(width: 36)
                        }
                        .frame(maxWidth: 320)
                    } label: {
                        FieldInfoLabel(title: L("SIMP penalty p"), info: L("E = Emin + ρᵖ (E0 − Emin). 3 is the usual choice; higher values push towards solid/void."))
                    }
                    millimetres(L("Filter radius (0 = auto)"), info: L("Density filter radius. Auto uses 1.5 cells, at least the cutter radius or half the minimum wall."),
                                value: $state.settings.filterRadiusMillimetres, range: 0...100)
                    LabeledContent {
                        Stepper(value: $state.settings.preserveDilateCells, in: 0...4) {
                            Text("\(state.settings.preserveDilateCells)").monospacedDigit()
                        }
                    } label: {
                        FieldInfoLabel(title: L("Preserved layers at load faces"), info: L("Voxel layers kept solid under load, support and preserve faces."))
                    }
                }
                .padding(.top, 6)
            }
        }
    }
}

// MARK: - Design problem

private struct GenerativeProblemPage: View {
    @Environment(WorkbenchModel.self) private var model
    @Bindable var state: GenerativeDesignState

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            FEMBaseClampNotice()
            GroupBox("Taken from the FEM setup") {
                VStack(alignment: .leading, spacing: 8) {
                    row(L("Design space"), value: designSpaceText, ok: model.cachedImportedVoxelSolid != nil || model.cachedImportedSTLMesh != nil || !model.importedGeometryPath.isEmpty)
                    row(L("Material"), value: model.selectedFEMMaterial.map { "\($0.name) · E = \(String(format: "%.0f", $0.youngsModulusPa / 1e9)) GPa" } ?? L("none selected"),
                        ok: model.selectedFEMMaterial != nil)
                    row(L("Loads"), value: String(format: L("%d surface loads, %d moments"), model.femSettings.surfaceLoads.count, model.femSettings.surfaceMoments.count),
                        ok: !(model.femSettings.surfaceLoads.isEmpty && model.femSettings.surfaceMoments.isEmpty))
                    row(L("Supports"), value: String(format: L("%d supports%@"), model.femSettings.surfaceSupports.count, model.femSettings.autoFixMinZ ? L(" + fixed min-Z") : ""),
                        ok: !model.femSettings.surfaceSupports.isEmpty || model.femSettings.autoFixMinZ)
                    if model.femSettings.includedLoadCases.count > 1 {
                        row(L("Load cases"), value: model.femSettings.includedLoadCases.map(\.name).joined(separator: ", "), ok: true)
                    }
                    row(L("Preserved faces"), value: String(format: L("load/support faces + %d Topo-Opt preserve faces"), model.topoSettings.preserveRegions.count), ok: true)
                    Text("Self-weight is not part of the optimisation; it is included again in the FEM check.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button("Open FEM setup", systemImage: "cube") {
                        model.femStep = .setup
                        model.selection = .module("fem.calculix")
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            GroupBox("Keep-out zones") {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Boxes the result must leave empty, e.g. clearance for a bolt head or a mating part (coordinates of the imported geometry, mm).")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    ForEach($state.settings.keepOutBoxes) { $box in
                        HStack(spacing: 6) {
                            TextField("Name", text: $box.name).frame(width: 110)
                            Text("min").foregroundStyle(.secondary)
                            vectorFields($box.minMillimetres)
                            Text("max").foregroundStyle(.secondary)
                            vectorFields($box.maxMillimetres)
                            Button {
                                state.settings.keepOutBoxes.removeAll { $0.id == box.id }
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel(L("Remove keep-out zone \(box.name)"))
                        }
                    }
                    Button("Add keep-out zone", systemImage: "plus") {
                        let bounds = model.cachedImportedSTLMesh?.boundingBox
                        let centre = bounds.map { SIMD3(($0.minX + $0.maxX) / 2, ($0.minY + $0.maxY) / 2, ($0.minZ + $0.maxZ) / 2) } ?? .zero
                        state.settings.keepOutBoxes.append(GenerativeKeepOutBox(
                            name: L("Zone \(state.settings.keepOutBoxes.count + 1)"),
                            minMillimetres: centre - 5, maxMillimetres: centre + 5))
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var designSpaceText: String {
        if let solid = model.cachedImportedVoxelSolid {
            return String(format: L("%d voxels of %.1f mm (from the FEM case)"), solid.solidCellCount, solid.effectiveCellMillimetres)
        }
        if model.cachedImportedSTLMesh != nil || !model.importedGeometryPath.isEmpty {
            return String(format: L("imported geometry, voxelised at %.1f mm when the run starts"), model.femSettings.elementSizeMillimetres)
        }
        return L("no geometry imported")
    }

    private func row(_ title: String, value: String, ok: Bool) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(ok ? .green : .orange)
                .accessibilityHidden(true)
            Text(title).frame(width: 130, alignment: .leading)
            Text(value).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    private func vectorFields(_ value: Binding<SIMD3<Double>>) -> some View {
        HStack(spacing: 2) {
            ForEach(0..<3, id: \.self) { axis in
                TextField(["x", "y", "z"][axis], value: Binding(get: { value.wrappedValue[axis] }, set: { value.wrappedValue[axis] = $0 }),
                          format: .number.precision(.fractionLength(1)))
                    .frame(width: 58)
            }
        }
    }
}

// MARK: - Run

private struct GenerativeRunPage: View {
    @Environment(WorkbenchModel.self) private var model
    @Bindable var state: GenerativeDesignState

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            GroupBox {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 10) {
                        Button(String(format: L("Run %@"), state.settings.process.shortTitle), systemImage: "play.fill") { model.runGenerativeDesign() }
                            .buttonStyle(.borderedProminent)
                            .disabled(state.isRunning || model.isComputeBusy)
                        Button("Compare processes", systemImage: "square.split.3x1") { model.compareManufacturingProcesses() }
                            .disabled(state.isRunning || model.isComputeBusy)
                            .help(L("Runs 3-axis, 5-axis and SLM with the same goal and shows mass and stiffness side by side."))
                        if state.isRunning {
                            Button("Stop", systemImage: "stop.fill") { model.cancelGenerativeDesign() }
                        }
                        Spacer()
                    }
                    if state.isRunning {
                        ProgressView(value: model.computeProgress)
                    }
                    Text(state.statusText)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                .padding(8)
            }
            GroupBox("Convergence") {
                let history = state.isRunning ? state.liveHistory : (state.selectedResult?.history ?? [])
                if history.count < 2 {
                    Text("The chart fills while the optimiser runs.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 80)
                } else {
                    GenerativeConvergenceChart(history: history)
                        .padding(8)
                }
            }
        }
    }
}

struct GenerativeConvergenceChart: View {
    let history: [TopologyOptimizationIterate]

    var body: some View {
        let first = max(history.first?.compliance ?? 1, 1e-30)
        VStack(alignment: .leading, spacing: 8) {
            Text("Compliance relative to the first iteration").font(.caption.bold())
            Chart(history, id: \.iteration) { h in
                LineMark(x: .value(L("Iteration"), h.iteration), y: .value(L("Compliance"), h.compliance / first))
                    .foregroundStyle(.blue)
            }
            .chartYScale(type: .log)
            .frame(height: 160)
            Text("Volume fraction of the manufacturable field").font(.caption.bold())
            Chart(history, id: \.iteration) { h in
                LineMark(x: .value(L("Iteration"), h.iteration), y: .value(L("Volume"), h.volumeFraction * 100))
                    .foregroundStyle(.orange)
            }
            .chartYAxisLabel("%")
            .frame(height: 110)
            if let last = history.last {
                Text(String(format: L("Iteration %d · change %.3f · projection β %.0f"), last.iteration, last.change, last.beta))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(L("Convergence chart of compliance and volume over \(history.count) iterations"))
    }
}
