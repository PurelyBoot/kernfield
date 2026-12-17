//
//  BoxChannelView.swift
//  Kernfield - Open Engineering Workbench
//
//  Workflow pages for the freely defined box channel: quick size / cell choices,
//  multi-face selection with a boundary editor sheet, and mesh / run steps.
//  Settings live in `cfdSettings.boxChannel` and survive step changes.
//

import AppKit
import Charts
import SwiftUI

// MARK: - Helpers

private func boxNumberField(
    _ title: String,
    value: Binding<Double>,
    error: String?,
    unit: String = "mm"
) -> some View {
    VStack(alignment: .leading, spacing: 4) {
        Text(title).font(.caption.weight(.semibold))
        TextField(title, value: value, format: .number)
            .textFieldStyle(.roundedBorder)
            .frame(minWidth: 110, maxWidth: 160)
        if let error {
            Text(error).font(.caption2).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
        } else {
            Text(unit).font(.caption2).foregroundStyle(.secondary)
        }
    }
}

private func boxIntegerField(
    _ title: String,
    value: Binding<Int>,
    error: String?
) -> some View {
    VStack(alignment: .leading, spacing: 4) {
        Text(title).font(.caption.weight(.semibold))
        TextField(title, value: value, format: .number)
            .textFieldStyle(.roundedBorder)
            .frame(minWidth: 110, maxWidth: 160)
        if let error {
            Text(error).font(.caption2).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
        }
    }
}

private func boxKindColor(_ kind: CFDBoxBoundaryKind) -> Color {
    switch kind {
    case .inlet: return .blue
    case .outlet: return .green
    case .fixedWall: return .secondary
    case .movingWall: return .orange
    case .slip: return .cyan
    case .symmetry: return .indigo
    case .empty: return .purple.opacity(0.7)
    }
}

// MARK: - Domain (size)

struct BoxChannelDomainPage: View {
    @Environment(WorkbenchModel.self) private var model

    var body: some View {
        @Bindable var model = model
        let box = model.cfdSettings.boxChannel
        VStack(alignment: .leading, spacing: 16) {
            if model.experienceSettings.level.usesSimpleChoices {
                Text(L("Choose a starting shape, then adjust each box dimension below. The preview updates with your choices."))
                    .foregroundStyle(.secondary)
            } else {
                Text(L("Set the box size in millimetres. The preview above updates as you type; values stay when you change steps."))
                    .foregroundStyle(.secondary)
            }

            if model.experienceSettings.level.usesSimpleChoices {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(CFDBoxChannelPreset.allCases) { preset in
                        CFDBasicChoice(
                            title: preset.title,
                            detail: boxPresetDetail(preset),
                            symbol: "cube",
                            selected: boxMatchesPreset(box, preset),
                            accessibilityIdentifier: "boxChannel.preset.\(preset.rawValue)"
                        ) {
                            model.cfdSettings.boxChannel.apply(preset)
                        }
                    }
                }
                Text(L("Choose the length, width and height independently."))
                    .foregroundStyle(.secondary)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 12)], alignment: .leading, spacing: 12) {
                    ForEach(CFDBoxAxis.allCases) { axis in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(sizeTitle(axis)).font(.headline)
                            ForEach(axis.sizeChoices, id: \.self) { value in
                                CFDBasicChoice(
                                    title: "\(value.formatted()) mm",
                                    detail: sizeDetail(axis, value),
                                    symbol: "ruler",
                                    selected: axis.size(in: box) == value,
                                    accessibilityIdentifier: "boxChannel.size.\(axis.rawValue).\(Int(value))"
                                ) {
                                    var updated = model.cfdSettings.boxChannel
                                    axis.setSize(value, in: &updated)
                                    model.cfdSettings.boxChannel = updated
                                }
                                .accessibilityLabel(Text("\(sizeTitle(axis)), \(value.formatted()) mm"))
                            }
                            if !axis.sizeChoices.contains(axis.size(in: box)) {
                                Text("\(L("Custom value:")) \(axis.size(in: box).formatted()) mm")
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                            }
                            if let error = box.sizeValidationError(axis: axis.rawValue) {
                                Text(error).font(.caption).foregroundStyle(.red)
                            }
                        }
                    }
                }
                CaseSimpleModeNote { model.experienceSettings.level = .advanced }
            } else {
                Menu(L("Load channel preset")) {
                    ForEach(CFDBoxChannelPreset.allCases) { preset in
                        Button(preset.title) { model.cfdSettings.boxChannel.apply(preset) }
                    }
                }
                GroupBox(L("Box size [mm]")) {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 16, alignment: .topLeading)], alignment: .leading, spacing: 10) {
                        boxNumberField(
                            L("Length X [mm]"),
                            value: $model.cfdSettings.boxChannel.sizeMillimetres.x,
                            error: box.sizeValidationError(axis: 0)
                        )
                        boxNumberField(
                            L("Width Y [mm]"),
                            value: $model.cfdSettings.boxChannel.sizeMillimetres.y,
                            error: box.sizeValidationError(axis: 1)
                        )
                        boxNumberField(
                            L("Height Z [mm]"),
                            value: $model.cfdSettings.boxChannel.sizeMillimetres.z,
                            error: box.sizeValidationError(axis: 2)
                        )
                    }
                    .padding(.vertical, 4)
                }
            }

            CFDStepFooter(canContinue: (0..<3).allSatisfy { box.sizeValidationError(axis: $0) == nil })
        }
    }
}

