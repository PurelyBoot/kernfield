//
//  SolverRunMonitor.swift
//  Kernfield - Open Engineering Workbench
//
//  Live view of a running (or finished) OpenFOAM solve: force coefficients
//  from postProcessing/forceCoeffs*, wall-clock time per step from the solver
//  log, and a deliberately cautious trend assessment. Everything here is pure
//  parsing/analysis so it can be tested without a VM.
//

import Foundation

// MARK: - Force coefficients (all columns)

/// One row of a forceCoeffs file with every coefficient column it carries.
struct ForceCoefficientRow: Equatable, Sendable {
    let time: Double
    let values: [Double]
}

/// All coefficient columns of a forceCoeffs file, named from its header.
struct ForceCoefficientSeries: Equatable, Sendable {
    /// Column names after `Time`, e.g. `Cm, Cd, Cl, Cl(f), Cl(r)`.
    var components: [String] = []
    var rows: [ForceCoefficientRow] = []
    /// Rows that could not be read (wrong column count, text, …).
    var skippedLines = 0
    /// Rows whose time was not larger than the one before (after joining segments).
    var nonIncreasingTimes = 0
    var magUInf: Double?
    var referenceArea: Double?

    var isEmpty: Bool { rows.isEmpty }

    func values(of component: String) -> [(time: Double, value: Double)] {
        guard let index = components.firstIndex(of: component) else { return [] }
        return rows.compactMap { row in
            index < row.values.count ? (row.time, row.values[index]) : nil
        }
    }

    /// Main components the monitor plots, in a fixed order (identity colours stay stable).
    var plottedComponents: [String] {
        ["Cd", "Cl", "Cs", "Cm"].filter { components.contains($0) }
    }
}

enum ForceCoefficientSeriesParser {
    /// Reads a forceCoeffs `.dat` file. The header line `# Time Cm Cd Cl …`
    /// names the columns (OpenFOAM.org and .com order them differently);
    /// without a header the positional layout of the existing reader is assumed.
    static func parse(_ content: String) -> ForceCoefficientSeries {
        var series = ForceCoefficientSeries()
        var header: [String]?
        for rawLine in content.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            if line.hasPrefix("#") {
                let body = line.dropFirst().trimmingCharacters(in: .whitespaces)
                let tokens = body.split(whereSeparator: \.isWhitespace).map(String.init)
                if tokens.first == "Time", tokens.count >= 2 {
                    header = Array(tokens.dropFirst())
                } else if let (name, value) = headerScalar(body) {
                    if name == "magUInf" { series.magUInf = value }
                    if name == "Aref" { series.referenceArea = value }
                }
                continue
            }
            if line.hasPrefix("//") { continue }
            let tokens = line.split(whereSeparator: \.isWhitespace)
            let numbers = tokens.map { Double($0) }
            guard numbers.count >= 3, numbers.allSatisfy({ $0 != nil }) else {
                series.skippedLines += 1
                continue
            }
            let values = numbers.compactMap { $0 }
            if let header, values.count - 1 != header.count {
                series.skippedLines += 1
                continue
            }
            series.rows.append(ForceCoefficientRow(time: values[0], values: Array(values.dropFirst())))
        }
        if let header {
            series.components = header
        } else if let width = series.rows.first?.values.count {
            // Same assumption as ForceCoeffsReader: `Time Cm Cd Cl …` or `Time Cd Cl`.
            series.components = width >= 3
                ? ["Cm", "Cd", "Cl"] + (3..<width).map { "C\($0)" }
                : ["Cd", "Cl"]
        }
        return series
    }

    /// Later segments (continued runs) win where they overlap.
    static func joined(_ segments: [ForceCoefficientSeries]) -> ForceCoefficientSeries {
        guard var result = segments.last else { return ForceCoefficientSeries() }
        var rows: [ForceCoefficientRow] = []
        for (index, segment) in segments.enumerated() where segment.components == result.components {
            let nextStart = segments.dropFirst(index + 1).first { $0.components == result.components }?.rows.first?.time
            rows += segment.rows.filter { row in nextStart.map { row.time < $0 } ?? true }
        }
        result.rows = rows
        result.skippedLines = segments.map(\.skippedLines).reduce(0, +)
        result.nonIncreasingTimes = zip(rows, rows.dropFirst()).filter { $1.time <= $0.time }.count
        return result
    }

    private static func headerScalar(_ body: String) -> (String, Double)? {
        let parts = body.split(separator: ":", maxSplits: 1)
        guard parts.count == 2,
              let value = Double(parts[1].trimmingCharacters(in: .whitespaces)) else { return nil }
        return (parts[0].trimmingCharacters(in: .whitespaces), value)
    }
}

