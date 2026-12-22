import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct FormulaStudentModuleView: View {
    @Environment(WorkbenchModel.self) private var model
    @State private var result: FormulaStudentSimulationResult?
    @State private var optimization: [FormulaStudentOptimizationPoint] = []
    @State private var multiEventOptimization: FormulaStudentMultiEventOptimization?
    @State private var slipRatioSweep: [FormulaStudentSlipRatioPoint] = []
    @State private var optimizationIsRunning = false
    @State private var multiEventOptimizationIsRunning = false
    @State private var slipRatioSweepIsRunning = false
    @State private var solvedSettings: FormulaStudentSettings?
    @State private var sweepSettings: FormulaStudentSettings?
    @State private var multiEventSweepSettings: FormulaStudentSettings?
    @State private var slipRatioSettings: FormulaStudentSettings?
    @State private var status = L("Enter vehicle data, then simulate an event or optimize one parameter.")
    @State private var trackName = L("Generated FSG-style course")
    @State private var torqueImage: NSImage?
    @State private var isShowingTorqueDigitizer = false
    @State private var autosaveTask: Task<Void, Never>?
    @State private var page: Page = .vehicle

    private enum Page: Int, CaseIterable, Identifiable, CaseWorkflowStep {
        case vehicle, simulation
        var id: Int { rawValue }
        var title: String { self == .vehicle ? L("Vehicle") : L("Simulations") }
        var stepIndex: Int { rawValue }
        var stepTitle: String { title }
        var stepSystemImage: String { self == .vehicle ? "car.side" : "chart.xyaxis.line" }
    }

    var body: some View {
        @Bindable var model = model
        CaseWorkflowScaffold(
            steps: Page.allCases,
            selection: $page,
            status: { CaseStepCheck.status(of: formulaChecks($0)) },
            footer: { step in
                let checks = formulaChecks(step)
                return CaseStepFooterState(canContinue: !checks.contains(where: { $0.state == .fail }),
                                           hint: checks.first(where: { $0.state == .fail })?.detail)
            },
            checks: { formulaChecks($0) },
            launchStep: .simulation,
            launchSummary: { formulaLaunchSummary },
            header: { header },
            preview: { height in
                CaseWorkflowPreviewPanel(title: L("Track preview"), systemImage: "point.topleft.down.curvedto.point.bottomright.up",
                                         storageKey: "formula-case-preview") {
                    Text(model.formulaStudentSettings.event.title)
                        .font(.caption).foregroundStyle(.secondary)
                } content: {
                    formulaPreview(height: min(max(height * 0.32, 170), 320))
                }
            },
            content: { step in
                VStack(alignment: .leading, spacing: 16) {
                    if step == .vehicle {
                        inputColumn(model: model).frame(maxWidth: 700, alignment: .topLeading)
                            .caseInputAnchor("vehicle")
                    } else if isSimple {
                        VStack(alignment: .leading, spacing: 16) {
                            CaseSimpleModeNote { model.experienceSettings.level = .advanced }
                            CaseChoiceGrid(
                                title: L("Which event?"),
                                options: FormulaStudentEvent.simpleChoices,
                                selection: $model.formulaStudentSettings.event
                            )
                            resultsColumn(model: model)
                        }
                    } else {
                        GroupBox("Simulation setup") {
                            VStack(alignment: .leading, spacing: 12) {
                                eventSetup(model: model)
                                optimizationSetup(model: model)
                                slipRatioSweepSetup(model: model)
                            }
                        }
                        resultsColumn(model: model)
                    }
                    CaseStepChecklist(checks: formulaChecks(step))
                }
            }
        )
        .sheet(isPresented: $isShowingTorqueDigitizer) {
            if let torqueImage {
                TorqueGraphDigitizerSheet(image: torqueImage) { points in
                    model.formulaStudentSettings.updateSelectedTorqueCurve(points: points)
                    status = L("Applied \(points.count) torque points digitized from an image.")
                    result = nil
                    solvedSettings = nil
                }
            }
        }
        .onChange(of: model.formulaStudentSettings) { _, _ in
            scheduleSettingsAutosave(model: model)
        }
        .onAppear {
            model.formulaStudentSettings.ensureTorqueCurveLibrary()
        }
    }

    private func formulaChecks(_ step: Page) -> [CaseStepCheck] {
        let settings = model.formulaStudentSettings
        // Not run yet is pending (neutral), never a warning.
        if step == .simulation && result == nil { return [] }
        let valid = settings.massKg.isFinite && settings.massKg > 0
        return [CaseStepCheck(id: "vehicle", title: L("Vehicle mass"),
                              detail: valid ? L("Vehicle mass is positive.") : L("Enter a positive vehicle mass."),
                              state: valid ? .pass : .fail, focus: "vehicle")]
    }

    /// Key facts shown in the launch summary above the simulations.
    private var formulaLaunchSummary: [CaseLaunchSummaryItem<Page>] {
        let settings = model.formulaStudentSettings
        func number(_ value: Double, _ unit: String) -> String {
            "\(value.formatted(.number.precision(.fractionLength(0...2)))) \(unit)"
        }
        return [
            CaseLaunchSummaryItem(id: "mass", title: L("Vehicle mass"), value: number(settings.massKg, "kg"),
                                  systemImage: "scalemass", step: .vehicle, anchor: "vehicle"),
            CaseLaunchSummaryItem(id: "power", title: L("Battery power"), value: number(settings.maxBatteryPowerKW, "kW"),
                                  systemImage: "bolt", step: .vehicle, anchor: "vehicle"),
            CaseLaunchSummaryItem(id: "aero", title: L("Drag · downforce (cdA · clA)"),
                                  value: "\(number(settings.cdA, "m²")) · \(number(settings.clA, "m²"))",
                                  systemImage: "wind", step: .vehicle, anchor: "vehicle"),
            CaseLaunchSummaryItem(id: "battery", title: L("Battery capacity"), value: number(settings.batteryCapacityKWh, "kWh"),
                                  systemImage: "battery.75percent", step: .vehicle, anchor: "vehicle")
        ]
    }

    @ViewBuilder
    private func formulaPreview(height: CGFloat) -> some View {
        if let result {
            FormulaStudentTrackMapView(result: result, settings: model.formulaStudentSettings)
                .frame(height: height)
        } else {
            Canvas { context, size in
                let bounds = CGRect(x: size.width * 0.18, y: size.height * 0.18,
                                    width: size.width * 0.64, height: size.height * 0.64)
                let event = model.formulaStudentSettings.event
                let path: Path
                switch event {
                case .acceleration:
                    var line = Path()
                    line.move(to: CGPoint(x: bounds.minX, y: bounds.midY))
                    line.addLine(to: CGPoint(x: bounds.maxX, y: bounds.midY))
                    path = line
                case .skidpad:
                    var loops = Path(ellipseIn: CGRect(x: bounds.minX, y: bounds.midY - bounds.height * 0.25,
                                                        width: bounds.width * 0.5, height: bounds.height * 0.5))
                    loops.addEllipse(in: CGRect(x: bounds.midX, y: bounds.midY - bounds.height * 0.25,
                                                width: bounds.width * 0.5, height: bounds.height * 0.5))
                    path = loops
                case .autocross, .endurance:
                    path = Path(ellipseIn: bounds)
                }
                context.stroke(path, with: .color(.teal), style: StrokeStyle(lineWidth: 4, lineCap: .round))
            }
                .frame(height: height)
            .background(Color.secondary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
            .accessibilityLabel(model.formulaStudentSettings.event.title)
        }
    }

    private func scheduleSettingsAutosave(model: WorkbenchModel) {
        autosaveTask?.cancel()
        autosaveTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(700))
            guard !Task.isCancelled, model.projectBundleURL != nil else { return }
            do {
                try model.saveProject()
                status = L("Formula Student settings saved to this project.")
            } catch {
                status = L("Autosave failed: \(error.localizedDescription)")
            }
        }
    }

    private var isSimple: Bool { model.experienceSettings.level.usesSimpleChoices }

    private func inputColumn(model: WorkbenchModel) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            if isSimple {
                simpleVehiclePage(model: model)
            } else {
                vehicleSetup(model: model)
                powertrainSetup(model: model)
                suspensionSetup(model: model)
            }
        }
    }

    private func simpleVehiclePage(model: WorkbenchModel) -> some View {
        @Bindable var model = model
        return VStack(alignment: .leading, spacing: 20) {
            CaseSimpleModeNote { model.experienceSettings.level = .advanced }
            CaseChoiceGrid(
                title: L("Which event?"),
                options: FormulaStudentEvent.simpleChoices,
                selection: $model.formulaStudentSettings.event
            )
            CaseChoiceGrid(
                title: L("Drive layout"),
                options: FormulaStudentDrive.simpleChoices,
                selection: $model.formulaStudentSettings.drive
            )
            GroupBox(L("Main vehicle numbers")) {
                VStack(spacing: 8) {
                    numberField(L("Mass incl. driver"), $model.formulaStudentSettings.massKg, "kg")
                    numberField(L("Battery power limit"), $model.formulaStudentSettings.maxBatteryPowerKW, "kW")
                    numberField(L("CdA"), $model.formulaStudentSettings.cdA, "m²")
                    numberField(L("Final drive ratio"), $model.formulaStudentSettings.gearRatio, ":1")
                    numberField(L("Tire friction μ"), $model.formulaStudentSettings.tireFriction, "")
                }
                .padding(.vertical, 4)
            }
            Text(L("Suspension, brakes, torque curves and VCU details stay at their saved values until you open all settings."))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func resultsColumn(model: WorkbenchModel) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            simulationResults(model: model)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Formula Student")
                .font(.largeTitle.weight(.semibold))
            Text("EV point-mass simulation for Acceleration, Skidpad, Autocross and Endurance")
                .font(.title3)
                .foregroundStyle(.secondary)
            Text("Engineering estimate · not a vehicle validation or competition prediction")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func eventSetup(model: WorkbenchModel) -> some View {
        @Bindable var model = model
        return GroupBox("Event and track") {
            VStack(alignment: .leading, spacing: 10) {
                Picker("Event", selection: $model.formulaStudentSettings.event) {
                    ForEach(FormulaStudentEvent.allCases) { event in Text(event.title).tag(event) }
                }
                .labelsHidden()
                .pickerStyle(.segmented)

                if model.formulaStudentSettings.event == .autocross || model.formulaStudentSettings.event == .endurance {
                    Picker("Built-in track", selection: $model.formulaStudentSettings.builtInTrack) {
                        ForEach(FormulaStudentBuiltInTrack.allCases) { track in
                            Text(track.title).tag(track)
                        }
                    }
                    .disabled(model.formulaStudentSettings.useCustomTrack)
                    Toggle("Use imported GPS track", isOn: $model.formulaStudentSettings.useCustomTrack)
                        .disabled(model.formulaStudentSettings.customTrack.count < 10)
                    HStack {
                        Button("Import GPX / CSV…", action: importTrack)
                        Text(trackName)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer()
                    }
                    Text(model.formulaStudentSettings.useCustomTrack
                         ? L("Track length: approximately \(trackLength.formatted(.number.precision(.fractionLength(0)))) m · GPS curvature is smoothed before simulation.")
                         : model.formulaStudentSettings.builtInTrack.detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if model.formulaStudentSettings.event == .acceleration {
                    Text("FSG 2026 layout: 75 m timed straight, minimum 3 m wide. The stop zone is outside this acceleration-time estimate.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("FSG 2026 geometry: inner Ø15.25 m, outer Ø21.25 m, 18.25 m circle-center spacing. Time reports the average timed circle.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 4)
        }
    }

    private func vehicleSetup(model: WorkbenchModel) -> some View {
        @Bindable var model = model
        return GroupBox("Vehicle and aero") {
            VStack(spacing: 8) {
                numberField(L("Mass incl. driver"), $model.formulaStudentSettings.massKg, "kg")
                numberField(L("CdA"), $model.formulaStudentSettings.cdA, "m²")
                numberField(L("ClA"), $model.formulaStudentSettings.clA, "m²")
                numberField(L("Battery capacity"), $model.formulaStudentSettings.batteryCapacityKWh, "kWh")
                if model.formulaStudentSettings.aeroTable != nil {
                    FormulaStudentAeroTableRow()
                }
                sliderField(L("Front aero balance"), value: $model.formulaStudentSettings.frontAeroBalance, range: 0.2...0.8, percent: true)
                numberField(L("Tire friction μ"), $model.formulaStudentSettings.tireFriction, "")
                numberField(L("Drive-slip target"), $model.formulaStudentSettings.allowedDriveSlipPercent, "%")
                    .disabled(!model.formulaStudentSettings.vcuControlsEnabled)
                numberField(L("Peak-grip drive slip"), $model.formulaStudentSettings.peakDriveSlipPercent, "%")
                    .disabled(!model.formulaStudentSettings.vcuControlsEnabled)
                Toggle("VCU controls (TV → TC → power)", isOn: $model.formulaStudentSettings.vcuControlsEnabled)
                Picker("Controller variant", selection: $model.formulaStudentSettings.controllerVariant) {
                    ForEach(FormulaStudentControllerVariant.allCases) { variant in
                        Text(variant.title).tag(variant)
                    }
                }
                .disabled(!model.formulaStudentSettings.vcuControlsEnabled)
                Text(model.formulaStudentSettings.vcuControlsEnabled
                     ? (model.formulaStudentSettings.controllerVariant == .ruleBasedLUT
                        ? "Rule-based: steering/speed TV table, then slip-target tire bound and battery power limit. Inner-wheel torque reduction is represented as a conservative total-force loss; individual wheel torque and regen clamps are not resolved."
                        : "Yaw MPC: MPC variant selected. The point-mass model follows the requested path and applies shared traction and power limits; without yaw-rate, sideslip and wheel states it cannot replay MPC or claim its torque-allocation benefit.")
                     : "Off: open-loop 100% torque. Over-grip ⇒ kinetic wheelspin until the request fits again.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("Slip means (wheel peripheral speed − ground speed) / ground speed. Here the TC target limits a static assumed tire curve; wheel inertia, slip transients and a measured tire map are absent. Calibrate μ and peak-grip slip from your tires before comparing setup changes.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)
        }
    }

    private func powertrainSetup(model: WorkbenchModel) -> some View {
        @Bindable var model = model
        let selectedEvent = model.formulaStudentSettings.event
        let mechanicalBrakesEnabled = model.formulaStudentSettings.mechanicalBrakesAreEnabled(for: selectedEvent)
        return GroupBox("Powertrain, wheels and brakes") {
            VStack(alignment: .leading, spacing: 9) {
                Picker("Drive", selection: $model.formulaStudentSettings.drive) {
                    ForEach(FormulaStudentDrive.allCases) { drive in Text(drive.title).tag(drive) }
                }
                numberField(L("Battery power limit"), $model.formulaStudentSettings.maxBatteryPowerKW, "kW")
                numberField(L("Maximum regen"), $model.formulaStudentSettings.maxRegenPowerKW, "kW")
                if model.formulaStudentSettings.event == .endurance {
                    numberField(L("Endurance battery limit"), $model.formulaStudentSettings.enduranceBatteryPowerLimitKW, "kW")
                    numberField(L("Endurance max regen"), $model.formulaStudentSettings.enduranceMaxRegenPowerKW, "kW")
                    numberField(L("Starting SOC"), $model.formulaStudentSettings.enduranceStartingSOCPercent, "%")
                    Text("In Endurance, regen ramps linearly from 0 kW at 100 % SOC to the full regen ceiling at ≤80 % SOC.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    numberField(L("Battery derate starts"), $model.formulaStudentSettings.enduranceBatteryTemperatureDerateStartC, "°C")
                    numberField(L("Battery temperature limit"), $model.formulaStudentSettings.enduranceBatteryTemperatureLimitC, "°C")
                    numberField(L("Starting battery temperature"), $model.formulaStudentSettings.startingBatteryTemperatureC, "°C")
                }
                if model.formulaStudentSettings.event == .autocross {
                    numberField(L("Starting motor temperature"), $model.formulaStudentSettings.startingMotorTemperatureC, "°C")
                    numberField(L("Motor derate starts"), $model.formulaStudentSettings.autocrossMotorDerateStartC, "°C")
                    numberField(L("Motor temperature limit"), $model.formulaStudentSettings.autocrossMotorTemperatureLimitC, "°C")
                }
                numberField(L("Wheel diameter"), $model.formulaStudentSettings.wheelDiameterInches, "in")
                numberField(L("Front wheel inertia / wheel"), $model.formulaStudentSettings.frontWheelInertiaKgM2, "kg·m²")
                numberField(L("Rear wheel inertia / wheel"), $model.formulaStudentSettings.rearWheelInertiaKgM2, "kg·m²")
                Text("Polar inertia of the complete rotating wheel assembly about its axle. Zero preserves older projects; enter measured values for inertia-aware times. Wheel mass remains part of vehicle mass.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                numberField(L("Front tire width"), $model.formulaStudentSettings.frontTireWidthInches, "in")
                numberField(L("Rear tire width"), $model.formulaStudentSettings.rearTireWidthInches, "in")
                numberField(L("Final drive ratio"), $model.formulaStudentSettings.gearRatio, ":1")
                numberField(L("Motor maximum speed"), $model.formulaStudentSettings.motorMaxRPM, "rpm")
                if let lastTorquePoint = model.formulaStudentSettings.torqueCurve.max(by: { $0.rpm < $1.rpm }),
                   lastTorquePoint.torqueNm <= 0,
                   lastTorquePoint.rpm < model.formulaStudentSettings.motorMaxRPM {
                    Text("Torque curve reaches 0 Nm at \(Int(lastTorquePoint.rpm)) rpm, before the entered \(Int(model.formulaStudentSettings.motorMaxRPM)) rpm limit. Higher ratios may spend part of the run coasting; extend the curve only if motor data supports it.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                numberField(L("Drivetrain efficiency"), $model.formulaStudentSettings.drivetrainEfficiency, "0–1")
                numberField(L("Wheelbase"), $model.formulaStudentSettings.wheelbaseMetres, "m")
                numberField(L("Track width"), $model.formulaStudentSettings.trackWidthMetres, "m")
                sliderField(L("Static front weight"), value: $model.formulaStudentSettings.frontWeightDistribution, range: 0.2...0.8, percent: true)
                numberField(L("CoG height"), $model.formulaStudentSettings.cgHeightMetres, "m")
                numberField(L("Unsprung mass / corner"), $model.formulaStudentSettings.unsprungMassPerCornerKg, "kg")
                sliderField(L("Mechanical brake balance · front"), value: $model.formulaStudentSettings.brakeBalanceFront, range: 0.2...0.8, percent: true)
                integerField(L("Front pistons / caliper"), $model.formulaStudentSettings.frontBrakePistonCount, "count")
                numberField(L("Front disc diameter"), $model.formulaStudentSettings.frontBrakeDiscDiameterMillimetres, "mm")
                integerField(L("Rear pistons / caliper"), $model.formulaStudentSettings.rearBrakePistonCount, "count")
                numberField(L("Rear disc diameter"), $model.formulaStudentSettings.rearBrakeDiscDiameterMillimetres, "mm")
                if selectedEvent == .autocross {
                    Toggle("Mechanical brakes in AutoX", isOn: $model.formulaStudentSettings.autocrossMechanicalBrakesEnabled)
                    Text("AutoX defaults to regen-only braking. The regen ceiling remains configurable above.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Toggle("Mechanical brakes enabled", isOn: $model.formulaStudentSettings.mechanicalBrakesEnabled)
                }
                Toggle("Blend mechanical brakes with regen", isOn: $model.formulaStudentSettings.blendMechanicalWithRegen)
                    .disabled(!mechanicalBrakesEnabled)
                numberField(L("Mechanical brake ceiling"), $model.formulaStudentSettings.mechanicalBrakeMaxDecelerationG, "g")
                    .disabled(!mechanicalBrakesEnabled)
                Text("When enabled, this ceiling limits mechanical braking (default estimate: 0.45 g). Disc and piston dimensions are stored, but are not yet converted into brake torque.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .disabled(!mechanicalBrakesEnabled)
            }
            .padding(.vertical, 4)
        }
    }

    private func suspensionSetup(model: WorkbenchModel) -> some View {
        @Bindable var model = model
        return GroupBox("Suspension · optional") {
            VStack(alignment: .leading, spacing: 8) {
                Toggle("Use spring rates in lateral load-transfer estimate", isOn: $model.formulaStudentSettings.suspensionEnabled)
                if model.formulaStudentSettings.suspensionEnabled {
                    numberField(L("Front spring rate"), $model.formulaStudentSettings.frontSpringRateNPerMM, "N/mm")
                    numberField(L("Rear spring rate"), $model.formulaStudentSettings.rearSpringRateNPerMM, "N/mm")
                }
                Text("Spring rates distribute approximate lateral load transfer front/rear. Motion ratios, anti-roll bars, damper curves and tire load sensitivity are simplified.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)
        }
    }

    private func optimizationSetup(model: WorkbenchModel) -> some View {
        @Bindable var model = model
        return GroupBox("Single-parameter optimization") {
            VStack(alignment: .leading, spacing: 9) {
                Picker("Parameter", selection: $model.formulaStudentSettings.optimizationParameter) {
                    ForEach(FormulaStudentOptimizedParameter.allCases) { Text($0.title).tag($0) }
                }
                HStack {
                    numberField(L("From"), $model.formulaStudentSettings.optimizationStart, model.formulaStudentSettings.optimizationParameter.unit)
                    numberField("To", $model.formulaStudentSettings.optimizationEnd, model.formulaStudentSettings.optimizationParameter.unit)
                }
                numberField(L("Samples"), sampleCountBinding(model: model), "")
                    .onChange(of: model.formulaStudentSettings.optimizationParameter) { _, newValue in
                        let current = model.formulaStudentSettings.value(for: newValue)
                        let range = suggestedRange(for: newValue, current: current)
                        model.formulaStudentSettings.optimizationStart = range.lowerBound
                        model.formulaStudentSettings.optimizationEnd = range.upperBound
                        optimization = []
                        sweepSettings = nil
                        multiEventOptimization = nil
                        multiEventSweepSettings = nil
                    }
                if model.formulaStudentSettings.optimizationParameter == .allowedDriveSlipPercent {
                    Text(model.formulaStudentSettings.vcuControlsEnabled
                         ? "Sweeps the TC slip target while keeping the assumed tire peak fixed. The result depends on that tire calibration."
                         : "VCU controls are OFF — the target slip is unused. Turn VCU on for a TC target sweep.")
                        .font(.caption)
                        .foregroundStyle(model.formulaStudentSettings.vcuControlsEnabled ? Color.secondary : Color.orange)
                    if model.formulaStudentSettings.event == .skidpad {
                        Text("Skidpad is a steady lateral-grip estimate; drive slip does not change its time in this model.")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
                HStack(spacing: 10) {
                    Button {
                        let settings = model.formulaStudentSettings
                        optimizationIsRunning = true
                        status = L("Sweeping \(settings.optimizationSamples) samples…")
                        Task { @MainActor in
                            let points = await Task.detached(priority: .userInitiated) {
                                FormulaStudentPointMassModel.optimize(settings: settings)
                            }.value
                            guard model.formulaStudentSettings == settings else {
                                optimizationIsRunning = false
                                status = L("Inputs changed during the sweep. Run optimization again for the current settings.")
                                return
                            }
                            optimization = points
                            sweepSettings = settings
                            optimizationIsRunning = false
                            if let best = bestSweepPoint(in: points) {
                                status = L("Best sample: \(settings.optimizationParameter.title) = \(best.parameterValue.formatted(.number.precision(.fractionLength(2)))) \(settings.optimizationParameter.unit), \(best.elapsedSeconds.formatted(.number.precision(.fractionLength(3)))) s.")
                            } else {
                                status = L("Could not optimize this range. Check the input limits.")
                            }
                        }
                    } label: {
                        Label(optimizationIsRunning ? "Optimizing…" : "Optimize current event", systemImage: "chart.xyaxis.line")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(optimizationIsRunning || multiEventOptimizationIsRunning)

                    Button {
                        let settings = model.formulaStudentSettings
                        multiEventOptimizationIsRunning = true
                        status = L("Sweeping all four events (\(settings.optimizationSamples) samples each)…")
                        Task { @MainActor in
                            let multi = await Task.detached(priority: .userInitiated) {
                                FormulaStudentPointMassModel.optimizeAllEvents(settings: settings)
                            }.value
                            guard model.formulaStudentSettings == settings else {
                                multiEventOptimizationIsRunning = false
                                status = L("Inputs changed during the multi-event sweep. Run it again for the current settings.")
                                return
                            }
                            multiEventOptimization = multi
                            multiEventSweepSettings = settings
                            // Keep the current-event curve in sync for the single-event plot.
                            if let current = multi.sweeps.first(where: { $0.event == settings.event }) {
                                optimization = current.points
                                sweepSettings = settings
                            }
                            multiEventOptimizationIsRunning = false
                            let summary = multi.sweeps.compactMap { sweep -> String? in
                                guard let best = sweep.best else { return nil }
                                return "\(sweep.event.shortTitle) \(best.parameterValue.formatted(.number.precision(.fractionLength(2)))) \(settings.optimizationParameter.unit)"
                            }.joined(separator: " · ")
                            status = summary.isEmpty
                                ? L("Multi-event sweep finished, but no feasible optima were found.")
                                : L("Optima: \(summary)")
                        }
                    } label: {
                        Label(
                            multiEventOptimizationIsRunning ? "All events…" : "Optimize all events",
                            systemImage: "square.stack.3d.up"
                        )
                    }
                    .disabled(optimizationIsRunning || multiEventOptimizationIsRunning)
                }
                if let best = bestSweepPoint(in: optimization), let sweepSettings {
                    Button("Apply best value (current event)") {
                        let applied = sweepSettings.setting(sweepSettings.optimizationParameter, to: best.parameterValue)
                        model.formulaStudentSettings = applied
                        result = best.result
                        solvedSettings = applied
                    }
                    .disabled(model.formulaStudentSettings != sweepSettings)
                }
            }
            .padding(.vertical, 4)
        }
    }

    private func simulationResults(model: WorkbenchModel) -> some View {
        @Bindable var model = model
        return VStack(alignment: .leading, spacing: 14) {
            GroupBox("Motor torque curve · per motor") {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Picker("Motor map", selection: selectedTorqueCurveBinding(model: model)) {
                            ForEach(model.formulaStudentSettings.torqueCurves) { curve in
                                Text(curve.name).tag(Optional(curve.id))
                            }
                        }
                        .frame(maxWidth: 260)
                        Button("New map", systemImage: "map") {
                            var settings = model.formulaStudentSettings
                            settings.ensureTorqueCurveLibrary()
                            let curve = FormulaStudentTorqueCurve(
                                name: L("Motor map \(settings.torqueCurves.count + 1)"),
                                points: settings.torqueCurve
                            )
                            settings.torqueCurves.append(curve)
                            settings.selectTorqueCurve(curve.id)
                            model.formulaStudentSettings = settings
                        }
                        Button(role: .destructive) {
                            var settings = model.formulaStudentSettings
                            settings.ensureTorqueCurveLibrary()
                            guard settings.torqueCurves.count > 1,
                                  let id = settings.selectedTorqueCurveID else { return }
                            settings.torqueCurves.removeAll { $0.id == id }
                            settings.selectTorqueCurve(settings.torqueCurves[0].id)
                            model.formulaStudentSettings = settings
                        } label: { Image(systemName: "minus.circle").accessibilityLabel(L("Remove torque curve")) }
                        .disabled(model.formulaStudentSettings.torqueCurves.count <= 1)
                    }
                    FormulaStudentTorqueCurvePlot(
                        curves: model.formulaStudentSettings.torqueCurves + model.formulaStudentSettings.motorLoadCollectives.map { $0.observedPositiveReferenceCurve() },
                        selectedID: model.formulaStudentSettings.selectedTorqueCurveID
                    )
                        .frame(height: 150)
                    Text("The selected map drives the simulation. Thin lines also show saved maps and, when loaded, each motor's observed positive-torque p99. An observed p99 is not a maximum capability curve.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack {
                        Text("RPM").frame(maxWidth: .infinity, alignment: .leading)
                        Text("Torque [Nm]").frame(maxWidth: .infinity, alignment: .leading)
                        Spacer().frame(width: 24)
                    }
                    .font(.caption.weight(.semibold))
                    ForEach(model.formulaStudentSettings.torqueCurve.map(\.id), id: \.self) { pointID in
                        HStack(spacing: 8) {
                            TextField("rpm", value: torquePointBinding(model: model, id: pointID, keyPath: \.rpm), format: .number.precision(.fractionLength(0)))
                            TextField("Nm", value: torquePointBinding(model: model, id: pointID, keyPath: \.torqueNm), format: .number.precision(.fractionLength(1)))
                            Button(role: .destructive) {
                                var points = model.formulaStudentSettings.torqueCurve
                                points.removeAll { $0.id == pointID }
                                model.formulaStudentSettings.updateSelectedTorqueCurve(points: points)
                            } label: { Image(systemName: "minus.circle").accessibilityLabel(L("Remove point")) }
                                .buttonStyle(.plain)
                                .frame(width: 24)
                                .disabled(model.formulaStudentSettings.torqueCurve.count <= 2)
                        }
                        .textFieldStyle(.roundedBorder)
                    }
                    HStack {
                        Button("Add point") {
                            let rpm = (model.formulaStudentSettings.torqueCurve.map(\.rpm).max() ?? 0) + 1_000
                            var points = model.formulaStudentSettings.torqueCurve
                            points.append(.init(rpm: rpm, torqueNm: 10))
                            model.formulaStudentSettings.updateSelectedTorqueCurve(points: points)
                        }
                        Button("Import torque-curve image…", action: importTorqueGraphImage)
                            .help("Choose a graph image, calibrate its axes and plot bounds, then trace the torque curve by color.")
                    }
                    HStack {
                        Button("Import four motor load collectives…", systemImage: "square.and.arrow.down.on.square") { importMotorLoadCollectives(model: model) }
                        if model.formulaStudentSettings.motorLoadCollectives.count == 4 {
                            Button("Remove load collectives", systemImage: "trash") {
                                model.formulaStudentSettings.motorLoadCollectives = []
                                result = nil
                                solvedSettings = nil
                            }
                        }
                    }
                    if model.formulaStudentSettings.motorLoadCollectives.count == 4 {
                        let highestRPMBin = model.formulaStudentSettings.motorLoadCollectives.flatMap(\.bins).filter { $0.count > 0 }.max { $0.rpmMax < $1.rpmMax }
                        ForEach(model.formulaStudentSettings.motorLoadCollectives, id: \.motor) { collective in
                            Text(String(format: L("%@: %.2f million samples · %.1f%% positive torque · %.1f%% negative torque"), collective.motor.uppercased(), Double(collective.totalValidSamples) / 1_000_000, 100 * Double(collective.positiveSampleCount) / Double(collective.totalValidSamples), 100 * Double(collective.regenerativeSampleCount) / Double(collective.totalValidSamples)))
                                .font(.caption.monospacedDigit())
                        }
                        Text("Observed operation only: the histograms validate the entered torque map but do not set motor limits or temperature derating. Comparison findings appear in simulation notes and PDF.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if let highestRPMBin, highestRPMBin.rpmMin >= model.formulaStudentSettings.motorMaxRPM {
                            Text(String(format: L("Counted samples occur in the %.0f–%.0f rpm bin; the configured limit is %.0f rpm. Check the limit and torque curve before trusting a gear-ratio sweep."), highestRPMBin.rpmMin, highestRPMBin.rpmMax, model.formulaStudentSettings.motorMaxRPM))
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                    }
                }
                .padding(.vertical, 4)
            }

            GroupBox("Simulation") {
                VStack(alignment: .leading, spacing: 10) {
                    Button {
                        let settings = model.formulaStudentSettings
                        result = FormulaStudentPointMassModel.simulate(settings: settings)
                        solvedSettings = settings
                        status = result?.notes.joined(separator: " ") ?? L("Simulation finished.")
                    } label: {
                        Label("Simulate \(model.formulaStudentSettings.event.title)", systemImage: "play.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    Text(status)
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    if let result {
                        HStack(spacing: 20) {
                            resultMetric(L("Time"), result.elapsedSeconds.isFinite ? String(format: "%.3f s", result.elapsedSeconds) : L("No solution"))
                            resultMetric(L("Peak speed"), String(format: "%.1f m/s", result.peakSpeedMetresPerSecond))
                            resultMetric(L("Energy"), String(format: L("%.3f kWh"), result.energyUsedKWh))
                        }
                        ForEach(result.notes, id: \.self) { note in
                            Text(note)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        if result.event == .skidpad {
                            Text("On Skidpad, the acceleration curve shows lateral acceleration; the other events show longitudinal acceleration.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        if result.event == .endurance {
                            Text("The speed trace shows one representative lap. The chart below shows all 22 lap times; current predictions repeat the representative lap because battery-temperature rise is not yet fed back into the speed calculation.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            FormulaStudentLapTimePlot(lapTimesSeconds: result.lapTimesSeconds)
                        }
                        FormulaStudentTimePlot(trace: result.trace)
                        FormulaStudentTrackMapView(
                            result: result,
                            settings: solvedSettings ?? model.formulaStudentSettings,
                            layout: (solvedSettings ?? model.formulaStudentSettings).useCustomTrack
                                ? nil
                                : FormulaStudentPointMassModel.builtInLayout(for: solvedSettings ?? model.formulaStudentSettings)
                        )
                        HStack {
                            Spacer()
                            Button {
                                exportReportPDF(settings: solvedSettings ?? model.formulaStudentSettings, result: result)
                            } label: {
                                Label("Export complete PDF report…", systemImage: "square.and.arrow.up")
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.large)
                            Spacer()
                        }
                        .padding(.top, 4)
                    }
                }
                .padding(.vertical, 4)
            }

            if !optimization.isEmpty {
                GroupBox("Optimization sweep · \(sweepSettings?.event.title ?? model.formulaStudentSettings.event.title)") {
                    VStack(alignment: .leading, spacing: 8) {
                        if let best = bestSweepPoint(in: optimization) {
                            Text("Minimum: \(best.parameterValue.formatted(.number.precision(.fractionLength(2)))) \(model.formulaStudentSettings.optimizationParameter.unit) → \(best.elapsedSeconds.formatted(.number.precision(.fractionLength(3)))) s")
                                .font(.headline)
                        }
                        let validTimes = optimization.map(\.elapsedSeconds).filter(\.isFinite)
                        if let fastest = validTimes.min(), let slowest = validTimes.max() {
                            let tip: String = {
                                if model.formulaStudentSettings.optimizationParameter == .gearRatio {
                                    if model.formulaStudentSettings.event == .acceleration {
                                        return L("Accel is often grip-limited only for the first metres, then battery-power-limited (gear-independent) until the RPM wall. Turn VCU controls off to see open-loop launch wheelspin; a shallow 10–15:1 sweep usually means mid-run power limit, not missing physics.")
                                    }
                                    return model.formulaStudentSettings.vcuControlsEnabled
                                        ? L("With VCU on, TC clips only while over-grip; afterward torque/power decide. A rising curve (low i fastest) is often RPM-limited on the right. Flat means still grip/power saturated.")
                                        : L("VCU off: open-loop launch wheelspin hurts high i; after grip is met, available wheel torque/power separates the ratios.")
                                }
                                if model.formulaStudentSettings.optimizationParameter == .allowedDriveSlipPercent {
                                    return model.formulaStudentSettings.vcuControlsEnabled
                                        ? L("The minimum is a TC setpoint for the assumed tire curve and power limit, not a measured optimum. Calibrate tire peak slip before using it for setup decisions.")
                                        : L("With VCU off the slip target is unused; enable VCU for a target sweep.")
                                }
                                return L("Nearly flat sections can result from a tire-grip or battery-power limit; individual times remain in the table.")
                            }()
                            Text(String(format: L("Spread across valid samples: %.1f ms (%.2f%%). %@"), (slowest - fastest) * 1_000, (slowest - fastest) / max(fastest, 0.001) * 100, tip))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Text("\(optimization.count) parameter values evaluated; every valid sample is marked below. Unsolved samples remain in the table.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        FormulaStudentMiniPlot(
                            title: model.formulaStudentSettings.optimizationParameter == .gearRatio ? L("\(sweepSettings?.event.shortTitle ?? model.formulaStudentSettings.event.shortTitle) time vs. final drive ratio i") : L("\(sweepSettings?.event.shortTitle ?? model.formulaStudentSettings.event.shortTitle) time vs. \(model.formulaStudentSettings.optimizationParameter.title)"),
                            xLabel: model.formulaStudentSettings.optimizationParameter == .gearRatio ? L("Final drive ratio i [\(model.formulaStudentSettings.optimizationParameter.unit)]") : "\(model.formulaStudentSettings.optimizationParameter.title) [\(model.formulaStudentSettings.optimizationParameter.unit)]",
                            yLabel: L("Time [s]"),
                            xPrecision: model.formulaStudentSettings.optimizationParameter == .gearRatio || model.formulaStudentSettings.optimizationParameter == .allowedDriveSlipPercent ? 2 : 1,
                            xRange: min(optimization.first?.parameterValue ?? 0, optimization.last?.parameterValue ?? 0)...max(optimization.first?.parameterValue ?? 1, optimization.last?.parameterValue ?? 1),
                            points: optimization.map {
                                CGPoint(x: $0.parameterValue, y: $0.elapsedSeconds)
                            }
                        )
                        sweepTable(parameter: model.formulaStudentSettings.optimizationParameter, points: optimization)
                    }
                    .padding(.vertical, 4)
                }
            }

            if let multi = multiEventOptimization, let multiSettings = multiEventSweepSettings {
                GroupBox("All-events comparison · \(multi.parameter.title)") {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Each curve is normalized to that event’s own fastest sample (1.0 = optimum). Absolute optima differ by discipline — use the table for engineering decisions.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        multiEventOptimaTable(multi: multi, settings: multiSettings)
                        FormulaStudentComparisonPlot(
                            title: L("Relative event time vs. \(multi.parameter.title)"),
                            xLabel: "\(multi.parameter.title) [\(multi.parameter.unit)]",
                            yLabel: L("Time / best [-]"),
                            xPrecision: multi.parameter == .gearRatio || multi.parameter == .allowedDriveSlipPercent ? 2 : 1,
                            series: multi.sweeps.compactMap { sweep -> FormulaStudentComparisonPlot.Series? in
                                let valid = sweep.points.filter { $0.elapsedSeconds.isFinite && $0.elapsedSeconds > 0 }
                                guard let best = valid.map(\.elapsedSeconds).min(), best > 0 else { return nil }
                                return .init(
                                    label: sweep.event.shortTitle,
                                    color: eventPlotColor(sweep.event),
                                    points: valid.map { CGPoint(x: $0.parameterValue, y: $0.elapsedSeconds / best) },
                                    markerX: sweep.best?.parameterValue
                                )
                            }
                        )
                        HStack {
                            Spacer()
                            Button {
                                exportMultiEventReportPDF(settings: multiSettings, multi: multi)
                            } label: {
                                Label("Export multi-event PDF report…", systemImage: "square.and.arrow.up")
                            }
                            .buttonStyle(.borderedProminent)
                            Spacer()
                        }
                    }
                    .padding(.vertical, 4)
                }
            }

            if !slipRatioSweep.isEmpty, let settings = slipRatioSettings {
                GroupBox("Drive slip × gear ratio · event time") {
                    FormulaStudentSlipRatioMap(points: slipRatioSweep, settings: settings)
                        .padding(.vertical, 4)
                }
            }

            Text("Model limits: point-mass, quasi-steady tire friction, simplified aero and load transfer. It does not model yaw dynamics, tire data/load sensitivity maps, suspension kinematics, motor/inverter thermal limits or full FSG scoring.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)
        }
    }

    private func slipRatioSweepSetup(model: WorkbenchModel) -> some View {
        @Bindable var model = model
        return GroupBox("Two-parameter sweep · slip × ratio") {
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    numberField(L("Ratio from"), $model.formulaStudentSettings.ratioSweepStart, ":1")
                    numberField(L("Ratio to"), $model.formulaStudentSettings.ratioSweepEnd, ":1")
                }
                numberField(L("Ratio samples"), ratioSampleCountBinding(model: model), "")
                HStack {
                    numberField(L("Slip from"), $model.formulaStudentSettings.slipSweepStartPercent, "%")
                    numberField(L("Slip to"), $model.formulaStudentSettings.slipSweepEndPercent, "%")
                }
                numberField(L("Slip samples"), slipSampleCountBinding(model: model), "")
                if model.formulaStudentSettings.event == .skidpad {
                    Text("Skidpad is a steady lateral-grip estimate; drive slip does not change its time in this model.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                Button {
                    let settings = model.formulaStudentSettings
                    slipRatioSweepIsRunning = true
                    status = L("Evaluating drive-slip / ratio combinations…")
                    Task { @MainActor in
                        let points = await Task.detached(priority: .userInitiated) {
                            FormulaStudentPointMassModel.optimizeSlipAndRatio(settings: settings)
                        }.value
                        slipRatioSweepIsRunning = false
                        guard model.formulaStudentSettings == settings else {
                            status = L("Inputs changed during the two-parameter sweep. Run it again.")
                            return
                        }
                        slipRatioSweep = points
                        slipRatioSettings = settings
                        status = points.isEmpty ? L("Check the ratio and slip ranges.") : L("Evaluated \(points.count) combinations.")
                    }
                } label: {
                    Label(slipRatioSweepIsRunning ? "Calculating map…" : "Sweep slip and ratio", systemImage: "square.grid.3x3.fill")
                }
                .buttonStyle(.borderedProminent)
                .disabled(slipRatioSweepIsRunning)
            }
            .padding(.vertical, 4)
        }
    }

    private func numberField(_ title: String, _ value: Binding<Double>, _ unit: String) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .frame(maxWidth: .infinity, alignment: .leading)
            TextField(title, value: value, format: .number.precision(.fractionLength(2)))
                .textFieldStyle(.roundedBorder)
                .frame(width: 112)
            Text(unit)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 48, alignment: .leading)
        }
    }

    private func integerField(_ title: String, _ value: Binding<Int>, _ unit: String) -> some View {
        HStack(spacing: 8) {
            Text(title).frame(maxWidth: .infinity, alignment: .leading)
            TextField(title, value: value, format: .number.precision(.fractionLength(0)))
                .textFieldStyle(.roundedBorder)
                .frame(width: 112)
            Text(unit)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 48, alignment: .leading)
        }
    }

    private func sliderField(_ title: String, value: Binding<Double>, range: ClosedRange<Double>, percent: Bool) -> some View {
        HStack {
            Text(title).frame(maxWidth: .infinity, alignment: .leading)
            Slider(value: value, in: range)
                .frame(width: 130)
            Text(percent ? "\(Int(value.wrappedValue * 100))%" : value.wrappedValue.formatted(.number.precision(.fractionLength(2))))
                .font(.caption.monospacedDigit())
                .frame(width: 44, alignment: .trailing)
        }
    }

    private func resultMetric(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title3.monospacedDigit().weight(.semibold))
        }
    }

    private func bestSweepPoint(in points: [FormulaStudentOptimizationPoint]) -> FormulaStudentOptimizationPoint? {
        points.filter { $0.elapsedSeconds.isFinite && $0.elapsedSeconds > 0 }
            .min(by: { $0.elapsedSeconds < $1.elapsedSeconds })
    }

    private func sweepTable(parameter: FormulaStudentOptimizedParameter, points: [FormulaStudentOptimizationPoint]) -> some View {
        let best = bestSweepPoint(in: points)?.elapsedSeconds ?? 0
        return VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("#").frame(width: 28, alignment: .leading)
                Text(parameter == .gearRatio ? "i" : parameter.title).frame(maxWidth: .infinity, alignment: .leading)
                Text("Time [s]").frame(width: 90, alignment: .trailing)
                Text("Δ best [ms]").frame(width: 92, alignment: .trailing)
            }
            .font(.caption.weight(.semibold))
            ScrollView {
                LazyVStack(spacing: 3) {
                    ForEach(points.indices, id: \.self) { index in
                        let point = points[index]
                        HStack {
                            Text("\(index + 1)").frame(width: 28, alignment: .leading)
                            Text(String(format: "%.3f", point.parameterValue)).frame(maxWidth: .infinity, alignment: .leading)
                            Text(point.elapsedSeconds.isFinite ? String(format: "%.5f", point.elapsedSeconds) : L("No solution"))
                                .frame(width: 90, alignment: .trailing)
                            Text(point.elapsedSeconds.isFinite ? String(format: "%+.2f", (point.elapsedSeconds - best) * 1_000) : "—")
                                .frame(width: 92, alignment: .trailing)
                        }
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(point.elapsedSeconds == best ? Color.accentColor : Color.secondary)
                    }
                }
            }
            .frame(maxHeight: 180)
        }
    }

    private func exportReportPDF(settings: FormulaStudentSettings, result: FormulaStudentSimulationResult) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = "Formula-Student-\(settings.event.rawValue)-report.pdf"
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            DispatchQueue.main.async {
                do {
                    try FormulaStudentPDFReport.write(
                        to: url,
                        settings: settings,
                        result: result,
                        sweepSettings: sweepSettings,
                        sweep: optimization,
                        slipRatioSweep: slipRatioSweep
                    )
                    status = L("Exported PDF: \(url.lastPathComponent)")
                } catch {
                    status = L("PDF export failed: \(error.localizedDescription)")
                }
            }
        }
    }

    private func sampleCountBinding(model: WorkbenchModel) -> Binding<Double> {
        Binding(
            get: { Double(model.formulaStudentSettings.optimizationSamples) },
            set: { model.formulaStudentSettings.optimizationSamples = min(81, max(3, Int($0.rounded()))) }
        )
    }

    private func slipSampleCountBinding(model: WorkbenchModel) -> Binding<Double> {
        Binding(
            get: { Double(model.formulaStudentSettings.slipSweepSamples) },
            set: { model.formulaStudentSettings.slipSweepSamples = min(31, max(3, Int($0.rounded()))) }
        )
    }

    private func ratioSampleCountBinding(model: WorkbenchModel) -> Binding<Double> {
        Binding(
            get: { Double(model.formulaStudentSettings.ratioSweepSamples) },
            set: { model.formulaStudentSettings.ratioSweepSamples = min(41, max(3, Int($0.rounded()))) }
        )
    }

    private func torquePointBinding(
        model: WorkbenchModel,
        id: UUID,
        keyPath: WritableKeyPath<FormulaStudentTorquePoint, Double>
    ) -> Binding<Double> {
        Binding(
            get: {
                model.formulaStudentSettings.torqueCurve.first(where: { $0.id == id })?[keyPath: keyPath] ?? 0
            },
            set: { newValue in
                var points = model.formulaStudentSettings.torqueCurve
                guard let index = points.firstIndex(where: { $0.id == id }) else { return }
                points[index][keyPath: keyPath] = newValue
                model.formulaStudentSettings.updateSelectedTorqueCurve(points: points)
            }
        )
    }

    private func selectedTorqueCurveBinding(model: WorkbenchModel) -> Binding<UUID?> {
        Binding(
            get: { model.formulaStudentSettings.selectedTorqueCurveID },
            set: { id in
                guard let id else { return }
                model.formulaStudentSettings.selectTorqueCurve(id)
                result = nil
                solvedSettings = nil
            }
        )
    }

    private var trackLength: Double {
        model.formulaStudentSettings.customTrack.last?.distanceMetres ?? 0
    }

    private func suggestedRange(for parameter: FormulaStudentOptimizedParameter, current: Double) -> ClosedRange<Double> {
        switch parameter {
        case .massKg: max(100, current * 0.8)...(current * 1.2)
        case .cdA: max(0, current * 0.6)...max(current * 1.4, 0.1)
        case .clA: max(0, current * 0.6)...max(current * 1.4, 0.1)
        case .frontAeroBalance: max(20, current - 12)...min(80, current + 12)
        case .gearRatio: max(0.5, current * 0.7)...max(current * 1.3, 1)
        case .wheelDiameterInches: max(8, current - 2)...(current + 2)
        case .allowedDriveSlipPercent: max(2, current - 8)...min(35, current + 12)
        }
    }

    private func eventPlotColor(_ event: FormulaStudentEvent) -> Color {
        switch event {
        case .acceleration: .green
        case .skidpad: .orange
        case .autocross: .blue
        case .endurance: .purple
        }
    }

    private func multiEventOptimaTable(multi: FormulaStudentMultiEventOptimization, settings: FormulaStudentSettings) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Event").frame(width: 90, alignment: .leading)
                Text("Optimum [\(multi.parameter.unit)]").frame(width: 120, alignment: .trailing)
                Text("Time [s]").frame(width: 100, alignment: .trailing)
                Text("Note").frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            ForEach(multi.sweeps, id: \.event) { sweep in
                HStack(alignment: .firstTextBaseline) {
                    Text(sweep.event.shortTitle)
                        .frame(width: 90, alignment: .leading)
                        .foregroundStyle(eventPlotColor(sweep.event))
                    if let best = sweep.best {
                        Text(best.parameterValue.formatted(.number.precision(.fractionLength(2))))
                            .frame(width: 120, alignment: .trailing)
                            .monospacedDigit()
                        Text(best.elapsedSeconds.formatted(.number.precision(.fractionLength(3))))
                            .frame(width: 100, alignment: .trailing)
                            .monospacedDigit()
                        Text(sweep.event == .skidpad && multi.parameter == .allowedDriveSlipPercent
                             ? "Drive slip unused in skidpad model"
                             : "")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        Text("—").frame(width: 120, alignment: .trailing)
                        Text("No solution").frame(width: 100, alignment: .trailing)
                        Spacer()
                    }
                }
                .font(.caption)
            }
            if multi.sweeps.compactMap(\.best).map(\.parameterValue).isEmpty == false {
                let values = multi.sweeps.compactMap(\.best?.parameterValue)
                if let lo = values.min(), let hi = values.max(), hi - lo > 1e-9 {
                    Text(String(format: L("Optima span %.2f %@ across events — no single value is best everywhere."), hi - lo, multi.parameter.unit))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.top, 4)
                } else {
                    Text("All events share (nearly) the same optimum in this range.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.top, 4)
                }
            }
            Button("Apply AutoX optimum") {
                guard let autoX = multi.sweeps.first(where: { $0.event == .autocross })?.best else { return }
                let applied = settings.setting(multi.parameter, to: autoX.parameterValue)
                model.formulaStudentSettings = applied
                result = autoX.result
                solvedSettings = applied
            }
            .disabled(multi.sweeps.first(where: { $0.event == .autocross })?.best == nil)
        }
    }

    private func exportMultiEventReportPDF(settings: FormulaStudentSettings, multi: FormulaStudentMultiEventOptimization) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = "Formula-Student-all-events-\(multi.parameter.rawValue)-report.pdf"
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            DispatchQueue.main.async {
                do {
                    try FormulaStudentPDFReport.writeMultiEvent(
                        to: url,
                        settings: settings,
                        multi: multi
                    )
                    status = L("Exported multi-event PDF: \(url.lastPathComponent)")
                } catch {
                    status = L("PDF export failed: \(error.localizedDescription)")
                }
            }
        }
    }

    private func importTrack() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "gpx")!, .commaSeparatedText, .plainText]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let samples = try FormulaStudentGPSRouteImporter.load(from: url)
            guard samples.count > 10 else { throw FormulaStudentGPSRouteError.noCoordinates }
            model.formulaStudentSettings.customTrack = samples
            model.formulaStudentSettings.useCustomTrack = true
            trackName = url.lastPathComponent
            status = L("Imported \(samples.count) GPS samples from \(url.lastPathComponent).")
            result = nil
        } catch {
            status = error.localizedDescription
        }
    }

    private func importMotorLoadCollectives(model: WorkbenchModel) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.message = L("Select the FL, FR, RL and RR load-collective CSV files together.")
        guard panel.runModal() == .OK else { return }
        do {
            let collectives = try FormulaStudentMotorLoadCollectiveImporter.load(files: panel.urls)
            applyMotorLoadCollectives(collectives, model: model)
        } catch {
            status = L("Load-collective import failed: \(error.localizedDescription)")
        }
    }

    private func applyMotorLoadCollectives(_ collectives: [FormulaStudentMotorLoadCollective], model: WorkbenchModel) {
        model.formulaStudentSettings.motorLoadCollectives = collectives
        result = nil
        solvedSettings = nil
        status = L("Loaded four motor load collectives with \(collectives.reduce(0) { $0 + $1.totalValidSamples }) histogram samples. Run a simulation to compare the motor map.")
    }

    private func importTorqueGraphImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg, .tiff, .bmp]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.message = L("Select a motor torque graph image. The next step lets you set axes and trace the curve before applying it.")
        panel.begin { response in
            guard response == .OK, let url = panel.url, let image = NSImage(contentsOf: url) else { return }
            DispatchQueue.main.async {
                torqueImage = image
                isShowingTorqueDigitizer = true
            }
        }
    }
}

