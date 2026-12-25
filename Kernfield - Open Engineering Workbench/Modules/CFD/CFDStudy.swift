//
//  CFDStudy.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation
import simd

/// What a parameter study varies from run to run.
enum CFDStudyParameter: String, CaseIterable, Identifiable, Codable, Sendable {
    /// The body is pitched nose-up about its centre (span axis) in the case
    /// STL; the freestream, drag and lift directions stay fixed.
    case angleOfAttack
    /// The body is turned about the up axis: wind from the side.
    case yaw
    case inletVelocity
    case cellSize

    var id: String { rawValue }

    var title: String {
        switch self {
        case .angleOfAttack: return L("Angle of attack")
        case .yaw: return L("Inflow angle (yaw)")
        case .inletVelocity: return L("Inlet velocity")
        case .cellSize: return L("Cell size")
        }
    }

    var unit: String {
        switch self {
        case .angleOfAttack, .yaw: return "°"
        case .inletVelocity: return "m/s"
        case .cellSize: return "mm"
        }
    }
}

enum CFDStudyKind: Codable, Equatable, Sendable {
    case parameter(CFDStudyParameter)
    /// Coarse / medium / fine with refinement ratio √2 in cell size.
    case meshIndependence
    /// The same case with several turbulence models.
    case turbulenceModels
    /// Single runs with the current settings (overnight queue).
    case queue
    /// Ride height × pitch × yaw with ClA, CdA and front balance.
    case aeroMap(CFDAeroMapSetup)

    var title: String {
        switch self {
        case .parameter(let parameter): return L("Parameter study · \(parameter.title)")
        case .meshIndependence: return L("Mesh independence study")
        case .turbulenceModels: return L("Turbulence model comparison")
        case .queue: return L("Queue")
        case .aeroMap: return L("Aero map")
        }
    }
}

enum CFDStudyJobStatus: String, Codable, Sendable {
    case queued, running, done, failed, cancelled

    var title: String {
        switch self {
        case .queued: return L("Queued")
        case .running: return L("Running")
        case .done: return L("Done")
        case .failed: return L("Failed")
        case .cancelled: return L("Cancelled")
        }
    }

    var symbol: String {
        switch self {
        case .queued: return "clock"
        case .running: return "play.circle"
        case .done: return "checkmark.circle"
        case .failed: return "xmark.octagon"
        case .cancelled: return "stop.circle"
        }
    }
}

struct CFDStudyJob: Identifiable, Codable, Equatable, Sendable {
    var id = UUID()
    var label: String
    /// The swept value (parameter study) or the cell size (mesh study).
    var value: Double
    var angleOfAttackDegrees: Double?
    var inletVelocity: Double?
    var cellSizeMillimetres: Double?
    /// Aero map: change of ride height and yaw of the body.
    var rideHeightMillimetres: Double?
    var yawDegrees: Double?
    var turbulenceModel: String?

    var status: CFDStudyJobStatus = .queued
    var casePath: String?
    var cd: Double?
    var cl: Double?
    /// Reference area of `cd` and `cl` [m²] and M/(q·A) about the origin [m].
    var referenceArea: Double?
    var momentLength: Double?
    var cells: Int?
    var message: String?
    /// Drag and lift area [m²] of every assembly.
    var groupLoads: [CFDStudyGroupLoad]?
}

struct CFDStudyGroupLoad: Codable, Equatable, Sendable {
    var name: String
    var cdA: Double
    var clA: Double
}

struct CFDStudy: Codable, Equatable, Sendable {
    var name: String
    var kind: CFDStudyKind
    var jobs: [CFDStudyJob]
    var createdAt = Date()

    var finishedJobs: [CFDStudyJob] { jobs.filter { $0.status == .done && $0.cd != nil } }