private func sizeTitle(_ axis: CFDBoxAxis) -> String {
    switch axis {
    case .x: return L("Length X [mm]")
    case .y: return L("Width Y [mm]")
    case .z: return L("Height Z [mm]")
    }
}

private func sizeDetail(_ axis: CFDBoxAxis, _ value: Double) -> String {
    if value == 1 { return L("Thin direction for a 2D case") }
    switch axis {
    case .x: return L("Flow direction")
    case .y: return L("Side-to-side span")
    case .z: return L("Vertical span")
    }
}

private func boxPresetDetail(_ preset: CFDBoxChannelPreset) -> String {
    switch preset {
    case .duct: return L("100 × 20 × 20 mm · inlet and outlet along X")
    case .pressureDrivenChannel: return L("2D pressure-driven duct · empty Z faces")
    case .lidDrivenCavity: return L("Closed cavity · moving lid on Y max")
    case .couettePoiseuille: return L("20 × 1 × 10 mm · moving wall · 80 Pa pressure drop · simpleFoam")
    }
}

private func boxMatchesPreset(_ box: CFDBoxChannelSettings, _ preset: CFDBoxChannelPreset) -> Bool {
    CFDBoxChannelSettings(preset: preset) == box
}

// MARK: - Setup (cells + walls)

struct BoxChannelSetupPage: View {
    @Environment(WorkbenchModel.self) private var model

