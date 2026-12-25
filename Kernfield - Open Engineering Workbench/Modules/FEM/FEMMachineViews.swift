//
//  FEMMachineViews.swift
//  Kernfield - Open Engineering Workbench
//
//  Bearings, bolts, rotation, temperature, parts and contact of an FEM case,
//  and the forces read back after the solve.
//

import SwiftUI

/// Labelled number field with unit in the title.
struct FEMNumberField: View {
    let title: String
    var info: String?
    @Binding var value: Double
    var width: CGFloat = 90

    var body: some View {
        LabeledContent {
            TextField(title, value: $value, format: .number.precision(.significantDigits(1...7)))
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .frame(width: width)
        } label: {
            if let info { FieldInfoLabel(title: title, info: info) } else { Text(title) }
        }
    }
}

/// Offered wherever a function needs the conforming mesh.
struct FEMTetMeshHint: View {
    @Environment(WorkbenchModel.self) private var model
    let text: String

    var body: some View {
        if !model.femSettings.usesConformingMesh {
            HStack(alignment: .firstTextBaseline) {
                Label(text, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                Button("Use tetrahedra") { model.selectConformingFEMMesh() }.controlSize(.small)
            }
            .font(.caption)
        }
    }
}

struct FEMMachineElementsBox: View {
    @Environment(WorkbenchModel.self) private var model
    let isPicking: Bool
    let onPickBearing: () -> Void
    let onPickBolt: () -> Void
    let onShow: ([Int]) -> Void