// MARK: - Solver log

struct SolverStepTiming: Equatable, Sendable {
    /// Simulation time (or iteration for steady solves).
    let time: Double
    /// Wall-clock CPU seconds spent on this step (`ExecutionTime` difference).
    let seconds: Double
}

/// One initial residual sample from an OpenFOAM linear-solver line.
struct SolverResidualSample: Equatable, Sendable {
    let time: Double
    let field: String
    let initialResidual: Double
}

/// Residual history extracted from a solver log for result charts.
struct SolverResidualSeries: Equatable, Sendable {
    var samples: [SolverResidualSample] = []

    var isEmpty: Bool { samples.isEmpty }

    /// Field names in first-seen order (stable chart colours).
    var fields: [String] {
        var seen: [String] = []
        for sample in samples where !seen.contains(sample.field) {
            seen.append(sample.field)
        }
        return seen
    }

    func samples(of field: String) -> [SolverResidualSample] {
        samples.filter { $0.field == field }
    }

    /// Prefer momentum/pressure/turbulence unknowns that actually appear.
    var plottedFields: [String] {
        let preferred = ["Ux", "Uy", "Uz", "U", "p", "p_rgh", "k", "omega", "epsilon", "nuTilda", "T"]
        let present = fields
        let ordered = preferred.filter { present.contains($0) }
        return ordered.isEmpty ? Array(present.prefix(6)) : ordered
    }
}

struct SolverCourantSample: Equatable, Sendable {
    let time: Double
    let maxCourant: Double
}

struct SolverLogSummary: Equatable, Sendable {
    var steps: [SolverStepTiming] = []
    var residuals = SolverResidualSeries()
    var courantHistory: [SolverCourantSample] = []
    var lastTime: Double?
    var maxCourant: Double?
    var fatalMessage: String?
    var containsNonFinite = false
    var finished = false
}