    var body: some View {
        @Bindable var model = model
        let box = model.cfdSettings.boxChannel
        let selected = model.cfdBoxChannelSelectedFaces
        VStack(alignment: .leading, spacing: 16) {
            GroupBox(L("1 · Cells")) {
                VStack(alignment: .leading, spacing: 10) {
                    if model.experienceSettings.level.usesSimpleChoices {
                        Text(L("Choose the number of cells for each direction."))
                            .foregroundStyle(.secondary)
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 12)], alignment: .leading, spacing: 12) {
                            ForEach(CFDBoxAxis.allCases) { axis in
                                VStack(alignment: .leading, spacing: 8) {
                                    Text(cellTitle(axis)).font(.headline)
                                    ForEach(axis.cellChoices, id: \.self) { value in
                                        CFDBasicChoice(
                                            title: value.formatted(),
                                            detail: cellDetail(value),
                                            symbol: "square.grid.3x3",
                                            selected: axis.cells(in: box) == value,
                                            accessibilityIdentifier: "boxChannel.cells.\(axis.rawValue).\(value)"
                                        ) {
                                            var updated = model.cfdSettings.boxChannel
                                            axis.setCells(value, in: &updated)
                                            model.cfdSettings.boxChannel = updated
                                        }
                                        .accessibilityLabel(Text("\(cellTitle(axis)), \(value.formatted())"))
                                    }
                                    if !axis.cellChoices.contains(axis.cells(in: box)) {
                                        Text("\(L("Custom value:")) \(axis.cells(in: box).formatted())")
                                            .font(.callout)
                                            .foregroundStyle(.secondary)
                                    }
                                    if let error = box.cellsValidationError(axis: axis.rawValue) {
                                        Text(error).font(.caption).foregroundStyle(.red)
                                    }
                                }
                            }
                        }
                        CaseSimpleModeNote { model.experienceSettings.level = .advanced }
                    } else {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 16, alignment: .topLeading)], alignment: .leading, spacing: 10) {
                            boxIntegerField(L("Cells X"), value: $model.cfdSettings.boxChannel.cellsX, error: box.cellsValidationError(axis: 0))
                            boxIntegerField(L("Cells Y"), value: $model.cfdSettings.boxChannel.cellsY, error: box.cellsValidationError(axis: 1))
                            boxIntegerField(L("Cells Z"), value: $model.cfdSettings.boxChannel.cellsZ, error: box.cellsValidationError(axis: 2))
                        }
                    }
                    Text(String(format: L("%lld cells total"), box.totalCells))
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            }

            GroupBox(L("2 · Walls")) {
                VStack(alignment: .leading, spacing: 10) {
                    Text(L("Select one or more faces here or by clicking them in the 3D preview (rotate it to reach the far side), then open the editor."))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 8)], spacing: 8) {
                        ForEach(CFDBoxFace.allCases) { face in
                            BoxChannelFaceChip(
                                face: face,
                                boundary: box.boundary(face),
                                isSelected: selected.contains(face),
                                errors: box.validationErrors(for: face)
                            ) {
                                model.cfdBoxChannelSelectedFaces = selected.toggling(face)
                            }
                        }
                    }
                    ViewThatFits(in: .horizontal) {
                        HStack {
                            editButton(selected: selected)
                            selectionCount(selected)
                            Spacer()
                            selectionShortcuts(selected: selected)
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                editButton(selected: selected)
                                selectionCount(selected)
                            }
                            HStack { selectionShortcuts(selected: selected) }
                        }
                    }
                    ForEach(selected.sorted(), id: \.self) { face in
                        ForEach(box.validationErrors(for: face), id: \.self) { message in
                            Text(message).font(.caption).foregroundStyle(.red)
                        }
                    }
                }
                .padding(.vertical, 4)
            }

            if !model.experienceSettings.level.usesSimpleChoices {
                GroupBox(box.solver == .icoFoam ? L("3 · Fluid & time") : L("3 · Fluid")) {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 16, alignment: .topLeading)], alignment: .leading, spacing: 10) {
                        boxNumberField(L("Density ρ [kg/m³]"), value: $model.cfdSettings.boxChannel.density, error: nil, unit: "kg/m³")
                        boxNumberField(L("Viscosity μ [Pa·s]"), value: $model.cfdSettings.boxChannel.dynamicViscosity, error: nil, unit: "Pa·s")
                        if box.solver == .icoFoam {
                            boxNumberField(L("End time [s]"), value: $model.cfdSettings.boxChannel.endTime, error: nil, unit: "s")
                        }
                    }
                    .padding(.vertical, 4)
                }
            }

            GroupBox(L("4 · Solver & discretization")) {
                VStack(alignment: .leading, spacing: 10) {
                    Picker(L("Solver"), selection: $model.cfdSettings.boxChannel.solver) {
                        Text("icoFoam · transient").tag(CFDSolverType.icoFoam)
                        Text("simpleFoam · steady").tag(CFDSolverType.simpleFoam)
                    }
                    .pickerStyle(.menu)
                    if box.solver == .simpleFoam {
                        Picker(L("div(phi,U)"), selection: $model.cfdSettings.boxChannel.convectionScheme) {
                            ForEach(CFDBoxConvectionScheme.allCases) { scheme in
                                Text(scheme.title).tag(scheme)
                            }
                        }
                        .pickerStyle(.menu)
                        Toggle("SIMPLEC (consistent)", isOn: $model.cfdSettings.boxChannel.simpleConsistent)
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12)], alignment: .leading) {
                            boxIntegerField(L("Iterations"), value: $model.cfdSettings.boxChannel.iterations, error: nil)
                            boxNumberField(L("p residual"), value: $model.cfdSettings.boxChannel.pressureResidual, error: nil, unit: "")
                            boxNumberField(L("U residual"), value: $model.cfdSettings.boxChannel.velocityResidual, error: nil, unit: "")
                            boxNumberField(L("p relaxation"), value: $model.cfdSettings.boxChannel.pressureRelaxation, error: nil, unit: "")
                            boxNumberField(L("U relaxation"), value: $model.cfdSettings.boxChannel.velocityRelaxation, error: nil, unit: "")
                        }
                        Text(L("For a controlled comparison, create one case per scheme. The mesh and boundary values remain editable above."))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
            }

            ForEach(Array(box.warnings.prefix(3)), id: \.self) { warning in
                Label(warning, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            if !model.cfdChannelCasePath.isEmpty,
               let stored = CFDBoxChannelCase.storedSettings(at: URL(fileURLWithPath: model.cfdChannelCasePath)),
               stored != box, box.solver == .simpleFoam {
                Button("Apply solver controls to existing case", systemImage: "square.and.arrow.down") {
                    do {
                        try CFDBoxChannelCase.updateSolverSettings(
                            at: URL(fileURLWithPath: model.cfdChannelCasePath), settings: box)
                        model.cfdChannelStatus = L("Solver controls updated. Continue the existing case from latestTime.")
                    } catch { model.cfdChannelStatus = error.localizedDescription }
                }
                .disabled(model.isComputeBusy || model.isSimulationRunning || box.validationMessage != nil)
            }

            CFDStepFooter(canContinue: box.validationMessage == nil)
        }
    }

    private func editButton(selected: Set<CFDBoxFace>) -> some View {
        Button(L("Edit selected walls…"), systemImage: "slider.horizontal.3") {
            model.openBoxChannelEditor()
        }
        .buttonStyle(.borderedProminent)
        .disabled(selected.isEmpty)
    }

    @ViewBuilder
    private func selectionCount(_ selected: Set<CFDBoxFace>) -> some View {
        if !selected.isEmpty {
            Text(String(format: L("%lld walls selected"), selected.count))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func selectionShortcuts(selected: Set<CFDBoxFace>) -> some View {
        Button(L("Select all")) { model.cfdBoxChannelSelectedFaces = Set(CFDBoxFace.allCases) }
            .disabled(selected.count == CFDBoxFace.allCases.count)
        Button(L("Clear selection")) { model.cfdBoxChannelSelectedFaces = [] }
            .disabled(selected.isEmpty)
    }
}

private func cellTitle(_ axis: CFDBoxAxis) -> String {
    switch axis {
    case .x: return L("Cells X")
    case .y: return L("Cells Y")
    case .z: return L("Cells Z")
    }
}

private func cellDetail(_ count: Int) -> String {
    if count == 1 { return L("One cell for a 2D direction") }
    if count <= 20 { return L("Fewer cells · faster first run") }
    return L("More cells · sharper gradients")
}

private struct BoxChannelFaceChip: View {
    let face: CFDBoxFace
    let boundary: CFDBoxFaceBoundary
    let isSelected: Bool
    let errors: [String]
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Circle().fill(boxKindColor(boundary.kind)).frame(width: 8, height: 8)
                    Text(face.title).font(.headline)
                    Spacer(minLength: 4)
                    if isSelected {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.accentColor)
                    }
                }
                Text(boundary.kind.title).font(.caption).foregroundStyle(.secondary)
                if !errors.isEmpty {
                    Text(errors[0]).font(.caption2).foregroundStyle(.red).lineLimit(2)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, minHeight: 72, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.accentColor.opacity(isSelected ? 0.10 : 0.03))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(
                        errors.isEmpty
                            ? (isSelected ? Color.accentColor : Color.secondary.opacity(0.3))
                            : Color.red.opacity(0.8),
                        lineWidth: isSelected || !errors.isEmpty ? 2 : 1
                    )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("\(face.title), \(boundary.kind.title)"))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("boxChannel.face.\(face.rawValue)")
    }
}

