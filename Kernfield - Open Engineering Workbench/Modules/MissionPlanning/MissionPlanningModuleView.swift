//
//  MissionPlanningModuleView.swift
//  Kernfield - Open Engineering Workbench
//
//  UI for `MissionPlanning`: plans, stages, own engines and launch sites,
//  target orbit and the Δv budget. Edits stay in local state and are written
//  to `WorkbenchModel.missionPlanningSettings` + autosaved (same pattern as
//  the gear module), so the analysis is recomputed on every change.
//

import SwiftUI

struct MissionPlanningModuleView: View {
    @Environment(WorkbenchModel.self) private var model
    @AppStorage(KernfieldLanguage.defaultsKey) private var language = KernfieldLanguage.german
    /// Local copy: `TextField(value:)` bound straight into the environment
    /// model can lose an in-progress edit when the model republishes.
    @State private var settings = MissionPlanningSettings.standard
    @State private var loaded = false
    @State private var autosave: Task<Void, Never>?
    @State private var status = ""
    @State private var newSiteName = ""
    @State private var newSiteLatitude = 0.0
    @State private var newSiteLongitude = 0.0
    @State private var newSiteAltitude = 0.0

    /// Localized issue messages. Maps English message literals from the model to localized strings.
    private func localizedMessage(_ message: String) -> String {
        // Body and site validation
        if message.contains("Unknown celestial body") {
            return L("Unknown celestial body")
        }
        if message.contains("Unknown launch site") {
            return L("Unknown launch site")
        }
        if message.contains("not on body") {
            return L("Launch site is not on the selected celestial body")
        }
        if message.contains("Mission needs at least one stage") {
            return L("Mission needs at least one stage")
        }
        if message.contains("More than") && message.contains("stages are not supported") {
            return L("More than \(MissionPlanning.maxStages) stages are not supported")
        }
        if message.contains("Payload mass must not be negative") {
            return L("Payload mass must not be negative")
        }
        if message.contains("Launch azimuth must be within") {
            return L("Launch azimuth must be within 0…360°")
        }
        if message.contains("Pitch-over time must not be negative") {
            return L("Pitch-over time must not be negative")
        }
        if message.contains("Launch site latitude must be within") {
            return L("Launch site latitude must be within ±90°")
        }
        // Stage validation
        if message.contains("propellant mass must be positive") {
            return L("Propellant mass must be positive")
        }
        if message.contains("dry mass must be positive") {
            return L("Dry mass must be positive")
        }
        if message.contains("needs at least one engine") {
            return L("Needs at least one engine")
        }
        if message.contains("reference area must not be negative") {
            return L("Reference area must not be negative")
        }
        if message.contains("drag coefficient must not be negative") {
            return L("Drag coefficient must not be negative")
        }
        if message.contains("burn time must be positive") {
            return L("Burn time must be positive")
        }
        if message.contains("needs positive thrust") {
            return L("Engine needs positive thrust (vacuum and sea level)")
        }
        if message.contains("needs positive Isp") {
            return L("Engine needs positive Isp (vacuum and sea level)")
        }
        if message.contains("engine dry mass must be positive") {
            return L("Engine dry mass must be positive")
        }
        if message.contains("engine minimum throttle must be within") {
            return L("Engine minimum throttle must be within 0…1")
        }
        if message.contains("structural mass ratio") {
            return L("Structural mass ratio is below 8% — check tank/structure mass")
        }
        // Target validation
        if message.contains("Unknown target body") {
            return L("Unknown target body")
        }
        if message.contains("Target periapsis altitude must not be negative") {
            return L("Target periapsis altitude must not be negative")
        }
        if message.contains("Target apoapsis must not be below the periapsis") {
            return L("Target apoapsis must not be below the periapsis")
        }
        if message.contains("inside the atmosphere") {
            return L("Target periapsis is inside the atmosphere — the orbit will decay")
        }
        if message.contains("Parking orbit altitude must not be negative") {
            return L("Parking orbit altitude must not be negative")
        }
        if message.contains("C3 is below the escape limit") {
            return L("C3 is below the escape limit of the parking orbit")
        }
        // Analysis
        if message.contains("exceeds available") {
            return L("Required Δv exceeds available Δv")
        }
        return message
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(L("Mission Planning"))
                        .font(.largeTitle.weight(.semibold))
                        .accessibilityIdentifier("mission.module.title")
                        .accessibilityAddTraits(.isHeader)
                    Text(L("Ideal Δv budget: stages, launch site and target orbit. Engineering estimate, no trajectory simulation."))
                        .foregroundStyle(.secondary)
                }
                planBar
                if let index = settings.clampedActiveIndex {
                    let plan = Binding(get: { settings.plans[index] }, set: { settings.plans[index] = $0 })
                    launchBox(plan)
                    targetBox(plan)
                    vehicleBox(plan)
                    resultsBox(settings.analyze(settings.plans[index]))
                } else {
                    Text(L("No mission plan in this project. Add one to start."))
                        .foregroundStyle(.secondary)
                }
                if !status.isEmpty {
                    Text(status).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                        .accessibilityIdentifier("mission.status")
                }
            }
            .padding(20)
            .frame(maxWidth: 980, alignment: .leading)
        }
        .accessibilityIdentifier("mission.module.root")
        .onAppear {
            settings = model.missionPlanningSettings
            loaded = true
        }
        .onChange(of: model.missionPlanningSettings) { _, external in
            // Project switched or reloaded underneath the view.
            if external != settings { settings = external }
        }
        .onChange(of: settings) { _, updated in
            guard loaded, updated != model.missionPlanningSettings else { return }
            model.missionPlanningSettings = updated
            autosave?.cancel()
            autosave = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled, model.projectBundleURL != nil else { return }
                do { try model.saveProject() } catch { status = L("Saving failed: \(error.localizedDescription)") }
            }
        }
        .onDisappear { autosave?.cancel() }
    }

    // MARK: Plans

    private var planBar: some View {
        HStack(spacing: 10) {
            Picker(L("Plan"), selection: Binding(
                get: { settings.clampedActiveIndex ?? 0 },
                set: { settings.activePlanIndex = $0 })) {
                ForEach(Array(settings.plans.enumerated()), id: \.offset) { index, plan in
                    Text(verbatim: plan.name.isEmpty ? "—" : plan.name).tag(index)
                }
            }
            .frame(maxWidth: 320)
            .disabled(settings.plans.isEmpty)
            .accessibilityIdentifier("mission.plan.picker")
            Button(L("Duplicate")) {
                guard var copy = settings.activePlan else { return }
                copy.name += " " + L("copy")
                settings.addPlan(copy)
            }
            .disabled(settings.activePlan == nil)
            .accessibilityIdentifier("mission.plan.duplicate")
            Button(L("Add Example Plan")) { settings.addPlan(.twoStageLEOExample) }
                .accessibilityIdentifier("mission.plan.addExample")
            Button(L("Delete Plan"), role: .destructive) { settings.removeActivePlan() }
                .disabled(settings.activePlan == nil)
                .accessibilityIdentifier("mission.plan.delete")
            Spacer()
        }
    }

    // MARK: Launch

    private func launchBox(_ plan: Binding<MissionPlan>) -> some View {
        GroupBox(L("Mission & launch site")) {
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                GridRow {
                    Text(L("Name"))
                    TextField(L("Name"), text: plan.name).frame(maxWidth: 320)
                }
                GridRow {
                    Text(L("Body"))
                    Picker(L("Body"), selection: Binding(
                        get: { plan.wrappedValue.bodyId },
                        set: { id in
                            plan.wrappedValue.bodyId = id
                            plan.wrappedValue.target.bodyId = id
                            if settings.site(id: plan.wrappedValue.launchSiteId)?.bodyId != id,
                               let first = settings.allSites.first(where: { $0.bodyId == id }) {
                                plan.wrappedValue.launchSiteId = first.id
                            }
                        })) {
                        ForEach(CelestialBody.all) { body in Text(verbatim: body.name).tag(body.id) }
                    }
                    .labelsHidden().frame(maxWidth: 220)
                }
                GridRow {
                    Text(L("Launch site"))
                    Picker(L("Launch site"), selection: plan.launchSiteId) {
                        ForEach(settings.allSites.filter { $0.bodyId == plan.wrappedValue.bodyId }) { site in
                            Text(verbatim: site.name).tag(site.id)
                        }
                        if settings.site(id: plan.wrappedValue.launchSiteId) == nil {
                            Text(L("Unknown site")).tag(plan.wrappedValue.launchSiteId)
                        }
                    }
                    .labelsHidden().frame(maxWidth: 320)
                }
                if let site = settings.site(id: plan.wrappedValue.launchSiteId) {
                    GridRow {
                        Text("")
                        Text(verbatim: String(format: "%.4f°, %.4f°, %.0f m", site.latitudeDegrees, site.longitudeDegrees, site.altitudeMetres))
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
                numberRow(L("Launch azimuth"), plan.launchAzimuthDegrees, unit: "°")
                numberRow(L("Vertical ascent before pitch-over"), plan.pitchOverSeconds, unit: "s")
            }
            Divider().padding(.vertical, 4)
            Text(L("Own launch site")).font(.subheadline.weight(.semibold))
            HStack(spacing: 8) {
                TextField(L("Name"), text: $newSiteName).frame(width: 180)
                labeledNumber(L("Latitude"), $newSiteLatitude, unit: "°")
                labeledNumber(L("Longitude"), $newSiteLongitude, unit: "°")
                labeledNumber(L("Altitude"), $newSiteAltitude, unit: "m")
                Button(L("Add Site")) {
                    let site = settings.addCustomSite(
                        name: newSiteName.trimmingCharacters(in: .whitespaces),
                        bodyId: plan.wrappedValue.bodyId,
                        latitudeDegrees: newSiteLatitude, longitudeDegrees: newSiteLongitude,
                        altitudeMetres: newSiteAltitude)
                    plan.wrappedValue.launchSiteId = site.id
                    newSiteName = ""
                }
                .disabled(newSiteName.trimmingCharacters(in: .whitespaces).isEmpty || abs(newSiteLatitude) > 90 || abs(newSiteLongitude) > 180)
            }
        }
    }

    // MARK: Target

    private func targetBox(_ plan: Binding<MissionPlan>) -> some View {
        GroupBox(L("Target orbit")) {
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                GridRow {
                    Text(L("Orbit type"))
                    Picker(L("Orbit type"), selection: plan.target.kind) {
                        Text(L("Circular")).tag(OrbitTargetKind.circular)
                        Text(L("Elliptical")).tag(OrbitTargetKind.elliptical)
                        Text(L("Departure (C3)")).tag(OrbitTargetKind.interplanetary)
                    }
                    .pickerStyle(.segmented).labelsHidden().frame(maxWidth: 380)
                }
                switch plan.wrappedValue.target.kind {
                case .circular:
                    numberRow(L("Altitude"), kilo(plan.target.periapsisAltitudeMetres), unit: "km")
                case .elliptical:
                    numberRow(L("Periapsis altitude"), kilo(plan.target.periapsisAltitudeMetres), unit: "km")
                    numberRow(L("Apoapsis altitude"), kilo(plan.target.apoapsisAltitudeMetres), unit: "km")
                case .interplanetary:
                    numberRow(L("Parking orbit altitude"), kilo(plan.target.parkingOrbitAltitudeMetres), unit: "km")
                    numberRow(L("C3"), mega(plan.target.c3Metres2PerS2), unit: "km²/s²")
                    GridRow {
                        Text(L("Destination"))
                        Picker(L("Destination"), selection: Binding(
                            get: { plan.wrappedValue.target.targetBodyId ?? "" },
                            set: { plan.wrappedValue.target.targetBodyId = $0.isEmpty ? nil : $0 })) {
                            Text(verbatim: "—").tag("")
                            ForEach(CelestialBody.all.filter { $0.id != plan.wrappedValue.bodyId }) { body in
                                Text(verbatim: body.name).tag(body.id)
                            }
                        }
                        .labelsHidden().frame(maxWidth: 220)
                    }
                }
            }
        }
    }

    // MARK: Vehicle

    private func vehicleBox(_ plan: Binding<MissionPlan>) -> some View {
        GroupBox(L("Vehicle")) {
            VStack(alignment: .leading, spacing: 10) {
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                    numberRow(L("Payload"), plan.payloadMassKg, unit: "kg")
                }
                Text(L("Stages, bottom stage first. The first stage uses sea-level thrust and Isp, upper stages vacuum values."))
                    .font(.caption).foregroundStyle(.secondary)
                ForEach(plan.wrappedValue.stages.indices, id: \.self) { index in
                    stageEditor(plan, index: index)
                }
                HStack {
                    Button(L("Add Stage")) {
                        let n = plan.wrappedValue.stages.count + 1
                        plan.wrappedValue.stages.append(MissionStage(
                            id: UUID().uuidString, name: L("Stage \(n)"), engine: .merlin1D, engineCount: 1,
                            propellantMassKg: 20_000, dryMassKg: 2_500,
                            referenceAreaM2: 10, dragCoefficient: 0.3, burnTimeSeconds: nil))
                    }
                    .disabled(plan.wrappedValue.stages.count >= MissionPlanning.maxStages)
                    Spacer()
                }
            }
        }
    }

    private func stageEditor(_ plan: Binding<MissionPlan>, index: Int) -> some View {
        let stage = Binding(get: { plan.wrappedValue.stages[index] },
                            set: { plan.wrappedValue.stages[index] = $0 })
        let count = plan.wrappedValue.stages.count
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(L("Stage \(index + 1)")).font(.subheadline.weight(.semibold))
                TextField(L("Name"), text: stage.name).frame(maxWidth: 220)
                Spacer()
                Button { plan.wrappedValue.stages.swapAt(index, index - 1) } label: { Image(systemName: "chevron.up") }
                    .disabled(index == 0).help(L("Move stage down the stack")).accessibilityLabel(L("Move stage down the stack"))
                Button { plan.wrappedValue.stages.swapAt(index, index + 1) } label: { Image(systemName: "chevron.down") }
                    .disabled(index + 1 >= count).help(L("Move stage up the stack")).accessibilityLabel(L("Move stage up the stack"))
                Button(role: .destructive) { plan.wrappedValue.stages.remove(at: index) } label: { Image(systemName: "trash") }
                    .help(L("Remove stage")).accessibilityLabel(L("Remove stage"))
            }
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                GridRow {
                    Text(L("Engine"))
                    HStack {
                        Picker(L("Engine"), selection: Binding(
                            get: { stage.wrappedValue.engine.id },
                            set: { id in if let engine = settings.engine(id: id) { stage.wrappedValue.engine = engine } })) {
                            ForEach(settings.allEngines) { engine in Text(verbatim: engine.name).tag(engine.id) }
                            if settings.engine(id: stage.wrappedValue.engine.id) == nil {
                                Text(verbatim: stage.wrappedValue.engine.name).tag(stage.wrappedValue.engine.id)
                            }
                        }
                        .labelsHidden().frame(maxWidth: 220)
                        Stepper(value: stage.engineCount, in: 1...64) {
                            Text(verbatim: "× \(stage.wrappedValue.engineCount)").monospacedDigit()
                        }
                        if let performance = model.rocketPerformance {
                            Button(L("From Rocket")) {
                                let name = L("Rocket Engine")
                                let thrustVac = performance.thrustNewtons
                                let thrustSL = performance.thrustNewtons // Approximation: use vacuum thrust for both
                                let ispVac = performance.ispVacuumSeconds
                                let ispSL = performance.ispSeaLevelSeconds
                                let dryMass = 0.0 // Will be set from performance or default
                                let engine = settings.addCustomEngine(
                                    copying: MissionEngine(
                                        id: "", name: name, propellant: "Custom",
                                        thrustVacuumNewtons: thrustVac,
                                        thrustSeaLevelNewtons: thrustSL,
                                        ispVacuumSeconds: ispVac,
                                        ispSeaLevelSeconds: ispSL,
                                        dryMassKg: dryMass, minThrottleFraction: 0.4
                                    ),
                                    name: name
                                )
                                stage.wrappedValue.engine = engine
                            }
                            .help(L("Create mission engine from current rocket performance data"))
                        }
                        Button(L("Save as Own Engine")) {
                            let engine = settings.addCustomEngine(copying: stage.wrappedValue.engine,
                                                                  name: stage.wrappedValue.engine.name + " " + L("(own)"))
                            stage.wrappedValue.engine = engine
                        }
                        .help(L("Stores the engine values below in this project's engine library."))
                    }
                }
                GridRow {
                    Text(L("Thrust sea level / vacuum"))
                    HStack {
                        numberField(kilo(stage.engine.thrustSeaLevelNewtons), width: 90, accessibilityLabel: L("Thrust sea level"))
                        Text(verbatim: "/")
                        numberField(kilo(stage.engine.thrustVacuumNewtons), width: 90, accessibilityLabel: L("Thrust vacuum"))
                        Text(verbatim: "kN").foregroundStyle(.secondary)
                    }
                }
                GridRow {
                    Text(L("Isp sea level / vacuum"))
                    HStack {
                        numberField(stage.engine.ispSeaLevelSeconds, width: 90, accessibilityLabel: L("Isp sea level"))
                        Text(verbatim: "/")
                        numberField(stage.engine.ispVacuumSeconds, width: 90, accessibilityLabel: L("Isp vacuum"))
                        Text(verbatim: "s").foregroundStyle(.secondary)
                    }
                }
                GridRow {
                    Text(L("Propellant / dry mass"))
                    HStack {
                        numberField(stage.propellantMassKg, width: 110, accessibilityLabel: L("Propellant mass"))
                        Text(verbatim: "/")
                        numberField(stage.dryMassKg, width: 110, accessibilityLabel: L("Dry mass"))
                        Text(verbatim: "kg").foregroundStyle(.secondary)
                    }
                }
                GridRow {
                    Text(L("Reference area / Cd"))
                    HStack {
                        numberField(stage.referenceAreaM2, width: 90, accessibilityLabel: L("Reference area"))
                        Text(verbatim: "m² /").foregroundStyle(.secondary)
                        numberField(stage.dragCoefficient, width: 70, accessibilityLabel: L("Drag coefficient"))
                    }
                }
            }
            if index + 1 < count { Divider() }
        }
    }

    // MARK: Results

    private func resultsBox(_ a: MissionAnalysis) -> some View {
        GroupBox(L("Δv budget")) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: a.isFeasible ? "checkmark.circle" : "xmark.octagon.fill")
                        .foregroundStyle(a.isFeasible ? .green : .red)
                        .accessibilityHidden(true)
                    Text(a.isFeasible ? L("Feasible with the ideal Δv model") : L("Not feasible"))
                        .font(.headline)
                        .accessibilityIdentifier("mission.result.feasibility")
                    Spacer()
                    Text(verbatim: L("Margin") + ": " + mps(a.marginMps))
                        .font(.headline.monospacedDigit())
                        .foregroundStyle(a.marginMps >= 0 ? Color.primary : Color.red)
                        .accessibilityIdentifier("mission.result.margin")
                }
                Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 4) {
                    resultRow(L("Orbital Δv after rotation assist"), mps(a.idealDeltaVMps))
                    resultRow(L("Rotation assist"), mps(a.rotationAssistMps))
                    resultRow(L("Gravity loss (vertical phase)"), mps(a.gravityLossMps))
                    resultRow(L("Drag loss (estimate)"), mps(a.dragLossMps))
                    resultRow(L("Required Δv"), mps(a.requiredDeltaVMps))
                    resultRow(L("Available Δv"), mps(a.availableDeltaVMps))
                }
                if !a.stages.isEmpty {
                    Divider()
                    Grid(alignment: .trailing, horizontalSpacing: 18, verticalSpacing: 4) {
                        GridRow {
                            Text(L("Stage")).gridColumnAlignment(.leading)
                            Text(verbatim: "m₀ [t]"); Text(verbatim: "m_f [t]"); Text(L("Burn [s]"))
                            Text(verbatim: "T/W₀"); Text(verbatim: "Δv [m/s]")
                        }
                        .font(.caption.weight(.semibold))
                        ForEach(a.stages, id: \.stageIndex) { s in
                            GridRow {
                                Text(verbatim: "\(s.stageIndex + 1)")
                                Text(verbatim: String(format: "%.1f", s.initialMassKg / 1000))
                                Text(verbatim: String(format: "%.1f", s.finalMassKg / 1000))
                                Text(verbatim: String(format: "%.0f", s.burnTimeSeconds))
                                Text(verbatim: s.initialMassKg > 0
                                     ? String(format: "%.2f", s.thrustNewtons / (s.initialMassKg * MissionConstants.g0)) : "—")
                                Text(verbatim: String(format: "%.0f", s.deltaVMps))
                            }
                            .font(.callout.monospacedDigit())
                        }
                    }
                }
                if !a.issues.isEmpty {
                    Divider()
                    ForEach(Array(a.issues.enumerated()), id: \.offset) { _, issue in
                        Label {
                            Text(localizedMessage(issue.message))
                        } icon: {
                            Image(systemName: issue.severity == .error ? "xmark.octagon.fill" : "exclamationmark.triangle.fill")
                                .foregroundStyle(issue.severity == .error ? .red : .orange)
                        }
                        .font(.callout)
                    }
                }
                Text(L("Tsiolkovsky per stage; gravity loss only during the vertical phase; drag with a constant characteristic dynamic pressure. See docs/MISSION_PLANNING.md."))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("mission.results")
    }

    // MARK: Helpers

    private func mps(_ v: Double) -> String {
        v.isFinite ? String(format: "%.0f m/s", v) : "—"
    }

    @ViewBuilder
    private func resultRow(_ title: String, _ value: String) -> some View {
        GridRow {
            Text(title)
            Text(verbatim: value).monospacedDigit().gridColumnAlignment(.trailing)
        }
    }

    @ViewBuilder
    private func numberRow(_ title: String, _ value: Binding<Double>, unit: String) -> some View {
        GridRow {
            Text(title)
            HStack {
                numberField(value, width: 120, accessibilityLabel: title)
                Text(verbatim: unit).foregroundStyle(.secondary)
            }
        }
    }

    private func labeledNumber(_ title: String, _ value: Binding<Double>, unit: String) -> some View {
        HStack(spacing: 4) {
            Text(title).foregroundStyle(.secondary)
            numberField(value, width: 80, accessibilityLabel: title)
            Text(verbatim: unit).foregroundStyle(.secondary)
        }
    }

    private func numberField(_ value: Binding<Double>, width: CGFloat, accessibilityLabel: String? = nil) -> some View {
        TextField("", value: value, format: .number.precision(.fractionLength(0...4)))
            .textFieldStyle(.roundedBorder)
            .multilineTextAlignment(.trailing)
            .monospacedDigit()
            .frame(width: width)
            .accessibilityLabel(accessibilityLabel ?? L("Value"))
    }

    /// Shows SI base values in kilo-units (m → km, N → kN).
    private func kilo(_ value: Binding<Double>) -> Binding<Double> {
        Binding(get: { value.wrappedValue / 1_000 }, set: { value.wrappedValue = $0 * 1_000 })
    }

    /// m²/s² → km²/s².
    private func mega(_ value: Binding<Double>) -> Binding<Double> {
        Binding(get: { value.wrappedValue / 1_000_000 }, set: { value.wrappedValue = $0 * 1_000_000 })
    }
}
