import SceneKit
import SwiftUI

enum CADViewpoint: String, CaseIterable, Identifiable, Equatable {
    case isometric, front, top, right
    var id: String { rawValue }
    var title: String {
        switch self {
        case .isometric: return L("Isometric")
        case .front: return L("Front")
        case .top: return L("Top")
        case .right: return L("Right")
        }
    }
}

/// A modelling command with its own dialog and live preview, like Fusion's
/// command panels. The draft feature is evaluated with the document but only
/// enters the history when the user confirms it.
private enum CADCommand: Equatable {
    case extrude(CADFeature)
    case revolve(CADFeature)
    case fillet(CADFeature)
    case chamfer(CADFeature)
    case shell(CADFeature)
    case mirror(CADFeature)
    case pattern(CADFeature)

    var draft: CADFeature {
        switch self {
        case .extrude(let f), .revolve(let f), .fillet(let f), .chamfer(let f), .shell(let f), .mirror(let f), .pattern(let f): return f
        }
    }

    func with(_ feature: CADFeature) -> CADCommand {
        switch self {
        case .extrude: return .extrude(feature)
        case .revolve: return .revolve(feature)
        case .shell: return .shell(feature)
        case .mirror: return .mirror(feature)
        case .pattern: return .pattern(feature)
        case .fillet: return .fillet(feature)
        case .chamfer: return .chamfer(feature)
        }
    }
}