// MARK: - Boundary editor sheet

private extension CFDBoxBoundaryKind {
    var symbol: String {
        switch self {
        case .inlet: return "arrow.right.to.line"
        case .outlet: return "arrow.right.square"
        case .fixedWall: return "rectangle.fill"
        case .movingWall: return "arrow.left.and.right"
        case .slip: return "wind"
        case .symmetry: return "rectangle.split.2x1"
        case .empty: return "square.dashed"
        }
    }

    var editorDetail: String {
        switch self {
        case .inlet: return L("Fluid enters the box")
        case .outlet: return L("Fluid leaves the box")
        case .fixedWall: return L("No-slip wall at rest")
        case .movingWall: return L("No-slip wall moving along itself")
        case .slip: return L("Frictionless wall")
        case .symmetry: return L("Mirror plane of the flow")
        case .empty: return L("2D: this direction is not solved")
        }
    }
}

/// Editor for one or more selected faces. Scrolls inside a resizable sheet so
/// nothing is cut off in small windows; the kind is chosen with large tiles.
struct BoxChannelBoundaryEditorSheet: View {
    let faces: Set<CFDBoxFace>
    let settings: CFDBoxChannelSettings
    let onApply: (CFDBoxBoundaryDraft) -> Void
    let onCancel: () -> Void
    @State private var draft: CFDBoxBoundaryDraft

