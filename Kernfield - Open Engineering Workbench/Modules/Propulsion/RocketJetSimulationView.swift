//
//  RocketJetSimulationView.swift
//  Kernfield - Open Engineering Workbench
//

import SwiftUI

/// Settings, run control and playback for the transient jet simulation.
struct RocketJetSimulationView: View {
    @Environment(WorkbenchModel.self) private var model

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 16) {
            if let performance = model.rocketPerformance {
                settingsBox(model: model, performance: performance)
                runControls(model: model)
                if let result = model.rocketJetResult,
                   result.isCurrent(for: performance, engine: model.rocketSettings) {
                    RocketJetPlaybackView(result: result)
                    if let report = result.convergence {
                        RocketJetConvergenceView(report: report, exitRadius: result.exitRadius)
                    }
                    Text(result.notes)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(String(format: L("%d steps · computed in %.1f s"), result.steps, result.wallSeconds))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                } else if model.rocketJetResult != nil {
                    Label("The design changed since the last run; recompute the transient field.", systemImage: "arrow.triangle.2.circlepath")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            } else {
                Text("Evaluate the nozzle first: the jet starts from the 1D exit state.")
                    .foregroundStyle(.secondary)
                Button("Evaluate ideal performance", systemImage: "function") { model.runRocketSizing(advanceToResults: false) }
                    .buttonStyle(.borderedProminent)
            }
        }
    }

    private func settingsBox(model: WorkbenchModel, performance: RocketPerformanceResult) -> some View {
        @Bindable var model = model
        let plan = RocketJetSimulation.plan(settings: model.rocketJetSettings, performance: performance,
                                            gamma: model.rocketSettings.propellant.gamma,
                                            ambientPressurePa: model.rocketSettings.ambientPressurePa,
                                            engine: model.rocketSettings)
        return GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                LabeledContent {
                    Picker("Grid resolution", selection: $model.rocketJetSettings.resolution) {
                        ForEach(RocketJetResolution.allCases) { Text($0.title).tag($0) }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 220)
                } label: {
                    FieldInfoLabel(title: L("Grid resolution"), info: L("Cells across the nozzle exit radius: 10, 16 or 24. The shear-layer eddies only appear once the layer is resolved by several cells; finer grids show more, smaller vortices and take longer."))
                }
                Toggle("Frame the whole plume automatically", isOn: $model.rocketJetSettings.automaticDomain)
                    .fieldInfo(L("Sizes domain, view and video from the estimated plume length (shock-cell length and supersonic length from Mj and the fully expanded jet diameter) plus a 25 % margin. Very long plumes are shown on a coarser grid."))
                if !model.rocketJetSettings.automaticDomain {
                HStack(spacing: 18) {
                    Stepper(value: $model.rocketJetSettings.domainLengthExitDiameters, in: 6...60, step: 2) {
                        LabeledContent("Length", value: String(format: L("%.0f exit Ø"), model.rocketJetSettings.domainLengthExitDiameters))
                    }
                    Stepper(value: $model.rocketJetSettings.domainRadiusExitDiameters, in: 2...10, step: 1) {
                        LabeledContent("Radius", value: String(format: L("%.0f exit Ø"), model.rocketJetSettings.domainRadiusExitDiameters))
                    }
                }
                }
                LabeledContent {
                    Picker("Flow model", selection: $model.rocketJetSettings.flowModel) {
                        ForEach(RocketJetViscosityModel.allCases) { Text($0.title).tag($0) }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 280)
                } label: {
                    FieldInfoLabel(title: L("Flow model"), info: L("Inviscid is the default. Viscous and LES add Navier–Stokes terms; no RANS model is offered. LES needs a fine grid to mean anything: the subgrid model acts on the cell size, and in 2D axisymmetry it cannot reproduce three-dimensional turbulence."))
                }
                Text(model.rocketJetSettings.flowModel.blurb)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if model.rocketJetSettings.flowModel != .inviscid {
                    Text(String(
                        format: L("Cell Reynolds number at the exit ≈ %@ (ρ·u·Δx/μ): physical viscosity acts only below about 10 per cell. Expect roughly 1.4–1.8× the run time; LES is meaningful from Medium/Fine resolution."),
                        RocketFieldScale.format(RocketJetSimulation.exitCellReynoldsNumber(performance: performance, cellSize: plan.cellSize,
                                                                                            gamma: model.rocketSettings.propellant.gamma))
                    ))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                }
                Toggle("Simulate chamber, nozzle and outer flow", isOn: $model.rocketJetSettings.simulatesEngineInterior)
                    .fieldInfo(L("Solves the flow inside chamber and nozzle on a finer grid (start-up shock travelling out of the nozzle, exit profile with its divergence) and extends the jet grid upstream past the throat, so that entrained air and any back-flow along the outside of the bell are computed. Costs roughly 1.5–2.5× the run time."))
                if let interior = plan.interior {
                    Text(String(
                        format: L("Chamber / nozzle grid %d × %d · %d cells across the throat radius · jet grid starts %.2f m upstream of the exit"),
                        interior.nx, interior.nr, model.rocketJetSettings.resolution.cellsPerThroatRadius,
                        Double(interior.upstreamCells) * plan.cellSize
                    ))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                }
                Toggle("Run until the shock cells are steady", isOn: $model.rocketJetSettings.runUntilConverged)
                    .fieldInfo(L("An inviscid jet keeps flickering (oscillating Mach disk, vortex rings), so steadiness is judged on averages: after the start-up ramp the axis Mach number is averaged over windows of several flow-through times. The run stops when the mean profile and the positions of the first shock cells change less than the tolerance from one window to the next, or at the maximum time."))
                if model.rocketJetSettings.runUntilConverged {
                    HStack(spacing: 14) {
                        LabeledContent("Tolerance [%]") {
                            TextField("Tolerance", value: $model.rocketJetSettings.convergenceTolerancePercent, format: .number)
                                .frame(width: 60)
                        }
                        LabeledContent("Window [flow-throughs]") {
                            TextField("Window", value: $model.rocketJetSettings.averagingFlowThroughs, format: .number)
                                .frame(width: 60)
                        }
                        LabeledContent("Maximum [flow-throughs]") {
                            TextField("Maximum", value: $model.rocketJetSettings.maximumFlowThroughs, format: .number)
                                .frame(width: 60)
                        }
                    }
                }
                Toggle("Separate igniter gas (optional)", isOn: $model.rocketJetSettings.simulatesIgniter)
                    .fieldInfo(L("Only enable this when the engine uses a separate injected igniter fluid. Green marks that fluid as a passive tracer; methane/LOX does not require it."))
                Toggle("Automatic start-up timing", isOn: $model.rocketJetSettings.automaticTiming)
                    .fieldInfo(L("Scales the pressure ramp and simulation duration with the time the exhaust needs to cross the domain."))
                if !model.rocketJetSettings.automaticTiming {
                    HStack(spacing: 14) {
                        if model.rocketJetSettings.simulatesIgniter {
                            msField(L("Igniter [ms]"), $model.rocketJetSettings.igniterMilliseconds)
                        }
                        msField(L("Ramp start [ms]"), $model.rocketJetSettings.rampStartMilliseconds)
                        msField(L("Ramp [ms]"), $model.rocketJetSettings.rampMilliseconds)
                    }
                    durationSlider(model: model, performance: performance)
                }
                Stepper(value: $model.rocketJetSettings.frameCount, in: 40...400, step: 20) {
                    LabeledContent("Frames", value: "\(model.rocketJetSettings.frameCount)")
                }
                Text(String(
                    format: L("Grid %d × %d = %d cells · Δx = %.2f mm · ≈ %d steps · %.2f ms simulated · ignition ramp %.2f–%.2f ms"),
                    plan.nx, plan.nr, plan.cellCount, plan.cellSize * 1000, plan.estimatedSteps,
                    plan.timing.end * 1000, plan.timing.rampStart * 1000, plan.timing.rampEnd * 1000
                ))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                Text(String(
                    format: L("Plume estimate: Mj %.2f · jet Ø %.2f m · shock cell ≈ %.2f m · supersonic length ≈ %.1f m → domain %.0f × %.0f exit Ø · %d cells per exit radius · max. %.1f ms"),
                    plan.estimate.fullyExpandedMach, plan.estimate.jetDiameterMetres,
                    plan.estimate.shockCellLengthMetres, plan.estimate.supersonicLengthMetres,
                    plan.domainLengthExitDiameters, plan.domainRadiusExitDiameters,
                    plan.cellsPerExitRadius, plan.maximumTime * 1000
                ))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                RocketInputIssuesView(issues: RocketInputValidation.jet(model.rocketJetSettings)
                    + [RocketInputValidation.overexpansion(model.rocketSettings)].compactMap { $0 })
            }
            .padding(.vertical, 4)
        } label: {
            FieldInfoLabel(
                title: L("Transient jet · 2D axisymmetric Euler"),
                info: L("Compressible, inviscid flow of the exhaust into still air, computed in Kernfield on this Mac. The nozzle exit state comes from the ideal 1D design and follows a start-up ramp. No turbulence model: the vortices are the resolved Kelvin–Helmholtz instability of the shear layer.")
            )
        }
    }

    /// Simulated duration for manual timing, from the ramp end to 5× the automatic duration.
    private func durationSlider(model: WorkbenchModel, performance: RocketPerformanceResult) -> some View {
        @Bindable var model = model
        var automatic = model.rocketJetSettings
        automatic.automaticTiming = true
        let auto = RocketJetSimulation.plan(settings: automatic, performance: performance,
                                            gamma: model.rocketSettings.propellant.gamma,
                                            ambientPressurePa: model.rocketSettings.ambientPressurePa)
        let ms = 1000.0
        let rampEnd = (max(0, model.rocketJetSettings.rampStartMilliseconds) + max(0, model.rocketJetSettings.rampMilliseconds))
        let lower = max(0.1, rampEnd * 1.05)
        let upper = max(lower * 2, 5 * auto.timing.end * ms, model.rocketJetSettings.durationMilliseconds)
        let flowThrough = max(auto.flowThroughTime * ms, 1e-9)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                FieldInfoLabel(
                    title: L("Duration"),
                    info: L("Simulated time from ignition. Should cover the start-up ramp plus several flow-through times so the shock cells can form. With “Run until the shock cells are steady” this is the minimum; the run continues to the maximum if needed.")
                )
                Slider(value: $model.rocketJetSettings.durationMilliseconds, in: lower...upper)
                    .frame(maxWidth: 320)
                TextField("Duration", value: $model.rocketJetSettings.durationMilliseconds, format: .number.precision(.fractionLength(1)))
                    .frame(width: 70)
                Text(verbatim: "ms")
            }
            Text(String(
                format: L("≈ %.1f flow-through times · automatic would be %.1f ms"),
                model.rocketJetSettings.durationMilliseconds / flowThrough, auto.timing.end * ms
            ))
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
        }
    }

    private func msField(_ title: String, _ value: Binding<Double>) -> some View {
        LabeledContent(title) {
            TextField(title, value: value, format: .number)
                .frame(width: 70)
        }
    }

    private func runControls(model: WorkbenchModel) -> some View {
        HStack(spacing: 12) {
            if model.isRocketJetRunning {
                Button("Cancel") { model.cancelRocketJetSimulation() }
                ProgressView(value: model.rocketJetProgress)
                    .frame(maxWidth: 260)
            } else {
                Button("Simulate jet", systemImage: "flame") { model.runRocketJetSimulation() }
                    .buttonStyle(.borderedProminent)
                    .disabled(RocketInputValidation.jet(model.rocketJetSettings).contains(where: \.isError))
            }
            Text(model.rocketJetStatusText)
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
        }
    }
}