enum SolverLogParser {
    /// Reads `Time = …`, `ExecutionTime = … s`, `Courant Number … max: …`,
    /// initial residuals per field, fatal errors and NaN residuals from an OpenFOAM solver log.
    static func parse(_ text: String) -> SolverLogSummary {
        var summary = SolverLogSummary()
        var previousExecution: Double?
        var stepTime: Double?
        var pendingCourant: Double?
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("Time = ") {
                stepTime = leadingNumber(line.dropFirst("Time = ".count))
                if let stepTime {
                    summary.lastTime = stepTime
                    if let pending = pendingCourant {
                        summary.courantHistory.append(SolverCourantSample(time: stepTime, maxCourant: pending))
                        pendingCourant = nil
                    }
                }
            } else if line.hasPrefix("ExecutionTime = ") {
                guard let execution = leadingNumber(line.dropFirst("ExecutionTime = ".count)) else { continue }
                if let stepTime, let previousExecution, execution >= previousExecution {
                    summary.steps.append(SolverStepTiming(time: stepTime, seconds: execution - previousExecution))
                } else if let stepTime, previousExecution == nil {
                    // First step includes start-up (reading mesh/fields) — still the honest cost.
                    summary.steps.append(SolverStepTiming(time: stepTime, seconds: execution))
                }
                previousExecution = execution
                stepTime = nil
            } else if line.hasPrefix("Courant Number"), let range = line.range(of: "max:") {
                if let value = leadingNumber(line[range.upperBound...]) {
                    summary.maxCourant = value
                    pendingCourant = value
                    if let stepTime {
                        summary.courantHistory.append(SolverCourantSample(time: stepTime, maxCourant: value))
                        pendingCourant = nil
                    }
                } else if isNonFinite(line[range.upperBound...]) {
                    summary.containsNonFinite = true
                }
            } else if let residual = residualMatch(line), let stepTime {
                summary.residuals.samples.append(
                    SolverResidualSample(time: stepTime, field: residual.field, initialResidual: residual.value)
                )
            } else if line.contains("FOAM FATAL")
                        || (line.contains("Floating point exception") && !line.hasPrefix("sigFpe")) {
                summary.fatalMessage = summary.fatalMessage ?? line
            } else if line == "End" {
                summary.finished = true
            }
            if !summary.containsNonFinite,
               line.contains("Initial residual") || line.contains("Courant"),
               line.lowercased().contains("nan") {
                summary.containsNonFinite = true
            }
        }
        return summary
    }

    /// `… Solving for Ux, Initial residual = 1.2e-3, Final residual = …`
    private static func residualMatch(_ line: String) -> (field: String, value: Double)? {
        guard let solving = line.range(of: "Solving for ") else { return nil }
        let afterSolving = line[solving.upperBound...]
        guard let comma = afterSolving.firstIndex(of: ",") else { return nil }
        let field = afterSolving[..<comma].trimmingCharacters(in: .whitespaces)
        guard !field.isEmpty,
              let marker = line.range(of: "Initial residual = ") else { return nil }
        guard let value = leadingNumber(line[marker.upperBound...]), value > 0, value.isFinite else { return nil }
        return (field, value)
    }

    private static func leadingNumber<S: StringProtocol>(_ text: S) -> Double? {
        let token = text.trimmingCharacters(in: .whitespaces).prefix { !$0.isWhitespace && $0 != "," }
        var candidate = String(token)
        if candidate.hasSuffix("s"), candidate.count > 1 { candidate.removeLast() }
        guard let value = Double(candidate), value.isFinite else { return nil }
        return value
    }

    private static func isNonFinite<S: StringProtocol>(_ text: S) -> Bool {
        let token = text.trimmingCharacters(in: .whitespaces).lowercased()
        return token.hasPrefix("nan") || token.hasPrefix("-nan") || token.hasPrefix("inf")
    }
}

// MARK: - Trend assessment

/// What the data can honestly say about the run so far.
enum SolverRunTrend: Equatable, Sendable {
    case noData
    case insufficientData
    case approachingConvergence
    case settled
    case stableOscillation
    case notSettled
    case drifting
    case instability
    case inconsistentData
}

struct SolverRunAssessment: Equatable, Sendable {
    let trend: SolverRunTrend
    let headline: String
    var notes: [String] = []
    /// Relative change of the watched coefficients over the last window.
    var trailingVariation: Double?

    var systemImage: String {
        switch trend {
        case .settled, .stableOscillation: "checkmark.circle"
        case .approachingConvergence: "arrow.down.right.circle"
        case .noData, .insufficientData: "hourglass"
        case .notSettled, .drifting: "exclamationmark.triangle"
        case .instability, .inconsistentData: "xmark.octagon"
        }
    }

    var isWarning: Bool {
        [.notSettled, .drifting, .instability, .inconsistentData].contains(trend)
    }

    var isCritical: Bool { [.instability, .inconsistentData].contains(trend) }
}

enum SolverRunAnalysis {
    static let minimumSteadySamples = 20
    static let minimumTransientSamples = 40