    init(
        faces: Set<CFDBoxFace>,
        settings: CFDBoxChannelSettings,
        onApply: @escaping (CFDBoxBoundaryDraft) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.faces = faces
        self.settings = settings
        self.onApply = onApply
        self.onCancel = onCancel
        _draft = State(initialValue: CFDBoxBoundaryDraft(settings: settings, faces: faces))
    }

    private var errors: [String] { draft.errors(in: settings, faces: faces) }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text(L("Wall boundary"))
                    .font(.title2.weight(.semibold))
                Text(faces.sorted().map(\.title).joined(separator: ", "))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.vertical, 14)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if draft.selectionWasMixed {
                        Label(L("The selected walls currently differ. Applying overwrites all of them with these settings."), systemImage: "info.circle")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    kindTiles
                    conditionEditor
                    if !errors.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(errors, id: \.self) { message in
                                Label(message, systemImage: "exclamationmark.octagon")
                                    .font(.caption)
                                    .foregroundStyle(.red)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(20)
                .animation(.easeInOut(duration: 0.15), value: draft.boundary.kind)
            }

            Divider()

            HStack {
                Button(L("Cancel"), action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button(L("Apply to selected walls")) { onApply(draft) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(faces.isEmpty || !errors.isEmpty)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .frame(minWidth: 380, idealWidth: 560, maxWidth: 760, minHeight: 340, idealHeight: 580, maxHeight: 900)
    }

    private var kindTiles: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 8)], spacing: 8) {
            ForEach(CFDBoxBoundaryKind.allCases) { kind in
                let isOn = draft.boundary.kind == kind
                Button {
                    draft.setKind(kind)
                } label: {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: kind.symbol)
                            .font(.title3)
                            .foregroundStyle(boxKindColor(kind))
                            .frame(width: 24)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(kind.title).font(.headline)
                            Text(kind.editorDetail)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, minHeight: 58, alignment: .topLeading)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color.accentColor.opacity(isOn ? 0.12 : 0.03))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(isOn ? Color.accentColor : Color.secondary.opacity(0.3), lineWidth: isOn ? 2 : 1)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(kind.title))
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
    }

    @ViewBuilder
    private var conditionEditor: some View {
        switch draft.boundary.kind {
        case .inlet, .outlet:
            GroupBox(L("Velocity")) {
                VStack(alignment: .leading, spacing: 10) {
                    conditionPicker(
                        selection: $draft.boundary.velocityCondition,
                        options: draft.boundary.kind.allowedVelocityConditions
                    )
                    if draft.boundary.velocityCondition == .fixedValue {
                        Toggle(L("Perpendicular to the face"), isOn: $draft.usesNormalSpeed)
                        if draft.usesNormalSpeed {
                            labeledNumber(
                                draft.boundary.kind == .inlet ? L("Speed into the box [m/s]") : L("Speed out of the box [m/s]"),
                                value: $draft.normalSpeed
                            )
                            if faces.count > 1 {
                                Text(L("Each selected face gets this speed along its own normal."))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        } else {
                            vectorFields(L("Velocity [m/s]"), value: $draft.boundary.velocity)
                        }
                    } else if draft.boundary.velocityCondition == .fixedGradient {
                        vectorFields(L("Velocity gradient [1/s]"), value: $draft.boundary.velocityGradient)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(4)
            }
            pressureBox
        case .fixedWall, .movingWall:
            if draft.boundary.kind == .movingWall {
                GroupBox(L("Wall velocity [m/s]")) {
                    VStack(alignment: .leading, spacing: 8) {
                        vectorFields(L("Tangential velocity"), value: $draft.boundary.velocity)
                        Text(L("Must stay tangential to the wall (no component along the outward normal)."))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(4)
                }
            }
            pressureBox
        case .slip:
            Text(L("Fluid slides along the wall without friction; no further input is needed."))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        case .symmetry:
            Text(L("The flow is mirrored at this face: no flow through it, no shear along it (OpenFOAM symmetryPlane). Use it to compute half of a symmetric channel."))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        case .empty:
            Text(L("Set both opposite faces to Empty and use one cell in that direction to compute a 2D case."))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var pressureBox: some View {
        GroupBox(draft.boundary.kind.isOpening ? L("Pressure") : L("Pressure on wall")) {
            VStack(alignment: .leading, spacing: 10) {
                conditionPicker(
                    selection: $draft.boundary.pressureCondition,
                    options: draft.boundary.kind.allowedPressureConditions
                )
                if draft.boundary.pressureCondition == .fixedValue {
                    labeledNumber(L("Pressure [Pa]"), value: $draft.boundary.pressurePascal)
                } else if draft.boundary.pressureCondition == .fixedGradient {
                    labeledNumber(L("Pressure gradient [Pa/m]"), value: $draft.boundary.pressureGradientPascalPerMetre)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(4)
        }
    }

    private func conditionPicker<Option: Hashable & Identifiable>(
        selection: Binding<Option>,
        options: [Option]
    ) -> some View where Option: CFDBoxConditionTitled {
        Picker(L("Condition"), selection: selection) {
            ForEach(options) { Text($0.title).tag($0) }
        }
        .pickerStyle(.menu)
        .fixedSize()
    }

    private func vectorFields(_ title: String, value: Binding<CFDVector3>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption.weight(.semibold))
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 90, maximum: 140), spacing: 10, alignment: .leading)], alignment: .leading, spacing: 8) {
                labeledNumber("X", value: Binding(get: { value.wrappedValue.x }, set: { value.wrappedValue.x = $0 }))
                labeledNumber("Y", value: Binding(get: { value.wrappedValue.y }, set: { value.wrappedValue.y = $0 }))
                labeledNumber("Z", value: Binding(get: { value.wrappedValue.z }, set: { value.wrappedValue.z = $0 }))
            }
        }
    }

    private func labeledNumber(_ title: String, value: Binding<Double>) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption2).foregroundStyle(.secondary)
            TextField(title, value: value, format: .number)
                .textFieldStyle(.roundedBorder)
                .frame(minWidth: 80, maxWidth: 140)
        }
    }
}

