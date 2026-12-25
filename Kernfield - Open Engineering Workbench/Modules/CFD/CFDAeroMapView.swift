//
//  CFDAeroMapView.swift
//  Kernfield - Open Engineering Workbench
//

import Charts
import SwiftUI

/// Inputs of an aero map: attitudes and axle positions.
struct CFDAeroMapSetupView: View {
    @Environment(WorkbenchModel.self) private var model
    @State private var heights = "-10, 0, 10"
    @State private var pitches = "0"
    @State private var yaws = "0"

    private var runs: Int { [heights, pitches, yaws].map { max(1, CFDStudy.parseValues($0).count) }.reduce(1, *) }

    private var obstacle: String? {
        let s = model.cfdSettings
        let yaw = CFDStudy.parseValues(yaws).contains { $0 != 0 }
        if model.importedGeometryPath.isEmpty || model.currentComputationalDomain == nil { return L("Import geometry before defining the computational domain.") }
        if s.caseKind != .externalFlow { return L("An aero map needs the external flow case.") }
        if yaw, s.appliesSymmetryPlane { return L("Yaw needs the full model. Switch off the symmetry plane.") }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 6) {
                GridRow {
                    Text("Ride height change [mm]")
                    TextField("Values", text: $heights).frame(width: 170)
                    Text("Front axle position [mm]")
                    TextField("Front axle position", value: Binding(get: { model.cfdAxles.front }, set: { model.cfdSettings.forceBreakdown.frontAxleMillimetres = $0 }), format: .number.precision(.fractionLength(0...1))).frame(width: 90)
                        .help(L("Coordinate of the front axle along the flow axis in the geometry. Together with the wheelbase it gives the front balance."))
                }
                GridRow {
                    Text("Pitch, nose up [°]")
                    TextField("Values", text: $pitches).frame(width: 170)
                    Text("Wheelbase [mm]")
                    TextField("Wheelbase", value: Binding(get: { model.cfdAxles.wheelbase }, set: { model.cfdSettings.forceBreakdown.wheelbaseMillimetres = $0 }), format: .number.precision(.fractionLength(0...1))).frame(width: 90)
                }
                GridRow {
                    Text("Yaw [°]")
                    TextField("Values", text: $yaws).frame(width: 170)
                }
            }
            .textFieldStyle(.roundedBorder)
            HStack {
                Button("Create aero map", systemImage: "plus.rectangle.on.rectangle", action: create)
                    .disabled(obstacle != nil || model.cfdAxles.wheelbase <= 0)
                Text(L("\(runs) runs")).foregroundStyle(.secondary)
            }
            if let obstacle {
                Label(obstacle, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
            } else if model.cfdSettings.groundMode == .freeFlow {
                Label(L("Without a ground, ride height has no effect. Choose a moving ground in the setup."), systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange)
            }
            Text("Radiators move with the body. Wheels set up as rotating parts stay on the ground and follow only the yaw. Wheels that are not set up as rotating parts move with the body and lift off or sink into the ground.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func create() {
        guard model.currentComputationalDomain != nil else { return }
        let s = model.cfdSettings
        let up = s.effectiveUpDirection
        let setup = CFDAeroMapSetup(frontAxleMillimetres: model.cfdAxles.front, wheelbaseMillimetres: model.cfdAxles.wheelbase,
                                    groundMillimetres: model.cfdAxles.ground,
                                    flowDirection: s.flowDirection, upDirection: up)
        model.setCFDStudy(.aeroMap(rideHeights: CFDStudy.parseValues(heights), pitches: CFDStudy.parseValues(pitches),
                                   yaws: CFDStudy.parseValues(yaws), setup: setup, name: L("Aero map")))
    }
}

/// Curves of the map and the hand-over to the lap simulation.
struct CFDAeroMapResultView: View {
    @Environment(WorkbenchModel.self) private var model
    let map: CFDAeroMap
    @State private var stiffness: Double?
    @State private var note: String?

    private struct Series: Identifiable {
        var id: String
        var points: [CFDAeroMapPoint]
    }

    private var series: [Series] {
        Dictionary(grouping: map.points) { "\(L("pitch")) \(CFDStudy.format($0.pitch))° · \(L("yaw")) \(CFDStudy.format($0.yaw))°" }
            .map { Series(id: $0.key, points: $0.value.sorted { $0.rideHeight < $1.rideHeight }) }
            .sorted { $0.id < $1.id }
    }

