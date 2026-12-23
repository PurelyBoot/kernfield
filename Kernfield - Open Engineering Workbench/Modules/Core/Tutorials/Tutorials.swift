//
//  Tutorials.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation

/// What a tutorial step's "Show me" button does.
enum TutorialAction: Equatable {
    case newProject
    case importSample(TutorialSample)
    case open(SidebarItem)
    case cfdStep(CFDWorkbenchStep)
    case femStep(FEMWorkbenchStep)
    case startCompute
    case openSettings
}

struct TutorialStep: Identifiable {
    let id: String
    let title: String
    let body: String
    var action: TutorialAction?
    var actionTitle: String?
    /// The step counts as done (and the panel moves on) once this is true.
    /// nil: the user moves on with Next.
    var isDone: (@MainActor (WorkbenchModel) -> Bool)?
    /// What the step produced, in numbers. The panel then waits for Next, so
    /// the result can be read.
    var result: (@MainActor (WorkbenchModel) -> String?)?
}

struct KernfieldTutorial: Identifiable {
    let id: String
    let title: String
    let summary: String
    let systemImage: String
    let minutes: Int
    /// Needs the compute environment (OpenFOAM / CalculiX).
    let needsCompute: Bool
    let steps: [TutorialStep]
}

enum TutorialCatalog {
    static let completedKey = "Kernfield.tutorials.completed"

    @MainActor static var all: [KernfieldTutorial] { [firstSteps, wingCFD, beamFEM, ownModule] }

    @MainActor static func tutorial(id: String) -> KernfieldTutorial? { all.first { $0.id == id } }

    static func isCompleted(_ id: String, defaults: UserDefaults = .standard) -> Bool {
        (defaults.stringArray(forKey: completedKey) ?? []).contains(id)
    }

    static func markCompleted(_ id: String, defaults: UserDefaults = .standard) {
        var done = Set(defaults.stringArray(forKey: completedKey) ?? [])
        done.insert(id)
        defaults.set(done.sorted(), forKey: completedKey)
    }

    private static func isModule(_ id: String) -> @MainActor (WorkbenchModel) -> Bool {
        { model in model.selection == .module(id) }
    }

    @MainActor private static func wingResult(_ model: WorkbenchModel) -> String? {
        model.forceCoefficients.map {
            L("Your result: Cl \(String(format: "%.3f", $0.cl)), Cd \(String(format: "%.3f", $0.cd)). Expected for this wing: Cl about 0.15 to 0.2.")
        }
    }

    @MainActor private static func beamResult(_ model: WorkbenchModel) -> String? {
        guard let summary = model.femResultsSummary, let deflection = summary.maxDisplacementMagnitude else { return nil }
        let expected = 0.48, own = deflection * 1000
        let deviation = ValidationText.percent(abs(own - expected) / expected)
        return L("Your result: \(String(format: "%.3f", own)) mm at the tip. The formula gives \(String(format: "%.2f", expected)) mm, a difference of \(deviation).")
    }

    @MainActor static let firstSteps = KernfieldTutorial(
        id: "first-steps",
        title: L("First steps"),
        summary: L("Projects, the sidebar, geometry and the compute environment in five minutes."),
        systemImage: "sparkles",
        minutes: 5,
        needsCompute: false,
        steps: [
            TutorialStep(
                id: "project", title: L("Create a project"),
                body: L("Everything in Kernfield lives in a .kernfield project: geometry, settings, results, exports and a timeline of all runs. Create one to start."),
                action: .newProject, actionTitle: L("New project…"),
                isDone: { $0.projectBundleURL != nil }
            ),
            TutorialStep(
                id: "geometry", title: L("Add geometry"),
                body: L("Import an STL or STEP file, or sketch a part in the CAD studio. For this tour, load the sample wing."),
                action: .importSample(.wing), actionTitle: L("Load sample wing"),
                isDone: { $0.importedGeometryPath.contains(TutorialSample.wing.fileName) }
            ),
            TutorialStep(
                id: "sidebar", title: L("Pick a module"),
                body: L("The sidebar lists the modules: CFD, FEM, Thermal, Topo-Opt, Rocket, Formula Student, Gears and your own. A badge marks modules that are still beta or alpha; stable ones have none. Each module walks through its steps from left to right."),
                action: .open(.module("cfd.openfoam")), actionTitle: L("Open CFD"),
                isDone: isModule("cfd.openfoam")
            ),
            TutorialStep(
                id: "compute", title: L("The compute environment"),
                body: L("CFD and FEM run OpenFOAM and CalculiX in a small Linux environment on your Mac (Colima, Docker or Multipass). Install it once in Settings → Compute backend; Kernfield starts it when needed and stops it when you quit."),
                action: .openSettings, actionTitle: L("Open Settings")
            ),
            TutorialStep(
                id: "more", title: L("Where to go next"),
                body: L("Run the wing tutorial for a full CFD run, or the beam tutorial for FEM. Settings → Validation runs reference cases; Settings → Phone companion shows progress on your phone; Settings → Modules adds your own tools.")
            ),
        ]
    )

