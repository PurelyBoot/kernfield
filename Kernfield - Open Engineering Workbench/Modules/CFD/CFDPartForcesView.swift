//
//  CFDPartForcesView.swift
//  Kernfield - Open Engineering Workbench
//

import SwiftUI
import UniformTypeIdentifiers
import simd

/// What every assembly contributes to drag, downforce and balance.
struct CFDPartForcesView: View {
    @Environment(WorkbenchModel.self) private var model
    let casePath: String
    let forces: ForceCoefficientsResult

    private enum Quantity: String, CaseIterable, Identifiable {
        case downforce, drag
        var id: String { rawValue }
        var title: String { self == .drag ? L("Drag") : L("Downforce") }
    }

    @State private var loads: CFDSurfaceLoads?
    @State private var message: String?
    @State private var needsSurface = false
    @State private var isBusy = false
    @State private var quantity = Quantity.downforce
    @State private var showsRegions = false
    @State private var open: Set<String> = []

    private struct Request: Equatable { var path: String; var geometry: String; var solved: Date? }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Forces per assembly").font(.headline)
                    .fieldInfo(L("Pressure and friction summed over the wall faces of every part. Parts come from the STEP assembly, else from separate bodies of the geometry, or from boxes you draw."))
                Spacer()
                if isBusy { ProgressView().controlSize(.small) }
            }
            if let loads { result(loads, loads.breakdown(model.cfdSettings.forceBreakdown)) }
            if needsSurface {
                Button("Evaluate forces per assembly", systemImage: "square.stack.3d.up") { Task { await run { try await model.cfdSurfaceLoads(casePath: casePath) } } }
                    .disabled(isBusy || model.isComputeBusy || model.isSimulationRunning)
                    .accessibilityIdentifier("cfd.partForces.evaluate")
            }
            if let message { Text(message).font(.caption).foregroundStyle(.orange) }
        }
        .task(id: Request(path: casePath, geometry: model.importedGeometryPath, solved: forces.modifiedAt)) {
            loads = nil
            message = nil
            let surface = OpenFOAMSurfacePreviewPipeline.findPreferredSurfaceVTK(in: casePath)
            let written = (try? surface?.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            // A surface from before the last run would show old forces.
            needsSurface = written.map { $0 < forces.modifiedAt ?? .distantPast } ?? true
            if !needsSurface { await run { try await model.cfdSurfaceLoads(casePath: casePath, exports: false) } }
        }
    }

    private func run(_ work: () async throws -> CFDSurfaceLoads) async {
        isBusy = true
        defer { isBusy = false }
        do {
            let result = try await work()
            guard !Task.isCancelled else { return }
            loads = result
            needsSurface = false
            message = nil
        } catch is CancellationError {
        } catch { message = error.localizedDescription }
    }

    // MARK: Result

    @ViewBuilder
    private func result(_ loads: CFDSurfaceLoads, _ b: CFDForceBreakdown) -> some View {
        let groups = b.groups
        if groups.count < 2 {
            Text(loads.partSource == .bodies
                 ? L("The geometry is one body without named parts. Draw boxes around its assemblies, or import the STEP assembly again so that its part names are kept.")
                 : L("All parts belong to one group. Assign groups below."))
                .font(.caption).foregroundStyle(.secondary)
        } else {
            Picker("Quantity", selection: $quantity) { ForEach(Quantity.allCases) { Text($0.title).tag($0) } }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
            let figure = PlotFigure(title: L("\(quantity.title) per assembly"), xLabel: "\(quantity.title) [N]", yLabel: "",
                                    bars: groups.prefix(12).map { .init(name: $0.name, value: value($0.sum, b)) })
            PlotFigureChart(figure: figure)
        }
        table(loads, b, groups)
        closure(loads, b)
        axles
        DisclosureGroup(L("Force along the length")) {
            let figure = along(b)
            PlotFigureChart(figure: figure).frame(height: 200)
            HStack {
                Text("Sum of all forces from the nose up to each position. A steep part of the curve is where the force arises.").font(.caption).foregroundStyle(.secondary)
                Spacer()
                PlotExportMenu(figure: figure, name: "force-along-length", directory: model.cfdExportsDirectoryURL)
            }
        }
        DisclosureGroup(L("Boxes for assemblies"), isExpanded: $showsRegions) { CFDForceRegionEditor().padding(.top, 6) }
    }

    private func value(_ s: CFDForceSum, _ b: CFDForceBreakdown) -> Double { quantity == .drag ? b.drag(s) : -b.lift(s) }

    private func along(_ b: CFDForceBreakdown) -> PlotFigure {
        PlotFigure(title: L("Force along the length"), xLabel: L("Position along the flow [mm]"), yLabel: L("Summed force [N]"), series: [
            .init(name: L("Drag"), points: b.stations.map { SIMD2($0.position, $0.drag) }),
            .init(name: L("Downforce"), points: b.stations.map { SIMD2($0.position, -$0.lift) }, isDashed: true),
        ])
    }

    private func table(_ loads: CFDSurfaceLoads, _ b: CFDForceBreakdown, _ groups: [CFDForceBreakdown.Group]) -> some View {
        let total = b.total, names = Set(groups.map(\.name)).union(CFDVehicleGroup.allCases.map(\.title)).sorted()
        return VStack(alignment: .leading, spacing: 6) {
            Grid(alignment: .trailing, horizontalSpacing: 14, verticalSpacing: 4) {
                GridRow {
                    Text("Assembly").gridColumnAlignment(.leading)
                    Text("Drag [N]"); Text("Downforce [N]"); Text("CdA [m²]"); Text("ClA [m²]"); Text("Centre of pressure [mm]"); Text("Front [N]"); Text("Rear [N]")
                }
                .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                ForEach(groups) { group in
                    row(group.name, group.sum, b, isStrong: true, toggles: group.parts.count > 1 || !(group.parts.first?.isRegion ?? true))
                    if open.contains(group.name) {
                        ForEach(group.parts.prefix(25)) { part in row(part.name, part.sum, b, isStrong: false, part: part.isRegion ? nil : part, groups: names) }
                        if group.parts.count > 25 {
                            GridRow { Text(L("\(group.parts.count - 25) smaller parts are in the CSV file.")).font(.caption).foregroundStyle(.secondary).gridCellColumns(8) }
                        }
                    }
                }
                Divider()
                row(L("Total"), total, b, isStrong: true)
            }
            .monospacedDigit()
            HStack {
                Text(b.isHalfModel ? L("Half model: forces are doubled to the whole vehicle.") : L("Downforce is positive downwards. The centre of pressure is where the vertical force acts along the flow axis; it is left out where opposing loads cancel."))
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Export CSV…", systemImage: "square.and.arrow.up") {
                    let axles = model.cfdAxles
                    save(b.csv(ground: axles.ground, frontAxle: axles.front, wheelbase: axles.wheelbase), name: "forces-per-assembly", ext: "csv")
                }
                PlotExportMenu(figure: PlotFigure(title: L("\(quantity.title) per assembly"), xLabel: "\(quantity.title) [N]", yLabel: "",
                                                  bars: groups.prefix(12).map { .init(name: $0.name, value: value($0.sum, b)) }),
                               name: "forces-per-assembly", directory: model.cfdExportsDirectoryURL)
            }
            .controlSize(.small)
        }
    }

    private func row(_ name: String, _ s: CFDForceSum, _ b: CFDForceBreakdown, isStrong: Bool, toggles: Bool = false,
                     part: CFDForceBreakdown.Part? = nil, groups: [String] = []) -> some View {
        let axles = model.cfdAxles
        let load = b.axleLift(s, frontAxle: axles.front, wheelbase: axles.wheelbase, ground: axles.ground)
        func text(_ v: Double?, _ digits: Int = 2) -> Text { Text(v.map { String(format: "%.\(digits)f", $0) } ?? "–") }
        return GridRow {
            HStack(spacing: 4) {
                if toggles {
                    Button { if open.remove(name) == nil { open.insert(name) } } label: { Image(systemName: open.contains(name) ? "chevron.down" : "chevron.right") }
                        .buttonStyle(.borderless)
                        .accessibilityLabel(L("Show the parts of \(name)"))
                }
                Text(name).fontWeight(isStrong ? .medium : .regular).lineLimit(1).truncationMode(.middle)
                    .padding(.leading, isStrong ? 0 : 22)
                if let part {
                    Menu {
                        ForEach(groups, id: \.self) { group in Button(group) { model.cfdSettings.forceBreakdown.groups[part.name] = group } }
                        Divider()
                        Button("Own group") { model.cfdSettings.forceBreakdown.groups[part.name] = part.name }
                        Button("Suggested group") { model.cfdSettings.forceBreakdown.groups[part.name] = nil }
                    } label: { Image(systemName: "folder") }
                        .menuStyle(.borderlessButton).fixedSize()
                        .accessibilityLabel(L("Group of \(part.name)"))
                }
            }
            .frame(maxWidth: 260, alignment: .leading)
            text(b.drag(s)); text(-b.lift(s)); text(b.drag(s) / b.dynamicPressure, 4); text(-b.lift(s) / b.dynamicPressure, 4)
            text(b.centre(s).flow, 0); text(load.map { -$0.front }); text(load.map { -$0.rear })
        }
        .foregroundStyle(isStrong ? Color.primary : Color.secondary)
    }

    /// The parts must add up to what the solver reports for the whole body.
    @ViewBuilder
    private func closure(_ loads: CFDSurfaceLoads, _ b: CFDForceBreakdown) -> some View {
        let scale = loads.dynamicPressure * forces.referenceArea
        let drag = forces.latestCd * scale, lift = forces.latestCl * scale
        let gap = simd_length(SIMD2(b.drag(b.total) - drag, b.lift(b.total) - lift)) / max(simd_length(SIMD2(drag, lift)), 1e-12)
        if !loads.hasFriction {
            HStack {
                Label(String(format: L("Pressure only: this case was solved without wall friction output. Friction adds %.2f N of drag in total."), drag - b.drag(b.total)), systemImage: "info.circle")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Calculate friction") {
                    Task { await run { try await model.computeCFDWallShear(casePath: casePath); return try await model.cfdSurfaceLoads(casePath: casePath, exports: false) } }
                }
                .controlSize(.small).disabled(isBusy || model.isComputeBusy || model.isSimulationRunning)
            }
        } else {
            Label(String(format: L("Sum of the parts: %.2f %% off the solver’s total force."), gap * 100), systemImage: gap < 0.02 ? "checkmark.circle" : "exclamationmark.triangle")
                .font(.caption).foregroundStyle(gap < 0.02 ? Color.secondary : Color.orange)
        }
        if forces.isTimeAveraged {
            Text("The parts show the last written moment, the coefficients above the time average.").font(.caption).foregroundStyle(.secondary)
        }
    }

    private var axles: some View {
        HStack {
            Text("Front axle position [mm]")
            TextField("Front axle position", value: Binding(get: { model.cfdAxles.front }, set: { model.cfdSettings.forceBreakdown.frontAxleMillimetres = $0 }), format: .number.precision(.fractionLength(0...1)))
                .labelsHidden().textFieldStyle(.roundedBorder).frame(width: 90)
            Text("Wheelbase [mm]")
            TextField("Wheelbase", value: Binding(get: { model.cfdAxles.wheelbase }, set: { model.cfdSettings.forceBreakdown.wheelbaseMillimetres = $0 }), format: .number.precision(.fractionLength(0...1)))
                .labelsHidden().textFieldStyle(.roundedBorder).frame(width: 90)
        }
        .font(.caption)
        .help(L("Front and rear show the axle loads each assembly causes, drag included. The parts add up to the total."))
    }

    private func save(_ text: String, name: String, ext: String) {
        do {
            let url = try PreviewCapture.resolveOutputURL(suggestedName: name, ext: ext, exportDirectory: model.cfdExportsDirectoryURL,
                                                          panelTitle: L("Export CSV…"), contentTypes: [.commaSeparatedText])
            try text.write(to: url, atomically: true, encoding: .utf8)
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch { message = error.localizedDescription }
    }
}

