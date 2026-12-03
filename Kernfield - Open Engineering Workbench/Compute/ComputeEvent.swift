//
//  ComputeEvent.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation

/// Events from long-running work that other parts of the app (push
/// notifications, project timeline) react to. Producers call
/// `ComputeEventBus.shared.post(_:)` on the main actor; nothing here depends
/// on who listens.
enum ComputeEvent: Equatable, Sendable {
    /// A queued job (e.g. one variant of a CFD parameter or mesh study) ended.
    case jobFinished(ComputeJobSummary)
    /// The queue has no more pending jobs.
    case queueDrained(completed: Int, failed: Int)
    /// A run reached its convergence criterion (CFD residuals, rocket jet).
    case convergenceReached(module: String, caseName: String, detail: String)
}

struct ComputeJobSummary: Equatable, Sendable {
    var id: UUID
    /// Short name shown to the user, e.g. "Wing · v = 30 m/s".
    var title: String
    /// Module id, e.g. "cfd.openfoam" or "fem.calculix".
    var moduleID: String
    var succeeded: Bool
    /// One line with the key result or the error.
    var summary: String
    var casePath: String?
    /// Key figures such as ("Cd", "0.312"); shown in the timeline and pushes.
    var figures: [ComputeFigure] = []
    var finishedAt: Date = Date()
}

struct ComputeFigure: Equatable, Sendable, Codable {
    var label: String
    var value: String
}

@MainActor
final class ComputeEventBus {
    static let shared = ComputeEventBus()

    typealias Handler = @MainActor (ComputeEvent) -> Void
    private var handlers: [UUID: Handler] = [:]

    func post(_ event: ComputeEvent) {
        for handler in handlers.values { handler(event) }
    }

    /// Returns a token; pass it to `unsubscribe(_:)` to stop listening.
    @discardableResult
    func subscribe(_ handler: @escaping Handler) -> UUID {
        let token = UUID()
        handlers[token] = handler
        return token
    }

    func unsubscribe(_ token: UUID) {
        handlers[token] = nil
    }
}
