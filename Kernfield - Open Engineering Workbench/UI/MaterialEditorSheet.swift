//
//  MaterialEditorSheet.swift
//  Kernfield - Open Engineering Workbench
//

import SwiftUI

struct MaterialEditorRequest: Identifiable {
    let id = UUID()
    var material: EngineeringMaterial
    var place: MaterialPlace
    var isNew: Bool

    static func blank(in category: MaterialCategory) -> EngineeringMaterial {
        EngineeringMaterial(name: "", category: category, family: L("Own"), densityKgM3: 7850, youngsModulusPa: 210e9, poissonsRatio: 0.3)
    }
}

/// All properties of an own material.
struct MaterialEditorSheet: View {
    let request: MaterialEditorRequest
    let places: [(place: MaterialPlace, name: String)]
    let onSave: (EngineeringMaterial, MaterialPlace) -> Void

    private enum Page: String, CaseIterable, Identifiable {
        case values, directions, temperature, curves, states
        var id: String { rawValue }
        var title: String {
            switch self {
            case .values: return L("Values")
            case .directions: return L("Directions")
            case .temperature: return L("Temperature")
            case .curves: return L("Curves")
            case .states: return L("States")
            }
        }
    }

    @Environment(\.dismiss) private var dismiss
    @State private var draft: EngineeringMaterial
    @State private var place: MaterialPlace
    @State private var page = Page.values
    @State private var defaultSource = ""

    init(request: MaterialEditorRequest, places: [(place: MaterialPlace, name: String)], onSave: @escaping (EngineeringMaterial, MaterialPlace) -> Void) {
        self.request = request
        self.places = places
        self.onSave = onSave
        _draft = State(initialValue: request.material)
        _place = State(initialValue: request.place)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(request.isNew ? "New material" : "Edit material").font(.title2.weight(.semibold))
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                GridRow {
                    Text("Name"); TextField("Name", text: $draft.name).frame(width: 260)
                    Text("Stored in")
                    Picker("Stored in", selection: $place) { ForEach(places, id: \.place) { Text($0.name).tag($0.place) } }.labelsHidden().frame(width: 220)
                }
                GridRow {
                    Text("Category")
                    Picker("Category", selection: $draft.category) { ForEach(MaterialCategory.allCases) { Text($0.title).tag($0) } }.labelsHidden().frame(width: 260)
                    Text("Family"); TextField("Family", text: $draft.family).frame(width: 220)
                        .help(L("“Steel” and “Aluminium” select the Eurocode factors for high temperature and the fatigue estimate."))
                }
            }
            Picker("Section", selection: $page) { ForEach(Page.allCases) { Text($0.title).tag($0) } }.pickerStyle(.segmented).labelsHidden()
            ScrollView {
                Group {
                    switch page {
                    case .values: MaterialValuesEditor(draft: $draft, defaultSource: $defaultSource)
                    case .directions: directions
                    case .temperature: temperature
                    case .curves: curves
                    case .states: MaterialStatesEditor(draft: $draft)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(4)
            }
            .frame(height: 400)
            let problems = draft.problems
            ForEach(problems.prefix(3), id: \.self) { Label($0, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save", systemImage: "square.and.arrow.down") {
                    onSave(cleaned, place)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!problems.isEmpty)
            }
        }
        .textFieldStyle(.roundedBorder)
        .padding(24)
        .frame(width: 860)
    }

    private var cleaned: EngineeringMaterial {
        var m = draft
        m.name = m.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if m.temperatureTable?.isEmpty == true { m.temperatureTable = nil }
        if m.states?.isEmpty == true { m.states = nil }
        if m.values?.isEmpty == true { m.values = nil }
        m.temperatureTable?.sort { $0.celsius < $1.celsius }
        return m
    }

    // MARK: Directions

