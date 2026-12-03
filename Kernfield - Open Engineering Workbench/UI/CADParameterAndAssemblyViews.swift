import SwiftUI

/// Fusion-style "Change Parameters" table.
struct CADParameterTableView: View {
    @Binding var document: CADPartDocument
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let values = try? CADParameterResolver.values(of: document.parameters)
        VStack(alignment: .leading, spacing: 12) {
            Text(L("Parameters")).font(.title2.bold())
            Text(L("Numbers or formulas such as Spannweite/2. Feature values and sketch dimensions can use the names; changing a value rebuilds the model."))
                .font(.caption).foregroundStyle(.secondary)
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 6) {
                GridRow {
                    Text(L("Name")); Text(L("Expression")); Text(L("Unit")); Text(L("Value")); Text(L("Comment")); Text("")
                }
                .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                ForEach($document.parameters) { $parameter in
                    GridRow {
                        TextField(L("Name"), text: $parameter.name).frame(width: 120)
                        TextField(L("Expression"), text: $parameter.expression).frame(width: 180)
                        TextField(L("Unit"), text: $parameter.unit).frame(width: 50)
                        Text(values?[parameter.name].map { $0.formatted(.number.precision(.fractionLength(0...4))) } ?? "—").monospacedDigit().frame(width: 80, alignment: .trailing)
                        TextField(L("Comment"), text: $parameter.comment).frame(width: 140)
                        Button(role: .destructive) { document.parameters.removeAll { $0.id == parameter.id } } label: { Image(systemName: "trash").accessibilityLabel(L("Delete parameter \(parameter.name)")) }.buttonStyle(.plain).help(L("Delete parameter"))
                    }
                    .textFieldStyle(.roundedBorder)
                }
            }
            if let error = parameterError { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).font(.caption) }
            HStack {
                Button(L("Add parameter"), systemImage: "plus") {
                    let index = document.parameters.count + 1
                    document.parameters.append(CADParameter(name: "p\(index)", expression: "10"))
                }
                Spacer()
                Button(L("Done")) { dismiss() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(minWidth: 680)
    }

    private var parameterError: String? {
        do { _ = try CADParameterResolver.values(of: document.parameters); return nil } catch { return error.localizedDescription }
    }
}

/// Number field that also accepts a formula over the parameter table.
struct CADValueField: View {
    let value: Double
    let expression: String?
    let commit: (_ number: Double?, _ formula: String?) -> Void
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 3) {
            if expression != nil { Text("fx").font(.caption2.weight(.bold)).foregroundStyle(.purple) }
            TextField("", text: $text)
                .textFieldStyle(.roundedBorder)
                .frame(width: 92)
                .focused($focused)
                .onSubmit(apply)
                .onChange(of: focused) { _, isFocused in if !isFocused { apply() } }
                .help(expression.map { L("Formula: \($0) = \(value.formatted())") } ?? L("Number or formula, e.g. Spannweite/2"))
        }
        .onAppear(perform: reset)
        .onChange(of: value) { _, _ in if !focused { reset() } }
        .onChange(of: expression) { _, _ in if !focused { reset() } }
    }

    private func reset() { text = expression ?? value.formatted(.number.precision(.fractionLength(0...3)).grouping(.never)) }

    private func apply() {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { reset(); return }
        if let number = Double(trimmed.replacingOccurrences(of: ",", with: ".")) { commit(number, nil) } else { commit(nil, trimmed) }
    }
}

/// Placement of a component.
struct CADComponentProperties: View {
    @Binding var document: CADPartDocument
    let componentID: UUID

