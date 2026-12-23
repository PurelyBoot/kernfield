//
//  OpenFOAMTutorialProgress.swift
//  Kernfield - Open Engineering Workbench
//
//  What an Allrun script has done so far and what came out, read from the
//  files it leaves behind: its own log names every program it starts, each
//  program writes log.<name>. Pure parsing, so it can be tested without a VM.
//

import Foundation

struct OpenFOAMTutorialProgress: Equatable, Sendable {
    enum StepState: String, Equatable, Sendable { case pending, running, done, failed, interrupted, reused }

    struct Step: Identifiable, Equatable, Sendable {
        let id: Int
        /// Program name, e.g. `blockMesh`.
        let name: String
        var state: StepState
        var seconds: Double?
        /// MPI processes, nil for a serial program.
        var processes: Int?
        var logPath: String?
    }

    struct Figure: Identifiable, Equatable, Sendable {
        let label: String
        let value: String
        var id: String { label }
    }

    enum Outcome: String, Codable, Equatable, Sendable { case notRun, running, finished, failed, stopped, interrupted }

    var steps: [Step] = []
    var outcome: Outcome = .notRun
    /// Simulated time (or iteration) reached by the flow solver.
    var latestTime: Double?
    var endTime: Double?
    /// deltaT 1 with whole-number times: iterations of a steady solve.
    var countsIterations = false
    var residuals = SolverResidualSeries()
    var figures: [Figure] = []
    /// First lines of the error, as OpenFOAM reports it.
    var errorText: String?
    /// End of the log of the running or last program.
    var lastLines: [String] = []

    var currentStep: Step? { steps.first { $0.state == .running } }
    var failedStep: Step? { steps.first { $0.state == .failed || $0.state == .interrupted } }

    var solverFraction: Double? {
        guard let latestTime, let endTime, endTime > 0 else { return nil }
        return min(1, max(0, latestTime / endTime))
    }

    /// Finished programs count in full, the flow solver by its simulated time.
    var fraction: Double {
        guard !steps.isEmpty else { return 0 }
        if outcome == .finished { return 1 }
        // The solver usually takes most of the time, so the others share 20 %.
        let solverIndex = steps.lastIndex { Self.isSolver($0.name) }
        let others = max(1, steps.count - (solverIndex == nil ? 0 : 1))
        let share = solverIndex == nil ? 1.0 : 0.2
        var sum = 0.0
        for (index, step) in steps.enumerated() {
            if index == solverIndex {
                sum += (1 - share) * (step.state == .done || step.state == .reused ? 1 : (step.state == .pending ? 0 : solverFraction ?? 0))
            } else if step.state == .done || step.state == .reused {
                sum += share / Double(others)
            }
        }
        return min(0.99, sum)
    }

    // MARK: Files

    static let allrunLogName = "log.kernfield.Allrun"
    static let fieldLogName = "log.kernfield.fields"
    static let recordName = ".kernfield-tutorial-run.json"

    /// How the last run in Kernfield ended; the logs alone cannot tell a stop from a crash.
    struct Record: Codable, Equatable, Sendable {
        var startedAt: Date
        var endedAt: Date?
        var outcome: Outcome

        static func load(caseURL: URL) -> Record? {
            guard let data = try? Data(contentsOf: caseURL.appendingPathComponent(recordName)) else { return nil }
            return try? JSONDecoder().decode(Record.self, from: data)
        }

        func save(caseURL: URL) {
            try? JSONEncoder().encode(self).write(to: caseURL.appendingPathComponent(recordName), options: .atomic)
        }
    }