    private var directions: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle("Direction-dependent (printed part, laminate, wood)", isOn: $draft.isAnisotropic)
            if draft.isAnisotropic {
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                    GridRow { Text(verbatim: ""); Text(verbatim: "1"); Text(verbatim: "2"); Text(verbatim: "3") }.foregroundStyle(.secondary)
                    row("E [GPa]", \.youngsModulusDirectionalPa, 1e9)
                    row(L("Tensile strength [MPa]"), \.tensileStrengthDirectionalPa, 1e6)
                    row(L("Compressive strength [MPa]"), \.compressiveStrengthDirectionalPa, 1e6)
                    GridRow { Text(verbatim: ""); Text(verbatim: "12"); Text(verbatim: "13"); Text(verbatim: "23") }.foregroundStyle(.secondary)
                    row("G [GPa]", \.shearModulusDirectionalPa, 1e9)
                    row("ν", \.poissonsRatioDirectional, 1)
                }
                Text("1 = fibre or print path, 2 = across it, 3 = build direction or thickness. Empty fields are estimated from E and the single Poisson ratio. ν12 is the contraction along 2 under tension along 1.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func row(_ title: String, _ path: WritableKeyPath<EngineeringMaterial, DirectionalScalars?>, _ scale: Double) -> some View {
        func field(_ part: WritableKeyPath<DirectionalScalars, Double?>) -> some View {
            OptionalNumberField(title: title, value: Binding(
                get: { draft[keyPath: path]?[keyPath: part] },
                set: { value in
                    var all = draft[keyPath: path] ?? DirectionalScalars()
                    all[keyPath: part] = value
                    draft[keyPath: path] = all.hasAny ? all : nil
                }
            ), scale: scale)
        }
        return GridRow { Text(title); field(\.v1); field(\.v2); field(\.v3) }
    }

    // MARK: Temperature

    private var temperature: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Empty cells are filled in between the known temperatures. FEM uses E, Rp and α, heat conduction uses k and c.").font(.caption).foregroundStyle(.secondary)
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 6) {
                GridRow {
                    Text(verbatim: "T [°C]")
                    ForEach(["E [GPa]", "Rp [MPa]", "Rm [MPa]", "α [10⁻⁶/K]", "k [W/(m·K)]", "c [J/(kg·K)]"], id: \.self) { Text(verbatim: $0) }
                    Text(verbatim: "")
                }
                .font(.caption.weight(.semibold))
                ForEach(Binding(get: { draft.temperatureTable ?? [] }, set: { draft.temperatureTable = $0 })) { $row in
                    GridRow {
                        TextField("T", value: $row.celsius, format: .number.grouping(.never)).labelsHidden().frame(width: 74)
                        ForEach(MaterialTemperaturePoint.columns, id: \.property) { column in
                            OptionalNumberField(title: column.property.title, value: $row[dynamicMember: column.path], scale: column.property.scale)
                        }
                        Button("Remove", systemImage: "trash") { let id = row.id; draft.temperatureTable?.removeAll { $0.id == id } }.labelStyle(.iconOnly).buttonStyle(.borderless)
                    }
                }
            }
            Button("Add temperature", systemImage: "plus") {
                let last = draft.temperatureTable?.map(\.celsius).max()
                var point = MaterialTemperaturePoint(celsius: last.map { $0 + 50 } ?? 20)
                if last == nil { for column in MaterialTemperaturePoint.columns { point[keyPath: column.path] = draft[column.property] } }
                draft.temperatureTable = (draft.temperatureTable ?? []) + [point]
            }
        }
    }

    // MARK: Curves

    private var curves: some View {
        VStack(alignment: .leading, spacing: 18) {
            CurveEditor(title: L("Stress–strain curve"), hint: L("One point per line: engineering strain in %, stress in MPa. The FEM uses the curve for plastic calculations."),
                        curve: $draft.stressStrainReference, kind: .stressStrain, xScale: 0.01)
            CurveEditor(title: L("S–N curve (R = −1)"), hint: L("One point per line: cycles to failure, stress amplitude in MPa. The fatigue check follows this curve instead of the line estimated from Rm."),
                        curve: $draft.stressLifeReference, kind: .stressLife, xScale: 1)
        }
    }
}

/// Empty field = value not known.
struct OptionalNumberField: View {
    let title: String
    @Binding var value: Double?
    let scale: Double
    var width: CGFloat = 86

    var body: some View {
        TextField(title, value: Binding(get: { value.map { $0 / scale } }, set: { value = $0.map { $0 * scale } }),
                  format: .number.precision(.significantDigits(1...6)).grouping(.never), prompt: Text(verbatim: "–"))
            .labelsHidden().textFieldStyle(.roundedBorder).frame(width: width)
    }
}