/// Velocity and pressure conditions share the menu picker above.
protocol CFDBoxConditionTitled { var title: String { get } }
extension CFDBoxVelocityCondition: CFDBoxConditionTitled {}
extension CFDBoxPressureCondition: CFDBoxConditionTitled {}

// MARK: - Mesh / Run / Results

private struct BoxChannelProgress: View {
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

struct BoxChannelMeshPage: View {
    @Environment(WorkbenchModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            GroupBox(L("Mesh")) {
                VStack(alignment: .leading, spacing: 10) {
                    Text(L("blockMesh writes one hexahedral block from your box size and cell counts; checkMesh verifies it."))
                        .foregroundStyle(.secondary)
                    if model.cfdChannelCasePath.isEmpty {
                        Text(L("No box channel case yet.")).foregroundStyle(.orange)
                        Button(L("Open Case page")) { model.cfdStep = .caseFolder }
                    } else {
                        LabeledContent(L("Case path"), value: model.cfdChannelCasePath)
                        let box = CFDBoxChannelCase.storedSettings(at: URL(fileURLWithPath: model.cfdChannelCasePath))
                            ?? model.cfdSettings.boxChannel
                        LabeledContent(L("Cells"), value: "\(box.cellsX) × \(box.cellsY) × \(box.cellsZ)")
                        LabeledContent(L("Status"), value: model.cfdChannelHasMesh ? L("Mesh present") : L("No mesh yet."))
                        Button(L("Generate mesh"), systemImage: "square.grid.3x3") {
                            Task { await model.meshBoxChannelCase() }
                        }
                        .disabled(model.isComputeBusy || model.isSimulationRunning)
                        .keyboardShortcut(.defaultAction)
                    }
                    BoxChannelProgress()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 4)
            }
            CFDStepFooter(canContinue: !model.cfdChannelCasePath.isEmpty)
        }
    }
}