    static func evaluate(
        forces: ForceCoefficientSeries,
        log: SolverLogSummary,
        isTransient: Bool,
        courantLimit: Double? = nil,
        expectsForces: Bool = true
    ) -> SolverRunAssessment {
        var notes: [String] = []
        var critical: [String] = []

        if let fatal = log.fatalMessage {
            critical.append(L("The solver log reports an error: \(fatal)"))
        }
        if log.containsNonFinite {
            critical.append(L("The solver log contains NaN/Inf values."))
        }
        if let courant = log.maxCourant, let courantLimit, courant > courantLimit {
            notes.append(L("Maximum Courant number \(String(format: "%.3g", courant)) exceeds \(String(format: "%.3g", courantLimit)); the time step may be too large."))
        }
        notes += timingNotes(log.steps)

        let watched = ["Cd", "Cl"].filter { forces.components.contains($0) }
        let histories = watched.map { forces.values(of: $0).map(\.value) }

        // Contradictions in the data itself.
        var inconsistencies: [String] = []
        if forces.nonIncreasingTimes > 0 {
            inconsistencies.append(L("\(forces.nonIncreasingTimes) force samples go back in time."))
        }
        if histories.contains(where: { $0.contains { !$0.isFinite } }) {
            critical.append(L("Force coefficients contain NaN/Inf values."))
        }
        if let forceTime = forces.rows.last?.time, let logTime = log.lastTime,
           forceTime > logTime + max(abs(logTime) * 0.05, stepTolerance(log), 1e-9) {
            inconsistencies.append(L("Force file is ahead of the solver log (t = \(format(forceTime)) vs. \(format(logTime))); it may belong to an older run."))
        }
        if forces.skippedLines > 0 {
            notes.append(L("\(forces.skippedLines) unreadable lines in the force file were skipped."))
        }

        if !critical.isEmpty {
            return SolverRunAssessment(trend: .instability, headline: L("Signs of instability – check the run."), notes: critical + inconsistencies + notes)
        }
        if !inconsistencies.isEmpty {
            return SolverRunAssessment(trend: .inconsistentData, headline: L("Inconsistent data – no assessment possible."), notes: inconsistencies + notes)
        }

        guard !forces.isEmpty, !histories.isEmpty, let count = histories.first?.count, count > 0 else {
            let headline = !expectsForces
                ? L("This case writes no force coefficients; only compute time and solver log are monitored.")
                : forces.isEmpty
                ? L("No force data yet. Forces appear once the solver writes postProcessing/forceCoeffs.")
                : L("The force file has no Cd/Cl columns.")
            return SolverRunAssessment(trend: .noData, headline: headline, notes: notes)
        }
        let minimum = isTransient ? minimumTransientSamples : minimumSteadySamples
        guard count >= minimum else {
            return SolverRunAssessment(
                trend: .insufficientData,
                headline: L("Only \(count) of at least \(minimum) samples – too early for a trend."),
                notes: notes
            )
        }

        // Implausible magnitudes over the recent window.
        let recent = histories.map { Array($0.suffix(max(10, count / 5))) }
        if recent.joined().contains(where: { abs($0) > 100 }) {
            return SolverRunAssessment(trend: .instability, headline: L("Coefficients are implausibly large (|C| > 100) – likely diverging."), notes: notes)
        }

        let assessment = isTransient
            ? transientTrend(histories, notes: notes)
            : steadyTrend(histories, notes: notes)
        // Negative drag along the configured flow direction contradicts a plausible result.
        if let cdIndex = watched.firstIndex(of: "Cd") {
            let recentCd = recent[cdIndex]
            if mean(recentCd) < -0.05 {
                return SolverRunAssessment(
                    trend: assessment.isWarning ? assessment.trend : .notSettled,
                    headline: assessment.isWarning ? assessment.headline : L("Drag is negative – check flow direction and setup before trusting the trend."),
                    notes: (assessment.isWarning ? [L("Drag is negative along the configured flow direction.")] : []) + assessment.notes,
                    trailingVariation: assessment.trailingVariation
                )
            }
        }
        return assessment
    }

