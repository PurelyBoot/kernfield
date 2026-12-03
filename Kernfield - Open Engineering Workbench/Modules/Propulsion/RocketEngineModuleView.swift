//
//  RocketEngineModuleView.swift
//  Kernfield - Open Engineering Workbench
//

import SwiftUI

extension PropulsionWorkbenchStep: CaseWorkflowStep {
    var stepIndex: Int { rawValue }
    var stepTitle: String { title }
    var stepSystemImage: String { "circle.grid.2x2" }
}

struct RocketEngineModuleView: View {
    @Environment(WorkbenchModel.self) private var model

    private var isSimple: Bool { model.experienceSettings.level.usesSimpleChoices }

    private var simpleModeNote: some View {
        CaseSimpleModeNote { model.experienceSettings.level = .advanced }
    }

    var body: some View {
        @Bindable var model = model

        CaseWorkflowScaffold(
            steps: PropulsionWorkbenchStep.allCases,
            selection: $model.rocketStep,
            status: { CaseStepCheck.status(of: rocketChecks($0)) },
            footer: { step in
                let checks = rocketChecks(step)
                return CaseStepFooterState(
                    canContinue: !checks.contains(where: { $0.state == .fail }),
                    hint: checks.first(where: { $0.state == .fail })?.detail
                )
            },
            checks: { rocketChecks($0) },
            launchStep: .jet,
            launchSummary: { rocketLaunchSummary },
            header: { VStack(alignment: .leading, spacing: 4) {
                Text("Liquid rocket").font(.largeTitle.weight(.semibold))
                Text("Ideal nozzle sizing, contours and transient jet simulation").font(.title3).foregroundStyle(.secondary)
            } },
            preview: { height in
                CaseWorkflowPreviewPanel(title: L("Nozzle preview"), systemImage: "flame", storageKey: "rocket-case-preview") {
                    Text(model.rocketStep.title).font(.caption).foregroundStyle(.secondary)
                } content: {
                    rocketPreview(height: min(max(height * 0.32, 170), 320))
                }
            },
            content: { step in
                VStack(alignment: .leading, spacing: 16) {
                    stepContent(step, model: model)
                    CaseStepChecklist(checks: rocketChecks(step))
                }
            }
        )
        .onChange(of: model.rocketSettings) { _, _ in
            if model.rocketPerformance != nil { model.runRocketSizing(advanceToResults: false) }
        }
    }

    private func rocketChecks(_ step: PropulsionWorkbenchStep) -> [CaseStepCheck] {
        // The cycle step only picks cycle and propellant; the engine input
        // checks belong to the steps that set those inputs. The cycle's
        // modelling limit is explained in the field's info tag.
        if step == .cycle {
            return [CaseStepCheck(id: "cycle", title: L("Engine cycle"),
                                  detail: L("Cycle and propellant are selected."), state: .pass)]
        }
        let issues = RocketInputValidation.engine(model.rocketSettings)
        if issues.isEmpty {
            return [CaseStepCheck(id: "inputs", title: L("Engine inputs"),
                                  detail: L("Inputs are within the ideal model's limits."), state: .pass)]
        }
        return issues.map {
            CaseStepCheck(id: $0.id, title: L("Engine inputs"), detail: $0.message,
                          state: $0.isError ? .fail : .warning, focus: "sizing")
        }
    }