/// Fusion-style CAD workspace: grouped toolbar on top, browser on the left,
/// context-sensitive properties on the right and the feature timeline below.
struct CADStudioView: View {
    @Environment(WorkbenchModel.self) private var model
    @State private var selectedFeatureID: UUID?
    @State private var selectedPlane: CADSketchPlane? = .xy
    @State private var selectedFaceFeatureID: UUID?
    @State private var selectedTopology: CADTopologySelection?
    @State private var isSketching = false
    @State private var sketchTool: SketchTool = .line
    @State private var viewpoint: CADViewpoint = .isometric
    @State private var isMeasuring = false
    @State private var measurementPoints: [(UUID, SIMD3<Double>)] = []
    @State private var selectedProfiles: Set<CADProfileSelection> = []
    @State private var selectedEdges: [CADEdgeReference] = []
    @State private var selectedEdgeBodyID: UUID?
    @State private var command: CADCommand?
    @State private var showsToolLibrary = false
    @State private var selectedFaces: [CADFaceReference] = []
    @State private var selectedFaceBodyID: UUID?
    /// Offset of the sketch workplane being edited (sketch on a body face).
    @State private var sketchOffset = 0.0
    @State private var showsParameters = false
    @State private var selectedComponentID: UUID?
    @State private var selectedJointID: UUID?
    @State private var interferences: [CADInterference]?
    @State private var isCheckingInterference = false
    @State private var sectionActive = false
    /// 0 = XY plane (cuts along Z), 1 = XZ (along Y), 2 = YZ (along X).
    @State private var sectionPlaneIndex = 1
    @State private var sectionOffset = 0.0
    @State private var sectionFlipped = false
    /// Shown when Sketch is invoked without a face; XY/XZ/YZ or cancel.
    @State private var showsSketchPlanePicker = false
    @AppStorage("Kernfield.lastSketchPlane") private var lastSketchPlaneRaw = "xy"
    let close: () -> Void

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            titleBar(model: model)
            Divider()
            if !isSketching {
                toolbar
                Divider()
            }
            HStack(spacing: 0) {
                CADBrowser(document: $model.cadDocument, preview: model.cadPreview, selectedFeatureID: $selectedFeatureID, selectedPlane: $selectedPlane,
                           selectedComponentID: $selectedComponentID, selectedJointID: $selectedJointID, openParameters: { showsParameters = true }) { plane, offset in
                    startSketch(on: plane, offset: offset)
                }
                .frame(width: 236)
                Divider()
                viewport(model: model)
                .frame(minWidth: 520, maxWidth: .infinity, maxHeight: .infinity)
                if !isSketching {
                    Divider()
                    propertiesPanel(model: model).frame(width: 286)
                }
            }
            .frame(minHeight: 520)
            Divider()
            CADTimeline(document: $model.cadDocument, selectedFeatureID: $selectedFeatureID, editSketch: { plane, offset in startSketch(on: plane, offset: offset) }, deleteFeature: delete)
        }
        .sheet(isPresented: $showsToolLibrary, onDismiss: save) { CADToolLibraryView(document: $model.cadDocument) }
        .sheet(isPresented: $showsParameters, onDismiss: save) { CADParameterTableView(document: $model.cadDocument) }
        .confirmationDialog(L("Sketch plane"), isPresented: $showsSketchPlanePicker, titleVisibility: .visible) {
            ForEach(CADSketchPlane.allCases.sorted { $0.rawValue == lastSketchPlaneRaw && $1.rawValue != lastSketchPlaneRaw }) { plane in
                Button(L("\(plane.rawValue.uppercased()) plane")) {
                    lastSketchPlaneRaw = plane.rawValue
                    startSketch(on: plane, offset: 0)
                }
            }
            if selectedFaces.count == 1, selectedFaces.first?.workplane != nil {
                Button(L("Selected face")) { startSketchOnSelection(preferFace: true) }
            }
            Button(L("Cancel"), role: .cancel) {}
        } message: {
            Text(L("Choose XY, XZ or YZ, or a selected flat face. The geometric origin stays fixed."))
        }
        .onChange(of: model.cadDocument.parameters) { _, _ in applyParameters() }
        .onChange(of: model.cadDocument.hiddenFeatureIDs) { _, _ in save() }
        .onChange(of: model.cadDocument.features) { _, _ in CADSketchProjection.refresh(&model.cadDocument) }
        .onChange(of: displayDocument) { _, document in model.scheduleCADPreview(for: document) }
        .onChange(of: model.cadMenuAction) { _, action in
            guard let action else { return }
            handleCADMenuAction(action)
            model.cadMenuAction = nil
        }
        .onAppear {
            if let plane = CADSketchPlane(rawValue: lastSketchPlaneRaw) { selectedPlane = plane }
            model.scheduleCADPreview(for: displayDocument, delay: .zero)
            model.cadStudioActive = true
        }
        .onDisappear { model.cadStudioActive = false }
    }

    private func viewport(model: WorkbenchModel) -> some View {
        @Bindable var model = model
        return ZStack(alignment: .top) {
            CADSceneView(
                document: displayDocument,
                preview: model.cadPreview,
                previewVersion: model.cadPreviewVersion,
                selectedFeatureID: selectedFeatureID,
                selectedEdges: selectedEdges,
                selectedProfiles: selectedProfiles,
                selectedPlane: selectedPlane,
                viewpoint: viewpoint,
                measurementActive: isMeasuring,
                section: sectionPlane,
                prefersAxes: commandTakesAxis,
                selectedFaces: selectedFaces,
                onFeaturePicked: pickFeature,
                onTopologyPicked: { topology in selectedTopology = topology },
                onPointPicked: { id, point in addMeasurementPoint(featureID: id, point: point) },
                onEdgePicked: pickEdge,
                onProfilePicked: pickProfile,
                onAxisPicked: { axis in
                    guard commandTakesAxis else { return }
                    updateDraft { $0.supportFeatureID = nil; $0.parameters["axis"] = Double(axis) }
                },
                onEmptyPicked: {
                    guard command == nil else { return }
                    selectedEdges = []; selectedEdgeBodyID = nil; selectedProfiles = []; selectedFeatureID = nil; selectedFaceFeatureID = nil
                    selectedFaces = []; selectedFaceBodyID = nil
                },
                onFacePicked: pickFace
            )
            viewportOverlay(model: model)
            if sectionActive && !isSketching { sectionControls }
            if isSketching {
                CADSketchEditor(document: $model.cadDocument, tool: $sketchTool, plane: selectedPlane ?? .xy, offset: sketchOffset, supportFeatureID: selectedFaceFeatureID, selectedProfiles: $selectedProfiles, finish: finishSketch, cancel: { isSketching = false }, extrude: {
                    finishSketch()
                    beginExtrude()
                })
            }
        }
    }

    /// Revolve and circular patterns take a sketch line or an origin axis.
    private var commandTakesAxis: Bool {
        guard let command else { return false }
        return command.draft.kind == .revolve || (command.draft.kind == .pattern && command.draft.parameters["circular"] == 1)
    }

    private func pickFeature(_ id: UUID) {
        if commandTakesAxis, model.cadDocument.features.contains(where: { $0.id == id && $0.kind == .sketchLine }) {
            updateDraft { $0.supportFeatureID = id; $0.parameters["axis"] = 0 }
            selectedFeatureID = id
            return
        }
        selectedFeatureID = id
        selectedFaceFeatureID = id
        if command == nil { selectedEdges = []; selectedProfiles = []; selectedFaces = [] }
    }

    private func pickFace(_ face: CADBRepPreview.Face, additive: Bool) {
        guard let body = face.bodyFeatureID else { return }
        // Body commands (mirror, pattern) only need the body.
        if let kind = command?.draft.kind, kind == .mirror || kind == .pattern { selectedFeatureID = body; return }
        guard command == nil || command?.draft.kind == .shell || (command?.draft.kind == .sketchExtrude && selectedProfiles.isEmpty) else { return }
        isMeasuring = false
        if selectedFaceBodyID != body { selectedFaces = [] }
        selectedFaceBodyID = body
        selectedFeatureID = body
        selectedEdges = []
        selectedProfiles = []
        let reference = face.reference
        if let index = selectedFaces.firstIndex(where: { face.matches($0) }) {
            if additive || command != nil { selectedFaces.remove(at: index) }
        } else if additive || command != nil {
            selectedFaces.append(reference)
        } else {
            selectedFaces = [reference]
        }
        if selectedFaces.isEmpty { selectedFaceBodyID = nil }
    }

    /// Sketch on a selected flat face, or ask for XY/XZ/YZ when no face is ready.
    private func startSketchOnSelection(preferFace: Bool = false) {
        if preferFace || selectedFaces.count == 1, let workplane = selectedFaces.first?.workplane {
            startSketch(on: workplane.plane, offset: (workplane.offset * 1e6).rounded() / 1e6)
            return
        }
        if selectedFaces.count == 1, selectedFaces.first?.workplane == nil {
            // Non-planar / non-axis-aligned face: still ask for a standard plane.
            showsSketchPlanePicker = true
            return
        }
        showsSketchPlanePicker = true
    }

    private func handleCADMenuAction(_ action: WorkbenchModel.CADMenuAction) {
        switch action {
        case .startSketch: startSketchOnSelection()
        case .sketchXY: startSketch(on: .xy, offset: 0)
        case .sketchXZ: startSketch(on: .xz, offset: 0)
        case .sketchYZ: startSketch(on: .yz, offset: 0)
        case .measure:
            isMeasuring.toggle()
            measurementPoints = []
        case .cancelCommand:
            if isSketching { isSketching = false }
            else { command = nil; isMeasuring = false }
        }
    }

    // MARK: - Title bar and toolbar

    private func titleBar(model: WorkbenchModel) -> some View {
        @Bindable var model = model
        return HStack(spacing: 12) {
            Button(action: close) { Label(L("Geometry"), systemImage: "chevron.left") }.buttonStyle(.bordered)
            Divider().frame(height: 22)
            TextField(L("CAD studio"), text: $model.cadDocument.name)
                .textFieldStyle(.plain)
                .font(.title3.weight(.semibold))
                .frame(minWidth: 120, maxWidth: 240)
                .accessibilityIdentifier("cad.studio.name")
                .onSubmit(save)
            if model.isCADPreviewEvaluating {
                ProgressView().controlSize(.small)
                Text(L("Updating solid…")).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button(L("Check in FEM"), systemImage: "cube") { model.checkCADInFEM() }
                .buttonStyle(.bordered)
                .help(L("Uses the part as project geometry and opens FEM to check it."))
                .disabled(model.isCADEvaluating || !OpenCASCADEBRepService.hasSolidFeature(model.cadDocument))
            Button(model.isCADEvaluating ? L("Building B-rep…") : L("Use as project geometry")) { model.meshCADPart() }
                .buttonStyle(.bordered)
                .help(L("Choose the mesh quality, then build the work mesh for FEM, CFD and Topo-Opt from the edited part."))
                .disabled(model.projectBundleURL == nil || model.isSTEPImportRunning || model.isCADEvaluating || !OpenCASCADEBRepService.hasSolidFeature(model.cadDocument))
            Button(L("Save"), action: save).buttonStyle(.borderedProminent)
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
    }

    private var toolbar: some View {
        HStack(alignment: .top, spacing: 0) {
            CADToolbarGroup(title: L("Create")) {
                CADToolButton(title: L("Sketch"), systemImage: "pencil.and.outline") { startSketchOnSelection() }
                CADToolButton(title: L("Extrude"), systemImage: "square.stack.3d.up.fill", isActive: isCommand(.sketchExtrude)) { beginExtrude() }
                CADToolButton(title: L("Revolve"), systemImage: "rotate.3d", isActive: isCommand(.revolve)) { beginRevolve() }
                CADToolButton(title: L("Box"), systemImage: "cube") { addSolid(.box) }
            } menu: {
                Button(L("Create sketch"), systemImage: "pencil.and.outline") { startSketchOnSelection() }
                Button(L("Extrude"), systemImage: "arrow.up.square") { beginExtrude() }
                Button(L("Revolve"), systemImage: "arrow.triangle.2.circlepath") { beginRevolve() }
                Button(L("Sweep, loft…"), systemImage: "point.topleft.down.to.point.bottomright.curvepath") { showsToolLibrary = true }
                Divider()
                Button(L("Box"), systemImage: "cube") { addSolid(.box) }
                Button(L("Cylinder"), systemImage: "cylinder") { addSolid(.cylinder) }
                Button(L("Sphere"), systemImage: "globe") { addSolid(.sphere) }
                Button(L("Cone"), systemImage: "cone") { addSolid(.cone) }
                Divider()
                Button(L("Mirror"), systemImage: "arrow.left.and.right.righttriangle.left.righttriangle.right") { beginBodyCommand(.mirror) }
                Button(L("Pattern"), systemImage: "square.grid.3x3") { beginBodyCommand(.pattern) }
            }
            CADToolbarDivider()
            CADToolbarGroup(title: L("Modify")) {
                CADToolButton(title: L("Fillet"), systemImage: "app", isActive: isCommand(.fillet)) { beginEdgeCommand(.fillet) }
                CADToolButton(title: L("Chamfer"), systemImage: "square.on.square.squareshape.controlhandles", isActive: isCommand(.chamfer)) { beginEdgeCommand(.chamfer) }
                CADToolButton(title: L("Shell"), systemImage: "shippingbox", isActive: isCommand(.shell)) { beginShell() }
                CADToolButton(title: L("Delete"), systemImage: "trash", isEnabled: selectedFeatureID != nil) { if let selectedFeatureID { delete(selectedFeatureID) } }
            } menu: {
                Button(L("Fillet"), systemImage: "app") { beginEdgeCommand(.fillet) }
                Button(L("Chamfer"), systemImage: "diamond") { beginEdgeCommand(.chamfer) }
                Button(L("Shell"), systemImage: "cube.transparent") { beginShell() }
                Button(L("Pocket, combine…"), systemImage: "minus.square") { showsToolLibrary = true }
                Divider()
                Button(L("Delete"), systemImage: "trash") { if let selectedFeatureID { delete(selectedFeatureID) } }.disabled(selectedFeatureID == nil)
            }
            CADToolbarDivider()
            CADToolbarGroup(title: L("Construct")) {
                ForEach(CADSketchPlane.allCases) { plane in
                    CADToolButton(title: plane.rawValue.uppercased(), systemImage: "square.dashed", isActive: selectedPlane == plane) { selectedPlane = plane; selectedFaceFeatureID = nil }
                }
            } menu: {
                ForEach(CADSketchPlane.allCases) { plane in
                    Button(L("Sketch on \(plane.rawValue.uppercased()) plane")) { startSketch(on: plane, offset: 0) }
                }
            }
            CADToolbarDivider()
            CADToolbarGroup(title: L("Assemble")) {
                CADToolButton(title: L("Component"), systemImage: "cube.box", isEnabled: selectedSolid != nil) { makeComponent() }
                CADToolButton(title: L("Joint"), systemImage: "link", isEnabled: model.cadDocument.components.count >= 2) { makeJoint() }
                CADToolButton(title: L("Interference"), systemImage: "exclamationmark.square", isEnabled: !isCheckingInterference && OpenCASCADEBRepService.hasSolidFeature(model.cadDocument)) { checkInterference() }
            } menu: {
                Button(L("New component from selected body"), systemImage: "plus.square.on.square") { makeComponent() }.disabled(selectedSolid == nil)
                Button(L("New joint"), systemImage: "link") { makeJoint() }.disabled(model.cadDocument.components.count < 2)
                Button(L("Check interference"), systemImage: "exclamationmark.triangle") { checkInterference() }
                Button(L("Parameters…"), systemImage: "slider.horizontal.3") { showsParameters = true }
            }
            CADToolbarDivider()
            CADToolbarGroup(title: L("Inspect")) {
                CADToolButton(title: L("Measure"), systemImage: "ruler", isActive: isMeasuring) {
                    isMeasuring.toggle()
                    measurementPoints = []
                }
                CADToolButton(title: L("Section"), systemImage: "square.split.diagonal", isActive: sectionActive) { toggleSection() }
            } menu: {
                Button(sectionActive ? L("Close section analysis") : L("Section analysis")) { toggleSection() }
                Button(isMeasuring ? L("Stop measuring") : L("Measure")) { isMeasuring.toggle(); measurementPoints = [] }
                Button(L("Rebuild solid"), systemImage: "arrow.clockwise") { model.scheduleCADPreview(for: displayDocument, delay: .zero) }
            }
            CADToolbarDivider()
            CADToolbarGroup(title: L("Insert")) {
                CADToolButton(title: L("STEP"), systemImage: "square.and.arrow.down", isEnabled: model.projectBundleURL != nil) { model.importSTEPIntoCAD() }
                CADToolButton(title: L("Export"), systemImage: "square.and.arrow.up", isEnabled: model.projectBundleURL != nil && OpenCASCADEBRepService.hasSolidFeature(model.cadDocument)) { model.exportCADSTEP(schema: .ap214) }
            } menu: {
                Button(L("Import STEP as body…"), systemImage: "square.and.arrow.down") { model.importSTEPIntoCAD() }.disabled(model.projectBundleURL == nil)
                ForEach(OpenCASCADEBRepService.STEPSchema.allCases) { schema in
                    Button(L("Export STEP (\(schema.title))…")) { model.exportCADSTEP(schema: schema) }
                        .disabled(model.projectBundleURL == nil || !OpenCASCADEBRepService.hasSolidFeature(model.cadDocument))
                }
                Divider()
                Button(L("Import part as project geometry…"), systemImage: "square.and.arrow.down") { model.importGeometry() }.disabled(model.projectBundleURL == nil)
            }
            Spacer()
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(Color.primary.opacity(0.03))
    }

    /// Bounds of the bodies along the current section normal.
    private var sectionRange: ClosedRange<Double> {
        guard let box = model.cadPreview?.boundingBox else { return -100...100 }
        let axis = sectionPlaneIndex == 0 ? 2 : (sectionPlaneIndex == 1 ? 1 : 0)
        let low = box.min[axis], high = box.max[axis]
        let margin = max(1, (high - low) * 0.02)
        return (low - margin)...(high + margin)
    }

    private var sectionPlane: CADSectionPlane? {
        guard sectionActive else { return nil }
        var normal: SIMD3<Double> = sectionPlaneIndex == 0 ? SIMD3(0, 0, 1) : (sectionPlaneIndex == 1 ? SIMD3(0, 1, 0) : SIMD3(1, 0, 0))
        var offset = sectionOffset
        if sectionFlipped { normal = -normal; offset = -offset }
        return CADSectionPlane(normal: normal, offset: offset)
    }

    private func toggleSection() {
        sectionActive.toggle()
        if sectionActive {
            let range = sectionRange
            sectionOffset = (range.lowerBound + range.upperBound) / 2
        }
    }

    private var sectionControls: some View {
        VStack {
            Spacer()
            HStack(spacing: 10) {
                Label(L("Section"), systemImage: "square.split.diagonal").font(.callout.weight(.semibold))
                Picker("", selection: $sectionPlaneIndex) {
                    Text("XY").tag(0); Text("XZ").tag(1); Text("YZ").tag(2)
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 140)
                .onChange(of: sectionPlaneIndex) { _, _ in
                    let range = sectionRange
                    sectionOffset = (range.lowerBound + range.upperBound) / 2
                }
                Slider(value: $sectionOffset, in: sectionRange).frame(minWidth: 160, maxWidth: 280)
                TextField("", value: $sectionOffset, format: .number.precision(.fractionLength(0...2)))
                    .textFieldStyle(.roundedBorder).frame(width: 70)
                Text(model.cadDocument.unitSystem == .millimetres ? "mm" : "m").foregroundStyle(.secondary)
                Toggle(L("Flip"), isOn: $sectionFlipped).toggleStyle(.button)
                Button { sectionActive = false } label: { Image(systemName: "xmark.circle.fill").accessibilityLabel(L("Close section analysis")) }.buttonStyle(.plain).help(L("Close section analysis"))
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
            .padding(.bottom, 44)
        }
    }

    @ViewBuilder private func viewportOverlay(model: WorkbenchModel) -> some View {
        VStack(spacing: 8) {
            if let error = model.cadPreviewError, !isSketching {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout).foregroundStyle(.white).lineLimit(3)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(Color.red.opacity(0.85), in: RoundedRectangle(cornerRadius: 8))
            }
            Spacer()
            if let distance = measuredDistance {
                Text(L("Distance: \(distance.formatted(.number.precision(.fractionLength(2)))) mm"))
                    .font(.callout.monospacedDigit()).padding(9).background(.regularMaterial, in: Capsule())
            } else if !isSketching, let hint = selectionHint {
                Text(hint).font(.caption).padding(.horizontal, 10).padding(.vertical, 6).background(.regularMaterial, in: Capsule())
            }
        }
        .padding(12)
        .allowsHitTesting(false)
    }

    private var selectionHint: String? {
        if isMeasuring { return L("Click two points on the bodies to measure their distance.") }
        if !selectedEdges.isEmpty { return L("\(selectedEdges.count) edge(s) selected · Fillet or Chamfer · Shift-click adds edges") }
        if !selectedFaces.isEmpty { return L("\(selectedFaces.count) face(s) selected · Extrude (press/pull), Shell or Sketch on face · Shift-click adds faces") }
        if !selectedProfiles.isEmpty { return L("\(selectedProfiles.count) profile(s) selected · Extrude · Shift-click adds profiles") }
        if model.cadPreview == nil && OpenCASCADEBRepService.hasSolidFeature(model.cadDocument) && model.cadPreviewError == nil && !model.isCADPreviewEvaluating {
            return L("Simplified preview · install Gmsh for the exact B-rep with edge selection")
        }
        return L("Click edges, faces or shaded sketch profiles to select · drag to orbit")
    }

    // MARK: - Properties panel

    @ViewBuilder private func propertiesPanel(model: WorkbenchModel) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let command {
                    commandPanel(command)
                } else if let interferences {
                    interferencePanel(interferences)
                } else if let selectedJointID, model.cadDocument.joints.contains(where: { $0.id == selectedJointID }) {
                    CADJointProperties(document: Binding(get: { model.cadDocument }, set: { model.cadDocument = $0 }), jointID: selectedJointID)
                } else if let selectedComponentID, model.cadDocument.components.contains(where: { $0.id == selectedComponentID }) {
                    CADComponentProperties(document: Binding(get: { model.cadDocument }, set: { model.cadDocument = $0 }), componentID: selectedComponentID)
                } else if !selectedEdges.isEmpty {
                    panelHeader(L("Selection"), systemImage: "line.diagonal")
                    Text(L("\(selectedEdges.count) edge(s) on one body.")).font(.callout)
                    HStack {
                        Button(L("Fillet"), systemImage: "app") { beginEdgeCommand(.fillet) }.buttonStyle(.borderedProminent)
                        Button(L("Chamfer"), systemImage: "diamond") { beginEdgeCommand(.chamfer) }.buttonStyle(.bordered)
                    }
                    Button(L("Clear selection"), systemImage: "xmark.circle") { selectedEdges = []; selectedEdgeBodyID = nil }.buttonStyle(.link)
                } else if !selectedFaces.isEmpty {
                    panelHeader(L("Selection"), systemImage: "square.fill.on.square")
                    Text(L("\(selectedFaces.count) face(s) on one body.")).font(.callout)
                    HStack {
                        Button(L("Extrude"), systemImage: "arrow.up.square") { beginExtrude() }.buttonStyle(.borderedProminent)
                        Button(L("Shell"), systemImage: "cube.transparent") { beginShell() }.buttonStyle(.bordered)
                    }
                    Button(L("Sketch on face"), systemImage: "square.and.pencil") { startSketchOnSelection() }
                        .buttonStyle(.bordered)
                        .disabled(selectedFaces.count != 1 || selectedFaces.first?.workplane == nil)
                    if selectedFaces.count == 1, selectedFaces.first?.workplane == nil {
                        Text(L("Sketches need a flat face parallel to XY, XZ or YZ.")).font(.caption).foregroundStyle(.secondary)
                    }
                    Button(L("Clear selection"), systemImage: "xmark.circle") { selectedFaces = []; selectedFaceBodyID = nil }.buttonStyle(.link)
                } else if !selectedProfiles.isEmpty {
                    panelHeader(L("Selection"), systemImage: "square.dashed.inset.filled")
                    Text(L("\(selectedProfiles.count) closed profile(s).")).font(.callout)
                    Button(L("Extrude"), systemImage: "arrow.up.square") { beginExtrude() }.buttonStyle(.borderedProminent)
                    Button(L("Clear selection"), systemImage: "xmark.circle") { selectedProfiles = [] }.buttonStyle(.link)
                } else if let feature = selectedFeature {
                    CADFeatureProperties(featureID: feature.id, deleteFeature: delete, editSketch: { plane, offset in startSketch(on: plane, offset: offset) })
                } else {
                    panelHeader(L("Get started"), systemImage: "lightbulb")
                    workflowTip("1", L("Pick a plane under Construct or in the browser, then Sketch."))
                    workflowTip("2", L("Draw lines, rectangles and circles. Every closed region – also where curves cross – becomes a profile."))
                    workflowTip("3", L("Click the shaded profiles and choose Extrude."))
                    workflowTip("4", L("Click body edges, then Fillet or Chamfer and enter the size."))
                }
                let messages = SchematicGeometryBackend().validate(document: model.cadDocument).filter { !$0.contains("B-rep evaluator") }
                if !messages.isEmpty {
                    Divider()
                    panelHeader(L("Model check"), systemImage: "checklist")
                    ForEach(messages, id: \.self) { Text($0).font(.caption).foregroundStyle(.secondary) }
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Color.primary.opacity(0.025))
    }

    @ViewBuilder private func interferencePanel(_ results: [CADInterference]) -> some View {
        panelHeader(L("Interference"), systemImage: "exclamationmark.square")
        if results.isEmpty {
            Label(L("No bodies overlap."), systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        } else {
            ForEach(Array(results.enumerated()), id: \.offset) { _, result in
                let first = model.cadDocument.features.first { $0.id == result.firstFeatureID }?.name ?? "?"
                let second = model.cadDocument.features.first { $0.id == result.secondFeatureID }?.name ?? "?"
                Label(L("\(first) ↔ \(second): \(result.volume.formatted(.number.precision(.fractionLength(0...1)))) mm³"), systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange).font(.callout)
            }
        }
        Button(L("Close")) { interferences = nil }.buttonStyle(.bordered)
    }

    private func makeComponent() {
        guard let body = selectedSolid else { return }
        let component = CADComponent(name: L("Component \(model.cadDocument.components.count + 1)"), featureIDs: [body.id], isGrounded: model.cadDocument.components.isEmpty)
        model.cadDocument.components.removeAll { $0.featureIDs == [body.id] }
        model.cadDocument.components.append(component)
        selectedComponentID = component.id
        selectedJointID = nil
        save()
    }

    private func makeJoint() {
        let components = model.cadDocument.components
        guard components.count >= 2 else { return }
        let child = components.first { $0.id == selectedComponentID && !$0.isGrounded } ?? components.last { !$0.isGrounded } ?? components[1]
        let parent = components.first { $0.id != child.id && $0.isGrounded } ?? components.first { $0.id != child.id }!
        let joint = CADJoint(name: L("Joint \(model.cadDocument.joints.count + 1)"), kind: .revolute, parentID: parent.id, childID: child.id)
        model.cadDocument.joints.removeAll { $0.childID == child.id }
        model.cadDocument.joints.append(joint)
        selectedJointID = joint.id
        save()
    }

    private func checkInterference() {
        isCheckingInterference = true
        let document = model.cadDocument
        let bundle = model.projectBundleURL
        Task {
            let result = await Task.detached(priority: .userInitiated) { Result { try OpenCASCADEBRepService.interferences(document: document, projectBundleURL: bundle) } }.value
            isCheckingInterference = false
            switch result {
            case .success(let overlaps): interferences = overlaps
            case .failure(let error): model.statusMessage = error.localizedDescription
            }
        }
    }

    /// Re-evaluates every formula after a parameter changed.
    private func applyParameters() {
        do { try CADParameterResolver.apply(&model.cadDocument) } catch { model.statusMessage = error.localizedDescription }
    }

    private func panelHeader(_ title: String, systemImage: String) -> some View {
        Label(title, systemImage: systemImage).font(.headline)
    }

    private func workflowTip(_ number: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(number).font(.caption.weight(.bold)).frame(width: 18, height: 18).background(Circle().fill(Color.accentColor.opacity(0.18)))
            Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private func commandPanel(_ command: CADCommand) -> some View {
        let unit = model.cadDocument.unitSystem == .millimetres ? "mm" : "m"
        switch command {
        case .extrude(let draft) where !selectedFaces.isEmpty:
            panelHeader(L("Extrude face"), systemImage: "square.stack.3d.up.fill")
            LabeledContent(L("Faces")) { Text("\(selectedFaces.count)") }
            numberField(L("Distance") + " [\(unit)]", key: "length", draft: draft, minimum: 0.001)
            Picker(L("Operation"), selection: draftPicker(draft, key: "operation", default: CADExtrudeOperation.join.rawValue)) {
                Text(L("Join (pull out)")).tag(CADExtrudeOperation.join.rawValue)
                Text(L("Cut (push in)")).tag(CADExtrudeOperation.cut.rawValue)
                Text(CADExtrudeOperation.newBody.title).tag(CADExtrudeOperation.newBody.rawValue)
            }
            Text(L("Join pulls the faces out along their normal, Cut pushes them into the body.")).font(.caption).foregroundStyle(.secondary)
            commandButtons(canCommit: (draft.parameters["length"] ?? 0) > 0)
        case .extrude(let draft):
            panelHeader(L("Extrude"), systemImage: "square.stack.3d.up.fill")
            LabeledContent(L("Profiles")) {
                Text(selectedProfiles.isEmpty ? L("Select profiles or body faces") : "\(selectedProfiles.count)").foregroundStyle(selectedProfiles.isEmpty ? .orange : .primary)
            }
            numberField(L("Distance") + " [\(unit)]", key: "length", draft: draft, minimum: 0.001)
            numberField(L("Start offset") + " [\(unit)]", key: "startOffset", draft: draft, minimum: -100_000)
            Picker(L("Direction"), selection: draftPicker(draft, key: "direction", default: 1)) {
                ForEach(CADExtrudeDirection.allCases) { Text($0.title).tag($0.rawValue) }
            }
            Picker(L("Operation"), selection: draftPicker(draft, key: "operation", default: 0)) {
                ForEach(CADExtrudeOperation.allCases) { Text($0.title).tag($0.rawValue) }
            }
            .disabled(!OpenCASCADEBRepService.hasSolidFeature(model.cadDocument))
            commandButtons(canCommit: !selectedProfiles.isEmpty && (draft.parameters["length"] ?? 0) > 0)
        case .revolve(let draft):
            panelHeader(L("Revolve"), systemImage: "rotate.3d")
            LabeledContent(L("Profiles")) {
                Text(selectedProfiles.isEmpty ? L("Select in viewport") : "\(selectedProfiles.count)").foregroundStyle(selectedProfiles.isEmpty ? .orange : .primary)
            }
            Picker(L("Axis"), selection: draftPicker(draft, key: "axis", default: 0)) {
                Text(revolveAxisLineName(draft) ?? L("Sketch line (click in viewport)")).tag(0)
                Text(L("X axis")).tag(1)
                Text(L("Y axis")).tag(2)
                Text(L("Z axis")).tag(3)
            }
            if revolveAxisMissing(command.draft) {
                Text(L("Click a sketch line or an origin axis in the viewport.")).font(.caption).foregroundStyle(.orange)
            }
            numberField(L("Angle [°]"), key: "angle", draft: draft, minimum: 0.1, maximum: 360)
            Picker(L("Operation"), selection: draftPicker(draft, key: "operation", default: CADExtrudeOperation.automatic.rawValue)) {
                ForEach(CADExtrudeOperation.allCases) { Text($0.title).tag($0.rawValue) }
            }
            Text(L("Automatic cuts the revolved solid out of every body it overlaps and otherwise adds it as a new body.")).font(.caption).foregroundStyle(.secondary)
            commandButtons(canCommit: !selectedProfiles.isEmpty && !revolveAxisMissing(command.draft))
        case .shell(let draft):
            panelHeader(L("Shell"), systemImage: "shippingbox")
            LabeledContent(L("Faces to remove")) {
                Text(selectedFaces.isEmpty ? L("Select in viewport") : "\(selectedFaces.count)").foregroundStyle(selectedFaces.isEmpty ? .orange : .primary)
            }
            numberField(L("Wall thickness") + " [\(unit)]", key: "thickness", draft: draft, minimum: 0.001)
            Text(L("The walls grow inwards from the outer surface; the selected faces stay open.")).font(.caption).foregroundStyle(.secondary)
            commandButtons(canCommit: !selectedFaces.isEmpty && (draft.parameters["thickness"] ?? 0) > 0)
        case .mirror(let draft):
            panelHeader(L("Mirror"), systemImage: "arrow.left.and.right.righttriangle.left.righttriangle.right")
            bodyRow
            Picker(L("Mirror plane"), selection: draftPicker(draft, key: "mirrorPlane", default: 0)) {
                Text(L("YZ plane")).tag(0); Text(L("XZ plane")).tag(1); Text(L("XY plane")).tag(2)
            }
            commandButtons(canCommit: selectedSolid != nil)
        case .pattern(let draft):
            panelHeader(L("Pattern"), systemImage: "square.grid.3x1.below.line.grid.1x2")
            bodyRow
            Picker(L("Type"), selection: draftPicker(draft, key: "circular", default: 0)) {
                Text(L("Linear")).tag(0); Text(L("Circular")).tag(1)
            }
            .pickerStyle(.segmented)
            numberField(L("Count"), key: "count", draft: draft, minimum: 2, maximum: 12)
            if (command.draft.parameters["circular"] ?? 0) == 1 {
                Picker(L("Axis"), selection: draftPicker(draft, key: "axis", default: 3)) {
                    Text(revolveAxisLineName(draft) ?? L("Sketch line (click in viewport)")).tag(0)
                    Text(L("X axis")).tag(1); Text(L("Y axis")).tag(2); Text(L("Z axis")).tag(3)
                }
                numberField(L("Angle [°]"), key: "angle", draft: draft, minimum: 1, maximum: 360)
            } else {
                Picker(L("Direction"), selection: draftPicker(draft, key: "direction", default: 1)) {
                    Text("X").tag(1); Text("Y").tag(2); Text("Z").tag(3)
                }
                .pickerStyle(.segmented)
                numberField(L("Spacing") + " [\(unit)]", key: "spacing", draft: draft, minimum: 0.001)
            }
            commandButtons(canCommit: selectedSolid != nil && !(command.draft.parameters["circular"] == 1 && revolveAxisMissing(command.draft)))
        case .fillet(let draft), .chamfer(let draft):
            let isFillet = draft.kind == .fillet
            panelHeader(isFillet ? L("Fillet") : L("Chamfer"), systemImage: isFillet ? "app" : "square.on.square.squareshape.controlhandles")
            LabeledContent(L("Edges")) {
                Text(selectedEdges.isEmpty ? L("Select in viewport") : "\(selectedEdges.count)").foregroundStyle(selectedEdges.isEmpty ? .orange : .primary)
            }
            if isFillet {
                numberField(L("Radius") + " [\(unit)]", key: "radius", draft: draft, minimum: 0.001)
            } else {
                chamferFields(draft: draft, unit: unit)
            }
            Text(L("Click further edges to add or remove them. The solid updates live.")).font(.caption).foregroundStyle(.secondary)
            commandButtons(canCommit: !selectedEdges.isEmpty && (isFillet ? (draft.parameters["radius"] ?? 0) > 0 : (try? CADChamferGeometry.distances(command.draft.parameters)) != nil))
        }
        if let error = model.cadPreviewError {
            Label(error, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.red)
        }
    }

    private func numberField(_ title: String, key: String, draft: CADFeature, minimum: Double, maximum: Double = 100_000) -> some View {
        let binding = Binding<Double>(
            get: { command?.draft.parameters[key] ?? draft.parameters[key] ?? 0 },
            set: { value in updateDraft { $0.parameters[key] = min(maximum, max(minimum, value)) } }
        )
        return VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            HStack {
                TextField(title, value: binding, format: .number.precision(.fractionLength(0...3)))
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(commitCommand)
                Stepper("", value: binding, in: minimum...maximum, step: key == "angle" ? 15 : (key == "length" ? 1 : 0.5)).labelsHidden()
            }
        }
    }

    /// Fusion-style chamfer type with the matching size fields.
    @ViewBuilder private func chamferFields(draft: CADFeature, unit: String) -> some View {
        let current = command?.draft ?? draft
        let mode = CADChamferMode(rawValue: Int(current.parameters["chamferMode"] ?? 0)) ?? .equalDistance
        Picker(L("Chamfer type"), selection: draftPicker(draft, key: "chamferMode", default: 0)) {
            ForEach(CADChamferMode.allCases) { Text($0.title).tag($0.rawValue) }
        }
        .pickerStyle(.radioGroup)
        numberField((mode == .equalDistance ? L("Distance") : L("Distance 1")) + " [\(unit)]", key: "distance", draft: draft, minimum: 0.001)
        switch mode {
        case .equalDistance:
            EmptyView()
        case .twoDistances:
            numberField(L("Distance 2") + " [\(unit)]", key: "distance2", draft: draft, minimum: 0.001)
        case .distanceAngle:
            numberField(L("Angle [°]"), key: "angle", draft: draft, minimum: 0.5, maximum: 89.5)
        }
        if mode != .equalDistance {
            Toggle(L("Flip reference face"), isOn: Binding(
                get: { command?.draft.parameters["flip"] == 1 },
                set: { value in updateDraft { $0.parameters["flip"] = value ? 1 : 0 } }
            ))
        }
        if let legs = try? CADChamferGeometry.distances(current.parameters) {
            Text(String(format: L("Legs: %.2f %@ on the reference face, %.2f %@ on the other face."), legs.first, unit, legs.second, unit))
                .font(.caption).foregroundStyle(.secondary)
        }
        if mode == .distanceAngle {
            Text(L("At 45° both legs are equal; change the angle to tilt the chamfer face.")).font(.caption).foregroundStyle(.secondary)
        }
    }

    private var bodyRow: some View {
        LabeledContent(L("Body")) {
            Text(selectedSolid?.name ?? L("Click a body")).foregroundStyle(selectedSolid == nil ? .orange : .primary)
        }
    }

    private func revolveAxisLineName(_ draft: CADFeature) -> String? {
        let current = command?.draft ?? draft
        return current.supportFeatureID.flatMap { id in model.cadDocument.features.first { $0.id == id }?.name }
    }

    private func revolveAxisMissing(_ draft: CADFeature) -> Bool {
        draft.supportFeatureID == nil && Int(draft.parameters["axis"] ?? 0) == 0
    }

    private func draftPicker(_ draft: CADFeature, key: String, default value: Int) -> Binding<Int> {
        Binding(
            get: { Int(command?.draft.parameters[key] ?? Double(value)) },
            set: { newValue in updateDraft { $0.parameters[key] = Double(newValue) } }
        )
    }

    private func commandButtons(canCommit: Bool) -> some View {
        HStack {
            Button(L("Cancel"), role: .cancel) { command = nil }.keyboardShortcut(.escape, modifiers: [])
            Spacer()
            Button(L("OK"), action: commitCommand).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(!canCommit)
        }
        .padding(.top, 6)
    }

    // MARK: - Commands

    private func isCommand(_ kind: CADFeatureKind) -> Bool { command?.draft.kind == kind }

    /// The document the viewport shows: the history plus the live command draft.
    private var displayDocument: CADPartDocument {
        guard let command, let draft = completedDraft(command.draft) else { return model.cadDocument }
        var document = model.cadDocument
        document.features.append(draft)
        return document
    }

    /// The draft with the current selection applied, or nil while it is incomplete.
    private func completedDraft(_ draft: CADFeature) -> CADFeature? {
        var feature = draft
        switch draft.kind {
        case .sketchExtrude where !selectedFaces.isEmpty:
            guard let body = selectedFaceBodyID else { return nil }
            feature.sourceFeatureID = body
            feature.faceReferences = selectedFaces
            feature.parameters["startOffset"] = nil
            feature.parameters["direction"] = nil
        case .sketchExtrude, .revolve:
            guard let first = selectedProfiles.first else { return nil }
            if draft.kind == .revolve && revolveAxisMissing(draft) { return nil }
            feature.sketchPlane = first.plane
            feature.sketchOffset = first.offset == 0 ? nil : first.offset
            feature.profileSeeds = selectedProfiles.filter { $0.plane == first.plane && abs($0.offset - first.offset) < 1e-6 }.map(\.seed).sorted { ($0.x, $0.y) < ($1.x, $1.y) }
        case .shell:
            guard !selectedFaces.isEmpty, let body = selectedFaceBodyID else { return nil }
            feature.sourceFeatureID = body
            feature.faceReferences = selectedFaces
        case .mirror, .pattern:
            guard let body = selectedSolid else { return nil }
            if draft.kind == .pattern && draft.parameters["circular"] == 1 && revolveAxisMissing(draft) { return nil }
            feature.sourceFeatureID = body.id
        case .fillet, .chamfer:
            guard !selectedEdges.isEmpty, let body = selectedEdgeBodyID else { return nil }
            feature.sourceFeatureID = body
            feature.edgeReferences = selectedEdges
        default:
            break
        }
        return feature
    }

    private func updateDraft(_ change: (inout CADFeature) -> Void) {
        guard let current = command else { return }
        var draft = current.draft
        change(&draft)
        command = current.with(draft)
    }

    private func beginExtrude() {
        isMeasuring = false
        var feature = CADFeature.primitive(.sketchExtrude)
        feature.name = L("Extrude")
        feature.parameters = selectedFaces.isEmpty
            ? ["length": 20, "direction": 1, "operation": 0, "startOffset": 0]
            : ["length": 10, "operation": Double(CADExtrudeOperation.join.rawValue)]
        command = .extrude(feature)
        selectedEdges = []
    }

    private func beginRevolve() {
        isMeasuring = false
        var feature = CADFeature.primitive(.revolve)
        feature.name = L("Revolve")
        feature.parameters = ["angle": 360, "axis": 0, "operation": Double(CADExtrudeOperation.automatic.rawValue)]
        command = .revolve(feature)
        selectedEdges = []
    }

    private func beginShell() {
        isMeasuring = false
        var feature = CADFeature.primitive(.shell)
        feature.parameters = ["thickness": 2]
        command = .shell(feature)
        selectedEdges = []
        selectedProfiles = []
    }

    /// Mirror and pattern act on a body: the selected one or the next one clicked.
    private func beginBodyCommand(_ kind: CADFeatureKind) {
        isMeasuring = false
        var feature = CADFeature.primitive(kind)
        feature.parameters = kind == .mirror ? ["mirrorPlane": 0] : ["count": 3, "spacing": 30, "direction": 1, "circular": 0, "angle": 360, "axis": 3]
        command = kind == .mirror ? .mirror(feature) : .pattern(feature)
        selectedEdges = []
        selectedProfiles = []
        selectedFaces = []
    }

    private func beginEdgeCommand(_ kind: CADFeatureKind) {
        isMeasuring = false
        var feature = CADFeature.primitive(kind)
        feature.parameters = kind == .fillet ? ["radius": 2] : ["distance": 1, "distance2": 1, "angle": 45, "chamferMode": 0, "flip": 0]
        command = kind == .fillet ? .fillet(feature) : .chamfer(feature)
        selectedProfiles = []
    }

    private func commitCommand() {
        guard let command, let draft = completedDraft(command.draft) else { return }
        var feature = draft
        let count = model.cadDocument.features.filter { $0.kind == draft.kind }.count + 1
        switch draft.kind {
        case .sketchExtrude: feature.name = L("Extrude \(count)")
        case .revolve: feature.name = L("Revolve \(count)")
        case .shell: feature.name = L("Shell \(count)")
        case .mirror: feature.name = L("Mirror \(count)")
        case .pattern: feature.name = L("Pattern \(count)")
        case .fillet: feature.name = L("Fillet \(count)")
        case .chamfer: feature.name = L("Chamfer \(count)")
        default: break
        }
        model.cadDocument.features.append(feature)
        selectedFeatureID = feature.id
        selectedProfiles = []
        selectedEdges = []
        selectedEdgeBodyID = nil
        selectedFaces = []
        selectedFaceBodyID = nil
        self.command = nil
        save()
    }

    private func pickEdge(_ edge: CADBRepPreview.Edge, additive: Bool) {
        guard let body = edge.bodyFeatureID else { return }
        isMeasuring = false
        let reference = edge.reference
        // Fillet and chamfer act on one body; a click on another body starts over.
        if selectedEdgeBodyID != body { selectedEdges = [] }
        selectedEdgeBodyID = body
        selectedFeatureID = body
        selectedProfiles = []
        if let index = selectedEdges.firstIndex(where: { edge.matches($0) }) {
            if additive || command != nil { selectedEdges.remove(at: index) }
        } else if additive || command != nil {
            selectedEdges.append(reference)
        } else {
            selectedEdges = [reference]
        }
        if selectedEdges.isEmpty { selectedEdgeBodyID = nil }
    }

    private func pickProfile(_ profile: CADProfileSelection, additive: Bool) {
        selectedEdges = []
        selectedEdgeBodyID = nil
        selectedFaces = []
        selectedFaceBodyID = nil
        if selectedProfiles.contains(profile) {
            if additive || command != nil { selectedProfiles.remove(profile) } else { selectedProfiles = [profile] }
        } else if (additive || command != nil) && selectedProfiles.allSatisfy({ $0.plane == profile.plane && abs($0.offset - profile.offset) < 1e-6 }) {
            selectedProfiles.insert(profile)
        } else {
            selectedProfiles = [profile]
        }
    }

    private func startSketch(on plane: CADSketchPlane, offset: Double) {
        command = nil
        isMeasuring = false
        selectedPlane = plane
        lastSketchPlaneRaw = plane.rawValue
        sketchOffset = offset
        selectedFaces = []
        selectedFaceBodyID = nil
        selectedFaceFeatureID = nil
        selectedEdges = []
        sketchTool = .select
        isSketching = true
    }

    // MARK: - History editing

    private var selectedFeature: CADFeature? {
        selectedFeatureID.flatMap { id in model.cadDocument.features.first { $0.id == id } }
    }
    private var selectedSolid: CADFeature? {
        guard let feature = selectedFeature, OpenCASCADEBRepService.solidKinds.contains(feature.kind) else { return nil }
        return feature
    }
    private func finishSketch() { isSketching = false; save() }
    private func addSolid(_ kind: CADFeatureKind) { let feature = CADFeature.primitive(kind); model.cadDocument.features.append(feature); selectedFeatureID = feature.id; save() }
    private func delete(_ id: UUID) {
        // Clear all view-local references before replacing the document. This
        // avoids a SwiftUI update observing an index into a removed final row.
        isSketching = false
        command = nil
        measurementPoints = []
        selectedFeatureID = nil
        selectedEdges = []
        selectedEdgeBodyID = nil
        if selectedFaceFeatureID == id { selectedFaceFeatureID = nil }
        model.cadDocument = CADDocumentEditing.removingFeature(id, from: model.cadDocument)
        save()
    }
    private func save() { do { try model.saveProject() } catch { model.statusMessage = error.localizedDescription } }
    private var measuredDistance: Double? {
        guard measurementPoints.count == 2 else { return nil }
        let a = measurementPoints[0].1, b = measurementPoints[1].1
        return sqrt(pow(a.x-b.x, 2) + pow(a.y-b.y, 2) + pow(a.z-b.z, 2))
    }
    private func addMeasurementPoint(featureID: UUID, point: SIMD3<Double>) {
        if measurementPoints.count >= 2 { measurementPoints = [] }
        measurementPoints.append((featureID, point))
    }
}

// MARK: - Toolbar building blocks

private struct CADToolbarGroup<Buttons: View, MenuItems: View>: View {
    let title: String
    @ViewBuilder var buttons: Buttons
    @ViewBuilder var menu: MenuItems

    var body: some View {
        VStack(spacing: 2) {
            HStack(spacing: 2) { buttons }
            Menu { menu } label: {
                HStack(spacing: 3) {
                    Text(title).font(.caption2.weight(.medium))
                    Image(systemName: "chevron.down").font(.system(size: 7, weight: .bold))
                }
                .foregroundStyle(.secondary)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        }
        .padding(.horizontal, 6)
    }
}

private struct CADToolbarDivider: View {
    var body: some View { Divider().frame(height: 54).padding(.horizontal, 2) }
}

private struct CADToolButton: View {
    let title: String
    let systemImage: String
    var isActive = false
    var isEnabled = true
    var helpText: String?
    let action: () -> Void
    @State private var isHovering = false

    init(title: String, systemImage: String, isActive: Bool = false, isEnabled: Bool = true, help: String? = nil, action: @escaping () -> Void) {
        self.title = title
        self.systemImage = systemImage
        self.isActive = isActive
        self.isEnabled = isEnabled
        self.helpText = help
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: systemImage).font(.system(size: 17, weight: .regular)).frame(height: 20)
                Text(title).font(.caption2).lineLimit(1).minimumScaleFactor(0.75)
            }
            .frame(width: 62, height: 40)
            .background(RoundedRectangle(cornerRadius: 6).fill(isActive ? Color.accentColor.opacity(0.22) : (isHovering ? Color.primary.opacity(0.07) : .clear)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.4)
        .onHover { isHovering = $0 }
        .help(helpText ?? title)
        .accessibilityLabel(title)
        .accessibilityValue(isActive ? L("Selected") : L("Not selected"))
        .accessibilityHint(helpText ?? "")
        .accessibilityAddTraits(isActive ? [.isSelected] : [])
        .accessibilityIdentifier("cad.tool.\(systemImage)")
    }
}

// MARK: - Browser

private struct CADBrowser: View {
    @Binding var document: CADPartDocument
    let preview: CADBRepPreview?
    @Binding var selectedFeatureID: UUID?
    @Binding var selectedPlane: CADSketchPlane?
    @Binding var selectedComponentID: UUID?
    @Binding var selectedJointID: UUID?
    let openParameters: () -> Void
    let editSketch: (CADSketchPlane, Double) -> Void
    @State private var showsOrigin = true
    @State private var showsSketches = true
    @State private var showsBodies = true

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                Label(L("Browser"), systemImage: "sidebar.left").font(.headline)
                HStack {
                    Image(systemName: "doc").foregroundStyle(.secondary)
                    Text(document.name).font(.caption.weight(.medium)).lineLimit(1)
                    Spacer()
                    Picker("", selection: $document.unitSystem) {
                        ForEach(CADUnitSystem.allCases) { Text($0 == .millimetres ? "mm" : "m").tag($0) }
                    }.labelsHidden().frame(width: 60).controlSize(.small)
                }
                DisclosureGroup(isExpanded: $showsOrigin) {
                    ForEach(CADSketchPlane.allCases) { plane in
                        Button { selectedPlane = plane } label: { row(L("\(plane.rawValue.uppercased()) plane"), icon: "square.dashed", selected: selectedPlane == plane) }
                            .buttonStyle(.plain)
                            .contextMenu { Button(L("Create sketch"), systemImage: "pencil.and.outline") { editSketch(plane, 0) } }
                    }
                } label: { sectionLabel(L("Origin"), icon: "scope") }
                DisclosureGroup(isExpanded: $showsSketches) {
                    if sketchGroups.isEmpty { Text(L("No sketches yet.")).font(.caption).foregroundStyle(.secondary) }
                    ForEach(sketchGroups, id: \.key) { group in
                        HStack(spacing: 4) {
                            visibilityButton(ids: sketchIDs(group.plane, group.offset))
                            Button { editSketch(group.plane, group.offset) } label: {
                                row(group.offset == 0
                                    ? L("Sketch \(group.plane.rawValue.uppercased()) · \(group.count) elements · \(group.profiles) profiles")
                                    : L("Sketch \(group.plane.rawValue.uppercased()) @ \(group.offset.formatted(.number.precision(.fractionLength(0...2)))) · \(group.count) elements · \(group.profiles) profiles"),
                                    icon: "pencil.and.outline", selected: false)
                            }.buttonStyle(.plain).help(L("Edit sketch"))
                        }
                    }
                } label: { sectionLabel(L("Sketches"), icon: "pencil.tip") }
                DisclosureGroup(isExpanded: $showsBodies) {
                    if bodyFeatures.isEmpty { Text(L("Extrude a profile or add a primitive.")).font(.caption).foregroundStyle(.secondary) }
                    ForEach(bodyFeatures) { feature in
                        HStack(spacing: 4) {
                            visibilityButton(ids: [feature.id])
                            Button { selectedFeatureID = feature.id } label: { row(feature.name, icon: "cube.fill", selected: selectedFeatureID == feature.id) }.buttonStyle(.plain)
                        }
                    }
                } label: { sectionLabel(L("Bodies"), icon: "cube.transparent") }
                Button(action: openParameters) {
                    row(L("Parameters · \(document.parameters.count)"), icon: "function", selected: false)
                }.buttonStyle(.plain)
                if !document.components.isEmpty {
                    sectionLabel(L("Components"), icon: "cube.box")
                    ForEach(document.components) { component in
                        Button { selectedComponentID = component.id; selectedJointID = nil } label: {
                            row(component.name + (component.isGrounded ? " ⏚" : ""), icon: "cube.box", selected: selectedComponentID == component.id)
                        }.buttonStyle(.plain)
                    }
                    ForEach(document.joints) { joint in
                        Button { selectedJointID = joint.id; selectedComponentID = nil } label: {
                            row(joint.name + " · " + joint.kind.title, icon: "link", selected: selectedJointID == joint.id)
                        }.buttonStyle(.plain)
                    }
                }
            }
            .padding(12)
        }
        .background(Color.primary.opacity(0.025))
    }

    private func sectionLabel(_ title: String, icon: String) -> some View {
        Label(title, systemImage: icon).font(.subheadline.weight(.semibold))
    }

    private func visibilityButton(ids: Set<UUID>) -> some View {
        let hidden = !ids.isEmpty && ids.isSubset(of: document.hiddenFeatureIDs)
        return Button {
            if hidden { document.hiddenFeatureIDs.subtract(ids) } else { document.hiddenFeatureIDs.formUnion(ids) }
        } label: { Image(systemName: hidden ? "eye.slash" : "eye").font(.caption).foregroundStyle(hidden ? .secondary : .primary).accessibilityLabel(hidden ? L("Show") : L("Hide")) }
            .buttonStyle(.plain)
            .help(hidden ? L("Show") : L("Hide"))
    }

    private func row(_ title: String, icon: String, selected: Bool) -> some View {
        Label(title, systemImage: icon).font(.caption).lineLimit(1)
            .padding(.horizontal, 6).padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 5).fill(selected ? Color.accentColor.opacity(0.18) : .clear))
            .contentShape(Rectangle())
    }

    private func sketchIDs(_ plane: CADSketchPlane, _ offset: Double) -> Set<UUID> {
        Set(CADSketchProfiles.sketchFeatures(in: document, plane: plane, offset: offset).map(\.id))
    }

    private var sketchGroups: [(key: String, plane: CADSketchPlane, offset: Double, count: Int, profiles: Int)] {
        CADSketchProfiles.workplanes(in: document).map { workplane in
            let count = CADSketchProfiles.sketchFeatures(in: document, plane: workplane.plane, offset: workplane.offset).count
            let profiles = CADSketchProfiles.regions(in: document, plane: workplane.plane, offset: workplane.offset).count
            return ("\(workplane.plane.rawValue)@\(workplane.offset)", workplane.plane, workplane.offset, count, profiles)
        }
    }

    /// Bodies that exist at the end of the history (from the B-rep when available).
    private var bodyFeatures: [CADFeature] {
        if let preview {
            var seen = Set<UUID>()
            let ids = preview.bodies.compactMap(\.featureID).filter { seen.insert($0).inserted }
            return ids.compactMap { id in document.features.first { $0.id == id } }
        }
        return document.features.filter { OpenCASCADEBRepService.solidKinds.contains($0.kind) && $0.isEnabled }
    }
}