    /// `isRunning`: this Kernfield is running the script now.
    static func read(caseURL: URL, isRunning: Bool) -> OpenFOAMTutorialProgress {
        var progress = OpenFOAMTutorialProgress()
        let planned = plannedPrograms(caseURL: caseURL)
        let allrunLog = readTail(caseURL.appendingPathComponent(allrunLogName), maxBytes: 262_144)
        let starts = startedPrograms(inAllrunLog: allrunLog)
        let record = Record.load(caseURL: caseURL)
        guard !starts.isEmpty || isRunning || record != nil else {
            progress.steps = planned.enumerated().map { Step(id: $0.offset, name: $0.element, state: .pending) }
            return progress
        }

        var seen: [String: Int] = [:]
        var solverSummary: SolverLogSummary?
        for (index, start) in starts.enumerated() {
            let folder = localFolder(forRemotePath: start.path, caseURL: caseURL)
            let key = folder.path + "|" + start.name
            let occurrence = seen[key, default: 0]
            seen[key] = occurrence + 1
            let log = logFile(for: start.name, in: folder, occurrence: occurrence)
            let tail = log.map { readTail($0, maxBytes: 16_384) } ?? ""
            let isLast = index == starts.count - 1
            var state: StepState = start.reused ? .reused : .done
            if !start.reused {
                if hasFatalError(tail) {
                    state = .failed
                } else if isLast, !hasEnded(tail) {
                    if isRunning { state = .running } else {
                        switch record?.outcome {
                        case .finished: state = .done
                        case .failed: state = .failed
                        default: state = .interrupted
                        }
                    }
                }
            }
            progress.steps.append(Step(
                id: index, name: start.name, state: state, seconds: log.flatMap { duration(of: $0, isRunning: state == .running) },
                processes: start.processes, logPath: log?.path
            ))
            if let log {
                let summary = SolverLogParser.parse(readTail(log, maxBytes: 4_194_304))
                if !summary.steps.isEmpty, !summary.residuals.isEmpty || isSolver(start.name) { solverSummary = summary }
            }
        }

        progress.outcome = {
            if isRunning { return .running }
            // The exit code of Allrun is that of its last command only.
            if progress.steps.contains(where: { $0.state == .failed }) { return .failed }
            if let outcome = record?.outcome, outcome != .running { return outcome }
            if progress.steps.contains(where: { $0.state == .interrupted }) || record?.outcome == .running { return .interrupted }
            return .finished
        }()
        // A log shared by two starts spans everything between them.
        let logUses = Dictionary(grouping: progress.steps.compactMap(\.logPath), by: { $0 }).mapValues(\.count)
        for index in progress.steps.indices where progress.steps[index].logPath.map({ logUses[$0, default: 0] > 1 }) == true {
            progress.steps[index].seconds = nil
        }
        if progress.outcome != .finished {
            let started = Set(starts.map(\.name))
            for name in planned where !started.contains(name) {
                progress.steps.append(Step(id: progress.steps.count, name: name, state: .pending))
            }
        }

        let control = controlTimes(caseURL: caseURL)
        progress.endTime = control.endTime
        progress.countsIterations = control.deltaT == 1
        progress.latestTime = solverSummary?.lastTime
        progress.residuals = solverSummary?.residuals ?? SolverResidualSeries()

        let shown = progress.failedStep ?? progress.currentStep ?? progress.steps.last { $0.logPath != nil }
        let shownText = shown?.logPath.map { readTail(URL(fileURLWithPath: $0), maxBytes: 16_384) } ?? allrunLog
        progress.lastLines = shownText.split(whereSeparator: \.isNewline).suffix(12).map(String.init)
        if progress.outcome == .failed { progress.errorText = errorExcerpt(shownText) ?? errorExcerpt(allrunLog) ?? progress.lastLines.joined(separator: "\n") }
        progress.figures = resultFigures(caseURL: caseURL, progress: progress)
        return progress
    }

    // MARK: Parsing

    struct Start: Equatable, Sendable {
        let name: String
        let path: String
        var processes: Int?
        /// "already run": the program was skipped because its log existed.
        var reused = false
    }

    /// `Running X on PATH`, `Running X in parallel on PATH using N processes`
    /// and `X already run on PATH: remove log file …`.
    static func startedPrograms(inAllrunLog text: String) -> [Start] {
        text.split(whereSeparator: \.isNewline).compactMap { raw in
            let line = String(raw)
            if line.hasPrefix("Running ") {
                var rest = line.dropFirst("Running ".count)
                var processes: Int?
                if let range = rest.range(of: " using ", options: .backwards), rest.hasSuffix(" processes") {
                    processes = Int(rest[range.upperBound...].dropLast(" processes".count))
                    rest = rest[..<range.lowerBound]
                }
                guard let range = rest.range(of: " in parallel on ") ?? rest.range(of: " on ") else { return nil }
                return Start(name: programName(rest[..<range.lowerBound]), path: String(rest[range.upperBound...]), processes: processes)
            }
            guard let range = line.range(of: " already run on ") else { return nil }
            let path = line[range.upperBound...].components(separatedBy: ": remove").first ?? ""
            return Start(name: programName(line[..<range.lowerBound]), path: path, reused: true)
        }
    }

