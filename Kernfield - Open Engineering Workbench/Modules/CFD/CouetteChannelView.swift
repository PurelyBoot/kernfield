//
//  CouetteChannelView.swift
//  Kernfield - Open Engineering Workbench
//
//  Workflow pages of the geometry-free Couette-Poiseuille channel. Settings
//  live in `cfdSettings.channel` and are saved with the project.
//

import AppKit
import Charts
import SwiftUI

private func channelNumber(_ title: String, value: Binding<Double>) -> some View {
    VStack(alignment: .leading) {
        Text(title).font(.caption)
        TextField(title, value: value, format: .number).textFieldStyle(.roundedBorder)
    }
    .frame(maxWidth: 160)
}

private func channelInteger(_ title: String, value: Binding<Int>) -> some View {
    VStack(alignment: .leading) {
        Text(title).font(.caption)
        TextField(title, value: value, format: .number).textFieldStyle(.roundedBorder)
    }
    .frame(maxWidth: 160)
}

/// Step 2 for the channel: dimensions of the domain (no geometry import).
struct CouetteChannelDomainPage: View {
    @Environment(WorkbenchModel.self) private var model

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 16) {
            GroupBox("Channel domain") {
                VStack(alignment: .leading, spacing: 10) {
                    Text("No geometry: the domain is the channel itself. X = flow direction, Y = height between the walls, Z = depth with exactly one cell and empty faces (2D).")
                        .foregroundStyle(.secondary)
                    if model.experienceSettings.level == .basic {
                        CFDBasicChoice(title: L("Standard channel"), detail: L("20 mm long · 1 mm high"), symbol: "rectangle.split.1x2", selected: model.cfdSettings.channel.lengthMillimetres == 20 && model.cfdSettings.channel.heightMillimetres == 1 && model.cfdSettings.channel.depthMillimetres == 10) {
                            model.cfdSettings.channel.lengthMillimetres = 20
                            model.cfdSettings.channel.heightMillimetres = 1
                            model.cfdSettings.channel.depthMillimetres = 10
                        }
                        Text("Exact dimensions are available in Advanced mode.").font(.caption).foregroundStyle(.secondary)
                    } else {
                    HStack {
                        channelNumber(L("Length L [mm]"), value: $model.cfdSettings.channel.lengthMillimetres)
                        channelNumber(L("Height h [mm]"), value: $model.cfdSettings.channel.heightMillimetres)
                        channelNumber(L("Depth [mm]"), value: $model.cfdSettings.channel.depthMillimetres)
                    }
                    }
                    if model.experienceSettings.level != .basic {
                        Text(String(format: "L/h = %.3g", model.cfdSettings.channel.lengthMillimetres / max(model.cfdSettings.channel.heightMillimetres, 1e-9)))
                            .font(.caption.monospaced()).foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
            }
            if let error = model.cfdSettings.channel.validationMessage {
                Text(error).foregroundStyle(.red)
            }
            CFDStepFooter()
        }
    }
}

/// Step 3 for the channel, grouped like the external setup.
struct CouetteChannelSetupPage: View {
    @Environment(WorkbenchModel.self) private var model