    /// Springs of all four corners; tyres and motion ratios are not included.
    private var defaultStiffness: Double {
        2 * (model.formulaStudentSettings.frontSpringRateNPerMM + model.formulaStudentSettings.rearSpringRateNPerMM)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 14) {
                chart(L("ClA [m²], downforce positive")) { $0.clA }
                chart(L("CdA [m²]")) { $0.cdA }
                if map.points.contains(where: { $0.frontBalance != nil }) {
                    chart(L("Front balance [%]")) { ($0.frontBalance ?? .nan) * 100 }
                }
            }
            HStack {
                Text("Heave stiffness [N/mm]")
                TextField("Heave stiffness", value: Binding(get: { stiffness ?? defaultStiffness }, set: { stiffness = $0 }), format: .number.precision(.fractionLength(0...1)))
                    .textFieldStyle(.roundedBorder).labelsHidden().frame(width: 80)
                    .help(L("Vertical stiffness of the whole car on its springs. Downforce compresses them, so the ride height and with it ClA and CdA change with speed."))
                Button("Use in lap time simulation", systemImage: "flag.checkered", action: handOver)
                    .disabled((stiffness ?? defaultStiffness) <= 0)
            }
            groupBalance
            if let note { Text(note).font(.caption).foregroundStyle(.secondary) }
        }
    }

    private func chart(_ title: String, _ value: @escaping (CFDAeroMapPoint) -> Double) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: title).font(.caption).foregroundStyle(.secondary)
            Chart {
                ForEach(series) { line in
                    ForEach(line.points.filter { value($0).isFinite }) { point in
                        LineMark(x: .value(L("Ride height change [mm]"), point.rideHeight), y: .value(title, value(point)))
                        PointMark(x: .value(L("Ride height change [mm]"), point.rideHeight), y: .value(title, value(point)))
                    }
                    .foregroundStyle(by: .value(L("Attitude"), line.id))
                }
            }
            .chartLegend(series.count > 1 ? .visible : .hidden)
            .chartYScale(domain: .automatic(includesZero: false))
            .chartXAxisLabel(L("Ride height change [mm]"))
            .frame(height: 170)
        }
    }

    /// Downforce of every assembly over ride height, straight ahead.
    @ViewBuilder
    private var groupBalance: some View {
        let ids = Set(map.rideHeightLine.map(\.id))
        let jobs = (model.cfdStudy?.jobs ?? []).filter { ids.contains($0.id) && $0.groupLoads != nil }.sorted { ($0.rideHeightMillimetres ?? 0) < ($1.rideHeightMillimetres ?? 0) }
        let strongest = (jobs.first?.groupLoads ?? []).sorted { abs($0.clA) > abs($1.clA) }.prefix(6).map(\.name)
        if jobs.count >= 2, strongest.count >= 2 {
            let figure = PlotFigure(title: L("Downforce per assembly"), xLabel: L("Ride height change [mm]"), yLabel: L("ClA [m²], downforce positive"),
                                    series: strongest.map { name in
                .init(name: name, points: jobs.map { job in SIMD2(job.rideHeightMillimetres ?? 0, job.groupLoads?.first { $0.name == name }.map { -$0.clA } ?? .nan) })
            })
            Text(figure.title).font(.caption).foregroundStyle(.secondary)
            PlotFigureChart(figure: figure).frame(height: 200)
            PlotExportMenu(figure: figure, name: "aero-map-assemblies", directory: model.cfdExportsDirectoryURL)
        }
    }

    private func handOver() {
        guard let table = map.speedTable(heaveStiffness: stiffness ?? defaultStiffness, density: model.cfdSettings.fluidDensity) else { return }
        model.formulaStudentSettings.apply(table)
        let s = model.formulaStudentSettings
        note = L("Taken over at \(CFDStudy.format(FormulaStudentAeroTable.referenceSpeed)) m/s: CdA \(String(format: "%.3f", s.cdA)) m², ClA \(String(format: "%.3f", s.clA)) m², front \(String(format: "%.1f", s.frontAeroBalance * 100)) %. The change with speed is included.")
            + (table.leavesMappedRange ? " " + L("At high speed the car sinks below the ride heights that were run; the last value is kept there.") : "")
    }
}

/// Shown next to CdA and ClA while a map is active.
struct FormulaStudentAeroTableRow: View {
    @Environment(WorkbenchModel.self) private var model

    var body: some View {
        if let table = model.formulaStudentSettings.aeroTable, let last = table.rows.last {
            HStack {
                Label(L("Aero map active: values above apply at \(CFDStudy.format(FormulaStudentAeroTable.referenceSpeed)) m/s; ride height at \(CFDStudy.format(last.speed)) m/s: \(String(format: "%.1f", last.rideHeight)) mm"),
                      systemImage: "wind")
                    .font(.caption)
                Spacer()
                Button("Remove map", role: .destructive) { model.formulaStudentSettings.aeroTable = nil }
                    .controlSize(.small)
            }
        }
    }
}