    static func parameter(_ parameter: CFDStudyParameter, values: [Double], name: String) -> CFDStudy {
        let jobs = values.map { value -> CFDStudyJob in
            var job = CFDStudyJob(label: "\(parameter.title) \(format(value)) \(parameter.unit)", value: value)
            switch parameter {
            case .angleOfAttack: job.angleOfAttackDegrees = value
            case .yaw: job.yawDegrees = value
            case .inletVelocity: job.inletVelocity = value
            case .cellSize: job.cellSizeMillimetres = value
            }
            return job
        }
        return CFDStudy(name: name, kind: .parameter(parameter), jobs: jobs)
    }

    /// Every combination of the given attitudes; the body is moved, the wind stays.
    static func aeroMap(rideHeights: [Double], pitches: [Double], yaws: [Double], setup: CFDAeroMapSetup, name: String) -> CFDStudy {
        var jobs: [CFDStudyJob] = []
        for yaw in yaws.isEmpty ? [0] : yaws {
            for pitch in pitches.isEmpty ? [0] : pitches {
                for height in rideHeights.isEmpty ? [0] : rideHeights {
                    var job = CFDStudyJob(label: "h \(format(height)) mm · \(L("pitch")) \(format(pitch))° · \(L("yaw")) \(format(yaw))°", value: height)
                    job.rideHeightMillimetres = height
                    job.angleOfAttackDegrees = pitch
                    job.yawDegrees = yaw
                    jobs.append(job)
                }
            }
        }
        return CFDStudy(name: name, kind: .aeroMap(setup), jobs: jobs)
    }

    static func turbulenceModels(_ models: [CFDTurbulenceModel], name: String) -> CFDStudy {
        CFDStudy(name: name, kind: .turbulenceModels, jobs: models.enumerated().map { index, model in
            var job = CFDStudyJob(label: model.title, value: Double(index + 1))
            job.turbulenceModel = model.rawValue
            return job
        })
    }

    static let meshRefinementRatio = 2.0.squareRoot()

    /// Refinement ratios offered in expert mode. Roache asks for r ≥ 1.3 so
    /// the mesh-to-mesh change stands out against iteration noise.
    static let expertRefinementRatios: [Double] = [1.3, meshRefinementRatio, 2]

    /// Fine is the current cell size; medium and coarse are r and r² × larger
    /// (√2 and 2 by default).
    static func meshIndependence(
        baseCellSizeMillimetres base: Double, name: String, ratio: Double = meshRefinementRatio
    ) -> CFDStudy {
        let r = max(ratio, 1.1)
        let levels = [(L("Coarse"), r * r), (L("Medium"), r), (L("Fine"), 1.0)]
        let jobs = levels.map { title, factor in
            CFDStudyJob(
                label: "\(title) · \(format(base * factor)) mm",
                value: base * factor,
                cellSizeMillimetres: base * factor
            )
        }
        return CFDStudy(name: name, kind: .meshIndependence, jobs: jobs)
    }

    /// "0, 4, 8" or "0;4;8" or "0 4 8"; also "0:4:12" for start:step:end.
    static func parseValues(_ text: String) -> [Double] {
        let cleaned = text.replacingOccurrences(of: ",", with: " ").replacingOccurrences(of: ";", with: " ")
        let colon = text.split(separator: ":").map { Double($0.trimmingCharacters(in: .whitespaces)) }
        if colon.count == 3, let start = colon[0], let step = colon[1], let end = colon[2], step != 0,
           (end - start) / step >= 0, (end - start) / step < 200 {
            return stride(from: start, through: end + step * 1e-9, by: step).map { $0 }
        }
        return cleaned.split(whereSeparator: \.isWhitespace).compactMap { Double($0) }
    }

    static func format(_ value: Double) -> String {
        value.rounded() == value ? String(Int(value)) : String(format: "%.3g", value)
    }

