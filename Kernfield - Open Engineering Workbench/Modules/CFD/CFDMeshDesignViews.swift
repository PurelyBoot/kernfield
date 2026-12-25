//
//  CFDMeshDesignViews.swift
//  Kernfield - Open Engineering Workbench
//

import SwiftUI
import simd

/// Boxes with finer cells, set in the 3D view or proposed for thin parts.
struct CFDRefinementEditor: View {
    @Environment(WorkbenchModel.self) private var model
    @State private var selected: UUID?
    @State private var isPicking = false
    @State private var firstPick: SIMD3<Double>?
    @State private var thin: [CFDThinPart]?
    @State private var isSearching = false

    private var background: Double { model.cfdSettings.cellSizeMillimetres }

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 10) {
            Text("Cells inside a box are halved once per level. Useful for gaps, wings and the wake.")
                .font(.caption).foregroundStyle(.secondary)
            GeometryPreviewView(
                stlPath: model.importedGeometryPath,
                facePickEnabled: isPicking,
                onTriangleHit: { _, point in picked(SIMD3<Double>(point)) },
                boxes: model.cfdSettings.refinementBoxes.filter { $0.validationMessage == nil }.map {
                    PreviewBox(id: $0.id, name: $0.name, minimum: $0.minimum, maximum: $0.maximum, isSelected: $0.id == selected)
                },
                onBoxChange: { change in
                    guard let i = model.cfdSettings.refinementBoxes.firstIndex(where: { $0.id == change.id }) else { return }
                    model.cfdSettings.refinementBoxes[i].minimum = change.minimum
                    model.cfdSettings.refinementBoxes[i].maximum = change.maximum
                },
                minimumViewportSize: CGSize(width: 240, height: 200)
            )
            .frame(height: 300)
            Text(isPicking
                 ? (firstPick == nil ? L("Click the first corner on the part.") : L("Click the opposite corner on the part."))
                 : L("Select a box in the list and drag its orange handles to change its size."))
                .font(.caption).foregroundStyle(isPicking ? Color.orange : Color.secondary)
            HStack {
                Button("Add box", systemImage: "plus.square.dashed", action: addCentred).accessibilityIdentifier("cfd.refinement.add")
                Button(isPicking ? L("Cancel picking") : L("Box from two points"), systemImage: "point.topleft.down.to.point.bottomright.curvepath") {
                    isPicking.toggle()
                    firstPick = nil
                }
                Button("Find thin parts", systemImage: "rectangle.compress.vertical") { Task { await search() } }
                    .disabled(isSearching)
                    .help(L("Looks through the material from every surface. Works for single-piece bodies and for assemblies."))
                if isSearching { ProgressView().controlSize(.small) }
            }
            thinParts
            ForEach($model.cfdSettings.refinementBoxes) { $box in
                row($box)
                Divider()
            }
        }
    }

    @ViewBuilder
    private var thinParts: some View {
        if let thin {
            if thin.isEmpty {
                Label("Every wall is thick enough for the current cell size.", systemImage: "checkmark.circle").font(.caption).foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    Label(L("\(thin.count) thin regions get fewer than three cells across their thickness."), systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(.orange)
                    ForEach(thin.prefix(12)) { part in
                        HStack {
                            Text(part.name)
                            Text(String(format: L("%.2f mm thick → level %d"), part.thickness, part.level(background: background))).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            Spacer()
                            Button("Refine") { add(part.box(background: background)) }.controlSize(.small)
                        }
                    }
                    Button("Refine all shown") { thin.prefix(12).forEach { add($0.box(background: background)) } }.controlSize(.small)
                }
            }
        }
    }

    private func row(_ box: Binding<CFDRefinementBox>) -> some View {
        let value = box.wrappedValue
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Button { selected = selected == value.id ? nil : value.id } label: {
                    Image(systemName: selected == value.id ? "largecircle.fill.circle" : "circle").foregroundStyle(selected == value.id ? Color.orange : Color.secondary)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(L("Select \(value.name)"))
                TextField("Name", text: box.name).textFieldStyle(.roundedBorder).frame(maxWidth: 180)
                Stepper(value: box.level, in: CFDRefinementBox.levels) {
                    Text(String(format: L("Level %d · cells %.3g mm"), value.level, value.cellSize(background: background))).monospacedDigit()
                }
                let cells = value.cellCount(background: background)
                Text(L("up to \(Int(min(cells, 1e12)).formatted(.number.notation(.compactName))) cells"))
                    .font(.caption).foregroundStyle(cells > 5_000_000 ? Color.orange : Color.secondary)
                Spacer()
                Button(role: .destructive) { model.cfdSettings.refinementBoxes.removeAll { $0.id == value.id } } label: {
                    Image(systemName: "minus.circle").accessibilityLabel(L("Remove \(value.name)"))
                }
                .buttonStyle(.borderless)
            }
            CFDBoxFields(minimum: box.minimum, maximum: box.maximum)
            if let message = value.validationMessage {
                Label(message, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
            }
        }
    }

    private func add(_ box: CFDRefinementBox) {
        model.cfdSettings.refinementBoxes.append(box)
        selected = box.id
        thin?.removeAll { $0.name == box.name && $0.minimum.x >= box.minimum.x && $0.maximum.x <= box.maximum.x }
    }

    private func addCentred() {
        var box = CFDRefinementBox(name: L("Refinement \(model.cfdSettings.refinementBoxes.count + 1)"))
        if let body = model.geometryBoundingBox {
            let low = SIMD3(body.minX, body.minY, body.minZ), high = SIMD3(body.maxX, body.maxY, body.maxZ)
            box.minimum = (low + high) / 2 - (high - low) / 4
            box.maximum = (low + high) / 2 + (high - low) / 4
        }
        add(box)
    }

    private func picked(_ point: SIMD3<Double>) {
        guard let first = firstPick else { firstPick = point; return }
        isPicking = false
        firstPick = nil
        // Points on one face would give a flat box.
        let margin = max(simd_distance(first, point) * 0.1, background / 4)
        add(CFDRefinementBox(name: L("Refinement \(model.cfdSettings.refinementBoxes.count + 1)"),
                             minimum: simd_min(first, point) - margin, maximum: simd_max(first, point) + margin))
    }

    private func search() async {
        isSearching = true
        defer { isSearching = false }
        let path = model.importedGeometryPath, limit = 3 * background / 8
        thin = await Task.detached(priority: .userInitiated) { () -> [CFDThinPart]? in
            guard let mesh = try? STLAnalyzer().parseSTL(at: path) else { return nil }
            let corners = CFDInternalFlowBuilder.triangles(of: mesh).flatMap { [SIMD3<Float>($0.0), SIMD3<Float>($0.1), SIMD3<Float>($0.2)] }
            let parts = CFDBodyParts.assembly(nextTo: path)
            return CFDThinPart.find(in: corners, names: parts.map { parts in { points in parts.parts(at: points.map { $0 / 1000 }).map { parts.names[Int($0)] } } }, limit: limit)
        }.value
    }
}

