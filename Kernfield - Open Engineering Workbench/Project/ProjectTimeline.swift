//
//  ProjectTimeline.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation

/// One step in a project's history: a geometry version, a mesh, a solver run,
/// a study job or an export, with its key figures.
struct TimelineEntry: Codable, Equatable, Identifiable, Sendable {
    enum Kind: String, Codable, Sendable {
        case geometry, caseCreated, mesh, cfdRun, femRun, topoRun, rocketSizing, rocketRun, queueJob, export, report
    }

    enum Outcome: String, Codable, Sendable {
        case success, failed, diverged, cancelled, info
    }

    var id: String
    var date: Date
    var kind: Kind
    /// Companion tab: cfd, fem, rocket, topo, geometry or general.
    var module: String
    var title: String
    var detail: String = ""
    var outcome: Outcome = .info
    var figures: [ComputeFigure] = []
    var casePath: String? = nil
    /// Path relative to the project's `exports/` folder, for exported files.
    var exportPath: String? = nil
    /// True for entries written while Kernfield ran; false for entries
    /// reconstructed from files (geometry, case timing, exports).
    var isRecorded: Bool = true

    var kindTitle: String {
        switch kind {
        case .geometry: return L("Geometry")
        case .caseCreated: return L("Case")
        case .mesh: return L("Mesh")
        case .cfdRun: return L("CFD run")
        case .femRun: return L("FEM run")
        case .topoRun: return L("Topology run")
        case .rocketSizing: return L("Rocket sizing")
        case .rocketRun: return L("Jet simulation")
        case .queueJob: return L("Queue job")
        case .export: return L("Export")
        case .report: return L("Report")
        }
    }
}

/// `timeline.json` inside the `.kernfield` bundle: append-only, newest last.
enum ProjectTimelineStore {
    static let fileName = "timeline.json"
    static let maximumEntries = 3_000

    static func url(bundle: URL) -> URL {
        bundle.appendingPathComponent(fileName)
    }

    static func load(bundle: URL) -> [TimelineEntry] {
        guard let data = try? Data(contentsOf: url(bundle: bundle)) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([TimelineEntry].self, from: data)) ?? []
    }

    static func append(_ entry: TimelineEntry, bundle: URL) {
        var entries = load(bundle: bundle)
        guard !entries.contains(where: { $0.id == entry.id }) else { return }
        entries.append(entry)
        if entries.count > maximumEntries { entries.removeFirst(entries.count - maximumEntries) }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(entries) else { return }
        try? data.write(to: url(bundle: bundle), options: .atomic)
    }
}

/// Builds the full timeline: recorded entries plus what existing files tell
/// about earlier work (geometry files, per-case timing, exports).
enum ProjectTimelineBuilder {
    static func module(forModuleID moduleID: String) -> String {
        if moduleID.hasPrefix("cfd") { return "cfd" }
        if moduleID.hasPrefix("fem") { return "fem" }
        if moduleID.hasPrefix("propulsion") { return "rocket" }
        if moduleID.hasPrefix("topo") { return "topo" }
        return "general"
    }

    static func modificationDate(_ url: URL) -> Date? {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    }

