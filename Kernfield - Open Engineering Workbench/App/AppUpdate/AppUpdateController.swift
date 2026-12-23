//
//  AppUpdateController.swift
//  Kernfield - Open Engineering Workbench
//

import AppKit
import Foundation

@MainActor
final class AppUpdateController {
    static let shared = AppUpdateController()

    private var isChecking = false

    /// Explicit user action from the app menu. Never runs automatically.
    func checkForUpdates(interactive: Bool = true) {
        guard !isChecking else { return }
        isChecking = true
        Task { @MainActor in
            defer { isChecking = false }
            do {
                let release = try await AppUpdateService.checkForUpdate()
                if interactive {
                    presentAvailable(release)
                }
            } catch let error as AppUpdateError where error == .noUpdate {
                if interactive {
                    presentAlert(
                        title: L("Check for Updates"),
                        message: L("Kernfield is up to date.")
                    )
                }
            } catch {
                if interactive {
                    presentAlert(
                        title: L("Check for Updates"),
                        message: error.localizedDescription
                    )
                }
            }
        }
    }

    private func presentAvailable(_ release: AppUpdateRelease) {
        let notes = release.notes?.trimmingCharacters(in: .whitespacesAndNewlines)
        var message = String(
            format: L("Version %@ (build %@) is available."),
            release.version,
            release.build
        )
        if let notes, !notes.isEmpty {
            message += "\n\n" + notes
        }
        message += "\n\n" + L("The package is downloaded over HTTPS, checked against the signed feed (SHA-256 and Ed25519), and for ZIP builds the nested app is checked for a Developer ID signature. App updates are separate from .kfmod module updates.")

        let alert = NSAlert()
        alert.messageText = L("Update Available")
        alert.informativeText = message
        alert.alertStyle = .informational
        alert.addButton(withTitle: L("Download…"))
        alert.addButton(withTitle: L("Cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        Task { @MainActor in
            do {
                // DMG packages skip nested codesign until the user mounts them;
                // ZIP packages are verified fully after download.
                let verifyCodesign = release.url.pathExtension.lowercased() == "zip"
                let file = try await AppUpdateService.downloadAndVerify(
                    release,
                    verifyCodesign: verifyCodesign
                )
                NSWorkspace.shared.activateFileViewerSelecting([file])
                NSWorkspace.shared.open(file)
                presentAlert(
                    title: L("Update Downloaded"),
                    message: L("A window with Kernfield and the Applications folder opens. Quit Kernfield, drag the new Kernfield onto Applications and choose Replace. Your projects and settings stay in place.")
                )
            } catch {
                presentAlert(title: L("Check for Updates"), message: error.localizedDescription)
            }
        }
    }

    private func presentAlert(title: String, message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .informational
        alert.addButton(withTitle: L("OK"))
        alert.runModal()
    }
}
