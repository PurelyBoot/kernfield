//
//  ForceCoeffsReader.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation

struct ForceCoefficientSample: Equatable, Sendable {
    let time: Double
    let cd: Double
    let cl: Double
    /// Pitching moment coefficient, when the file has the column.
    var cm: Double? = nil
}

struct ForceCoefficientsResult: Equatable, Sendable {
    /// Representative coefficients: the last value of a steady solve, or the
    /// time average over the settled window of a transient (PIMPLE/PISO) solve.
    let cd: Double
    let cl: Double
    let dragForce: Double
    let liftForce: Double
    let timeDirectory: String
    let sourceFile: String
    let assessment: ForceCoefficientsAssessment
    let dragDirection: String?
    let liftDirection: String?
    var history: [ForceCoefficientSample] = []
    /// Area (m²) that `cd`/`cl` and the history are normalised by.
    var referenceArea: Double = 0
    /// Set for transient cases: `cd`/`cl` are means from this time onward.
    var averagingStartTime: Double? = nil
    /// Cm·lRef: M/(q·A) about the origin and the positive span axis [m].
    var modifiedAt: Date? = nil
    var momentLength: Double? = nil

    var isTimeAveraged: Bool { averagingStartTime != nil }
    var latestCd: Double { history.last?.cd ?? cd }
    var latestCl: Double { history.last?.cl ?? cl }

    var averagingWindow: [ForceCoefficientSample] {
        guard let start = averagingStartTime else { return history }
        return history.filter { $0.time >= start }
    }
}

/// A lightweight, conservative check on the coefficient history.  It prevents the
/// last `forceCoeffs` line of an unfinished steady-state solve from being presented
/// as an aerodynamic result.
struct ForceCoefficientsAssessment: Equatable, Sendable {
    let isReliable: Bool
    let sampleCount: Int
    let trailingRelativeVariation: Double
    let message: String

    static func evaluate(samples: [(cd: Double, cl: Double)]) -> Self {
        let trailing = Array(samples.suffix(10))
        let maximumMagnitude = trailing
            .flatMap { [abs($0.cd), abs($0.cl)] }
            .max() ?? .infinity

        let variation = relativeVariation(in: trailing)
        var reasons: [String] = []

        if samples.count < 30 {
            reasons.append(L("only \(samples.count) coefficient samples are available (use at least 30)"))
        }
        if maximumMagnitude > 10 {
            reasons.append(L("recent coefficients are implausibly large"))
        }
        if let latest = samples.last, latest.cd < -0.05 {
            reasons.append(L("drag is negative along the configured flow direction"))
        }
        if trailing.count >= 3, variation > 0.10 {
            reasons.append(L("the last coefficients still vary by \(Int((variation * 100).rounded()))%"))
        }

        if reasons.isEmpty {
            return Self(
                isReliable: true,
                sampleCount: samples.count,
                trailingRelativeVariation: variation,
                message: L("Coefficient history is steady over the last \(trailing.count) samples.")
            )
        }

        return Self(
            isReliable: false,
            sampleCount: samples.count,
            trailingRelativeVariation: variation,
            message: L("Preliminary result: ") + reasons.joined(separator: "; ") + "."
        )
    }

    /// Transient flows (vortex shedding, wakes) oscillate by nature, so the last
    /// sample is meaningless on its own. The time average over the second half of
    /// the run is judged instead: it must not drift between the two quarters.
    static func evaluateTransient(samples: [(cd: Double, cl: Double)]) -> Self {
        let window = Array(samples.suffix(max(samples.count / 2, 1)))
        let firstHalf = Array(window.prefix(window.count / 2))
        let secondHalf = Array(window.suffix(window.count - window.count / 2))
        func mean(_ values: [Double]) -> Double { values.isEmpty ? 0 : values.reduce(0, +) / Double(values.count) }
        func drift(_ key: KeyPath<(cd: Double, cl: Double), Double>) -> Double {
            guard !firstHalf.isEmpty, !secondHalf.isEmpty else { return .infinity }
            let a = mean(firstHalf.map { $0[keyPath: key] })
            let b = mean(secondHalf.map { $0[keyPath: key] })
            return abs(a - b) / max(abs(mean(window.map { $0[keyPath: key] })), 0.05)
        }
        let variation = max(drift(\.cd), drift(\.cl))
        let meanCd = mean(window.map(\.cd))
        let maximumMagnitude = max(abs(meanCd), abs(mean(window.map(\.cl))))

        var reasons: [String] = []
        if samples.count < 60 {
            reasons.append(L("only \(samples.count) time steps are available (use at least 60 for a time average)"))
        }
        if maximumMagnitude > 10 {
            reasons.append(L("the averaged coefficients are implausibly large"))
        }
        if meanCd < -0.05 {
            reasons.append(L("drag is negative along the configured flow direction"))
        }
        if window.count >= 4, variation > 0.05 {
            reasons.append(L("the time average still drifts by \(Int((variation * 100).rounded()))%; run longer"))
        }

        if reasons.isEmpty {
            return Self(
                isReliable: true,
                sampleCount: samples.count,
                trailingRelativeVariation: variation,
                message: L("Time average over the last \(window.count) time steps is stable.")
            )
        }
        return Self(
            isReliable: false,
            sampleCount: samples.count,
            trailingRelativeVariation: variation,
            message: L("Preliminary result: ") + reasons.joined(separator: "; ") + "."
        )
    }