    /// Programs named in Allrun (and in Allmesh when Allrun calls it), once each.
    static func plannedPrograms(caseURL: URL) -> [String] {
        func text(_ name: String) -> String {
            (try? String(contentsOf: caseURL.appendingPathComponent(name), encoding: .utf8)) ?? ""
        }
        var result: [String] = []
        for line in text("Allrun").split(whereSeparator: \.isNewline) {
            let isComment = line.trimmingCharacters(in: .whitespaces).hasPrefix("#")
            if !isComment, line.contains("./Allmesh") {
                result += plannedPrograms(inScript: text("Allmesh"))
            } else {
                result += plannedPrograms(inScript: String(line))
            }
        }
        var known = Set<String>()
        return result.filter { known.insert($0).inserted }
    }

    static func plannedPrograms(inScript text: String) -> [String] {
        text.split(whereSeparator: \.isNewline).compactMap { line in
            let words = line.split(whereSeparator: \.isWhitespace).map(String.init)
            guard words.first?.hasPrefix("#") != true,
                  let call = words.firstIndex(where: { $0 == "runApplication" || $0 == "runParallel" }) else { return nil }
            var index = call + 1
            while index < words.count, words[index].hasPrefix("-") {
                index += ["-s", "-suffix", "-n", "-np"].contains(words[index]) ? 2 : 1
            }
            guard index < words.count else { return nil }
            if words[index].contains("getApplication") { return "foamRun" }
            return words[index].hasPrefix("$") ? nil : programName(words[index][...])
        }
    }

    private static func programName(_ text: Substring) -> String {
        text.split(separator: "/").last.map(String.init) ?? String(text)
    }

    static func isSolver(_ name: String) -> Bool {
        name.hasSuffix("Foam") && name != "potentialFoam" || ["foamRun", "foamMultiRun"].contains(name)
    }

    static func hasEnded(_ text: String) -> Bool {
        text.split(whereSeparator: \.isNewline).suffix(6).contains { ["End", "Finalising parallel run"].contains($0.trimmingCharacters(in: .whitespaces)) }
    }

    static func hasFatalError(_ text: String) -> Bool { errorExcerpt(text) != nil }

    static func errorExcerpt(_ text: String) -> String? {
        let lines = text.split(whereSeparator: \.isNewline).map(String.init)
        guard let start = lines.firstIndex(where: { line in
            line.contains("FOAM FATAL") || line.contains("command not found") || line.contains("not enough slots")
                || (line.contains("Floating point exception") && !line.contains("sigFpe") && !line.contains("trapping"))
        }) else { return nil }
        return lines[start...].prefix(8).joined(separator: "\n")
    }

    /// Last cell count a mesh program reported (`nCells: 12`, `cells: 12`, `cells:12`).
    static func cellCount(in text: String) -> Int? {
        var result: Int?
        for line in text.split(whereSeparator: \.isNewline) {
            guard let range = line.range(of: "ells:") else { continue }
            let before = line[..<range.lowerBound]
            guard before.hasSuffix("c") || before.hasSuffix("C") else { continue }
            let digits = line[range.upperBound...].drop(while: \.isWhitespace).prefix(while: \.isNumber)
            if let value = Int(digits) { result = value }
        }
        return result
    }

    static func controlTimes(caseURL: URL) -> (endTime: Double?, deltaT: Double?) {
        let text = (try? String(contentsOf: caseURL.appendingPathComponent("system/controlDict"), encoding: .utf8)) ?? ""
        func entry(_ name: String) -> Double? {
            for line in text.split(whereSeparator: \.isNewline) {
                let words = line.split(whereSeparator: { $0.isWhitespace || $0 == ";" })
                if words.count >= 2, words[0] == name { return Double(words[1]) }
            }
            return nil
        }
        return (entry("endTime"), entry("deltaT"))
    }

    // MARK: Results