private struct FormulaStudentTorqueCurvePlot: View {
    let curves: [FormulaStudentTorqueCurve]
    let selectedID: UUID?
    private let palette: [Color] = [.green, .cyan, .orange, .pink, .purple, .yellow]

    var body: some View {
        Canvas { context, size in
            let nonEmpty = curves.filter { !$0.points.isEmpty }
            guard !nonEmpty.isEmpty else { return }
            let allPoints = nonEmpty.flatMap(\.points)
            let xMax = max(1, allPoints.map(\.rpm).max() ?? 1)
            let yMax = max(1, allPoints.map(\.torqueNm).max() ?? 1)
            let rect = CGRect(x: 36, y: 10, width: max(1, size.width - 48), height: max(1, size.height - 31))
            for tick in 0...4 {
                let y = rect.maxY - rect.height * CGFloat(tick) / 4
                var line = Path(); line.move(to: CGPoint(x: rect.minX, y: y)); line.addLine(to: CGPoint(x: rect.maxX, y: y))
                context.stroke(line, with: .color(.secondary.opacity(0.18)))
                context.draw(Text(String(format: "%.0f", yMax * Double(tick) / 4)).font(.caption2).foregroundStyle(.secondary), at: CGPoint(x: 17, y: y), anchor: .center)
            }
            for (index, curve) in nonEmpty.enumerated() {
                let color = palette[index % palette.count]
                let points = curve.points.sorted { $0.rpm < $1.rpm }
                var path = Path()
                for (pointIndex, point) in points.enumerated() {
                    let p = CGPoint(x: rect.minX + CGFloat(point.rpm / xMax) * rect.width, y: rect.maxY - CGFloat(point.torqueNm / yMax) * rect.height)
                    if pointIndex == 0 { path.move(to: p) } else { path.addLine(to: p) }
                }
                context.stroke(path, with: .color(color.opacity(curve.id == selectedID ? 1 : 0.42)), style: StrokeStyle(lineWidth: curve.id == selectedID ? 2.8 : 1.3))
            }
            context.draw(Text("rpm").font(.caption2).foregroundStyle(.secondary), at: CGPoint(x: rect.midX, y: size.height - 6), anchor: .center)
        }
        .accessibilityElement()
        .accessibilityLabel(L("Motor torque over speed for the selected curves"))
        .accessibilityAddTraits(.isImage)
        .background(.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 7))
    }
}