    /// Cell count from a checkMesh log ("    cells:            182340").
    static func cellCount(checkMeshLog: String) -> Int? {
        for line in checkMeshLog.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("cells:"), let value = Int(trimmed.dropFirst(6).trimmingCharacters(in: .whitespaces)) {
                return value
            }
        }
        return nil
    }

    static func derived(project: EngineeringProject, bundle: URL?) -> [TimelineEntry] {
        var entries: [TimelineEntry] = []
        if let bundle {
            for reference in project.geometryReferences {
                let url = reference.relativePath.hasPrefix("/")
                    ? URL(fileURLWithPath: reference.relativePath)
                    : bundle.appendingPathComponent(reference.relativePath)
                guard let date = modificationDate(url) else { continue }
                entries.append(TimelineEntry(
                    id: "geometry:\(reference.id.uuidString)", date: date, kind: .geometry, module: "geometry",
                    title: reference.displayName,
                    detail: reference.masterRelativePath != nil ? L("STEP master with STL work mesh") : (reference.formatHint ?? ""),
                    isRecorded: false
                ))
            }
        }

        for analysis in project.analyses {
            guard let casePath = analysis.resolvedCasePath else { continue }
            let module = module(forModuleID: analysis.moduleID)
            let caseName = URL(fileURLWithPath: casePath).lastPathComponent
            for timing in ComputeTimingStore.load(casePath: casePath) {
                let outcome: TimelineEntry.Outcome = timing.succeeded ? .success : .failed
                let duration = ComputeFigure(label: L("Duration"), value: durationText(timing.durationSeconds))
                let base = "timing:\(casePath):\(timing.stage):\(Int(timing.finishedAt.timeIntervalSince1970))"
                switch timing.stage {
                case "Case preparation", "FEM case preparation":
                    entries.append(TimelineEntry(id: base, date: timing.finishedAt, kind: .caseCreated, module: module,
                                                 title: caseName, outcome: outcome, casePath: casePath, isRecorded: false))
                case "checkMesh", "gmsh volume mesh", "Voxel mesh reuse":
                    var figures = [duration]
                    if timing.stage == "checkMesh",
                       let log = try? String(contentsOf: URL(fileURLWithPath: casePath).appendingPathComponent("log.checkMesh"), encoding: .utf8),
                       let cells = cellCount(checkMeshLog: log) {
                        figures.insert(ComputeFigure(label: L("Cells"), value: cells.formatted()), at: 0)
                    }
                    entries.append(TimelineEntry(id: base, date: timing.finishedAt, kind: .mesh, module: module,
                                                 title: caseName, outcome: outcome, figures: figures, casePath: casePath, isRecorded: false))
                case "OpenFOAM solver", "CalculiX solver":
                    entries.append(TimelineEntry(id: base, date: timing.finishedAt, kind: module == "fem" ? .femRun : .cfdRun, module: module,
                                                 title: caseName, outcome: outcome, figures: [duration], casePath: casePath, isRecorded: false))
                default:
                    continue
                }
            }
        }

        if let bundle {
            let exports = bundle.appendingPathComponent(ProjectExportNaming.exportsFolderName, isDirectory: true)
            for file in CompanionFiles.list(root: exports, limit: 400) where file.kind == "video" || file.kind == "report" {
                let isReport = file.kind == "report" && file.name.lowercased().contains("report")
                let module = file.path.split(separator: "/").first.map { folder -> String in
                    switch folder {
                    case "CFD": return "cfd"
                    case "FEM": return "fem"
                    case "Rocket": return "rocket"
                    case "Topo-Opt": return "topo"
                    default: return "general"
                    }
                } ?? "general"
                entries.append(TimelineEntry(
                    id: "export:\(file.path)", date: file.modifiedAt, kind: isReport ? .report : .export, module: module,
                    title: file.name, detail: file.path, exportPath: file.path, isRecorded: false
                ))
            }
        }
        return entries
    }

    /// Recorded entries win: a reconstructed solver/mesh entry of the same case
    /// within ten minutes of a recorded one is the same event.
    static func merged(recorded: [TimelineEntry], derived: [TimelineEntry]) -> [TimelineEntry] {
        var result = recorded
        let ids = Set(recorded.map(\.id))
        for entry in derived where !ids.contains(entry.id) {
            let duplicate = recorded.contains { other in
                other.casePath != nil && other.casePath == entry.casePath && other.kind == entry.kind
                    && abs(other.date.timeIntervalSince(entry.date)) < 600
            }
            if !duplicate { result.append(entry) }
        }
        return result.sorted { $0.date > $1.date }
    }

    /// Recorded plus reconstructed entries of a project, newest first.
    static func full(project: EngineeringProject, bundle: URL?, limit: Int = 400) -> [TimelineEntry] {
        let recorded = bundle.map { ProjectTimelineStore.load(bundle: $0) } ?? []
        return Array(merged(recorded: recorded, derived: derived(project: project, bundle: bundle)).prefix(limit))
    }

    static func durationText(_ seconds: Double) -> String {
        Duration.seconds(max(0, seconds)).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated))
    }
}