    private static func resultFigures(caseURL: URL, progress: OpenFOAMTutorialProgress) -> [Figure] {
        var figures: [Figure] = []
        let meshLogs = progress.steps.filter { ["blockMesh", "snappyHexMesh", "checkMesh", "extrudeMesh", "refineMesh"].contains($0.name) && $0.state == .done }
        let cells = meshLogs.compactMap(\.logPath).compactMap { cellCount(in: readTail(URL(fileURLWithPath: $0), maxBytes: 262_144)) }.last
        if let cells { figures.append(Figure(label: L("Cells"), value: cells.formatted())) }
        if let time = progress.latestTime {
            let end = progress.endTime.map { " / " + format($0) } ?? ""
            figures.append(progress.countsIterations
                           ? Figure(label: L("Iterations"), value: progress.endTime.map { L("\(format(time)) of at most \(format($0))") } ?? format(time))
                           : Figure(label: L("Simulated time"), value: format(time) + end + " s"))
        }
        let fields = fieldExtremes(inLog: readTail(caseURL.appendingPathComponent(fieldLogName), maxBytes: 65_536))
        for field in fields.names {
            let unit = unit(ofField: field, caseURL: caseURL)
            let text: String
            if let magnitude = fields.magnitude[field] {
                text = L("up to \(format(magnitude))")
            } else if let low = fields.minimum[field], let high = fields.maximum[field] {
                text = L("\(format(low)) to \(format(high))")
            } else { continue }
            figures.append(Figure(label: fieldTitle(field), value: unit.isEmpty ? text : text + " " + unit))
        }
        return figures
    }

    struct FieldExtremes: Equatable, Sendable {
        var names: [String] = []
        var minimum: [String: Double] = [:]
        var maximum: [String: Double] = [:]
        var magnitude: [String: Double] = [:]
    }

    /// `min(all) of p = -9 at location …`, `max(all) of …`, `maxMag(all) of U = …`.
    static func fieldExtremes(inLog text: String) -> FieldExtremes {
        var result = FieldExtremes()
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard let of = line.range(of: "(all) of "), let equals = line.range(of: " = ") else { continue }
            let name = String(line[of.upperBound..<equals.lowerBound])
            guard let value = line[equals.upperBound...].split(separator: " ").first.flatMap({ Double($0) }), value.isFinite else { continue }
            switch line[..<of.lowerBound] {
            case "min": result.minimum[name] = value
            case "max": result.maximum[name] = value
            case "maxMag": result.magnitude[name] = value
            default: continue
            }
            if !result.names.contains(name) { result.names.append(name) }
        }
        return result
    }

    static func fieldTitle(_ field: String) -> String {
        switch field {
        case "U": return L("Velocity")
        case "p": return L("Pressure p")
        case "p_rgh": return L("Pressure without hydrostatic share p_rgh")
        case "T": return L("Temperature")
        default: return field.hasPrefix("alpha.") ? L("Volume fraction \(String(field.dropFirst(6)))") : field
        }
    }

    /// Unit from the `dimensions` entry of the field file in the start folder.
    private static func unit(ofField field: String, caseURL: URL) -> String {
        for folder in ["0", "0.orig", "processor0/0"] {
            guard let handle = try? FileHandle(forReadingFrom: caseURL.appendingPathComponent(folder).appendingPathComponent(field)) else { continue }
            defer { try? handle.close() }
            let text = String(decoding: (try? handle.read(upToCount: 4096)) ?? Data(), as: UTF8.self)
            if let unit = unit(inFieldHeader: text) { return unit }
        }
        return ""
    }

    static func unit(inFieldHeader text: String) -> String? {
        guard let start = text.range(of: "dimensions"), let open = text[start.upperBound...].firstIndex(of: "["),
              let close = text[open...].firstIndex(of: "]") else { return nil }
        let content = text[text.index(after: open)..<close]
        let exponents = content.split(separator: " ").compactMap { Int($0) }
        guard exponents.count >= 4 else { return nil }
        switch Array(exponents.prefix(4)) {
        case [0, 1, -1, 0]: return "m/s"
        case [0, 2, -2, 0]: return "m²/s²"
        case [1, -1, -2, 0]: return "Pa"
        case [0, 0, 0, 1]: return "K"
        default: return ""
        }
    }

    static func format(_ value: Double) -> String { String(format: "%.4g", value) }

    // MARK: Helpers

    /// Folder on the Mac for a path the script printed: everything after the case folder's name.
    static func localFolder(forRemotePath path: String, caseURL: URL) -> URL {
        let parts = path.split(separator: "/").map(String.init)
        guard let index = parts.lastIndex(of: caseURL.lastPathComponent) else { return caseURL }
        return parts[(index + 1)...].filter { $0 != ".." && $0 != "." }.reduce(caseURL) { $0.appendingPathComponent($1, isDirectory: true) }
    }

    /// `log.<name>` or `log.<name>.<suffix>`; repeated programs in order of creation.
    private static func logFile(for name: String, in folder: URL, occurrence: Int) -> URL? {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        let logs = names.filter { $0 == "log.\(name)" || $0.hasPrefix("log.\(name).") }
            .map { folder.appendingPathComponent($0) }
            .sorted { (created($0), $0.lastPathComponent) < (created($1), $1.lastPathComponent) }
        return logs.isEmpty ? nil : logs[min(occurrence, logs.count - 1)]
    }

    private static func created(_ url: URL) -> Date {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.creationDate] as? Date) ?? .distantPast
    }

    private static func duration(of log: URL, isRunning: Bool) -> Double? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: log.path),
              let start = attributes[.creationDate] as? Date, let end = attributes[.modificationDate] as? Date else { return nil }
        return max(0, (isRunning ? Date() : end).timeIntervalSince(start))
    }

    private static func readTail(_ url: URL, maxBytes: Int) -> String {
        OpenFOAMMeshPipeline.readLogTail(at: url, maxBytes: maxBytes)
    }
}