private struct FormulaStudentSlipRatioMap: View {
    @Environment(WorkbenchModel.self) private var model
    let points: [FormulaStudentSlipRatioPoint]
    let settings: FormulaStudentSettings

    var body: some View {
        let finite = points.filter { $0.elapsedSeconds.isFinite }
        let fastest = finite.map(\.elapsedSeconds).min() ?? 0
        let slowest = finite.map(\.elapsedSeconds).max() ?? fastest
        let best = finite.min { $0.elapsedSeconds < $1.elapsedSeconds }
        VStack(alignment: .leading, spacing: 8) {
            if let best {
                Text(String(format: L("Fastest sample: i = %.2f, allowed slip = %.1f%% → %.3f s"), best.gearRatio, best.slipPercent, best.elapsedSeconds))
                    .font(.headline)
            } else {
                Text("No feasible combinations in this range.")
                    .font(.caption)
            }
            Text("Drag to rotate; scroll to zoom. Ground axes = final drive i (X, red) and allowed slip (Z, blue); height = event time (Y, green). White/black point = fastest sample; gaps are unsolved combinations.")
                .font(.caption)
                .foregroundStyle(.secondary)
            FormulaStudentSweep3DView(
                points: points,
                exportBaseName: "fs-\(settings.event.rawValue)-slip-ratio-sweep",
                exportDirectoryURL: model.exportsDirectoryURL(for: .formulaStudent)
            )
            Text(String(format: L("Time %.3f–%.3f s · green = faster, red = slower · %@"), fastest, slowest, settings.event.title))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
    }
}

private struct FormulaStudentMiniPlot: View {
    var title: String
    var xLabel: String
    var yLabel: String
    var xPrecision = 1
    var xRange: ClosedRange<Double>? = nil
    var points: [CGPoint]

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(title).font(.subheadline.weight(.semibold))
                Spacer()
                Text(yLabel).font(.caption).foregroundStyle(.secondary)
            }
            Canvas { context, size in
                let valid = points.filter { $0.x.isFinite && $0.y.isFinite }
                guard !valid.isEmpty else { return }
                var xMin = xRange?.lowerBound ?? (valid.map(\.x).min() ?? 0)
                var xMax = xRange?.upperBound ?? (valid.map(\.x).max() ?? 1)
                var yMin = valid.map(\.y).min() ?? 0
                var yMax = valid.map(\.y).max() ?? 1
                if xMax - xMin < 1e-9 {
                    let padding = max(abs(xMin) * 0.02, 0.5)
                    xMin -= padding
                    xMax += padding
                }
                if yMax - yMin < 1e-9 {
                    let padding = max(abs(yMin) * 0.02, 0.01)
                    yMin -= padding
                    yMax += padding
                }
                let dx = xMax - xMin
                let dy = yMax - yMin
                let yPrecision = min(9, max(2, Int(ceil(-log10(max(dy, 1e-12)))) + 1))
                let leftMargin = CGFloat(max(48, 26 + yPrecision * 5))
                let plot = CGRect(x: leftMargin, y: 8, width: max(1, size.width - leftMargin - 10), height: max(1, size.height - 38))
                for tick in 0...4 {
                    let fraction = CGFloat(tick) / 4
                    let y = plot.minY + plot.height * (1 - fraction)
                    let x = plot.minX + plot.width * fraction
                    var line = Path()
                    line.move(to: CGPoint(x: plot.minX, y: y))
                    line.addLine(to: CGPoint(x: plot.maxX, y: y))
                    context.stroke(line, with: .color(.secondary.opacity(0.18)), lineWidth: 1)
                    var vertical = Path()
                    vertical.move(to: CGPoint(x: x, y: plot.minY))
                    vertical.addLine(to: CGPoint(x: x, y: plot.maxY))
                    context.stroke(vertical, with: .color(.secondary.opacity(0.12)), lineWidth: 1)
                    let yValue = yMin + (yMax - yMin) * Double(tick) / 4
                    let xValue = xMin + (xMax - xMin) * Double(tick) / 4
                    context.draw(Text(String(format: "%.*f", yPrecision, yValue)).font(.system(size: 9)).foregroundColor(.secondary), at: CGPoint(x: plot.minX - 5, y: y), anchor: .trailing)
                    context.draw(Text(String(format: "%.*f", xPrecision, xValue)).font(.system(size: 9)).foregroundColor(.secondary), at: CGPoint(x: x, y: plot.maxY + 12), anchor: .center)
                }
                var path = Path()
                for (index, point) in valid.enumerated() {
                    let x = plot.minX + (point.x - xMin) / dx * plot.width
                    let y = plot.maxY - (point.y - yMin) / dy * plot.height
                    let mapped = CGPoint(x: x, y: y)
                    if index == 0 { path.move(to: mapped) } else { path.addLine(to: mapped) }
                    context.fill(Path(ellipseIn: CGRect(x: x - 2.5, y: y - 2.5, width: 5, height: 5)), with: .color(.accentColor))
                }
                context.stroke(path, with: .color(.accentColor), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            }
            .accessibilityElement()
            .accessibilityLabel(L("\(title): \(yLabel) over \(xLabel), \(points.count) points"))
            .accessibilityAddTraits(.isImage)
            .frame(height: 235)
            .background(Color.secondary.opacity(0.04))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            Text(xLabel).font(.caption).foregroundStyle(.secondary)
        }
    }
}

