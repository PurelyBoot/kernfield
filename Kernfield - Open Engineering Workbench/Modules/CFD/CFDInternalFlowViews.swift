//
//  CFDInternalFlowViews.swift
//  Kernfield - Open Engineering Workbench
//

import SwiftUI

/// Openings of the duct: pick on the model above, set role and value.
struct CFDInternalFlowEditor: View {
    @Environment(WorkbenchModel.self) private var model

    var body: some View {
        @Bindable var model = model
        GroupBox("Openings") {
            VStack(alignment: .leading, spacing: 12) {
                Text("Click the end faces of the duct in the model above. At an open pipe end, click the ring-shaped rim; the opening is closed automatically. Shift-click adds a face to the last opening.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Picker("The geometry is", selection: $model.cfdSettings.internalGeometry) {
                    ForEach(CFDInternalGeometryKind.allCases) { Text(verbatim: $0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 420)
                .help(L("Part with a cavity: walls with thickness, open at the ends. Flow volume: the body fills the space the fluid flows through."))
                HStack {
                    pickButton(.inlet, title: L("Pick inlets"), symbol: "arrow.right.to.line")
                    pickButton(.outlet, title: L("Pick outlets"), symbol: "arrow.right.square")
                }
                ForEach($model.cfdSettings.openings) { $opening in
                    HStack(spacing: 10) {
                        TextField("Name", text: $opening.name).labelsHidden().frame(maxWidth: 160)
                        Picker("Role", selection: Binding(get: { opening.role }, set: { role in
                            guard role != opening.role else { return }
                            opening.role = role
                            opening.value = role == .inlet ? 5 : 0
                        })) {
                            Text(verbatim: CFDOpeningRole.inlet.title).tag(CFDOpeningRole.inlet)
                            Text(verbatim: CFDOpeningRole.outlet.title).tag(CFDOpeningRole.outlet)
                        }
                        .labelsHidden().frame(width: 110)
                        TextField("Value", value: $opening.value, format: .number.precision(.fractionLength(0...3)))
                            .labelsHidden().frame(width: 80)
                            .accessibilityLabel(opening.role == .inlet ? L("Mean velocity [m/s]") : L("Gauge pressure [Pa]"))
                        Text(verbatim: opening.role == .inlet ? "m/s" : "Pa").foregroundStyle(.secondary)
                        if let entry = model.cfdOpeningCheck?.record?.openings.first(where: { $0.name == opening.name }) {
                            Text(String(format: L("%.4g cm² · Dh %.3g mm"), entry.areaSquareMillimetres / 100, entry.hydraulicDiameter))
                                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                        Button("Remove", systemImage: "trash", role: .destructive) {
                            model.cfdSettings.openings.removeAll { $0.id == opening.id }
                        }
                        .labelStyle(.iconOnly).buttonStyle(.borderless)
                    }
                }
                checkStatus
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 4)
        }
        .task(id: model.cfdOpeningKey) {
            // Typing a value should not start a check per keystroke.
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            await model.refreshCFDOpeningCheck()
        }
        .onDisappear { model.cfdOpeningPickRole = nil }
    }

    private func pickButton(_ role: CFDOpeningRole, title: String, symbol: String) -> some View {
        let active = model.cfdOpeningPickRole == role
        return Button(active ? L("Finish picking") : title, systemImage: active ? "checkmark" : symbol) {
            model.cfdOpeningPickRole = active ? nil : role
        }
        .buttonStyle(.bordered)
        .tint(active ? .orange : nil)
        .disabled(model.importedGeometryPath.isEmpty)
    }

    @ViewBuilder
    private var checkStatus: some View {
        if !model.cfdSettings.openings.isEmpty {
            if let check = model.cfdOpeningCheck, check.key == model.cfdOpeningKey {
                if let message = check.errorMessage {
                    Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                } else if let record = check.record {
                    Label(record.allOpeningsConnected ? L("The duct is closed and connects all openings.") : L("The duct is closed, but not every opening was reached in the coarse check."),
                          systemImage: record.allOpeningsConnected ? "checkmark.circle" : "exclamationmark.triangle")
                        .foregroundStyle(record.allOpeningsConnected ? .green : .orange)
                    HStack {
                        if let reynolds = model.cfdDuctReynoldsNumber {
                            Text(verbatim: String(format: "Re = %.0f", reynolds)).monospacedDigit().foregroundStyle(.secondary)
                        }
                        if let narrowest = record.openings.map(\.hydraulicDiameter).min(), model.cfdSettings.cellSizeMillimetres > narrowest / 4 {
                            Button(String(format: L("Set cell size to %.3g mm"), narrowest / 8)) {
                                model.cfdSettings.cellSizeMillimetres = narrowest / 8
                            }
                        }
                    }
                }
            } else {
                Label(L("Checking the duct…"), systemImage: "hourglass").foregroundStyle(.secondary)
            }
        }
    }
}

/// Pressure loss and flow split after a run.
struct CFDInternalFlowResultView: View {
    let result: CFDInternalFlowResult

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Duct result").font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                row(L("Total pressure loss"), String(format: "%.4g Pa", result.totalPressureLoss))
                row(L("Static pressure difference"), String(format: "%.4g Pa", result.staticPressureLoss))
                row(L("Loss coefficient ζ"), String(format: "%.4g", result.lossCoefficient))
                row(L("Volume flow"), String(format: "%.4g m³/s · %.4g l/min", result.volumeFlow, result.volumeFlow * 60_000))
                row(L("Lost flow power"), String(format: "%.4g W", result.lostPower))
            }
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 4) {
                GridRow { Text("Opening"); Text("Flow"); Text("Share"); Text("Velocity"); Text("Pressure") }
                    .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                ForEach(result.openings) { opening in
                    GridRow {
                        Text(verbatim: "\(opening.name) (\(opening.role.title))")
                        Text(verbatim: String(format: "%.4g m³/s", opening.volumeFlow))
                        Text(verbatim: String(format: "%.1f %%", 100 * opening.volumeFlow / result.volumeFlow))
                        Text(verbatim: String(format: "%.3g m/s", opening.meanVelocity))
                        Text(verbatim: String(format: "%.4g Pa", opening.staticPressure))
                    }
                    .monospacedDigit()
                }
            }
            if abs(result.massImbalance) > 0.005 {
                Label(String(format: L("Inflow and outflow differ by %.2f %%. The solution has not converged yet."), 100 * result.massImbalance),
                      systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
        }
    }

    private func row(_ title: String, _ value: String) -> some View {
        GridRow {
            Text(verbatim: title).foregroundStyle(.secondary)
            Text(verbatim: value).monospacedDigit()
        }
    }
}