    var body: some View {
        @Bindable var model = model
        GroupBox("Bearings, bolts and rotation") {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Button("Add bearing…", systemImage: "circle.circle") { onPickBearing() }
                        .fieldInfo(L("Click the cylindrical seat, then confirm with ✓. The seat is held by its mean displacement, so the ring may deform and turn; no node is clamped."))
                    Button("Add bolt…", systemImage: "wrench.and.screwdriver") { onPickBolt() }
                        .fieldInfo(L("Pick the face under the head first, then the threaded bore or the nut face. The bolt itself needs no mesh. Leave the bolt out of the CAD model."))
                }
                .disabled(isPicking || model.importedGeometryPath.isEmpty)
                if !model.femSettings.bearings.isEmpty || !model.femSettings.bolts.isEmpty {
                    FEMTetMeshHint(text: L("Bearings and bolts need the conforming tetrahedral mesh."))
                }
                ForEach($model.femSettings.bearings) { $bearing in
                    bearingRow($bearing)
                    Divider()
                }
                ForEach($model.femSettings.bolts) { $bolt in
                    boltRow($bolt)
                    Divider()
                }
                rotation
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 4)
        }
    }

    private func bearingRow(_ bearing: Binding<FEMBearing>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                TextField("Name", text: bearing.name).textFieldStyle(.roundedBorder).frame(width: 150)
                Picker("Type", selection: bearing.kind) {
                    ForEach(FEMBearing.Kind.allCases) { Text($0.title).tag($0) }
                }
                .labelsHidden().fixedSize()
                Spacer()
                Button("Show", systemImage: "eye") { onShow(bearing.wrappedValue.region.triangleIndices) }
                Button("Remove", role: .destructive) {
                    let id = bearing.wrappedValue.id
                    model.femSettings.bearings.removeAll { $0.id == id }
                    model.persistFEMSettingsToManifest()
                }
            }
            if bearing.wrappedValue.hasFlatSeat {
                HStack {
                    Label(FEMBearing.seatProblem(name: bearing.wrappedValue.name), systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                    Button("Change to fixed support") { model.replaceBearingWithFixedSupport(bearing.wrappedValue.id) }
                }
            }
            HStack(spacing: 16) {
                FEMNumberField(title: L("Radial stiffness [N/µm]"), info: L("From the bearing data sheet. 0 = rigid."), value: bearing.radialStiffness, width: 70)
                if bearing.wrappedValue.kind == .fixed {
                    FEMNumberField(title: L("Axial stiffness [N/µm]"), info: L("From the bearing data sheet. 0 = rigid."), value: bearing.axialStiffness, width: 70)
                }
            }
            HStack(spacing: 16) {
                Toggle(isOn: bearing.resistsTilting) {
                    FieldInfoLabel(title: L("Resists tilting"), info: L("For cylindrical roller bearings and bearing pairs. Deep-groove ball bearings let the shaft tilt."))
                }
                Toggle(isOn: bearing.locksRotation) {
                    FieldInfoLabel(title: L("Holds the torque"), info: L("Stops the rotation about the axis. One place of the shaft must do this, e.g. the output end."))
                }
            }
        }
    }

    private func boltRow(_ bolt: Binding<FEMBolt>) -> some View {
        let value = bolt.wrappedValue
        let recommended = FEMBolt.assemblyPreload(value.thread, boltClass: value.boltClass, friction: value.friction)
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                TextField("Name", text: bolt.name).textFieldStyle(.roundedBorder).frame(width: 150)
                Picker("Thread", selection: bolt.threadName) {
                    ForEach(FEMThreadSize.all) { Text(verbatim: $0.name).tag($0.name) }
                }
                .labelsHidden().fixedSize()
                Picker("Strength class", selection: bolt.boltClass) {
                    ForEach(FEMBoltClass.allCases) { Text(verbatim: $0.rawValue).tag($0) }
                }
                .labelsHidden().fixedSize()
                Spacer()
                Button("Show", systemImage: "eye") { onShow(value.headRegion.triangleIndices + value.threadRegion.triangleIndices) }
                Button("Remove", role: .destructive) {
                    model.femSettings.bolts.removeAll { $0.id == value.id }
                    model.persistFEMSettingsToManifest()
                }
            }
            HStack(spacing: 16) {
                FEMNumberField(title: L("Preload [N]"), value: bolt.preloadNewtons)
                FEMNumberField(title: L("Friction µ"), info: L("In the thread and under the head. Only used to convert between preload and tightening torque."), value: bolt.friction, width: 60)
                Button(String(format: L("Set to 90 %% of yield (%.1f kN)"), recommended / 1000)) { bolt.wrappedValue.preloadNewtons = recommended.rounded() }
                    .controlSize(.small)
            }
            Toggle(isOn: bolt.limitsToHead) {
                FieldInfoLabel(title: L("Load only the ring under the head"), info: L("For a large picked face, only the elements below the screw head carry the force."))
            }
            Text(String(format: L("Tightening torque %.3g N·m · utilisation of the proof stress %.0f %%"), value.tighteningTorque,
                        value.preloadNewtons / value.thread.stressArea / value.boltClass.proofStress(diameter: value.thread.diameter) * 100))
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var rotation: some View {
        let isOn = Binding(get: { model.femSettings.rotation != nil }, set: { on in
            model.femSettings.rotation = on ? FEMRotationLoad(coordinateSystemID: model.femSettings.coordinateSystems.first { $0.kind == .cylindrical }?.id) : nil
        })
        Toggle(isOn: isOn) {
            FieldInfoLabel(title: L("Centrifugal load of a rotating part"), info: L("Steady rotation about an axis, seen from the rotating part. Spin-up and imbalance vibration are not included."))
        }
        if model.femSettings.rotation != nil {
            let load = Binding(get: { model.femSettings.rotation ?? .init() }, set: { model.femSettings.rotation = $0 })
            HStack(spacing: 16) {
                FEMNumberField(title: L("Speed [rpm]"), value: load.revolutionsPerMinute)
                Picker("Axis", selection: load.coordinateSystemID) {
                    Text("Own vector").tag(Optional<UUID>.none)
                    ForEach(model.femSettings.coordinateSystems) { Text(L("z axis of \($0.name)")).tag(Optional($0.id)) }
                }
                .fixedSize()
            }
            if load.wrappedValue.coordinateSystemID == nil {
                HStack(spacing: 8) {
                    Text("Direction")
                    ForEach([("X", load.axisX), ("Y", load.axisY), ("Z", load.axisZ)], id: \.0) { name, value in
                        TextField(name, value: value, format: .number).textFieldStyle(.roundedBorder).frame(width: 60)
                    }
                    Text("Point [mm]").padding(.leading, 8)
                    ForEach([("X", load.originX), ("Y", load.originY), ("Z", load.originZ)], id: \.0) { name, value in
                        TextField(name, value: value, format: .number).textFieldStyle(.roundedBorder).frame(width: 60)
                    }
                }
                Text("Tip: “Add coordinate system…” on a bore or shaft face gives the exact axis.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

/// Operating temperature and material values over temperature.
struct FEMTemperatureBox: View {
    @Environment(WorkbenchModel.self) private var model

    var body: some View {
        @Bindable var model = model
        let temperature = model.femSettings.temperature
        GroupBox("Temperature") {
            VStack(alignment: .leading, spacing: 10) {
                Toggle(isOn: $model.femSettings.temperature.isEnabled) {
                    FieldInfoLabel(title: L("Part at operating temperature"), info: L("One uniform temperature. Stiffness, yield strength and thermal expansion follow the material values at that temperature."))
                }
                if temperature.isEnabled {
                    HStack(spacing: 16) {
                        FEMNumberField(title: L("Assembled at [°C]"), info: L("At this temperature the part is free of thermal stress."), value: $model.femSettings.temperature.referenceCelsius, width: 70)
                        FEMNumberField(title: L("Operating [°C]"), value: $model.femSettings.temperature.operatingCelsius, width: 70)
                    }
                    Picker("Material values", selection: $model.femSettings.temperature.source) {
                        ForEach(FEMTemperatureSource.allCases) { Text($0.title).tag($0) }
                    }
                    .frame(maxWidth: 420)
                    if temperature.source == .table { table }
                    if let material = model.selectedFEMMaterial { summary(material, temperature) }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 4)
        }
    }

    @ViewBuilder
    private func summary(_ material: EngineeringMaterial, _ temperature: FEMTemperatureSettings) -> some View {
        if let problem = temperature.problem(material: material) {
            Label(problem, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
        } else {
            let hot = temperature.effectiveMaterial(material)
            Text(String(format: L("At %.0f °C: E = %.1f GPa, yield strength %@"), temperature.operatingCelsius, hot.youngsModulusPa / 1e9,
                        hot.yieldStrengthPa.map { String(format: "%.0f MPa", $0 / 1e6) } ?? "—"))
                .font(.callout.monospacedDigit())
            if temperature.source == .eurocode, FEMTemperatureSettings.eurocode(material) == nil {
                Text("The Eurocode factors cover structural steel and aluminium only. This material keeps its room temperature values; enter an own table.")
                    .font(.caption).foregroundStyle(.orange)
            } else if temperature.source == .material, FEMTemperatureSettings.ownTable(material) == nil {
                Text("This material has no temperature table yet, so its room temperature values are used. Enter one in Materials.")
                    .font(.caption).foregroundStyle(.orange)
            } else if temperature.isExtrapolated(material) {
                Text("The operating temperature lies outside the known values; the last value is used.")
                    .font(.caption).foregroundStyle(.orange)
            }
        }
    }

    private var table: some View {
        @Bindable var model = model
        return VStack(alignment: .leading, spacing: 4) {
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 4) {
                GridRow {
                    Text(verbatim: "T [°C]"); Text(verbatim: "E [GPa]"); Text(verbatim: "Rp [MPa]"); Text(verbatim: "α [10⁻⁶/K]"); Text(verbatim: "")
                }
                .font(.caption.weight(.semibold))
                ForEach($model.femSettings.temperature.table) { $row in
                    GridRow {
                        TextField("T", value: $row.celsius, format: .number).frame(width: 70)
                        TextField("E", value: Binding(get: { row.youngsModulusPa / 1e9 }, set: { row.youngsModulusPa = $0 * 1e9 }), format: .number).frame(width: 80)
                        TextField("Rp", value: scaled($row.yieldStrengthPa, 1e6), format: .number).frame(width: 80)
                        TextField("α", value: scaled($row.thermalExpansionPerK, 1e-6), format: .number).frame(width: 80)
                        Button("Remove", systemImage: "trash", role: .destructive) {
                            let id = row.id
                            model.femSettings.temperature.table.removeAll { $0.id == id }
                        }
                        .labelStyle(.iconOnly).buttonStyle(.borderless)
                    }
                }
            }
            .textFieldStyle(.roundedBorder)
            Button("Add row", systemImage: "plus") {
                guard let material = model.selectedFEMMaterial else { return }
                let last = model.femSettings.temperature.table.map(\.celsius).max()
                model.femSettings.temperature.table.append(FEMTemperaturePoint(
                    celsius: last.map { $0 + 50 } ?? 20, youngsModulusPa: material.youngsModulusPa,
                    yieldStrengthPa: material.yieldStrengthPa, thermalExpansionPerK: material.thermalExpansionPerK))
            }
            .controlSize(.small)
            .disabled(model.selectedFEMMaterial == nil)
        }
    }

    private func scaled(_ value: Binding<Double?>, _ factor: Double) -> Binding<Double?> {
        Binding(get: { value.wrappedValue.map { $0 / factor } }, set: { value.wrappedValue = $0.map { $0 * factor } })
    }
}

/// Parts of the assembly, their materials and the contact between them.
struct FEMContactBox: View {
    @Environment(WorkbenchModel.self) private var model

    var body: some View {
        @Bindable var model = model
        GroupBox("Parts and contact") {
            VStack(alignment: .leading, spacing: 10) {
                Toggle(isOn: $model.femSettings.contact.isEnabled) {
                    FieldInfoLabel(title: L("Keep parts separate and solve the contact"), info: L("Off: touching parts of the STEP file are merged into one solid. On: each part keeps its own mesh and may slide, lift off or be pressed in. Contact solves take several times longer."))
                }
                if model.femSettings.contact.isEnabled {
                    FEMTetMeshHint(text: L("Contact needs the conforming tetrahedral mesh."))
                    if model.femSTEPMaster == nil {
                        Text("Separate parts need a STEP assembly without left-out or mirrored parts. An STL counts as one part.")
                            .font(.caption).foregroundStyle(.orange)
                    }
                    HStack(spacing: 16) {
                        Picker("Between all parts", selection: $model.femSettings.contact.defaultKind) {
                            ForEach(FEMContactKind.allCases) { Text($0.title).tag($0) }
                        }
                        .fixedSize()
                        if model.femSettings.contact.defaultKind == .frictional {
                            FEMNumberField(title: L("Friction µ"), value: $model.femSettings.contact.friction, width: 60)
                        }
                        FEMNumberField(title: L("Search distance [mm]"), info: L("Faces of two parts closer than this become a contact pair."), value: $model.femSettings.contact.searchToleranceMillimetres, width: 60)
                    }
                    if let assembly = model.femMeshAssembly, !assembly.bodies.isEmpty {
                        parts(assembly)
                        contacts(assembly)
                        Text("Mesh again after changing contact, materials or interference.")
                            .font(.caption).foregroundStyle(.secondary)
                    } else {
                        Text("Mesh once to list the parts and the pairs that touch.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 4)
        }
    }

    private func parts(_ assembly: FEMMeshAssembly) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 5) {
            GridRow { Text("Part"); Text("Name"); Text("Material"); Text("Volume"); Text("Centre [mm]") }
                .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            ForEach(assembly.bodies) { body in
                GridRow {
                    Text(verbatim: "\(body.id)")
                    TextField("Name", text: setting(body.id).name, prompt: Text("Part \(body.id)")).textFieldStyle(.roundedBorder).frame(width: 130)
                    Picker("Material", selection: setting(body.id).materialID) {
                        Text("As the analysis").tag(Optional<UUID>.none)
                        ForEach(model.availableMaterials) { Text($0.name).tag(Optional($0.id)) }
                    }
                    .labelsHidden().frame(maxWidth: 200)
                    Text(String(format: "%.3g cm³", body.volumeCubicMillimetres / 1000))
                    Text(verbatim: body.centre.map { String(format: "%.1f", $0) }.joined(separator: " / "))
                }
                .monospacedDigit()
            }
        }
    }

    @ViewBuilder
    private func contacts(_ assembly: FEMMeshAssembly) -> some View {
        if assembly.contacts.isEmpty {
            Text("No parts touch. Raise the search distance if they should.").font(.caption).foregroundStyle(.orange)
        } else {
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 5) {
                GridRow {
                    Text("Pair"); Text("Contact"); Text(verbatim: "µ")
                    FieldInfoLabel(title: L("Interference on the diameter [mm]"), info: L("Press fit: draw both parts with the same nominal diameter and enter the effective interference here. 0 = no press fit."))
                    Text("Area")
                }
                .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                ForEach(assembly.contacts) { contact in
                    let pair = pair(contact)
                    GridRow {
                        Text(verbatim: "\(model.femBodyName(contact.bodyA)) – \(model.femBodyName(contact.bodyB))")
                        Picker("Contact", selection: pair.kind) { ForEach(FEMContactKind.allCases) { Text($0.title).tag($0) } }
                            .labelsHidden().fixedSize()
                        TextField("µ", value: pair.friction, format: .number).textFieldStyle(.roundedBorder).frame(width: 55)
                            .disabled(pair.wrappedValue.kind != .frictional)
                        TextField("mm", value: pair.interferenceMillimetres, format: .number.precision(.fractionLength(0...4)))
                            .textFieldStyle(.roundedBorder).frame(width: 80)
                            .disabled(pair.wrappedValue.kind == .bonded)
                        Text(String(format: "%.3g mm²", contact.areaSquareMillimetres)).monospacedDigit()
                    }
                }
            }
        }
    }

    private func setting(_ body: Int) -> Binding<FEMBodySetting> {
        Binding(get: { model.femSettings.bodies.first { $0.body == body } ?? FEMBodySetting(body: body) }, set: { value in
            model.femSettings.bodies.removeAll { $0.body == body }
            if !value.name.isEmpty || value.materialID != nil { model.femSettings.bodies.append(value) }
            model.femSettings.bodies.sort { $0.body < $1.body }
        })
    }

    private func pair(_ contact: FEMMeshContact) -> Binding<FEMContactPairSetting> {
        Binding(get: { model.femSettings.contact.setting(contact.bodyA, contact.bodyB) }, set: { value in
            var value = value
            if value.kind == .bonded { value.interferenceMillimetres = 0 }
            if let index = model.femSettings.contact.pairs.firstIndex(where: { $0.bodyA == value.bodyA && $0.bodyB == value.bodyB }) {
                model.femSettings.contact.pairs[index] = value
            } else {
                model.femSettings.contact.pairs.append(value)
            }
        })
    }
}

/// Bolt forces, bearing reactions and contact pressures.
struct FEMCouplingResultsBox: View {
    @Environment(WorkbenchModel.self) private var model

    var body: some View {
        if let results = model.femCouplingResults, !results.isEmpty {
            GroupBox("Bolts, bearings and contact") {
                VStack(alignment: .leading, spacing: 12) {
                    if !results.bolts.isEmpty { bolts(results.bolts) }
                    if !results.bearings.isEmpty { bearings(results.bearings) }
                    if !results.contacts.isEmpty { contacts(results.contacts) }
                }
                .monospacedDigit()
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 4)
            }
        }
    }

    private func header(_ names: [String]) -> some View {
        GridRow { ForEach(names, id: \.self) { Text($0) } }.font(.caption.weight(.semibold)).foregroundStyle(.secondary)
    }

    private func bolts(_ items: [FEMBoltResult]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 4) {
                header([L("Bolt"), L("Tightened"), L("Under load"), L("Additional force"), L("Stress"), L("Safety")])
                ForEach(items) { item in
                    if let bolt = model.femSettings.bolts.first(where: { $0.id == item.id }) {
                        GridRow {
                            Text(bolt.name)
                            Text(String(format: "%.0f N", item.assemblyForce))
                            Text(String(format: "%.0f N", item.workingForce))
                            Text(String(format: "%+.0f N", item.additionalForce))
                            Text(String(format: "%.0f MPa", item.stress(bolt)))
                            Text(String(format: "%.2f", item.safetyFactor(bolt))).foregroundStyle(item.safetyFactor(bolt) < 1.1 ? .red : .primary)
                        }
                    }
                }
            }
            Text("Axial force only. Bolt bending, thread stripping and settling need a separate check (VDI 2230).")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func bearings(_ items: [FEMBearingResult]) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 4) {
            header([L("Bearing"), L("Radial force"), L("Axial force"), L("Torque")])
            ForEach(items) { item in
                GridRow {
                    Text(model.femSettings.bearings.first { $0.id == item.id }?.name ?? "—")
                    Text(String(format: "%.4g N", item.radialForce))
                    Text(String(format: "%.4g N", item.axial))
                    Text(String(format: "%.4g N·m", item.torque))
                }
            }
        }
    }

    private func contacts(_ items: [FEMContactResult]) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 4) {
            header([L("Contact"), L("Largest pressure"), L("Mean pressure"), L("Normal force"), L("Touching area")])
            ForEach(items) { item in
                GridRow {
                    Text(verbatim: "\(model.femBodyName(item.bodyA)) – \(model.femBodyName(item.bodyB))")
                    Text(String(format: "%.1f MPa", item.maximumPressure / 1e6))
                    Text(String(format: "%.1f MPa", item.meanPressure / 1e6))
                    Text(String(format: "%.4g N", item.normalForce))
                    Text(String(format: "%.0f %%", item.closedShare * 100))
                }
            }
        }
    }
}