/// Mirrored playback in the style of a slow-motion comparison clip.
struct RocketJetPlaybackView: View {
    @Environment(WorkbenchModel.self) private var model
    let result: RocketJetResult
    var initialMode: RocketJetDisplayMode = .visual
    @State private var isExporting = false
    @State private var frameIndex = 0
    @State private var mode: RocketJetDisplayMode = .visual
    @State private var isPlaying = false
    @State private var image: CGImage?
    /// Playback speed: 1 = 25 frames per second (also the video frame rate).
    @State private var speed = 1.0

    static let basePlaybackFPS = 25.0
    static let speedRange: ClosedRange<Double> = 0.1...4

    /// Video / playback frame rate for a speed factor.
    static func framesPerSecond(speed: Double) -> Int {
        max(1, min(60, Int((basePlaybackFPS * speed).rounded())))
    }

    /// Real seconds per simulated second at this speed (slow-motion factor).
    private var slowMotionFactor: Double {
        guard result.frames.count > 1 else { return 0 }
        let simulatedPerFrame = (result.frames.last!.time - result.frames.first!.time) / Double(result.frames.count - 1)
        return 1 / (Double(Self.framesPerSecond(speed: speed)) * max(simulatedPerFrame, 1e-12))
    }

    var body: some View {
        let frame = result.frames[min(frameIndex, result.frames.count - 1)]
        VStack(alignment: .leading, spacing: 8) {
            Picker("Show", selection: $mode) {
                ForEach(RocketJetDisplayMode.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 520)

            ZStack(alignment: .top) {
                Color(red: 0.05, green: 0.09, blue: 0.20)
                if let image {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(RocketJetComposite.aspectRatio(result), contentMode: .fit)
                }
                HStack {
                    Text(verbatim: "SIMULATION")
                    Spacer()
                    Text(String(format: "T+ %.2f ms", frame.time * 1000))
                }
                .font(.system(.caption, design: .monospaced).weight(.medium))
                .foregroundStyle(.white.opacity(0.85))
                .padding(10)
            }
            .aspectRatio(RocketJetComposite.aspectRatio(result), contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 8))

            if let scale = result.scale(for: mode) {
                RocketFieldLegend(scale: scale) { RocketJetColor.color(mode, $0) }
                    .frame(maxWidth: 520)
            }

            HStack(spacing: 22) {
                readout("THRUST", String(format: "%.1f", result.thrust(at: frame) / 1000), "kN")
                readout("MACH", String(format: "%.2f", result.exitMach), "")
                readout("Pc", String(format: "%.2f", result.chamberPressurePa * frame.pressureFraction / 1e6), "MPa")
                readout("CHAMBER", String(format: "%.0f", result.chamberTemperatureKelvin * frame.temperatureFraction), "K")
                if frame.igniterFraction > 0.01 {
                    Text(verbatim: "IGNITER").font(.system(.caption, design: .monospaced)).foregroundStyle(.green)
                }
            }

            HStack(spacing: 10) {
                Button {
                    if frameIndex >= result.frames.count - 1 { frameIndex = 0 }
                    isPlaying.toggle()
                } label: {
                    Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                        .accessibilityLabel(isPlaying ? L("Pause") : L("Play"))
                }
                Slider(
                    value: Binding(get: { Double(frameIndex) }, set: { frameIndex = Int($0.rounded()); isPlaying = false }),
                    in: 0...Double(max(1, result.frames.count - 1))
                )
                Text(verbatim: "\(frameIndex + 1)/\(result.frames.count)")
                    .font(.caption.monospacedDigit())
                    .frame(width: 70, alignment: .trailing)
                Button {
                    isExporting = true
                    Task {
                        await model.exportRocketJetMP4(mode: mode, framesPerSecond: Self.framesPerSecond(speed: speed))
                        isExporting = false
                    }
                } label: {
                    Label("Export MP4…", systemImage: "film")
                }
                .disabled(isExporting)
                .fieldInfo(L("Writes all frames of the current view (visual, temperature, velocity, pressure or schlieren) with chamber and nozzle as an H.264 video into the project's exports folder. The frame rate follows the playback speed."))
                Button {
                    isExporting = true
                    Task {
                        await model.exportAllRocketJetMP4s(framesPerSecond: Self.framesPerSecond(speed: speed))
                        isExporting = false
                    }
                } label: {
                    Label("Export all views", systemImage: "film.stack")
                }
                .disabled(isExporting || model.projectBundleURL == nil)
                .help(L("One MP4 each for visual, temperature, velocity, pressure and schlieren, into exports/Rocket. Also available on the phone."))
            }
            HStack(spacing: 10) {
                Image(systemName: "tortoise")
                    .foregroundStyle(.secondary)
                Slider(
                    value: Binding(get: { log(speed) }, set: { speed = exp($0) }),
                    in: log(Self.speedRange.lowerBound)...log(Self.speedRange.upperBound)
                )
                .frame(maxWidth: 260)
                Image(systemName: "hare")
                    .foregroundStyle(.secondary)
                Text(String(
                    format: L("Speed ×%.2f · %d fps · slow motion 1:%.0f"),
                    speed, Self.framesPerSecond(speed: speed), slowMotionFactor
                ))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .fixedSize()
                Button("1×") { speed = 1 }
                    .controlSize(.small)
            }
            Text(String(format: L("Domain %.2f m × %.2f m (radius), exit radius %.1f mm · mirrored about the axis"),
                        result.domainLength, result.domainRadius, result.exitRadius * 1000))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .onAppear {
            mode = initialMode
            render()
        }
        .onChange(of: frameIndex) { _, _ in render() }
        .onChange(of: mode) { _, _ in render() }
        .task(id: isPlaying) {
            guard isPlaying else { return }
            while !Task.isCancelled, isPlaying {
                try? await Task.sleep(for: .seconds(1 / Double(Self.framesPerSecond(speed: speed))))
                if frameIndex >= result.frames.count - 1 {
                    isPlaying = false
                } else {
                    frameIndex += 1
                }
            }
        }
    }

    private func readout(_ label: String, _ value: String, _ unit: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(verbatim: label).font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
            Text(verbatim: value).font(.system(.title3, design: .monospaced).weight(.semibold))
            if !unit.isEmpty {
                Text(verbatim: unit).font(.system(.caption, design: .monospaced)).foregroundStyle(.orange)
            }
        }
    }

