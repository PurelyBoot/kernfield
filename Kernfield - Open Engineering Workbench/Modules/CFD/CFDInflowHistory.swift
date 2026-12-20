//
//  CFDInflowHistory.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation

/// Inlet speed over time as a created case prescribes it, read from its
/// `0/U`: a constant `fixedValue` (start at target speed) or the linear
/// `uniformFixedValue` table of a start from rest. The case file, not the
/// current settings, decides, so exported videos match what was solved.
struct CFDInflowHistory: Equatable, Sendable {
    /// (time s, speed m/s), ascending in time; held constant after the last point.
    var points: [(time: Double, speed: Double)]

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.points.count == rhs.points.count
            && zip(lhs.points, rhs.points).allSatisfy { $0.time == $1.time && $0.speed == $1.speed }
    }

    /// Speed at `time`, linear between table points.
    func speed(at time: Double) -> Double {
        guard let first = points.first else { return 0 }
        if time <= first.time { return first.speed }
        for (a, b) in zip(points, points.dropFirst()) where time <= b.time {
            let span = b.time - a.time
            guard span > 0 else { return b.speed }
            return a.speed + (b.speed - a.speed) * (time - a.time) / span
        }
        return points.last?.speed ?? 0
    }

    /// Highest prescribed speed.
    var maximumSpeed: Double { points.map(\.speed).max() ?? 0 }

    /// Time at which the inlet reaches its final speed (0 when constant).
    var rampEndTime: Double { points.count > 1 ? points.last?.time ?? 0 : 0 }

    static func fromCase(at casePath: String) -> CFDInflowHistory? {
        let url = URL(fileURLWithPath: casePath).appendingPathComponent("0/U")
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return parse(uFile: text)
    }

    /// Reads the first patch in `boundaryField` (Kernfield writes the inlet first).
    static func parse(uFile text: String) -> CFDInflowHistory? {
        guard let field = text.range(of: "boundaryField"),
              let open = text[field.upperBound...].firstIndex(of: "{") else { return nil }
        let afterOpen = text.index(after: open)
        guard let patchOpen = text[afterOpen...].firstIndex(of: "{"),
              let patchClose = text[patchOpen...].firstIndex(of: "}") else { return nil }
        let block = String(text[patchOpen...patchClose])

        let number = #"([-+0-9.eE]+)"#
        let vector = #"\(\s*"# + number + #"\s+"# + number + #"\s+"# + number + #"\s*\)"#
        if let tableStart = block.range(of: "table") {
            let table = String(block[tableStart.upperBound...])
            guard let regex = try? NSRegularExpression(pattern: #"\(\s*"# + number + #"\s*"# + vector + #"\s*\)"#) else { return nil }
            let ns = table as NSString
            var points: [(time: Double, speed: Double)] = []
            for match in regex.matches(in: table, range: NSRange(location: 0, length: ns.length)) {
                let values = (1...4).compactMap { Double(ns.substring(with: match.range(at: $0))) }
                guard values.count == 4 else { continue }
                points.append((values[0], (values[1] * values[1] + values[2] * values[2] + values[3] * values[3]).squareRoot()))
            }
            return points.isEmpty ? nil : CFDInflowHistory(points: points.sorted { $0.time < $1.time })
        }
        guard let regex = try? NSRegularExpression(pattern: #"value\s+uniform\s*"# + vector) else { return nil }
        let ns = block as NSString
        guard let match = regex.firstMatch(in: block, range: NSRange(location: 0, length: ns.length)) else { return nil }
        let v = (1...3).compactMap { Double(ns.substring(with: match.range(at: $0))) }
        guard v.count == 3 else { return nil }
        return CFDInflowHistory(points: [(0, (v[0] * v[0] + v[1] * v[1] + v[2] * v[2]).squareRoot())])
    }
}