    func csv() -> String {
        let map = CFDAeroMap(study: self)
        var lines = ["label,value,status,cells,cd,cl,case" + (map == nil ? "" : ",ride_height_mm,pitch_deg,yaw_deg,cda_m2,cla_m2,front_balance")]
        for job in jobs {
            var fields = [
                job.label, Self.format(job.value), job.status.rawValue,
                job.cells.map(String.init) ?? "", job.cd.map { String(format: "%.6f", $0) } ?? "",
                job.cl.map { String(format: "%.6f", $0) } ?? "", job.casePath ?? "",
            ]
            if let map {
                let point = map.points.first { $0.id == job.id }
                fields += [job.rideHeightMillimetres, job.angleOfAttackDegrees, job.yawDegrees, point?.cdA, point?.clA, point?.frontBalance]
                    .map { $0.map { String(format: "%.6g", $0) } ?? "" }
            }
            lines.append(fields.map { $0.contains(",") ? "\"\($0)\"" : $0 }.joined(separator: ","))
        }
        return lines.joined(separator: "\n") + "\n"
    }
}

/// Richardson extrapolation of one quantity from three systematically refined
/// meshes, after Celik et al. (2008, ASME V&V procedure) and Roache's GCI.
///
/// Index 1 is the fine, 3 the coarse mesh; `r21 = h2/h1`, `r32 = h3/h2` are the
/// refinement ratios of a representative cell size h. They may differ, the
/// observed order p then follows from a fixed-point iteration. The result is
/// the estimate of the mesh-independent value (h → 0) and the numerical
/// uncertainty band of the fine-mesh value. It removes discretisation error
/// only; model error (turbulence model, domain size) remains.
struct CFDRichardsonExtrapolation: Equatable, Sendable {
    enum Convergence: Equatable, Sendable {
        /// 0 < ε21/ε32 < 1: the changes shrink with the same sign.
        case monotone
        /// ε21/ε32 < 0: the value overshoots; Richardson does not apply.
        case oscillatory
        /// ε21/ε32 ≥ 1: the change grows with refinement.
        case divergent
        /// Both changes are at round-off level: nothing left to extrapolate.
        case converged

        var title: String {
            switch self {
            case .monotone: return L("Monotone")
            case .oscillatory: return L("Oscillatory")
            case .divergent: return L("Divergent")
            case .converged: return L("Converged")
            }
        }
    }

    var coarse: Double
    var medium: Double
    var fine: Double
    var ratio21: Double
    var ratio32: Double
    /// Order of the discretisation (second-order schemes in Kernfield cases).
    var formalOrder: Double = 2
    /// Roache's safety factor for three-grid studies.
    static let safetyFactor = 1.25

    init(coarse: Double, medium: Double, fine: Double, ratio21: Double, ratio32: Double, formalOrder: Double = 2) {
        self.coarse = coarse
        self.medium = medium
        self.fine = fine
        self.ratio21 = ratio21
        self.ratio32 = ratio32
        self.formalOrder = formalOrder
    }

    var epsilon21: Double { medium - fine }
    var epsilon32: Double { coarse - medium }

    private var scale: Double { max(abs(fine), abs(medium), abs(coarse), 1e-12) }

    var convergence: Convergence {
        if abs(epsilon21) <= 1e-12 * scale && abs(epsilon32) <= 1e-12 * scale { return .converged }
        guard epsilon32 != 0 else { return .divergent }
        let ratio = epsilon21 / epsilon32
        if ratio < 0 { return .oscillatory }
        return ratio < 1 ? .monotone : .divergent
    }

    var ratiosAreValid: Bool {
        ratio21.isFinite && ratio32.isFinite && ratio21 > 1.0001 && ratio32 > 1.0001
    }

