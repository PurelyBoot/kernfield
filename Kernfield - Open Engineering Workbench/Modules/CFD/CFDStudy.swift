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
    case inletVelocity
    case cellSize

    var id: String { rawValue }

    var title: String {
        switch self {
        case .angleOfAttack: return L("Angle of attack")
        case .inletVelocity: return L("Inlet velocity")
        case .cellSize: return L("Cell size")
        }
    }

    var unit: String {
        switch self {
        case .angleOfAttack: return "°"
        case .inletVelocity: return "m/s"
        case .cellSize: return "mm"
        }
    }
}

enum CFDStudyKind: Codable, Equatable, Sendable {
    case parameter(CFDStudyParameter)
    /// Coarse / medium / fine with refinement ratio √2 in cell size.
    case meshIndependence
    /// Single runs with the current settings (overnight queue).
    case queue

    var title: String {
        switch self {
        case .parameter(let parameter): return L("Parameter study · \(parameter.title)")
        case .meshIndependence: return L("Mesh independence study")
        case .queue: return L("Queue")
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

    var status: CFDStudyJobStatus = .queued
    var casePath: String?
    var cd: Double?
    var cl: Double?
    var cells: Int?
    var message: String?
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
            case .inletVelocity: job.inletVelocity = value
            case .cellSize: job.cellSizeMillimetres = value
            }
            return job
        }
        return CFDStudy(name: name, kind: .parameter(parameter), jobs: jobs)
    }

    static let meshRefinementRatio = 2.0.squareRoot()

    /// Fine is the current cell size; medium and coarse are √2 and 2 × larger.
    static func meshIndependence(baseCellSizeMillimetres base: Double, name: String) -> CFDStudy {
        let levels = [(L("Coarse"), 2.0), (L("Medium"), meshRefinementRatio), (L("Fine"), 1.0)]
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
        var lines = ["label,value,status,cells,cd,cl,case"]
        for job in jobs {
            let fields = [
                job.label, Self.format(job.value), job.status.rawValue,
                job.cells.map(String.init) ?? "", job.cd.map { String(format: "%.6f", $0) } ?? "",
                job.cl.map { String(format: "%.6f", $0) } ?? "", job.casePath ?? "",
            ]
            lines.append(fields.map { $0.contains(",") ? "\"\($0)\"" : $0 }.joined(separator: ","))
        }
        return lines.joined(separator: "\n") + "\n"
    }
}

/// Grid convergence after Roache: observed order, Richardson extrapolation and
/// the grid convergence index (GCI, safety factor 1.25) of the fine mesh.
struct CFDMeshIndependence: Equatable, Sendable {
    var coarse: Double
    var medium: Double
    var fine: Double
    var ratio: Double

    /// |fine − medium| / |fine|.
    var relativeChange: Double { abs(fine - medium) / max(abs(fine), 1e-12) }

    /// Monotone convergence: the change shrinks from coarse→medium to medium→fine.
    var isMonotone: Bool {
        let e32 = medium - coarse, e21 = fine - medium
        return e32 != 0 && e21 / e32 > 0 && abs(e21) < abs(e32)
    }

    var observedOrder: Double? {
        guard isMonotone else { return nil }
        return log(abs((coarse - medium) / (medium - fine))) / log(ratio)
    }

    var extrapolated: Double? {
        observedOrder.map { fine + (fine - medium) / (pow(ratio, $0) - 1) }
    }

    /// Relative uncertainty band of the fine-mesh value.
    var gci: Double? {
        observedOrder.map { 1.25 * relativeChange / (pow(ratio, $0) - 1) }
    }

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
        self.coarse = coarse
        self.medium = medium
        self.fine = fine
        self.ratio = ratio
    }

    /// From a finished mesh study (jobs in coarse, medium, fine order).
    init?(study: CFDStudy) {
        guard study.kind == .meshIndependence else { return nil }
        let values = study.jobs.compactMap { $0.status == .done ? $0.cd : nil }
        guard values.count == 3 else { return nil }
        self.init(coarse: values[0], medium: values[1], fine: values[2])
    }
}

/// Pitches the case STL nose-up about its centroid. Freestream, drag and lift
/// directions stay as they are, so lift and drag remain wind axes.
enum CFDStudyGeometry {
    static func rotateCaseSTL(caseURL: URL, angleOfAttackDegrees: Double, flowDirection: CFDFlowDirection) throws {
        guard angleOfAttackDegrees != 0 else { return }
        let folder = caseURL.appendingPathComponent("constant/triSurface", isDirectory: true)
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension.lowercased() == "stl" }
        for url in files {
            let triangles = try STLIntegrity.readASCII(url)
            guard !triangles.isEmpty else { continue }
            let rotated = rotate(triangles, angleOfAttackDegrees: angleOfAttackDegrees, flowDirection: flowDirection)
            try STLIntegrity.writeASCII(rotated, name: url.deletingPathExtension().lastPathComponent, to: url)
        }
    }

    static func rotate(
        _ triangles: [STLIntegrity.Triangle],
        angleOfAttackDegrees: Double,
        flowDirection: CFDFlowDirection
    ) -> [STLIntegrity.Triangle] {
        let axes = CFDPressureSection.Axes(flowDirection: flowDirection)
        var flow = SIMD3<Double>(repeating: 0)
        flow[axes.flow] = axes.flowSign
        var up = SIMD3<Double>(repeating: 0)
        up[axes.vertical] = 1
        var low = triangles[0].0, high = triangles[0].0
        for (a, b, c) in triangles {
            low = simd_min(low, simd_min(a, simd_min(b, c)))
            high = simd_max(high, simd_max(a, simd_max(b, c)))
        }
        let centre = (low + high) / 2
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