private struct FormulaStudentComparisonPlot: View {
    struct Series: Identifiable {
        var id: String { label }
        var label: String
        var color: Color
        var points: [CGPoint]
        var markerX: Double?
    }

    var title: String
    var xLabel: String
    var yLabel: String
    var xPrecision = 1
    var series: [Series]

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(title).font(.subheadline.weight(.semibold))
                Spacer()
                Text(yLabel).font(.caption).foregroundStyle(.secondary)
            }
            HStack(spacing: 12) {
                ForEach(series) { item in
                    HStack(spacing: 4) {
                        Circle().fill(item.color).frame(width: 8, height: 8)
                        Text(item.label).font(.caption2)
                    }
                }
            }
            Canvas { context, size in
                let all = series.flatMap(\.points).filter { $0.x.isFinite && $0.y.isFinite }
                guard !all.isEmpty else { return }
                var xMin = all.map(\.x).min() ?? 0
                var xMax = all.map(\.x).max() ?? 1
                var yMin = all.map(\.y).min() ?? 0
                var yMax = all.map(\.y).max() ?? 1
                if xMax - xMin < 1e-9 {
                    let padding = max(abs(xMin) * 0.02, 0.5)
                    xMin -= padding
                    xMax += padding
                }
                if yMax - yMin < 1e-9 {
                    yMin = max(0.95, yMin - 0.02)
                    yMax = yMax + 0.02
                }
                let dx = xMax - xMin
                let dy = yMax - yMin
                let yPrecision = min(4, max(2, Int(ceil(-log10(max(dy, 1e-12)))) + 1))
                let leftMargin = CGFloat(max(48, 26 + yPrecision * 5))
                let plot = CGRect(x: leftMargin, y: 8, width: max(1, size.width - leftMargin - 10), height: max(1, size.height - 38))
                for tick in 0...4 {
                    let fraction = CGFloat(tick) / 4
                    let y = plot.minY + plot.height * (1 - fraction)
                    let x = plot.minX + plot.width * fraction
                    var line = Path()
                    line.move(to: CGPoint(x: plot.minX, y: y))
                    line.addLine(to: CGPoint(x: plot.maxX, y: y))
                    context.stroke(line, with: .color(.secondary.opacity(0.18)), lineWidth: 1)
                    var vertical = Path()
                    vertical.move(to: CGPoint(x: x, y: plot.minY))
                    vertical.addLine(to: CGPoint(x: x, y: plot.maxY))
                    context.stroke(vertical, with: .color(.secondary.opacity(0.12)), lineWidth: 1)
                    let yValue = yMin + (yMax - yMin) * Double(tick) / 4
                    let xValue = xMin + (xMax - xMin) * Double(tick) / 4
                    context.draw(Text(String(format: "%.*f", yPrecision, yValue)).font(.system(size: 9)).foregroundColor(.secondary), at: CGPoint(x: plot.minX - 5, y: y), anchor: .trailing)
                    context.draw(Text(String(format: "%.*f", xPrecision, xValue)).font(.system(size: 9)).foregroundColor(.secondary), at: CGPoint(x: x, y: plot.maxY + 12), anchor: .center)
                }
                // Reference line at 1.0 (each event's own best).
                if yMin <= 1, yMax >= 1 {
                    let y1 = plot.maxY - (1 - yMin) / dy * plot.height
                    var ref = Path()
                    ref.move(to: CGPoint(x: plot.minX, y: y1))
                    ref.addLine(to: CGPoint(x: plot.maxX, y: y1))
                    context.stroke(ref, with: .color(.secondary.opacity(0.45)), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                }
                for item in series {
                    let valid = item.points.filter { $0.x.isFinite && $0.y.isFinite }
                    var path = Path()
                    for (index, point) in valid.enumerated() {
                        let mapped = CGPoint(
                            x: plot.minX + (point.x - xMin) / dx * plot.width,
                            y: plot.maxY - (point.y - yMin) / dy * plot.height
                        )
                        if index == 0 { path.move(to: mapped) } else { path.addLine(to: mapped) }
                    }
                    context.stroke(path, with: .color(item.color), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                    if let markerX = item.markerX {
                        let x = plot.minX + (markerX - xMin) / dx * plot.width
                        var mark = Path()
                        mark.move(to: CGPoint(x: x, y: plot.minY))
                        mark.addLine(to: CGPoint(x: x, y: plot.maxY))
                        context.stroke(mark, with: .color(item.color.opacity(0.35)), style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
                    }
                }
            }
            .accessibilityElement()
            .accessibilityLabel(L("Comparison plot"))
            .accessibilityAddTraits(.isImage)
            .frame(height: 260)
            .background(Color.secondary.opacity(0.04))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            Text(xLabel).font(.caption).foregroundStyle(.secondary)
        }
    }
}