    @MainActor static let wingCFD = KernfieldTutorial(
        id: "wing-cfd",
        title: L("Wing in the wind tunnel (CFD)"),
        summary: L("Mesh and solve the sample wing, then read lift, drag, streamlines and the Cp distribution."),
        systemImage: "wind",
        minutes: 30,
        needsCompute: true,
        steps: [
            TutorialStep(
                id: "project", title: L("Project"),
                body: L("Create or open a project for the wing."),
                action: .newProject, actionTitle: L("New project…"),
                isDone: { $0.projectBundleURL != nil }
            ),
            TutorialStep(
                id: "geometry", title: L("Load the sample wing"),
                body: L("A NACA 2412 wing with 200 mm chord and 600 mm span. The flow runs along +X, the span along Y."),
                action: .importSample(.wing), actionTitle: L("Load sample wing"),
                isDone: { $0.importedGeometryPath.contains(TutorialSample.wing.fileName) }
            ),
            TutorialStep(
                id: "problem", title: L("Set up the flow"),
                body: L("Open CFD → Setup (case type: external flow). Keep simpleFoam (steady), flow direction +X and 30 m/s. For a wing choose the planform reference area, so Cl and Cd match the usual wing coefficients."),
                action: .cfdStep(.problem), actionTitle: L("Open CFD setup"),
                isDone: { $0.selection == .module("cfd.openfoam") && $0.cfdSettings.referenceAreaMode == .planform }
            ),
            TutorialStep(
                id: "compute", title: L("Start the compute environment"),
                body: L("OpenFOAM runs in the compute environment. Starting it takes a moment the first time."),
                action: .startCompute, actionTitle: L("Start compute"),
                isDone: { $0.computeBackend.status.isReady }
            ),
            TutorialStep(
                id: "mesh", title: L("Create the case and mesh"),
                body: L("On the Case page press Create case, then Generate mesh on the Mesh page. snappyHexMesh refines around the wing and adds boundary layers; the traffic light estimates the cell count."),
                action: .cfdStep(.caseFolder), actionTitle: L("Open Case page"),
                isDone: { model in
                    !model.openFOAMCasePath.isEmpty && FileManager.default.fileExists(
                        atPath: URL(fileURLWithPath: model.openFOAMCasePath).appendingPathComponent("log.checkMesh").path)
                },
                result: { model in
                    let log = URL(fileURLWithPath: model.openFOAMCasePath).appendingPathComponent("log.checkMesh")
                    return OpenFOAMTutorialProgress.cellCount(in: OpenFOAMMeshPipeline.readLogTail(at: log, maxBytes: 65_536))
                        .map { L("Your mesh has \($0.formatted()) cells.") }
                }
            ),
            TutorialStep(
                id: "quality", title: L("Check the cells"),
                body: L("Check cell quality marks cells that could make the solve diverge. A few red cells at the trailing edge are normal; many mean a finer cell size or fewer layers."),
                action: .cfdStep(.mesh), actionTitle: L("Open Mesh page"),
                isDone: { $0.cfdMeshQualityReport != nil }
            ),
            TutorialStep(
                id: "solve", title: L("Solve"),
                body: L("On the Run page start the solver. The recommended iteration counts sit next to the field; 600 is a good first choice. Watch Cd and Cl settle in the history chart."),
                action: .cfdStep(.run), actionTitle: L("Open Run page"),
                isDone: { $0.forceCoefficients != nil },
                result: wingResult
            ),
            TutorialStep(
                id: "results", title: L("Read the results"),
                body: L("A NACA 2412 at 0° gives Cl ≈ 0.15–0.2 for this short wing (aspect ratio 3). Open the viewer for surface pressure, streamlines and the midplane; under Run, the Cp section shows suction on the upper surface."),
                action: .cfdStep(.export), actionTitle: L("Open results"),
                isDone: { $0.cfdSurfaceMesh != nil },
                result: wingResult
            ),
            TutorialStep(
                id: "study", title: L("Go further: an angle-of-attack study"),
                body: L("Under Run → Studies & queue create a parameter study over the angle of attack (e.g. 0:4:12). Kernfield runs every variant and plots Cl and Cd with the best glide ratio.")
            ),
        ]
    )

