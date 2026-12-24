import Foundation

struct FEMValidationCheck: Identifiable, Equatable, Sendable {
    enum State: Sendable { case pass, warning, fail }
    var id: String
    var title: String
    var detail: String
    var state: State
}

enum FEMValidation {
    static func checks(
        resultWarning: String?, mesh: FEMMeshQualityReport?, material: EngineeringMaterial?,
        settings: FEMAnalysisSettings, summary: CalculiXSolveSummary?, pathologicalDisplacement: Bool,
        straightEdges: Bool = false
    ) -> [FEMValidationCheck] {
        var items: [FEMValidationCheck] = []
        items.append(FEMValidationCheck(id: "provenance", title: L("Geometry & solved inputs"),
            detail: resultWarning ?? L("Source geometry, material and solved settings match this result."),
            state: resultWarning == nil ? .pass : .warning))
        if let mesh {
            let state: FEMValidationCheck.State = mesh.level == .pass ? .pass : mesh.level == .warning ? .warning : .fail
            items.append(FEMValidationCheck(id: "mesh", title: L("Volume mesh"), detail: mesh.summary, state: state))
        } else {
            items.append(FEMValidationCheck(id: "mesh", title: L("Volume mesh"), detail: L("No mesh-quality report is available for this case."), state: .warning))
        }
        items.append(FEMValidationCheck(id: "material", title: L("Material"),
            detail: material == nil ? L("No material is selected.") : L("\(material!.name) is assigned to the solved model."),
            state: material == nil ? .fail : .pass))
        let hasSupport = settings.hasSupport
        let freeModal = settings.analysisKind == .modal && !hasSupport
        items.append(FEMValidationCheck(id: "boundary", title: L("Boundary conditions"),
            detail: freeModal ? L("Unsupported part: free-free modes are computed.")
                : hasSupport ? L("\(settings.surfaceLoads.count) loads, \(settings.surfaceMoments.count) moments and \(settings.surfaceSupports.count + settings.bearings.count) picked supports.") : L("No support is defined; the model can be singular."),
            state: hasSupport ? .pass : freeModal ? .warning : .fail))
        let hasMechanicalLoad = settings.hasLoad
        let pathState: FEMValidationCheck.State = !hasMechanicalLoad ? .pass : !hasSupport ? .fail : .warning
        let pathDetail: String
        if !hasMechanicalLoad {
            pathDetail = L("No mechanical load is active.")
        } else if !hasSupport {
            pathDetail = L("Mechanical loads have no path to a support; the solve would be singular.")
        } else {
            pathDetail = settings.contact.isEnabled
                ? L("Loads can also pass through the contacts. Check that no part is held by friction or contact alone.")
                : L("Load-to-support path is plausible for this single connected part.")
        }
        items.append(FEMValidationCheck(id: "loadPath", title: L("Mechanical load path"), detail: pathDetail, state: pathState))
        if settings.usesConformingMesh, settings.elementOrder == .first {
            items.append(FEMValidationCheck(id: "elementOrder", title: L("Element order"),
                detail: L("First-order tetrahedra are far too stiff in bending. Use 2nd order for results."), state: .warning))
        }
        if straightEdges {
            items.append(FEMValidationCheck(id: "straightEdges", title: L("Straight element edges"),
                detail: GmshTetMesh.straightEdgesNote, state: .warning))
        }
        let resultOK = summary?.frdPresent == true && !pathologicalDisplacement
        items.append(FEMValidationCheck(id: "result", title: L("Solver output"),
            detail: pathologicalDisplacement ? L("Displacement field is non-physical; inspect supports and contacts.") : summary?.frdPresent == true ? L("job.frd was read successfully.") : L("No readable job.frd result is available."),
            state: resultOK ? .pass : .fail))
        return items
    }
}

/// Engineering verdict on a linear static result: safety against yield, local
/// stress peaks that are likely singularities, and deformations that leave the
/// range of linear theory. A plausibility aid, not a certification.
struct FEMResultAssessment: Equatable, Sendable {
    enum Verdict: Equatable, Sendable { case pass, review, fail }