// MARK: - Timeline

private struct CADTimeline: View {
    @Binding var document: CADPartDocument
    @Binding var selectedFeatureID: UUID?
    let editSketch: (CADSketchPlane, Double) -> Void
    let deleteFeature: (UUID) -> Void

    private enum Item: Identifiable {
        case sketch(CADSketchPlane, offset: Double)
        case feature(CADFeature)
        var id: String {
            switch self {
            case .sketch(let plane, let offset): return "sketch-\(plane.rawValue)-\(offset)"
            case .feature(let f): return f.id.uuidString
            }
        }
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "backward.end.fill").foregroundStyle(.secondary).font(.caption)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    if items.isEmpty {
                        Text(L("The timeline records every sketch and feature in order.")).font(.caption).foregroundStyle(.secondary)
                    }
                    ForEach(items) { item in
                        switch item {
                        case .sketch(let plane, let offset):
                            chip(icon: "pencil.and.outline", tint: .orange, title: L("Sketch \(plane.rawValue.uppercased())"), selected: false, enabled: true)
                                .onTapGesture(count: 2) { editSketch(plane, offset) }
                                .contextMenu { Button(L("Edit sketch"), systemImage: "pencil") { editSketch(plane, offset) } }
                        case .feature(let feature):
                            chip(icon: CADFeatureStyle.icon(for: feature.kind), tint: CADFeatureStyle.tint(for: feature.kind), title: feature.name, selected: selectedFeatureID == feature.id, enabled: feature.isEnabled)
                                .onTapGesture { selectedFeatureID = feature.id }
                                .contextMenu {
                                    Button(feature.isEnabled ? L("Suppress") : L("Unsuppress")) { toggle(feature.id) }
                                    Button(L("Delete"), role: .destructive) { deleteFeature(feature.id) }
                                }
                        }
                    }
                }
                .padding(.vertical, 2)
            }
            Image(systemName: "play.fill").foregroundStyle(.secondary).font(.caption)
        }
        .padding(.horizontal, 12).padding(.vertical, 7)
        .background(Color.primary.opacity(0.035))
    }

    private var items: [Item] {
        var result: [Item] = []
        var seenPlanes = Set<String>()
        for feature in document.features {
            if feature.kind.isSketch {
                let plane = feature.sketchPlane ?? .xy
                if seenPlanes.insert("\(plane.rawValue)@\(feature.workplaneOffset)").inserted { result.append(.sketch(plane, offset: feature.workplaneOffset)) }
            } else {
                result.append(.feature(feature))
            }
        }
        return result
    }

    private func toggle(_ id: UUID) {
        guard let index = document.features.firstIndex(where: { $0.id == id }) else { return }
        document.features[index].isEnabled.toggle()
    }

    private func chip(icon: String, tint: Color, title: String, selected: Bool, enabled: Bool) -> some View {
        Image(systemName: icon)
            .font(.system(size: 13))
            .foregroundStyle(enabled ? tint : .secondary)
            .frame(width: 30, height: 26)
            .background(RoundedRectangle(cornerRadius: 5).fill(selected ? Color.accentColor.opacity(0.25) : Color.primary.opacity(0.06)))
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 1.5))
            .overlay(alignment: .center) { if !enabled { Rectangle().fill(Color.secondary).frame(height: 1.5).rotationEffect(.degrees(-35)) } }
            .help(title)
    }
}