    @MainActor static let beamFEM = KernfieldTutorial(
        id: "beam-fem",
        title: L("Beam under load (FEM)"),
        summary: L("Clamp a beam, load its tip and compare CalculiX with the textbook deflection."),
        systemImage: "cube",
        minutes: 15,
        needsCompute: true,
        steps: [
            TutorialStep(
                id: "project", title: L("Project"),
                body: L("Create or open a project for the beam."),
                action: .newProject, actionTitle: L("New project…"),
                isDone: { $0.projectBundleURL != nil }
            ),
            TutorialStep(
                id: "geometry", title: L("Load the sample beam"),
                body: L("A square steel beam, 200 mm long with a 20 × 20 mm section, along X."),
                action: .importSample(.beam), actionTitle: L("Load sample beam"),
                isDone: { $0.importedGeometryPath.contains(TutorialSample.beam.fileName) }
            ),
            TutorialStep(
                id: "setup", title: L("Support and load"),
                body: L("Open FEM → Setup. Pick structural steel, add a fixed support on the face at x = 0 and a force of 500 N in −Z on the face at x = 200 mm."),
                action: .femStep(.setup), actionTitle: L("Open FEM setup"),
                isDone: isModule("fem.calculix")
            ),
            TutorialStep(
                id: "mesh", title: L("Mesh"),
                body: L("Generate the voxel mesh. At least four elements across the section keep the bending stiffness accurate."),
                action: .femStep(.mesh), actionTitle: L("Open FEM mesh"),
                isDone: { $0.femMeshQualityReport != nil }
            ),
            TutorialStep(
                id: "solve", title: L("Solve with CalculiX"),
                body: L("Start the solve. CalculiX runs in the compute environment and takes a few seconds for this beam."),
                action: .femStep(.solve), actionTitle: L("Open FEM solve"),
                isDone: { $0.femResultsSummary != nil },
                result: beamResult
            ),
            TutorialStep(
                id: "compare", title: L("Compare with the textbook"),
                body: L("Euler–Bernoulli gives w = F·L³ / (3·E·I) = 500 · 200³ / (3 · 210 000 · 13 333) ≈ 0.48 mm at the tip and σ = M / W ≈ 75 MPa at the clamp. The FEM result should be within a few percent; the voxel mesh is slightly stiffer when coarse."),
                action: .femStep(.results), actionTitle: L("Open FEM results"),
                isDone: { $0.femStep == .results && $0.femResultsSummary != nil },
                result: beamResult
            ),
        ]
    )

    @MainActor static let ownModule = KernfieldTutorial(
        id: "own-module",
        title: L("Build your own module"),
        summary: L("Create a script module from the template, run it and change its formula."),
        systemImage: "puzzlepiece.extension",
        minutes: 10,
        needsCompute: false,
        steps: [
            TutorialStep(
                id: "template", title: L("Create from template"),
                body: L("Settings → Modules → New module from template creates a folder with module.json and main.py: a cantilever beam in plain Python."),
                action: .openSettings, actionTitle: L("Open Settings"),
                isDone: { !$0.userModuleEntries.isEmpty }
            ),
            TutorialStep(
                id: "open", title: L("Open and allow it"),
                body: L("The module appears in the sidebar. Open it and allow it once — it runs main.py with your user rights."),
                isDone: { model in
                    if case .module(let id) = model.selection { return id.hasPrefix("user.") }
                    return false
                }
            ),
            TutorialStep(
                id: "run", title: L("Run it"),
                body: L("Press Run. The figures, the deflection chart and the CSV come straight from output.json.")
            ),
            TutorialStep(
                id: "edit", title: L("Make it yours"),
                body: L("Edit main.py and module.json in any editor, then Settings → Modules → Reload. docs/MODULES.md describes every field.")
            ),
        ]
    )
}