    var verdict: Verdict
    var headline: String
    var peakVonMisesPa: Double?
    var typicalVonMisesPa: Double?
    var maxDisplacementMetres: Double?
    /// Yield ÷ peak von Mises.
    var minimumSafetyFactor: Double?
    /// Yield ÷ p95 von Mises: the safety factor away from local peaks.
    var typicalSafetyFactor: Double?
    var designSafetyFactor: Double
    var checks: [FEMValidationCheck]

    /// Peak-to-p95 ratio above which the peak is treated as a probable singularity.
    static let singularityRatio = 3.0
    /// Displacement relative to part size above which linear theory is questionable.
    static let largeDisplacementRatio = 0.05

    static func evaluate(
        peakVonMisesPa: Double?, typicalVonMisesPa: Double?, maxDisplacementMetres: Double?,
        modelExtentMetres: Double?, yieldStrengthPa: Double?, designSafetyFactor: Double,
        allowsLargeDeformation: Bool = false, plasticStrain: Double? = nil, elongationAtBreakPercent: Double? = nil
    ) -> FEMResultAssessment {
        var checks: [FEMValidationCheck] = []
        let design = max(designSafetyFactor, 1)
        let peak = peakVonMisesPa.flatMap { $0 > 0 && $0.isFinite ? $0 : nil }
        let typical = typicalVonMisesPa.flatMap { $0 > 0 && $0.isFinite ? $0 : nil } ?? peak
        let yield = yieldStrengthPa.flatMap { $0 > 0 ? $0 : nil }
        let minimum = yield.flatMap { y in peak.map { y / $0 } }
        let typicalSF = yield.flatMap { y in typical.map { y / $0 } }
        var verdict = Verdict.pass

        if let plasticStrain, plasticStrain > 1e-6 {
            // After yield the stress says little; judge the strain.
            let limit = elongationAtBreakPercent.map { $0 / 100 }
            let breaks = limit.map { plasticStrain * design > $0 } ?? false
            verdict = breaks ? .fail : .review
            checks.append(.init(id: "sf", title: L("Safety against yield"), detail: breaks
                ? String(format: L("The part yields up to %.2f %% plastic strain – too close to the elongation at break."), plasticStrain * 100)
                : String(format: L("The part yields locally: %.2f %% plastic strain remains after unloading."), plasticStrain * 100), state: breaks ? .fail : .warning))
        } else if let minimum, let typicalSF {
            if minimum >= design {
                checks.append(.init(id: "sf", title: L("Safety against yield"), detail: String(format: L("Minimum safety factor %.2f ≥ target %.2f."), minimum, design), state: .pass))
            } else if typicalSF >= design {
                verdict = .review
                checks.append(.init(id: "sf", title: L("Safety against yield"), detail: String(format: L("Only the local peak is below the target (%.2f < %.2f); away from peaks the safety factor is %.2f."), minimum, design, typicalSF), state: .warning))
            } else if typicalSF >= 1 {
                verdict = .fail
                checks.append(.init(id: "sf", title: L("Safety against yield"), detail: String(format: L("Safety factor %.2f is below the target %.2f over a larger area."), typicalSF, design), state: .fail))
            } else {
                verdict = .fail
                checks.append(.init(id: "sf", title: L("Safety against yield"), detail: String(format: L("The part yields: safety factor %.2f < 1 over a larger area."), typicalSF), state: .fail))
            }
        } else {
            verdict = .review
            checks.append(.init(id: "sf", title: L("Safety against yield"), detail: yield == nil ? L("Select a material with yield strength to judge the stresses.") : L("No von Mises stress was read from the result."), state: .warning))
        }

        if let peak, let typical, peak > typical * singularityRatio {
            if verdict == .pass { verdict = .review }
            checks.append(.init(id: "singularity", title: L("Local stress peak"), detail: String(format: L("The peak is %.1f× the p95 stress. This is typical for sharp inner corners, point loads or supports (stress singularity): round the corner or refine the mesh before trusting the peak."), peak / typical), state: .warning))
        } else if peak != nil {
            checks.append(.init(id: "singularity", title: L("Local stress peak"), detail: L("Peak and typical stress are consistent; no sign of a singularity."), state: .pass))
        }

        if let displacement = maxDisplacementMetres, let extent = modelExtentMetres, extent > 0 {
            let ratio = displacement / extent
            if allowsLargeDeformation {
                checks.append(.init(id: "displacement", title: L("Deformation size"), detail: String(format: L("Displacement is %.1f %% of the part size; large deformation was taken into account."), ratio * 100), state: .pass))
            } else if ratio > largeDisplacementRatio * 4 {
                verdict = .fail
                checks.append(.init(id: "displacement", title: L("Deformation size"), detail: String(format: L("Displacement is %.0f %% of the part size. Check supports and units; linear theory does not apply."), ratio * 100), state: .fail))
            } else if ratio > largeDisplacementRatio {
                if verdict == .pass { verdict = .review }
                checks.append(.init(id: "displacement", title: L("Deformation size"), detail: String(format: L("Displacement is %.1f %% of the part size – beyond the small-deformation assumption of a linear solve."), ratio * 100), state: .warning))
            } else {
                checks.append(.init(id: "displacement", title: L("Deformation size"), detail: String(format: L("Displacement is %.2f %% of the part size – small, linear theory applies."), ratio * 100), state: .pass))
            }
        }

        let headline: String
        switch verdict {
        case .pass: headline = L("Design holds the loads with the target safety.")
        case .review: headline = L("Review the highlighted points before relying on this result.")
        case .fail: headline = L("The design does not meet the target – reinforce it or reduce the loads.")
        }
        return FEMResultAssessment(verdict: verdict, headline: headline, peakVonMisesPa: peak, typicalVonMisesPa: typical,
                                   maxDisplacementMetres: maxDisplacementMetres, minimumSafetyFactor: minimum,
                                   typicalSafetyFactor: typicalSF, designSafetyFactor: design, checks: checks)
    }
}

