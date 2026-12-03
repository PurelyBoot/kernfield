//
//  OptimizationModule.swift
//  Kernfield - Open Engineering Workbench
//

import Charts
import SwiftUI

struct OptimizationModule: WorkbenchModule {
    let id = "design.optimization"
    var title: String { L("Optimization") }
    var subtitle: String { L("CAD parameters → CFD + FEM → Pareto front") }
    let capabilities: Set<ModuleCapability> = [.optimization, .cfd, .fem, .geometry]
    var maturity: ModuleMaturity { .beta }

    func makeRootView() -> AnyView { AnyView(OptimizationModuleView()) }
}

private enum OptimizationPage: Int, CaseIterable, Identifiable, CaseWorkflowStep {
    case setup, run, results
    var id: Int { rawValue }
    var stepIndex: Int { rawValue }
    var stepTitle: String {
        switch self {
        case .setup: L("Study")
        case .run: L("Run")
        case .results: L("Results")
        }
    }
    var stepSystemImage: String { "chart.dots.scatter" }
}

struct OptimizationModuleView: View {
    @Environment(WorkbenchModel.self) private var model

    @State private var variables: [OptimizationVariable] = []
    @State private var first = OptimizationObjective(metric: .mass, maximize: false)
    @State private var second = OptimizationObjective(metric: .cd, maximize: false)
    @State private var useSecond = true
    @State private var constraints: [OptimizationConstraint] = []
    @State private var useLatinHypercube = false
    @State private var sampleCount = 12
    @State private var page: OptimizationPage = .setup

    private var isSimple: Bool { model.experienceSettings.level.usesSimpleChoices }

    var body: some View {
        CaseWorkflowScaffold(
            steps: OptimizationPage.allCases,
            selection: $page,
            status: { CaseStepCheck.status(of: checks($0)) },
            footer: { step in
                let issues = checks(step)
                return CaseStepFooterState(canContinue: !issues.contains(where: { $0.state == .fail }),
                                           hint: issues.first(where: { $0.state == .fail })?.detail)
            },
            checks: { checks($0) },
            launchStep: .run,
            launchSummary: { launchSummary },
            header: {
                VStack(alignment: .leading, spacing: 4) {
                    Label("Optimization", systemImage: "chart.dots.scatter")
                        .font(.largeTitle.weight(.semibold))
                    Text("Vary CAD parameters, evaluate every design with mass, CFD and FEM, and find the best compromises (Pareto front). Each design is an ordinary case you can open later.")
                        .foregroundStyle(.secondary)
                }
            },
            preview: { height in
                CaseWorkflowPreviewPanel(title: L("Design preview"), systemImage: "cube.transparent",
                                         storageKey: "optimization-case-preview") {
                    Text(page.stepTitle).font(.caption).foregroundStyle(.secondary)
                } content: {
                    if !model.importedGeometryPath.isEmpty {
                        GeometryPreviewView(stlPath: model.importedGeometryPath,
                                            minimumViewportSize: CGSize(width: 240, height: min(max(height * 0.32, 170), 320)))
                            .frame(height: min(max(height * 0.32, 170), 320))
                    } else {
                        CaseWorkflowPreviewPlaceholder(text: L("Create CAD geometry to preview the designs."),
                                                       systemImage: "cube.transparent")
                            .frame(height: min(max(height * 0.32, 170), 320))
                    }
                }
            },
            content: { step in
                VStack(alignment: .leading, spacing: 18) {
                    if step == .setup {
                        if model.cadDocument.parameters.isEmpty {
                            Label("Define parameters in the CAD studio (Parameters…) and let dimensions refer to them first.", systemImage: "info.circle")
                                .foregroundStyle(.orange)
                        }
                        setupBox.disabled(model.isOptimizationRunning)
                            .caseInputAnchor("study")
                    } else if let study = model.optimizationStudy {
                        if step == .run { runBox(study) }
                        else { resultsBox(study) }
                    }
                    CaseStepChecklist(checks: checks(step))
                }
            }
        )
        .onAppear(perform: loadFromStudy)
    }

    private func checks(_ step: OptimizationPage) -> [CaseStepCheck] {
        if step == .setup {
            let valid = !model.cadDocument.parameters.isEmpty && !variables.isEmpty && designCount(draftStudy()) > 0
            return [CaseStepCheck(id: "study", title: L("Study"),
                                  detail: valid ? L("Design variables and sampling are ready.") : L("Define CAD parameters and at least one design variable."),
                                  state: valid ? .pass : .fail, focus: "study")]
        }
        let study = model.optimizationStudy
        return [CaseStepCheck(id: "designs", title: L("Designs"),
                              detail: study == nil ? L("Create designs in the Study step first.") : L("Designs are available."),
                              state: study == nil ? .fail : .pass)]
    }