    var body: some View {
        @Bindable var model = model
        let channel = model.cfdSettings.channel
        let expert = model.experienceSettings.level != .basic
        VStack(alignment: .leading, spacing: 16) {
            GroupBox("1 · Fluid & physics") {
                VStack(alignment: .leading, spacing: 10) {
                    if expert {
                    HStack {
                        channelNumber(L("Temperature [°C]"), value: $model.cfdSettings.channel.temperatureCelsius)
                        channelNumber(L("Inlet pressure [Pa]"), value: $model.cfdSettings.channel.inletPressurePascal)
                        channelNumber(L("Dynamic viscosity μ [Pa·s]"), value: $model.cfdSettings.channel.dynamicViscosity)
                    }
                    }
                    if expert { Text(String(format: "Luft, ideales Gas: ρ = %.4f kg/m³ · ν = %.3g m²/s · Re(h) ≈ %.0f",
                                channel.density, channel.kinematicViscosity, channel.reynoldsNumber))
                        .font(.caption.monospaced()).foregroundStyle(.secondary)
                    }
                    Text("Air · changing flow").foregroundStyle(.secondary)
                    if expert { LabeledContent("Simulation type", value: L("transient · incompressible · laminar (icoFoam)")) }
                }
                .padding(.vertical, 4)
            }

            GroupBox("2 · Boundary conditions") {
                VStack(alignment: .leading, spacing: 10) {
                    if !expert {
                        ForEach(CouetteChannelPreset.allCases.filter { $0 != .custom }) { preset in
                            CFDBasicChoice(title: preset.title, detail: basicPresetDescription(preset), symbol: "water.waves", selected: channel.preset == preset) {
                                model.cfdSettings.channel.apply(preset)
                            }
                        }
                    } else {
                    Picker("Experiment", selection: Binding(
                        get: { model.cfdSettings.channel.preset },
                        set: { model.cfdSettings.channel.apply($0) }
                    )) {
                        ForEach(CouetteChannelPreset.allCases.filter { expert || $0 != .custom }) {
                            Text($0.title).tag($0)
                        }
                    }
                    .frame(maxWidth: 360)
                    let editable = expert && channel.preset == .custom
                    HStack {
                        channelNumber(L("Lower wall [m/s]"), value: $model.cfdSettings.channel.lowerWallSpeed)
                        channelNumber(L("Upper wall [m/s]"), value: $model.cfdSettings.channel.wallSpeed)
                        channelNumber(L("Pressure drop Δp [Pa]"), value: $model.cfdSettings.channel.pressureDropPascal)
                    }
                    .disabled(!editable)
                    Text(editable
                         ? L("Custom values: both wall speeds (also negative) and pressure drop.")
                         : expert ? L("Choose “Custom (expert)” to enter both wall speeds and pressure drop.")
                                  : L("Presets only; switch to the Expert interface depth for custom values."))
                        .font(.caption).foregroundStyle(.secondary)
                    }
                    if expert { Text("Lower and upper wall: fixed velocity · inlet/outlet: fixed pressure, pressureInletOutletVelocity · front/back: empty.")
                        .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
            }

            GroupBox("3 · Mesh") {
                VStack(alignment: .leading, spacing: 8) {
                    if !expert {
                        CFDBasicChoice(title: L("Quick mesh"), detail: L("Faster first result"), symbol: "square.grid.2x2", selected: channel.cellsX == 100 && channel.cellsY == 8) {
                            model.cfdSettings.channel.cellsX = 100
                            model.cfdSettings.channel.cellsY = 8
                        }
                        CFDBasicChoice(title: L("Detailed mesh"), detail: L("More detail"), symbol: "square.grid.3x3", selected: channel.cellsX == 200 && channel.cellsY == 10) {
                            model.cfdSettings.channel.cellsX = 200
                            model.cfdSettings.channel.cellsY = 10
                        }
                    } else {
                    HStack {
                        channelInteger(L("Cells X"), value: $model.cfdSettings.channel.cellsX)
                        channelInteger(L("Cells Y"), value: $model.cfdSettings.channel.cellsY)
                        LabeledContent("Cells Z", value: "1 · empty")
                    }
                    }
                    if expert { Text(String(format: "Δx = %.3g mm · Δy = %.3g mm · %d cells",
                                channel.lengthMillimetres / Double(max(channel.cellsX, 1)),
                                channel.heightMillimetres / Double(max(channel.cellsY, 1)),
                                channel.cellsX * channel.cellsY))
                        .font(.caption.monospaced()).foregroundStyle(.secondary) }
                }
                .padding(.vertical, 4)
            }

            if expert { GroupBox("4 · Numerics") {
                VStack(alignment: .leading, spacing: 8) {
                    if expert { channelNumber(L("End time [s]"), value: $model.cfdSettings.channel.endTime) }
                    Text(String(format: "Δt = %.3g s (CFL ≤ 0,5) · %.0f steps · h²/ν = %.3g s · 10 writes",
                                channel.timeStep, channel.endTime / channel.timeStep, channel.diffusionTime))
                        .font(.caption.monospaced()).foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            }

            }
            if expert { GroupBox("5 · Reference values") {
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                    GridRow {
                        Text("u_max (analytical)").foregroundStyle(.secondary)
                        Text(String(format: "%.4g m/s", channel.maximumSpeed))
                    }
                    GridRow {
                        Text("Profile").foregroundStyle(.secondary)
                        Text(verbatim: "u(y) = U₀·(1 − y/h) + U₁·y/h + Δp·h²/(2μL)·(y/h)(1 − y/h)").font(.body.monospaced())
                    }
                }
                .padding(.vertical, 4)
            }

            }
            if let error = channel.validationMessage {
                Text(error).foregroundStyle(.red)
            }
            CFDStepFooter(canContinue: true)
        }
    }
}

private func basicPresetDescription(_ preset: CouetteChannelPreset) -> String {
    switch preset {
    case .couette: return L("Upper wall moves")
    case .poiseuille: return L("Pressure drives the flow")
    case .combined: return L("Moving wall and pressure drive the flow")
    case .opposing: return L("Wall moves against the pressure flow")
    case .custom: return L("Custom values")
    }
}

private struct ChannelProgress: View {
    @Environment(WorkbenchModel.self) private var model
    var body: some View {
        if model.isComputeBusy || model.isSimulationRunning {
            ProgressView(value: min(max(model.computeProgress, 0.01), 1.0))
        }
        if !model.cfdChannelStatus.isEmpty {
            Text(model.cfdChannelStatus).font(.caption).textSelection(.enabled)
        }
    }
}

private struct ChannelMissingCase: View {
    @Environment(WorkbenchModel.self) private var model
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !model.cfdChannelUnavailablePath.isEmpty {
                Text(L("Recorded channel case is unavailable: \(model.cfdChannelUnavailablePath). Use “Reconnect latest channel case…” or create a new case."))
                    .foregroundStyle(.orange)
                    .textSelection(.enabled)
            } else {
                Text("No channel case yet.").foregroundStyle(.orange)
            }
            HStack {
                Button("Open Case page") { model.cfdStep = .caseFolder }
                Button("Reconnect latest channel case…", systemImage: "link") {
                    model.reconnectLatestChannelCase()
                }
                .disabled(model.computeSettings.macPath.isEmpty)
            }
        }
    }
}