    private func render() {
        let index = min(frameIndex, result.frames.count - 1)
        image = RocketJetComposite.image(frame: result.frames[index], result: result, mode: mode,
                                         scale: RocketJetComposite.viewScale(result))
    }
}

/// Convergence state of a finished run: stop reason, last change and history.
struct RocketJetConvergenceView: View {
    let report: RocketJetConvergenceReport
    let exitRadius: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: report.isConverged ? "checkmark.seal.fill" : (report.stopReason == .fixedDuration ? "clock" : "exclamationmark.triangle.fill"))
                    .foregroundStyle(report.isConverged ? Color.green : (report.stopReason == .fixedDuration ? Color.secondary : Color.orange))
                Text(verbatim: report.stopReason.title)
                    .font(.callout.weight(.semibold))
                if let change = report.finalChange {
                    Text(String(format: L("axis change %.2f %% (tolerance %.1f %%)"), change * 100, report.tolerance * 100))
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                } else {
                    Text("Not enough samples after the start-up ramp to judge steadiness.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            if let fluctuation = report.fluctuation {
                Text(String(
                    format: L("Window %.2f ms · remaining fluctuation on the axis ±%.0f %% (oscillating Mach disk and vortex rings; inviscid flow does not come to rest)"),
                    report.windowDuration * 1000, fluctuation * 100
                ))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
            if !report.shockCellPositions.isEmpty {
                Text(String(
                    format: L("Shock cells on the axis at %@ m (%@ exit Ø)"),
                    report.shockCellPositions.map { RocketFieldScale.format($0) }.joined(separator: " · "),
                    report.shockCellPositions.map { RocketFieldScale.format($0 / max(2 * exitRadius, 1e-9)) }.joined(separator: " · ")
                ))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
            if report.history.count > 1 {
                RocketJetConvergenceChart(report: report)
                    .frame(maxWidth: 520)
                    .frame(height: 70)
            }
        }
    }
}

