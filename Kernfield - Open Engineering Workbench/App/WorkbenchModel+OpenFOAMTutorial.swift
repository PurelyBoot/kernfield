//
//  WorkbenchModel+OpenFOAMTutorial.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation

/// The upstream tutorial selected on the Case type page. Lives in the model, so
/// a run and its result survive leaving the page.
@MainActor @Observable
final class OpenFOAMTutorialSession {
    var caseURL: URL?
    var progress = OpenFOAMTutorialProgress()
    var startedAt: Date?
    var endedAt: Date?
    var isRunning = false
    var stopRequested = false
    /// Problem before or outside the script, e.g. no compute environment.
    var message = ""
    @ObservationIgnored fileprivate var task: Task<Void, Never>?

    func select(_ url: URL) {
        guard !isRunning else { return }
        caseURL = url
        message = ""
        let record = OpenFOAMTutorialProgress.Record.load(caseURL: url)
        startedAt = record?.startedAt
        endedAt = record?.endedAt
        progress = OpenFOAMTutorialProgress()
        Task { await refresh() }
    }

    func refresh() async {
        guard let url = caseURL else { return }
        let running = isRunning
        let read = await Task.detached(priority: .utility) { OpenFOAMTutorialProgress.read(caseURL: url, isRunning: running) }.value
        guard caseURL == url, isRunning == running else { return }
        progress = read
    }

    /// "foamRun · 0.022 / 0.1 s"
    var statusLine: String {
        guard let step = progress.currentStep else { return L("Preparing the tutorial…") }
        guard OpenFOAMTutorialProgress.isSolver(step.name), let time = progress.latestTime else {
            return [step.name, OpenFOAMProgramGuide.purpose(of: step.name)].compactMap { $0 }.joined(separator: " · ")
        }
        let end = progress.endTime.map { " / " + OpenFOAMTutorialProgress.format($0) } ?? ""
        let value = OpenFOAMTutorialProgress.format(time) + end
        return progress.countsIterations ? L("\(step.name) · iteration \(value)") : L("\(step.name) · simulated time \(value) s")
    }
}

extension WorkbenchModel {
    func runOpenFOAMTutorial() {
        let session = openFOAMTutorial
        guard let url = session.caseURL, !session.isRunning, !isComputeBusy else { return }
        session.isRunning = true
        session.stopRequested = false
        session.message = ""
        session.startedAt = Date()
        session.endedAt = nil
        session.progress = OpenFOAMTutorialProgress()
        isComputeBusy = true
        computeProgress = 0
        computeDetail = L("Preparing the tutorial…")
        statusMessage = L("OpenFOAM tutorial \(url.lastPathComponent)…")

        let watcher = Task { @MainActor in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled, session.isRunning else { return }
                await session.refresh()
                guard !Task.isCancelled, session.isRunning else { return }
                self.computeProgress = session.progress.fraction
                self.computeDetail = L("Tutorial: \(session.statusLine)")
            }
        }
        session.task = Task { @MainActor in
            let backend = computeBackend
            var outcome = OpenFOAMTutorialProgress.Outcome.failed
            do {
                if !backend.status.isReady { try await backend.start() }
                let code = session.stopRequested ? 1 : try await OpenFOAMTutorialCases.run(at: url, compute: backend, settings: computeSettings)
                outcome = session.stopRequested ? .stopped : (code == 0 ? .finished : .failed)
            } catch {
                session.message = error.localizedDescription
                if session.stopRequested { outcome = .stopped }
            }
            if outcome == .finished {
                await OpenFOAMTutorialCases.evaluateFields(at: url, compute: backend, settings: computeSettings)
            }
            watcher.cancel()
            session.endedAt = Date()
            OpenFOAMTutorialProgress.Record(startedAt: session.startedAt ?? Date(), endedAt: session.endedAt, outcome: outcome).save(caseURL: url)
            session.isRunning = false
            await session.refresh()
            isComputeBusy = false
            computeDetail = ""
            computeProgress = 0
            switch session.progress.outcome {
            case .finished: statusMessage = L("Tutorial \(url.lastPathComponent) finished.")
            case .stopped: statusMessage = L("Tutorial \(url.lastPathComponent) stopped.")
            default: statusMessage = L("Tutorial \(url.lastPathComponent) failed at \(session.progress.failedStep?.name ?? "Allrun").")
            }
        }
    }

    func stopOpenFOAMTutorial() async {
        let session = openFOAMTutorial
        guard session.isRunning, let url = session.caseURL else { return }
        session.stopRequested = true
        computeDetail = L("Stopping the tutorial…")
        // Repeated, because a stop during start-up finds no process yet.
        while session.isRunning {
            do { try await OpenFOAMTutorialCases.stop(at: url, compute: computeBackend, settings: computeSettings) } catch {
                session.message = error.localizedDescription
                break
            }
            try? await Task.sleep(for: .seconds(1))
        }
        await session.task?.value
    }
}
