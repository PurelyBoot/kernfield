//
//  FEMLoadSpectrum.swift
//  Kernfield - Open Engineering Workbench
//
//  Load spectra from CSV files and rainflow counting after ASTM E1049-85.
//

import Foundation

struct FEMLoadCycle: Codable, Equatable, Sendable {
    /// Peak to valley, in the unit of the signal.
    var range: Double
    var mean: Double
    /// 0.5 for half cycles.
    var count: Double
}

/// Counted load signal. The analysed load case corresponds to `referenceValue`.
struct FEMLoadSpectrum: Codable, Equatable, Sendable {
    var name: String
    var cycles: [FEMLoadCycle]
    var referenceValue: Double
    var minimum: Double
    var maximum: Double
    var sampleCount: Int
    /// Real time covered by one pass, for a service life in hours.
    var durationSeconds: Double?

    var totalCycles: Double { cycles.reduce(0) { $0 + $1.count } }

    /// Scale factors on the stress of the analysed load case.
    var blocks: [FEMFatigueBlock] {
        guard referenceValue != 0 else { return [] }
        return cycles.map {
            FEMFatigueBlock(name: name, amplitudeFactor: $0.range / 2 / abs(referenceValue), meanFactor: $0.mean / referenceValue, cycles: $0.count)
        }
    }

    /// Cumulative cycles over amplitude, largest first, for the spectrum plot.
    var cumulative: [(cycles: Double, amplitude: Double)] {
        var sum = 0.0
        return cycles.sorted { $0.range > $1.range }.map { sum += $0.count; return (sum, $0.range / 2) }
    }
}

enum FEMRainflow {
    /// Peaks and valleys of the signal, first and last sample included.
    static func reversals(_ signal: [Double]) -> [Double] {
        var out: [Double] = []
        for value in signal {
            guard let last = out.last else { out.append(value); continue }
            if value == last { continue }
            if out.count >= 2, (last - out[out.count - 2]) * (value - last) > 0 { out[out.count - 1] = value } else { out.append(value) }
        }
        return out
    }

    static func cycles(_ signal: [Double]) -> [FEMLoadCycle] {
        var stack: [Double] = []
        var result: [FEMLoadCycle] = []
        func add(_ a: Double, _ b: Double, _ count: Double) { result.append(.init(range: abs(a - b), mean: (a + b) / 2, count: count)) }
        for point in reversals(signal) {
            stack.append(point)
            while stack.count >= 3 {
                let n = stack.count
                let x = abs(stack[n - 1] - stack[n - 2]), y = abs(stack[n - 2] - stack[n - 3])
                if x < y { break }
                if n == 3 {
                    // Range Y contains the start of the history: half a cycle.
                    add(stack[0], stack[1], 0.5)
                    stack.removeFirst()
                } else {
                    add(stack[n - 3], stack[n - 2], 1)
                    stack.removeSubrange((n - 3)...(n - 2))
                }
            }
        }
        for i in stack.indices.dropFirst() { add(stack[i - 1], stack[i], 0.5) }
        return merged(result)
    }

    /// Joins equal cycles; long records go into classes of range and mean,
    /// where the largest range of a class stands for all of it.
    static func merged(_ cycles: [FEMLoadCycle], limit: Int = 400) -> [FEMLoadCycle] {
        struct Key: Hashable { var r: Double, m: Double }
        var exact: [Key: Double] = [:]
        for c in cycles where c.range > 0 { exact[Key(r: c.range, m: c.mean), default: 0] += c.count }
        let sorted = exact.map { FEMLoadCycle(range: $0.key.r, mean: $0.key.m, count: $0.value) }.sorted { ($0.range, $0.mean) > ($1.range, $1.mean) }
        guard sorted.count > limit, let top = sorted.first?.range else { return sorted }
        struct Bin: Hashable { var r: Int, m: Int }
        var bins: [Bin: (range: Double, moment: Double, count: Double)] = [:]
        for c in sorted {
            let key = Bin(r: min(Int(c.range / top * 100), 99), m: Int((c.mean / top * 20).rounded()))
            let old = bins[key] ?? (0, 0, 0)
            bins[key] = (max(old.range, c.range), old.moment + c.mean * c.count, old.count + c.count)
        }
        return bins.values.map { FEMLoadCycle(range: $0.range, mean: $0.moment / $0.count, count: $0.count) }
            .sorted { ($0.range, $0.mean) > ($1.range, $1.mean) }
    }
}

