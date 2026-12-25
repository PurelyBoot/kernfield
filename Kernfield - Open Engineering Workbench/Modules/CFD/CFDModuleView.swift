//
//  CFDModuleView.swift
//  Kernfield - Open Engineering Workbench
//
//  Workflow: case kind → geometry/domain → setup → case → mesh → run → results.
//  Channel-specific pages live in CouetteChannelView.swift.
//

import SwiftUI

struct CFDModuleView: View {
    @Environment(WorkbenchModel.self) private var model

    var body: some View {
        @Bindable var model = model

        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.horizontal, 28)
                .padding(.top, 24)
                .padding(.bottom, 12)

            workflowStrip(model: model)
                .padding(.horizontal, 28)
                .padding(.bottom, 14)

            Divider()

            // Pinned preview: model/domain, progress and (Mesh step) the mesh cut.
            GeometryReader { proxy in
                VStack(spacing: 0) {
                    CFDStepPreviewPanel(availableHeight: proxy.size.height)
                        .frame(maxWidth: 960, alignment: .leading)
                        .padding(.horizontal, 28)
                        .padding(.vertical, 12)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    Divider()

                    ScrollView {
                        stepContent(model: model)
                            .padding(28)
                            .frame(maxWidth: 960, alignment: .leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear { model.restoreModuleGeometrySelection("cfd.openfoam") }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("CFD")
                .font(.largeTitle.weight(.semibold))
                .accessibilityIdentifier("cfd.module.title")
            Text(verbatim: "OpenFOAM · \(model.cfdSettings.caseKind.title)")
                .font(.title3)
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("cfd.module.header")
    }

    private func workflowStrip(model: WorkbenchModel) -> some View {
        WorkflowStepStrip(
            steps: Array(CFDWorkbenchStep.allCases),
            title: \.title,
            index: \.rawValue,
            selection: model.cfdStep,
            status: { model.cfdStepStatus($0) }
        ) { step in
            model.cfdStep = step
        }
    }

    @ViewBuilder
    private func stepContent(model: WorkbenchModel) -> some View {
        switch model.cfdSettings.caseKind {
        case .channel:
            channelStepContent(model: model)
        case .boxChannel:
            boxChannelStepContent(model: model)
        case .externalFlow, .internalFlow:
            externalStepContent(model: model)
        }
    }

    @ViewBuilder
    private func channelStepContent(model: WorkbenchModel) -> some View {
        switch model.cfdStep {
        case .caseType: CFDCaseTypePage()
        case .domain: CouetteChannelDomainPage()
        case .problem: CouetteChannelSetupPage()
        case .caseFolder: CFDCasePage()
        case .mesh: CouetteChannelMeshPage()
        case .run: CouetteChannelRunPage()
        case .export: CouetteChannelResultsPage()
        }
    }

    @ViewBuilder
    private func boxChannelStepContent(model: WorkbenchModel) -> some View {
        switch model.cfdStep {
        case .caseType: CFDCaseTypePage()
        case .domain: BoxChannelDomainPage()
        case .problem: BoxChannelSetupPage()
        case .caseFolder: CFDCasePage()
        case .mesh: BoxChannelMeshPage()
        case .run: BoxChannelRunPage()
        case .export: BoxChannelResultsPage()
        }
    }

    @ViewBuilder
    private func externalStepContent(model: WorkbenchModel) -> some View {
        switch model.cfdStep {
        case .caseType: CFDCaseTypePage()
        case .domain: domainPage(model: model)
        case .problem: problemPage(model: model)
        case .caseFolder: CFDCasePage()
        case .mesh: meshPage(model: model)
        case .run: runPage(model: model)
        case .export: exportPage(model: model)
        }
    }

    // MARK: Geometry / domain (external flow)

    private func domainPage(model: WorkbenchModel) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            if model.importedGeometryPath.isEmpty {
                HStack {
                    Text("Import geometry in the Geometry sidebar tab first.")
                        .foregroundStyle(.orange)
                    Button("Open Geometry") { model.selection = .geometry }
                }
            }
            AnalysisGeometryPicker(moduleID: "cfd.openfoam")
            // Flow and up direction decide which face is inlet, outlet, floor
            // and side, so they come before the size factors.
            if model.cfdSettings.caseKind == .internalFlow {
                CFDInternalFlowEditor()
            } else {
            flowOrientationBox(model: model)
            if model.experienceSettings.level == .basic {
                basicDomainPage(model: model)
            } else {
                domainSettingsBox(model: model)
            }
            }
            CFDStepFooter(
                canContinue: !model.importedGeometryPath.isEmpty && model.currentComputationalDomain != nil,
                hint: model.importedGeometryPath.isEmpty ? L("Geometry missing") : nil
            )
        }
    }

    // MARK: Setup (external flow)

    private func problemPage(model: WorkbenchModel) -> some View {
        @Bindable var model = model
        let expert = model.experienceSettings.level == .expert
        if model.experienceSettings.level == .basic, model.cfdSettings.caseKind != .internalFlow { return AnyView(basicProblemPage(model: model)) }

        return AnyView(VStack(alignment: .leading, spacing: 16) {
            if model.importedGeometryPath.isEmpty {
                Text("Import geometry in the Geometry sidebar tab first.")
                    .foregroundStyle(.orange)
            }

            GroupBox("1 · Fluid & physics") {
                Form {
                    LabeledContent {
                        Picker("Fluid", selection: $model.cfdSettings.fluid) {
                            ForEach(CFDFluidKind.allCases) { Text(verbatim: $0.title).tag($0) }
                        }
                        .labelsHidden()
                        .onChange(of: model.cfdSettings.fluid) { _, newFluid in
                            model.cfdSettings.selectFluid(newFluid)
                        }
                    } label: {
                        FieldInfoLabel(title: L("Fluid"), info: L("Preset fluid (air/water/…) or Custom. Presets fill ρ and μ from temperature tables."))
                    }
                    if model.cfdSettings.fluid.allowsTemperatureLookup {
                        LabeledContent {
                            TextField(
                                "Temperature",
                                value: Binding(
                                    get: { model.cfdSettings.temperatureCelsius },
                                    set: { model.cfdSettings.setTemperatureCelsius($0) }
                                ),
                                format: .number.precision(.fractionLength(1))
                            )
                            .labelsHidden()
                            .frame(maxWidth: 120)
                        } label: {
                            FieldInfoLabel(title: L("Temperature [°C]"), info: L("Lookup temperature for density and dynamic viscosity of the selected fluid preset."))
                        }
                        LabeledContent {
                            Text(String(format: "%.4f kg/m³ · %.3e Pa·s", model.cfdSettings.fluidDensity, model.cfdSettings.dynamicViscosity))
                        } label: {
                            FieldInfoLabel(title: L("Density ρ · viscosity μ"), info: L("Derived from the fluid table; written to the OpenFOAM transport properties and the force reference."))
                        }
                    } else {
                        LabeledContent {
                            TextField("Density", value: $model.cfdSettings.fluidDensity, format: .number.precision(.fractionLength(4)))
                                .labelsHidden()
                                .frame(maxWidth: 120)
                        } label: {
                            FieldInfoLabel(title: L("Density ρ [kg/m³]"), info: L("Custom fluid density for the OpenFOAM case."))
                        }
                        LabeledContent {
                            TextField("Viscosity", value: $model.cfdSettings.dynamicViscosity, format: .number.precision(.significantDigits(4)))
                                .labelsHidden()
                                .frame(maxWidth: 120)
                        } label: {
                            FieldInfoLabel(title: L("Dynamic viscosity μ [Pa·s]"), info: L("Custom dynamic viscosity for the OpenFOAM case."))
                        }
                    }
                    LabeledContent {
                        Picker("Solver", selection: $model.cfdSettings.solver) {
                            ForEach(CFDSolverType.allCases) { solver in
                                Text(solver.rawValue).tag(solver)
                            }
                        }
                        .labelsHidden()
                        .onChange(of: model.cfdSettings.solver) { _, solver in
                            if let turbulence = CFDTurbulenceModel(rawValue: model.cfdSettings.turbulenceModel), !solver.supports(turbulence) {
                                model.cfdSettings.turbulenceModel = CFDTurbulenceModel.laminar.rawValue
                            }
                        }
                    } label: {
                        FieldInfoLabel(title: L("Simulation type / solver"), info: L("simpleFoam: steady, incompressible. pimpleFoam: transient, incompressible. icoFoam: transient, incompressible and laminar. Transient time steps are estimated from cell size and inlet speed."))
                    }
                    LabeledContent {
                        Picker("Turbulence", selection: $model.cfdSettings.turbulenceModel) {
                            ForEach(CFDTurbulenceModel.allCases.filter { model.cfdSettings.solver.supports($0) }) {
                                Text(verbatim: $0.title).tag($0.rawValue)
                            }
                        }
                        .labelsHidden()
                        .disabled(model.cfdSettings.solver == .icoFoam)
                    } label: {
                        FieldInfoLabel(title: L("Turbulence"), info: L("Laminar or RANS model. kOmegaSST writes k/ω, kEpsilon k/ε and SpalartAllmaras ν̃ start fields with wall functions. Prefer a turbulence model when Re is high (roughly Re > 2300)."))
                    }
                    if model.cfdSettings.turbulenceModel == "Laminar", model.cfdSettings.reynoldsNumber > 2300 {
                        Text("Warning: Laminar selected at Re > 2300.")
                            .foregroundStyle(.orange)
                    }
                    Text("Not offered yet: compressible flow, inviscid flow and heat sources. They need solvers (rhoSimpleFoam, buoyant…) whose case templates are not implemented.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .formStyle(.columns)
                .padding(.vertical, 4)
            }

            GroupBox("2 · Boundary conditions") {
                Form {
                    if model.cfdSettings.caseKind == .internalFlow {
                        LabeledContent("Openings", value: model.cfdSettings.openings.map(\.name).joined(separator: ", "))
                    } else {
                    LabeledContent {
                        HStack(spacing: 8) {
                            Text(verbatim: model.cfdSettings.orientationSummary + " · " + model.cfdSettings.groundMode.title)
                                .font(.callout.monospaced())
                                .textSelection(.enabled)
                            Button("Change…") { model.cfdStep = .domain }
                        }
                    } label: {
                        FieldInfoLabel(title: L("Flow direction and floor"), info: L("Set in the Computational domain step: the flow direction fixes inlet and outlet, the up direction the floor, ceiling and sides."))
                    }
                    LabeledContent {
                        TextField("Inlet velocity", value: $model.cfdSettings.inletVelocity, format: .number.precision(.fractionLength(2)))
                            .labelsHidden()
                            .frame(maxWidth: 120)
                    } label: {
                        FieldInfoLabel(title: L("Inlet velocity [m/s]"), info: L("Uniform inlet speed. Used for boundary conditions, Reynolds number, and force-coefficient reference."))
                    }
                    LabeledContent("Body", value: L("wall ‘vehicle’ (no-slip, wall functions)"))
                    if model.experienceSettings.level != .basic {
                        DisclosureGroup(L("Side boundaries and symmetry planes")) {
                            sideBoundaryEditor(model: model)
                        }
                        DisclosureGroup(model.cfdSettings.rotatingParts.isEmpty
                                        ? L("Rotating body or parts")
                                        : L("Rotating body or parts (\(model.cfdSettings.rotatingParts.count))")) {
                            CFDRotatingPartsEditor()
                        }
                        .accessibilityIdentifier("cfd.rotation.group")
                        DisclosureGroup(model.cfdSettings.porousZones.isEmpty
                                        ? L("Radiators and filters")
                                        : L("Radiators and filters (\(model.cfdSettings.porousZones.count))")) {
                            CFDPorousZonesEditor()
                        }
                        .accessibilityIdentifier("cfd.porous.group")
                    }
                    }
                    if !model.cfdSettings.bodyParts.isEmpty {
                        HStack {
                            Text("\(model.cfdSettings.bodyParts.count) older per-body entries are saved but inactive (one wall patch per case).")
                                .font(.caption)
                                .foregroundStyle(.orange)
                            Button("Clear inactive entries", role: .destructive) {
                                model.cfdSettings.bodyParts = []
                            }
                        }
                    }
                }
                .formStyle(.columns)
                .padding(.vertical, 4)
            }

            GroupBox("3 · Mesh") {
                VStack(alignment: .leading, spacing: 8) {
                    LabeledContent {
                        TextField("Cell size", value: $model.cfdSettings.cellSizeMillimetres, format: .number.precision(.fractionLength(1)))
                            .labelsHidden()
                            .frame(maxWidth: 120)
                    } label: {
                        FieldInfoLabel(title: L("Cell size [mm]"), info: L("Level-0 background size across the entire wind tunnel. snappyHexMesh refines locally at the body to levels 2–4 (about 1/4 to 1/16 of this size) and adds five prism layers. This is static refinement during meshing, not runtime-adaptive meshing. Wings need about 1/10 of their chord, also when they are part of a vehicle."))
                    }
                    cellSizeAdvice
                    if let estimate = model.meshCellEstimate {
                        cellAmpel(estimate)
                    }
                    if model.cfdSettings.caseKind != .internalFlow {
                        CFDMeshTopologyPickerView(
                            topology: $model.cfdSettings.meshTopology,
                            groundMode: model.cfdSettings.groundMode,
                            check: model.cfdMeshTopologyCheck,
                            layout: model.cfdMeshTopologyLayout,
                            onSelectGroundFreeFlow: { model.cfdSettings.groundMode = .freeFlow }
                        )
                    }
                }
                .padding(.vertical, 4)
            }

            GroupBox("4 · Numerics") {
                Form {
                    LabeledContent {
                        TextField("Steps", value: $model.cfdSettings.endTimeOrIterations, format: .number.precision(.fractionLength(0)))
                            .labelsHidden()
                            .frame(maxWidth: 120)
                    } label: {
                        FieldInfoLabel(title: model.cfdSettings.solver.isTransient ? L("Time steps") : L("Iterations"), info: L("Number of solver steps; transient physical time steps are estimated from refined cell size and inlet speed."))
                    }
                    CFDStepRecommendationView(
                        steps: $model.cfdSettings.endTimeOrIterations,
                        settings: model.cfdSettings,
                        casePath: model.openFOAMCasePath
                    )
                    LabeledContent {
                        TextField("Write interval", value: $model.cfdSettings.writeInterval, format: .number.precision(.fractionLength(0)))
                            .labelsHidden()
                            .frame(maxWidth: 120)
                    } label: {
                        FieldInfoLabel(title: L("Write interval"), info: L("How often fields are written to disk during the solve (larger = fewer time folders)."))
                    }
                    if model.cfdSettings.solver.isTransient {
                        LabeledContent {
                            Picker("Flow start", selection: $model.cfdSettings.flowStartMode) {
                                ForEach(CFDFlowStartMode.allCases) { mode in
                                    Text(mode.title).tag(mode)
                                }
                            }
                            .labelsHidden()
                            .pickerStyle(.segmented)
                            .frame(maxWidth: 360)
                        } label: {
                            FieldInfoLabel(
                                title: L("Flow start"),
                                info: L("“Start at target speed” fills the domain with moving air: fastest way to averaged lift and drag. “Start from rest” begins with still air and ramps the inlet up over one flow-through, so the video shows the flow, wake and starting vortex building up. Takes a little longer to settle. Applies when the case is created.")
                            )
                        }
                        LabeledContent {
                            HStack {
                                TextField("Frames", value: $model.cfdSettings.animationFrameCount, format: .number)
                                    .labelsHidden()
                                    .frame(maxWidth: 80)
                                Text(model.cfdSettings.animationFrameCount > 0
                                     ? L("every \(SimulationSettings.animationFrameInterval(steps: model.cfdSettings.endTimeOrIterations, frames: model.cfdSettings.animationFrameCount)) time steps")
                                     : L("off"))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        } label: {
                            FieldInfoLabel(
                                title: L("Video frames"),
                                info: L("Number of vortex snapshots written during the solve for the time video in the Vortices tab. Only the vortex surface is stored (a few MB each), not the full flow field. 0 = off. Applies when the case is created.")
                            )
                        }
                    }
                    if expert {
                        Text("Schemes: upwind convection, Gauss linear gradients; GAMG for p. Edit system/fvSchemes in the case folder for other schemes.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .formStyle(.columns)
                .padding(.vertical, 4)
            }

            GroupBox("5 · Reference values") {
                VStack(alignment: .leading, spacing: 8) {
                    LabeledContent {
                        TextField("Characteristic length", value: Binding(
                            get: { model.cfdSettings.characteristicLengthMetres },
                            set: { model.setCharacteristicLengthManually($0) }
                        ), format: .number.precision(.fractionLength(4)))
                            .labelsHidden()
                            .frame(maxWidth: 120)
                    } label: {
                        FieldInfoLabel(title: L("Characteristic length [m]"), info: L("Reference length for Reynolds number, force coefficients, turbulence length scale, and local mesh-distance bands. For a wing, use chord (depth in the flow direction), not span. Automatic uses the bounding-box extent along flow; enter a manual value for rotated geometry or a different reference convention."))
                    }
                    HStack(spacing: 8) {
                        Text(model.cfdSettings.characteristicLengthSource == .automaticStreamwise
                             ? "Automatic: geometry extent along \(model.cfdSettings.flowDirection.rawValue)"
                             : "Manual reference length")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Button("Use flow-direction length", systemImage: "arrow.left.and.right") {
                            model.useAutomaticCharacteristicLength()
                        }
                        .disabled(model.geometryBoundingBox == nil)
                    }
                    Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                        GridRow {
                            FieldInfoLabel(
                                title: L("Reference area"),
                                info: L("Area that Cd and Cl are divided by. Frontal area (seen along the flow) is usual for cars and bodies; planform area (seen from above, span × chord) is usual for wings. Changing it re-scales loaded results without a new solve; forces in newton stay the same.")
                            )
                            HStack(spacing: 8) {
                                Picker("Reference area", selection: $model.cfdSettings.referenceAreaMode) {
                                    ForEach(CFDReferenceAreaMode.allCases) { mode in
                                        Text(mode.title).tag(mode)
                                    }
                                }
                                .labelsHidden()
                                .fixedSize()
                                if model.cfdSettings.referenceAreaMode == .custom {
                                    TextField(
                                        "m²",
                                        value: $model.cfdSettings.customReferenceAreaSquareMetres,
                                        format: .number.precision(.significantDigits(1...5))
                                    )
                                    .frame(width: 90)
                                    Text("m²").foregroundStyle(.secondary)
                                } else {
                                    Text(String(format: "%.4f m²", model.estimatedReferenceArea))
                                        .font(.body.monospaced())
                                }
                            }
                        }
                        GridRow {
                            Text("Velocity").foregroundStyle(.secondary)
                            Text(model.cfdSettings.velocityDescription).font(.body.monospaced())
                        }
                        GridRow {
                            Text("Reynolds").foregroundStyle(.secondary)
                            Text(String(format: "%.0f", model.cfdSettings.reynoldsNumber))
                        }
                    }
                    .onChange(of: model.cfdSettings.referenceAreaMode) { _, _ in
                        if model.forceCoefficients != nil { model.loadForceResults() }
                    }
                    .onChange(of: model.cfdSettings.customReferenceAreaSquareMetres) { _, _ in
                        if model.forceCoefficients != nil, model.cfdSettings.referenceAreaMode == .custom {
                            model.loadForceResults()
                        }
                    }
                }
                .padding(.vertical, 4)
            }

            CFDStepFooter(canContinue: !model.importedGeometryPath.isEmpty, hint: nil)
        }
        .disabled(model.importedGeometryPath.isEmpty))
    }

    private func basicDomainPage(model: WorkbenchModel) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("How much room should the flow have around the model?").font(.headline)
            CFDBasicChoice(title: L("Standard space"), detail: L("Automatic wind tunnel around the model"), symbol: "rectangle.dashed", selected: model.cfdSettings.domainSizing == .standard) {
                model.cfdSettings.domainSizing = .standard
            }
            Text("For exact domain dimensions, use Advanced mode.").font(.caption).foregroundStyle(.secondary)
        }
    }

    private func basicProblemPage(model: WorkbenchModel) -> some View {
        @Bindable var model = model
        return VStack(alignment: .leading, spacing: 18) {
            GroupBox("1 · Fluid & physics") {
                VStack(alignment: .leading, spacing: 10) {
                    CFDBasicChoice(title: L("Air"), detail: L("Flow around vehicles, wings or everyday objects"), symbol: "wind", selected: model.cfdSettings.fluid == .air) {
                        model.cfdSettings.selectFluid(.air)
                    }
                    CFDBasicChoice(title: L("Water"), detail: L("Flow around objects in water"), symbol: "drop", selected: model.cfdSettings.fluid == .water) {
                        model.cfdSettings.selectFluid(.water)
                    }
                    Text("Custom fluids and temperature are available in Advanced mode.").font(.caption).foregroundStyle(.secondary)
                }.padding(.vertical, 4)
            }
            GroupBox("2 · Flow") {
                VStack(alignment: .leading, spacing: 10) {
                    CFDBasicChoice(title: L("Steady flow"), detail: L("Average forces and flow field"), symbol: "arrow.right", selected: model.cfdSettings.solver == .simpleFoam) {
                        model.cfdSettings.solver = .simpleFoam
                    }
                    CFDBasicChoice(title: L("Changing flow"), detail: L("See how the flow develops over time"), symbol: "waveform.path", selected: model.cfdSettings.solver == .pimpleFoam) {
                        model.cfdSettings.solver = .pimpleFoam
                    }
                    Text("How fast should the flow be?").font(.headline)
                    CFDBasicChoice(title: L("Gentle flow"), detail: "10 m/s", symbol: "wind", selected: model.cfdSettings.inletVelocity == 10) {
                        model.cfdSettings.inletVelocity = 10
                    }
                    CFDBasicChoice(title: L("Normal flow"), detail: "30 m/s", symbol: "wind", selected: model.cfdSettings.inletVelocity == 30) {
                        model.cfdSettings.inletVelocity = 30
                    }
                    CFDBasicChoice(title: L("Fast flow"), detail: "50 m/s", symbol: "wind", selected: model.cfdSettings.inletVelocity == 50) {
                        model.cfdSettings.inletVelocity = 50
                    }
                    Text("The turbulence model is available in Advanced mode. Flow direction, floor and ground are set in the domain step.").font(.caption).foregroundStyle(.secondary)
                }.padding(.vertical, 4)
            }
            GroupBox("3 · Mesh") {
                let sizes = CFDBodyResolution.basicSizes(for: model.geometryBoundingBox, flowDirection: model.cfdSettings.flowDirection)
                VStack(alignment: .leading, spacing: 10) {
                    CFDBasicChoice(title: L("Quick mesh"), detail: L("Larger cells · faster first result"), symbol: "square.grid.2x2", selected: abs(model.cfdSettings.cellSizeMillimetres - sizes.quick) < 1e-6) {
                        model.cfdSettings.cellSizeMillimetres = sizes.quick
                    }
                    CFDBasicChoice(title: L("Detailed mesh"), detail: L("Smaller cells · more computation"), symbol: "square.grid.3x3", selected: abs(model.cfdSettings.cellSizeMillimetres - sizes.detailed) < 1e-6) {
                        model.cfdSettings.cellSizeMillimetres = sizes.detailed
                    }
                    cellSizeAdvice
                    if let estimate = model.meshCellEstimate { cellAmpel(estimate) }
                    CFDMeshTopologyBasicChoices(
                        topology: $model.cfdSettings.meshTopology,
                        groundMode: $model.cfdSettings.groundMode,
                        check: model.cfdMeshTopologyCheck,
                        layout: model.cfdMeshTopologyLayout
                    )
                }.padding(.vertical, 4)
            }
            CFDStepFooter(canContinue: !model.importedGeometryPath.isEmpty)
        }
        .disabled(model.importedGeometryPath.isEmpty)
    }

    private func sideBoundaryEditor(model: WorkbenchModel) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("The inlet and outlet stay prescribed; with a ground the floor face is a wall. Moving walls use tangential X/Y/Z velocity in m/s; the normal component is zero.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text("Symmetry plane: the face mirrors the flow (no flow through it, no shear along it) and is written as OpenFOAM symmetryPlane into the mesh and every field. It must be flat; the face is shown in indigo in the 3D view.")
                .font(.caption)
                .foregroundStyle(.secondary)
            if model.cfdSettings.appliesSymmetryPlane {
                HStack {
                    Text(CFDSymmetryPlane.patchName(flowDirection: model.cfdSettings.flowDirection, upDirection: model.cfdSettings.effectiveUpDirection)).frame(width: 52, alignment: .leading)
                    Text("Symmetry plane (half model)").foregroundStyle(.secondary)
                }
            }
            ForEach(expertSidePatches(for: model.cfdSettings), id: \.self) { patch in
                let boundary = model.cfdSettings.sideBoundaries[patch] ?? CFDSideBoundary()
                HStack {
                    Text(patch).frame(width: 52, alignment: .leading)
                    Text(roleTitle(patch, settings: model.cfdSettings))
                        .font(.caption).foregroundStyle(.secondary)
                        .frame(width: 70, alignment: .leading)
                    Picker(patch, selection: sideBoundaryBinding(model: model, patch: patch).kind) {
                        ForEach(CFDSideBoundaryKind.allCases, id: \.self) { kind in
                            Text(kind.title).tag(kind)
                        }
                    }
                    .labelsHidden()
                    if boundary.kind == .movingWall {
                        TextField("Ux", value: sideBoundaryBinding(model: model, patch: patch).velocityX, format: .number)
                            .disabled(patch.hasPrefix("x"))
                            .frame(width: 60)
                        TextField("Uy", value: sideBoundaryBinding(model: model, patch: patch).velocityY, format: .number)
                            .disabled(patch.hasPrefix("y"))
                            .frame(width: 60)
                        TextField("Uz", value: sideBoundaryBinding(model: model, patch: patch).velocityZ, format: .number)
                            .disabled(patch.hasPrefix("z"))
                            .frame(width: 60)
                    }
                }
            }
            ForEach(model.cfdSymmetryPlanarity, id: \.patch) { result in
                Label(result.message, systemImage: result.isPlanar ? "checkmark.circle" : "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(result.isPlanar ? Color.secondary : Color.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityIdentifier("cfd.symmetry.planarity")
        }
    }

    /// Floor, ceiling and the two sides (all parallel to the flow). Inlet,
    /// outlet, the ground wall and the half-model plane have no editor.
    private func expertSidePatches(for settings: CFDAnalysisSettings) -> [String] {
        settings.domainPatchRoles
            .filter { [.floor, .ceiling, .side].contains($0.role) }
            .map(\.patch)
    }

    private func roleTitle(_ patch: String, settings: CFDAnalysisSettings) -> String {
        settings.domainPatchRoles.first { $0.patch == patch }?.role.title ?? ""
    }

    // MARK: Flow direction, up direction and ground (external flow)

    /// First block of the domain step: the flow direction fixes inlet and
    /// outlet, the up direction floor, ceiling and sides. The geometry factors
    /// below are applied in that frame.
    private func flowOrientationBox(model: WorkbenchModel) -> some View {
        @Bindable var model = model
        let settings = model.cfdSettings
        return GroupBox("Flow direction and floor") {
            VStack(alignment: .leading, spacing: 10) {
                Text("Choose these first: the inlet lies behind the flow arrow, the outlet in front of its tip. Floor, ceiling and sides are always parallel to the flow; the floor lies below the body along the up direction.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                LabeledContent {
                    Picker("Flow direction", selection: Binding(
                        get: { model.cfdSettings.flowDirection },
                        set: { flow in
                            model.cfdSettings.setFlowDirection(flow)
                            model.updateAutomaticCharacteristicLength()
                        }
                    )) {
                        ForEach(CFDFlowDirection.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 320)
                    .accessibilityIdentifier("cfd.domain.flowDirection")
                } label: {
                    FieldInfoLabel(title: L("Flow direction"), info: L("Freestream / inlet direction in the wind-tunnel domain relative to the geometry axes."))
                }
                LabeledContent {
                    Picker("Up / floor", selection: Binding(
                        get: { model.cfdSettings.effectiveUpDirection },
                        set: { model.cfdSettings.upDirection = $0 }
                    )) {
                        ForEach(CFDUpDirection.options(for: settings.flowDirection)) { up in
                            Text(verbatim: up.floorTitle).tag(up)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 220)
                    .accessibilityIdentifier("cfd.domain.upDirection")
                } label: {
                    FieldInfoLabel(title: L("Up direction / floor"), info: L("Geometry axis that points up, away from the floor. The opposite domain face becomes the floor (the ground wall when a ground is selected), its counterpart the ceiling. Lift is measured along this direction. Change it when the CAD model is not Z-up, e.g. Y-up exports."))
                }
                LabeledContent {
                    Picker("Ground", selection: Binding(
                        get: { model.cfdSettings.groundMode },
                        set: { ground in
                            if ground == .movingGround, model.cfdSettings.groundMode != .movingGround {
                                model.cfdSettings.groundVelocity = model.cfdSettings.inletVelocity
                            }
                            model.cfdSettings.groundMode = ground
                            if ground != .freeFlow, model.cfdSettings.meshTopology == .cGrid {
                                model.cfdSettings.meshTopology = .hGrid
                            }
                        }
                    )) {
                        ForEach(CFDGroundMode.allCases) { Text(verbatim: $0.title).tag($0) }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 220)
                    .accessibilityIdentifier("cfd.domain.ground")
                } label: {
                    FieldInfoLabel(title: L("Ground"), info: L("Whether the domain floor is a wall (ground effect) or a slip / symmetry-style boundary."))
                }
                if settings.groundMode == .movingGround {
                    LabeledContent {
                        HStack(spacing: 8) {
                            TextField("Ground speed", value: $model.cfdSettings.groundVelocity, format: .number.precision(.fractionLength(2)))
                                .frame(width: 90)
                                .accessibilityIdentifier("cfd.domain.groundVelocity")
                            Text(verbatim: "m/s").foregroundStyle(.secondary)
                            Button("Match inflow") {
                                model.cfdSettings.groundVelocity = model.cfdSettings.inletVelocity
                            }
                            .disabled(abs(settings.groundVelocity - settings.inletVelocity) < 1e-9)
                        }
                    } label: {
                        FieldInfoLabel(title: L("Ground speed [m/s]"), info: L("Speed of the moving floor (rolling road) along the flow direction. Equal to the inflow velocity for a vehicle driving through still air; lower or zero for a wind over a stationary road."))
                    }
                }
                Text(verbatim: settings.domainPatchRoles.map { "\($0.patch): \($0.role.title)" }.joined(separator: " · "))
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("cfd.domain.patchRoles")
            }
            .padding(.vertical, 4)
        }
        .disabled(model.importedGeometryPath.isEmpty)
    }

    private func sideBoundaryBinding(model: WorkbenchModel, patch: String) -> Binding<CFDSideBoundary> {
        Binding(
            get: { model.cfdSettings.sideBoundaries[patch] ?? CFDSideBoundary() },
            set: { model.cfdSettings.sideBoundaries[patch] = $0 }
        )
    }

    private func domainSettingsBox(model: WorkbenchModel) -> some View {
        @Bindable var model = model
        return GroupBox("Computational domain") {
            VStack(alignment: .leading, spacing: 10) {
                Picker("Size by", selection: Binding(
                    get: { model.cfdSettings.domainSizing.mode },
                    set: { model.selectCFDDomainSizingMode($0) }
                )) {
                    ForEach(CFDDomainSizingMode.allCases) { mode in Text(mode.title).tag(mode) }
                }
                .pickerStyle(.segmented)

                if model.cfdSettings.domainSizing.mode == .factors {
                    Text("Multiples of the geometry extent, in the frame chosen above: upstream and downstream along the flow, side across it (the width), height along the up direction. With a ground the floor lies at the underside of the geometry.")
                        .font(.caption).foregroundStyle(.secondary)
                    HStack(spacing: 12) {
                        domainFactorField(L("Upstream"), value: $model.cfdSettings.domainSizing.upstreamFactor)
                        domainFactorField(L("Downstream"), value: $model.cfdSettings.domainSizing.downstreamFactor)
                        domainFactorField(L("Side (width)"), value: $model.cfdSettings.domainSizing.sideFactor)
                        if model.cfdSettings.groundMode != .freeFlow {
                            domainFactorField(L("Above ground"), value: $model.cfdSettings.domainSizing.groundTopFactor)
                        } else {
                            domainFactorField(L("Height (above / below)"), value: $model.cfdSettings.domainSizing.verticalFactor)
                        }
                    }
                } else {
                    Text("Set the six absolute limits in millimetres. The domain must contain the entire geometry.")
                        .font(.caption).foregroundStyle(.secondary)
                    HStack(spacing: 12) {
                        domainLimitField(L("X min"), \.minX, model: model)
                        domainLimitField(L("X max"), \.maxX, model: model)
                        domainLimitField(L("Y min"), \.minY, model: model)
                        domainLimitField(L("Y max"), \.maxY, model: model)
                        domainLimitField(L("Z min"), \.minZ, model: model)
                        domainLimitField(L("Z max"), \.maxZ, model: model)
                    }
                    Button("Use calculated limits", systemImage: "ruler") {
                        model.cfdSettings.domainSizing.manualBounds = nil
                        model.selectCFDDomainSizingMode(.manualBounds)
                    }
                }

                if let box = model.geometryBoundingBox,
                   let warning = model.cfdSettings.domainSizing.validationMessage(for: box) {
                    Text(warning).foregroundStyle(.orange)
                } else if let domain = model.currentComputationalDomain {
                    Text(String(format: L("Actual size: X %.1f × Y %.1f × Z %.1f mm"), domain.length, domain.width, domain.height))
                        .font(.caption.monospaced()).foregroundStyle(.secondary)
                }
                Divider()
                CFDSymmetryPlaneControl()
                Text("Create a new CFD case after changing the domain; the existing mesh keeps its previous limits.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)
        }
        .disabled(model.geometryBoundingBox == nil)
    }

    /// Steady runs: the iteration count as a minimum, continued until the
    /// forces have settled, with an upper limit.
    private func runUntilConvergedControls(model: WorkbenchModel) -> some View {
        @Bindable var model = model
        let limits = model.cfdSettings.iterationLimits
        return VStack(alignment: .leading, spacing: 6) {
            Toggle(isOn: $model.cfdSettings.runUntilConverged) {
                FieldInfoLabel(
                    title: L("Run until converged"),
                    info: L("The iteration count above becomes a minimum. After it the run continues until Cd and Cl have settled (within ±0.25 % over the last 100 iterations) and stops there, at most at the maximum. Off: the run ends at the set count, or earlier when the forces settle.")
                )
            }
            .accessibilityIdentifier("cfd.run.untilConverged")
            if model.cfdSettings.runUntilConverged {
                LabeledContent {
                    HStack(spacing: 8) {
                        TextField(
                            "Maximum iterations",
                            value: Binding(
                                get: { limits.maximum },
                                set: { model.cfdSettings.maximumIterations = max($0, model.cfdSettings.endTimeOrIterations) }
                            ),
                            format: .number.precision(.fractionLength(0))
                        )
                        .labelsHidden()
                        .frame(maxWidth: 120)
                        Button("Automatic") { model.cfdSettings.maximumIterations = 0 }
                            .disabled(model.cfdSettings.maximumIterations == 0)
                    }
                } label: {
                    Text("Maximum iterations")
                }
                Text(L("Runs at least \(Int(limits.minimum)) and at most \(Int(limits.maximum)) iterations; continued runs use the set count."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .disabled(model.isSimulationRunning)
    }

    private func vortexTimeSeries(model: WorkbenchModel) -> ResultsTimeSeries? {
        guard model.cfdPreviewMode == .vortices, !model.cfdVortexFrames.isEmpty else { return nil }
        let frames = model.cfdVortexFrames
        var series = ResultsTimeSeries(times: frames.map(\.time)) { index in
            OpenFOAMVortexPipeline.readFrame(frames[index])
        }
        series.inflow = model.openFOAMCasePath.isEmpty ? nil : CFDInflowHistory.fromCase(at: model.openFOAMCasePath)
        return series
    }

    private func domainFactorField(_ title: String, value: Binding<Double>) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            TextField(title, value: value, format: .number.precision(.fractionLength(2)))
                .frame(width: 100)
        }
    }

    private func domainLimitField(
        _ title: String, _ keyPath: WritableKeyPath<ComputationalDomain, Double>, model: WorkbenchModel
    ) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            TextField(title, value: Binding(
                get: { model.cfdSettings.domainSizing.manualBounds?[keyPath: keyPath] ?? 0 },
                set: { value in
                    guard var bounds = model.cfdSettings.domainSizing.manualBounds else { return }
                    bounds[keyPath: keyPath] = value
                    model.cfdSettings.domainSizing.manualBounds = bounds
                }
            ), format: .number.precision(.fractionLength(1)))
            .frame(width: 92)
        }
    }

    private func meshPage(model: WorkbenchModel) -> some View {
        @Bindable var model = model
        return VStack(alignment: .leading, spacing: 16) {
            GroupBox("Mesh") {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Cell size defines the level-0 background across the wind tunnel. Meshing then statically refines around the body with snappyHexMesh (surface levels 2–4, compact distance bands, 5 prism layers). It does not adapt cells while the solver runs. Pipeline: blockMesh → surfaceFeatures → snappyHexMesh → checkMesh.")
                        .foregroundStyle(.secondary)
                    if model.cfdSettings.caseKind != .internalFlow {
                        CFDMeshTopologyPickerView(
                            topology: $model.cfdSettings.meshTopology,
                            groundMode: model.cfdSettings.groundMode,
                            check: model.cfdMeshTopologyCheck,
                            layout: model.cfdMeshTopologyLayout,
                            onSelectGroundFreeFlow: { model.cfdSettings.groundMode = .freeFlow }
                        )
                    }

                    if model.cfdSettings.caseKind == .externalFlow || model.cfdSettings.caseKind == .internalFlow, !model.importedGeometryPath.isEmpty {
                        DisclosureGroup(model.cfdSettings.refinementBoxes.isEmpty
                                        ? L("Local refinement and thin parts")
                                        : L("Local refinement and thin parts (\(model.cfdSettings.refinementBoxes.count))")) {
                            CFDRefinementEditor().padding(.top, 6)
                        }
                        .accessibilityIdentifier("cfd.refinement.group")
                        DisclosureGroup(L("Boundary layers")) {
                            CFDWallLayerEditor().padding(.top, 6)
                        }
                        .accessibilityIdentifier("cfd.layers.group")
                    }

                    if let estimate = model.meshCellEstimate {
                        cellAmpel(estimate)
                    } else {
                        Text("Import geometry and set cell size on the Setup page to see the mesh budget.")
                            .foregroundStyle(.secondary)
                    }

                    LabeledContent("Case path", value: model.openFOAMCasePath.isEmpty ? "—" : model.openFOAMCasePath)
                    if !model.isComputeBusy {
                        LabeledContent("Status", value: model.meshStatusText)
                    }
                    if model.openFOAMCasePath.isEmpty {
                        HStack {
                            Text("No case yet. Review the setup and create it on the Case page.")
                                .foregroundStyle(.orange)
                            Button("Open Case page") { model.cfdStep = .caseFolder }
                        }
                    }

                    if model.isComputeBusy {
                        VStack(alignment: .leading, spacing: 6) {
                            ProgressView(value: min(max(model.computeProgress, 0.01), 1.0)) {
                                Text(model.computeDetail.isEmpty ? L("Working…") : model.computeDetail)
                            }
                            Text(String(format: "%.0f%%", min(max(model.computeProgress, 0), 1) * 100))
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                        }
                    }

                    HStack {
                        Button("Generate mesh", systemImage: "square.grid.3x3") {
                            Task { await model.runOpenFOAMMesh() }
                        }
                        .disabled(model.isComputeBusy || model.openFOAMCasePath.isEmpty)
                        .keyboardShortcut(.defaultAction)

                        Button("Check cell quality", systemImage: "checkmark.shield") {
                            Task { await model.checkCFDMeshQuality() }
                        }
                        .disabled(model.isComputeBusy || model.isSimulationRunning || model.openFOAMCasePath.isEmpty)
                        .help(L("Marks skewed, non-orthogonal, squeezed and abruptly shrinking cells on the body. Stricter than checkMesh: such cells make transient solves diverge even when checkMesh reports “Mesh OK”."))
                    }

                    if model.cfdExternalHasMesh {
                        Label("The selected mesh section is shown in the preview above.", systemImage: "arrow.up.square")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    if let report = model.cfdMeshQualityReport {
                        Label(report.summary, systemImage: report.isClean ? "checkmark.circle" : "exclamationmark.triangle")
                            .font(.caption)
                            .foregroundStyle(report.isClean ? Color.green : Color.orange)
                    }
                    if let preview = model.cfdMeshQualityPreview {
                        ResultsPreviewView(
                            mesh: preview,
                            deformationScale: .constant(0),
                            showDeformationSlider: false,
                            exportBaseName: "cfd-mesh-quality-\(URL(fileURLWithPath: model.openFOAMCasePath).lastPathComponent)",
                            exportDirectoryURL: model.cfdExportsDirectoryURL,
                            backgroundStyle: .adaptive,
                            showExtremaLabels: false,
                            flowDirection: model.cfdSettings.flowDirection,
                            upDirection: model.cfdSettings.effectiveUpDirection
                        )
                        .frame(height: 320)
                    }

                    Divider().padding(.top, 4)
                    CFDStepFooter(canContinue: !model.openFOAMCasePath.isEmpty)
                }
                .padding(.vertical, 4)
            }
        }
    }

    private func runPage(model: WorkbenchModel) -> some View {
        @Bindable var model = model

        return VStack(alignment: .leading, spacing: 16) {
            GroupBox("Run") {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Starts \(model.cfdSettings.solver.rawValue) in the VM. Progress comes from the case log on the shared mount; Cancel uses a PID file.")
                        .foregroundStyle(.secondary)

                    LabeledContent("Solver", value: model.cfdSettings.solver.rawValue)
                    LabeledContent(model.cfdSettings.solver.isTransient ? L("Time steps") : L("Iterations")) {
                        TextField(
                            "Iterations",
                            value: $model.cfdSettings.endTimeOrIterations,
                            format: .number.precision(.fractionLength(0))
                        )
                        .labelsHidden()
                        .frame(maxWidth: 120)
                        .disabled(model.isSimulationRunning)
                    }
                    CFDStepRecommendationView(
                        steps: $model.cfdSettings.endTimeOrIterations,
                        settings: model.cfdSettings,
                        casePath: model.openFOAMCasePath
                    )
                    .disabled(model.isSimulationRunning)
                    if model.cfdSettings.solver == .simpleFoam {
                        runUntilConvergedControls(model: model)
                    }
                    LabeledContent("Write interval") {
                        TextField(
                            "Write interval",
                            value: $model.cfdSettings.writeInterval,
                            format: .number.precision(.fractionLength(0))
                        )
                        .labelsHidden()
                        .frame(maxWidth: 120)
                        .disabled(model.isSimulationRunning)
                    }
                    Text(model.cfdSettings.solver.isTransient
                         ? L("Time steps = number of physical time steps the transient solver advances. Write interval = how often fields are written to disk.")
                         : L("Iterations = simpleFoam endTime (outer loops). Write interval = how often fields are written to disk."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if model.cfdSettings.endTimeOrIterations < 100 {
                        Label("\(Int(model.cfdSettings.endTimeOrIterations)) iterations are a smoke test. Run at least 100, then judge lift and drag only after the coefficient history has settled.", systemImage: "exclamationmark.triangle")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                    LabeledContent("Case", value: model.openFOAMCasePath.isEmpty ? "—" : URL(fileURLWithPath: model.openFOAMCasePath).lastPathComponent)
                    LabeledContent("Compute VM", value: model.computeSettings.vmName)
                    if let metrics = model.vmRuntimeMetrics {
                        LabeledContent(
                            "Parallel solver",
                            value: L("Automatic · \(OpenFOAMSolverPipeline.recommendedParallelRanks(availableCores: metrics.coreCount)) of \(metrics.coreCount) VM cores")
                        )
                    } else {
                        LabeledContent("Parallel solver", value: L("Automatic · up to 12 VM cores"))
                    }

                    if model.isSimulationRunning || (model.isComputeBusy && model.cfdStep == .run) {
                        VStack(alignment: .leading, spacing: 6) {
                            ProgressView(value: min(max(model.computeProgress, 0.01), 1.0)) {
                                Text(model.computeDetail.isEmpty ? L("Running…") : model.computeDetail)
                            }
                            Text(String(format: "%.0f%%", min(max(model.computeProgress, 0), 1) * 100))
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                        }
                    }

                    Text(model.estimateText(fem: false))
                        .font(.caption).foregroundStyle(.secondary)
                    LatestRunVerdict(model: model, moduleID: "cfd.openfoam")
                    HStack {
                        Button("Start solver", systemImage: "play.fill") {
                            Task { await model.runOpenFOAMSolver() }
                        }
                        .disabled(model.openFOAMCasePath.isEmpty || model.isSimulationRunning || model.isComputeBusy)
                        .keyboardShortcut(.defaultAction)

                        let resumeTime = model.isSimulationRunning || model.openFOAMCasePath.isEmpty
                            ? nil : OpenFOAMSolverPipeline.latestResultTime(casePath: model.openFOAMCasePath)
                        Button(L("Continue (+\(Int(model.cfdSettings.endTimeOrIterations)))")) {
                            Task { await model.runOpenFOAMSolver(continuing: true) }
                        }
                        .disabled(resumeTime == nil || model.isComputeBusy)
                        .help(resumeTime.map { L("Continues from t = \(String(format: "%.4g", $0)) with the step count above; forces and history continue too.") }
                              ?? L("Available once the case has written a time step."))

                        Button("Cancel") {
                            Task { await model.cancelOpenFOAMSolver() }
                        }
                        .disabled(!model.isSimulationRunning && !model.isComputeBusy)

                        Button("Load forceCoeffs", systemImage: "arrow.down.doc") {
                            model.loadForceResults()
                        }
                        .disabled(model.openFOAMCasePath.isEmpty || model.isSimulationRunning)
                    }

                    if !model.openFOAMCasePath.isEmpty {
                        Divider()
                        SolverRunMonitorView(
                            casePath: model.openFOAMCasePath,
                            solvers: [model.cfdSettings.solver.rawValue, "foamRun"],
                            isTransient: model.cfdSettings.solver.isTransient,
                            isRunning: model.isSimulationRunning,
                            fluidDensity: model.cfdSettings.fluidDensity,
                            courantLimit: model.cfdSettings.solver == .pimpleFoam ? 5 : (model.cfdSettings.solver.isTransient ? 1 : nil)
                        )
                    }

                    if let duct = model.cfdInternalFlowResult {
                        Divider()
                        CFDInternalFlowResultView(result: duct)
                        CFDFanCurveView(result: duct)
                        CFDWallAndZoneResultsView()
                        Divider()
                        CFDHeatTransferView(casePath: model.openFOAMCasePath)
                    } else if let forces = model.forceCoefficients {
                        Divider()
                        Label(
                            forces.assessment.message,
                            systemImage: forces.assessment.isReliable ? "checkmark.circle" : "exclamationmark.triangle"
                        )
                        .font(.caption)
                        .foregroundStyle(forces.assessment.isReliable ? Color.green : Color.orange)
                        if !forces.assessment.isReliable {
                            Text("Do not interpret the sign of lift as validated upforce/downforce until Cd and Cl settle. Negative drag is a strong warning of an unreliable flow solution or direction/setup issue.")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                            if forces.isTimeAveraged {
                                GridRow {
                                    Text("Time-averaged values").foregroundStyle(.secondary)
                                    Text(String(format: L("from t = %.4g s"), forces.averagingStartTime ?? 0))
                                        .font(.caption.monospaced())
                                        .foregroundStyle(.secondary)
                                }
                            }
                            GridRow {
                                Text("Reference area").foregroundStyle(.secondary)
                                Text(String(format: "%@ · %.4f m²", model.cfdSettings.referenceAreaMode.title, forces.referenceArea))
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                            GridRow {
                                Text("Cd").foregroundStyle(.secondary)
                                Text(String(format: "%.5f", forces.cd)).font(.body.monospaced())
                            }
                            GridRow {
                                Text("Cl").foregroundStyle(.secondary)
                                Text(String(format: "%.5f", forces.cl)).font(.body.monospaced())
                            }
                            if model.cfdSettings.evaluationBlend.isEnabled {
                                ForEach(CFDEvaluationQuantity.allCases) { quantity in
                                    CFDEvaluationBlendSummaryRow(
                                        quantity: quantity,
                                        result: forces,
                                        settings: model.cfdSettings.evaluationBlend
                                    )
                                }
                            }
                            GridRow {
                                Text("Drag \(forces.dragDirection ?? "")").foregroundStyle(.secondary)
                                Text(String(format: "%.4f N", forces.dragForce)).font(.body.monospaced())
                            }
                            GridRow {
                                Text("Lift \(forces.liftDirection ?? "")").foregroundStyle(.secondary)
                                Text(String(format: "%.4f N", forces.liftForce)).font(.body.monospaced())
                            }
                            CFDWallAndZoneResultsView()
                            ForEach(model.cfdShaftTorques) { shaft in
                                GridRow {
                                    Text("\(shaft.name) · \(CFDStudy.format(shaft.rpm)) rpm").foregroundStyle(.secondary)
                                    Text(String(format: L("M = %.4g N·m · P = %.4g W"), shaft.torque, shaft.power))
                                        .font(.body.monospaced())
                                        .help(L("Torque of the fluid on the part about its axis (negative = braking) and the power the drive must supply against the fluid."))
                                }
                            }
                        }
                        Divider()
                        CFDPartForcesView(casePath: model.openFOAMCasePath, forces: forces)
                        Divider()
                        CFDHeatTransferView(casePath: model.openFOAMCasePath)
                        Divider()
                        ForceHistoryChartView(result: forces)
                        CFDEvaluationBlendView(result: forces, settings: $model.cfdSettings.evaluationBlend)
                        Divider()
                        DisclosureGroup(L("Pressure distribution (Cp section)")) {
                            if let mesh = model.cfdPressureSectionMesh {
                                CFDPressureSectionView(mesh: mesh, flowDirection: model.cfdSettings.flowDirection, upDirection: model.cfdSettings.effectiveUpDirection)
                            } else {
                                Button("Load Cp section", systemImage: "chart.xyaxis.line") {
                                    Task { await model.loadCFDPressureSection() }
                                }
                            }
                        }
                    }

                    if model.forceCoefficients != nil {
                        Button("Open in Results", systemImage: "square.split.2x1") { model.showInResults(casePath: model.openFOAMCasePath) }
                            .help(L("Sections, iso-surfaces, probes and comparisons with other cases."))
                    }
                    Text(model.forceStatusText)
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Divider().padding(.top, 4)
                    CFDStepFooter(canContinue: !model.openFOAMCasePath.isEmpty)
                }
                .padding(.vertical, 4)
            }

            GroupBox("Refine where the flow needs it") {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Splits cells where the velocity changes strongly across one cell (wakes, shear layers, vortex cores) and maps the solution onto the finer mesh. Then continue the run. Boundary-layer cells stay as they are.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Picker("Sensitivity", selection: $model.cfdRefinementSensitivity) {
                        ForEach(CFDRefinementSensitivity.allCases) { Text($0.title).tag($0) }
                    }
                    .onChange(of: model.cfdRefinementSensitivity) { _, _ in model.cfdRefinementPlan = nil }
                    LabeledContent("Cell limit") {
                        TextField("Cell limit", value: $model.cfdRefinementCellLimit, format: .number)
                            .labelsHidden()
                            .frame(maxWidth: 120)
                    }
                    if let plan = model.cfdRefinementPlan {
                        Label(plan.summary, systemImage: plan.estimatedCells > model.cfdRefinementCellLimit ? "exclamationmark.triangle" : "scope")
                            .font(.caption)
                            .foregroundStyle(plan.estimatedCells > model.cfdRefinementCellLimit ? Color.orange : Color.primary)
                    }
                    HStack {
                        Button("Find under-resolved cells", systemImage: "scope") {
                            Task { await model.analyzeCFDRefinement() }
                        }
                        .disabled(model.isComputeBusy || model.isSimulationRunning
                                  || OpenFOAMMeshAdaptation.latestTimeDirectory(casePath: model.openFOAMCasePath) == nil)
                        Button("Refine mesh", systemImage: "square.grid.4x3.fill") {
                            Task { await model.refineCFDMesh() }
                        }
                        .disabled(model.isComputeBusy || model.cfdRefinementPlan.map { $0.markedCells == 0 || $0.estimatedCells > model.cfdRefinementCellLimit } ?? true)
                    }
                }
                .padding(.vertical, 4)
            }

            GroupBox("Studies & queue") {
                CFDStudyView()
                    .padding(.vertical, 4)
            }
        }
    }

    private func exportPage(model: WorkbenchModel) -> some View {
        @Bindable var model = model

        return VStack(alignment: .leading, spacing: 16) {
            if !model.openFOAMCasePath.isEmpty {
                ComputeTimingSummaryView(casePath: model.openFOAMCasePath)
            }
            OutdatedResultNotes(notes: OutdatedResultCheck.cfdNotes(
                casePath: model.openFOAMCasePath, box: model.geometryBoundingBox,
                flowDirection: model.cfdSettings.flowDirection,
                automaticTunnel: model.cfdSettings.caseKind == .externalFlow && model.cfdSettings.domainSizing.mode != .manualBounds))
            GroupBox("Results case") {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Choose any OpenFOAM case on the shared mount to inspect existing results. This does not rerun the solver.")
                        .foregroundStyle(.secondary)
                    HStack {
                        Picker(
                            "Case",
                            selection: Binding(
                                get: { model.openFOAMCasePath },
                                set: { model.selectOpenFOAMResultsCase($0) }
                            )
                        ) {
                            if model.openFOAMCasePath.isEmpty {
                                Text("Select a case…").tag("")
                            }
                            ForEach(model.availableOpenFOAMCases) { choice in
                                Text(choice.name).tag(choice.path)
                            }
                        }
                        .disabled(model.isComputeBusy || model.isSimulationRunning)

                        Button {
                            model.refreshAvailableOpenFOAMCases()
                        } label: {
                            Image(systemName: "arrow.clockwise")
                                .accessibilityLabel(L("Refresh cases"))
                        }
                        .help("Refresh cases")
                        .disabled(model.isComputeBusy || model.isSimulationRunning)
                    }
                }
                .padding(.vertical, 4)
            }

            if let warning = model.resultInputWarning(moduleID: "cfd.openfoam") {
                Label(warning, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }

            if !model.openFOAMCasePath.isEmpty {
                GroupBox {
                    CFDResultChartsView(
                        casePath: model.openFOAMCasePath,
                        solvers: [model.cfdSettings.solver.rawValue, "foamRun"],
                        isTransient: model.cfdSettings.solver.isTransient,
                        expectsForces: true,
                        forceResult: model.forceCoefficients,
                        exportDirectory: model.cfdExportsDirectoryURL
                    )
                    .padding(.vertical, 4)

                    if let forces = model.forceCoefficients {
                        CFDEvaluationBlendView(result: forces, settings: $model.cfdSettings.evaluationBlend)
                    }

                    DisclosureGroup(L("Pressure distribution (Cp section)")) {
                        if let mesh = model.cfdPressureSectionMesh {
                            CFDPressureSectionView(mesh: mesh, flowDirection: model.cfdSettings.flowDirection, upDirection: model.cfdSettings.effectiveUpDirection)
                        } else if let surface = model.cfdSurfaceMesh, model.cfdColorQuantity == .pressure {
                            CFDPressureSectionView(mesh: surface, flowDirection: model.cfdSettings.flowDirection, upDirection: model.cfdSettings.effectiveUpDirection)
                        } else {
                            Button(L("Load Cp section"), systemImage: "chart.xyaxis.line") {
                                Task { await model.loadCFDPressureSection() }
                            }
                            .disabled(model.isComputeBusy || model.isSimulationRunning)
                            Text(L("Cp along a span cut of the body surface. Requires a pressure-coloured surface export."))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                } label: {
                    Text(L("Result charts"))
                }
            }

            GroupBox("In-app results viewer") {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Tabs keep Surface, Streamlines, Midplane, and Vortices cached — switching does not recompute. Rebuild only when you want a fresh solve/export.")
                        .foregroundStyle(.secondary)

                    if model.cfdSettings.solver.isTransient {
                        Label("Transient solve: the 3D view shows a snapshot of the last written time step, not an average. Use the force charts above for averaged lift and drag.", systemImage: "clock")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    if !model.isComputeBusy || model.cfdStep != .export {
                        Text(model.cfdPreviewStatusText)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Toggle("White report background", isOn: $model.cfdReportWhiteBackground)
                        .fieldInfo(L("Switches the 3D results preview to a white background for screenshots / reports."))
                    Toggle("Min / max labels", isOn: $model.showFieldExtremaLabels)
                        .fieldInfo(L("Shows billboard labels at the minimum and maximum field samples (surface, streamlines, or midplane)."))

                    if model.cfdPreviewMode == .surface {
                        Picker("Color by", selection: $model.cfdColorQuantity) {
                            Text(ResultsColorQuantity.pressure.title).tag(ResultsColorQuantity.pressure)
                            Text(ResultsColorQuantity.velocityMagnitude.title).tag(ResultsColorQuantity.velocityMagnitude)
                        }
                        .pickerStyle(.segmented)
                        .onChange(of: model.cfdColorQuantity) { _, _ in
                            model.refreshCFDSurfaceMeshQuantity()
                        }
                        if model.cfdColorQuantity == .pressure {
                            Text("Cp colors use a robust 95% range; min/max labels still show the full extrema.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    if model.cfdPreviewMode == .vortices {
                        Text("Vortex tubes show where the air swirls (Q-criterion): wingtip vortices, separation behind edges, and the wake. Color = flow speed on the tube. “Fine” shows weak swirls too, “Coarse” only the strongest. For transient solves this is the last written moment.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Picker("Vortex threshold", selection: Binding(
                            get: { model.cfdVortexThreshold },
                            set: { model.setVortexThreshold($0) }
                        )) {
                            ForEach(CFDVortexThreshold.allCases) { threshold in
                                Text(threshold.title).tag(threshold)
                            }
                        }
                        .pickerStyle(.segmented)
                        .disabled(model.isComputeBusy || model.isSimulationRunning)
                        if model.hasCFDPreviewCache(.vortices), model.cfdVortexFrames.isEmpty {
                            Text("No vortex frames over time in this case. For a time video, run a transient solve (pimpleFoam) with “Video frames” above 0.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else if !model.cfdVortexFrames.isEmpty {
                            Text("Drag the time slider under the view to step through \(model.cfdVortexFrames.count) frames; “Export time video” renders them from the current camera. Frame surfaces use the medium threshold.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    if model.cfdPreviewMode == .streamlines, model.hasCFDPreviewCache(.streamlines) {
                        Text(model.cfdStreamlineSeedMode.help)
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        Picker("Seed mode", selection: Binding(
                            get: { model.cfdStreamlineSeedMode },
                            set: { model.setStreamlineSeedMode($0) }
                        )) {
                            ForEach(CFDStreamlineSeedMode.allCases) { mode in
                                Text(mode.title).tag(mode)
                            }
                        }
                        .pickerStyle(.segmented)

                        VStack(alignment: .leading, spacing: 6) {
                            Text("Sideways (across flow)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            HStack(spacing: 10) {
                                Button {
                                    model.nudgeStreamlineRake(by: -0.05)
                                } label: {
                                    Image(systemName: "chevron.left")
                                        .accessibilityLabel(L("Shift seed laterally (−)"))
                                }
                                .help("Shift seed laterally (−)")

                                Slider(
                                    value: Binding(
                                        get: { model.cfdStreamlineRakeShift },
                                        set: { model.setStreamlineRakeShift($0) }
                                    ),
                                    in: -1.0...1.0
                                )

                                Button {
                                    model.nudgeStreamlineRake(by: 0.05)
                                } label: {
                                    Image(systemName: "chevron.right")
                                        .accessibilityLabel(L("Shift seed laterally (+)"))
                                }
                                .help("Shift seed laterally (+)")

                                Text(String(format: "%+.2f", model.cfdStreamlineRakeShift))
                                    .font(.caption.monospaced())
                                    .frame(width: 48, alignment: .trailing)

                                if model.cfdStreamlineRakeBusy {
                                    ProgressView()
                                        .controlSize(.small)
                                }
                            }
                        }

                        if model.cfdStreamlineSeedMode == .probe {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("Probe radius")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                HStack(spacing: 10) {
                                    Slider(
                                        value: Binding(
                                            get: { model.cfdProbeRadiusFraction },
                                            set: { model.setProbeRadiusFraction($0) }
                                        ),
                                        in: 0.03...0.45
                                    )
                                    Text(String(format: "%.0f%%", model.cfdProbeRadiusFraction * 100))
                                        .font(.caption.monospaced())
                                        .frame(width: 40, alignment: .trailing)
                                }

                                Text("Probe density")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                HStack(spacing: 10) {
                                    Slider(
                                        value: Binding(
                                            get: { model.cfdProbeDensity },
                                            set: { model.setProbeDensity($0) }
                                        ),
                                        in: 0...1
                                    )
                                    Text(String(format: "%.0f%%", model.cfdProbeDensity * 100))
                                        .font(.caption.monospaced())
                                        .frame(width: 40, alignment: .trailing)
                                }
                            }
                        }
                    }

                    if model.isComputeBusy && model.cfdStep == .export {
                        VStack(alignment: .leading, spacing: 6) {
                            ProgressView(value: min(max(model.computeProgress, 0.01), 1)) {
                                Text(model.computeDetail.isEmpty ? L("Working…") : model.computeDetail)
                            }
                            Text(ComputeProgressETA.percentLabel(model.computeProgress))
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                        }
                    }

                    // Folder-style tabs attached to the viewer pane.
                    VStack(alignment: .leading, spacing: 0) {
                        HStack(spacing: 2) {
                            ForEach(CFDPreviewMode.allCases) { mode in
                                let selected = model.cfdPreviewMode == mode
                                let cached = model.hasCFDPreviewCache(mode)
                                Button {
                                    model.selectCFDPreviewMode(mode)
                                } label: {
                                    HStack(spacing: 6) {
                                        Text(mode.title)
                                            .fontWeight(selected ? .semibold : .regular)
                                        if cached {
                                            Circle()
                                                .fill(Color.accentColor.opacity(0.85))
                                                .frame(width: 6, height: 6)
                                        }
                                    }
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 8)
                                    .background(
                                        UnevenRoundedRectangle(
                                            topLeadingRadius: 8,
                                            bottomLeadingRadius: 0,
                                            bottomTrailingRadius: 0,
                                            topTrailingRadius: 8,
                                            style: .continuous
                                        )
                                        .fill(selected ? Color(nsColor: .controlBackgroundColor) : Color.secondary.opacity(0.12))
                                    )
                                    .overlay(alignment: .bottom) {
                                        if selected {
                                            Rectangle()
                                                .fill(Color(nsColor: .controlBackgroundColor))
                                                .frame(height: 2)
                                                .offset(y: 1)
                                        }
                                    }
                                }
                                .buttonStyle(.plain)
                                .disabled(model.openFOAMCasePath.isEmpty || model.isComputeBusy || model.isSimulationRunning)
                                .help(cached
                                      ? "Show cached \(mode.title.lowercased()) preview"
                                      : "Prepare \(mode.title.lowercased()) preview")
                            }

                            Spacer(minLength: 8)

                            Button(model.hasCFDPreviewCache(model.cfdPreviewMode) ? "Rebuild" : "Prepare") {
                                model.selectCFDPreviewMode(model.cfdPreviewMode, rebuild: true)
                            }
                            .disabled(model.openFOAMCasePath.isEmpty || model.isComputeBusy || model.isSimulationRunning)
                            .help("Force a fresh compute for the active tab.")
                        }
                        .padding(.horizontal, 2)

                        HStack(alignment: .center, spacing: 10) {
                            Group {
                                if let mesh = model.cfdSurfaceMesh, !mesh.vertices.isEmpty {
                                    ResultsPreviewView(
                                        mesh: mesh,
                                        deformationScale: .constant(0),
                                        showDeformationSlider: false,
                                        exportBaseName: "cfd-\(URL(fileURLWithPath: model.openFOAMCasePath).lastPathComponent)",
                                        exportDirectoryURL: model.cfdExportsDirectoryURL,
                                        backgroundStyle: model.cfdReportWhiteBackground ? .reportWhite : .adaptive,
                                        showExtremaLabels: model.showFieldExtremaLabels,
                                        flowDirection: model.cfdSettings.flowDirection,
                                        upDirection: model.cfdSettings.effectiveUpDirection,
                                        showMidplane: { model.selectCFDPreviewMode(.midplane) },
                                        midplaneFaceOn: model.cfdPreviewMode == .midplane,
                                        timeSeries: vortexTimeSeries(model: model)
                                    )
                                    .id(model.cfdPreviewMode)
                                } else {
                                    ContentUnavailableView(
                                        "No preview yet",
                                        systemImage: "square.3.layers.3d",
                                        description: Text("Choose a tab above — cached panes switch instantly; the first open prepares the view.")
                                    )
                                }
                            }
                            .frame(minHeight: 340)
                            .frame(maxWidth: .infinity)
                            .padding(10)
                            .background(Color(nsColor: .controlBackgroundColor))
                            .clipShape(
                                UnevenRoundedRectangle(
                                    topLeadingRadius: 0,
                                    bottomLeadingRadius: 10,
                                    bottomTrailingRadius: 10,
                                    topTrailingRadius: 10,
                                    style: .continuous
                                )
                            )
                            .overlay(
                                UnevenRoundedRectangle(
                                    topLeadingRadius: 0,
                                    bottomLeadingRadius: 10,
                                    bottomTrailingRadius: 10,
                                    topTrailingRadius: 10,
                                    style: .continuous
                                )
                                .strokeBorder(Color.secondary.opacity(0.22), lineWidth: 1)
                            )

                            if model.cfdPreviewMode == .streamlines,
                               model.cfdSurfaceMesh?.streamlines != nil,
                               model.cfdStreamlineSeedMode == .probe {
                                VStack(spacing: 8) {
                                    Text("Vert")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                    Button {
                                        model.nudgeStreamlineVertical(by: 0.05)
                                    } label: {
                                        Image(systemName: "chevron.up")
                                            .accessibilityLabel(L("Shift probe up"))
                                    }
                                    .help("Shift probe up")

                                    Slider(
                                        value: Binding(
                                            get: { model.cfdStreamlineVerticalShift },
                                            set: { model.setStreamlineVerticalShift($0) }
                                        ),
                                        in: -1.0...1.0
                                    )
                                    .frame(width: 140, height: 24)
                                    .rotationEffect(.degrees(-90))
                                    .frame(width: 28, height: 140)

                                    Button {
                                        model.nudgeStreamlineVertical(by: -0.05)
                                    } label: {
                                        Image(systemName: "chevron.down")
                                            .accessibilityLabel(L("Shift probe down"))
                                    }
                                    .help("Shift probe down")

                                    Text(String(format: "%+.2f", model.cfdStreamlineVerticalShift))
                                        .font(.caption2.monospaced())
                                }
                                .frame(width: 44)
                                .help("Moves the probe seed disk up/down on the upstream plane.")
                            }
                        }
                    }
                }
                .padding(.vertical, 4)
            }

            GroupBox("View & Export") {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Open the case in ParaView, reveal it in Finder, or export force coefficients as CSV.")
                        .foregroundStyle(.secondary)

                    LabeledContent("Case path", value: model.openFOAMCasePath.isEmpty ? "—" : model.openFOAMCasePath)
                    LabeledContent("Status", value: model.exportStatusText)

                    if model.openFOAMCasePath.isEmpty {
                        Button("Reconnect existing case…", systemImage: "link") {
                            model.restoreSolverSessionState()
                        }
                        .disabled(model.computeSettings.macPath.isEmpty)
                    }

                    HStack {
                        Button("Open in ParaView", systemImage: "arrow.up.forward.app") {
                            model.openCaseInParaView()
                        }
                        .disabled(model.openFOAMCasePath.isEmpty)

                        Button("Show in Finder", systemImage: "folder") {
                            model.openCaseInFinder()
                        }
                        .disabled(model.openFOAMCasePath.isEmpty)

                        Button("Export forces CSV…", systemImage: "square.and.arrow.up") {
                            model.exportForceCSV()
                        }
                        .disabled(model.openFOAMCasePath.isEmpty)
                    }

                    if let forces = model.forceCoefficients {
                        Text(String(format: L("Last loaded: Cd=%.5f · Cl=%.5f · %@"), forces.cd, forces.cl, forces.isTimeAveraged ? (forces.assessment.isReliable ? L("time-averaged") : L("time-averaged, preliminary")) : (forces.assessment.isReliable ? L("steady") : L("preliminary"))))
                            .font(.caption.monospaced())
                            .foregroundStyle(forces.assessment.isReliable ? Color.secondary : Color.orange)
                    } else {
                        Button("Load forceCoeffs first", systemImage: "arrow.down.doc") {
                            model.loadForceResults()
                        }
                        .disabled(model.openFOAMCasePath.isEmpty)
                    }

                    Divider().padding(.top, 4)
                    CFDStepFooter()
                }
                .padding(.vertical, 4)
            }
        }
        .onAppear {
            model.refreshAvailableOpenFOAMCases()
            if model.cfdSurfaceMesh == nil, !model.openFOAMCasePath.isEmpty {
                model.loadCFDSurfacePreview()
            }
        }
    }

    @ViewBuilder
    private var cellSizeAdvice: some View {
        if let size = model.cfdFinerCellSizeNeeded {
            HStack {
                Label(L("Too coarse for the shape of this body"), systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                Button(String(format: L("Set cell size to %.3g mm"), size)) { model.cfdSettings.cellSizeMillimetres = size }
            }
        }
    }

    private func cellAmpel(_ estimate: MeshCellEstimate) -> some View {
        let surface = OpenFOAMSnappyRefinement.surfaceCellSizeRangeMillimetres(
            backgroundCellSize: model.cfdSettings.cellSizeMillimetres
        )
        return VStack(alignment: .leading, spacing: 8) {
            Text("Mesh estimate · OpenFOAM")
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack(spacing: 10) {
                Circle()
                    .fill(estimate.level.color)
                    .frame(width: 14, height: 14)
                Text(estimate.level.title)
                    .fontWeight(.semibold)
                    .foregroundStyle(estimate.level.color)
                Text("· estimated final: \(estimate.finalMeshRangeText) cells")
                    .font(.body.monospaced())
            }

            Text("Base mesh: \(estimate.totalText) (\(estimate.detailText))  ·  cell \(model.cfdSettings.cellSizeMillimetres.formatted(.number.precision(.fractionLength(1)))) mm")
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)

            Text(String(
                format: L("Far field: %.2f mm · body surface: ≈ %.3f–%.3f mm (levels 2–4) · 5 prism layers"),
                model.cfdSettings.cellSizeMillimetres,
                surface.finest,
                surface.coarsest
            ))
            .font(.caption.monospaced())
            .foregroundStyle(.secondary)

            Text(
                String(
                    format: L("Budget on this Mac: %.0f GB RAM, %d cores — %@"),
                    estimate.hardware.ramGigabytes,
                    estimate.hardware.processorCount,
                    estimate.budget.summary
                )
            )
            .font(.caption)
            .foregroundStyle(.secondary)

            Text("Final range is a geometry-dependent estimate including distance, surface/feature refinement and layers; use checkMesh output to calibrate it for this model.")
                .font(.caption)
                .foregroundStyle(estimate.level == .orange || estimate.level == .red ? .orange : .secondary)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(estimate.level.color.opacity(0.08))
        )
    }
}

#Preview {
    CFDModuleView()
        .environment(WorkbenchModel())
        .frame(width: 960, height: 800)
}
