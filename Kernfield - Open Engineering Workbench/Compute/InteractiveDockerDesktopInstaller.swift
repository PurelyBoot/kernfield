import Foundation

/// Opens a real Terminal session so Homebrew can request an administrator
/// password. A private status file lets Kernfield resume automatically.
enum InteractiveDockerDesktopInstaller {
    enum InstallationError: LocalizedError {
        case terminalFailed
        case installationFailed(String)
        case timedOut
        case engineTimedOut

        var errorDescription: String? {
            switch self {
            case .terminalFailed: return L("Terminal could not be opened for Docker Desktop installation.")
            case .installationFailed(let detail): return L("Docker Desktop installation failed: \(detail)")
            case .timedOut: return L("Installation did not finish within 20 minutes. Check the Terminal window.")
            case .engineTimedOut: return L("Docker Desktop was installed, but its engine did not become ready. Complete Docker Desktop's first-run setup and retry.")
            }
        }
    }

    struct Session {
        let directory: URL
        let resultURL: URL
        let logURL: URL

        func result() -> String? {
            try? String(contentsOf: resultURL, encoding: .utf8)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }

        func logTail() -> String {
            guard let text = try? String(contentsOf: logURL, encoding: .utf8) else { return "" }
            return String(text.suffix(3_000))
        }

        func cleanup() { try? FileManager.default.removeItem(at: directory) }
    }

    static func launch() throws -> Session {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("kernfield-docker-install-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        let resultURL = directory.appendingPathComponent("result")
        let logURL = directory.appendingPathComponent("install.log")
        let commandURL = directory.appendingPathComponent("Install Docker Desktop.command")
        let script = commandScript(resultPath: resultURL.path, logPath: logURL.path)
        try script.write(to: commandURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: commandURL.path)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = ["-a", "Terminal", commandURL.path]
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            try? FileManager.default.removeItem(at: directory)
            throw InstallationError.terminalFailed
        }
        return Session(directory: directory, resultURL: resultURL, logURL: logURL)
    }

    static func commandScript(resultPath: String, logPath: String) -> String {
        let result = ShellQuoting.quote(resultPath)
        let log = ShellQuoting.quote(logPath)
        return """
        #!/bin/zsh
        set -e -o pipefail
        export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
        result=\(result)
        log=\(log)
        finish() {
          code=$?
          if (( code == 0 )); then
            print -r -- success > "$result"
          else
            print -r -- "failure:$code" > "$result"
          fi
        }
        trap finish EXIT
        if ! command -v brew >/dev/null; then
          print -r -- "Homebrew is required to install Docker Desktop." | tee "$log"
          exit 2
        fi
        if [[ -d /Applications/Docker.app ]]; then
          print -r -- "Docker Desktop is already installed." | tee "$log"
        else
          brew install --cask docker-desktop 2>&1 | tee "$log"
        fi
        print -r -- "Installation finished. Return to Kernfield." | tee -a "$log"
        """
    }

    static func waitForInstallation(_ session: Session, onProgress: @MainActor (String) -> Void) async throws {
        for _ in 0..<600 {
            try Task.checkCancellation()
            if let result = session.result() {
                if result == "success" { return }
                throw InstallationError.installationFailed(session.logTail().isEmpty ? result : session.logTail())
            }
            let tail = session.logTail()
            if !tail.isEmpty { await onProgress(tail) }
            try await Task.sleep(for: .seconds(2))
        }
        throw InstallationError.timedOut
    }

    static func openAndWaitForEngine(onProgress: @MainActor (String) -> Void) async throws {
        let open = Process()
        open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        open.arguments = ["-a", "Docker"]
        try open.run()
        open.waitUntilExit()
        guard open.terminationStatus == 0 else { throw InstallationError.engineTimedOut }
        for _ in 0..<150 {
            try Task.checkCancellation()
            if await engineReady() { return }
            await onProgress(L("Docker Desktop is starting. Complete its first-run setup if prompted."))
            try await Task.sleep(for: .seconds(2))
        }
        throw InstallationError.engineTimedOut
    }

    static func engineReady() async -> Bool {
        guard let docker = DockerExecutable.resolve() else { return false }
        return await Task.detached {
            let process = Process()
            process.executableURL = docker
            process.arguments = ["--context", "desktop-linux", "info", "--format", "{{.ServerVersion}}"]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            do {
                try process.run()
                process.waitUntilExit()
                return process.terminationStatus == 0
            } catch { return false }
        }.value
    }
}
