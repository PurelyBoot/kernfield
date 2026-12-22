import Foundation

struct ComputeTimingEntry: Codable, Equatable, Identifiable, Sendable {
    var stage: String
    var durationSeconds: Double
    var finishedAt: Date
    var succeeded: Bool
    /// Kernfield version that ran the stage; nil up to 1.10.10.
    var appVersion: String? = nil
    var id: String { stage }
}

enum ComputeTimingStore {
    static let fileName = "kernfield-compute-timing.json"

    static func load(casePath: String) -> [ComputeTimingEntry] {
        guard !casePath.isEmpty else { return [] }
        let url = URL(fileURLWithPath: casePath).appendingPathComponent(fileName)
        guard let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([ComputeTimingEntry].self, from: data)) ?? []
    }

    static func record(casePath: String, stage: String, startedAt: Date, succeeded: Bool) {
        guard !casePath.isEmpty else { return }
        let finishedAt = Date()
        var entries = load(casePath: casePath)
        entries.removeAll { $0.stage == stage }
        entries.append(.init(
            stage: stage,
            durationSeconds: max(0, finishedAt.timeIntervalSince(startedAt)),
            finishedAt: finishedAt,
            succeeded: succeeded,
            appVersion: OutdatedResultCheck.currentVersion
        ))
        let url = URL(fileURLWithPath: casePath).appendingPathComponent(fileName)
        guard let data = try? JSONEncoder().encode(entries) else { return }
        try? data.write(to: url, options: .atomic)
    }

    static func remove(casePath: String, stages: Set<String>) {
        guard !casePath.isEmpty else { return }
        let entries = load(casePath: casePath).filter { !stages.contains($0.stage) }
        let url = URL(fileURLWithPath: casePath).appendingPathComponent(fileName)
        guard let data = try? JSONEncoder().encode(entries) else { return }
        try? data.write(to: url, options: .atomic)
    }
}