enum CADFeatureStyle {
    static func icon(for kind: CADFeatureKind) -> String {
        switch kind {
        case .box: return "cube"
        case .cylinder: return "cylinder"
        case .sphere: return "circle.dotted"
        case .cone: return "triangle"
        case .sketchExtrude: return "square.stack.3d.up.fill"
        case .pocket: return "square.stack.3d.down.right"
        case .sketchLine: return "line.diagonal"
        case .sketchRectangle, .sketchCircle: return "pencil.and.outline"
        case .sketchArc: return "circle.bottomhalf.filled"
        case .sketchSpline: return "scribble"
        case .sketchNACA: return "airplane"
        case .importedBody: return "square.and.arrow.down"
        case .fillet: return "app"
        case .chamfer: return "square.on.square.squareshape.controlhandles"
        case .boolean: return "circle.lefthalf.filled"
        case .mirror: return "arrow.left.and.right.righttriangle.left.righttriangle.right"
        case .pattern: return "square.grid.3x1.below.line.grid.1x2"
        case .revolve: return "rotate.3d"
        case .sweep: return "point.topleft.down.curvedto.point.bottomright.up"
        case .loft: return "square.3.layers.3d"
        case .shell: return "shippingbox"
        }
    }

    static func tint(for kind: CADFeatureKind) -> Color {
        switch kind {
        case .fillet, .chamfer, .shell, .boolean, .pocket: return .orange
        case .mirror, .pattern: return .teal
        default: return .blue
        }
    }
}

private struct SketchSnapTarget: Equatable {
    /// nil is the sketch origin.
    var featureID: UUID?
    var index: Int
    var position: SIMD2<Double>
}

private enum SketchTool: String, CaseIterable, Identifiable { case select, line, rectangle, circle, arc, spline, naca; var id: String { rawValue }; var title: String { switch self { case .select: return L("Select"); default: return rawValue.capitalized } } }
private enum ArcMode: String, CaseIterable, Identifiable { case threePoint, center, tangent; var id: String { rawValue }; var title: String { switch self { case .threePoint: return L("3-point arc"); case .center: return L("Centre arc"); case .tangent: return L("Tangent arc") } } }
private enum RectangleMode: String, CaseIterable, Identifiable { case twoPoint, center, threePoint; var id: String { rawValue }; var title: String { switch self { case .twoPoint: return "2-point"; case .center: return L("Centre"); case .threePoint: return "3-point" } } }

private struct CADSketchEditor: View {
    @Binding var document: CADPartDocument
    @Binding var tool: SketchTool
    let plane: CADSketchPlane
    /// Workplane offset along the plane normal (sketch on a body face).
    var offset: Double = 0
    let supportFeatureID: UUID?
    @Binding var selectedProfiles: Set<CADProfileSelection>
    let finish: () -> Void
    let cancel: () -> Void
    let extrude: () -> Void
    @State private var dragStart: CGPoint?
    @State private var dragEnd: CGPoint?
    @State private var selectedLineID: UUID?
    @State private var selectedLineIDs: Set<UUID> = []
    @State private var dragOriginals: [CADFeature] = []
    @State private var draggedEndpoint: String?
    @State private var rectangleMode: RectangleMode = .twoPoint
    @State private var threePointBase: (CGPoint, CGPoint)?
    @State private var arcMode: ArcMode = .threePoint
    /// First drag of a 3-point or centre arc (start/end or centre/start).
    @State private var arcBase: (CGPoint, CGPoint)?
    @State private var splinePoints: [SIMD2<Double>] = []
    @State private var splineClosed = false
    @State private var airfoil = AirfoilSpec(family: .naca4)
    @State private var showsAirfoilDesigner = false
    @State private var hoverPoint: CGPoint?
    @State private var zoom: CGFloat = 1
    @State private var zoomAtGestureStart: CGFloat = 1
    /// View pan in canvas pixels; geometrical origin stays at sketch (0,0).
    @State private var pan: CGSize = .zero
    @State private var panAtGestureStart: CGSize = .zero
    @State private var isPanning = false
    @State private var canvasSize: CGSize = .zero
    @State private var undoStates: [CADPartDocument] = []
    @State private var redoStates: [CADPartDocument] = []
    @State private var gestureBefore: CADPartDocument?
    @State private var marquee = false
    @State private var selectedRectangleEdge: Int?
    @State private var projectionMode = false
    @State private var showBodies = true
    @State private var dimensionMode = false
    @State private var dimensionValue = 10.0
    @State private var editMessage = ""
    /// Auto-constraints: a point held briefly over another point snaps onto it
    /// and becomes coincident when the mouse is released.
    @State private var circleDimensionUsesRadius = false
    @State private var snapCandidate: SketchSnapTarget?
    @State private var snapArmed = false
    @State private var snapTask: Task<Void, Never>?
    @State private var startSnap: SketchSnapTarget?