struct BoxChannelRunPage: View {
    @Environment(WorkbenchModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            GroupBox(L("Run")) {
                VStack(alignment: .leading, spacing: 10) {
                    if model.cfdChannelCasePath.isEmpty {
                        Text(L("No box channel case yet.")).foregroundStyle(.orange)
                        Button(L("Open Case page")) { model.cfdStep = .caseFolder }
                    } else {
                        let box = CFDBoxChannelCase.storedSettings(at: URL(fileURLWithPath: model.cfdChannelCasePath))
                            ?? model.cfdSettings.boxChannel
                        LabeledContent(L("Solver"), value: box.solver.rawValue)
                        LabeledContent(box.solver == .simpleFoam ? L("Iterations") : L("End time"),
                                       value: box.solver == .simpleFoam ? "\(box.iterations)" : String(format: "%.4g s · Δt %.3g s", box.endTime, box.timeStep))
                        HStack {
                            Button(L("Start \(box.solver.rawValue)"), systemImage: "play.fill") {
                                Task { await model.runBoxChannelCase() }
                            }
                            .disabled(model.isComputeBusy || model.isSimulationRunning)
                            .keyboardShortcut(.defaultAction)
                            if box.solver == .simpleFoam,
                               OpenFOAMSolverPipeline.latestResultTime(casePath: model.cfdChannelCasePath) != nil {
                                Button(L("Continue +\(box.iterations) iterations"), systemImage: "arrow.clockwise") {
                                    Task { await model.runBoxChannelCase(continuing: true) }
                                }
                                .disabled(model.isComputeBusy || model.isSimulationRunning)
                            }
                            Button(L("Show in Finder")) {
                                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: model.cfdChannelCasePath)])
                            }
                        }
                    }
                    BoxChannelProgress()
                    if !model.cfdChannelCasePath.isEmpty {
                        let box = CFDBoxChannelCase.storedSettings(at: URL(fileURLWithPath: model.cfdChannelCasePath))
                            ?? model.cfdSettings.boxChannel
                        Divider()
                        SolverRunMonitorView(
                            casePath: model.cfdChannelCasePath,
                            solvers: [box.solver.rawValue],
                            isTransient: box.solver.isTransient,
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

struct BoxChannelResultsPage: View {
    @Environment(WorkbenchModel.self) private var model
    @State private var exerciseProfile: CouetteProfileResult?
    @State private var profileError = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            GroupBox(L("Results")) {
                VStack(alignment: .leading, spacing: 10) {
                    Text(L("Residual charts come from the selected solver log. For the Couette-Poiseuille preset, compare the velocity profile with its analytical solution."))
                        .foregroundStyle(.secondary)
                    if !model.cfdChannelCasePath.isEmpty {
                        LabeledContent(L("Case path"), value: model.cfdChannelCasePath)
                        Button(L("Show in Finder")) {
                            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: model.cfdChannelCasePath)])
                        }
                    } else {
                        Text(L("No case folder yet. Run the box channel first."))
                            .foregroundStyle(.secondary)
                    }
                    BoxChannelProgress()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 4)
            }