/// Windowed change over time on a log scale, with the tolerance as a dashed line.
private struct RocketJetConvergenceChart: View {
    let report: RocketJetConvergenceReport

    var body: some View {
        Canvas { context, size in
            let points = report.history
            guard let t0 = points.first?.time, let t1 = points.last?.time, t1 > t0 else { return }
            let values = points.map { max(1e-4, $0.change) } + [report.tolerance]
            let lo = log10(values.min()!) - 0.2, hi = log10(values.max()!) + 0.2
            func y(_ v: Double) -> CGFloat { size.height * CGFloat(1 - (log10(max(1e-4, v)) - lo) / max(1e-9, hi - lo)) }
            func x(_ t: Double) -> CGFloat { size.width * CGFloat((t - t0) / (t1 - t0)) }
            var line = Path()
            for (k, point) in points.enumerated() {
                let pt = CGPoint(x: x(point.time), y: y(point.change))
                if k == 0 { line.move(to: pt) } else { line.addLine(to: pt) }
            }
            var limit = Path()
            limit.move(to: CGPoint(x: 0, y: y(report.tolerance)))
            limit.addLine(to: CGPoint(x: size.width, y: y(report.tolerance)))
            context.stroke(limit, with: .color(.green.opacity(0.7)), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
            context.stroke(line, with: .color(.accentColor), lineWidth: 1.5)
        }
        .background(Color.secondary.opacity(0.06))
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .accessibilityLabel(Text("Axis change over time"))
    }
}