/// One line per OpenFOAM program: what it does, for people who do not know it.
enum OpenFOAMProgramGuide {
    static func purpose(of name: String) -> String? {
        switch name {
        case "blockMesh": return L("Builds the background mesh from blocks")
        case "surfaceFeatures": return L("Finds the sharp edges of the geometry")
        case "snappyHexMesh": return L("Fits the mesh to the geometry")
        case "extrudeMesh": return L("Pulls the mesh into the third direction")
        case "refineMesh": return L("Splits cells for a finer mesh")
        case "mirrorMesh": return L("Mirrors the mesh")
        case "checkMesh": return L("Checks the quality of the mesh")
        case "topoSet", "createZones", "setSet": return L("Marks zones in the mesh")
        case "createBaffles", "splitBaffles": return L("Prepares internal walls and sliding surfaces")
        case "createNonConformalCouples": return L("Couples the rotating and the fixed mesh")
        case "splitMeshRegions": return L("Separates the mesh into regions, e.g. fluid and solid")
        case "renumberMesh": return L("Sorts the cells so the solver runs faster")
        case "decomposePar": return L("Splits the case for several processor cores")
        case "reconstructPar": return L("Joins the results of the processor cores")
        case "setFields": return L("Sets the starting state, e.g. where the water is")
        case "mapFields", "mapFieldsPar": return L("Copies a result onto another mesh as starting state")
        case "potentialFoam": return L("Estimates a first flow field")
        case "foamPostProcess", "postProcess": return L("Evaluates the result")
        case "foamToVTK": return L("Exports the result for ParaView")
        default: return OpenFOAMTutorialProgress.isSolver(name) ? L("Computes the flow") : nil
        }
    }

    /// Topic of a tutorial from the first folder of its path.
    static func topic(of path: String) -> String? {
        switch path.split(separator: "/").first.map(String.init) ?? "" {
        case "incompressibleFluid", "legacy": return L("Flow at constant density, e.g. water or slow air")
        case "fluid", "isothermalFluid": return L("Flow of a compressible gas, often with heat")
        case "shockFluid": return L("Supersonic flow with shocks")
        case "incompressibleVoF", "compressibleVoF", "incompressibleMultiphaseVoF", "compressibleMultiphaseVoF":
            return L("Two or more fluids with a free surface, e.g. water and air")
        case "multiphaseEuler", "incompressibleDriftFlux": return L("Mixtures of phases, e.g. bubbles or particles in a fluid")
        case "incompressibleDenseParticleFluid": return L("Flow with many particles")
        case "multicomponentFluid", "XiFluid": return L("Mixtures and combustion")
        case "multiRegion": return L("Heat between fluid and solid")
        case "solidDisplacement": return L("Deformation of a solid")
        case "potentialFoam": return L("Potential flow, i.e. without friction")
        case "mesh": return L("Meshing only, without a flow calculation")
        case "film": return L("Thin liquid films")
        default: return nil
        }
    }
}