private struct MaterialValuesEditor: View {
    @Binding var draft: EngineeringMaterial
    @Binding var defaultSource: String

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Source for all values without one")
                TextField("Data sheet, standard, test report", text: $defaultSource).frame(width: 300)
                Button("Enter") {
                    for property in MaterialProperty.allCases where draft[property] != nil && draft.origin(property) == nil {
                        draft.setOrigin(property, basis: .typical, source: defaultSource)
                    }
                }
                .disabled(defaultSource.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            ForEach(MaterialProperty.groups, id: \.title) { group in
                Text(group.title).font(.headline)
                Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 6) {
                    ForEach(group.properties) { property in
                        GridRow {
                            Text(property.title).frame(width: 220, alignment: .leading)
                            HStack(spacing: 4) {
                                OptionalNumberField(title: property.title, value: Binding(get: { draft[property] }, set: { draft.set(property, $0) }), scale: property.scale)
                                Text(property.unit).font(.caption).foregroundStyle(.secondary).frame(width: 58, alignment: .leading)
                            }
                            Picker("Kind of value", selection: Binding<MaterialValueBasis?>(
                                get: { draft.origin(property)?.basis },
                                set: { basis in if let basis { draft.setOrigin(property, basis: basis, source: draft.origin(property)?.source ?? "") } }
                            )) {
                                Text("Not recorded").tag(Optional<MaterialValueBasis>.none)
                                ForEach(MaterialValueBasis.allCases) { Text($0.title).tag(Optional($0)) }
                            }
                            .labelsHidden().frame(width: 160)
                            TextField("Source", text: Binding(
                                get: { draft.origin(property)?.source ?? "" },
                                set: { draft.setOrigin(property, basis: draft.origin(property)?.basis ?? .typical, source: $0) }
                            ))
                            .frame(width: 210)
                        }
                        .disabled(false)
                        if property == .fatigueStrength {
                            GridRow {
                                Text("at cycles N").frame(width: 220, alignment: .leading)
                                OptionalNumberField(title: L("at cycles N"), value: $draft.fatigueStrengthCycles, scale: 1)
                            }
                        }
                    }
                }
            }
            Text("Notes").font(.headline)
            TextField("Notes", text: Binding(get: { draft.notes ?? "" }, set: { draft.notes = $0.isEmpty ? nil : $0 }), axis: .vertical).lineLimit(2...5)
        }
    }
}

/// Points as text, so they can be pasted from a spreadsheet.
private struct CurveEditor: View {
    let title: String
    let hint: String
    @Binding var curve: MaterialReferenceCurve?
    let kind: MaterialReferenceCurve.Kind
    let xScale: Double
    @State private var text = ""
    @State private var badLines = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.headline)
            Text(hint).font(.caption).foregroundStyle(.secondary)
            HStack(alignment: .top, spacing: 14) {
                TextEditor(text: $text).font(.callout.monospaced()).frame(width: 240, height: 120).border(.separator)
                    .onChange(of: text) { _, new in read(new) }
                Grid(alignment: .leading, verticalSpacing: 6) {
                    GridRow { Text("Material state"); TextField("Material state", text: part(\.state)).frame(width: 240) }
                    GridRow { Text("Source"); TextField("Source", text: part(\.source)).frame(width: 240) }
                    GridRow {
                        Text("Kind of value")
                        Picker("Kind of value", selection: Binding(get: { curve?.basis }, set: { curve?.basis = $0 })) {
                            Text("Not recorded").tag(Optional<MaterialValueBasis>.none)
                            ForEach(MaterialValueBasis.allCases) { Text($0.title).tag(Optional($0)) }
                        }
                        .labelsHidden().frame(width: 240)
                    }
                    GridRow { Text(verbatim: ""); Text("\(curve?.points.count ?? 0) points").font(.caption).foregroundStyle(.secondary) }
                    if badLines > 0 { GridRow { Text(verbatim: ""); Text("\(badLines) lines are not two numbers.").font(.caption).foregroundStyle(.orange) } }
                }
                .disabled(curve == nil)
            }
        }
        .onAppear { text = (curve?.points ?? []).map { String(format: "%.6g\t%.6g", $0.x / xScale, $0.stressPa / 1e6) }.joined(separator: "\n") }
    }

    private func part(_ path: WritableKeyPath<MaterialReferenceCurve, String>) -> Binding<String> {
        Binding(get: { curve?[keyPath: path] ?? "" }, set: { curve?[keyPath: path] = $0 })
    }

    private func read(_ text: String) {
        let (points, bad) = MaterialReferenceCurve.parse(text, xScale: xScale)
        badLines = bad
        let old = curve?.points ?? []
        // Opening the editor must not round the stored points.
        if points.count == old.count, zip(points, old).allSatisfy({ abs($0.x - $1.x) <= 1e-4 * abs($1.x) + 1e-12 && abs($0.stressPa - $1.stressPa) <= 1e-4 * abs($1.stressPa) + 1 }) { return }
        if points.isEmpty { curve = nil } else if curve == nil { curve = MaterialReferenceCurve(state: "", source: "", points: points) } else { curve?.points = points }
    }
}

