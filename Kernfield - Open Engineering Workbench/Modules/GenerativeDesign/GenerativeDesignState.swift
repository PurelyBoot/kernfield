//
//  GenerativeDesignState.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation
import Observation

/// UI state of the generative design module (owned by `WorkbenchModel`).
@MainActor @Observable
final class GenerativeDesignState {
    var settings: GenerativeDesignSettings = .standard
    var step: GenerativeDesignWorkbenchStep = .process
    var statusText = L("Pick a manufacturing process, then run. Loads, supports and material come from the FEM setup.")
    var isRunning = false
    /// Iterates of the run in progress (convergence chart).
    var liveHistory: [TopologyOptimizationIterate] = []
    var liveProcess: ManufacturingProcess?
    /// Finished runs, newest last.
    var results: [GenerativeDesignResult] = []
    var selectedResultID: UUID?
    var previewMesh: ResultsMeshData?
    var deformationScale: Double = 0
    /// Results of the last "Compare processes" run, one per process.
    var comparison: [GenerativeDesignResult] = []
    @ObservationIgnored var task: Task<Void, Never>?
    @ObservationIgnored var cancelFlag = GenerativeCancelFlag()

    var selectedResult: GenerativeDesignResult? {
        results.first { $0.id == selectedResultID } ?? results.last
    }

    func reset() {
        task?.cancel()
        cancelFlag.cancel()
        settings = .standard
        step = .process
        isRunning = false
        liveHistory = []
        liveProcess = nil
        results = []
        selectedResultID = nil
        previewMesh = nil
        comparison = []
    }
}

/// Thread-safe cancellation flag polled by the optimiser.
final class GenerativeCancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    func cancel() { lock.lock(); cancelled = true; lock.unlock() }
    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
}