    private static func relativeVariation(in samples: [(cd: Double, cl: Double)]) -> Double {
        guard samples.count >= 2 else { return .infinity }

        func variation(_ values: [Double]) -> Double {
            let mean = values.reduce(0, +) / Double(values.count)
            let range = (values.max() ?? 0) - (values.min() ?? 0)
            return abs(range) / max(abs(mean), 0.05)
        }

        return max(variation(samples.map(\.cd)), variation(samples.map(\.cl)))
    }
}

enum ForceCoeffsReaderError: LocalizedError, Equatable {
    case postProcessingMissing
    case coefficientFileMissing
    case unreadableData

    var errorDescription: String? {
        switch self {
        case .postProcessingMissing:
            return L("No postProcessing folder found.")
        case .coefficientFileMissing:
            return L("No forceCoeffs output file found.")
        case .unreadableData:
            return L("Could not read force coefficient data.")
        }
    }
}

final class ForceCoeffsReader {
    func readLatest(
        from casePath: String,
        settings: SimulationSettings,
        boundingBox: STLBoundingBox?
    ) -> Result<ForceCoefficientsResult, Error> {
        let caseURL = URL(fileURLWithPath: casePath)
        let postProcessingURL = caseURL.appendingPathComponent("postProcessing")

        guard FileManager.default.fileExists(atPath: postProcessingURL.path) else {
            return .failure(ForceCoeffsReaderError.postProcessingMissing)
        }

        guard let forceCoeffsDirectory = latestForceCoeffsDirectory(in: postProcessingURL) else {
            return .failure(ForceCoeffsReaderError.coefficientFileMissing)
        }

        // A continued run writes a new start-time folder; the segments are
        // joined so the history and the time average cover the whole run.
        let candidateFiles = ["coefficient.dat", "forceCoeffs.dat", "force.dat"]
        let dataFileURLs = timeDirectories(in: forceCoeffsDirectory).compactMap { directory in
            candidateFiles
                .map { directory.appendingPathComponent($0) }
                .first { FileManager.default.fileExists(atPath: $0.path) }
        }

        guard let dataFileURL = dataFileURLs.last else {
            return .failure(ForceCoeffsReaderError.coefficientFileMissing)
        }

        do {
            let content = try String(contentsOf: dataFileURL, encoding: .utf8)
            // The newest segment must parse; an unreadable older one is skipped.
            let latest = try parseCoefficientFile(content)
            let earlier = dataFileURLs.dropLast().compactMap { url in
                (try? String(contentsOf: url, encoding: .utf8)).flatMap { try? parseCoefficientFile($0) }
            }
            let parsed = Self.joined(earlier + [latest])
            let transient = Self.caseIsTransient(caseURL: caseURL, fallback: settings.solver.isTransient)

            // OpenFOAM normalised the file by the Aref the case was built with.
            // Re-normalise to the currently chosen area so switching between
            // frontal and planform area needs no new solve. A half model
            // (symmetry plane) was written with half the area on purpose.
            let referenceArea = max(settings.referenceArea(using: boundingBox), 1e-12)
            let caseArea = Self.headerScalar(named: "Aref", in: content).flatMap { $0 > 0 ? $0 : nil }
            let halfModelFactor = CFDSymmetryPlane.referenceAreaFactor(ofCaseAt: caseURL)
            let areaScale = caseArea.map { $0 / (referenceArea * halfModelFactor) } ?? 1
            let history = parsed.history.map {
                ForceCoefficientSample(time: $0.time, cd: $0.cd * areaScale, cl: $0.cl * areaScale, cm: $0.cm.map { $0 * areaScale })
            }
            // Transient: time average over the second half of the run, after start-up.
            // Adaptive Δt (adjustTimeStep) makes a sample mean wrong; weight by Δt.
            let averagingStart: Double? = transient && history.count >= 2
                ? history[history.count / 2].time
                : nil
            let window = averagingStart.map { start in history.filter { $0.time >= start } } ?? []
            let averaged = Self.timeWeightedMean(window)
            let cd = window.isEmpty ? parsed.cd * areaScale : averaged.cd
            let cl = window.isEmpty ? parsed.cl * areaScale : averaged.cl

            let freestream = Self.headerScalar(named: "magUInf", in: content) ?? settings.inletVelocity
            let dynamicPressure = 0.5 * settings.fluidDensity * freestream * freestream
            let forceScale = dynamicPressure * referenceArea

            return .success(
                ForceCoefficientsResult(
                    cd: cd,
                    cl: cl,
                    dragForce: cd * forceScale,
                    liftForce: cl * forceScale,
                    // OpenFOAM often keeps a live function-object file in a folder
                    // named `0`; the first column is the actual simulation time.
                    timeDirectory: Self.formatTime(parsed.time),
                    sourceFile: dataFileURL.lastPathComponent,
                    assessment: transient
                        ? ForceCoefficientsAssessment.evaluateTransient(samples: history.map { (cd: $0.cd, cl: $0.cl) })
                        : ForceCoefficientsAssessment.evaluate(samples: history.map { (cd: $0.cd, cl: $0.cl) }),
                    dragDirection: Self.headerVector(named: "dragDir", in: content),
                    liftDirection: Self.headerVector(named: "liftDir", in: content),
                    history: history,
                    referenceArea: referenceArea,
                    averagingStartTime: averagingStart,
                    modifiedAt: try? dataFileURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                    momentLength: Self.headerScalar(named: "lRef", in: content).flatMap { length in
                        Self.meanMoment(window.isEmpty ? Array(history.suffix(1)) : window).map { $0 * length }
                    }
                )
            )
        } catch {
            return .failure(error)
        }
    }

