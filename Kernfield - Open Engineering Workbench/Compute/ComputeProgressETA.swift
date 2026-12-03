//
//  ComputeProgressETA.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation

/// Formats elapsed / remaining time for long mesh & solver runs.
enum ComputeProgressETA {
    /// Human-readable ETA from overall fraction `0…1` and wall time since start.
    static func statusLine(fraction: Double, startedAt: Date, now: Date = Date()) -> String {
        let elapsed = max(0, now.timeIntervalSince(startedAt))
        let clamped = min(0.999, max(0, fraction))
        if clamped < 0.03 {
            return elapsed < 3 ? "starting…" : "elapsed \(formatDuration(elapsed))"
        }
        if clamped >= 0.995 {
            return L("finishing… · elapsed \(formatDuration(elapsed))")
        }
        let remaining = elapsed * (1.0 - clamped) / clamped
        return L("~\(formatDuration(remaining)) left · elapsed \(formatDuration(elapsed))")
    }

    static func percentLabel(_ fraction: Double) -> String {
        let pct = Int((min(1, max(0, fraction)) * 100).rounded())
        return "\(pct)%"
    }

    static func formatDuration(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds.rounded()))
        if s < 60 { return "\(s)s" }
        let m = s / 60
        let rs = s % 60
        if m < 60 {
            return rs == 0 ? "\(m) min" : "\(m)m \(rs)s"
        }
        let h = m / 60
        let rm = m % 60
        return rm == 0 ? "\(h)h" : "\(h)h \(rm)m"
    }
}

/// Parses coarse intra-step progress from OpenFOAM snappyHexMesh logs.
enum SnappyHexMeshLogProgress {
    /// Returns 0…1 progress inside the snappyHexMesh step (nil = unknown).
    static func fraction(fromLogText text: String) -> Double? {
        let lower = text.lowercased()
        if lower.contains("finished meshing")
            || lower.contains("end") && lower.contains("snappyhexmesh")
            || lower.contains("writing mesh to") && lower.contains("layer") {
            // Prefer explicit late markers below; keep this as soft upper bound.
        }
        if lower.contains("finished adding layers")
            || lower.contains("layer mesh statistics")
            || lower.contains("writing morphmesh") {
            return 0.96
        }

        if let iter = lastInt(in: text, pattern: #"Layer addition iteration\s+(\d+)"#) {
            return min(0.95, 0.72 + Double(iter) * 0.015)
        }
        if let iter = lastInt(in: text, pattern: #"Morph iteration\s+(\d+)"#) {
            return min(0.70, 0.48 + Double(iter) * 0.012)
        }
        if let phase = lastInt(in: text, pattern: #"Refinement phase\s+(\d+)"#) {
            return min(0.45, 0.05 + Double(phase) * 0.04)
        }
        if lower.contains("castellated mesh") || lower.contains("shell refinement") {
            return 0.12
        }
        if lower.contains("reading surfaces") || lower.contains("feature edge mesh") {
            return 0.04
        }
        return nil
    }

    private static func lastInt(in text: String, pattern: String) -> Int? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return nil
        }
        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard let last = matches.last, last.numberOfRanges >= 2 else { return nil }
        return Int(ns.substring(with: last.range(at: 1)))
    }
}