            if !model.cfdChannelCasePath.isEmpty {
                let box = CFDBoxChannelCase.storedSettings(at: URL(fileURLWithPath: model.cfdChannelCasePath))
                    ?? model.cfdSettings.boxChannel
                if box.supportsAnalyticalCouetteProfile {
                    GroupBox("Couette-Poiseuille profile") {
                        VStack(alignment: .leading, spacing: 10) {
                            Button("Compare u(y) with analytical solution", systemImage: "chart.xyaxis.line") {
                                loadExerciseProfile(box)
                            }
                            if let exerciseProfile {
                                Text(String(format: "Iteration %.0f · maximum relative difference %.2f %%",
                                            exerciseProfile.time, exerciseProfile.maximumRelativeError * 100))
                                Chart {
                                    ForEach(exerciseProfile.points) { point in
                                        LineMark(x: .value("u [m/s]", point.analytical),
                                                 y: .value("y/h", point.yFraction),
                                                 series: .value("Profile", "Analytical"))
                                        LineMark(x: .value("u [m/s]", point.simulated),
                                                 y: .value("y/h", point.yFraction),
                                                 series: .value("Profile", "simpleFoam"))
                                    }
                                }
                                .frame(height: 260)
                            }
                            if !profileError.isEmpty { Text(profileError).font(.caption).foregroundStyle(.red) }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                GroupBox(L("Result charts")) {
                    CFDResultChartsView(
                        casePath: model.cfdChannelCasePath,
                        solvers: [(CFDBoxChannelCase.storedSettings(at: URL(fileURLWithPath: model.cfdChannelCasePath)) ?? model.cfdSettings.boxChannel).solver.rawValue],
                        isTransient: (CFDBoxChannelCase.storedSettings(at: URL(fileURLWithPath: model.cfdChannelCasePath)) ?? model.cfdSettings.boxChannel).solver.isTransient,
                        expectsForces: false
                    )
                    .padding(.vertical, 4)
                }
            }
            CFDStepFooter()
        }
        .onChange(of: model.cfdChannelCasePath) { _, _ in
            exerciseProfile = nil
            profileError = ""
        }
    }

    private func loadExerciseProfile(_ box: CFDBoxChannelSettings) {
        var channel = CouetteChannelSettings()
        channel.lengthMillimetres = box.sizeMillimetres.x
        channel.heightMillimetres = box.sizeMillimetres.y
        channel.depthMillimetres = box.sizeMillimetres.z
        channel.cellsX = box.cellsX
        channel.cellsY = box.cellsY
        channel.lowerWallSpeed = box.boundary(.yMin).velocity.x
        channel.wallSpeed = box.boundary(.yMax).velocity.x
        channel.pressureDropPascal = box.boundary(.xMin).pressurePascal - box.boundary(.xMax).pressurePascal
        channel.dynamicViscosity = box.dynamicViscosity
        do {
            exerciseProfile = try CouetteProfileReader.read(
                caseURL: URL(fileURLWithPath: model.cfdChannelCasePath), settings: channel)
            profileError = ""
        } catch {
            exerciseProfile = nil
            profileError = error.localizedDescription
        }
    }
}