    /// Observed (apparent) order of accuracy; nil unless convergence is monotone.
    var observedOrder: Double? {
        guard convergence == .monotone, ratiosAreValid else { return nil }
        let quotient = abs(epsilon32 / epsilon21)
        let s: Double = epsilon32 / epsilon21 > 0 ? 1 : -1
        var p = log(quotient) / log(ratio21)
        // Unequal ratios: p = |ln|ε32/ε21| + q(p)| / ln r21 with
        // q(p) = ln((r21^p − s) / (r32^p − s)); converges in a few steps.
        if abs(ratio21 - ratio32) > 1e-9 {
            for _ in 0..<100 {
                let q = log((pow(ratio21, p) - s) / (pow(ratio32, p) - s))
                let next = abs(log(quotient) + q) / log(ratio21)
                guard next.isFinite else { return nil }
                if abs(next - p) < 1e-12 { p = next; break }
                p = next
            }
        }
        return p.isFinite && p > 0 ? p : nil
    }

    /// The observed order, limited to the formal order. An apparent order
    /// above it is an artefact of the coarse mesh; the lower order gives the
    /// larger (conservative) correction and uncertainty.
    var order: Double? { observedOrder.map { min($0, formalOrder) } }
    var orderIsLimited: Bool { (observedOrder ?? 0) > formalOrder }

    /// Estimate of the mesh-independent value (h → 0).
    var extrapolated: Double? {
        order.map { p in
            let rp = pow(ratio21, p)
            return (rp * fine - medium) / (rp - 1)
        }
    }

    /// |fine − medium| / |fine|.
    var approximateRelativeError: Double { abs(epsilon21) / max(abs(fine), 1e-12) }

    /// |extrapolated − fine| / |extrapolated|.
    var extrapolatedRelativeError: Double? {
        extrapolated.map { abs($0 - fine) / max(abs($0), 1e-12) }
    }

    /// The value is so close to zero (e.g. Cl of a symmetric body) that
    /// relative errors carry no meaning.
    var isNearZero: Bool { scale < 1e-4 }

    /// Grid convergence index of the fine mesh: relative uncertainty band.
    var gciFine: Double? {
        guard !isNearZero, let p = order else { return nil }
        return Self.safetyFactor * approximateRelativeError / (pow(ratio21, p) - 1)
    }

    var gciMedium: Double? {
        guard !isNearZero, let p = order else { return nil }
        return Self.safetyFactor * (abs(epsilon32) / max(abs(medium), 1e-12)) / (pow(ratio32, p) - 1)
    }

    /// GCI32 / (r21^p · GCI21): close to 1 when the meshes are in the
    /// asymptotic range, where Richardson extrapolation is valid.
    var asymptoticRatio: Double? {
        guard let p = order, let fineGCI = gciFine, let mediumGCI = gciMedium, fineGCI > 0 else { return nil }
        return mediumGCI / (pow(ratio21, p) * fineGCI)
    }

    var isInAsymptoticRange: Bool {
        asymptoticRatio.map { abs($0 - 1) <= 0.15 } ?? false
    }
}

/// Grid convergence after Roache: observed order, Richardson extrapolation and
/// the grid convergence index (GCI, safety factor 1.25) of the fine mesh, for Cd.
struct CFDMeshIndependence: Equatable, Sendable {
    var richardson: CFDRichardsonExtrapolation

    var coarse: Double { richardson.coarse }
    var medium: Double { richardson.medium }
    var fine: Double { richardson.fine }

    /// |fine − medium| / |fine|.
    var relativeChange: Double { richardson.approximateRelativeError }

    /// Monotone convergence: the change shrinks from coarse→medium to medium→fine.
    var isMonotone: Bool { richardson.convergence == .monotone }

    var observedOrder: Double? { richardson.observedOrder }

    var extrapolated: Double? { richardson.extrapolated }

    /// Relative uncertainty band of the fine-mesh value.
    var gci: Double? { richardson.gciFine }

    var isIndependent: Bool { relativeChange < 0.02 && (gci ?? 1) < 0.05 }

