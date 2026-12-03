import SwiftUI

struct CADToolLibraryView: View {
    @Binding var document: CADPartDocument
    @Environment(\.dismiss) private var dismiss
    @State private var draft = CADToolDraft(tool: .fillet)
    var body: some View {
        VStack(alignment:.leading,spacing:16) {
            Text(L("CAD tools")).font(.title2.bold())
            HStack(alignment:.top,spacing:24) {
                VStack(alignment:.leading) {
                    ForEach(CADPlannedTool.allCases) { tool in
                        Button { draft = CADToolDraft(tool:tool) } label: {
                            VStack(alignment:.leading) { Text(tool.title); Text(tool.group).font(.caption).foregroundStyle(.secondary) }.frame(maxWidth:.infinity,alignment:.leading)
                        }.buttonStyle(.bordered).tint(draft.tool == tool ? .accentColor : .secondary)
                    }
                }.frame(width:220)
                Form {
                    Text(draft.tool.title).font(.headline)
                    Text(L("Adds a parameterised step to the feature history."))
                        .foregroundStyle(.secondary)
                    TextField(L("Name"),text:$draft.name)
                    ForEach(draft.parameters.keys.sorted(),id:\.self) { key in
                        TextField(parameterTitle(key),value:Binding(get:{draft.parameters[key] ?? 0},set:{draft.parameters[key] = $0}),format:.number)
                    }
                    if draft.tool == .boolean {
                        Picker(L("Operation"),selection:$draft.booleanOperation) {
                            Text(L("Union")).tag(CADBooleanOperation.union)
                            Text(L("Subtract")).tag(CADBooleanOperation.subtract)
                            Text(L("Intersect")).tag(CADBooleanOperation.intersect)
                        }
                    }
                    ForEach(draft.tool.roles,id:\.self) { role in
                        if [.edges,.faces].contains(role) {
                            Text(role == .edges
                                 ? L("Edge 0 = all edges; otherwise use the B-rep edge number.")
                                 : L("Face number chooses the opening.")).font(.caption)
                        } else {
                            Picker(role.title,selection:referenceBinding(role)) {
                                Text(L("Select later")).tag(UUID?.none)
                                ForEach(candidates(role)) { feature in Text(feature.name).tag(Optional(feature.id)) }
                            }
                        }
                    }
                    Text(L("References are stored with the feature. Kernfield validates the required bodies, profiles and axes before B-rep construction.")).font(.caption).foregroundStyle(.secondary)
                }.frame(width:380)
            }
            if !document.toolDrafts.isEmpty {
                Text(L("Saved drafts")).font(.headline)
                ScrollView { VStack {
                    ForEach(document.toolDrafts) { saved in
                        HStack { Button(saved.name) { draft = saved }; Spacer(); Button(L("Remove"), systemImage: "trash") { document.toolDrafts.removeAll { $0.id == saved.id } } }
                    }
                } }.frame(maxHeight:100)
            }
            HStack {
                Button(L("Close")) { dismiss() }; Spacer()
                Button(L("Save draft"), systemImage: "square.and.arrow.down") {
                    if let i = document.toolDrafts.firstIndex(where:{$0.id == draft.id}) { document.toolDrafts[i] = draft } else { document.toolDrafts.append(draft) }
                }.buttonStyle(.borderedProminent).disabled(!draft.validParameters || draft.name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
                Button(L("Create feature"), systemImage: "checkmark") {
                    guard let feature = draft.makeFeature() else { return }
                    document.features.append(feature)
                    if let i = document.toolDrafts.firstIndex(where: { $0.id == draft.id }) { document.toolDrafts[i] = draft }
                    else { document.toolDrafts.append(draft) }
                    dismiss()
                }.buttonStyle(.borderedProminent)
                    .disabled(!draft.validParameters || draft.name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || !hasRequiredReferences)
            }
        }.padding(24)
    }
    private func parameterTitle(_ key:String)->String {
        let unit = document.unitSystem == .millimetres ? "mm" : "m"
        switch key {
        case "radius": return L("Radius") + " [\(unit)]"
        case "distance": return L("Chamfer distance") + " [\(unit)]"
        case "thickness": return L("Wall thickness") + " [\(unit)]"
        case "depth": return L("Depth") + " [\(unit)]"
        case "offset": return L("Profile offset") + " [\(unit)]"
        case "faceIndex": return L("Face number")
        case "angle": return L("Angle [°]")
        case "edgeIndex": return L("Edge number (0 = all)")
        case "count": return L("Count")
        default: return key
        }
    }
    private func candidates(_ role:CADReferenceRole)->[CADFeature] {
        document.features.filter { f in
            guard f.isEnabled else { return false }
            switch role {
            case .profile,.endProfile: return [.sketchRectangle,.sketchCircle].contains(f.kind)
            case .axis,.path: return f.kind == .sketchLine
            case .body,.toolBody: return [.box,.cylinder,.sphere,.cone,.sketchExtrude,.revolve,.sweep,.loft,.pocket,.fillet,.chamfer,.shell,.mirror,.pattern,.boolean].contains(f.kind)
            default: return false
            }
        }
    }
    private func referenceBinding(_ role:CADReferenceRole)->Binding<UUID?> {
        Binding(get:{draft.references.first(where:{$0.role == role})?.featureID},set:{ id in
            draft.references.removeAll {$0.role == role}
            if let id { draft.references.append(CADToolReference(role:role,featureID:id)) }
        })
    }
    private var hasRequiredReferences: Bool {
        draft.tool.roles.filter { ![.edges, .faces].contains($0) }.allSatisfy { role in
            draft.references.contains(where: { $0.role == role })
        }
    }
}
