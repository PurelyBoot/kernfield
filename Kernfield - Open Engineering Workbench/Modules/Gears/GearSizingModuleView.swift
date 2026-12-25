import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct GearSizingModule: WorkbenchModule {
    let id = "transmission.gears"
    var title: String { L("Gears") }
    var subtitle: String { L("Spur and planetary gear pre-sizing") }
    let capabilities: Set<ModuleCapability> = [.geometry, .optimization]
    var maturity: ModuleMaturity { .beta }
    func makeRootView() -> AnyView { AnyView(GearSizingModuleView()) }
}

private enum GearPage: Int, CaseIterable, Identifiable, CaseWorkflowStep { case setup, results
    var id: Int { rawValue }
    var title: String { self == .setup ? L("Gear train & loads") : L("Results") }
    var stepIndex: Int { rawValue }
    var stepTitle: String { title }
    var stepSystemImage: String { self == .setup ? "gearshape.2" : "chart.bar" }
}

private enum GearResultSortColumn: String {
    case teeth, ratio, deviation, centerDistance
}

struct GearSizingModuleView: View {
    @Environment(WorkbenchModel.self) private var model
    @AppStorage(KernfieldLanguage.defaultsKey) private var language = KernfieldLanguage.german
    @State private var page = GearPage.setup
    @State private var result: GearSearchResult?
    @State private var solved: GearSizingSettings?
    @State private var selection: String?
    @State private var running = false
    @State private var status = ""
    @State private var work: Task<Void, Never>?
    @State private var autosave: Task<Void, Never>?
    @State private var sortColumn: GearResultSortColumn = .deviation
    @State private var isAscending = true
    /// Keep editable values locally. `TextField(value:format:)` bound straight
    /// into an environment model can lose its in-progress edit when the model
    /// republishes after a solve or an automatic project save.
    @State private var inputs = GearSizingSettings.standard

    private var isSimple: Bool { model.experienceSettings.level.usesSimpleChoices }

    var body: some View {
        CaseWorkflowScaffold(
            steps: GearPage.allCases,
            selection: $page,
            status: { CaseStepCheck.status(of: gearChecks($0)) },
            footer: { step in
                let checks = gearChecks(step)
                return CaseStepFooterState(canContinue: !checks.contains(where: { $0.state == .fail }),
                                           hint: checks.first(where: { $0.state == .fail })?.detail)
            },
            header: {
                VStack(alignment: .leading, spacing: 6) {
                    Text(L("Gears · preliminary sizing"))
                        .font(.largeTitle.weight(.semibold))
                    Text(L("Integer tooth combinations, centre distances and stage kinematics"))
                        .font(.title3).foregroundStyle(.secondary)
                }
            },
            preview: { height in
                CaseWorkflowPreviewPanel(title: L("Gear train"), systemImage: "gearshape.2",
                                         storageKey: "gear-case-preview") {
                    Text(inputs.kind.title).font(.caption).foregroundStyle(.secondary)
                } content: {
                    gearPreview(height: min(max(height * 0.32, 170), 320))
                }
            },
            content: { step in
                VStack(alignment: .leading, spacing: 18) {
                    if step == .setup { setup } else { results }
                    CaseStepChecklist(checks: gearChecks(step))
                    if !status.isEmpty {
                        Text(status).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                }
            }
        )
        .onAppear { inputs = model.gearSizingSettings }
        .onChange(of: inputs) { _, updated in
            model.gearSizingSettings = updated
            autosave?.cancel()
            autosave = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled, model.projectBundleURL != nil else { return }
                do { try model.saveProject() } catch { status = L("Saving failed: \(error.localizedDescription)") }
            }
        }
        .onDisappear { work?.cancel(); autosave?.cancel() }
    }

    private func gearChecks(_ step: GearPage) -> [CaseStepCheck] {
        if let error = GearSizing.validationError(inputs) {
            return [CaseStepCheck(id: "inputs", title: L("Gear inputs"), detail: error, state: .fail)]
        }
        // Not run yet is pending (neutral), never a warning.
        if step == .results && result == nil { return [] }
        return [CaseStepCheck(id: "inputs", title: L("Gear inputs"),
                              detail: L("Input ranges and kinematics are valid."), state: .pass)]
    }

