//
//  WorkbenchModel+RocketVideo.swift
//  Kernfield - Open Engineering Workbench
//

import AppKit
import Foundation

extension WorkbenchModel {
    /// Writes the transient jet frames as an H.264 MP4 into the project's exports folder.
    func exportRocketJetMP4(mode: RocketJetDisplayMode, framesPerSecond: Int = 25) async {
        guard let result = rocketJetResult else { return }
        rocketJetStatusText = L("Rendering video…")
        let images = RocketJetVideo.images(result: result, mode: mode)
        do {
            let url = try await PreviewCapture.writeMP4(
                frames: images,
                fps: max(1, min(60, framesPerSecond)),
                suggestedName: "\(project.name)-rocket-jet-\(mode.rawValue)",
                exportDirectory: exportsDirectoryURL(for: .rocket)
            )
            rocketJetStatusText = String(format: L("Exported video %@"), url.lastPathComponent)
            statusMessage = rocketJetStatusText
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch PreviewCaptureError.cancelled {
            rocketJetStatusText = L("Export cancelled.")
        } catch {
            rocketJetStatusText = error.localizedDescription
            statusMessage = rocketJetStatusText
        }
    }

    /// One MP4 per display mode (visual, temperature, velocity, pressure,
    /// schlieren) into exports/Rocket/. Progress goes to the jet status line;
    /// the Finder shows the folder once at the end when `revealInFinder` is set.
    @discardableResult
    func exportAllRocketJetMP4s(framesPerSecond: Int = 25, revealInFinder: Bool = true) async -> (written: [URL], failures: [String]) {
        guard let result = rocketJetResult, let directory = exportsDirectoryURL(for: .rocket) else {
            rocketJetStatusText = L("Save the project first.")
            return ([], [])
        }
        let modes = RocketJetDisplayMode.allCases
        var written: [URL] = []
        var failures: [String] = []
        for (index, mode) in modes.enumerated() {
            rocketJetStatusText = String(format: L("Rendering video %d of %d (%@)…"), index + 1, modes.count, mode.title)
            await Task.yield()
            // AppKit drawing stays on the main actor.
            let images = RocketJetVideo.images(result: result, mode: mode)
            do {
                written.append(try await PreviewCapture.writeMP4(
                    frames: images,
                    fps: max(1, min(60, framesPerSecond)),
                    suggestedName: "\(project.name)-rocket-jet-\(mode.rawValue)",
                    exportDirectory: directory
                ))
            } catch {
                failures.append(L("Jet video \(mode.title) failed: \(error.localizedDescription)"))
            }
        }
        rocketJetStatusText = String(format: L("Exported %d jet videos to exports/Rocket."), written.count)
        statusMessage = rocketJetStatusText
        if revealInFinder, !written.isEmpty {
            NSWorkspace.shared.activateFileViewerSelecting(written)
        }
        return (written, failures)
    }
}