    // MARK: Steady

    private static func steadyTrend(_ histories: [[Double]], notes: [String]) -> SolverRunAssessment {
        let window = max(10, histories[0].count / 5)
        var variations: [Double] = []
        var amplitudeRatios: [Double] = []
        var drifts: [Double] = []
        for history in histories {
            let last = Array(history.suffix(window))
            let previous = Array(history.dropLast(window).suffix(window))
            let scale = max(abs(mean(last)), 0.05)
            variations.append(range(last) / scale)
            if previous.count >= 3 {
                amplitudeRatios.append(range(last) / max(range(previous), 1e-12))
                drifts.append(abs(mean(last) - mean(previous)) / scale)
            }
        }
        let variation = variations.max() ?? .infinity
        let growth = amplitudeRatios.max() ?? 1
        let drift = drifts.max() ?? .infinity

        if variation < 0.01 {
            return SolverRunAssessment(trend: .settled, headline: L("Cd/Cl have settled (change below 1 % over the last \(window) iterations)."), notes: notes, trailingVariation: variation)
        }
        if growth > 1.5, variation > 0.10 {
            return SolverRunAssessment(trend: .instability, headline: L("Fluctuations are growing – possible instability."), notes: notes, trailingVariation: variation)
        }
        if growth < 0.8, drift < variation, variation < 0.25 {
            return SolverRunAssessment(trend: .approachingConvergence, headline: L("Fluctuations are decreasing – trend towards convergence, not converged yet (\(percent(variation)) change)."), notes: notes, trailingVariation: variation)
        }
        return SolverRunAssessment(trend: .notSettled, headline: L("Cd/Cl still change by \(percent(variation)) – no clear trend yet."), notes: notes, trailingVariation: variation)
    }

    // MARK: Transient

    private static func transientTrend(_ histories: [[Double]], notes: [String]) -> SolverRunAssessment {
        var drifts: [Double] = []
        var growths: [Double] = []
        for history in histories {
            let window = Array(history.suffix(history.count / 2))
            let first = Array(window.prefix(window.count / 2))
            let second = Array(window.suffix(window.count - window.count / 2))
            let scale = max(abs(mean(window)), 0.05)
            drifts.append(abs(mean(second) - mean(first)) / scale)
            growths.append(range(second) / max(range(first), 1e-12))
        }
        let drift = drifts.max() ?? .infinity
        let growth = growths.max() ?? 1
        if growth > 2, drift > 0.05 {
            return SolverRunAssessment(trend: .instability, headline: L("Oscillation amplitude is growing – possible instability."), notes: notes, trailingVariation: drift)
        }
        if drift <= 0.05 {
            return SolverRunAssessment(trend: .stableOscillation, headline: L("Mean of Cd/Cl is stable (drift \(percent(drift))); oscillations are expected in a transient run."), notes: notes, trailingVariation: drift)
        }
        return SolverRunAssessment(trend: .drifting, headline: L("Mean of Cd/Cl still drifts by \(percent(drift)) – run longer."), notes: notes, trailingVariation: drift)
    }

    // MARK: Timing

    static func timingNotes(_ steps: [SolverStepTiming]) -> [String] {
        // The first step includes start-up and is not representative.
        let body = steps.dropFirst().map(\.seconds)
        guard body.count >= 10 else { return [] }
        let reference = median(Array(body.prefix(body.count / 2)))
        let latest = median(Array(body.suffix(5)))
        guard reference > 0 else { return [] }
        if latest > reference * 3 {
            return [L("Compute time per step has risen to \(String(format: "%.1f", latest / reference))× – the linear solvers may need more iterations (often a sign of trouble).")]
        }
        return []
    }

