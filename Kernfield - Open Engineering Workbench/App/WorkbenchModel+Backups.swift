import Foundation

extension WorkbenchModel {
    /// Restore point of the last saved state. Without a project bundle there is nothing to protect.
    func backUpProject(_ reason: ProjectBackup.Reason) throws {
        guard let url = projectBundleURL else { return }
        try projectStore.createBackup(in: url, reason: reason)
        projectBackups = projectStore.backups(in: url)
    }

    func backUpProjectNow() {
        do {
            try ensureProjectCanChange()
            try saveProject()
            try backUpProject(.manual)
            statusMessage = L("Project backup created.")
        } catch { statusMessage = error.localizedDescription }
    }

    func refreshProjectBackups() {
        projectBackups = projectBundleURL.map { projectStore.backups(in: $0) } ?? []
    }

    /// The current state is backed up first, so restoring can itself be taken back.
    func restoreProjectBackup(_ backup: ProjectBackup) {
        guard let url = projectBundleURL, !recoveryAvailable else { return }
        do {
            try ensureProjectCanChange()
            try saveProject()
            try backUpProject(.restore)
            try projectStore.restoreBackup(backup, in: url)
            try openProject(at: url)
            statusMessage = L("Backup restored. The state before it is in the backup list.")
        } catch { statusMessage = error.localizedDescription }
    }
}