    var verdict: String {
        let change = String(format: "%.1f %%", relativeChange * 100)
        guard isMonotone, let gci, let extrapolated else {
            return L("Not converging monotonically (medium → fine changes Cd by \(change)). Refine further or check the case setup before trusting Cd.")
        }
        let band = String(format: "%.1f %%", gci * 100)
        let limit = String(format: "%.4f", extrapolated)
        return isIndependent
            ? L("Mesh-independent: medium → fine changes Cd by \(change); uncertainty of the fine result (GCI) \(band); extrapolated Cd \(limit).")
            : L("Not yet mesh-independent: medium → fine changes Cd by \(change), GCI \(band); extrapolated Cd \(limit). Use a finer mesh.")
    }

    init(coarse: Double, medium: Double, fine: Double, ratio: Double = CFDStudy.meshRefinementRatio) {
        richardson = CFDRichardsonExtrapolation(coarse: coarse, medium: medium, fine: fine, ratio21: ratio, ratio32: ratio)
    }

    init(richardson: CFDRichardsonExtrapolation) {
        self.richardson = richardson
    }

    /// From a finished mesh study (jobs in coarse, medium, fine order).
    init?(study: CFDStudy) {
        guard let estimate = CFDMeshStudyEvaluation(study: study, ratioSource: .cellSize)?.cd else { return nil }
        self.init(richardson: estimate)
    }
}

/// Where the refinement ratios of a mesh study come from.
enum CFDRefinementRatioSource: String, CaseIterable, Identifiable, Sendable {
    /// Background cell sizes of the three runs (the nominal √2 steps).
    case cellSize
    /// Representative cell size h = (V/N)^(1/3) from the cell counts, which
    /// also captures snappyHexMesh's surface refinement and prism layers.
    case cellCount

    var id: String { rawValue }
    var title: String {
        switch self {
        case .cellSize: return L("Cell size (nominal)")
        case .cellCount: return L("Cell count (effective)")
        }
    }
}

/// Richardson extrapolation of Cd and Cl from a finished mesh study.
struct CFDMeshStudyEvaluation: Equatable, Sendable {
    var cd: CFDRichardsonExtrapolation
    var cl: CFDRichardsonExtrapolation?
    var ratioSource: CFDRefinementRatioSource
    var ratio21: Double
    var ratio32: Double

    /// nil unless the study has three finished meshes with distinct sizes.
    init?(study: CFDStudy, ratioSource: CFDRefinementRatioSource) {
        guard study.kind == .meshIndependence else { return nil }
        let done = study.jobs.filter { $0.status == .done && $0.cd != nil }
        guard done.count == 3 else { return nil }
        // Coarse → fine by size (largest cell first) or by count (fewest cells first).
        let ordered: [CFDStudyJob]
        let sizes: [Double]
        switch ratioSource {
        case .cellSize:
            ordered = done.sorted { ($0.cellSizeMillimetres ?? $0.value) > ($1.cellSizeMillimetres ?? $1.value) }
            sizes = ordered.map { $0.cellSizeMillimetres ?? $0.value }
        case .cellCount:
            guard done.allSatisfy({ ($0.cells ?? 0) > 0 }) else { return nil }
            ordered = done.sorted { ($0.cells ?? 0) < ($1.cells ?? 0) }
            // Same domain volume in all three runs, so V cancels in the ratios.
            sizes = ordered.map { pow(1 / Double($0.cells ?? 1), 1.0 / 3.0) }
        }
        guard sizes.allSatisfy({ $0 > 0 && $0.isFinite }) else { return nil }
        let r21 = sizes[1] / sizes[2], r32 = sizes[0] / sizes[1]
        guard r21 > 1.0001, r32 > 1.0001 else { return nil }
        func estimate(_ value: (CFDStudyJob) -> Double?) -> CFDRichardsonExtrapolation? {
            guard let c = value(ordered[0]), let m = value(ordered[1]), let f = value(ordered[2]) else { return nil }
            return CFDRichardsonExtrapolation(coarse: c, medium: m, fine: f, ratio21: r21, ratio32: r32)
        }
        guard let cd = estimate({ $0.cd }) else { return nil }
        self.cd = cd
        self.cl = estimate { $0.cl }
        self.ratioSource = ratioSource
        self.ratio21 = r21
        self.ratio32 = r32
    }