extension MaterialReferenceCurve {
    /// Two numbers per line, separated by tab, semicolon or spaces; decimal point or comma. Stress in MPa.
    static func parse(_ text: String, xScale: Double) -> (points: [Point], badLines: Int) {
        var points: [Point] = [], bad = 0
        for line in text.split(whereSeparator: \.isNewline) {
            let hasWideSeparator = line.contains { $0 == "\t" || $0 == ";" || $0 == " " }
            let cells = line.split { $0 == "\t" || $0 == ";" || $0 == " " || (!hasWideSeparator && $0 == ",") }
            let numbers = cells.compactMap { Double($0.replacingOccurrences(of: ",", with: ".")) }
            if cells.isEmpty { continue }
            if numbers.count == 2, cells.count == 2 { points.append(Point(x: numbers[0] * xScale, stressPa: numbers[1] * 1e6)) } else { bad += 1 }
        }
        return (points, bad)
    }
}

private struct MaterialStatesEditor: View {
    @Binding var draft: EngineeringMaterial

    private static let properties: [MaterialProperty] = [.yieldStrength, .tensileStrength, .elongation, .youngsModulus, .hardness, .fatigueStrength, .contactLimit, .bendingLimit, .conductivity, .serviceTemperature, .price]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("A state lists only what differs from the base material, for example after heat treatment, for a thickness range or for another print setting. It can be chosen in every module like a material of its own.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ForEach(Binding(get: { draft.states ?? [] }, set: { draft.states = $0 })) { $state in
                GroupBox {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            TextField("Name", text: $state.name, prompt: Text("e.g. +QT, 16–40 mm")).frame(width: 220)
                            TextField("Process", text: $state.process, prompt: Text("Treatment or process")).frame(width: 330)
                            Spacer()
                            Button("Remove", systemImage: "trash") { let id = state.id; draft.states?.removeAll { $0.id == id } }.labelStyle(.iconOnly).buttonStyle(.borderless)
                        }
                        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 6) {
                            ForEach($state.values) { $record in
                                GridRow {
                                    Text(record.property.title).frame(width: 190, alignment: .leading)
                                    OptionalNumberField(title: record.property.title, value: Binding(get: { record.value }, set: { if let v = $0 { record.value = v } }), scale: record.property.scale)
                                    Text(record.property.unit).font(.caption).foregroundStyle(.secondary)
                                    Picker("Kind of value", selection: $record.basis) { ForEach(MaterialValueBasis.allCases) { Text($0.title).tag($0) } }.labelsHidden().frame(width: 150)
                                    TextField("Source", text: $record.source).frame(width: 170)
                                    Button("Remove", systemImage: "minus.circle") { let id = record.id; state.values.removeAll { $0.id == id } }.labelStyle(.iconOnly).buttonStyle(.borderless)
                                }
                            }
                        }
                        Menu("Add value") {
                            ForEach(Self.properties.filter { p in !state.values.contains { $0.property == p } }) { property in
                                Button(property.title) {
                                    state.values.append(MaterialValueRecord(property: property, value: draft[property] ?? property.scale, basis: .typical, source: state.values.last?.source ?? ""))
                                }
                            }
                        }
                        .fixedSize()
                    }
                    .padding(.vertical, 4)
                }
            }
            Button("Add state", systemImage: "plus") {
                draft.states = (draft.states ?? []) + [MaterialState(name: L("State \((draft.states?.count ?? 0) + 1)"))]
            }
            if draft.states?.isEmpty == false {
                Text("If a state changes the strength, fatigue strength, curves and hot strength of the base material are not taken over.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
