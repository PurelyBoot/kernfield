import Foundation

struct FormulaStudentMotorLoadBin: Codable, Equatable, Sendable {
    var rpmMin: Double
    var rpmMax: Double
    var torqueMin: Double
    var torqueMax: Double
    var count: Int

    var rpm: Double { (rpmMin + rpmMax) / 2 }
    var torqueNm: Double { (torqueMin + torqueMax) / 2 }
}

struct FormulaStudentMotorLoadCollective: Codable, Equatable, Sendable {
    var motor: String
    var sourceName: String
    var totalValidSamples: Int
    var bins: [FormulaStudentMotorLoadBin]

    var positiveSampleCount: Int { bins.filter { $0.torqueNm > 0 }.reduce(0) { $0 + $1.count } }
    var regenerativeSampleCount: Int { bins.filter { $0.torqueNm < 0 }.reduce(0) { $0 + $1.count } }

    /// A high observed operating quantile, never a motor capability limit.
    func observedPositiveTorqueQuantile(atRPM rpm: Double, fraction: Double = 0.99) -> Double? {
        let group = bins.filter { rpm >= $0.rpmMin && rpm < $0.rpmMax && $0.torqueNm > 0 && $0.count > 0 }
            .sorted { $0.torqueNm < $1.torqueNm }
        let total = group.reduce(0) { $0 + $1.count }
        guard total >= 100 else { return nil }
        let target = Double(total) * min(1, max(0, fraction))
        var accumulated = 0
        for bin in group {
            accumulated += bin.count
            if Double(accumulated) >= target { return bin.torqueNm }
        }
        return group.last?.torqueNm
    }

    func observedPositiveReferenceCurve() -> FormulaStudentTorqueCurve {
        let points = Set(bins.map(\.rpm)).sorted().compactMap { rpm -> FormulaStudentTorquePoint? in
            guard let torque = observedPositiveTorqueQuantile(atRPM: rpm) else { return nil }
            return .init(rpm: rpm, torqueNm: torque)
        }
        return .init(name: L("\(motor.uppercased()) observed p99 · not capability"), points: points)
    }
}

enum FormulaStudentMotorLoadCollectiveImporter {
    enum ImportError: LocalizedError {
        case invalidHeader(String)
        case invalidRow(String, Int)
        case duplicateMotor(String)
        case incompleteMotors

        var errorDescription: String? {
            switch self {
            case .invalidHeader(let name): L("Unexpected load-collective columns in \(name).")
            case .invalidRow(let name, let line): L("Invalid load-collective row in \(name), line \(line).")
            case .duplicateMotor(let motor): L("More than one load collective for \(motor.uppercased()).")
            case .incompleteMotors: L("Select one CSV each for FL, FR, RL and RR.")
            }
        }
    }

    static func load(files: [URL]) throws -> [FormulaStudentMotorLoadCollective] {
        var parsed: [FormulaStudentMotorLoadCollective] = []
        for file in files where file.pathExtension.lowercased() == "csv" {
            let collective = try parse(file)
            guard !parsed.contains(where: { $0.motor == collective.motor }) else {
                throw ImportError.duplicateMotor(collective.motor)
            }
            parsed.append(collective)
        }
        guard Set(parsed.map(\.motor)) == Set(["fl", "fr", "rl", "rr"]) else {
            throw ImportError.incompleteMotors
        }
        return parsed.sorted { $0.motor < $1.motor }
    }

    static func parse(_ file: URL) throws -> FormulaStudentMotorLoadCollective {
        let text = try String(contentsOf: file, encoding: .utf8)
        let lines = text.split(whereSeparator: \.isNewline)
        let expected = ["Time", "gearbox", "rpm", "torque", "percentage", "rpm_min", "rpm_max", "torque_min", "torque_max", "count", "total_valid_samples"]
        guard let header = lines.first?.split(separator: ",", omittingEmptySubsequences: false).map({ String($0).trimmingCharacters(in: CharacterSet(charactersIn: "\" \r")) }),
              header == expected else { throw ImportError.invalidHeader(file.lastPathComponent) }
        var bins: [FormulaStudentMotorLoadBin] = []
        var motor: String?
        var reportedTotal: Int?
        for (index, line) in lines.dropFirst().enumerated() {
            let columns = line.split(separator: ",", omittingEmptySubsequences: false).map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            guard columns.count == expected.count,
                  let rpmMin = Double(columns[5]), let rpmMax = Double(columns[6]),
                  let torqueMin = Double(columns[7]), let torqueMax = Double(columns[8]),
                  let count = Int(columns[9]), let total = Int(columns[10]),
                  rpmMin.isFinite, rpmMax.isFinite, torqueMin.isFinite, torqueMax.isFinite,
                  rpmMin < rpmMax, torqueMin < torqueMax, count >= 0, total > 0,
                  ["fl", "fr", "rl", "rr"].contains(columns[1]),
                  motor == nil || motor == columns[1],
                  reportedTotal == nil || reportedTotal == total else {
                throw ImportError.invalidRow(file.lastPathComponent, index + 2)
            }
            motor = columns[1]
            reportedTotal = total
            bins.append(.init(rpmMin: rpmMin, rpmMax: rpmMax, torqueMin: torqueMin, torqueMax: torqueMax, count: count))
        }
        guard let motor, let reportedTotal,
              bins.reduce(0, { $0 + $1.count }) == reportedTotal else {
            throw ImportError.invalidRow(file.lastPathComponent, lines.count)
        }
        return .init(motor: motor, sourceName: file.lastPathComponent, totalValidSamples: reportedTotal, bins: bins)
    }
}
