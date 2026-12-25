//
//  MaterialsWorkbenchView.swift
//  Kernfield - Open Engineering Workbench
//

import SwiftUI
import UniformTypeIdentifiers

/// Material library: catalog, own collections, project materials, comparison and selection.
struct MaterialsWorkbenchView: View {
    @Environment(WorkbenchModel.self) private var model

    private enum Page: Hashable { case library, selection }
    private enum Folder: Hashable {
        case own(MaterialPlace)
        case family(MaterialCategory, String)
    }

    @State private var page = Page.library
    @State private var folder: Folder? = .family(.metals, "Aluminium")
    @State private var selectedID: UUID?
    @State private var stateID: UUID?
    @State private var searchText = ""
    @State private var editor: MaterialEditorRequest?
    @State private var tensileImport: MaterialEditorRequest?
    @State private var selection = MaterialSelection()
    @State private var pendingDeletion: EngineeringMaterial?
    @State private var pendingCollection: MaterialCollection?
    @State private var renaming: MaterialCollection?
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header.padding(.horizontal, 28).padding(.top, 24).padding(.bottom, 16)
            Divider()
            switch page {
            case .library:
                HStack(spacing: 0) {
                    folders.frame(width: 230)
                    Divider()
                    list.frame(width: 290)
                    Divider()
                    detail.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            case .selection:
                MaterialSelectionView(selection: $selection, selected: $selectedID) { open($0) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onChange(of: selectedID) { _, _ in stateID = nil }
        .sheet(item: $editor) { request in
            MaterialEditorSheet(request: request, places: places) { material, place in
                model.saveMaterial(material, in: place)
                show(material.id, in: .own(place))
            }
        }
        .sheet(item: $tensileImport) { request in
            TensileTestImportSheet(material: request.material) { material in
                tensileImport = nil
                // The editor shows the evaluated values before anything is saved.
                editor = MaterialEditorRequest(material: material, place: request.place, isNew: request.isNew)
            }
        }
        .sheet(item: $renaming) { collection in CollectionSheet(collection: collection) }
        .confirmationDialog(L("Delete “\(pendingDeletion?.name ?? "")”?"), isPresented: Binding(get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } }), presenting: pendingDeletion) { material in
            Button("Delete", role: .destructive) { model.deleteMaterial(material.id); selectedID = nil }
        } message: { material in
            let uses = model.usesOfMaterial(material)
            Text(uses.isEmpty ? L("This cannot be undone in the library.") : L("In use: \(uses.joined(separator: ", ")). These modules then need another material. This cannot be undone in the library."))
        }
        .confirmationDialog(L("Delete the collection “\(pendingCollection?.name ?? "")”?"), isPresented: Binding(get: { pendingCollection != nil }, set: { if !$0 { pendingCollection = nil } }), presenting: pendingCollection) { collection in
            Button("Delete", role: .destructive) { model.materialLibrary.removeCollection(collection.id); folder = .own(.project); selectedID = nil }
        } message: { collection in
            Text("\(collection.materials.count) materials are deleted with it. Projects keep the copies of the materials they use.")
        }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Materials").font(.largeTitle.weight(.semibold))
                    Text("One library for FEM, optimisation, heat, CFD, gears and laminates").font(.title3).foregroundStyle(.secondary)
                }
                Spacer()
                Menu("Collections", systemImage: "folder") {
                    Button("New collection…") { renaming = MaterialCollection(name: "") }
                    Button("Import collection…") { importCollection() }
                    if case .own(.collection(let id)) = folder, let collection = model.materialLibrary.collections.first(where: { $0.id == id }) {
                        Divider()
                        Button("Rename “\(collection.name)”…") { renaming = collection }
                        Button("Export “\(collection.name)”…") { export(collection) }.disabled(collection.materials.isEmpty)
                        Button("Delete “\(collection.name)”…", role: .destructive) { pendingCollection = collection }
                    }
                }
                .fixedSize()
                Button("Import tensile test…", systemImage: "chart.xyaxis.line") { tensileImport = request(MaterialEditorRequest.blank(in: currentCategory)) }
                Button("New material…", systemImage: "plus") { editor = request(MaterialEditorRequest.blank(in: currentCategory)) }
                    .buttonStyle(.borderedProminent)
            }
            Picker("View", selection: $page) {
                Text("Library").tag(Page.library)
                Text("Compare and select").tag(Page.selection)
            }
            .pickerStyle(.segmented).labelsHidden().frame(maxWidth: 360)
            if let problem = model.materialLibrary.problem ?? message {
                Label(problem, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange)
            }
        }
    }

    private var currentCategory: MaterialCategory { if case .family(let category, _) = folder { return category } else { return .metals } }

    private var currentPlace: MaterialPlace {
        if case .own(let place) = folder { return place }
        return model.materialLibrary.collections.first.map { .collection($0.id) } ?? .project
    }

    private var places: [(place: MaterialPlace, name: String)] {
        [(.project, L("This project only"))] + model.materialLibrary.collections.map { (.collection($0.id), $0.name) }
    }

    private func request(_ material: EngineeringMaterial) -> MaterialEditorRequest { MaterialEditorRequest(material: material, place: currentPlace, isNew: true) }

    private func show(_ id: UUID, in folder: Folder) {
        searchText = ""
        self.folder = folder
        selectedID = id
        page = .library
    }

    /// Opens a material found by comparison; a state opens on its base material.
    private func open(_ id: UUID) {
        guard let found = model.material(id: id) else { return }
        let base = found.baseMaterialID ?? found.id
        show(base, in: model.place(ofMaterial: base).map(Folder.own) ?? .family(found.category, found.family))
        if base != id { Task { stateID = id } }
    }

    private func importCollection() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: MaterialCollection.fileExtension) ?? .json, .json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let ids = try model.materialLibrary.importCollections(from: url)
            message = nil
            if let id = ids.first { folder = .own(.collection(id)); selectedID = nil }
        } catch { message = error.localizedDescription }
    }

    private func export(_ collection: MaterialCollection) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = collection.name.replacingOccurrences(of: "/", with: "-") + "." + MaterialCollection.fileExtension
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try model.materialLibrary.export(collection.id, to: url); message = nil } catch { message = error.localizedDescription }
    }

    // MARK: Folders and list

    private var folders: some View {
        List(selection: $folder) {
            Section("Own materials") {
                Label("This project", systemImage: "doc").badge(model.ownMaterials(in: .project).count).tag(Folder.own(.project))
                ForEach(model.materialLibrary.collections) { collection in
                    Label(collection.name, systemImage: "folder").badge(collection.materials.count).tag(Folder.own(.collection(collection.id)))
                        .help(collection.note)
                }
            }
            ForEach(MaterialCategory.allCases) { category in
                Section(category.title) {
                    ForEach(Array(Set(MaterialCatalog.all.filter { $0.category == category }.map(\.family))).sorted(), id: \.self) { family in
                        Label(family, systemImage: category.systemImage).tag(Folder.family(category, family))
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .onChange(of: folder) { _, _ in if !listed.contains(where: { $0.id == selectedID }) { selectedID = nil } }
    }

    private var listed: [EngineeringMaterial] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let base: [EngineeringMaterial]
        if !query.isEmpty {
            // A search covers everything, whichever folder is open.
            let all = MaterialCatalog.all + model.materialLibrary.materials + model.ownMaterials(in: .project)
            base = all.filter { m in
                ([m.name, m.family, m.notes ?? ""] + (m.states ?? []).map(\.name)).contains { $0.localizedCaseInsensitiveContains(query) }
            }
        } else {
            switch folder {
            case .own(let place): base = model.ownMaterials(in: place)
            case .family(let category, let family): base = MaterialCatalog.materials(category: category, family: family)
            case nil: base = []
            }
        }
        return base.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 0) {
            TextField("Search all materials", text: $searchText).textFieldStyle(.roundedBorder).padding(12)
            if listed.isEmpty {
                ContentUnavailableView("No materials here", systemImage: "cylinder.split.1x2",
                                       description: Text("Create one, import a tensile test, or copy a catalog entry with “Copy to”."))
            } else {
                List(selection: $selectedID) {
                    ForEach(listed) { material in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text(material.name).font(.body.weight(.medium))
                                if let count = material.states?.count, count > 0 {
                                    Text("States: \(count)").font(.caption2).padding(.horizontal, 6).padding(.vertical, 2)
                                        .background(Capsule().fill(Color.secondary.opacity(0.15)))
                                }
                            }
                            Text(material.summaryLine).font(.caption2.monospaced()).foregroundStyle(.secondary).lineLimit(2)
                        }
                        .tag(material.id)
                    }
                }
                .listStyle(.plain)
            }
        }
    }

    // MARK: Detail

    @ViewBuilder private var detail: some View {
        if let base = listed.first(where: { $0.id == selectedID }) ?? listed.first {
            let material = base.withStates.first { $0.id == stateID } ?? base
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    title(base, material)
                    actions(base, material)
                    ForEach(material.problems, id: \.self) { Label($0, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
                    if let hint = material.strengthBasisHint { Label(hint, systemImage: "info.circle").font(.callout).foregroundStyle(.secondary) }
                    ForEach(MaterialProperty.groups, id: \.title) { group in values(group.title, group.properties, material) }
                    if material.isAnisotropic { directions(material) }
                    if hasCurves(material) {
                        GroupBox { MaterialCurvesView(material: material).padding(.vertical, 6).frame(maxWidth: .infinity, alignment: .leading) } label: { Text("Curves") }
                    }
                    further(base, material)
                    if let tests = material.tensileTests, !tests.isEmpty { TensileTestTableView(tests: tests) }
                }
                .padding(24)
                .frame(maxWidth: 820, alignment: .leading)
            }
            .id(material.id)
        } else {
            ContentUnavailableView("No material", systemImage: "cube.transparent", description: Text("Select a category and material."))
        }
    }

    private func hasCurves(_ m: EngineeringMaterial) -> Bool {
        m.stressStrainReference?.isUsable(kind: .stressStrain) == true || m.stressLifeReference?.isUsable(kind: .stressLife) == true || m.temperatureTable?.isEmpty == false
    }

    private func title(_ base: EngineeringMaterial, _ material: EngineeringMaterial) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(base.name).font(.title2.weight(.semibold))
            Text(verbatim: "\(base.category.title) · \(base.family)").foregroundStyle(.secondary)
            if let states = base.states, !states.isEmpty {
                Picker("Material state", selection: $stateID) {
                    Text("As listed").tag(Optional<UUID>.none)
                    ForEach(states) { Text($0.name).tag(Optional($0.id)) }
                }
                .frame(maxWidth: 420)
            }
            if let notes = material.notes, !notes.isEmpty { Text(notes).font(.callout).foregroundStyle(.secondary).textSelection(.enabled) }
        }
    }

    private func actions(_ base: EngineeringMaterial, _ material: EngineeringMaterial) -> some View {
        HStack {
            if let place = model.place(ofMaterial: base.id) {
                Button("Edit…", systemImage: "pencil") { editor = MaterialEditorRequest(material: base, place: place, isNew: false) }
                Button("Add tensile tests…", systemImage: "chart.xyaxis.line") { tensileImport = MaterialEditorRequest(material: base, place: place, isNew: false) }
                Button("Delete…", systemImage: "trash", role: .destructive) { pendingDeletion = base }.labelStyle(.iconOnly).help(L("Delete…"))
            }
            Menu("Copy to", systemImage: "doc.on.doc") {
                ForEach(places, id: \.place) { target in
                    Button(target.name) {
                        let copy = model.editableCopy(of: material)
                        model.saveMaterial(copy, in: target.place)
                        show(copy.id, in: .own(target.place))
                    }
                }
            }
            .fixedSize()
            Spacer()
            Menu("Use in", systemImage: "arrow.right.circle") {
                Button("FEM") {
                    model.femSettings.materialID = material.id
                    model.selection = .module("fem.calculix")
                    model.femStep = .setup
                }
                Button("Heat conduction") {
                    model.thermalSettings.field.materialID = material.id
                    model.selection = .module("thermal.lumped")
                }
                .disabled(material.thermalConductivityWPerMK == nil)
                Button("Flow heat transfer (CFD)") {
                    model.cfdSettings.heat.materialName = material.name
                    model.cfdSettings.heat.conductivity = material.thermalConductivityWPerMK ?? model.cfdSettings.heat.conductivity
                    model.selection = .module("cfd.openfoam")
                }
                .disabled(material.thermalConductivityWPerMK == nil)
            }
            .fixedSize()
        }
    }

    @ViewBuilder private func values(_ title: String, _ properties: [MaterialProperty], _ material: EngineeringMaterial) -> some View {
        let known = properties.filter { material[$0] != nil }
        if !known.isEmpty {
            GroupBox(title) {
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 16, verticalSpacing: 7) {
                    ForEach(known) { property in
                        let origin = material.origin(property)
                        GridRow {
                            Text(property.title).foregroundStyle(.secondary).frame(width: 210, alignment: .leading)
                            Text(text(property, material)).font(.body.monospacedDigit()).textSelection(.enabled).frame(width: 190, alignment: .leading)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(origin?.basis.title ?? L("Origin not recorded")).font(.caption).foregroundStyle(origin == nil ? .tertiary : .primary)
                                if let origin {
                                    Text(origin.source + (origin.sampleCount.map { " · n = \($0)" } ?? "")).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                                }
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 4)
            }
        }
    }

    private func text(_ property: MaterialProperty, _ material: EngineeringMaterial) -> String {
        guard let value = material[property] else { return "–" }
        var out = property.formatted(value)
        if let s = material.origin(property)?.standardDeviation, material.origin(property)?.basis == .mean { out += " ± " + property.formatted(s).split(separator: " ")[0] }
        if property == .fatigueStrength, let cycles = material.fatigueStrengthCycles { out += String(format: " · %.0e", cycles) }
        return out
    }

    private func directions(_ m: EngineeringMaterial) -> some View {
        GroupBox("Direction-dependent values") {
            VStack(alignment: .leading, spacing: 8) {
                Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 6) {
                    GridRow { Text(verbatim: ""); Text(verbatim: "1"); Text(verbatim: "2"); Text(verbatim: "3") }.foregroundStyle(.secondary)
                    direction("E [GPa]", m.youngsModulusDirectionalPa, 1e9)
                    direction(L("Tensile strength [MPa]"), m.tensileStrengthDirectionalPa, 1e6)
                    direction(L("Compressive strength [MPa]"), m.compressiveStrengthDirectionalPa, 1e6)
                    if m.shearModulusDirectionalPa?.hasAny == true || m.poissonsRatioDirectional?.hasAny == true {
                        GridRow { Text(verbatim: ""); Text(verbatim: "12"); Text(verbatim: "13"); Text(verbatim: "23") }.foregroundStyle(.secondary)
                        direction("G [GPa]", m.shearModulusDirectionalPa, 1e9)
                        direction("ν", m.poissonsRatioDirectional, 1)
                    }
                }
                Text("Directions: 1 = primary / fibre / XY · 2 = transverse · 3 = through-thickness / Z (FFF build).").font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 4)
        }
    }

    @ViewBuilder private func direction(_ title: String, _ values: DirectionalScalars?, _ scale: Double) -> some View {
        if let values, values.hasAny {
            GridRow {
                Text(title).frame(width: 210, alignment: .leading)
                ForEach(Array([values.v1, values.v2, values.v3].enumerated()), id: \.offset) { item in
                    Text(item.element.map { ($0 / scale).formatted(.number.precision(.significantDigits(1...4)).grouping(.never)) } ?? "–").monospacedDigit()
                }
            }
        }
    }

    /// Values on record that no module uses, with a switch for own materials.
    @ViewBuilder private func further(_ base: EngineeringMaterial, _ material: EngineeringMaterial) -> some View {
        let other = (material.values ?? []).filter { !$0.isActive }
        if !other.isEmpty {
            GroupBox("Further values on record") {
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                    ForEach(other) { record in
                        GridRow {
                            Text(record.property.title).foregroundStyle(.secondary)
                            Text(record.property.formatted(record.value)).monospacedDigit()
                            Text(record.basis.title)
                            Text(record.source).font(.caption).foregroundStyle(.secondary)
                            if material.id == base.id, let place = model.place(ofMaterial: base.id) {
                                Button("Calculate with this value") {
                                    var changed = base
                                    changed.activate(record: record.id)
                                    model.saveMaterial(changed, in: place)
                                }
                                .controlSize(.small)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 4)
            }
        }
    }
}

/// Name and note of a collection; a new one is created on saving.
private struct CollectionSheet: View {
    @Environment(WorkbenchModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State var collection: MaterialCollection

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Collection").font(.title2.weight(.semibold))
            TextField("Name", text: $collection.name)
            TextField("Note", text: $collection.note)
            Text("Collections belong to this Mac and are available in every project. Export one to pass it on.").font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    let library = model.materialLibrary
                    let id = library.collections.contains { $0.id == collection.id } ? collection.id : library.addCollection(named: collection.name)
                    library.updateCollection(id, name: collection.name, note: collection.note)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(collection.name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .textFieldStyle(.roundedBorder)
        .padding(24).frame(width: 420)
    }
}