    var body: some View {
        if let index = document.components.firstIndex(where: { $0.id == componentID }) {
            VStack(alignment: .leading, spacing: 10) {
                Label(L("Component"), systemImage: "cube.box").font(.headline)
                TextField(L("Name"), text: $document.components[index].name).textFieldStyle(.roundedBorder)
                Toggle(L("Grounded"), isOn: $document.components[index].isGrounded)
                Text(L("Bodies: \(document.components[index].featureIDs.compactMap { id in document.features.first { $0.id == id }?.name }.joined(separator: ", "))"))
                    .font(.caption).foregroundStyle(.secondary)
                Text(L("Offset [mm]")).font(.caption).foregroundStyle(.secondary)
                HStack {
                    ForEach(0..<3, id: \.self) { axis in
                        TextField(["X", "Y", "Z"][axis], value: $document.components[index].translation[axis], format: .number).textFieldStyle(.roundedBorder)
                    }
                }
                Picker(L("Rotation axis"), selection: Binding(
                    get: { document.components[index].rotationAxis.firstIndex(where: { abs($0) > 0.5 }) ?? 2 },
                    set: { axis in document.components[index].rotationAxis = (0..<3).map { $0 == axis ? 1 : 0 } }
                )) { Text("X").tag(0); Text("Y").tag(1); Text("Z").tag(2) }
                    .pickerStyle(.segmented)
                HStack {
                    Text(L("Rotation [°]")).font(.caption)
                    TextField("", value: $document.components[index].rotationDegrees, format: .number).textFieldStyle(.roundedBorder).frame(width: 80)
                }
                Button(role: .destructive) {
                    document.joints.removeAll { $0.parentID == componentID || $0.childID == componentID }
                    document.components.remove(at: index)
                } label: { Label(L("Remove component"), systemImage: "trash") }.buttonStyle(.bordered)
            }
        }
    }
}

/// Type, axis and drive value of a joint.
struct CADJointProperties: View {
    @Binding var document: CADPartDocument
    let jointID: UUID

    var body: some View {
        if let index = document.joints.firstIndex(where: { $0.id == jointID }) {
            let joint = document.joints[index]
            VStack(alignment: .leading, spacing: 10) {
                Label(L("Joint"), systemImage: "link").font(.headline)
                TextField(L("Name"), text: $document.joints[index].name).textFieldStyle(.roundedBorder)
                Picker(L("Type"), selection: $document.joints[index].kind) {
                    ForEach(CADJointKind.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                Picker(L("Parent"), selection: $document.joints[index].parentID) {
                    ForEach(document.components) { Text($0.name).tag($0.id) }
                }
                Picker(L("Child"), selection: $document.joints[index].childID) {
                    ForEach(document.components) { Text($0.name).tag($0.id) }
                }
                if joint.kind != .rigid {
                    Picker(L("Axis"), selection: Binding(
                        get: { joint.axis.firstIndex(where: { abs($0) > 0.5 }) ?? 2 },
                        set: { axis in document.joints[index].axis = (0..<3).map { $0 == axis ? 1 : 0 } }
                    )) { Text("X").tag(0); Text("Y").tag(1); Text("Z").tag(2) }
                        .pickerStyle(.segmented)
                    Text(L("Origin [mm]")).font(.caption).foregroundStyle(.secondary)
                    HStack {
                        ForEach(0..<3, id: \.self) { axis in
                            TextField(["X", "Y", "Z"][axis], value: $document.joints[index].origin[axis], format: .number).textFieldStyle(.roundedBorder)
                        }
                    }
                    let unit = joint.kind == .revolute ? "°" : "mm"
                    let low = joint.minimum ?? (joint.kind == .revolute ? -180 : -100)
                    let high = joint.maximum ?? (joint.kind == .revolute ? 180 : 100)
                    Text(L("Position [\(unit)]")).font(.caption).foregroundStyle(.secondary)
                    HStack {
                        Slider(value: $document.joints[index].value, in: min(low, joint.value)...max(high, joint.value))
                        TextField("", value: $document.joints[index].value, format: .number).textFieldStyle(.roundedBorder).frame(width: 70)
                    }
                    HStack {
                        Text(L("Limits")).font(.caption)
                        TextField(L("min"), value: $document.joints[index].minimum, format: .number).textFieldStyle(.roundedBorder).frame(width: 70)
                        TextField(L("max"), value: $document.joints[index].maximum, format: .number).textFieldStyle(.roundedBorder).frame(width: 70)
                    }
                }
                Button(role: .destructive) { document.joints.remove(at: index) } label: { Label(L("Remove joint"), systemImage: "trash") }.buttonStyle(.bordered)
            }
        }
    }
}