struct CouetteChannelMeshPage: View {
    @Environment(WorkbenchModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            GroupBox("Mesh") {
                VStack(alignment: .leading, spacing: 10) {
                    Text("blockMesh writes one hexahedral block; checkMesh verifies it. No snappyHexMesh, no refinement.")
                        .foregroundStyle(.secondary)
                    if model.cfdChannelCasePath.isEmpty {
                        ChannelMissingCase()
                    } else {
                        LabeledContent("Case path", value: model.cfdChannelCasePath)
                        if let stored = model.cfdChannelCaseSettings {
                            LabeledContent("Cells", value: "\(stored.cellsX) × \(stored.cellsY) × 1")
                        }
                        LabeledContent("Status", value: model.cfdChannelHasMesh ? L("Mesh present") : L("No mesh yet."))
                        Button("Generate mesh", systemImage: "square.grid.3x3") {
                            Task { await model.meshChannelCase() }
                        }
                        .disabled(model.isComputeBusy || model.isSimulationRunning)
                        .keyboardShortcut(.defaultAction)
                    }
                    ChannelProgress()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 4)
            }
            CFDStepFooter(canContinue: !model.cfdChannelCasePath.isEmpty)
        }
    }
}

struct CouetteChannelRunPage: View {
    @Environment(WorkbenchModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            GroupBox("Run") {
                VStack(alignment: .leading, spacing: 10) {
                    if model.cfdChannelCasePath.isEmpty {
                        ChannelMissingCase()
                    } else {
                        let stored = model.cfdChannelCaseSettings ?? model.cfdSettings.channel
                        LabeledContent("Solver", value: "icoFoam")
                        LabeledContent("End time", value: String(format: "%.4g s · Δt %.3g s", stored.endTime, stored.timeStep))
                        HStack {
                            Button("Start icoFoam", systemImage: "play.fill") {
                                Task {
                                    await model.runChannelCase()
                                    if model.cfdChannelProfile != nil { model.cfdStep = .export }
                                }
                            }
                            .disabled(model.isComputeBusy || model.isSimulationRunning)
                            .keyboardShortcut(.defaultAction)
                            Button("Show in Finder") {
                                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: model.cfdChannelCasePath)])
                            }
                        }
                        if !model.cfdChannelHasMesh {
                            Text("The mesh is generated automatically before the solve.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    ChannelProgress()
                    if !model.cfdChannelCasePath.isEmpty {
                        Divider()
                        // The channel has no forceCoeffs; the monitor still shows compute time and log health.
                        SolverRunMonitorView(
                            casePath: model.cfdChannelCasePath,
                            solvers: ["icoFoam"],
                            isTransient: true,
                            isRunning: model.isSimulationRunning,
                            courantLimit: 1,
                            expectsForces: false
                        )
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 4)
            }
            CFDStepFooter(canContinue: !model.cfdChannelCasePath.isEmpty)
        }
    }
}