    /// Key facts shown in the launch summary above the jet simulation.
    private var rocketLaunchSummary: [CaseLaunchSummaryItem<PropulsionWorkbenchStep>] {
        let settings = model.rocketSettings
        func number(_ value: Double, _ digits: ClosedRange<Int> = 0...1) -> String {
            value.formatted(.number.precision(.fractionLength(digits)))
        }
        return [
            CaseLaunchSummaryItem(id: "cycle", title: L("Engine cycle"),
                                  value: "\(settings.cycle.title) · \(settings.propellant.title)",
                                  systemImage: "arrow.triangle.2.circlepath", step: .cycle),
            CaseLaunchSummaryItem(id: "pc", title: L("Chamber pressure"), value: "\(number(settings.chamberPressureBar)) bar",
                                  systemImage: "gauge.with.dots.needle.67percent", step: .sizing, anchor: "sizing"),
            CaseLaunchSummaryItem(id: "thrust", title: L("Target thrust"), value: "\(number(settings.targetThrustNewtons / 1000, 0...2)) kN",
                                  systemImage: "arrow.up", step: .sizing, anchor: "sizing"),
            CaseLaunchSummaryItem(id: "expansion", title: L("Expansion ratio"), value: number(settings.expansionRatio),
                                  systemImage: "arrow.up.left.and.arrow.down.right", step: .sizing, anchor: "sizing"),
            CaseLaunchSummaryItem(id: "ambient", title: L("Ambient pressure"), value: "\(number(settings.ambientPressurePa / 100_000, 0...2)) bar",
                                  systemImage: "cloud", step: .sizing, anchor: "sizing"),
            CaseLaunchSummaryItem(id: "contour", title: L("Nozzle wall shape"), value: settings.nozzleContourKind.title,
                                  systemImage: "flame", step: .nozzle)
        ]
    }

    @ViewBuilder
    private func rocketPreview(height: CGFloat) -> some View {
        if let contour = model.rocketNozzleContour {
            RocketNozzleContourPreview(contour: contour)
                .frame(height: height)
                .background(Color.secondary.opacity(0.06))
                .clipShape(RoundedRectangle(cornerRadius: 8))
        } else {
            CaseWorkflowPreviewPlaceholder(text: L("Calculate a valid engine design to preview the nozzle contour."),
                                           systemImage: "flame")
                .frame(height: height)
        }
    }

    @ViewBuilder
    private func stepContent(_ step: PropulsionWorkbenchStep, model: WorkbenchModel) -> some View {
        switch step {
        case .cycle: cyclePage(model: model)
        case .sizing: sizingPage(model: model).caseInputAnchor("sizing")
        case .nozzle: nozzlePage(model: model)
        case .results: resultsPage(model: model)
        case .jet: RocketJetSimulationView()
        }
    }

    private func cyclePage(model: WorkbenchModel) -> some View {
        if isSimple { return AnyView(simpleCyclePage(model: model)) }
        return AnyView(detailedCyclePage(model: model))
    }