    var body: some View {
        VStack(spacing: 0) {
            sketchToolbar
            curveOptions
            if dimensionMode {
                HStack {
                    Text(L("One line: length. Two lines: distance or angle. Click elements in sequence."))
                    Text(dimensionDescription).font(.caption)
                    if selectedDimensionKind == "diameter" || selectedDimensionKind == "radius" {
                        Picker("", selection: $circleDimensionUsesRadius) {
                            Text(L("Diameter")).tag(false); Text(L("Radius")).tag(true)
                        }
                        .pickerStyle(.segmented).labelsHidden().frame(width: 170)
                        .onChange(of: circleDimensionUsesRadius) { _, radius in
                            if let id = selectedLineIDs.first, let circle = document.features.first(where: { $0.id == id }) {
                                let diameter = circle.parameters["diameter"] ?? 0
                                dimensionValue = radius ? diameter / 2 : diameter
                            }
                        }
                    }
                    TextField("Value", value: $dimensionValue, format: .number).frame(width: 90).textFieldStyle(.roundedBorder)
                    Button(L("Set dimension"), systemImage: "ruler") { applyRelation("dimension") }.disabled(selectedLineIDs.isEmpty || selectedLineIDs.count > 2)
                }.padding(8)
            }
            if !selectedLineIDs.isEmpty {
                HStack {
                    ForEach(document.relations.filter { !$0.entityIDs.isDisjoint(with: selectedLineIDs) }) { relation in
                        Button(relation.kind + " ×") {
                            let before = document
                            document.relations.removeAll { $0.id == relation.id }
                            remember(before)
                        }.help(L("Remove relation"))
                    }
                }.padding(.horizontal, 8)
            }
            if !editMessage.isEmpty { Text(editMessage).font(.caption).foregroundStyle(.secondary).padding(4) }

            if selectedLine != nil {
                HStack(spacing: 10) {
                    Label(L("Selected line"), systemImage: "line.diagonal")
                    TextField("X", value: lineStartXBinding, format: .number.precision(.fractionLength(0...2)))
                        .frame(width: 76).textFieldStyle(.roundedBorder)
                        .accessibilityLabel(L("Start X"))
                        .accessibilityIdentifier("cad.sketch.line.startX")
                    TextField("Y", value: lineStartYBinding, format: .number.precision(.fractionLength(0...2)))
                        .frame(width: 76).textFieldStyle(.roundedBorder)
                        .accessibilityLabel(L("Start Y"))
                        .accessibilityIdentifier("cad.sketch.line.startY")
                    TextField("Length", value: lineLengthBinding, format: .number.precision(.fractionLength(0...2)))
                        .frame(width: 92).textFieldStyle(.roundedBorder)
                        .accessibilityLabel(L("Length"))
                        .accessibilityIdentifier("cad.sketch.line.length")
                    Text("mm").foregroundStyle(.secondary)
                    TextField("Angle", value: lineAngleBinding, format: .number.precision(.fractionLength(0...2)))
                        .frame(width: 92).textFieldStyle(.roundedBorder)
                        .accessibilityLabel(L("Angle"))
                        .accessibilityIdentifier("cad.sketch.line.angle")
                    Text("°").foregroundStyle(.secondary)
                    Button(L("Horizontal")) { setLineAngle(0) }.buttonStyle(.bordered)
                    Button(L("Vertical")) { setLineAngle(90) }.buttonStyle(.bordered)
                    Spacer()
                    Text(L("Endpoints and midpoints are snap targets")).font(.caption).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 12).padding(.vertical, 8).background(Color.accentColor.opacity(0.08))
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("cad.sketch.line.coordinates")
            }
            if let rectangle = selectedRectangle {
                HStack(spacing: 10) {
                    Label(L("Rectangle"), systemImage: "rectangle")
                    TextField("X", value: rectangleBinding(rectangle.id, key: "x", relation: "positionX"), format: .number.precision(.fractionLength(0...2)))
                        .frame(width: 76).textFieldStyle(.roundedBorder)
                        .accessibilityLabel(L("Centre X"))
                        .accessibilityIdentifier("cad.sketch.rectangle.x")
                    TextField("Y", value: rectangleBinding(rectangle.id, key: "y", relation: "positionY"), format: .number.precision(.fractionLength(0...2)))
                        .frame(width: 76).textFieldStyle(.roundedBorder)
                        .accessibilityLabel(L("Centre Y"))
                        .accessibilityIdentifier("cad.sketch.rectangle.y")
                    TextField(L("Width"), value: rectangleBinding(rectangle.id, key: "width", relation: "rectangleWidth"), format: .number.precision(.fractionLength(0...2)))
                        .frame(width: 82).textFieldStyle(.roundedBorder)
                        .accessibilityIdentifier("cad.sketch.rectangle.width")
                    TextField(L("Height"), value: rectangleBinding(rectangle.id, key: "height", relation: "rectangleHeight"), format: .number.precision(.fractionLength(0...2)))
                        .frame(width: 82).textFieldStyle(.roundedBorder)
                        .accessibilityIdentifier("cad.sketch.rectangle.height")
                    TextField(L("Angle"), value: rectangleBinding(rectangle.id, key: "angle", relation: "rectangleAngle"), format: .number.precision(.fractionLength(0...2)))
                        .frame(width: 82).textFieldStyle(.roundedBorder)
                        .accessibilityIdentifier("cad.sketch.rectangle.angle")
                    Text("°").foregroundStyle(.secondary)
                    Spacer()
                    Text(L("X/Y locate the rectangle centre")).font(.caption).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 12).padding(.vertical, 8).background(Color.accentColor.opacity(0.08))
            }

            GeometryReader { proxy in
                Canvas { context, size in
                    drawGrid(&context, size: size)
                    drawAxes(&context, size: size)
                    if showBodies { drawBodies(&context,size:size) }
                    drawProfiles(&context, size: size)
                    for feature in document.features where feature.isEnabled && feature.isOnWorkplane(plane, offset: offset) {
                        draw(feature, &context, size: size)
                    }
                    if let dragStart, let dragEnd { drawPreview(&context, from: dragStart, to: dragEnd, size: size) }
                    if let target = snapCandidate { drawSnapTarget(target, armed: snapArmed, &context, size: size) }
                }
                .accessibilityElement()
                .accessibilityLabel(L("Sketch canvas on the \(plane.rawValue.uppercased()) plane"))
                .accessibilityHint(L("Drawing needs a pointer. Option-drag or Shift-scroll to pan, scroll to zoom, Fit recentres the view. Origin snap is available at 0,0."))
                .accessibilityIdentifier("cad.sketch.canvas.\(plane.rawValue)")
                .contentShape(Rectangle())
                .background(CADScrollZoom(
                    zoom: { factor in
                        zoom = CADSketchViewport.clampZoom(zoom * factor)
                        zoomAtGestureStart = zoom
                    },
                    pan: { delta in
                        pan = CGSize(width: pan.width + delta.width, height: pan.height + delta.height)
                        panAtGestureStart = pan
                    }
                ))
                .onAppear { canvasSize = proxy.size }
                .onChange(of: proxy.size) { _, size in canvasSize = size }
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let spacePan = NSEvent.modifierFlags.contains(.option)
                            || NSEvent.pressedMouseButtons & 4 != 0
                        if isPanning || spacePan {
                            if !isPanning {
                                isPanning = true
                                panAtGestureStart = pan
                            }
                            pan = CGSize(
                                width: panAtGestureStart.width + value.translation.width,
                                height: panAtGestureStart.height + value.translation.height
                            )
                            return
                        }
                        if projectionMode { return }
                        if gestureBefore == nil { gestureBefore = document }
                        if tool == .select {
                            if dragStart == nil {
                                selectLine(at: value.startLocation, in: proxy.size)
                                marquee = selectedLineIDs.isEmpty
                                dragOriginals = document.features.filter {
                                    selectedLineIDs.contains($0.id) && !CADSketchRelations.isFixed($0.id, in: document)
                                }
                                if !selectedLineIDs.isEmpty && dragOriginals.isEmpty {
                                    editMessage = L("This element is fixed. Remove the fix relation to move it.")
                                }
                                if let line = selectedLine, selectedLineIDs.count == 1 {
                                    let start = canvasPoint(x: line.parameters["x1"] ?? 0, y: line.parameters["y1"] ?? 0, in: proxy.size)
                                    let end = canvasPoint(x: line.parameters["x2"] ?? 0, y: line.parameters["y2"] ?? 0, in: proxy.size)
                                    draggedEndpoint = hypot(start.x-value.startLocation.x, start.y-value.startLocation.y) < 10 ? "1" : (hypot(end.x-value.startLocation.x, end.y-value.startLocation.y) < 10 ? "2" : nil)
                                }
                            }
                            dragStart = value.startLocation
                            dragEnd = value.location
                            if marquee || dimensionMode { return }
                            let delta = SIMD2(Double(value.translation.width) / drawingScale(proxy.size), -Double(value.translation.height) / drawingScale(proxy.size))
                            guard !dragOriginals.isEmpty else { return }
                            dragSelection(delta: delta, size: proxy.size)
                            return
                        }
                        if dragStart == nil {
                            startSnap = snapTarget(near: value.startLocation, in: proxy.size, excluding: nil)
                        }
                        dragStart = startSnap.map { canvasPoint(x: $0.position.x, y: $0.position.y, in: proxy.size) } ?? value.startLocation
                        let size = proxy.size
                        let location = value.location
                        armSnap(snapTarget(near: location, in: size, excluding: nil)) {
                            if let target = snapCandidate { dragEnd = canvasPoint(x: target.position.x, y: target.position.y, in: size) }
                        }
                        dragEnd = snapArmed ? snapCandidate.map { canvasPoint(x: $0.position.x, y: $0.position.y, in: size) } ?? location : location
                    }
                    .onEnded { value in
                        if isPanning {
                            isPanning = false
                            panAtGestureStart = pan
                            return
                        }
                        if projectionMode { projectEdge(at:value.location,size:proxy.size); return }
                        let start = dragStart ?? value.startLocation
                        let end = dragEnd ?? value.location
                        let endSnap = snapArmed ? snapCandidate : nil
                        let featureCount = document.features.count
                        if tool == .select {
                            if let endpoint = draggedEndpoint, let line = dragOriginals.first, dragOriginals.count == 1, let target = endSnap {
                                autoConstrain(line.id, pointIndex: endpoint == "2" ? 2 : 1, to: target)
                            }
                            if marquee && hypot(end.x-start.x, end.y-start.y) < 3 {
                                toggleProfile(at: end, in: proxy.size)
                            } else if marquee {
                                let rect = CGRect(x: min(start.x,end.x), y: min(start.y,end.y), width: abs(end.x-start.x), height: abs(end.y-start.y))
                                selectedLineIDs = Set(document.features.filter { feature in
                                    guard feature.isEnabled, feature.isOnWorkplane(plane, offset: offset) else { return false }
                                    if feature.kind == .sketchLine {
                                        return ["1", "2"].allSatisfy { suffix in rect.contains(canvasPoint(x: feature.parameters["x"+suffix] ?? 0, y: feature.parameters["y"+suffix] ?? 0, in: proxy.size)) }
                                    }
                                    if feature.kind == .sketchCircle {
                                        let center = canvasPoint(x: feature.parameters["x"] ?? 0, y: feature.parameters["y"] ?? 0, in: proxy.size)
                                        let radius = (feature.parameters["diameter"] ?? 0)*drawingScale(proxy.size)/2
                                        return rect.contains(CGRect(x:center.x-radius,y:center.y-radius,width:2*radius,height:2*radius))
                                    }
                                    return false
                                }.map(\.id))
                                selectedLineID = selectedLineIDs.first
                            }
                            marquee = false
                            dragOriginals = []
                            draggedEndpoint = nil
                        } else if tool == .arc || tool == .spline || tool == .naca {
                            finishCurveGesture(start: start, end: end, size: proxy.size)
                        } else if tool == .rectangle, rectangleMode == .threePoint {
                            if let base = threePointBase {
                                addThreePointRectangle(baseStart: base.0, baseEnd: base.1, heightPoint: end, size: proxy.size)
                                threePointBase = nil
                            } else if hypot(end.x-start.x, end.y-start.y) > 2 {
                                threePointBase = (start, end)
                            }
                        } else {
                            addFeature(from: start, to: end, size: proxy.size)
                            if document.features.count > featureCount, let created = document.features.last {
                                autoConstrain(created, start: startSnap, end: endSnap)
                            }
                        }
                        resetSnap()
                        if let before = gestureBefore {
                            // A select-drag is already solved frame by frame.
                            if tool == .select && endSnap == nil { remember(before) } else { commitConstrainedEdit(before, holding: endSnap?.featureID) }
                        }
                        gestureBefore = nil
                        dragStart = nil; dragEnd = nil
                    })
                .simultaneousGesture(MagnificationGesture()
                    .onChanged { magnification in
                        zoom = CADSketchViewport.clampZoom(zoomAtGestureStart * magnification)
                    }
                    .onEnded { _ in zoomAtGestureStart = zoom })
            }
            Text(instructionText)
                .font(.caption).foregroundStyle(.secondary).padding(9)
        }.background(Color(nsColor: .windowBackgroundColor))
    }

    private func fitSketchToView() {
        let size = canvasSize.width > 1 ? canvasSize : CGSize(width: 800, height: 520)
        let bounds = CADSketchViewport.sketchBounds(features: document.features, plane: plane, offset: offset)
        let fitted = CADSketchViewport.fit(bounds: bounds, size: size)
        zoom = fitted.zoom
        zoomAtGestureStart = fitted.zoom
        pan = fitted.pan
        panAtGestureStart = fitted.pan
        editMessage = L("View fitted to sketch. Geometric origin remains at 0,0.")
    }

    private func drawBodies(_ context: inout GraphicsContext, size: CGSize) {
        for feature in document.features where feature.isEnabled && !document.hiddenFeatureIDs.contains(feature.id) {
            for edge in CADSketchProjection.edges(of:feature,document:document) {
                let a = CADSketchProjection.project(edge.0,plane:plane), b = CADSketchProjection.project(edge.1,plane:plane)
                var path = Path(); path.move(to:canvasPoint(x:a.x,y:a.y,in:size)); path.addLine(to:canvasPoint(x:b.x,y:b.y,in:size))
                context.stroke(path,with:.color(.cyan.opacity(0.4)),lineWidth:2)
            }
        }
    }
    private func projectEdge(at point: CGPoint, size: CGSize) {
        let p = modelPoint(point,in:size)
        var best: (UUID,Int,Double)?
        for feature in document.features where feature.isEnabled && !document.hiddenFeatureIDs.contains(feature.id) {
            for (index,edge) in CADSketchProjection.edges(of:feature,document:document).enumerated() {
                let a = CADSketchProjection.project(edge.0,plane:plane), b = CADSketchProjection.project(edge.1,plane:plane)
                guard hypot(b.x-a.x,b.y-a.y) > 1e-8 else { continue }
                let distance = CADSketchRectangleGeometry.distance(SIMD2(p.x,p.y),to:(a,b))*drawingScale(size)
                if distance < 12 && distance < (best?.2 ?? .infinity) { best = (feature.id,index,distance) }
            }
        }
        guard let best else { editMessage = L("Click a cyan edge of a box or rectangular extrusion."); return }
        let before = document
        var feature = CADFeature(name:L("Projected edge"),kind:.sketchLine,parameters:["projectedEdge":Double(best.1)],sketchPlane:plane)
        feature.sourceFeatureID = best.0
        document.features.append(feature)
        CADSketchProjection.refresh(&document)
        remember(before)
        projectionMode = false
        editMessage = L("Reference edge projected; its coordinates follow the source body.")
    }
    private var selectedDimensionKind: String {
        if selectedLineIDs.count == 1, let id = selectedLineIDs.first,
           document.features.contains(where: { $0.id == id && $0.kind == .sketchCircle }) {
            return circleDimensionUsesRadius ? "radius" : "diameter"
        }
        if selectedLineIDs.count == 1, let edge = selectedRectangleEdge,
           document.features.contains(where: { selectedLineIDs.contains($0.id) && $0.kind == .sketchRectangle }) {
            return edge % 2 == 0 ? "rectangleWidth" : "rectangleHeight"
        }
        return CADSketchRelations.resolvedDimension(selected: selectedLineIDs, document: document)
    }
    private var dimensionDescription: String {
        let kind = selectedDimensionKind
        if kind == "rectangleWidth" { return L("Rectangle width") + " [" + (document.unitSystem == .millimetres ? "mm" : "m") + "]" }
        if kind == "rectangleHeight" { return L("Rectangle height") + " [" + (document.unitSystem == .millimetres ? "mm" : "m") + "]" }
        if kind == "angle" { return L("Angle [°]") }
        if kind == "diameter" { return L("Diameter") + " [" + (document.unitSystem == .millimetres ? "mm" : "m") + "]" }
        if kind == "radius" { return L("Radius") + " [" + (document.unitSystem == .millimetres ? "mm" : "m") + "]" }
        let unit = document.unitSystem == .millimetres ? "mm" : "m"
        return (kind == "length" ? L("Length") : L("Distance")) + " [" + unit + "]"
    }
    private func commitConstrainedEdit(_ before: CADPartDocument, holding reference: UUID? = nil) {
        // The snap target stays where it is; the snapped element joins it.
        if let reference, let feature = document.features.first(where: { $0.id == reference }) {
            var candidate = document
            let keys = Set(CADSketchDrag.grabbedKeys(of: feature, endpoint: nil))
            if (try? CADConstraintEngine.solve(&candidate, holding: [reference: keys])) != nil {
                document = candidate
                remember(before)
                return
            }
        }
        do { try CADSketchRelations.solve(&document); remember(before) }
        catch { document = before; editMessage = error.localizedDescription }
    }

    /// Moves the grabbed geometry; a dragged line end snaps to a point it is held over.
    private func dragSelection(delta: SIMD2<Double>, size: CGSize) {
        var delta = delta
        if let endpoint = draggedEndpoint, dragOriginals.count == 1, let line = dragOriginals.first, line.kind == .sketchLine {
            let origin = SIMD2(line.parameters["x" + endpoint] ?? 0, line.parameters["y" + endpoint] ?? 0)
            let moved = origin + delta
            armSnap(snapTarget(near: canvasPoint(x: moved.x, y: moved.y, in: size), in: size, excluding: line.id)) {
                dragSelection(delta: delta, size: size)
            }
            if snapArmed, let target = snapCandidate { delta = target.position - origin }
        }
        // Solve during the drag: connected geometry follows the
        // pointer instead of snapping into place on release.
        switch CADSketchDrag.update(&document, originals: dragOriginals, endpoint: draggedEndpoint, delta: delta) {
        case .followed: editMessage = snapArmed ? L("Release to make the points coincident.") : ""
        case .constrained: editMessage = L("Relations limit this motion; the geometry follows as far as they allow.")
        case .rejected: editMessage = L("No valid position for the relations here.")
        }
    }

    /// Nearest point of other sketch geometry (ends, midpoints, corners, centres, origin).
    /// Origin uses a larger radius and wins ties so lines can start exactly at 0,0.
    private func snapTarget(near point: CGPoint, in size: CGSize, excluding excluded: UUID?) -> SketchSnapTarget? {
        var best: (SketchSnapTarget, CGFloat)?
        let origin = canvasPoint(x: 0, y: 0, in: size)
        let originDistance = hypot(origin.x - point.x, origin.y - point.y)
        if originDistance <= CADSketchViewport.originSnapPixels {
            best = (SketchSnapTarget(featureID: nil, index: 0, position: .zero), originDistance)
        }
        for feature in document.features where feature.isEnabled && feature.isOnWorkplane(plane, offset: offset) && feature.id != excluded {
            for candidate in CADSketchPoints.points(of: feature) {
                let c = canvasPoint(x: candidate.position.x, y: candidate.position.y, in: size)
                let distance = hypot(c.x - point.x, c.y - point.y)
                if distance <= CADSketchViewport.geometrySnapPixels && distance < (best?.1 ?? .infinity) {
                    best = (SketchSnapTarget(featureID: feature.id, index: candidate.index, position: candidate.position), distance)
                }
            }
        }
        return best?.0
    }

    /// Origin snaps immediately; other points arm after a short dwell.
    private func armSnap(_ target: SketchSnapTarget?, onArm: @escaping () -> Void) {
        guard target?.featureID != snapCandidate?.featureID || target?.index != snapCandidate?.index || (target == nil) != (snapCandidate == nil) else { return }
        snapTask?.cancel()
        snapCandidate = target
        snapArmed = false
        guard let target else { return }
        if target.featureID == nil {
            snapArmed = true
            onArm()
            return
        }
        snapTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled, snapCandidate != nil else { return }
            snapArmed = true
            onArm()
        }
    }

    private func resetSnap() {
        snapTask?.cancel()
        snapTask = nil
        snapCandidate = nil
        snapArmed = false
        startSnap = nil
    }

    /// Records the auto-constraint between a point of `featureID` and the snap target.
    private func autoConstrain(_ featureID: UUID, pointIndex: Int, to target: SketchSnapTarget) {
        guard let feature = document.features.first(where: { $0.id == featureID }) else { return }
        guard let other = target.featureID else {
            // The origin: fix the point's coordinates where the solver can address them.
            let addressable = (feature.kind == .sketchLine && pointIndex <= 2) || (feature.kind == .sketchRectangle && pointIndex == 5) || feature.kind == .sketchCircle
            guard addressable else { return }
            for kind in ["positionX", "positionY"] {
                document.relations.removeAll { $0.kind == kind && $0.entityIDs == [featureID] }
                document.relations.append(CADSketchRelationRecord(kind: kind, entityIDs: [featureID], value: 0, firstPoint: feature.kind == .sketchLine ? pointIndex : nil))
            }
            editMessage = L("Auto-constraint: point fixed at the origin.")
            return
        }
        guard other != featureID,
              let featureIndex = document.features.firstIndex(where: { $0.id == featureID }),
              let otherIndex = document.features.firstIndex(where: { $0.id == other }) else { return }
        let (first, second) = otherIndex < featureIndex ? (target.index, pointIndex) : (pointIndex, target.index)
        let ids: Set<UUID> = [featureID, other]
        guard !document.relations.contains(where: { $0.kind == "coincident" && $0.entityIDs == ids && $0.firstPoint == first && $0.secondPoint == second }) else { return }
        document.relations.append(CADSketchRelationRecord(kind: "coincident", entityIDs: ids, value: 0, firstPoint: first, secondPoint: second))
        editMessage = L("Auto-constraint: coincident.")
    }

    /// Auto-constraints for freshly drawn geometry at its snapped start and end.
    private func autoConstrain(_ created: CADFeature, start: SketchSnapTarget?, end: SketchSnapTarget?) {
        switch created.kind {
        case .sketchLine:
            if let start { autoConstrain(created.id, pointIndex: 1, to: start) }
            if let end { autoConstrain(created.id, pointIndex: 2, to: end) }
        case .sketchRectangle, .sketchCircle:
            for target in [start, end].compactMap({ $0 }) {
                if let point = CADSketchPoints.points(of: created).min(by: { simd_distance($0.position, target.position) < simd_distance($1.position, target.position) }),
                   simd_distance(point.position, target.position) < 1e-6 {
                    autoConstrain(created.id, pointIndex: point.index, to: target)
                }
            }
        default:
            break
        }
    }

    private func drawSnapTarget(_ target: SketchSnapTarget, armed: Bool, _ context: inout GraphicsContext, size: CGSize) {
        let c = canvasPoint(x: target.position.x, y: target.position.y, in: size)
        let ring = Path(ellipseIn: CGRect(x: c.x - 8, y: c.y - 8, width: 16, height: 16))
        if armed {
            context.fill(ring, with: .color(.green.opacity(0.35)))
            context.stroke(ring, with: .color(.green), lineWidth: 2)
            context.draw(Text(L("Coincident")).font(.caption2.weight(.semibold)).foregroundStyle(.green), at: CGPoint(x: c.x, y: c.y - 18))
        } else {
            context.stroke(ring, with: .color(.orange), style: StrokeStyle(lineWidth: 1.5, dash: [3, 2]))
        }
    }
    private func remember(_ before: CADPartDocument) {
        guard before != document else { return }
        undoStates.append(before); if undoStates.count > 100 { undoStates.removeFirst() }; redoStates = []
    }
    private func undoEdit() { guard let previous = undoStates.popLast() else { return }; redoStates.append(document); document = previous; clearSelection() }
    private func redoEdit() { guard let next = redoStates.popLast() else { return }; undoStates.append(document); document = next; clearSelection() }
    private func clearSelection() { selectedRectangleEdge = nil; selectedLineIDs = []; selectedLineID = nil; selectedProfiles = []; dragStart = nil; dragEnd = nil; gestureBefore = nil }
    private func removeSelected() {
        let before = document
        let ids = selectedLineIDs
        for id in ids { document = CADDocumentEditing.removingFeature(id, from: document) }
        document.relations.removeAll { !$0.entityIDs.isDisjoint(with: ids) }
        remember(before); clearSelection()
    }
    private func relationTitle(_ value: String) -> String {
        switch value {
        case "parallel": return L("Parallel")
        case "perpendicular": return L("Perpendicular")
        case "equal": return L("Equal")
        case "collinear": return L("Collinear")
        case "coincident": return L("Coincident (nearest points)")
        case "tangent": return L("Tangent")
        default: return L("Concentric")
        }
    }

    private var selectedSketchFeatures: [CADFeature] {
        document.features.filter { selectedLineIDs.contains($0.id) }
    }

    private func canApplyRelation(_ relation: String) -> Bool {
        let features = selectedSketchFeatures
        guard features.count == 2 else { return false }
        switch relation {
        case "concentric":
            return features.allSatisfy { $0.kind == .sketchCircle }
        case "tangent":
            // Line–circle or circle–circle.
            return features.contains { $0.kind == .sketchCircle } && features.allSatisfy { [.sketchLine, .sketchCircle].contains($0.kind) }
        case "coincident":
            // Ends, midpoints, rectangle corners/centres and circle centres.
            return features.allSatisfy { [.sketchLine, .sketchRectangle, .sketchCircle].contains($0.kind) }
        case "equal":
            return features.allSatisfy { $0.kind == .sketchLine } || features.allSatisfy { $0.kind == .sketchCircle }
        default:
            return features.allSatisfy { $0.kind == .sketchLine }
        }
    }

    private var relationSelectionHint: String {
        if selectedLineIDs.count != 2 {
            return L("Select two elements.")
        }
        if selectedSketchFeatures.allSatisfy({ $0.kind == .sketchCircle }) {
            return L("For circles: concentric or equal.")
        }
        if selectedSketchFeatures.allSatisfy({ $0.kind == .sketchLine }) {
            return L("For lines: parallel, perpendicular, equal, collinear or coincident.")
        }
        return L("Mixed shapes: coincident joins the nearest points (ends, midpoints, corners, centres).")
    }
    private func applyRelation(_ relation: String) {
        let before = document
        do {
            let kind = relation == "dimension" ? selectedDimensionKind : relation
            document.relations.removeAll { $0.kind == kind && $0.entityIDs == selectedLineIDs }
            let ordered = document.features.filter { selectedLineIDs.contains($0.id) }
            let points = kind == "coincident" && ordered.count == 2 ? CADSketchPoints.nearestPair(ordered[0], ordered[1]) : nil
            document.relations.append(CADSketchRelationRecord(kind: kind, entityIDs: selectedLineIDs, value: dimensionValue, firstPoint: points?.0, secondPoint: points?.1))
            // The earlier element is the reference: hold it while the other one moves.
            var candidate = document
            if ordered.count == 2, let reference = ordered.first,
               (try? CADConstraintEngine.solve(&candidate, holding: [reference.id: Set(CADSketchDrag.grabbedKeys(of: reference, endpoint: nil))])) != nil {
                document = candidate
            } else {
                try CADSketchRelations.solve(&document)
            }
            remember(before)
            if let points, ordered.count == 2 {
                editMessage = L("Coincident: \(CADSketchPoints.title(points.0, kind: ordered[0].kind)) ↔ \(CADSketchPoints.title(points.1, kind: ordered[1].kind)). The earlier element is the reference.")
            } else {
                editMessage = L("Relation saved. The earlier element is the reference.")
            }
        } catch { document = before; editMessage = error.localizedDescription }
    }

    private var selectedLine: CADFeature? {
        selectedLineID.flatMap { id in document.features.first(where: { $0.id == id && $0.kind == .sketchLine }) }
    }

    private var selectedRectangle: CADFeature? {
        guard selectedLineIDs.count == 1, let id = selectedLineIDs.first else { return nil }
        return document.features.first(where: { $0.id == id && $0.kind == .sketchRectangle })
    }

    private var selectedFeatureIsFixed: Bool {
        guard selectedLineIDs.count == 1, let id = selectedLineIDs.first else { return false }
        return CADSketchRelations.isFixed(id, in: document)
    }

    private func fixSelected() {
        guard selectedLineIDs.count == 1,
              let id = selectedLineIDs.first,
              let feature = document.features.first(where: { $0.id == id }) else { return }
        let before = document
        document.relations.removeAll { $0.kind == "fix" && $0.entityIDs == [id] }
        document.relations.append(CADSketchRelationRecord(kind: "fix", entityIDs: [id], value: 0, lockedParameters: feature.parameters))
        do {
            try CADSketchRelations.solve(&document)
            remember(before)
            editMessage = L("Element fully fixed.")
        } catch {
            document = before
            editMessage = error.localizedDescription
        }
    }

    private func setDrivingRelation(_ kind: String, for id: UUID, value: Double) {
        guard value.isFinite else { return }
        let before = document
        document.relations.removeAll { $0.kind == kind && $0.entityIDs == [id] }
        document.relations.append(CADSketchRelationRecord(kind: kind, entityIDs: [id], value: value))
        do {
            try CADSketchRelations.solve(&document)
            remember(before)
        } catch {
            document = before
            editMessage = error.localizedDescription
        }
    }

    private func rectangleBinding(_ id: UUID, key: String, relation: String) -> Binding<Double> {
        Binding(
            get: { document.features.first(where: { $0.id == id })?.parameters[key] ?? 0 },
            set: { setDrivingRelation(relation, for: id, value: $0) }
        )
    }

    private var lineLengthBinding: Binding<Double> {
        Binding(get: { selectedLine.map(lineLength) ?? 0 }, set: { setLineLength($0) })
    }

    private var lineAngleBinding: Binding<Double> {
        Binding(get: { selectedLine.map(lineAngle) ?? 0 }, set: { setLineAngle($0) })
    }
    private var lineStartXBinding: Binding<Double> {
        Binding(get: { selectedLine?.parameters["x1"] ?? 0 }, set: { setLineStart(x: $0, y: nil) })
    }
    private var lineStartYBinding: Binding<Double> {
        Binding(get: { selectedLine?.parameters["y1"] ?? 0 }, set: { setLineStart(x: nil, y: $0) })
    }

    private func addFeature(from start: CGPoint, to end: CGPoint, size: CGSize) {
        let a = modelPoint(start, in: size), b = modelPoint(end, in: size)
        guard hypot(b.x - a.x, b.y - a.y) > 0.5 else { return }
        var feature: CADFeature
        switch tool {
        case .select:
            return
        case .line:
            feature = CADFeature(name: L("Sketch line"), kind: .sketchLine, parameters: ["x1": a.x, "y1": a.y, "x2": b.x, "y2": b.y])
        case .rectangle:
            if rectangleMode == .center {
                feature = CADFeature(name: L("Centre rectangle"), kind: .sketchRectangle, parameters: ["x": a.x, "y": a.y, "width": abs(b.x-a.x) * 2, "height": abs(b.y-a.y) * 2, "angle": 0])
            } else {
                feature = CADFeature(name: L("Rectangle sketch"), kind: .sketchRectangle, parameters: ["x": (a.x+b.x)/2, "y": (a.y+b.y)/2, "width": abs(b.x-a.x), "height": abs(b.y-a.y), "angle": 0])
            }
        case .circle:
            feature = CADFeature(name: L("Circle sketch"), kind: .sketchCircle, parameters: ["x": a.x, "y": a.y, "diameter": hypot(b.x-a.x, b.y-a.y) * 2])
        case .arc, .spline, .naca:
            return
        }
        feature.sketchPlane = plane; feature.sketchOffset = offset == 0 ? nil : offset
        feature.supportFeatureID = supportFeatureID
        document.features.append(feature)
        if feature.kind == .sketchLine { selectedLineID = feature.id }
    }
    private var instructionText: String {
        if projectionMode { return L("Project: click a cyan body edge (box / rectangular extrusion).") }
        if tool == .select { return L("Click a line to edit it; drag it and connected geometry follows its relations. Click inside any closed region to select it as a profile (Shift adds). Scroll zooms; Option-drag or Shift-scroll pans the view.") }
        if tool == .arc {
            switch arcMode {
            case .threePoint: return arcBase == nil ? L("3-point arc: drag from the start to the end point.") : L("3-point arc: click a third point on the arc.")
            case .center: return arcBase == nil ? L("Centre arc: drag from the centre to the start point.") : L("Centre arc: click where the arc ends.")
            case .tangent: return L("Tangent arc: drag from the end of a line or arc to the arc's end point.")
            }
        }
        if tool == .spline { return L("Spline: click the points it passes through, then press Return or Finish spline.") }
        if tool == .naca { return L("Profile: choose the type in Profile…, set chord and angle above, then click where the leading edge goes.") }
        if tool != .rectangle { return L("Drag from any point. Green markers show snap targets; line ends and midpoints are captured within 10 px. Lines can be dimensioned directly above.") }
        switch rectangleMode {
        case .twoPoint: return L("2-point rectangle: drag between opposite corners. The preview follows the cursor and dimensions are stored in the sketch.")
        case .center: return L("Centre rectangle: drag from the centre to a corner. The red origin and axes are available as references.")
        case .threePoint: return threePointBase == nil ? L("3-point rectangle: first drag the base edge.") : L("3-point rectangle: drag again to set the perpendicular height.")
        }
    }
    private func addThreePointRectangle(baseStart: CGPoint, baseEnd: CGPoint, heightPoint: CGPoint, size: CGSize) {
        let a = modelPoint(baseStart, in: size), b = modelPoint(baseEnd, in: size), h = modelPoint(heightPoint, in: size)
        let dx = b.x-a.x, dy = b.y-a.y, length = hypot(dx, dy)
        guard length > 0.5 else { return }
        let nx = -dy / length, ny = dx / length
        let height = (h.x-a.x) * nx + (h.y-a.y) * ny
        guard abs(height) > 0.5 else { return }
        var feature = CADFeature(name: L("3-point rectangle"), kind: .sketchRectangle, parameters: [
            "x": (a.x+b.x)/2 + nx*height/2, "y": (a.y+b.y)/2 + ny*height/2,
            "width": length, "height": abs(height), "angle": atan2(dy, dx) * 180 / .pi
        ])
        feature.sketchPlane = plane; feature.sketchOffset = offset == 0 ? nil : offset; feature.supportFeatureID = supportFeatureID
        document.features.append(feature)
    }
    private func drawGrid(_ context: inout GraphicsContext, size: CGSize) {
        let scale = drawingScale(size)
        let origin = canvasPoint(x:0,y:0,in:size)
        let step = 10.0 * scale
        guard step > 0 else { return }
        var grid = Path()
        for x in stride(from: origin.x.truncatingRemainder(dividingBy:step), through:size.width, by:step) { grid.move(to:CGPoint(x:x,y:0)); grid.addLine(to:CGPoint(x:x,y:size.height)) }
        for y in stride(from: origin.y.truncatingRemainder(dividingBy:step), through:size.height, by:step) { grid.move(to:CGPoint(x:0,y:y)); grid.addLine(to:CGPoint(x:size.width,y:y)) }
        context.stroke(grid,with:.color(.secondary.opacity(0.15)),lineWidth:0.5)
        let unit = document.unitSystem == .millimetres ? "mm" : "m"
        let label = "10 \(unit) · \(Int(zoom * 100))%"
        context.draw(Text(label).font(.caption2), at: CGPoint(x: 65, y: 15))
    }
    private func drawAxes(_ context: inout GraphicsContext, size: CGSize) {
        let origin = canvasPoint(x: 0, y: 0, in: size)
        var horizontal = Path(); horizontal.move(to: CGPoint(x: 0, y: origin.y)); horizontal.addLine(to: CGPoint(x: size.width, y: origin.y))
        var vertical = Path(); vertical.move(to: CGPoint(x: origin.x, y: 0)); vertical.addLine(to: CGPoint(x: origin.x, y: size.height))
        context.stroke(horizontal, with: .color(.red.opacity(0.70)), lineWidth: 1.5)
        context.stroke(vertical, with: .color(.green.opacity(0.70)), lineWidth: 1.5)
        context.fill(Path(ellipseIn: CGRect(x: origin.x-4, y: origin.y-4, width: 8, height: 8)), with: .color(.orange))
        context.draw(Text("0,0").font(.caption2).foregroundStyle(.secondary), at: CGPoint(x: origin.x+18, y: origin.y-12))
    }
    private func draw(_ f: CADFeature,_ c: inout GraphicsContext,size:CGSize) {
        let scale = drawingScale(size)
        switch f.kind {
        case .sketchLine:
            let a = canvasPoint(x: f.parameters["x1"] ?? 0, y: f.parameters["y1"] ?? 0, in: size)
            let b = canvasPoint(x: f.parameters["x2"] ?? 0, y: f.parameters["y2"] ?? 0, in: size)
            var path = Path(); path.move(to: a); path.addLine(to: b)
            c.stroke(path, with: .color(selectedLineIDs.contains(f.id) ? .green : .orange), lineWidth: selectedLineIDs.contains(f.id) ? 3 : 2)
            if selectedLineIDs.contains(f.id) || document.relations.contains(where: { $0.entityIDs == [f.id] && $0.kind == "length" }) {
                drawEdgeDimension(a, b, value: lineLength(f), context:&c)
            }
            drawSnapMarker(a, &c); drawSnapMarker(b, &c); drawSnapMarker(CGPoint(x: (a.x+b.x)/2, y: (a.y+b.y)/2), &c)
        case .sketchRectangle:
            drawRectangle(center: canvasPoint(x: f.parameters["x"] ?? 0, y: f.parameters["y"] ?? 0, in: size), width: (f.parameters["width"] ?? 80) * scale, height: (f.parameters["height"] ?? 45) * scale, angleDegrees: f.parameters["angle"] ?? 0, &c)
            for relation in document.relations where relation.entityIDs == [f.id] && ["rectangleWidth","rectangleHeight"].contains(relation.kind) {
                let edge = relation.kind == "rectangleWidth" ? 0 : 1
                let points = CADSketchRectangleGeometry.edge(edge,of:f)
                drawEdgeDimension(canvasPoint(x:points.0.x,y:points.0.y,in:size),canvasPoint(x:points.1.x,y:points.1.y,in:size),value:relation.value,context:&c)
            }
            if selectedLineIDs.contains(f.id), let edge = selectedRectangleEdge {
                let points = CADSketchRectangleGeometry.edge(edge, of: f)
                let a = canvasPoint(x: points.0.x, y: points.0.y, in: size)
                let b = canvasPoint(x: points.1.x, y: points.1.y, in: size)
                var highlight = Path(); highlight.move(to:a); highlight.addLine(to:b)
                c.stroke(highlight,with:.color(.green),lineWidth:3)
                drawEdgeDimension(a, b, value: hypot(points.1.x-points.0.x,points.1.y-points.0.y), context:&c)
            }
        case .sketchCircle:
            let center = canvasPoint(x: f.parameters["x"] ?? 0, y: f.parameters["y"] ?? 0, in: size)
            let diameter = (f.parameters["diameter"] ?? 50) * scale
            c.stroke(Path(ellipseIn: CGRect(x: center.x-diameter/2, y: center.y-diameter/2, width: diameter, height: diameter)), with: .color(selectedLineIDs.contains(f.id) ? .green : .orange), lineWidth: selectedLineIDs.contains(f.id) ? 3 : 2)
        case .sketchArc, .sketchSpline, .sketchNACA:
            if let polyline = CADSketchCurveSampling.polyline(f), let first = polyline.points.first {
                var path = Path()
                path.move(to: canvasPoint(x: first.x, y: first.y, in: size))
                for q in polyline.points.dropFirst() { path.addLine(to: canvasPoint(x: q.x, y: q.y, in: size)) }
                if polyline.closed { path.closeSubpath() }
                c.stroke(path, with: .color(selectedLineIDs.contains(f.id) ? .green : .orange), lineWidth: selectedLineIDs.contains(f.id) ? 3 : 2)
            }
            for point in CADSketchPoints.points(of: f) { drawSnapMarker(canvasPoint(x: point.position.x, y: point.position.y, in: size), &c) }
            if f.kind == .sketchSpline, selectedLineIDs.contains(f.id) {
                for q in CADSketchSpline.points(f) {
                    let p = canvasPoint(x: q.x, y: q.y, in: size)
                    c.stroke(Path(CGRect(x: p.x - 3, y: p.y - 3, width: 6, height: 6)), with: .color(.blue), lineWidth: 1)
                }
            }
        default: break
        }
        let symbols = document.relations.filter { $0.entityIDs.contains(f.id) }.map { relation in
            switch relation.kind {
            case "parallel": return "∥"
            case "perpendicular": return "⊥"
            case "equal": return "="
            case "concentric": return "◎"
            case "coincident": return "●"
            case "collinear": return "—"
            case "angle": return "∠ " + relation.value.formatted() + "°"
            case "distance": return "↔ " + relation.value.formatted()
            case "positionX": return "X=" + relation.value.formatted(.number.precision(.fractionLength(2)))
            case "positionY": return "Y=" + relation.value.formatted(.number.precision(.fractionLength(2)))
            case "lineAngle", "rectangleAngle": return "∠ " + relation.value.formatted(.number.precision(.fractionLength(1))) + "°"
            case "fix": return "⌖"
            case "diameter": return "⌀ " + relation.value.formatted(.number.precision(.fractionLength(0...2)))
            case "radius": return "R " + relation.value.formatted(.number.precision(.fractionLength(0...2)))
            case "tangent": return "◠"
            default: return ""
            }
        }.filter { !$0.isEmpty }.joined(separator:" ")
        if !symbols.isEmpty {
            let anchor = canvasPoint(x:f.parameters["x1"] ?? f.parameters["x"] ?? 0,y:f.parameters["y1"] ?? f.parameters["y"] ?? 0,in:size)
            c.draw(Text(symbols).font(.caption).foregroundStyle(.blue),at:CGPoint(x:anchor.x,y:anchor.y-18))
        }
    }
    private func drawEdgeDimension(_ a: CGPoint, _ b: CGPoint, value: Double, context c: inout GraphicsContext) {
                let length = max(1, hypot(b.x-a.x,b.y-a.y))
                let offset = CGPoint(x: -(b.y-a.y)/length*24, y: (b.x-a.x)/length*24)
                let da = CGPoint(x:a.x+offset.x,y:a.y+offset.y), db = CGPoint(x:b.x+offset.x,y:b.y+offset.y)
                var dimension = Path(); dimension.move(to:a); dimension.addLine(to:da); dimension.addLine(to:db); dimension.addLine(to:b)
                let ux = (db.x-da.x)/length, uy = (db.y-da.y)/length
                for (tip, sign) in [(da, CGFloat(1)), (db, CGFloat(-1))] {
                    dimension.move(to: CGPoint(x: tip.x+sign*ux*7-uy*3, y: tip.y+sign*uy*7+ux*3))
                    dimension.addLine(to: tip)
                    dimension.addLine(to: CGPoint(x: tip.x+sign*ux*7+uy*3, y: tip.y+sign*uy*7-ux*3))
                }
                c.stroke(dimension,with:.color(.secondary),lineWidth:1)
                c.draw(Text(value.formatted(.number.precision(.fractionLength(2))) + " " + (document.unitSystem == .millimetres ? "mm" : "m")).font(.caption2),at:CGPoint(x:(da.x+db.x)/2,y:(da.y+db.y)/2+12))
    }
    private func drawPreview(_ c: inout GraphicsContext,from a:CGPoint,to b:CGPoint,size:CGSize) {
        switch tool {
        case .select:
            if marquee {
                let rect = CGRect(x: min(a.x,b.x), y: min(a.y,b.y), width: abs(a.x-b.x), height: abs(a.y-b.y))
                c.fill(Path(rect), with: .color(.accentColor.opacity(0.12)))
                c.stroke(Path(rect), with: .color(.accentColor), style: StrokeStyle(lineWidth: 1, dash: [4,3]))
            }
        case .line:
            var path=Path(); path.move(to:a); path.addLine(to:b); c.stroke(path,with:.color(.accentColor),style:StrokeStyle(lineWidth:2,dash:[5,4]))
        case .rectangle:
            if rectangleMode == .threePoint, let base = threePointBase {
                let aModel = modelPoint(base.0, in: size), bModel = modelPoint(base.1, in: size), hModel = modelPoint(b, in: size)
                let dx = bModel.x-aModel.x, dy = bModel.y-aModel.y, length = hypot(dx,dy)
                guard length > 0.1 else { return }
                let height = (hModel.x-aModel.x)*(-dy/length) + (hModel.y-aModel.y)*(dx/length)
                let center = canvasPoint(x: (aModel.x+bModel.x)/2 + (-dy/length)*height/2, y: (aModel.y+bModel.y)/2 + (dx/length)*height/2, in: size)
                drawRectangle(center: center, width: length*drawingScale(size), height: abs(height)*drawingScale(size), angleDegrees: atan2(dy,dx) * 180 / .pi, &c, preview: true)
            } else if rectangleMode == .center {
                drawRectangle(center: a, width: abs(b.x-a.x)*2, height: abs(b.y-a.y)*2, angleDegrees: 0, &c, preview: true)
            } else {
                c.stroke(Path(CGRect(x: min(a.x,b.x), y: min(a.y,b.y), width: abs(b.x-a.x), height: abs(b.y-a.y))), with:.color(.accentColor), style:StrokeStyle(lineWidth:2,dash:[5,4]))
            }
        case .circle:
            let radius = hypot(b.x-a.x, b.y-a.y)
            c.stroke(Path(ellipseIn: CGRect(x:a.x-radius, y:a.y-radius, width:radius*2, height:radius*2)), with:.color(.accentColor), style:StrokeStyle(lineWidth:2,dash:[5,4]))
        case .arc, .spline, .naca:
            if let preview = curvePreview(cursor: b, dragStart: a, size: size) { strokePreview(preview, &c, size: size) }
        }
    }

    private func strokePreview(_ points: [SIMD2<Double>], _ c: inout GraphicsContext, size: CGSize) {
        guard let first = points.first else { return }
        var path = Path()
        path.move(to: canvasPoint(x: first.x, y: first.y, in: size))
        for q in points.dropFirst() { path.addLine(to: canvasPoint(x: q.x, y: q.y, in: size)) }
        c.stroke(path, with: .color(.accentColor), style: StrokeStyle(lineWidth: 2, dash: [5, 4]))
    }

    /// Dashed preview of the arc, spline or NACA profile being placed.
    private func curvePreview(cursor: CGPoint, dragStart: CGPoint?, size: CGSize) -> [SIMD2<Double>]? {
        let m = modelPoint(cursor, in: size)
        let cursorPoint = SIMD2(Double(m.x), Double(m.y))
        switch tool {
        case .arc:
            if let base = arcBase {
                let a = modelPoint(base.0, in: size), b = modelPoint(base.1, in: size)
                let first = SIMD2(Double(a.x), Double(a.y)), second = SIMD2(Double(b.x), Double(b.y))
                let arc = arcMode == .center ? CADSketchArc.centered(first, start: second, end: cursorPoint) : CADSketchArc.through(first, cursorPoint, second)
                return arc.flatMap { CADSketchCurveSampling.polyline($0)?.points }
            }
            guard let dragStart else { return nil }
            let s = modelPoint(dragStart, in: size)
            let start = SIMD2(Double(s.x), Double(s.y))
            if arcMode == .tangent, let tangent = tangentDirection(at: start) {
                return CADSketchArc.tangent(start: start, tangent: tangent, end: cursorPoint).flatMap { CADSketchCurveSampling.polyline($0)?.points }
            }
            return [start, cursorPoint]
        case .spline:
            guard !splinePoints.isEmpty else { return nil }
            return CADSketchSpline.samples(splinePoints + [cursorPoint], closed: false)
        case .naca:
            var feature = nacaFeature(at: cursorPoint)
            feature.sketchPlane = plane
            return CADSketchCurveSampling.polyline(feature).map { $0.points + [$0.points[0]] }
        default:
            return nil
        }
    }

    private func nacaFeature(at leadingEdge: SIMD2<Double>) -> CADFeature {
        var feature = CADFeature.primitive(.sketchNACA)
        feature.name = airfoil.importedName ?? airfoil.displayName
        feature.parameters = airfoil.parameters
        feature.parameters[AirfoilKey.chord] = max(1e-6, airfoil.value(AirfoilKey.chord, 100))
        feature.parameters[AirfoilKey.x] = leadingEdge.x
        feature.parameters[AirfoilKey.y] = leadingEdge.y
        return feature
    }

    /// Direction leaving the line or arc that ends at `point` (for tangent arcs).
    private func tangentDirection(at point: SIMD2<Double>) -> SIMD2<Double>? {
        for feature in document.features where feature.isEnabled && feature.isOnWorkplane(plane, offset: offset) {
            switch feature.kind {
            case .sketchLine:
                let a = SIMD2(feature.parameters["x1"] ?? 0, feature.parameters["y1"] ?? 0), b = SIMD2(feature.parameters["x2"] ?? 0, feature.parameters["y2"] ?? 0)
                if simd_distance(b, point) < 1e-6 { return b - a }
                if simd_distance(a, point) < 1e-6 { return a - b }
            case .sketchArc:
                let c = CADSketchArc.center(feature)
                if simd_distance(CADSketchArc.end(feature), point) < 1e-6 { let r = point - c; return SIMD2(-r.y, r.x) }
                if simd_distance(CADSketchArc.start(feature), point) < 1e-6 { let r = point - c; return SIMD2(r.y, -r.x) }
            default: break
            }
        }
        return nil
    }

    /// Completes the click/drag steps of the curve tools.
    private func finishCurveGesture(start: CGPoint, end: CGPoint, size: CGSize) {
        let s = modelPoint(start, in: size), e = modelPoint(end, in: size)
        let a = SIMD2(Double(s.x), Double(s.y)), b = SIMD2(Double(e.x), Double(e.y))
        let isClick = hypot(end.x - start.x, end.y - start.y) < 3
        var created: CADFeature?
        switch tool {
        case .arc:
            if let base = arcBase {
                let p0 = modelPoint(base.0, in: size), p1 = modelPoint(base.1, in: size)
                let first = SIMD2(Double(p0.x), Double(p0.y)), second = SIMD2(Double(p1.x), Double(p1.y))
                created = arcMode == .center ? CADSketchArc.centered(first, start: second, end: b) : CADSketchArc.through(first, b, second)
                arcBase = nil
            } else if !isClick {
                if arcMode == .tangent {
                    guard let tangent = tangentDirection(at: a) else {
                        editMessage = L("Start a tangent arc on the end of a line or arc.")
                        return
                    }
                    created = CADSketchArc.tangent(start: a, tangent: tangent, end: b)
                } else {
                    arcBase = (start, end)
                    return
                }
            }
        case .spline:
            splinePoints.append(isClick ? b : a)
            if !isClick { splinePoints.append(b) }
            editMessage = L("\(splinePoints.count) spline points · press Return or Finish spline to create it.")
            return
        case .naca:
            do { _ = try AirfoilGenerator.shape(airfoil) } catch {
                editMessage = error.localizedDescription
                return
            }
            created = nacaFeature(at: b)
        default:
            return
        }
        guard var feature = created else { return }
        feature.sketchPlane = plane
        feature.sketchOffset = offset == 0 ? nil : offset
        feature.supportFeatureID = supportFeatureID
        document.features.append(feature)
        if feature.kind == .sketchArc, let startSnap { autoConstrain(feature.id, pointIndex: arcMode == .tangent ? 1 : 1, to: startSnap) }
        if feature.kind == .sketchArc, arcMode == .tangent, let lineEnd = startSnap?.featureID {
            document.relations.append(CADSketchRelationRecord(kind: "tangent", entityIDs: [lineEnd, feature.id], value: 0))
        }
    }

    /// Inline options of the arc, spline and NACA tools.
    @ViewBuilder private var curveOptions: some View {
        switch tool {
        case .arc:
            HStack {
                Picker(L("Arc"), selection: $arcMode) { ForEach(ArcMode.allCases) { Text($0.title).tag($0) } }
                    .pickerStyle(.segmented).frame(width: 360)
                    .onChange(of: arcMode) { _, _ in arcBase = nil }
                Spacer()
            }.padding(8)
        case .spline:
            HStack {
                Text(L("\(splinePoints.count) points")).font(.caption).monospacedDigit()
                Toggle(L("Closed"), isOn: $splineClosed)
                Button(L("Undo point"), systemImage: "arrow.uturn.backward") { _ = splinePoints.popLast() }.disabled(splinePoints.isEmpty)
                Button(L("Finish spline"), action: finishSpline).buttonStyle(.borderedProminent).keyboardShortcut(.return, modifiers: []).disabled(splinePoints.count < 2)
                Spacer()
            }.padding(8)
        case .naca:
            HStack(spacing: 10) {
                Text(airfoil.importedName ?? airfoil.displayName).font(.callout.weight(.semibold))
                Button(L("Profile…"), systemImage: "slider.horizontal.3") { showsAirfoilDesigner = true }
                Text(L("Chord")).font(.caption)
                TextField(L("Chord"), value: Binding(get: { airfoil.value(AirfoilKey.chord, 100) }, set: { airfoil[AirfoilKey.chord] = $0 }), format: .number)
                    .frame(width: 70).textFieldStyle(.roundedBorder)
                Text(document.unitSystem == .millimetres ? "mm" : "m").foregroundStyle(.secondary)
                Text(L("Angle [°]")).font(.caption)
                TextField(L("Angle [°]"), value: Binding(get: { airfoil.value(AirfoilKey.angle, 0) }, set: { airfoil[AirfoilKey.angle] = $0 }), format: .number)
                    .frame(width: 60).textFieldStyle(.roundedBorder)
                Toggle(L("Inverted"), isOn: Binding(get: { airfoil.isInverted }, set: { airfoil[AirfoilKey.inverted] = $0 ? 1 : 0 }))
                if let error = AirfoilGenerator.validationError(airfoil) {
                    Text(error).font(.caption).foregroundStyle(.orange)
                }
                Spacer()
            }
            .padding(8)
            .sheet(isPresented: $showsAirfoilDesigner) {
                CADAirfoilDesigner(spec: $airfoil, unit: document.unitSystem == .millimetres ? "mm" : "m", confirmTitle: L("Place in sketch"),
                                   confirm: { showsAirfoilDesigner = false }, cancel: { showsAirfoilDesigner = false })
            }
        default:
            EmptyView()
        }
    }

    private func finishSpline() {
        guard splinePoints.count >= 2 else { splinePoints = []; return }
        let before = document
        var feature = CADSketchSpline.feature(points: splinePoints, closed: splineClosed && splinePoints.count >= 3)
        feature.sketchPlane = plane
        feature.sketchOffset = offset == 0 ? nil : offset
        document.features.append(feature)
        splinePoints = []
        remember(before)
        editMessage = L("Spline created.")
    }
    private func drawRectangle(center: CGPoint, width: Double, height: Double, angleDegrees: Double, _ context: inout GraphicsContext, preview: Bool = false) {
        let angle = -angleDegrees * .pi / 180, c = cos(angle), s = sin(angle)
        let raw = [(-width/2,-height/2), (width/2,-height/2), (width/2,height/2), (-width/2,height/2)]
        let points = raw.map { CGPoint(x: center.x + $0.0*c - $0.1*s, y: center.y + $0.0*s + $0.1*c) }
        var path = Path(); path.move(to: points[0]); points.dropFirst().forEach { path.addLine(to: $0) }; path.closeSubpath()
        context.stroke(path, with: .color(preview ? .accentColor : .orange), style: preview ? StrokeStyle(lineWidth: 2, dash: [5,4]) : StrokeStyle(lineWidth: 2))
    }

    private func drawingScale(_ size: CGSize) -> Double {
        CADSketchViewport.drawingScale(size: size, zoom: zoom)
    }
    private func canvasPoint(x: Double, y: Double, in size: CGSize) -> CGPoint {
        CADSketchViewport.canvasPoint(x: x, y: y, size: size, zoom: zoom, pan: pan)
    }
    private func modelPoint(_ point: CGPoint, in size: CGSize) -> CGPoint {
        CADSketchViewport.modelPoint(point, size: size, zoom: zoom, pan: pan)
    }
    private func snap(_ point: CGPoint, in size: CGSize) -> CGPoint {
        let candidates = document.features.filter { $0.isEnabled && $0.isOnWorkplane(plane, offset: offset) && $0.kind == .sketchLine }.flatMap { feature -> [CGPoint] in
            let a = canvasPoint(x: feature.parameters["x1"] ?? 0, y: feature.parameters["y1"] ?? 0, in: size)
            let b = canvasPoint(x: feature.parameters["x2"] ?? 0, y: feature.parameters["y2"] ?? 0, in: size)
            return [a, b, CGPoint(x: (a.x+b.x)/2, y: (a.y+b.y)/2)]
        } + [canvasPoint(x: 0, y: 0, in: size)]
        let origin = canvasPoint(x: 0, y: 0, in: size)
        if hypot(origin.x - point.x, origin.y - point.y) <= CADSketchViewport.originSnapPixels { return origin }
        guard let target = candidates.min(by: { hypot($0.x-point.x, $0.y-point.y) < hypot($1.x-point.x, $1.y-point.y) }),
              hypot(target.x-point.x, target.y-point.y) <= CADSketchViewport.geometrySnapPixels else { return point }
        return target
    }
    private func drawSnapMarker(_ point: CGPoint, _ context: inout GraphicsContext) {
        context.fill(Path(ellipseIn: CGRect(x: point.x-3, y: point.y-3, width: 6, height: 6)), with: .color(.green.opacity(0.85)))
    }
    private func lineLength(_ line: CADFeature) -> Double { hypot((line.parameters["x2"] ?? 0)-(line.parameters["x1"] ?? 0), (line.parameters["y2"] ?? 0)-(line.parameters["y1"] ?? 0)) }
    private func lineAngle(_ line: CADFeature) -> Double { atan2((line.parameters["y2"] ?? 0)-(line.parameters["y1"] ?? 0), (line.parameters["x2"] ?? 0)-(line.parameters["x1"] ?? 0)) * 180 / .pi }
    private func setLineLength(_ newLength: Double) {
        guard newLength > 0, let line = selectedLine else { return }
        setDrivingRelation("length", for: line.id, value: newLength)
    }
    private func setLineAngle(_ newAngle: Double) {
        guard let line = selectedLine else { return }
        setDrivingRelation("lineAngle", for: line.id, value: newAngle)
    }
    private func setLineEndpoint(_ line: CADFeature, length: Double, angle: Double) {
        guard let index = document.features.firstIndex(where: { $0.id == line.id }) else { return }
        let before = document
        defer { commitConstrainedEdit(before) }
        let radians = angle * .pi / 180
        let x1 = document.features[index].parameters["x1"] ?? 0, y1 = document.features[index].parameters["y1"] ?? 0
        document.features[index].parameters["x2"] = x1 + length * cos(radians)
        document.features[index].parameters["y2"] = y1 + length * sin(radians)
    }
    private func setLineStart(x: Double?, y: Double?) {
        guard let line = selectedLine else { return }
        if let x { setDrivingRelation("positionX", for: line.id, value: x) }
        if let y { setDrivingRelation("positionY", for: line.id, value: y) }
    }
    private func selectLine(at point: CGPoint, in size: CGSize) {
        let lines = document.features.filter { $0.isEnabled && $0.isOnWorkplane(plane, offset: offset) && $0.kind.isSketch }
        let selected = lines.min { first, second in
            distance(point, to: first, in: size) < distance(point, to: second, in: size)
        }
        guard let selected, distance(point, to: selected, in: size) <= 12 else {
            selectedRectangleEdge = nil
            selectedLineID = nil
            selectedLineIDs = []
            return
        }
        if selected.kind == .sketchRectangle {
            selectedRectangleEdge = (0..<4).min { first, second in
                rectangleEdgeDistance(point, feature: selected, edge: first, size: size) < rectangleEdgeDistance(point, feature: selected, edge: second, size: size)
            }
            // Shift adds the rectangle to the selection, e.g. for a coincident with a line.
            if NSEvent.modifierFlags.contains(.shift) { selectedLineIDs.insert(selected.id) } else { selectedLineIDs = [selected.id] }
            selectedLineID = selectedLineIDs.count == 1 ? nil : selectedLineIDs.first { id in document.features.contains { $0.id == id && $0.kind == .sketchLine } }
            dimensionValue = selected.parameters[selectedRectangleEdge! % 2 == 0 ? "width" : "height"] ?? 0
            return
        }
        if selectedRectangleEdge != nil { selectedLineIDs = []; selectedRectangleEdge = nil }
        if selected.kind == .sketchCircle && dimensionMode {
            let diameter = selected.parameters["diameter"] ?? 0
            dimensionValue = circleDimensionUsesRadius ? diameter / 2 : diameter
            selectedLineIDs = [selected.id]
            selectedLineID = nil
            return
        }
        if dimensionMode {
            if selectedLineIDs.count >= 2 && !selectedLineIDs.contains(selected.id) { selectedLineIDs = [] }
            selectedLineIDs.insert(selected.id)
        } else if NSEvent.modifierFlags.contains(.shift) {
            if selectedLineIDs.contains(selected.id) { selectedLineIDs.remove(selected.id) }
            else { selectedLineIDs.insert(selected.id) }
        } else if !selectedLineIDs.contains(selected.id) {
            selectedLineIDs = [selected.id]
        }
        selectedLineID = selectedLineIDs.contains(selected.id) ? selected.id : selectedLineIDs.first
    }
    /// Fusion-style profile picking: click inside any closed region, also one
    /// formed by crossing curves. Shift adds to the selection.
    private func toggleProfile(at point: CGPoint, in size: CGSize) {
        let p = modelPoint(point, in: size)
        let candidates = CADSketchProfiles.regions(in: document, plane: plane, offset: offset).filter { $0.contains(SIMD2(Double(p.x), Double(p.y))) }
        guard let region = candidates.min(by: { $0.area < $1.area }) else {
            if !NSEvent.modifierFlags.contains(.shift) { selectedProfiles = [] }
            return
        }
        let selection = CADProfileSelection(plane: plane, seed: CADPoint2D(region.labelPoint.x, region.labelPoint.y), offset: offset)
        let existing = selectedProfiles.first { ($0.plane == plane && abs($0.offset - offset) < 1e-6) && region.contains($0.seed.simd) }
        if NSEvent.modifierFlags.contains(.shift) {
            if let existing { selectedProfiles.remove(existing) } else { selectedProfiles.insert(selection) }
        } else {
            selectedProfiles = existing == nil ? [selection] : []
        }
        selectedProfiles = selectedProfiles.filter { ($0.plane == plane && abs($0.offset - offset) < 1e-6) }
    }

    private func drawProfiles(_ context: inout GraphicsContext, size: CGSize) {
        for region in CADSketchProfiles.regions(in: document, plane: plane, offset: offset) {
            var path = Path()
            for loop in [region.outer] + region.holes {
                let polygon = loop.polygon
                guard let first = polygon.first else { continue }
                path.move(to: canvasPoint(x: first.x, y: first.y, in: size))
                for q in polygon.dropFirst() { path.addLine(to: canvasPoint(x: q.x, y: q.y, in: size)) }
                path.closeSubpath()
            }
            let selected = selectedProfiles.contains { ($0.plane == plane && abs($0.offset - offset) < 1e-6) && region.contains($0.seed.simd) }
            context.fill(path, with: .color(selected ? Color.accentColor.opacity(0.32) : Color.orange.opacity(0.09)), style: FillStyle(eoFill: true))
        }
    }

    private var sketchToolbar: some View {
        HStack(alignment: .top, spacing: 0) {
            CADToolbarGroup(title: L("Create")) {
                CADToolButton(title: L("Line"), systemImage: "line.diagonal", isActive: tool == .line && !dimensionMode && !projectionMode, help: L("Line") + " (⌃⇧L)") { tool = .line; dimensionMode = false; projectionMode = false }
                    .keyboardShortcut("l", modifiers: [.control, .shift])
                CADToolButton(title: L("Rectangle"), systemImage: "rectangle", isActive: tool == .rectangle, help: L("Rectangle") + " (⌃⇧R)") { tool = .rectangle; dimensionMode = false; projectionMode = false }
                    .keyboardShortcut("r", modifiers: [.control, .shift])
                CADToolButton(title: L("Circle"), systemImage: "circle", isActive: tool == .circle, help: L("Circle") + " (⌃⇧C)") { tool = .circle; dimensionMode = false; projectionMode = false }
                    .keyboardShortcut("c", modifiers: [.control, .shift])
                CADToolButton(title: L("Arc"), systemImage: "circle.bottomhalf.filled", isActive: tool == .arc, help: L("Arc") + " (⌃⇧A)") { tool = .arc; arcBase = nil; dimensionMode = false; projectionMode = false }
                    .keyboardShortcut("a", modifiers: [.control, .shift])
                CADToolButton(title: L("Spline"), systemImage: "scribble", isActive: tool == .spline) { tool = .spline; splinePoints = []; dimensionMode = false; projectionMode = false }
            } menu: {
                ForEach(RectangleMode.allCases) { mode in
                    Button(L("Rectangle") + " · " + mode.title) { tool = .rectangle; rectangleMode = mode; dimensionMode = false }
                }
                Button(L("Circle"), systemImage: "circle") { tool = .circle; dimensionMode = false }
                ForEach(ArcMode.allCases) { mode in
                    Button(mode.title) { tool = .arc; arcMode = mode; arcBase = nil; dimensionMode = false }
                }
                Button(L("Spline through points"), systemImage: "scribble") { tool = .spline; splinePoints = []; dimensionMode = false }
                Button(L("Profile…"), systemImage: "airplane") { tool = .naca; dimensionMode = false; showsAirfoilDesigner = true }
                Divider()
                Button(L("Project body edge"), systemImage: "arrow.down.to.line") { tool = .select; projectionMode = true; dimensionMode = false }
            }
            CADToolbarDivider()
            CADToolbarGroup(title: L("Modify")) {
                CADToolButton(title: L("Select"), systemImage: "cursorarrow", isActive: tool == .select && !dimensionMode && !projectionMode) { tool = .select; dimensionMode = false; projectionMode = false }
                CADToolButton(title: L("Delete"), systemImage: "trash", isEnabled: !selectedLineIDs.isEmpty, help: L("Delete") + " (⌃⇧⌫)", action: removeSelected)
                    .keyboardShortcut(.delete, modifiers: [.control, .shift])
                CADToolButton(title: L("Undo"), systemImage: "arrow.uturn.backward", isEnabled: !undoStates.isEmpty, action: undoEdit)
                    .keyboardShortcut("z", modifiers: .command)
                CADToolButton(title: L("Redo"), systemImage: "arrow.uturn.forward", isEnabled: !redoStates.isEmpty, action: redoEdit)
                    .keyboardShortcut("z", modifiers: [.command, .shift])
            } menu: {
                Button(L("Delete"), action: removeSelected).disabled(selectedLineIDs.isEmpty)
                Button(L("Undo"), action: undoEdit).disabled(undoStates.isEmpty)
                Button(L("Redo"), action: redoEdit).disabled(redoStates.isEmpty)
            }
            CADToolbarDivider()
            CADToolbarGroup(title: L("Constraints")) {
                CADToolButton(title: L("Dimension"), systemImage: "ruler", isActive: dimensionMode, help: L("Dimension") + " (⌃⇧D)") { tool = .select; dimensionMode = true; projectionMode = false }
                    .keyboardShortcut("d", modifiers: [.control, .shift])
                CADToolButton(title: L("Fix"), systemImage: "lock", isEnabled: selectedLineIDs.count == 1 && !selectedFeatureIsFixed, action: fixSelected)
                CADToolButton(title: L("Parallel"), systemImage: "equal", isEnabled: canApplyRelation("parallel")) { applyRelation("parallel") }
                CADToolButton(title: L("Coincident"), systemImage: "smallcircle.filled.circle", isEnabled: canApplyRelation("coincident")) { applyRelation("coincident") }
            } menu: {
                ForEach(["parallel", "perpendicular", "equal", "collinear", "coincident", "concentric", "tangent"], id: \.self) { relation in
                    Button(relationTitle(relation)) { applyRelation(relation) }
                        .disabled(!canApplyRelation(relation))
                }
                Divider()
                Text(relationSelectionHint)
            }
            CADToolbarDivider()
            CADToolbarGroup(title: L("Inspect")) {
                CADToolButton(title: L("Bodies"), systemImage: "cube.transparent", isActive: showBodies) { showBodies.toggle() }
                CADToolButton(title: L("Project"), systemImage: "square.and.arrow.down.on.square", isActive: projectionMode) { tool = .select; projectionMode.toggle(); dimensionMode = false }
                CADToolButton(title: L("Fit"), systemImage: "arrow.up.left.and.arrow.down.right", help: L("Fit view to sketch (origin stays at 0,0)") + " (⌃⇧F)", action: fitSketchToView)
                    .keyboardShortcut("f", modifiers: [.control, .shift])
            } menu: {
                Button(L("Fit to sketch"), systemImage: "arrow.up.left.and.arrow.down.right", action: fitSketchToView)
                Button(L("Reset view")) {
                    zoom = 1; zoomAtGestureStart = 1; pan = .zero; panAtGestureStart = .zero
                }
                Divider()
                Text(L("Solver: ") + CADConstraintEngine.solver.identifier)
                Text("\(CADConstraintDiagnostics.remainingDegreesOfFreedom(in: document)) " + L("degrees of freedom"))
            }
            Spacer(minLength: 12)
            VStack(alignment: .trailing, spacing: 4) {
                Label(offset == 0 ? L("Sketch · \(plane.rawValue.uppercased()) plane") : L("Sketch · \(plane.rawValue.uppercased()) plane at \(offset.formatted(.number.precision(.fractionLength(0...2)))) mm"), systemImage: "pencil.tip.crop.circle").font(.headline)
                Text("\(selectedLineIDs.count) " + L("selected") + " · \(selectedProfiles.count) " + L("profiles") + " · \(CADConstraintDiagnostics.remainingDegreesOfFreedom(in: document)) " + L("degrees of freedom"))
                    .font(.caption2).foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    Button(L("Cancel"), action: cancel).buttonStyle(.bordered)
                        .help(L("Cancel sketch"))
                    Button(L("Extrude"), action: extrude).buttonStyle(.bordered).disabled(selectedProfiles.isEmpty)
                    Button(action: finish) { Label(L("Finish sketch"), systemImage: "checkmark.circle.fill") }
                        .buttonStyle(.borderedProminent).tint(.green)
                        .keyboardShortcut(.return, modifiers: .command)
                        .help(L("Finish sketch") + " (⌘↩)")
                }
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(.bar)
    }

    private func contains(_ point: CGPoint, in profile: CADFeature, size: CGSize) -> Bool {
        switch profile.kind {
        case .sketchCircle:
            let center = canvasPoint(x: profile.parameters["x"] ?? 0, y: profile.parameters["y"] ?? 0, in: size)
            return hypot(point.x-center.x, point.y-center.y) <= CGFloat((profile.parameters["diameter"] ?? 0) * drawingScale(size) / 2)
        case .sketchRectangle:
            let center = canvasPoint(x: profile.parameters["x"] ?? 0, y: profile.parameters["y"] ?? 0, in: size)
            let angle = (profile.parameters["angle"] ?? 0) * .pi / 180
            let dx = Double(point.x-center.x), dy = Double(point.y-center.y)
            let localX = dx * cos(angle) - dy * sin(angle)
            let localY = dx * sin(angle) + dy * cos(angle)
            let width = (profile.parameters["width"] ?? 0) * drawingScale(size) / 2
            let height = (profile.parameters["height"] ?? 0) * drawingScale(size) / 2
            return abs(localX) <= width && abs(localY) <= height
        default: return false
        }
    }
    private func rectangleEdgeDistance(_ point: CGPoint, feature: CADFeature, edge: Int, size: CGSize) -> CGFloat {
        let endpoints = CADSketchRectangleGeometry.edge(edge, of: feature)
        let model = modelPoint(point, in: size)
        return CADSketchRectangleGeometry.distance(SIMD2(model.x,model.y), to: endpoints) * drawingScale(size)
    }
    private func distance(_ point: CGPoint, to line: CADFeature, in size: CGSize) -> CGFloat {
        if line.kind == .sketchRectangle {
            return (0..<4).map { rectangleEdgeDistance(point, feature: line, edge: $0, size: size) }.min() ?? .infinity
        }
        if line.kind == .sketchCircle {
            let center = canvasPoint(x: line.parameters["x"] ?? 0, y: line.parameters["y"] ?? 0, in: size)
            return abs(hypot(point.x-center.x, point.y-center.y) - (line.parameters["diameter"] ?? 0)*drawingScale(size)/2)
        }
        if let polyline = CADSketchCurveSampling.polyline(line) {
            var points = polyline.points.map { canvasPoint(x: $0.x, y: $0.y, in: size) }
            if polyline.closed, let first = points.first { points.append(first) }
            var best = CGFloat.infinity
            for (a, b) in zip(points, points.dropFirst()) {
                let dx = b.x-a.x, dy = b.y-a.y, l2 = dx*dx + dy*dy
                let t = l2 > 0 ? min(1, max(0, ((point.x-a.x)*dx + (point.y-a.y)*dy) / l2)) : 0
                best = min(best, hypot(point.x-(a.x+t*dx), point.y-(a.y+t*dy)))
            }
            return best
        }
        let a = canvasPoint(x: line.parameters["x1"] ?? 0, y: line.parameters["y1"] ?? 0, in: size)
        let b = canvasPoint(x: line.parameters["x2"] ?? 0, y: line.parameters["y2"] ?? 0, in: size)
        let dx = b.x-a.x, dy = b.y-a.y
        let lengthSquared = dx*dx + dy*dy
        guard lengthSquared > 0 else { return hypot(point.x-a.x, point.y-a.y) }
        let t = min(1, max(0, ((point.x-a.x)*dx + (point.y-a.y)*dy) / lengthSquared))
        return hypot(point.x-(a.x+t*dx), point.y-(a.y+t*dy))
    }
}