private struct FormulaStudentTimePlot: View {
    let trace: [FormulaStudentTracePoint]

    private struct Series {
        var title: String
        var unit: String
        var color: Color
        var values: [Double]
        var minimum: Double { values.min() ?? 0 }
        var maximum: Double { values.max() ?? 0 }
    }

    private var series: [Series] {
        [
            Series(title: L("Speed"), unit: "m/s", color: .green, values: trace.map(\.speedMetresPerSecond)),
            Series(title: L("Acceleration"), unit: "m/s²", color: .orange, values: trace.map(\.accelerationMetresPerSecondSquared)),
            Series(title: L("Battery power"), unit: "kW", color: .blue, values: trace.map(\.batteryPowerKW)),
            Series(title: L("Motor speed"), unit: "rpm", color: .purple, values: trace.map(\.motorRPM)),
            Series(title: L("Rear wheel speed"), unit: "rpm", color: .cyan, values: trace.map { ($0.wheelRPMRearLeft + $0.wheelRPMRearRight) * 0.5 }),
            Series(title: L("Driven-wheel torque"), unit: "Nm", color: .pink, values: trace.map(\.wheelTorqueNm)),
            Series(title: L("TV yaw moment"), unit: "Nm", color: .yellow, values: trace.map(\.yawMomentNm))
        ]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Vehicle response over time")
                .font(.subheadline.weight(.semibold))
            Text("Curves share time on x and are individually normalized to their own range. Wheel RPM is kinematic with the TC slip target (or no slip when VCU is off); yaw moment is the rule-based torque-allocation estimate, not simulated yaw response.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Canvas { context, size in
                guard trace.count > 1, let endTime = trace.last?.timeSeconds, endTime > 0 else { return }
                let plot = CGRect(x: 48, y: 8, width: max(1, size.width - 58), height: max(1, size.height - 38))
                for tick in 0...4 {
                    let fraction = CGFloat(tick) / 4
                    let x = plot.minX + plot.width * fraction
                    let y = plot.maxY - plot.height * fraction
                    var vertical = Path()
                    vertical.move(to: CGPoint(x: x, y: plot.minY))
                    vertical.addLine(to: CGPoint(x: x, y: plot.maxY))
                    context.stroke(vertical, with: .color(.secondary.opacity(0.12)), lineWidth: 1)
                    var horizontal = Path()
                    horizontal.move(to: CGPoint(x: plot.minX, y: y))
                    horizontal.addLine(to: CGPoint(x: plot.maxX, y: y))
                    context.stroke(horizontal, with: .color(.secondary.opacity(0.18)), lineWidth: 1)
                    context.draw(Text("\(tick * 25)%").font(.system(size: 9)).foregroundColor(.secondary), at: CGPoint(x: plot.minX - 5, y: y), anchor: .trailing)
                    context.draw(Text(String(format: "%.2f", endTime * Double(tick) / 4)).font(.system(size: 9)).foregroundColor(.secondary), at: CGPoint(x: x, y: plot.maxY + 12), anchor: .center)
                }
                for item in series {
                    let low = item.minimum
                    let span = item.maximum - low
                    var path = Path()
                    for (index, point) in trace.enumerated() {
                        let fraction = span > 1e-12 ? (item.values[index] - low) / span : 0.5
                        let x = plot.minX + point.timeSeconds / endTime * plot.width
                        let y = plot.maxY - fraction * plot.height
                        let mapped = CGPoint(x: x, y: y)
                        if index == 0 { path.move(to: mapped) } else { path.addLine(to: mapped) }
                    }
                    context.stroke(path, with: .color(item.color), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                }
            }
            .accessibilityElement()
            .accessibilityLabel(L("Telemetry over time: speed, acceleration and power"))
            .accessibilityAddTraits(.isImage)
            .frame(height: 260)
            .background(Color.secondary.opacity(0.04))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            Text("Time [s]").font(.caption).foregroundStyle(.secondary)
            ForEach(series.indices, id: \.self) { index in
                let item = series[index]
                HStack(spacing: 6) {
                    Circle().fill(item.color).frame(width: 8, height: 8)
                    Text(item.title)
                    Text(String(format: "%.2f–%.2f %@", item.minimum, item.maximum, item.unit))
                        .foregroundStyle(.secondary)
                }
                .font(.caption.monospacedDigit())
            }
        }
    }
}