struct CouetteChannelResultsPage: View {
    @Environment(WorkbenchModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            GroupBox("Velocity profile u(y)") {
                VStack(alignment: .leading, spacing: 10) {
                    if let profile = model.cfdChannelProfile {
                        Text(String(format: L("t = %.4g s · column at x = %.0f %% L · max deviation from analytical: %.2f %%"),
                                    profile.time, profile.columnXFraction * 100, profile.maximumRelativeError * 100))
                            .font(.caption.monospaced())
                        Text(L("Axes · u [m/s] · y/h [–] · source: latest time directory U"))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        profileChart(profile)
                            .frame(height: 320)
                        profileTable(profile)
                    } else {
                        Text("No profile loaded. Run icoFoam, then load the latest time step.")
                            .foregroundStyle(.secondary)
                    }
                    HStack {
                        Button("Load latest time step", systemImage: "arrow.clockwise") { model.loadChannelProfile() }
                            .disabled(model.cfdChannelCasePath.isEmpty)
                        if model.cfdChannelCasePath.isEmpty { ChannelMissingCase() }
                    }
                    ChannelProgress()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 4)
            }

            if !model.cfdChannelCasePath.isEmpty {
                GroupBox(L("Result charts")) {
                    CFDResultChartsView(
                        casePath: model.cfdChannelCasePath,
                        solvers: ["icoFoam"],
                        isTransient: true,
                        expectsForces: false
                    )
                    .padding(.vertical, 4)
                }
            }
            CFDStepFooter()
        }
    }

    /// Wall-normal profile: y/h on the vertical axis, u on the horizontal one.
    /// Analytical = line, simulated = points, so the series differ by mark too.
    private func profileChart(_ profile: CouetteProfileResult) -> some View {
        let analytical = (0...50).map { i -> (Double, Double) in
            let eta = Double(i) / 50
            let s = model.cfdChannelCaseSettings ?? model.cfdSettings.channel
            return (eta, s.velocity(yFraction: eta))
        }
        return Chart {
            ForEach(analytical, id: \.0) { point in
                LineMark(x: .value("u [m/s]", point.1), y: .value("y/h", point.0), series: .value("Series", "analytical"))
                    .foregroundStyle(by: .value("Series", L("Analytical")))
                    .lineStyle(StrokeStyle(lineWidth: 2))
            }
            ForEach(profile.points) { point in
                PointMark(x: .value("u [m/s]", point.simulated), y: .value("y/h", point.yFraction))
                    .foregroundStyle(by: .value("Series", L("icoFoam (cell centres)")))
                    .symbolSize(60)
            }
        }
        .chartForegroundStyleScale([L("Analytical"): Color.secondary, L("icoFoam (cell centres)"): Color.accentColor])
        .chartXAxisLabel("u [m/s]")
        .chartYAxisLabel("y/h")
        .chartYScale(domain: 0...1)
        .chartLegend(position: .top, alignment: .leading)
    }

    private func profileTable(_ profile: CouetteProfileResult) -> some View {
        DisclosureGroup("Table") {
            Grid(alignment: .trailing, horizontalSpacing: 18, verticalSpacing: 3) {
                GridRow {
                    Text("y/h"); Text("u sim [m/s]"); Text("u ana [m/s]"); Text("Δ [m/s]")
                }
                .font(.caption.weight(.semibold))
                ForEach(profile.points) { p in
                    GridRow {
                        Text(String(format: "%.3f", p.yFraction))
                        Text(String(format: "%.5g", p.simulated))
                        Text(String(format: "%.5g", p.analytical))
                        Text(String(format: "%+.3g", p.simulated - p.analytical))
                    }
                    .font(.caption.monospaced())
                }
            }
        }
    }
}