    private func simpleCyclePage(model: WorkbenchModel) -> some View {
        @Bindable var model = model
        return VStack(alignment: .leading, spacing: 20) {
            simpleModeNote
            CaseChoiceGrid(
                title: L("Which engine cycle?"),
                options: RocketCycleType.simpleChoices,
                selection: $model.rocketSettings.cycle
            )
            CaseChoiceGrid(
                title: L("Which propellants?"),
                options: RocketPropellantPair.simpleChoices,
                selection: $model.rocketSettings.propellant
            )
            Text(L("Cycle is a label today; propellant sets the illustrative γ and c* tables."))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func detailedCyclePage(model: WorkbenchModel) -> some View {
        @Bindable var model = model
        return VStack(alignment: .leading, spacing: 16) {
            GroupBox("Engine cycle") {
                VStack(alignment: .leading, spacing: 12) {
                    LabeledContent {
                        Picker("Cycle", selection: $model.rocketSettings.cycle) {
                            ForEach(RocketCycleType.allCases) { Text($0.title).tag($0) }
                        }
                        .labelsHidden()
                    } label: {
                        FieldInfoLabel(
                            title: L("Cycle"),
                            info: L("Power cycle that feeds the chamber. Today this only labels the design; turbopump / preburner balance comes later. Full-flow and staged combustion enable higher Pc than gas-generator for the same hardware class.")
                        )
                    }
                    Text(model.rocketSettings.cycle.blurb)
                        .foregroundStyle(.secondary)

                    LabeledContent {
                        Picker("Propellant", selection: $model.rocketSettings.propellant) {
                            ForEach(RocketPropellantPair.allCases) { Text($0.title).tag($0) }
                        }
                        .labelsHidden()
                    } label: {
                        FieldInfoLabel(
                            title: L("Propellant"),
                            info: L("Sets placeholder γ and c* tables for the ideal 1D performance estimate. Replace with CEA/NASA thermo later for accurate Isp.")
                        )
                    }
                }
                .padding(.vertical, 4)
            }
        }
    }

    private func sizingPage(model: WorkbenchModel) -> some View {
        if isSimple { return AnyView(simpleSizingPage(model: model)) }
        return AnyView(detailedSizingPage(model: model))
    }

    private func simpleSizingPage(model: WorkbenchModel) -> some View {
        @Bindable var model = model
        return VStack(alignment: .leading, spacing: 20) {
            simpleModeNote
            CaseChoiceGrid(
                title: L("What should the sizing close on?"),
                options: RocketSolveTarget.simpleChoices,
                selection: $model.rocketSettings.solveTarget
            )
            GroupBox(L("Main numbers")) {
                Form {
                    if model.rocketSettings.solveTarget != .pcFromThrust {
                        LabeledContent(L("Pc [bar]")) {
                            TextField("Pc", value: $model.rocketSettings.chamberPressureBar, format: .number)
                                .frame(maxWidth: 120)
                        }
                    }
                    if model.rocketSettings.solveTarget == .pcFromThrust {
                        LabeledContent(L("Target thrust F [N]")) {
                            TextField("F", value: $model.rocketSettings.targetThrustNewtons, format: .number)
                                .frame(maxWidth: 140)
                        }
                    }
                    LabeledContent(L("Throat Ø Dt [mm]")) {
                        TextField("Dt", value: $model.rocketSettings.throatDiameterMillimetres, format: .number)
                            .frame(maxWidth: 120)
                    }
                    if model.rocketSettings.solveTarget != .expansionFromAltitude {
                        LabeledContent("ε = Ae/At") {
                            TextField("eps", value: $model.rocketSettings.expansionRatio, format: .number)
                                .frame(maxWidth: 120)
                        }
                    }
                }
                .formStyle(.columns)
                .padding(8)
            }
            RocketInputIssuesView(issues: RocketInputValidation.engine(model.rocketSettings))
        }
    }

    private func detailedSizingPage(model: WorkbenchModel) -> some View {
        @Bindable var model = model
        return VStack(alignment: .leading, spacing: 16) {
            GroupBox("Design targets") {
                HStack(alignment: .top, spacing: 20) {
                    Form {
                        LabeledContent {
                            Picker("Solve for", selection: $model.rocketSettings.solveTarget) {
                                ForEach(RocketSolveTarget.allCases) { Text($0.title).tag($0) }
                            }
                            .labelsHidden()
                        } label: {
                            FieldInfoLabel(
                                title: L("Solve for"),
                                info: L("Which quantity the ideal sizing closes on: thrust from Pc+ε, chamber pressure from a thrust target, or expansion ratio matched to ambient pressure.")
                            )
                        }
                        LabeledContent {
                            TextField("Pc", value: $model.rocketSettings.chamberPressureBar, format: .number)
                                .frame(maxWidth: 120)
                                .disabled(model.rocketSettings.solveTarget == .pcFromThrust)
                        } label: {
                            FieldInfoLabel(
                                title: L("Pc [bar]"),
                                info: L("Chamber stagnation pressure. Higher Pc raises thrust for a given throat and usually improves Isp, at the cost of mass and turbomachinery.")
                            )
                        }
                        LabeledContent {
                            TextField("Dt", value: $model.rocketSettings.throatDiameterMillimetres, format: .number)
                                .frame(maxWidth: 120)
                        } label: {
                            FieldInfoLabel(
                                title: L("Throat Ø Dt [mm]"),
                                info: L("Throat diameter. Throat area At = π·(Dt/2)² sets mass flow ṁ ≈ Pc·At / c* for a given characteristic velocity.")
                            )
                        }
                        LabeledContent {
                            TextField("eps", value: $model.rocketSettings.expansionRatio, format: .number)
                                .frame(maxWidth: 120)
                                .disabled(model.rocketSettings.solveTarget == .expansionFromAltitude)
                        } label: {
                            FieldInfoLabel(
                                title: "ε = Ae/At",
                                info: L("Area expansion ratio exit/throat. Larger ε helps vacuum Isp; too large at sea level overexpands (pe < p∞) and can hurt sea-level thrust.")
                            )
                        }
                        LabeledContent {
                            TextField("MR", value: $model.rocketSettings.mixtureRatio, format: .number)
                                .frame(maxWidth: 120)
                        } label: {
                            FieldInfoLabel(
                                title: L("O/F (mixture ratio)"),
                                info: L("Oxidizer-to-fuel mass ratio. It changes the illustrative optical jet colours; the frozen γ/c* model still needs thermochemistry for performance changes.")
                            )
                        }
                        LabeledContent {
                            TextField("F", value: $model.rocketSettings.targetThrustNewtons, format: .number)
                                .frame(maxWidth: 140)
                                .disabled(model.rocketSettings.solveTarget != .pcFromThrust)
                        } label: {
                            FieldInfoLabel(
                                title: L("Target thrust F [N]"),
                                info: L("Design thrust used when “Solve for” = Pc from target thrust. Otherwise shown as a reference target.")
                            )
                        }
                        LabeledContent {
                            TextField("pa", value: $model.rocketSettings.ambientPressurePa, format: .number)
                                .frame(maxWidth: 140)
                        } label: {
                            FieldInfoLabel(
                                title: "p∞ [Pa]",
                                info: L("Ambient / back pressure for sea-level Isp and expansion matching (101325 Pa ≈ 1 atm).")
                            )
                        }
                        LabeledContent {
                            TextField("T0", value: $model.rocketSettings.chamberTemperatureKelvin, format: .number)
                                .frame(maxWidth: 140)
                        } label: {
                            FieldInfoLabel(title: L("Chamber T₀ [K]"), info: L("Temperature scale for exit temperature and the illustrative plume. Fixed c* and γ still determine ideal thrust; this is not equilibrium chemistry."))
                        }
                    }
                    .formStyle(.columns)
                    .frame(minWidth: 360, maxWidth: 460, alignment: .leading)

                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 4) {
                            Text("Schematic")
                                .font(.subheadline.weight(.semibold))
                            FieldInfoHint(text: L("Live projection of the same sampled wall contour used for CAD export. Dimensions are scaled to fit the panel."))
                        }
                        RocketNozzleSchematicView(
                            settings: model.rocketSettings,
                            performance: model.rocketPerformance
                        )
                        .frame(minWidth: 280, idealWidth: 360, maxWidth: .infinity, minHeight: 220)
                        .background(Color.secondary.opacity(0.06))
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(Color.secondary.opacity(0.2), lineWidth: 1)
                        )
                    }
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                }
                HStack(spacing: 10) {
                    Menu("Load reference engine") {
                        ForEach(RocketReferenceEngine.all) { engine in
                            Button(engine.menuTitle) {
                                engine.apply(to: &model.rocketSettings)
                                model.runRocketSizing(advanceToResults: false)
                            }
                        }
                    }
                    .fixedSize()
                    FieldInfoHint(text: RocketReferenceEngine.all.map(\.sourceNote).joined(separator: "\n\n"))
                }
                Text("O/F changes the illustrative optical jet colours, but not ideal performance. Cycle remains metadata until a cycle model is added.")
                    .font(.caption).foregroundStyle(.secondary)
                    .padding(.vertical, 4)
                RocketInputIssuesView(issues: RocketInputValidation.engine(model.rocketSettings))
            }
        }
    }

    private func nozzlePage(model: WorkbenchModel) -> some View {
        @Bindable var model = model
        return VStack(alignment: .leading, spacing: 16) {
            if isSimple {
                simpleModeNote
                CaseChoiceGrid(
                    title: L("Nozzle wall shape"),
                    options: RocketNozzleContourKind.simpleChoices,
                    selection: $model.rocketSettings.nozzleContourKind
                )
            } else {
                GroupBox("Nozzle contour (CAD)") {
                    VStack(alignment: .leading, spacing: 10) {
                        LabeledContent {
                            Picker("Contour", selection: $model.rocketSettings.nozzleContourKind) {
                                ForEach(RocketNozzleContourKind.allCases) { Text($0.title).tag($0) }
                            }
                            .labelsHidden()
                        } label: {
                            FieldInfoLabel(
                                title: L("Wall family"),
                                info: L("Meridional wall used for CSV / OpenSCAD export after sizing. Conical = 15° half-angle; smooth bell = rounded throat plus a cubic contour with user-set length and wall angles. Not a Rao method-of-characteristics design.")
                            )
                        }
                        Text(model.rocketSettings.nozzleContourKind.blurb)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if model.rocketSettings.nozzleContourKind == .parabolicBell {
                            RocketBellLengthEditor(settings: $model.rocketSettings, performance: model.rocketPerformance)
                        }
                    }
                    .padding(.vertical, 4)
                }

                Toggle("Illustrative 2D plume field", isOn: $model.rocketSettings.enablePlumeSketch2D)
                    .fieldInfo(L("Colors an axisymmetric jet by pressure, speed or temperature using the 1D exit state plus a qualitative downstream mixing/wave pattern. Not CFD."))
            }

            Text(model.rocketStatusText)
                .foregroundStyle(.secondary)

            RocketInputIssuesView(issues: RocketInputValidation.engine(model.rocketSettings).filter(\.isError))
            Button("Evaluate ideal performance", systemImage: "function") {
                model.runRocketSizing()
            }
            .controlSize(isSimple ? .large : .regular)
            .disabled(RocketInputValidation.engine(model.rocketSettings).contains(where: \.isError))
            .buttonStyle(.borderedProminent)
            .fieldInfo(L("Runs the 1D ideal γ / c* estimate, optional plume sketch, and builds the selected nozzle contour for export on Results."))

        }
    }

    private func resultsPage(model: WorkbenchModel) -> some View {
        @Bindable var model = model
        return VStack(alignment: .leading, spacing: 16) {
            if model.rocketPerformance != nil, RocketInputValidation.engine(model.rocketSettings).contains(where: \.isError) {
                Label("The current inputs are invalid (see Sizing); the results below belong to the last valid design.", systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.orange)
            }
            if let p = model.rocketPerformance {
                GroupBox {
                    Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                        GridRow { Text("Thrust").foregroundStyle(.secondary); Text(String(format: "%.0f N", p.thrustNewtons)) }
                        GridRow { Text("Isp @ p∞").foregroundStyle(.secondary); Text(String(format: "%.1f s", p.ispSeaLevelSeconds)) }
                        GridRow { Text("Isp (vac)").foregroundStyle(.secondary); Text(String(format: "%.1f s", p.ispVacuumSeconds)) }
                        GridRow { Text("ṁ").foregroundStyle(.secondary); Text(String(format: "%.3f kg/s", p.massFlowKgS)) }
                        GridRow { Text("Pc").foregroundStyle(.secondary); Text(String(format: L("%.2f bar"), p.chamberPressurePa / 1e5)) }
                        GridRow { Text("ε").foregroundStyle(.secondary); Text(String(format: "%.2f", p.expansionRatio)) }
                        GridRow { Text("pe").foregroundStyle(.secondary); Text(String(format: "%.0f Pa", p.exitPressurePa)) }
                        GridRow { Text("Exit Mach").foregroundStyle(.secondary); Text(String(format: "%.3f", p.exitMach)) }
                        GridRow { Text("Exit velocity").foregroundStyle(.secondary); Text(String(format: "%.1f m/s", p.exitVelocityMPS)) }
                        GridRow { Text("Exit temperature").foregroundStyle(.secondary); Text(String(format: "%.1f K", p.exitTemperatureKelvin)) }
                    }
                    .padding(.vertical, 4)
                } label: {
                    FieldInfoLabel(
                        title: L("Ideal performance"),
                        info: L("1D isentropic estimate from γ and c* tables. Use as a sizing bracket; replace with CEA + real nozzle CFD for flight design.")
                    )
                }
                Text(p.notes)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("Export current design CSV…", systemImage: "square.and.arrow.up") { model.exportRocketResultsCSV() }
            }

            if let contour = model.rocketNozzleContour {
                GroupBox {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(
                            String(
                                format: L("%@ · %d pts · Rt=%.2f mm · Re=%.2f mm"),
                                contour.kind.title,
                                contour.points.count,
                                contour.throatRadiusMillimetres,
                                contour.exitRadiusMillimetres
                            )
                        )
                        .font(.callout.monospaced())
                        Text(
                            String(
                                format: L("Nozzle (throat → exit) %.1f mm = %.0f %% of 15° cone · L/De %.2f · θn/θe %.1f°/%.1f° · with chamber + convergent %.1f mm"),
                                contour.divergentLengthMillimetres,
                                contour.lengthFractionOfCone * 100,
                                contour.divergentLengthMillimetres / max(1e-9, 2 * contour.exitRadiusMillimetres),
                                contour.inflectionAngleDegrees,
                                contour.exitAngleDegrees,
                                contour.lengthMillimetres
                            )
                        )
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        ForEach(contour.hints, id: \.self) { hint in
                            Label(hint, systemImage: "exclamationmark.triangle")
                                .font(.caption)
                                .foregroundStyle(.orange)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        RocketNozzleContourPreview(contour: contour)
                            .frame(height: 120)
                            .background(Color.secondary.opacity(0.06))
                            .clipShape(RoundedRectangle(cornerRadius: 6))

                        HStack {
                            Button("Export CSV…", systemImage: "square.and.arrow.up") {
                                model.exportRocketNozzleCSV()
                            }
                            .help("Export CSV")
                            .fieldInfo(L("Writes x_mm,r_mm under the project exports/ folder (versioned). Import as a sketch curve or revolve profile in CAD."))

                            Button("Export OpenSCAD…", systemImage: "square.and.arrow.up") {
                                model.exportRocketNozzleOpenSCAD()
                            }
                            .help("Export SCAD")
                            .fieldInfo(L("rotate_extrude polygon of the meridional wall — drop into OpenSCAD / FreeCAD macro as a solid of revolution."))

                            Button("Export STL…", systemImage: "square.and.arrow.up") {
                                model.exportRocketNozzleSTL()
                            }
                            .help("Export STL")
                            .fieldInfo(L("Revolves the meridional wall about +X into an ASCII STL (outer surface) — import into Geometry / CFD as a starting nozzle mesh."))
                        }

                        Text(contour.cadFunctionNotes)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                    .padding(.vertical, 4)
                } label: {
                    FieldInfoLabel(
                        title: L("Nozzle geometry for CAD"),
                        info: L("Exportable wall polyline from the chosen contour family. Optimize ε / length interactively later; MoC Rao bells and regen jackets are follow-ons.")
                    )
                }
            }

            if model.rocketPerformance != nil {
                RocketExhaustFieldBox()
            }
            if let performance = model.rocketPerformance {
                RocketFlightCurvesView(settings: model.rocketSettings, performance: performance, curves: $model.rocketCurveSettings)
            }
            RocketSweepView(settings: model.rocketSettings) { points, parameter in
                model.exportRocketSweepCSV(points: points, parameter: parameter)
            }
        }
    }
}