/// Boxes that cut a one-piece body into assemblies.
struct CFDForceRegionEditor: View {
    @Environment(WorkbenchModel.self) private var model
    @State private var selected: UUID?

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 8) {
            Text("Faces inside a box count for it, whatever part they belong to. The first box in the list wins.").font(.caption).foregroundStyle(.secondary)
            GeometryPreviewView(
                stlPath: model.importedGeometryPath,
                boxes: model.cfdSettings.forceBreakdown.regions.map { PreviewBox(id: $0.id, name: $0.name, minimum: $0.minimum, maximum: $0.maximum, isSelected: $0.id == selected) },
                onBoxChange: { change in
                    guard let i = model.cfdSettings.forceBreakdown.regions.firstIndex(where: { $0.id == change.id }) else { return }
                    model.cfdSettings.forceBreakdown.regions[i].minimum = change.minimum
                    model.cfdSettings.forceBreakdown.regions[i].maximum = change.maximum
                },
                minimumViewportSize: CGSize(width: 240, height: 200)
            )
            .frame(height: 280)
            Menu("Add box") {
                ForEach(CFDVehicleGroup.allCases) { group in Button(group.title) { add(group.title) } }
                Divider()
                Button("Other") { add(L("Assembly \(model.cfdSettings.forceBreakdown.regions.count + 1)")) }
            }
            .fixedSize()
            ForEach($model.cfdSettings.forceBreakdown.regions) { $region in
                HStack(alignment: .bottom) {
                    Button { selected = selected == region.id ? nil : region.id } label: {
                        Image(systemName: selected == region.id ? "largecircle.fill.circle" : "circle").foregroundStyle(selected == region.id ? Color.orange : Color.secondary)
                    }
                    .buttonStyle(.borderless).accessibilityLabel(L("Select \(region.name)"))
                    TextField("Name", text: $region.name).textFieldStyle(.roundedBorder).frame(width: 130)
                    CFDBoxFields(minimum: $region.minimum, maximum: $region.maximum)
                    Button(role: .destructive) { model.cfdSettings.forceBreakdown.regions.removeAll { $0.id == region.id } } label: {
                        Image(systemName: "minus.circle").accessibilityLabel(L("Remove \(region.name)"))
                    }
                    .buttonStyle(.borderless)
                }
            }
        }
    }

    private func add(_ name: String) {
        guard let body = model.geometryBoundingBox else { return }
        let low = SIMD3(body.minX, body.minY, body.minZ), high = SIMD3(body.maxX, body.maxY, body.maxZ), size = high - low
        var region = CFDForceRegion(name: name, minimum: low - size * 0.01, maximum: high + size * 0.01)
        // A slice of the length to start with, at the end where the assembly usually sits.
        let flow = model.cfdSettings.flowDirection
        let isRear = [CFDVehicleGroup.rearWing.title, CFDVehicleGroup.diffuser.title].contains(name)
        if isRear == (flow.sign > 0) { region.minimum[flow.axis] = high[flow.axis] - size[flow.axis] / 4 } else { region.maximum[flow.axis] = low[flow.axis] + size[flow.axis] / 4 }
        model.cfdSettings.forceBreakdown.regions.append(region)
        selected = region.id
    }
}