    /// "0.3012 ± 1.2 %" or the fine value with a reason why it cannot be extrapolated.
    static func summary(_ estimate: CFDRichardsonExtrapolation, name: String) -> String {
        guard let value = estimate.extrapolated else {
            return L("\(name): no extrapolation (\(estimate.convergence.title.lowercased()) convergence); fine mesh \(String(format: "%.4f", estimate.fine)).")
        }
        guard let gci = estimate.gciFine else {
            return L("\(name) ≈ \(String(format: "%.4f", value)) (h → 0)")
        }
        return L("\(name) ≈ \(String(format: "%.4f", value)) (h → 0) · fine mesh \(String(format: "%.4f", estimate.fine)) ± \(String(format: "%.1f %%", gci * 100))")
    }

    var csv: String {
        var lines = ["quantity,coarse,medium,fine,r21,r32,convergence,observed_order,order_used,extrapolated,gci_fine,asymptotic_ratio"]
        func number(_ value: Double?) -> String { value.map { String(format: "%.6g", $0) } ?? "" }
        for (name, estimate) in [("cd", cd), ("cl", cl)] {
            guard let estimate else { continue }
            lines.append([
                name, number(estimate.coarse), number(estimate.medium), number(estimate.fine),
                number(estimate.ratio21), number(estimate.ratio32), "\(estimate.convergence)",
                number(estimate.observedOrder), number(estimate.order), number(estimate.extrapolated),
                number(estimate.gciFine), number(estimate.asymptoticRatio),
            ].joined(separator: ","))
        }
        return lines.joined(separator: "\n") + "\n"
    }
}

/// Pitches the case STL nose-up about its centroid. Freestream, drag and lift
/// directions stay as they are, so lift and drag remain wind axes.
enum CFDStudyGeometry {
    static func rotateCaseSTL(
        caseURL: URL, angleOfAttackDegrees: Double, flowDirection: CFDFlowDirection, upDirection: CFDUpDirection? = nil
    ) throws {
        try CFDBodyPose(pitchDegrees: angleOfAttackDegrees, flowDirection: flowDirection,
                        upDirection: (upDirection ?? .automatic(for: flowDirection)).resolved(for: flowDirection)).apply(caseURL: caseURL)
    }

    static func rotate(
        _ triangles: [STLIntegrity.Triangle],
        angleOfAttackDegrees: Double,
        flowDirection: CFDFlowDirection,
        upDirection: CFDUpDirection? = nil,
        centre fixedCentre: SIMD3<Double>? = nil
    ) -> [STLIntegrity.Triangle] {
        let axes = CFDPressureSection.Axes(flowDirection: flowDirection, upDirection: upDirection)
        var flow = SIMD3<Double>(repeating: 0)
        flow[axes.flow] = axes.flowSign
        var up = SIMD3<Double>(repeating: 0)
        up[axes.vertical] = axes.verticalSign
        var low = triangles[0].0, high = triangles[0].0
        for (a, b, c) in triangles {
            low = simd_min(low, simd_min(a, simd_min(b, c)))
            high = simd_max(high, simd_max(a, simd_max(b, c)))
        }
        let centre = fixedCentre ?? (low + high) / 2
        let alpha = angleOfAttackDegrees * .pi / 180
        let (cosA, sinA) = (cos(alpha), sin(alpha))
        func turn(_ p: SIMD3<Double>) -> SIMD3<Double> {
            let r = p - centre
            let s = simd_dot(r, flow), h = simd_dot(r, up)
            let rest = r - s * flow - h * up
            // Nose-up: the upstream end (s < 0) rises.
            return centre + rest + (s * cosA + h * sinA) * flow + (h * cosA - s * sinA) * up
        }
        return triangles.map { (turn($0.0), turn($0.1), turn($0.2)) }
    }
}