    private func latestForceCoeffsDirectory(in postProcessingURL: URL) -> URL? {
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: postProcessingURL,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }

        let forceDirectories = entries.filter { url in
            let name = url.lastPathComponent.lowercased()
            return name.hasPrefix("forcecoeffs") || name == "forces"
        }

        return forceDirectories.max { lhs, rhs in
            let lhsDate = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let rhsDate = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return lhsDate < rhsDate
        }
    }

    /// Start-time folders, oldest first.
    private func timeDirectories(in forceCoeffsDirectory: URL) -> [URL] {
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: forceCoeffsDirectory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        return entries
            .compactMap { url in Double(url.lastPathComponent).map { (time: $0, url: url) } }
            .sorted { $0.time < $1.time }
            .map(\.url)
    }

    /// Time-weighted mean of Cm; nil when a sample has none.
    static func meanMoment(_ samples: [ForceCoefficientSample]) -> Double? {
        guard let last = samples.last?.cm, samples.allSatisfy({ $0.cm != nil }) else { return nil }
        var sum = 0.0, duration = 0.0
        for (a, b) in zip(samples, samples.dropFirst()) where b.time > a.time {
            sum += (b.cm ?? 0) * (b.time - a.time)
            duration += b.time - a.time
        }
        return duration > 0 ? sum / duration : last
    }

    /// Time mean of Cd/Cl for adaptive Δt. Each sample is taken as the value over
    /// the preceding write interval (right Riemann), so a long step at Cd = 1
    /// dominates rather than being diluted by many short Cd = 0 samples.
    static func timeWeightedMean(_ samples: [ForceCoefficientSample]) -> (cd: Double, cl: Double) {
        guard samples.count >= 2 else {
            return (samples.first?.cd ?? 0, samples.first?.cl ?? 0)
        }
        var cdSum = 0.0, clSum = 0.0, duration = 0.0
        for i in 0..<(samples.count - 1) {
            let dt = samples[i + 1].time - samples[i].time
            guard dt > 0 else { continue }
            cdSum += samples[i + 1].cd * dt
            clSum += samples[i + 1].cl * dt
            duration += dt
        }
        guard duration > 0 else {
            let n = Double(samples.count)
            return (samples.map(\.cd).reduce(0, +) / n, samples.map(\.cl).reduce(0, +) / n)
        }
        return (cdSum / duration, clSum / duration)
    }

    /// Later segments win where they overlap (a continued run restarts at
    /// the last written time, which the previous segment may already contain).
    private static func joined(_ segments: [ParsedCoefficients]) -> ParsedCoefficients {
        guard let latest = segments.last else {
            return ParsedCoefficients(time: 0, cd: 0, cl: 0, samples: [], history: [])
        }
        var history: [ForceCoefficientSample] = []
        for (index, segment) in segments.enumerated() {
            let nextStart = index + 1 < segments.count ? segments[index + 1].history.first?.time : nil
            history += segment.history.filter { sample in nextStart.map { sample.time < $0 } ?? true }
        }
        return ParsedCoefficients(
            time: latest.time, cd: latest.cd, cl: latest.cl,
            samples: history.map { (cd: $0.cd, cl: $0.cl) }, history: history
        )
    }

    private struct ParsedCoefficients {
        let time: Double
        let cd: Double
        let cl: Double
        let samples: [(cd: Double, cl: Double)]
        let history: [ForceCoefficientSample]
    }

    /// The case itself decides (its controlDict names the solver), so an older
    /// case opened from the results picker is judged by how it was really run.
    private static func caseIsTransient(caseURL: URL, fallback: Bool) -> Bool {
        let controlDict = caseURL.appendingPathComponent("system/controlDict")
        guard let text = try? String(contentsOf: controlDict, encoding: .utf8) else { return fallback }
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.trimmingCharacters(in: .whitespaces)
                .replacingOccurrences(of: ";", with: "")
                .split(whereSeparator: \.isWhitespace)
            guard parts.count >= 2 else { continue }
            if parts[0] == "application" {
                return SolverType(rawValue: String(parts[1]))?.isTransient ?? fallback
            }
            if parts[0] == "solver" {
                // foamRun-style controlDict: `solver incompressibleFluid;` cannot tell steady from transient.
                return fallback
            }
        }
        return fallback
    }

    private func parseCoefficientFile(_ content: String) throws -> ParsedCoefficients {
        let dataLines = content
            .split(whereSeparator: \.isNewline)
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") && !$0.hasPrefix("//") }

        guard !dataLines.isEmpty else {
            throw ForceCoeffsReaderError.unreadableData
        }

        let parsedLines = dataLines.compactMap { line -> (time: Double, cd: Double, cl: Double, cm: Double?)? in
            let values = line
                .split(whereSeparator: { $0.isWhitespace || $0 == "\t" })
                .compactMap { Double($0) }
            guard values.count >= 3 else { return nil }
            if values.count >= 4 {
                // Time, Cm, Cd, Cl[, …]
                return (values[0], values[2], values[3], values[1])
            }
            return (values[0], values[1], values[2], nil)
        }

        guard let latest = parsedLines.last else {
            throw ForceCoeffsReaderError.unreadableData
        }
        let samples = parsedLines.map { (cd: $0.cd, cl: $0.cl) }
        return ParsedCoefficients(
            time: latest.time, cd: latest.cd, cl: latest.cl, samples: samples,
            history: parsedLines.map { ForceCoefficientSample(time: $0.time, cd: $0.cd, cl: $0.cl, cm: $0.cm) }
        )
    }

    private static func formatTime(_ time: Double) -> String {
        if time.rounded() == time { return String(Int(time)) }
        return String(format: "%.4g", time)
    }

    private static func headerScalar(named name: String, in content: String) -> Double? {
        for line in content.split(whereSeparator: \.isNewline) where line.hasPrefix("#") {
            let parts = line.dropFirst().split(separator: ":", maxSplits: 1)
            guard parts.count == 2,
                  parts[0].trimmingCharacters(in: .whitespaces) == name else { continue }
            return Double(parts[1].trimmingCharacters(in: .whitespaces))
        }
        return nil
    }

    private static func headerVector(named name: String, in content: String) -> String? {
        for line in content.split(whereSeparator: \.isNewline) where line.hasPrefix("#") && line.contains(name) {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            guard value.hasPrefix("("), value.hasSuffix(")") else { continue }
            let components = value.dropFirst().dropLast().split(whereSeparator: \.isWhitespace).compactMap { Double($0) }
            guard components.count == 3 else { return value }
            let axes = ["X", "Y", "Z"]
            if let dominant = components.indices.first(where: { abs(abs(components[$0]) - 1) < 0.001 }) {
                let othersZero = components.indices.filter { $0 != dominant }.allSatisfy { abs(components[$0]) < 0.001 }
                if othersZero { return (components[dominant] < 0 ? "−" : "+") + axes[dominant] }
            }
            return "(" + components.map { String(format: "%.2f", $0) }.joined(separator: ", ") + ")"
        }
        return nil
    }
}