    @ViewBuilder
    private func gearPreview(height: CGFloat) -> some View {
        if let candidate = result?.candidates.first, let solved {
            GearLayoutPreview(stage: candidate.stages[0], planets: solved.planetCount)
                .frame(height: height)
        } else {
            Canvas { context, size in
                let radius = min(size.width * 0.20, size.height * 0.35)
                let ratio = min(max(inputs.targetRatio, 0.25), 4)
                let first = radius / sqrt(ratio)
                let second = radius * sqrt(ratio)
                let separation = first + second
                let centre = CGPoint(x: size.width / 2, y: size.height / 2)
                let left = CGPoint(x: centre.x - separation / 2, y: centre.y)
                let right = CGPoint(x: centre.x + separation / 2, y: centre.y)
                for (point, r, color) in [(left, first, Color.orange), (right, second, Color.teal)] {
                    let circle = Path(ellipseIn: CGRect(x: point.x - r, y: point.y - r,
                                                        width: 2 * r, height: 2 * r))
                    context.fill(circle, with: .color(color.opacity(0.10)))
                    context.stroke(circle, with: .color(color), lineWidth: 2)
                }
            }
            .frame(height: height)
            .background(Color.secondary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
            .accessibilityLabel(L("Approximate pitch circles based on the target ratio"))
        }
    }

    private var setup: some View {
        return VStack(alignment: .leading, spacing: 18) {
            if isSimple {
                CaseSimpleModeNote { model.experienceSettings.level = .advanced }
                CaseChoiceGrid(
                    title: L("Which gear train?"),
                    options: GearTrainKind.simpleChoices,
                    selection: $inputs.kind
                )
                CaseChoiceGrid(
                    title: L("How fine should the teeth be?"),
                    options: GearModuleChoice.allCases.map {
                        CaseChoiceOption(value: $0, title: $0.title, detail: $0.detail, systemImage: $0.systemImage,
                                         badge: $0 == .medium ? L("Recommended") : nil)
                    },
                    selection: Binding<GearModuleChoice?>(
                        get: { GearModuleChoice.matching(moduleMM: inputs.normalModuleMM) },
                        set: { if let choice = $0 { inputs.normalModuleMM = choice.millimetres } }
                    )
                )
                GroupBox(L("Target ratio")) {
                    Form {
                        field(L("Overall ratio |nᵢₙ / nₒᵤₜ|"), value: $inputs.targetRatio)
                        if inputs.kind != .cylindrical {
                            Stepper(L("Planets per stage: \(inputs.planetCount)"), value: $inputs.planetCount, in: 2...6)
                        } else {
                            Stepper(L("Stages: \(inputs.stages)"), value: $inputs.stages, in: 1...3)
                        }
                    }.formStyle(.columns).padding(10)
                }
            } else {
            GroupBox(L("Gear train and search space")) {
                Form {
                    Picker(L("Type"), selection: $inputs.kind) {
                        ForEach(GearTrainKind.allCases) { Text($0.title).tag($0) }
                    }
                    field(L("Overall ratio |nᵢₙ / nₒᵤₜ|"), value: $inputs.targetRatio)
                    field(L("Normal module mₙ [mm]"), value: $inputs.normalModuleMM)
                    field(L("Normal pressure angle αₙ [°]"), value: $inputs.pressureAngleDegrees)
                    field(L("Helix angle |β| [°] · 0 = spur"), value: $inputs.helixAngleDegrees)
                    field(L("Face width b [mm] · for hand-off"), value: $inputs.faceWidthMM)
                    if inputs.kind == .fsCompoundFixedCarrier {
                        LabeledContent(L("Kinematics")) { Text(L("1.5 stages · compound planets")) }
                        Picker(L("Input"), selection: $inputs.connections[0].input) {
                            ForEach(PlanetMember.allCases) { Text($0.title).tag($0) }
                        }
                        Picker(L("Output"), selection: $inputs.connections[0].output) {
                            ForEach(PlanetMember.allCases) { Text($0.title).tag($0) }
                        }
                        LabeledContent(L("Fixed")) { Text(inputs.connections[0].fixed.title) }
                        Text(L("Sun ↔ planet 1 and rigidly coupled planet 2 ↔ ring. Input and output must differ; the third member is fixed.")).font(.caption).foregroundStyle(.secondary)
                    } else {
                        Stepper(L("Stages: \(inputs.stages)"), value: $inputs.stages, in: 1...3)
                    }
                    if inputs.kind == .planetary || inputs.kind == .fsCompoundFixedCarrier {
                        Stepper(L("Planets per stage: \(inputs.planetCount)"), value: $inputs.planetCount, in: 2...6)
                    }
                    LabeledContent(L("Teeth per gear (including ring)")) {
                        TextField(L("Min"), value: $inputs.minimumTeeth, format: .number).frame(width: 70)
                        Text(L("to"))
                        TextField(L("Max"), value: $inputs.maximumTeeth, format: .number).frame(width: 70)
                    }
                    field(L("Ratio tolerance [%]"), value: $inputs.ratioTolerancePercent)
                    field(L("Max. centre distance per stage [mm] · 0 = unrestricted"), value: $inputs.maximumCenterDistanceMM)
                }.formStyle(.columns).padding(10)
            }
            }
            if !isSimple {
                if inputs.kind == .planetary {
                    GroupBox(L("Stage kinematics")) {
                        VStack(alignment: .leading, spacing: 12) {
                            Text(L("The output of one stage drives the selected input of the next. The third member is fixed at each stage; there is no power split.")).font(.caption).foregroundStyle(.secondary)
                            ForEach(0..<min(inputs.stages, inputs.connections.count), id: \.self) { i in
                                HStack {
                                    Text(L("Stage \(i + 1)")).fontWeight(.semibold)
                                    Picker(L("Input"), selection: $inputs.connections[i].input) {
                                        ForEach(PlanetMember.allCases) { Text($0.title).tag($0) }
                                    }
                                    Picker(L("Output"), selection: $inputs.connections[i].output) {
                                        ForEach(PlanetMember.allCases) { Text($0.title).tag($0) }
                                    }
                                    Text(L("Fixed: \(inputs.connections[i].fixed.title)")).foregroundStyle(.secondary)
                                }
                            }
                        }.padding(10)
                    }
                }
                GroupBox(L("Load capacity (simplified ISO 6336)")) {
                    Form {
                        field(L("Input torque T [N·m]"), value: loadBinding(\.inputTorqueNm))
                        field(L("Application factor K_A"), value: loadBinding(\.applicationFactor))
                        if inputs.kind != .cylindrical {
                            field(L("Planet load sharing K_γ"), value: loadBinding(\.loadSharingFactor))
                        }
                        Picker(L("Material"), selection: gearMaterial) {
                            Section(L("ISO 6336-5, quality MQ")) {
                                ForEach(GearMaterial.allCases) { Text($0.title).tag(GearMaterialChoice.standard($0)) }
                            }
                            let own = libraryMaterials
                            if !own.isEmpty {
                                Section(L("Materials")) { ForEach(own) { Text($0.name).tag(GearMaterialChoice.library($0.id)) } }
                            }
                        }
                        .help(L("Own materials appear here once they have σHlim and σFlim in Materials."))
                        .task(id: libraryMaterials) {
                            // A changed library value reaches the check at once.
                            if let used = inputs.load?.libraryMaterial, let now = libraryMaterials.first(where: { $0.id == used.id }), now != used { inputs.load?.libraryMaterial = now }
                        }
                        LabeledContent(L("Endurance limits")) {
                            Text(String(format: "σHlim %.0f MPa · σFlim %.0f MPa", inputs.loadOrStandard.contactLimit, inputs.loadOrStandard.bendingLimit))
                                .foregroundStyle(.secondary)
                        }
                        field(L("Required safety, tooth root S_F,min"), value: loadBinding(\.minimumBendingSafety))
                        field(L("Required safety, flank S_H,min"), value: loadBinding(\.minimumContactSafety))
                    }.formStyle(.columns).padding(10)
                }
                GroupBox(L("Method and hand-off")) {
                    VStack(alignment: .leading, spacing: 7) {
                        Link(L("Reference: Roloff/Matek, 27th edition (2025)"), destination: URL(string: "https://link.springer.com/book/10.1007/978-3-658-46492-9")!)
                        Text(L("The edition reference is documented; the restricted textbook has not been checked formula-by-formula or table-by-table. The geometric relationships below are implemented."))
                        Text(L("Standard involute gearing, profile shift x = 0, hₐ* = 1. mₜ = mₙ / cos β; d = mₜ · z; a₀ = (d₁ + d₂) / 2. Planetary gears use zᵣ = zₛ + 2zₚ and the Willis equation. FS compound uses zᵣ = zₛ + zₚ₁ + zₚ₂; the Willis relation is solved for the selected input and output with the third member fixed."))
                        Text(L("Even planet distribution and tip-circle clearance are checked. Undercut is flagged. Contact ratio εα and a simplified ISO 6336 strength check (tooth root and flank of the pinion/sun/planet, K_V = K_Hβ = 1, Y_FS ≈ 3.4 + 13.2/zₙ, steel/steel) are computed per mesh. Internal-gear interference, backlash, bearings and the full ISO 6336 calculation must then be checked in KISSsoft."))
                        Text(L("CSV is a hand-off sheet for manual entry, not a native KISSsoft format. For helical gears: sun/pinion and mating gear/planet have opposite hands; planet and ring use the same hand. β is exported as a magnitude."))
                    }.font(.caption).foregroundStyle(.secondary).padding(10)
                }
            }
            if let error = GearSizing.validationError(inputs) { Text(error).foregroundStyle(.orange) }
            Button { run() } label: { Label(running ? L("Searching…") : L("Calculate combinations"), systemImage: "play.fill") }
                .buttonStyle(.borderedProminent)
                .controlSize(isSimple ? .large : .regular)
                .disabled(running || GearSizing.validationError(inputs) != nil)
        }
    }

    private var results: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Button(L("Edit inputs"), systemImage: "pencil") { page = .setup }
                Button(L("Calculate again"), systemImage: "arrow.clockwise") { run() }.disabled(running)
                Spacer()
                Button(L("All variants as CSV…"), systemImage: "square.and.arrow.up") { export() }.buttonStyle(.borderedProminent)
                    .disabled(result?.candidates.isEmpty != false)
            }
            if running { ProgressView(L("Evaluating tooth combinations…")) }
            if let result, let solved {
                if solved != inputs { Text(L("Inputs have changed. The displayed and exported result is the last calculated version.")).foregroundStyle(.orange) }
                Text(result.message).foregroundStyle(.secondary)
                Text(L("\(result.evaluatedStageGeometries.formatted()) stage geometries evaluated · click a column heading to sort.")).font(.caption)
                candidateTable(result.candidates, settings: solved)
                Text(resultLegend(for: solved.kind)).font(.caption).foregroundStyle(.secondary)
                if let selected = sortedCandidates(result.candidates, settings: solved).first(where: { $0.id == selection }) ?? sortedCandidates(result.candidates, settings: solved).first {
                    let strength = GearLoadCapacity.evaluate(selected, gear: solved, load: solved.loadOrStandard)
                    ForEach(Array(selected.stages.enumerated()), id: \.offset) { index, g in
                        GroupBox(L("Stage \(index + 1)")) {
                            HStack(alignment: .top, spacing: 20) {
                                GearLayoutPreview(stage: g, planets: solved.planetCount).frame(width: 230, height: 210)
                                VStack(alignment: .leading, spacing: 8) {
                                    Text(String(format: "i = %.5f · a₀ = %.3f mm", g.ratio, g.centerMM)).font(.headline)
                                    Text(String(format: L("Pitch diameters: %.3f / %.3f mm"), g.d1MM, g.d2MM))
                                    if let d = g.d3MM { Text(String(format: L("Planet 2 pitch diameter: %.3f mm"), d)) }
                                    if let d = g.ringDiameterMM { Text(String(format: L("Ring pitch diameter: %.3f mm"), d)) }
                                    if let gap = g.planetClearanceMM { Text(String(format: L("Clearance between neighbouring planet tip circles: %.3f mm"), gap)) }
                                    if !g.warnings.isEmpty {
                                        Text(g.warnings).font(.caption).foregroundStyle(.orange)
                                    }
                                    if index < strength.count {
                                        strengthTable(strength[index], load: solved.loadOrStandard)
                                    }
                                    Text(L("Pitch-circle sketch · no tooth profile")).font(.caption).foregroundStyle(.secondary)
                                }.padding(8)
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
            } else if !running { ContentUnavailableView(L("No variants yet"), systemImage: "gearshape.2", description: Text(L("Calculate combinations in Setup."))) }
        }
    }

    private func candidateTable(_ candidates: [GearTrainCandidate], settings: GearSizingSettings) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                sortHeader(L("Teeth per stage"), column: .teeth).frame(width: 275, alignment: .leading)
                sortHeader(L("Overall i (signed)"), column: .ratio).frame(width: 230, alignment: .leading)
                sortHeader(L("Deviation"), column: .deviation).frame(width: 180, alignment: .leading)
                sortHeader(L("Centre distances [mm]"), column: .centerDistance).frame(width: 240, alignment: .leading)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10).padding(.vertical, 7).background(Color.primary.opacity(0.045))
            Divider()
            ScrollView {
                LazyVStack(spacing: 1) {
                    ForEach(sortedCandidates(candidates, settings: settings)) { candidate in
                        Button { selection = candidate.id } label: {
                            HStack(spacing: 0) {
                                Text(candidate.stages.map { toothText($0, kind: settings.kind) }.joined(separator: " → ")).frame(width: 275, alignment: .leading)
                                Text(String(format: "%.5f", candidate.ratio)).monospacedDigit().frame(width: 230, alignment: .leading)
                                Text(String(format: "%.3f %%", ratioDeviation(candidate, settings: settings))).monospacedDigit().frame(width: 180, alignment: .leading)
                                Text(candidate.stages.map { String(format: "%.2f", $0.centerMM) }.joined(separator: " / ")).monospacedDigit().frame(width: 240, alignment: .leading)
                                Spacer(minLength: 0)
                            }
                            .font(.callout).padding(.horizontal, 10).padding(.vertical, 5)
                            .background(RoundedRectangle(cornerRadius: 6).fill(selection == candidate.id ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.025)))
                        }
                        .buttonStyle(.plain)
                    }
                }.padding(5)
            }
        }
        .frame(height: 260)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.02)))
    }

    private func sortHeader(_ title: String, column: GearResultSortColumn) -> some View {
        Button { toggleSort(column) } label: {
            HStack(spacing: 4) {
                Text(title).lineLimit(1)
                if sortColumn == column { Image(systemName: isAscending ? "arrow.up" : "arrow.down").font(.caption2.weight(.bold)) }
            }
            .font(.caption.weight(.semibold)).foregroundStyle(.primary).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(L("Click to sort"))
    }

    private func toggleSort(_ column: GearResultSortColumn) {
        if sortColumn == column { isAscending.toggle() } else { sortColumn = column; isAscending = true }
    }

    private func ratioDeviation(_ candidate: GearTrainCandidate, settings: GearSizingSettings) -> Double {
        abs(abs(candidate.ratio) / settings.targetRatio - 1) * 100
    }

    private func sortedCandidates(_ candidates: [GearTrainCandidate], settings: GearSizingSettings) -> [GearTrainCandidate] {
        candidates.sorted { lhs, rhs in
            let ordered: Bool
            switch sortColumn {
            case .teeth:
                ordered = lhs.stages.map { toothText($0, kind: settings.kind) }.joined(separator: " ") < rhs.stages.map { toothText($0, kind: settings.kind) }.joined(separator: " ")
            case .ratio:
                ordered = lhs.ratio < rhs.ratio
            case .deviation:
                let left = ratioDeviation(lhs, settings: settings), right = ratioDeviation(rhs, settings: settings)
                ordered = left == right ? lhs.largestDiameterMM < rhs.largestDiameterMM : left < right
            case .centerDistance:
                ordered = lhs.stages.map(\.centerMM).reduce(0, +) < rhs.stages.map(\.centerMM).reduce(0, +)
            }
            let reverse: Bool
            switch sortColumn {
            case .teeth:
                reverse = rhs.stages.map { toothText($0, kind: settings.kind) }.joined(separator: " ") < lhs.stages.map { toothText($0, kind: settings.kind) }.joined(separator: " ")
            case .ratio:
                reverse = rhs.ratio < lhs.ratio
            case .deviation:
                let left = ratioDeviation(lhs, settings: settings), right = ratioDeviation(rhs, settings: settings)
                reverse = left == right ? rhs.largestDiameterMM < lhs.largestDiameterMM : right < left
            case .centerDistance:
                reverse = rhs.stages.map(\.centerMM).reduce(0, +) < lhs.stages.map(\.centerMM).reduce(0, +)
            }
            if ordered == reverse { return lhs.id < rhs.id }
            return isAscending ? ordered : reverse
        }
    }

    private enum GearMaterialChoice: Hashable { case standard(GearMaterial), library(UUID) }

    private var libraryMaterials: [GearLibraryMaterial] {
        let all = model.availableMaterials.compactMap(GearLibraryMaterial.init)
        // The saved choice stays selectable after its material is gone.
        guard let used = inputs.loadOrStandard.libraryMaterial, !all.contains(where: { $0.id == used.id }) else { return all }
        return all + [used]
    }

    private var gearMaterial: Binding<GearMaterialChoice> {
        Binding(
            get: { inputs.loadOrStandard.libraryMaterial.map { .library($0.id) } ?? .standard(inputs.loadOrStandard.material) },
            set: { choice in
                var load = inputs.loadOrStandard
                switch choice {
                case .standard(let material): load.material = material; load.libraryMaterial = nil
                case .library(let id): load.libraryMaterial = libraryMaterials.first { $0.id == id }
                }
                inputs.load = load
            }
        )
    }

    private func loadBinding<Value>(_ path: WritableKeyPath<GearLoadSettings, Value>) -> Binding<Value> {
        Binding(
            get: { inputs.loadOrStandard[keyPath: path] },
            set: { value in
                var load = inputs.loadOrStandard
                load[keyPath: path] = value
                inputs.load = load
            }
        )
    }

    private func strengthTable(_ stage: GearLoadCapacity.Stage, load: GearLoadSettings) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 3) {
            GridRow {
                ForEach([L("Mesh"), "Ft [N]", "εα", "σF [MPa]", "S_F", "σH [MPa]", "S_H"], id: \.self) {
                    Text($0).font(.caption.weight(.semibold))
                }
            }
            ForEach(Array(stage.meshes.enumerated()), id: \.offset) { _, mesh in
                GridRow {
                    Text(mesh.title)
                    Text(String(format: "%.0f", mesh.tangentialForceN))
                    Text(String(format: "%.2f", mesh.contactRatio))
                        .foregroundStyle(mesh.contactRatio < 1.2 ? Color.orange : Color.primary)
                    Text(String(format: "%.0f", mesh.bendingStressMPa))
                    safetyText(mesh.bendingSafety, minimum: load.minimumBendingSafety)
                    Text(String(format: "%.0f", mesh.contactStressMPa))
                    safetyText(mesh.contactSafety, minimum: load.minimumContactSafety)
                }
                .font(.caption.monospacedDigit())
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("Strength check"))
    }

    private func safetyText(_ value: Double, minimum: Double) -> some View {
        let ok = value >= minimum
        return Label(String(format: "%.2f", value), systemImage: ok ? "checkmark.circle" : "exclamationmark.triangle")
            .foregroundStyle(ok ? Color.green : Color.red)
            .accessibilityLabel(ok ? L("\(String(format: "%.2f", value)), sufficient") : L("\(String(format: "%.2f", value)), below the required \(String(format: "%.2f", minimum))"))
    }

    private func field(_ label: String, value: Binding<Double>) -> some View {
        LabeledContent(label) { TextField(label, value: value, format: .number).labelsHidden().frame(width: 110) }
    }

    private func toothText(_ stage: GearStageCandidate, kind: GearTrainKind) -> String {
        if kind == .fsCompoundFixedCarrier {
            return "S \(stage.z1) / P₁ \(stage.z2) / P₂ \(stage.z3 ?? 0) / R \(stage.ring ?? 0)"
        }
        return "\(stage.z1) / \(stage.z2)" + (stage.ring.map { " / \($0)" } ?? "")
    }

    private func resultLegend(for kind: GearTrainKind) -> String {
        switch kind {
        case .planetary: return L("Teeth: sun / planet / ring. a₀ = sun–planet; negative i reverses rotation.")
        case .fsCompoundFixedCarrier: return L("Teeth: sun / planet 1 / rigidly coupled planet 2 / ring. Input, output and fixed member follow the selected settings; negative i reverses rotation.")
        case .cylindrical: return L("Teeth: pinion / gear. Each external-mesh stage reverses rotation.")
        }
    }



    private func run() {
        guard !running else { return }
        let snapshot = inputs
        if let error = GearSizing.validationError(snapshot) { status = error; return }
        running = true; page = .results
        work = Task { @MainActor in
            let task = Task.detached(priority: .userInitiated) { GearSizing.search(snapshot) }
            let value = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
            running = false
            guard !Task.isCancelled else { return }
            result = value; solved = snapshot; selection = value.candidates.first?.id
        }
    }

    private func export() {
        guard let result, let solved else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = "\(model.project.name)-gear-variants.csv"
        panel.directoryURL = model.exportsDirectoryURL(for: .gears)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try GearSizing.csv(result.candidates, settings: solved).write(to: url, atomically: true, encoding: .utf8); status = L("CSV exported: \(url.path)") }
        catch { status = error.localizedDescription }
    }
}