private struct RocketNozzleContourPreview: View {
    let contour: RocketNozzleContour

    var body: some View {
        GeometryReader { geo in
            Canvas { context, size in
                guard let minX = contour.points.map(\.xMillimetres).min(),
                      let maxX = contour.points.map(\.xMillimetres).max(),
                      let maxR = contour.points.map(\.rMillimetres).max(),
                      maxX > minX, maxR > 0 else { return }
                let pad: CGFloat = 10
                let sx = (size.width - pad * 2) / CGFloat(maxX - minX)
                let sy = (size.height / 2 - pad) / CGFloat(maxR)
                let midY = size.height / 2
                var upper = Path()
                var lower = Path()
                for (i, p) in contour.points.enumerated() {
                    let x = pad + CGFloat(p.xMillimetres - minX) * sx
                    let yOff = CGFloat(p.rMillimetres) * sy
                    let pu = CGPoint(x: x, y: midY - yOff)
                    let pl = CGPoint(x: x, y: midY + yOff)
                    if i == 0 {
                        upper.move(to: pu)
                        lower.move(to: pl)
                    } else {
                        upper.addLine(to: pu)
                        lower.addLine(to: pl)
                    }
                }
                context.stroke(upper, with: .color(.primary.opacity(0.85)), lineWidth: 1.5)
                context.stroke(lower, with: .color(.primary.opacity(0.85)), lineWidth: 1.5)
                var axis = Path()
                axis.move(to: CGPoint(x: pad, y: midY))
                axis.addLine(to: CGPoint(x: size.width - pad, y: midY))
                context.stroke(axis, with: .color(.secondary.opacity(0.4)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            }
            .accessibilityElement()
            .accessibilityLabel(L("Nozzle contour sketch"))
            .accessibilityAddTraits(.isImage)
        }
    }
}