/// Context-sensitive properties of the selected history feature.
private struct CADFeatureProperties: View {
    @Environment(WorkbenchModel.self) private var model
    let featureID: UUID
    let deleteFeature: (UUID) -> Void
    let editSketch: (CADSketchPlane, Double) -> Void
    @State private var airfoilDraft: AirfoilSpec?

    var body: some View {
        if let feature {
            VStack(alignment: .leading, spacing: 12) {
                Label(feature.kind.title, systemImage: CADFeatureStyle.icon(for: feature.kind)).font(.headline)
                TextField(L("Name"), text: Binding(get: { self.feature?.name ?? "" }, set: { value in mutate { $0.name = value } }))
                    .textFieldStyle(.roundedBorder)
                Toggle(L("Feature active"), isOn: Binding(get: { self.feature?.isEnabled ?? false }, set: { value in mutate { $0.isEnabled = value } }))
                if feature.kind == .mirror {
                    Picker(L("Mirror plane"), selection: intBinding("mirrorPlane", default: 0)) {
                        Text(L("YZ plane")).tag(0); Text(L("XZ plane")).tag(1); Text(L("XY plane")).tag(2)
                    }
                }
                if feature.kind == .pattern {
                    Picker(L("Type"), selection: intBinding("circular", default: 0)) { Text(L("Linear")).tag(0); Text(L("Circular")).tag(1) }
                        .pickerStyle(.segmented)
                    if feature.parameters["circular"] == 1 {
                        Picker(L("Axis"), selection: intBinding("axis", default: 3)) {
                            Text(L("Sketch line")).tag(0); Text(L("X axis")).tag(1); Text(L("Y axis")).tag(2); Text(L("Z axis")).tag(3)
                        }
                    } else {
                        Picker(L("Direction"), selection: intBinding("direction", default: 1)) { Text("X").tag(1); Text("Y").tag(2); Text("Z").tag(3) }
                            .pickerStyle(.segmented)
                    }
                }
                if feature.kind == .sketchExtrude, feature.faceReferences != nil {
                    Picker(L("Operation"), selection: intBinding("operation", default: CADExtrudeOperation.join.rawValue)) {
                        Text(L("Join (pull out)")).tag(CADExtrudeOperation.join.rawValue)
                        Text(L("Cut (push in)")).tag(CADExtrudeOperation.cut.rawValue)
                        Text(CADExtrudeOperation.newBody.title).tag(CADExtrudeOperation.newBody.rawValue)
                    }
                }
                if feature.kind == .chamfer {
                    Picker(L("Chamfer type"), selection: Binding(
                        get: { Int(self.feature?.parameters["chamferMode"] ?? 0) },
                        set: { mode in
                            // Older chamfers only store one distance: add the fields the
                            // chosen type needs so they appear below and drive the solid.
                            mutate {
                                $0.parameters["chamferMode"] = Double(mode)
                                if $0.parameters["distance2"] == nil { $0.parameters["distance2"] = $0.parameters["distance"] ?? 1 }
                                if $0.parameters["angle"] == nil { $0.parameters["angle"] = 45 }
                            }
                        })) {
                        ForEach(CADChamferMode.allCases) { Text($0.title).tag($0.rawValue) }
                    }
                    .pickerStyle(.segmented)
                    if let legs = try? CADChamferGeometry.distances(feature.parameters) {
                        Text(String(format: L("Legs: %.2f %@ on the reference face, %.2f %@ on the other face."), legs.first, model.cadDocument.unitSystem == .millimetres ? "mm" : "m", legs.second, model.cadDocument.unitSystem == .millimetres ? "mm" : "m"))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Toggle(L("Flip reference face"), isOn: Binding(get: { self.feature?.parameters["flip"] == 1 }, set: { value in mutate { $0.parameters["flip"] = value ? 1 : 0 } }))
                }
                if feature.kind == .revolve, feature.profileSeeds != nil {
                    Picker(L("Axis"), selection: intBinding("axis", default: 0)) {
                        Text(feature.supportFeatureID.flatMap { id in model.cadDocument.features.first { $0.id == id }?.name } ?? L("Sketch line")).tag(0)
                        Text(L("X axis")).tag(1)
                        Text(L("Y axis")).tag(2)
                        Text(L("Z axis")).tag(3)
                    }
                    Picker(L("Operation"), selection: intBinding("operation", default: CADExtrudeOperation.automatic.rawValue)) {
                        ForEach(CADExtrudeOperation.allCases) { Text($0.title).tag($0.rawValue) }
                    }
                }
                if feature.kind == .sketchExtrude, feature.profileSeeds != nil {
                    Picker(L("Direction"), selection: intBinding("direction", default: 1)) {
                        ForEach(CADExtrudeDirection.allCases) { Text($0.title).tag($0.rawValue) }
                    }
                    Picker(L("Operation"), selection: intBinding("operation", default: 0)) {
                        ForEach(CADExtrudeOperation.allCases) { Text($0.title).tag($0.rawValue) }
                    }
                    Text(L("\(feature.profileSeeds?.count ?? 0) profile(s) on the \(feature.sketchPlane?.rawValue.uppercased() ?? "XY") plane")).font(.caption).foregroundStyle(.secondary)
                }
                if let edges = feature.edgeReferences {
                    Text(L("\(edges.count) edge(s) referenced by geometry")).font(.caption).foregroundStyle(.secondary)
                }
                Divider()
                ForEach(editableKeys(feature), id: \.self) { key in
                    HStack {
                        Text(Self.title(for: key, unit: model.cadDocument.unitSystem == .millimetres ? "mm" : "m")).font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        CADValueField(value: feature.parameters[key] ?? 0, expression: feature.expressions?[key]) { number, formula in
                            setValue(key, number: number, formula: formula)
                        }
                    }
                }
                if feature.kind == .sketchNACA {
                    HStack {
                        Button(L("Edit profile…"), systemImage: "slider.horizontal.3") { airfoilDraft = AirfoilSpec(parameters: feature.parameters) }
                        Button(L("Wing from profile"), systemImage: "airplane", action: { addWing(from: feature) })
                            .help(L("Adds a loft from this profile to a tip section with span, taper, sweep, dihedral and twist."))
                    }
                    .buttonStyle(.bordered)
                    .sheet(item: Binding(get: { airfoilDraft.map { AirfoilDraft(spec: $0) } }, set: { airfoilDraft = $0?.spec })) { _ in
                        CADAirfoilDesigner(spec: Binding(get: { airfoilDraft ?? AirfoilSpec(family: .naca4) }, set: { airfoilDraft = $0 }),
                                           unit: model.cadDocument.unitSystem == .millimetres ? "mm" : "m", confirmTitle: L("Apply"),
                                           confirm: applyAirfoilDraft, cancel: { airfoilDraft = nil })
                    }
                }
                if feature.kind == .loft, feature.parameters["taper"] != nil {
                    Text(L("Wing: span = Profile offset; taper = tip/root chord; sweep at the leading edge; twist about the tip quarter chord."))
                        .font(.caption).foregroundStyle(.secondary)
                }
                if feature.kind.isSketch {
                    Button(L("Edit sketch"), systemImage: "pencil") { editSketch(feature.sketchPlane ?? .xy, feature.workplaneOffset) }.buttonStyle(.bordered)
                }
                Text(feature.kind.implementationNote).font(.caption).foregroundStyle(.secondary)
                Button(role: .destructive) { deleteFeature(feature.id) } label: {
                    Label(L("Remove feature"), systemImage: "trash")
                }.buttonStyle(.bordered)
            }
        }
    }

    private var feature: CADFeature? { model.cadDocument.features.first { $0.id == featureID } }

    private struct AirfoilDraft: Identifiable { let spec: AirfoilSpec; var id: Int { 0 } }

    /// The designer edits a copy; formulas on keys it changed are dropped.
    private func applyAirfoilDraft() {
        guard let draft = airfoilDraft else { return }
        mutate { feature in
            for (key, value) in draft.parameters where feature.parameters[key] != value { feature.expressions?[key] = nil }
            if feature.expressions?.isEmpty == true { feature.expressions = nil }
            feature.parameters = draft.parameters
            if let name = draft.importedName { feature.name = name }
        }
        airfoilDraft = nil
    }

    private func addWing(from profile: CADFeature) {
        let count = model.cadDocument.features.filter { $0.kind == .loft }.count + 1
        var wing = CADFeature(name: L("Wing \(count)"), kind: .loft, parameters: AirfoilWing.defaultParameters)
        wing.profileFeatureID = profile.id
        model.cadDocument.features.append(wing)
    }

    private func editableKeys(_ feature: CADFeature) -> [String] {
        let hidden: Set<String> = ["direction", "operation", "projectedEdge", "circular", "axis", "chamferMode", "flip", "mirrorPlane"]
        var keys = feature.parameters.keys.filter { !hidden.contains($0) && !(feature.edgeReferences != nil && $0 == "edgeIndex") }
        if feature.kind == .sketchNACA {
            // Discrete choices live in the profile panel; coordinates are bulk data.
            let discrete: Set<String> = [AirfoilKey.family, AirfoilKey.spacing, AirfoilKey.closedTE, AirfoilKey.inverted, AirfoilKey.library, AirfoilKey.series, AirfoilKey.cstOrder]
            keys.removeAll { discrete.contains($0) || AirfoilKey.isBulk($0) }
        }
        if feature.kind == .chamfer {
            // Only the sizes the chosen chamfer type uses.
            switch CADChamferMode(rawValue: Int(feature.parameters["chamferMode"] ?? 0)) ?? .equalDistance {
            case .equalDistance: keys.removeAll { $0 == "distance2" || $0 == "angle" }
            case .twoDistances: keys.removeAll { $0 == "angle" }
            case .distanceAngle: keys.removeAll { $0 == "distance2" }
            }
        }
        return keys.sorted()
    }

    static func title(for key: String, unit: String) -> String {
        switch key {
        case "length": return L("Length") + " [\(unit)]"
        case "width": return L("Width") + " [\(unit)]"
        case "height": return L("Height") + " [\(unit)]"
        case "diameter": return L("Diameter") + " [\(unit)]"
        case "baseDiameter": return L("Base diameter") + " [\(unit)]"
        case "topDiameter": return L("Top diameter") + " [\(unit)]"
        case "radius": return L("Radius") + " [\(unit)]"
        case "distance": return L("Chamfer distance") + " [\(unit)]"
        case "distance2": return L("Distance 2") + " [\(unit)]"
        case "thickness": return L("Wall thickness") + " [\(unit)]"
        case "depth": return L("Depth") + " [\(unit)]"
        case "offset": return L("Profile offset") + " [\(unit)]"
        case "spacing": return L("Spacing") + " [\(unit)]"
        case "startOffset": return L("Start offset") + " [\(unit)]"
        case "x", "y", "z": return L("Position \(key.uppercased())") + " [\(unit)]"
        case "x1", "y1", "x2", "y2": return key.uppercased() + " [\(unit)]"
        case "angle": return L("Angle [°]")
        case "chord": return L("Chord") + " [\(unit)]"
        case "points": return L("Points per side")
        case "code": return L("NACA code")
        case "teThickness": return L("Trailing-edge thickness [% c]")
        case "thicknessScale": return L("Thickness scale")
        case "camberScale": return L("Camber scale")
        case "maxThickness": return L("Max thickness [% c]")
        case "maxCamber": return L("Max camber [% c]")
        case "designCl": return L("Design lift coefficient")
        case "thicknessPercent": return L("Thickness [% c]")
        case "taper": return L("Taper (tip/root chord)")
        case "sweep": return L("Sweep [°]")
        case "dihedral": return L("Dihedral [°]")
        case "twist": return L("Twist [°]")
        case "count": return L("Count")
        case "faceIndex": return L("Face number")
        case "edgeIndex": return L("Edge number (0 = all)")
        default: return key
        }
    }

    private func mutate(_ change: (inout CADFeature) -> Void) {
        guard let index = model.cadDocument.features.firstIndex(where: { $0.id == featureID }) else { return }
        change(&model.cadDocument.features[index])
    }

    /// A number replaces a formula; a formula is evaluated against the table.
    private func setValue(_ key: String, number: Double?, formula: String?) {
        mutate { feature in
            if let number {
                feature.parameters[key] = number
                feature.expressions?[key] = nil
                if feature.expressions?.isEmpty == true { feature.expressions = nil }
            } else if let formula {
                feature.expressions = (feature.expressions ?? [:]).merging([key: formula]) { $1 }
            }
        }
        do { try CADParameterResolver.apply(&model.cadDocument) } catch { model.statusMessage = error.localizedDescription }
    }

    private func parameterBinding(_ key: String) -> Binding<Double> {
        Binding(get: { feature?.parameters[key] ?? 0 }, set: { value in mutate { $0.parameters[key] = value } })
    }

    private func intBinding(_ key: String, default value: Int) -> Binding<Int> {
        Binding(get: { Int(feature?.parameters[key] ?? Double(value)) }, set: { newValue in mutate { $0.parameters[key] = Double(newValue) } })
    }
}