    private static func stepTolerance(_ log: SolverLogSummary) -> Double {
        let times = log.steps.map(\.time)
        guard times.count >= 2 else { return 0 }
        // Log output may lag behind the function-object file by a few buffered steps.
        return abs(times[times.count - 1] - times[times.count - 2]) * 10
    }

    private static func mean(_ values: [Double]) -> Double {
        values.isEmpty ? 0 : values.reduce(0, +) / Double(values.count)
    }

    private static func range(_ values: [Double]) -> Double {
        (values.max() ?? 0) - (values.min() ?? 0)
    }

    private static func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        return sorted.count.isMultiple(of: 2)
            ? (sorted[sorted.count / 2 - 1] + sorted[sorted.count / 2]) / 2
            : sorted[sorted.count / 2]
    }

    private static func percent(_ value: Double) -> String {
        guard value.isFinite else { return "—" }
        return value > 1 ? "> 100 %" : String(format: "%.1f %%", value * 100)
    }

    private static func format(_ value: Double) -> String { String(format: "%.4g", value) }
}

// MARK: - Snapshot from a case folder

struct SolverRunSnapshot: Equatable, Sendable {
    var forces = ForceCoefficientSeries()
    var log = SolverLogSummary()
    var logFound = false
    var forceFileFound = false
    /// Basename of the log that was read, e.g. `log.simpleFoam`.
    var logSourceName: String?
    /// Relative forceCoeffs data path when present, for chart captions.
    var forceSourcePath: String?

    /// Reads the newest forceCoeffs folder and `log.<solver>` of a case.
    static func load(casePath: String, solvers: [String]) -> SolverRunSnapshot {
        var snapshot = SolverRunSnapshot()
        guard !casePath.isEmpty else { return snapshot }
        let caseURL = URL(fileURLWithPath: casePath)
        for solver in solvers {
            let name = "log.\(solver)"
            let url = caseURL.appendingPathComponent(name)
            if let text = readText(url) {
                snapshot.log = SolverLogParser.parse(text)
                snapshot.logFound = true
                snapshot.logSourceName = name
                break
            }
        }
        let forceURLs = forceFiles(in: caseURL.appendingPathComponent("postProcessing"))
        let segments = forceURLs.compactMap(readText)
        snapshot.forceFileFound = !segments.isEmpty
        snapshot.forces = ForceCoefficientSeriesParser.joined(segments.map(ForceCoefficientSeriesParser.parse))
        if let last = forceURLs.last {
            // The directory enumerator may report /private/var/… for a case
            // under /var/… (or the reverse); compare symlink-resolved paths.
            let root = caseURL.resolvingSymlinksInPath().path + "/"
            let file = last.resolvingSymlinksInPath().path
            snapshot.forceSourcePath = file.hasPrefix(root)
                ? String(file.dropFirst(root.count))
                : last.path.replacingOccurrences(of: caseURL.path + "/", with: "")
        }
        return snapshot
    }

    private static func readText(_ url: URL) -> String? {
        guard let data = FileManager.default.contents(atPath: url.path) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    private static func forceFiles(in postProcessing: URL) -> [URL] {
        let fileManager = FileManager.default
        guard let entries = try? fileManager.contentsOfDirectory(
            at: postProcessing, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles]
        ) else { return [] }
        let directories = entries.filter {
            let name = $0.lastPathComponent.lowercased()
            return name.hasPrefix("forcecoeffs")
        }
        guard let newest = directories.max(by: { modificationDate($0) < modificationDate($1) }),
              let times = try? fileManager.contentsOfDirectory(at: newest, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        else { return [] }
        return times
            .compactMap { url in Double(url.lastPathComponent).map { (time: $0, url: url) } }
            .sorted { $0.time < $1.time }
            .compactMap { entry in
                ["coefficient.dat", "forceCoeffs.dat"]
                    .map { entry.url.appendingPathComponent($0) }
                    .first { fileManager.fileExists(atPath: $0.path) }
            }
    }

    private static func modificationDate(_ url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
    }
}