private struct FormulaStudentLapTimePlot: View {
    let lapTimesSeconds: [Double]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Endurance lap time by lap")
                .font(.subheadline.weight(.semibold))
            Canvas { context, size in
                let values = lapTimesSeconds.filter { $0.isFinite && $0 > 0 }
                guard values.count > 1, let low = values.min(), let high = values.max() else { return }
                let padding = max((high - low) * 0.12, 0.02)
                let yMin = max(0, low - padding)
                let yMax = high + padding
                let plot = CGRect(x: 54, y: 10, width: max(1, size.width - 66), height: max(1, size.height - 38))
                for tick in 0...4 {
                    let fraction = Double(tick) / 4
                    let y = plot.maxY - plot.height * fraction
                    var grid = Path()
                    grid.move(to: CGPoint(x: plot.minX, y: y))
                    grid.addLine(to: CGPoint(x: plot.maxX, y: y))
                    context.stroke(grid, with: .color(.secondary.opacity(0.18)), lineWidth: 1)
                    let labelValue = yMin + (yMax - yMin) * fraction
                    context.draw(Text(String(format: "%.3f", labelValue)).font(.system(size: 9)).foregroundColor(.secondary), at: CGPoint(x: plot.minX - 6, y: y), anchor: .trailing)
                }
                for lap in [1, 6, 11, 16, values.count] where lap <= values.count {
                    let fraction = Double(lap - 1) / Double(values.count - 1)
                    let x = plot.minX + plot.width * fraction
                    var grid = Path()
                    grid.move(to: CGPoint(x: x, y: plot.minY))
                    grid.addLine(to: CGPoint(x: x, y: plot.maxY))
                    context.stroke(grid, with: .color(.secondary.opacity(0.10)), lineWidth: 1)
                    context.draw(Text("\(lap)").font(.system(size: 9)).foregroundColor(.secondary), at: CGPoint(x: x, y: plot.maxY + 12), anchor: .center)
                }
                var line = Path()
                for (index, value) in values.enumerated() {
                    let xFraction = Double(index) / Double(values.count - 1)
                    let yFraction = (value - yMin) / max(yMax - yMin, 1e-9)
                    let point = CGPoint(x: plot.minX + plot.width * xFraction, y: plot.maxY - plot.height * yFraction)
                    if index == 0 { line.move(to: point) } else { line.addLine(to: point) }
                    context.fill(Path(ellipseIn: CGRect(x: point.x - 2.5, y: point.y - 2.5, width: 5, height: 5)), with: .color(.purple))
                }
                context.stroke(line, with: .color(.purple), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            }
            .accessibilityElement()
            .accessibilityLabel(L("Lap times: \(lapTimesSeconds.filter { $0.isFinite && $0 > 0 }.map { String(format: "%.2f s", $0) }.joined(separator: ", "))"))
            .accessibilityAddTraits(.isImage)
            .frame(height: 210)
            .background(Color.secondary.opacity(0.04))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            HStack {
                Text("Lap [#]")
                Spacer()
                if let value = lapTimesSeconds.first {
                    Text(String(format: L("Predicted lap time %.3f s"), value))
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }
}