extension FEMAnalysisSettings {
    /// First setting of bolts, bearings, contact, rotation or temperature that
    /// blocks the solve, with the readiness check it belongs to.
    func assemblyProblem(material: EngineeringMaterial?) -> (check: String, text: String)? {
        if !usesConformingMesh, !bolts.isEmpty || !bearings.isEmpty || contact.isEnabled {
            return ("supports", L("Bolts, bearings and contact need the conforming tetrahedral mesh. Choose it on the Mesh page."))
        }
        if let bearing = bearings.first(where: \.hasFlatSeat) { return ("supports", FEMBearing.seatProblem(name: bearing.name)) }
        if let bolt = bolts.first(where: { !($0.preloadNewtons > 0) }) { return ("loads", L("Bolt “\(bolt.name)” needs a preload above 0 N.")) }
        if !bolts.isEmpty, analysisKind != .staticLinear { return ("loads", L("Preloaded bolts work in a static analysis only.")) }
        if let rotation, rotation.resolved(in: coordinateSystems) == nil {
            return ("loads", L("The rotation has no valid axis or its coordinate system no longer exists."))
        }
        return temperature.problem(material: material).map { ("material", $0) }
    }
}

extension FEMValidation {
    /// What still blocks a meaningful solve, shown before the user starts ccx.
    static func readiness(hasGeometry: Bool, material: EngineeringMaterial?, settings: FEMAnalysisSettings, hasCase: Bool,
                          caseProblem: String? = nil) -> [FEMValidationCheck] {
        if !hasCase, let caseProblem {
            return readiness(hasGeometry: hasGeometry, material: material, settings: settings, hasCase: false).map { check in
                check.id == "case" ? .init(id: check.id, title: check.title, detail: caseProblem, state: .fail) : check
            }
        }
        if !settings.loadCases.isEmpty {
            // Judge the cases that will be solved, not only the one on screen.
            let cases = settings.solvedLoadCases
            var plain = settings.applying(cases[0])
            plain.loadCases = []
            plain.activeLoadCaseID = nil
            var checks = readiness(hasGeometry: hasGeometry, material: material, settings: plain, hasCase: hasCase)
            guard cases.count > 1 else { return checks }
            for index in checks.indices {
                if checks[index].id == "supports" {
                    let loose = cases.first { !settings.applying($0).hasSupport }
                    checks[index].state = loose == nil ? .pass : .fail
                    checks[index].detail = loose.map { L("Load case “\($0.name)” has no support and could move freely.") } ?? L("Every load case is supported.")
                } else if checks[index].id == "loads" {
                    let isLoaded = cases.contains { settings.applying($0).hasLoad }
                    checks[index].state = isLoaded ? .pass : .warning
                    checks[index].detail = L("\(cases.count) load cases, each solved on its own: \(cases.map(\.name).joined(separator: ", ")).")
                }
            }
            return checks
        }
        let hasSupport = settings.hasSupport
        let hasLoad = settings.hasLoad
        if let problem = settings.assemblyProblem(material: material) {
            var plain = settings
            plain.bolts = []; plain.bearings = []; plain.contact = .init(); plain.temperature = .init(); plain.rotation = nil
            var checks = readiness(hasGeometry: hasGeometry, material: material, settings: plain, hasCase: hasCase)
            let index = checks.firstIndex { $0.id == problem.check } ?? 0
            checks[index].detail = problem.text
            checks[index].state = .fail
            return checks
        }
        if let material, let problem = settings.nonlinear.problem(material: material, kind: settings.analysisKind) {
            var plain = settings
            plain.nonlinear = .init()
            return readiness(hasGeometry: hasGeometry, material: material, settings: plain, hasCase: hasCase).map { check in
                check.id == "material" ? .init(id: check.id, title: check.title, detail: problem, state: .fail) : check
            }
        }
        if settings.analysisKind == .modal {
            return [
                .init(id: "geometry", title: L("Geometry"), detail: hasGeometry ? L("Active part selected.") : L("Import or build a part in Geometry first."), state: hasGeometry ? .pass : .fail),
                .init(id: "material", title: L("Material"), detail: material.map { L("\($0.name) assigned.") } ?? L("Select a material."), state: material == nil ? .fail : .pass),
                .init(id: "supports", title: L("Supports"), detail: hasSupport ? L("\(settings.surfaceSupports.count + settings.bearings.count) picked support(s)\(settings.autoFixMinZ ? " + " + L("fixed base") : "").") : (settings.modalExcludeRigidBodyModes ? L("No support: free-free modes; the six rigid-body modes are left out.") : L("No support: free-free modes including six rigid-body modes near 0 Hz.")), state: hasSupport ? .pass : .warning),
                .init(id: "loads", title: L("Loads"), detail: L("Modal analysis needs no loads; they are ignored."), state: .pass),
                .init(id: "case", title: L("Mesh & case"), detail: hasCase ? L("CalculiX case is prepared.") : L("Create the mesh and case in step Mesh."), state: hasCase ? .pass : .fail)
            ]
        }
        return [
            .init(id: "geometry", title: L("Geometry"), detail: hasGeometry ? L("Active part selected.") : L("Import or build a part in Geometry first."), state: hasGeometry ? .pass : .fail),
            .init(id: "material", title: L("Material"), detail: material.map { $0.yieldStrengthPa == nil ? L("\($0.name) has no yield strength – safety factors cannot be shown.") : L("\($0.name) assigned.") } ?? L("Select a material."), state: material == nil ? .fail : (material?.yieldStrengthPa == nil ? .warning : .pass)),
            .init(id: "supports", title: L("Supports"), detail: hasSupport ? L("\(settings.surfaceSupports.count + settings.bearings.count) picked support(s)\(settings.autoFixMinZ ? " + " + L("fixed base") : "").") : L("Add at least one support, otherwise the model can move freely."), state: hasSupport ? .pass : .fail),
            .init(id: "loads", title: L("Loads"), detail: hasLoad ? L("\(settings.surfaceLoads.count) load(s), \(settings.surfaceMoments.count) moment(s)\(abs(settings.gravityMagnitude) > 1e-12 ? " + " + L("gravity") : "").") : L("No load is defined; the result would be zero."), state: hasLoad ? .pass : settings.analysisKind == .buckling ? .fail : .warning),
            .init(id: "case", title: L("Mesh & case"), detail: hasCase ? L("CalculiX case is prepared.") : L("Create the mesh and case in step Mesh."), state: hasCase ? .pass : .fail)
        ]
    }
}
