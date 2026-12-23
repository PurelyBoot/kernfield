//
//  CCXConvergence.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation

/// Error history of CalculiX's iterative equation solver and a forecast of when it
/// reaches its target. The error of this method jumps, so the trend is a line through
/// the logarithm of the best error so far, not through the jumping values.
struct CCXConvergence: Equatable, Sendable {
    struct Sample: Equatable, Sendable {
        var iteration: Int
        var error: Double
    }

    struct Forecast: Equatable, Sendable {
        var startIteration: Int
        var startError: Double
        /// Iteration at which the trend meets the target, with its usual range.
        var total: Int
        var earliest: Int
        var latest: Int
    }

    private(set) var samples: [Sample] = []
    private(set) var target: Double = 0
    /// Counts equation systems: analyses with several steps solve more than one.
    private(set) var system = 0
    private(set) var isFinished = false
    /// Average over the whole system, and over about the last minute.
    private(set) var averageSecondsPerIteration: Double?
    private(set) var recentSecondsPerIteration: Double?

    private var clock: [(iteration: Int, time: Date)] = []

    static func == (a: CCXConvergence, b: CCXConvergence) -> Bool {
        a.samples == b.samples && a.target == b.target && a.system == b.system && a.isFinished == b.isFinished
            && a.averageSecondsPerIteration == b.averageSecondsPerIteration
            && a.recentSecondsPerIteration == b.recentSecondsPerIteration
    }

    mutating func append(line: String) {
        guard line.contains("iteration="), line.contains("limit=") else {
            if !samples.isEmpty, !line.trimmingCharacters(in: .whitespaces).isEmpty { isFinished = true }
            return
        }
        let values = line.split(separator: ",").compactMap { part -> Double? in
            guard let equals = part.firstIndex(of: "=") else { return nil }
            return Double(part[part.index(after: equals)...].trimmingCharacters(in: .whitespaces))
        }
        guard values.count == 3, values[0] >= 0, values[0] < 1e9 else { return }
        let iteration = Int(values[0])
        if iteration == 0 || system == 0 {
            samples = []
            clock = []
            averageSecondsPerIteration = nil
            recentSecondsPerIteration = nil
            isFinished = false
            system += 1
        }
        target = values[2]
        guard values[1] > 0, values[1].isFinite else { return }
        samples.append(Sample(iteration: iteration, error: values[1]))
        isFinished = values[1] <= target
    }

    /// Notes when the current iteration was seen: the log itself has no times.
    mutating func observe(at time: Date) {
        guard let current = samples.last?.iteration, current != clock.last?.iteration else { return }
        clock.append((current, time))
        guard let first = clock.first, current > first.iteration else { return }
        averageSecondsPerIteration = time.timeIntervalSince(first.time) / Double(current - first.iteration)
        let recent = clock.last { time.timeIntervalSince($0.time) >= 60 } ?? first
        recentSecondsPerIteration = time.timeIntervalSince(recent.time) / Double(current - recent.iteration)
    }

    private var peakIndex: Int? { samples.indices.max { samples[$0].error < samples[$1].error } }

    var best: Sample? {
        guard let peakIndex else { return nil }
        return samples[peakIndex...].min { $0.error < $1.error }
    }

    /// Share of the way from the largest error to the target, on a logarithmic scale.
    var share: Double {
        guard let peakIndex, let best, target > 0 else { return 0 }
        let whole = log10(samples[peakIndex].error / target)
        guard whole > 0 else { return 1 }
        return min(1, max(0, log10(samples[peakIndex].error / best.error) / whole))
    }

    /// Nil until 15 % of the way is done: earlier trends were off by a factor of 2 to 4.
    var forecast: Forecast? {
        guard !isFinished, let peakIndex, let last = samples.last, target > 0 else { return nil }
        let tail = samples[peakIndex...]
        let share = self.share
        guard tail.count >= 30, share >= 0.15 else { return nil }
        var lowest = Double.infinity
        var sumX = 0.0, sumY = 0.0, sumXX = 0.0, sumXY = 0.0
        for sample in tail {
            lowest = min(lowest, sample.error)
            let x = Double(sample.iteration), y = log10(lowest)
            sumX += x; sumY += y; sumXX += x * x; sumXY += x * y
        }
        let count = Double(tail.count)
        let slope = (count * sumXY - sumX * sumY) / (count * sumXX - sumX * sumX)
        guard slope < 0, slope.isFinite else { return nil }
        let offset = (sumY - slope * sumX) / count
        let end = (log10(target) - offset) / slope
        guard end.isFinite, end < Double(last.iteration) * 50 else { return nil }
        // Range calibrated on eight finished runs; it held at about three of four checkpoints.
        let open = 1 - share
        let total = max(last.iteration + 1, Int(end))
        let start = tail[tail.startIndex].iteration
        return Forecast(
            startIteration: start,
            startError: pow(10, offset + slope * Double(start)),
            total: total,
            earliest: max(last.iteration + 1, Int(Double(total) * (1 - 0.6 * open))),
            latest: Int(Double(total) * (1 + 1.5 * open))
        )
    }

    /// Iterations without a better error, once that is unusually long. Finished runs
    /// never went longer than 38 % of their iterations.
    var stalledIterations: Int? {
        guard !isFinished, let last = samples.last, let best else { return nil }
        let waiting = last.iteration - best.iteration
        return waiting >= 200 && waiting * 2 > last.iteration ? waiting : nil
    }

    func seconds(until iteration: Int) -> Double? {
        guard let last = samples.last, let pace = recentSecondsPerIteration else { return nil }
        return Double(max(0, iteration - last.iteration)) * pace
    }

    var remainingText: String {
        guard let forecast, let likely = seconds(until: forecast.total),
              let early = seconds(until: forecast.earliest), let late = seconds(until: forecast.latest) else {
            return L("remaining time not predictable yet")
        }
        return L("about \(Self.rounded(likely)) left (\(Self.rounded(early)) to \(Self.rounded(late)))")
    }

    static func rounded(_ seconds: Double) -> String {
        if seconds < 90 { return "\(max(10, Int((seconds / 10).rounded()) * 10)) s" }
        let minutes = Int((seconds / 60).rounded())
        return minutes < 90 ? "\(minutes) min" : "\((seconds / 3600).formatted(.number.precision(.fractionLength(1)))) h"
    }
}

/// Reads only the new part of a growing log.ccx.
struct CCXLogMonitor {
    let url: URL
    private(set) var convergence = CCXConvergence()
    private var offset: UInt64 = 0
    private var partial = Data()

    init(url: URL) { self.url = url }

    mutating func poll(at time: Date = Date()) {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return }
        if size < offset { self = CCXLogMonitor(url: url) }
        guard size > offset, (try? handle.seek(toOffset: offset)) != nil,
              let data = try? handle.read(upToCount: Int(size - offset)) else { return }
        offset += UInt64(data.count)
        partial.append(data)
        guard let end = partial.lastIndex(of: 0x0A) else { return }
        let text = String(decoding: partial[..<end], as: UTF8.self)
        partial = Data(partial[partial.index(after: end)...])
        for line in text.split(whereSeparator: \.isNewline) { convergence.append(line: String(line)) }
        convergence.observe(at: time)
    }
}
