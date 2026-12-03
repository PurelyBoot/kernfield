//
//  ControlDictPatcher.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation

enum ControlDictPatcher {
    /// Update `endTime` / `writeInterval` in an existing case without rewriting the whole case.
    static func updateTiming(
        casePath: String,
        endTime: Double,
        writeInterval: Double,
        timeStepSeconds: Double = 1
    ) throws {
        let url = URL(fileURLWithPath: casePath).appendingPathComponent("system/controlDict")
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw ControlDictPatcherError.missingControlDict
        }

        var text = try String(contentsOf: url, encoding: .utf8)
        let steps = max(1, Int(endTime.rounded()))
        var write = max(1, Int(writeInterval.rounded()))
        if write > steps {
            write = steps
        }

        let end = Double(steps) * timeStepSeconds
        text = replaceDictionaryEntry(named: "endTime", with: OpenFOAMNumberFormatting.formatOpenFOAMNumber(end), in: text)
        // Adaptive Δt writes on physical time; older cases count steps.
        let writeValue = usesAdjustableTime(text)
            ? OpenFOAMNumberFormatting.formatOpenFOAMNumber(Double(write) * timeStepSeconds) : "\(write)"
        text = replaceDictionaryEntry(named: "writeInterval", with: writeValue, in: text)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    /// Re-times the vortex frame function objects (if the case has them) so the
    /// chosen frame count spreads over the actual run length.
    static func usesAdjustableTime(_ controlDict: String) -> Bool {
        controlDict.range(of: #"\badjustTimeStep\s+(yes|on|true)\s*;"#, options: .regularExpression) != nil
    }

    static func updateVortexFrameInterval(casePath: String, interval: Int, timeStepSeconds: Double = 1) throws {
        let url = URL(fileURLWithPath: casePath).appendingPathComponent("system/controlDict")
        var text = try String(contentsOf: url, encoding: .utf8)
        guard interval > 0,
              let start = text.range(of: OpenFOAMVortexPipeline.frameQFunctionName) else { return }
        let tail = String(text[start.lowerBound...])
        guard let regex = try? NSRegularExpression(pattern: #"\b(executeInterval|writeInterval)(\s+)[0-9.eE+-]+"#) else { return }
        let value = usesAdjustableTime(text)
            ? OpenFOAMNumberFormatting.formatOpenFOAMNumber(Double(interval) * timeStepSeconds) : "\(interval)"
        let patched = regex.stringByReplacingMatches(
            in: tail,
            range: NSRange(tail.startIndex..., in: tail),
            withTemplate: "$1$2\(value)"
        )
        text.replaceSubrange(start.lowerBound..., with: patched)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    /// `latestTime` continues from the newest written time folder;
    /// `startTime` (the default of a new case) starts from the initial fields.
    static func setStartFrom(casePath: String, continuing: Bool) throws {
        let url = URL(fileURLWithPath: casePath).appendingPathComponent("system/controlDict")
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw ControlDictPatcherError.missingControlDict
        }
        let text = try String(contentsOf: url, encoding: .utf8)
        try replaceDictionaryEntry(named: "startFrom", with: continuing ? "latestTime" : "startTime", in: text)
            .write(to: url, atomically: true, encoding: .utf8)
    }

    private static func replaceDictionaryEntry(named key: String, with value: String, in text: String) -> String {
        let pattern = #"(\b\#(key)\b\s+)([^\s;]+)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        let range = NSRange(text.startIndex..., in: text)
        // Only patch the first top-level occurrence (controlDict timing), not nested
        // function entries like forceCoeffs.writeInterval.
        guard let match = regex.firstMatch(in: text, range: range) else { return text }
        return regex.stringByReplacingMatches(
            in: text,
            range: match.range,
            withTemplate: "$1\(value)"
        )
    }
}

enum ControlDictPatcherError: LocalizedError {
    case missingControlDict

    var errorDescription: String? {
        switch self {
        case .missingControlDict:
            return L("system/controlDict not found in the case.")
        }
    }
}