/// Corners of a box in mm.
struct CFDBoxFields: View {
    @Binding var minimum: SIMD3<Double>
    @Binding var maximum: SIMD3<Double>

    var body: some View {
        HStack(spacing: 12) {
            ForEach(0..<3, id: \.self) { axis in
                field(L("\(["X", "Y", "Z"][axis]) from [mm]"), Binding(get: { minimum[axis] }, set: { minimum[axis] = $0 }))
                field(L("\(["X", "Y", "Z"][axis]) to [mm]"), Binding(get: { maximum[axis] }, set: { maximum[axis] = $0 }))
            }
        }
    }

    private func field(_ title: String, _ value: Binding<Double>) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            TextField(title, value: value, format: .number.precision(.fractionLength(0...3))).labelsHidden().textFieldStyle(.roundedBorder).frame(width: 78)
        }
    }
}

/// Prism layers: standard, or designed for a target y⁺.
struct CFDWallLayerEditor: View {
    @Environment(WorkbenchModel.self) private var model

    var body: some View {
        @Bindable var model = model
        let s = model.cfdSettings, sim = s.asSimulationSettings()
        let turbulence = CFDTurbulenceModel(rawValue: s.turbulenceModel) ?? .kOmegaSST
        VStack(alignment: .leading, spacing: 8) {
            Picker("Boundary layers", selection: $model.cfdSettings.wallLayers.mode) {
                ForEach(CFDWallLayerSettings.Mode.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden().frame(maxWidth: 460)
            .accessibilityIdentifier("cfd.layers.mode")
            if s.wallLayers.mode == .targetYPlus {
                HStack {
                    Text("Target y⁺")
                    TextField("Target y⁺", value: $model.cfdSettings.wallLayers.targetYPlus, format: .number.precision(.fractionLength(0...2)))
                        .labelsHidden().textFieldStyle(.roundedBorder).frame(width: 80)
                    Button("Wall functions (40)") { model.cfdSettings.wallLayers.targetYPlus = 40 }.controlSize(.small)
                    if turbulence == .kOmegaSST {
                        Button("Resolved (1)") { model.cfdSettings.wallLayers.targetYPlus = 1 }.controlSize(.small)
                    }
                }
                if turbulence != .kOmegaSST, turbulence != .laminar, s.wallLayers.targetYPlus < 30 {
                    Label("The wall functions of this model need y⁺ from 30 to 300. A smaller target needs kOmegaSST.", systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(.orange)
                }
                if let design = s.wallLayers.design(velocity: sim.inletVelocity, length: sim.characteristicLength, kinematicViscosity: sim.kinematicViscosity, cellSizeMillimetres: sim.cellSize) {
                    Text(String(format: L("First cell %.3g mm · %d layers · growth %.2g · total %.3g mm"),
                                design.firstHeight * 1000, design.count, design.expansion, design.total * 1000)).monospacedDigit()
                    Text(String(format: L("Estimated boundary layer at the rear: %.3g mm; surface cell %.3g mm."), design.boundaryLayer * 1000, design.surfaceCell * 1000))
                        .font(.caption).foregroundStyle(.secondary)
                    if design.isCoarserThanSurface {
                        Label("The surface cells already reach this y⁺ without layers. A larger cell size or a smaller target makes layers useful.", systemImage: "info.circle")
                            .font(.caption).foregroundStyle(.secondary)
                    } else if design.outerJump > 15 {
                        Label("The surface cells are more than 15 times as high as the last layer. Refine the surface or raise the target.", systemImage: "exclamationmark.triangle")
                            .font(.caption).foregroundStyle(.orange)
                    }
                }
                correction
                Text("The estimate assumes a turbulent flat plate. Wings and gaps see higher speeds: after a run, take over the measured y⁺ and mesh again.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var correction: some View {
        let layers = model.cfdSettings.wallLayers
        if let measured = model.cfdWallResolution.first(where: { $0.patch.hasPrefix("vehicle") })?.average,
           let written = try? model.activeAnalysis(moduleID: "cfd.openfoam")?.preparedConfiguration?.decode(CFDAnalysisSettings.self).wallLayers,
           written.mode == .targetYPlus {
            HStack {
                Text(String(format: L("Last run: y⁺ %.3g at a target of %.3g"), measured, written.targetYPlus)).monospacedDigit()
                Button("Take over") { model.cfdSettings.wallLayers.correct(measuredYPlus: measured, of: written) }.controlSize(.small)
            }
        }
        if layers.correction != 1 {
            HStack {
                Text(String(format: L("Corrected by a factor of %.2f from an earlier run"), layers.correction)).font(.caption)
                Button("Reset") { model.cfdSettings.wallLayers.correction = 1 }.controlSize(.small)
            }
        }
    }
}