private struct GearLayoutPreview: View {
    var stage: GearStageCandidate
    var planets: Int
    var body: some View {
        Canvas { context, size in
            let extent = stage.ringDiameterMM ?? (stage.d1MM + stage.d2MM)
            let scale = min(size.width, size.height) * 0.85 / max(extent, 1)
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            func circle(_ c: CGPoint, _ diameter: Double, _ color: Color) {
                let d = diameter * scale
                let p = Path(ellipseIn: CGRect(x: c.x - d / 2, y: c.y - d / 2, width: d, height: d))
                context.fill(p, with: .color(color.opacity(0.1)))
                context.stroke(p, with: .color(color), lineWidth: 2)
            }
            if let ring = stage.ringDiameterMM {
                circle(center, ring, .secondary)
                circle(center, stage.d1MM, .orange)
                for p in 0..<planets {
                    let angle = Double(p) * 2 * .pi / Double(planets)
                    circle(CGPoint(x: center.x + cos(angle) * stage.centerMM * scale, y: center.y + sin(angle) * stage.centerMM * scale), stage.d2MM, .teal)
                    if let compound = stage.d3MM {
                        circle(CGPoint(x: center.x + cos(angle) * stage.centerMM * scale, y: center.y + sin(angle) * stage.centerMM * scale), compound, .purple)
                    }
                }
            } else {
                circle(CGPoint(x: center.x - stage.d2MM * scale / 2, y: center.y), stage.d1MM, .orange)
                circle(CGPoint(x: center.x + stage.d1MM * scale / 2, y: center.y), stage.d2MM, .teal)
            }
        }.background(.secondary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
        .accessibilityElement()
        .accessibilityLabel(stage.ring != nil
            ? L("Pitch-circle sketch: sun \(stage.z1), \(planets) planets \(stage.z2), ring \(stage.ring ?? 0) teeth")
            : L("Pitch-circle sketch: pinion \(stage.z1), gear \(stage.z2) teeth"))
    }
}