    /// Key facts shown in the launch summary above the Run page.
    private var launchSummary: [CaseLaunchSummaryItem<OptimizationPage>] {
        let objectives = useSecond ? "\(first.metric.title) · \(second.metric.title)" : first.metric.title
        return [
            CaseLaunchSummaryItem(id: "variables", title: L("Design variables"), value: "\(variables.count)",
                                  systemImage: "slider.horizontal.3", step: .setup, anchor: "study"),
            CaseLaunchSummaryItem(id: "objectives", title: L("Objectives"), value: objectives,
                                  systemImage: "target", step: .setup, anchor: "study"),
            CaseLaunchSummaryItem(id: "constraints", title: L("Constraints"), value: "\(constraints.count)",
                                  systemImage: "line.3.horizontal.decrease", step: .setup, anchor: "study"),
            CaseLaunchSummaryItem(id: "designs", title: L("Designs"), value: "\(designCount(draftStudy()))",
                                  systemImage: "square.grid.3x3", step: .setup, anchor: "study")
        ]
    }

    // MARK: Setup

    private var setupBox: some View {
        GroupBox("Study") {
            VStack(alignment: .leading, spacing: 12) {
                if isSimple {
                    CaseSimpleModeNote { model.experienceSettings.level = .advanced }
                }
                Text("Design variables").font(.headline)
                ForEach($variables) { $variable in
                    HStack {
                        Picker("Parameter", selection: $variable.parameterName) {
                            ForEach(model.cadDocument.parameters.map(\.name), id: \.self) { Text($0).tag($0) }
                        }
                        .frame(maxWidth: 220)
                        TextField("From", value: $variable.lower, format: .number).frame(width: 80)
                        Text("to")
                        TextField("To", value: $variable.upper, format: .number).frame(width: 80)
                        if !useLatinHypercube && !isSimple {
                            Stepper(L("\(variable.levels) levels"), value: $variable.levels, in: 2...9)
                        }
                        Button {
                            variables.removeAll { $0.id == variable.id }
                        } label: {
                            Image(systemName: "minus.circle").accessibilityLabel(L("Remove variable \(variable.parameterName)"))
                        }
                        .buttonStyle(.borderless)
                    }
                    .textFieldStyle(.roundedBorder)
                }
                Button("Add variable", systemImage: "plus") { addVariable() }
                    .controlSize(isSimple ? .large : .regular)
                    .disabled(model.cadDocument.parameters.isEmpty || variables.count >= 4)

                Divider()
                if isSimple {
                    CaseChoiceGrid(
                        title: L("What should get better?"),
                        options: OptimizationMetric.simpleChoices,
                        selection: $first.metric
                    )
                    CaseChoiceGrid(
                        title: L("How to sample designs?"),
                        options: OptimizationSamplingChoice.allCases.map {
                            CaseChoiceOption(value: $0, title: $0.title, detail: $0.detail, systemImage: $0.systemImage,
                                             badge: $0 == .latin ? L("Recommended") : nil)
                        },
                        selection: Binding(
                            get: { OptimizationSamplingChoice.matching(useLatinHypercube: useLatinHypercube) },
                            set: { choice in
                                useLatinHypercube = choice.usesLatinHypercube
                                if choice == .latin { sampleCount = max(sampleCount, 12) }
                            }
                        )
                    )
                    if useLatinHypercube {
                        Stepper(L("\(sampleCount) designs"), value: $sampleCount, in: 4...200)
                    }
                    Toggle("Second objective (Pareto front)", isOn: $useSecond)
                    if useSecond {
                        CaseChoiceGrid(
                            title: L("Second objective"),
                            options: OptimizationMetric.simpleChoices,
                            selection: $second.metric
                        )
                    }
                } else {
                    Text("Objectives").font(.headline)
                    objectiveRow(L("Objective 1"), objective: $first)
                    Toggle("Second objective (Pareto front)", isOn: $useSecond)
                    if useSecond { objectiveRow(L("Objective 2"), objective: $second) }

                    Divider()
                    Text("Constraints").font(.headline)
                    ForEach($constraints) { $constraint in
                        HStack {
                            Picker("Metric", selection: $constraint.metric) {
                                ForEach(OptimizationMetric.allCases) { Text($0.title).tag($0) }
                            }
                            .labelsHidden()
                            .frame(maxWidth: 220)
                            Picker("Bound", selection: $constraint.isUpperBound) {
                                Text("≤").tag(true)
                                Text("≥").tag(false)
                            }
                            .labelsHidden()
                            .frame(width: 60)
                            TextField("Limit", value: $constraint.limit, format: .number)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 100)
                            Text(constraint.metric.unit).foregroundStyle(.secondary)
                            Button {
                                constraints.removeAll { $0.id == constraint.id }
                            } label: {
                                Image(systemName: "minus.circle").accessibilityLabel(L("Remove constraint"))
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                    Button("Add constraint", systemImage: "plus") {
                        constraints.append(OptimizationConstraint(metric: .maxStress, isUpperBound: true, limit: 200))
                    }

                    Divider()
                    Picker("Sampling", selection: $useLatinHypercube) {
                        Text("Grid (every combination)").tag(false)
                        Text("Latin hypercube").tag(true)
                    }
                    .pickerStyle(.segmented)
                    if useLatinHypercube {
                        Stepper(L("\(sampleCount) designs"), value: $sampleCount, in: 4...200)
                    }
                }
                let draft = draftStudy()
                Text(L("\(designCount(draft)) designs · CFD \(draft.needsCFD ? L("yes") : L("no")) · FEM \(draft.needsFEM ? L("yes") : L("no"))"))
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                if draft.needsFEM {
                    Text("FEM supports and loads are taken from the FEM module and found again on each design by the plane and normal of the picked face.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Button("Create designs", systemImage: "square.grid.3x3") {
                    model.setOptimizationStudy(draftStudy())
                }
                .buttonStyle(.borderedProminent)
                .controlSize(isSimple ? .large : .regular)
                .disabled(variables.isEmpty || designCount(draft) == 0)
            }
            .padding(6)
        }
    }

    private func objectiveRow(_ title: String, objective: Binding<OptimizationObjective>) -> some View {
        HStack {
            Text(title).frame(width: 90, alignment: .leading)
            Picker("Goal", selection: objective.maximize) {
                Text("Minimize").tag(false)
                Text("Maximize").tag(true)
            }
            .labelsHidden()
            .frame(width: 120)
            Picker("Metric", selection: objective.metric) {
                ForEach(OptimizationMetric.allCases) { Text($0.title).tag($0) }
            }
            .labelsHidden()
            .frame(maxWidth: 240)
        }
    }

    // MARK: Run and results

    private func runBox(_ study: OptimizationStudy) -> some View {
        GroupBox("Designs") {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    let done = study.designs.filter { $0.status == .done }.count
                    Text(L("\(done) of \(study.designs.count) done")).font(.headline)
                    Spacer()
                    if model.isOptimizationRunning {
                        Button("Stop", systemImage: "stop.fill") { Task { await model.cancelOptimization() } }
                    } else {
                        Button("Run designs", systemImage: "play.fill") { model.startOptimization() }
                            .buttonStyle(.borderedProminent)
                            .disabled(!study.designs.contains { $0.status == .queued } || model.isComputeBusy)
                    }
                }
                Text("Runs unattended; the open project geometry is replaced by each design while it runs and restored at the end.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                ForEach(study.designs) { design in
                    HStack(spacing: 8) {
                        Image(systemName: symbol(design.status))
                            .foregroundStyle(design.status == .failed ? Color.red : design.status == .done ? Color.green : Color.secondary)
                            .accessibilityLabel(design.status.rawValue)
                        Text(L("Design \(design.index)")).frame(width: 80, alignment: .leading)
                        Text(study.variables.map { "\($0.parameterName) = \(String(format: "%.4g", design.values[$0.parameterName] ?? 0))" }.joined(separator: ", "))
                            .font(.caption.monospaced())
                        Spacer()
                        Text(design.metrics.sorted { $0.key.rawValue < $1.key.rawValue }
                            .filter { metric in study.objectives.contains { $0.metric == metric.key } }
                            .map { "\($0.key.title) \(String(format: "%.4g", $0.value))" }.joined(separator: " · "))
                            .font(.caption.monospaced())
                    }
                    if design.status == .failed, let message = design.message {
                        Text(message).font(.caption).foregroundStyle(.red).lineLimit(3)
                    }
                }
            }
            .padding(6)
        }
    }

    @ViewBuilder
    private func resultsBox(_ study: OptimizationStudy) -> some View {
        let finished = study.designs.filter { $0.status == .done }
        if !finished.isEmpty, let x = study.objectives.first {
            let front = study.paretoFront()
            let frontIDs = Set(front.map(\.id))
            GroupBox("Pareto front") {
                VStack(alignment: .leading, spacing: 10) {
                    if let y = study.objectives.dropFirst().first {
                        Chart {
                            ForEach(finished) { design in
                                if let vx = design.metrics[x.metric], let vy = design.metrics[y.metric] {
                                    PointMark(x: .value(x.metric.title, vx), y: .value(y.metric.title, vy))
                                        .foregroundStyle(by: .value(L("Design"), frontIDs.contains(design.id)
                                            ? L("Pareto-optimal") : (study.isFeasible(design) ? L("Dominated") : L("Violates a constraint"))))
                                        .symbolSize(frontIDs.contains(design.id) ? 90 : 40)
                                }
                            }
                            ForEach(front) { design in
                                if let vx = design.metrics[x.metric], let vy = design.metrics[y.metric] {
                                    LineMark(x: .value(x.metric.title, vx), y: .value(y.metric.title, vy))
                                        .foregroundStyle(.green.opacity(0.6))
                                }
                            }
                        }
                        .chartXAxisLabel("\(x.metric.title) \(x.metric.unit.isEmpty ? "" : "[\(x.metric.unit)]") · \(x.maximize ? L("max") : L("min"))")
                        .chartYAxisLabel("\(y.metric.title) \(y.metric.unit.isEmpty ? "" : "[\(y.metric.unit)]") · \(y.maximize ? L("max") : L("min"))")
                        .frame(height: 280)
                    }
                    Text(L("\(front.count) Pareto-optimal designs: none of them can be improved in one objective without getting worse in another."))
                        .font(.caption)
                    ForEach(front) { design in
                        HStack {
                            Text(L("Design \(design.index)")).font(.callout.weight(.semibold))
                            Text(study.variables.map { "\($0.parameterName) = \(String(format: "%.4g", design.values[$0.parameterName] ?? 0))" }.joined(separator: ", "))
                                .font(.caption.monospaced())
                            Spacer()
                            Button("Apply to CAD", systemImage: "arrow.down.to.line") { model.applyOptimizationDesign(design) }
                                .disabled(model.isOptimizationRunning)
                        }
                    }
                }
                .padding(6)
            }
        }
    }

    // MARK: Helpers

    private func symbol(_ status: OptimizationDesign.Status) -> String {
        switch status {
        case .queued: return "clock"
        case .running: return "play.circle"
        case .done: return "checkmark.circle"
        case .failed: return "xmark.octagon"
        case .cancelled: return "stop.circle"
        }
    }

    private func addVariable() {
        let used = Set(variables.map(\.parameterName))
        guard let parameter = model.cadDocument.parameters.first(where: { !used.contains($0.name) }) ?? model.cadDocument.parameters.first else { return }
        let current = (try? CADParameterResolver.values(of: model.cadDocument.parameters))?[parameter.name] ?? 10
        variables.append(OptimizationVariable(parameterName: parameter.name, lower: current * 0.8, upper: current * 1.2))
    }

    private func draftStudy() -> OptimizationStudy {
        OptimizationStudy(
            name: L("Optimization \(Date().formatted(date: .abbreviated, time: .shortened))"),
            variables: variables,
            objectives: useSecond ? [first, second] : [first],
            constraints: constraints,
            sampling: useLatinHypercube ? .latinHypercube(count: sampleCount, seed: 42) : .grid
        )
    }

    private func designCount(_ study: OptimizationStudy) -> Int {
        guard !study.variables.isEmpty else { return 0 }
        switch study.sampling {
        case .grid: return study.variables.reduce(1) { $0 * max($1.levels, 2) }
        case .latinHypercube(let count, _): return count
        }
    }

    private func loadFromStudy() {
        guard let study = model.optimizationStudy, variables.isEmpty else { return }
        if study.variables.contains(where: { $0.parameterName == "variantIndex" }), !study.designs.isEmpty {
            page = .results
        }
        variables = study.variables
        first = study.objectives.first ?? first
        useSecond = study.objectives.count > 1
        if study.objectives.count > 1 { second = study.objectives[1] }
        constraints = study.constraints
        if case .latinHypercube(let count, _) = study.sampling {
            useLatinHypercube = true
            sampleCount = count
        }
    }
}
