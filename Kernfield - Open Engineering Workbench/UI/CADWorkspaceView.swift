import SwiftUI

/// Deliberately small first surface for Kernfield's native CAD direction.
/// It is useful today as a persistent feature brief and stays independent from
/// the kernel that will eventually turn it into B-rep geometry.
struct CADWorkspaceView: View {
    @Environment(WorkbenchModel.self) private var model
    @State private var selectedFeatureID: UUID?

    var body: some View {
        @Bindable var model = model
        GroupBox("Parametric CAD · preview") {
            VStack(alignment: .leading, spacing: 14) {
                Text("Build a part as a feature history. This document is saved with the project and is ready for a later OpenCASCADE or implicit-geometry backend.")
                    .foregroundStyle(.secondary)

                CADArchitectureStrip()

                HStack(alignment: .bottom, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Document")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField("Part name", text: $model.cadDocument.name)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 220)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Evaluation backend")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Picker("Evaluation backend", selection: $model.cadDocument.backend) {
                            ForEach(CADBackendChoice.allCases) { backend in
                                Text("\(backend.title) · \(backend.availability)").tag(backend)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 260)
                    }
                    Picker("Units", selection: $model.cadDocument.unitSystem) {
                        ForEach(CADUnitSystem.allCases) { unit in Text(unit.title).tag(unit) }
                    }
                    .frame(width: 140)
                    Spacer()
                    Button("Save CAD document", systemImage: "square.and.arrow.down") { save() }
                }

                Divider()

                HStack(alignment: .top, spacing: 18) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Feature history")
                            .font(.headline)
                        Text("Add design intent now; primitive parameters can later be evaluated by a solid kernel.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        HStack(spacing: 6) {
                            featureButton(.box)
                            featureButton(.cylinder)
                            featureButton(.sketchExtrude)
                        }
                        HStack(spacing: 6) {
                            featureButton(.fillet)
                            featureButton(.boolean)
                        }

                        if model.cadDocument.features.isEmpty {
                            ContentUnavailableView("No CAD features", systemImage: "square.dashed", description: Text("Start with a box, cylinder, or a prepared sketch extrusion."))
                                .frame(minHeight: 130)
                        } else {
                            ForEach($model.cadDocument.features) { $feature in
                                CADFeatureRow(feature: $feature, isSelected: selectedFeatureID == feature.id) {
                                    selectedFeatureID = feature.id
                                } remove: {
                                    model.cadDocument.features.removeAll { $0.id == feature.id }
                                    if selectedFeatureID == feature.id { selectedFeatureID = nil }
                                    save()
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    CADReadinessPanel(document: model.cadDocument)
                        .frame(width: 290)
                }
            }
            .padding(.vertical, 4)
        }
    }

    @ViewBuilder
    private func featureButton(_ kind: CADFeatureKind) -> some View {
        Button(kind.title) {
            let feature = CADFeature.primitive(kind)
            model.cadDocument.features.append(feature)
            selectedFeatureID = feature.id
            save()
        }
        .buttonStyle(.bordered)
        .help(kind.implementationNote)
    }

    private func save() {
        do {
            try model.saveProject()
        } catch {
            model.statusMessage = error.localizedDescription
        }
    }
}

private struct CADFeatureRow: View {
    @Binding var feature: CADFeature
    let isSelected: Bool
    let select: () -> Void
    let remove: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Toggle(isOn: $feature.isEnabled) {
                    Text(feature.kind.title)
                        .font(.subheadline.weight(.semibold))
                }
                .toggleStyle(.checkbox)
                TextField("Feature name", text: $feature.name)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 190)
                Spacer()
                Button(role: .destructive, action: remove) {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
            }
            if !feature.parameters.isEmpty {
                FlowLayout(spacing: 8) {
                    ForEach(feature.parameters.keys.sorted(), id: \.self) { key in
                        HStack(spacing: 4) {
                            Text(key).foregroundStyle(.secondary)
                            TextField(key, value: valueBinding(for: key), format: .number.precision(.fractionLength(0...3)))
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 76)
                        }
                        .font(.caption)
                    }
                }
            }
            Text(feature.kind.implementationNote)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(isSelected ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.035)))
        .contentShape(Rectangle())
        .onTapGesture(perform: select)
    }

    private func valueBinding(for key: String) -> Binding<Double> {
        Binding(
            get: { feature.parameters[key] ?? 0 },
            set: { feature.parameters[key] = $0 }
        )
    }
}

private struct CADReadinessPanel: View {
    let document: CADPartDocument

    private var messages: [String] { SchematicGeometryBackend().validate(document: document) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Kernel readiness", systemImage: "cube.transparent")
                .font(.headline)
            readiness(L("Import / mesh"), detail: L("Available now"), ready: true)
            readiness(L("Feature document"), detail: L("Available now"), ready: true)
            readiness(L("Sketch constraints"), detail: L("Persisted constraint model"), ready: true)
            readiness(L("B-rep and STEP export"), detail: L("OpenCASCADE bridge"), ready: true)
            readiness(L("Implicit / lattice body"), detail: L("Field backend"), ready: false)
            ForEach(messages, id: \.self) { message in
                Text(message).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.04)))
    }

    private func readiness(_ title: String, detail: String, ready: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Image(systemName: ready ? "checkmark.circle.fill" : "clock")
                .foregroundStyle(ready ? .green : .secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.caption.weight(.medium))
                Text(detail).font(.caption2).foregroundStyle(.secondary)
            }
        }
    }
}

private struct CADArchitectureStrip: View {
    var body: some View {
        HStack(spacing: 6) {
            node(L("CAD workspace"), icon: "pencil.and.outline")
            arrow
            node(L("Geometry API"), icon: "arrow.triangle.branch")
            arrow
            node(L("Backend"), icon: "cube.transparent")
            arrow
            node(L("B-rep / mesh"), icon: "square.3.layers.3d")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 9).fill(Color.accentColor.opacity(0.07)))
    }

    private var arrow: some View { Image(systemName: "arrow.right").foregroundStyle(.secondary).font(.caption) }

    private func node(_ title: String, icon: String) -> some View {
        Label(title, systemImage: icon)
            .font(.caption.weight(.medium))
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(Capsule().fill(Color.primary.opacity(0.07)))
    }
}

/// A minimal wrapping layout keeps feature parameters readable in narrow panels.
private struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = positions(in: proposal.width ?? .greatestFiniteMagnitude, subviews: subviews)
        return CGSize(width: proposal.width ?? sizes.width, height: sizes.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var lineHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x + size.width > bounds.maxX, x > bounds.minX {
                x = bounds.minX; y += lineHeight + spacing; lineHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
    }

    private func positions(in width: CGFloat, subviews: Subviews) -> (width: CGFloat, height: CGFloat) {
        var x: CGFloat = 0; var y: CGFloat = 0; var lineHeight: CGFloat = 0; var usedWidth: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x + size.width > width, x > 0 { x = 0; y += lineHeight + spacing; lineHeight = 0 }
            x += size.width + spacing; usedWidth = max(usedWidth, x - spacing); lineHeight = max(lineHeight, size.height)
        }
        return (usedWidth, y + lineHeight)
    }
}