/// Numeric columns of a CSV file with German or English number format.
struct FEMLoadTable: Equatable, Sendable {
    var headers: [String]
    var columns: [[Double]]
    var skippedRows: Int
    var rowCount: Int { columns.first?.count ?? 0 }

    enum Failure: LocalizedError, Equatable {
        case empty, tooShort, noReference, badBlock
        var errorDescription: String? {
            switch self {
            case .empty: return L("The file contains no numeric columns.")
            case .tooShort: return L("The signal needs at least two different values.")
            case .noReference: return L("Enter the signal value that belongs to the analysed load case (not 0).")
            case .badBlock: return L("Amplitudes and cycle counts must not be negative.")
            }
        }
    }

    init(csv: String) throws {
        let lines = csv.replacingOccurrences(of: "\u{FEFF}", with: "").split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && !$0.hasPrefix("#") }
        let separator: Character? = [";", "\t", ","].first { s in lines.contains { $0.contains(s) } }
        func fields(_ line: String) -> [String] {
            let parts = separator.map { line.split(separator: $0, omittingEmptySubsequences: false) } ?? line.split(whereSeparator: \.isWhitespace)
            return parts.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " \t\"")) }
        }
        func number(_ text: String) -> Double? {
            let plain = separator == "," ? text : text.replacingOccurrences(of: ",", with: ".")
            return Double(plain).flatMap { $0.isFinite ? $0 : nil }
        }
        let rows = lines.map(fields)
        guard let start = rows.firstIndex(where: { $0.contains { number($0) != nil } }) else { throw Failure.empty }
        // Columns that are numeric in the first data row count; the rest is text.
        let numeric = rows[start].indices.filter { number(rows[start][$0]) != nil }
        var columns = [[Double]](repeating: [], count: numeric.count)
        var skipped = 0
        for row in rows[start...] {
            let values = numeric.compactMap { $0 < row.count ? number(row[$0]) : nil }
            guard values.count == numeric.count else { skipped += 1; continue }
            for (i, v) in values.enumerated() { columns[i].append(v) }
        }
        let title: [String] = start > 0 ? rows[start - 1] : []
        headers = numeric.enumerated().map { position, column in
            column < title.count && !title[column].isEmpty ? title[column] : L("Column \(position + 1)")
        }
        self.columns = columns
        skippedRows = skipped
    }

    /// Column that looks like a time axis: strictly increasing.
    var timeColumn: Int? {
        guard columns.count > 1, let first = columns.first, first.count > 2 else { return nil }
        return zip(first, first.dropFirst()).allSatisfy { $0 < $1 } ? 0 : nil
    }

    func rainflowSpectrum(name: String, column: Int, reference: Double) throws -> FEMLoadSpectrum {
        guard columns.indices.contains(column) else { throw Failure.empty }
        guard reference.isFinite, reference != 0 else { throw Failure.noReference }
        let signal = columns[column]
        guard let low = signal.min(), let high = signal.max(), high > low else { throw Failure.tooShort }
        let duration = timeColumn.flatMap { t in t == column ? nil : columns[t].last! - columns[t].first! }
        return FEMLoadSpectrum(name: name, cycles: FEMRainflow.cycles(signal), referenceValue: reference, minimum: low, maximum: high,
                               sampleCount: signal.count, durationSeconds: duration)
    }

    /// Already counted spectrum: amplitude, (mean), cycles per row.
    func blockSpectrum(name: String, amplitude: Int, mean: Int?, cycles: Int, reference: Double) throws -> FEMLoadSpectrum {
        guard columns.indices.contains(amplitude), columns.indices.contains(cycles) else { throw Failure.empty }
        guard reference.isFinite, reference != 0 else { throw Failure.noReference }
        let rows = (0..<rowCount).map { i in
            FEMLoadCycle(range: 2 * columns[amplitude][i], mean: mean.map { columns[$0][i] } ?? 0, count: columns[cycles][i])
        }
        guard rows.allSatisfy({ $0.range >= 0 && $0.count >= 0 }) else { throw Failure.badBlock }
        return FEMLoadSpectrum(name: name, cycles: FEMRainflow.merged(rows), referenceValue: reference,
                               minimum: rows.map { $0.mean - $0.range / 2 }.min() ?? 0, maximum: rows.map { $0.mean + $0.range / 2 }.max() ?? 0,
                               sampleCount: rows.count, durationSeconds: nil)
    }
}
