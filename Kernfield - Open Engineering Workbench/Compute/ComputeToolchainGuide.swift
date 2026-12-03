//
//  ComputeToolchainGuide.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation

enum ComputeToolchainTool: String, CaseIterable, Sendable {
    case multipass
    case docker
    case colima
    case openFOAM
    case gmsh
    case calculiX

    nonisolated var title: String {
        switch self {
        case .multipass: return "Multipass"
        case .docker: return "Docker Desktop"
        case .colima: return "Colima"
        case .openFOAM: return "OpenFOAM"
        case .gmsh: return "gmsh"
        case .calculiX: return "CalculiX (ccx)"
        }
    }
}

struct ToolchainHelpPresentation: Identifiable, Equatable, Sendable {
    var id = UUID()
    var title: String
    var message: String
}

/// Human-readable install guidance for Mac host + kernfield VM tools.
enum ComputeToolchainGuide: Sendable {
    static let preflightTimeoutSeconds: TimeInterval = 45

    nonisolated static func help(for tools: [ComputeToolchainTool], detail: String? = nil) -> ToolchainHelpPresentation {
        let unique = Array(Set(tools)).sorted { $0.rawValue < $1.rawValue }
        let title: String
        if unique.count == 1 {
            title = "\(unique[0].title) missing"
        } else {
            title = L("Compute toolchain incomplete")
        }

        var sections: [String] = []
        if let detail, !detail.isEmpty {
            sections.append(detail)
        }
        sections.append(contentsOf: unique.map(instructions(for:)))
        sections.append(footer)

        return ToolchainHelpPresentation(
            title: title,
            message: sections.joined(separator: "\n\n")
        )
    }

    nonisolated static func instructions(for tool: ComputeToolchainTool) -> String {
        switch tool {
        case .colima:
            return L("""
            Colima (on this Mac)
            • Free, open-source Docker engine. On Apple silicon it uses Apple's Virtualization framework, and OpenFOAM runs natively from the arm64 packages.
            • Settings → Install / remove compute tools installs Colima and the Docker CLI with Homebrew and sizes the Kernfield VM to this Mac.
            • Manual install: brew install colima docker
            """)
        case .docker:
            return L("""
            Docker Desktop (on this Mac)
            • Install: https://docs.docker.com/desktop/setup/install/mac-install/
            • Start Docker Desktop and complete its first-run setup.
            • Use Settings → Install / remove compute tools to build the Kernfield image.
            """)
        case .multipass:
            return L("""
            Multipass (on this Mac)
            • Install: https://canonical.com/multipass
              or: brew install --cask multipass
            • Create/start the VM used in Settings (default name: kernfield)
              multipass launch --name kernfield
              multipass start kernfield
            • Mount your cases folder (required for Mesh / Solve), e.g.:
              multipass mount "$HOME/Kernfield" kernfield:/home/ubuntu/Kernfield-mac
            • Then set Mac/Remote mount paths in Kernfield → Settings to the same pair
              (or use Settings → Apply live mount paths).
            • After restarting the VM, remount if Multipass dropped the mount.
            """)

        case .openFOAM:
            return L("""
            OpenFOAM (inside the kernfield VM)
            • Enter the VM: multipass shell kernfield
            • Install OpenFOAM 13 (or your chosen version), then ensure the bashrc path
              matches Settings → Environment bootstrap
              (default: /opt/openfoam13/etc/bashrc).
            • Quick check inside the VM:
              source /opt/openfoam13/etc/bashrc
              command -v blockMesh && command -v simpleFoam
            """)

        case .gmsh:
            return L("""
            gmsh (inside the kernfield VM — required for FEM mesh)
            • multipass shell kernfield
            • Ubuntu/Debian:
              sudo apt update
              sudo apt install -y gmsh
            • Verify: command -v gmsh && gmsh -version
            """)

        case .calculiX:
            return L("""
            CalculiX / ccx (inside the kernfield VM — required for FEM solve)
            • multipass shell kernfield
            • Ubuntu/Debian:
              sudo apt update
              sudo apt install -y calculix-ccx
            • Verify: command -v ccx
              (some packages also provide `ccx_2.xx`; Kernfield looks for `ccx`)
            """)
        }
    }

    nonisolated private static var footer: String {
        L("After installing, use Settings → Refresh status, then retry Mesh / Solve.")
    }

    /// Shared-folder / path mismatch (case exists on Mac but not inside the VM).
    nonisolated static func mountHelp(
        detail: String?,
        vmName: String,
        macPath: String,
        remotePath: String,
        liveMounts: [MultipassMount] = [],
        provider: ComputeProvider = .multipass
    ) -> ToolchainHelpPresentation {
        var sections: [String] = []
        if let detail, !detail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            sections.append(detail)
        }
        if provider.usesDocker {
            sections.append(L("""
            The Kernfield container mounts the case folder when it is created.

            Current Settings:
              Mac:       \(macPath.isEmpty ? "(empty)" : macPath)
              Container: \(remotePath.isEmpty ? "(empty)" : remotePath)

            Use Settings → Install / remove compute tools → Install / repair to recreate the container with these paths.
            """))
            return ToolchainHelpPresentation(title: L("Shared mount missing"), message: sections.joined(separator: "\n\n"))
        }

        sections.append(
            L("""
            Shared mount required
            Kernfield writes cases on the Mac and runs solvers inside the VM. The Mac folder must be mounted into the VM, and Settings must use that same pair of paths.

            Current Settings:
              Mac:    \(macPath.isEmpty ? "(empty)" : macPath)
              Remote: \(remotePath.isEmpty ? "(empty)" : remotePath)
            """)
        )

        if liveMounts.isEmpty {
            sections.append(
                L("""
                No Multipass mounts reported for “\(vmName)”.
                Mount your cases folder, then refresh Settings:
                  multipass mount \(ShellQuoting.quote(macPath.isEmpty ? "$HOME/Kernfield" : macPath)) \(vmName):\(remotePath.isEmpty ? "/home/ubuntu/Kernfield-mac" : remotePath)
                """)
            )
        } else {
            let listed = liveMounts.map { "  \($0.macPath)  →  \($0.remotePath)" }.joined(separator: "\n")
            sections.append(
                L("""
                Live Multipass mounts on “\(vmName)”:
                \(listed)

                Fix options:
                1) Settings → Apply live mount paths, recreate the case under that Mac folder, then Mesh again.
                2) Or mount your Settings Mac path into the VM:
                  multipass mount \(ShellQuoting.quote(macPath.isEmpty ? "/path/on/mac" : macPath)) \(vmName):\(remotePath.isEmpty ? "/home/ubuntu/kernfield-cases" : remotePath)
                """)
            )
        }

        sections.append(L("Then use Settings → Refresh status and retry."))

        return ToolchainHelpPresentation(
            title: L("Shared mount missing"),
            message: sections.joined(separator: "\n\n")
        )
    }

    /// Classifies compute failures so mount/cd errors are not shown as “gmsh missing”.
    nonisolated static func presentation(for error: ComputeBackendError, settings: ComputeSettings, liveMounts: [MultipassMount] = []) -> ToolchainHelpPresentation? {
        switch error {
        case .missingToolchain(let message):
            return ToolchainHelpPresentation(title: L("Toolchain setup required"), message: message)
        case .timedOut(let message):
            return ToolchainHelpPresentation(title: L("Compute timed out"), message: message)
        case .notReady(let message):
            if looksLikeMountFailure(message) || message.localizedCaseInsensitiveContains("multipass") {
                if looksLikeMountFailure(message) {
                    return mountHelp(
                        detail: message,
                        vmName: settings.vmName,
                        macPath: settings.macPath,
                        remotePath: settings.remotePath,
                        liveMounts: liveMounts,
                        provider: settings.provider
                    )
                }
                return ToolchainHelpPresentation(title: L("Compute not ready"), message: message)
            }
            return nil
        case .executionFailed(let message):
            if looksLikeMountFailure(message) {
                return mountHelp(
                    detail: message,
                    vmName: settings.vmName,
                    macPath: settings.macPath,
                    remotePath: settings.remotePath,
                    liveMounts: liveMounts,
                    provider: settings.provider
                )
            }
            if looksLikeMissingBinary(message) {
                let tools = inferredMissingTools(from: message)
                return help(for: tools.isEmpty ? [.multipass] : tools, detail: message)
            }
            return nil
        case .notImplemented:
            return nil
        }
    }

    nonisolated static func looksLikeMountFailure(_ message: String) -> Bool {
        // Kernfield's own progress notes in solver output ("Kernfield: …") are
        // not failures and must not trigger the mount help.
        let lower = message
            .split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("Kernfield:") }
            .joined(separator: "\n")
            .lowercased()
        if lower.contains("cd:") && lower.contains("no such file") { return true }
        if lower.contains("shared mount") { return true }
        if lower.contains("mount path") { return true }
        if lower.contains("not under the configured mac mount") { return true }
        if lower.contains("missing:root") || lower.contains("missing:case") { return true }
        if lower.contains("mac/remote mount") { return true }
        // German translations of Kernfield's own mount messages (Localizable.xcstrings
        // keeps these fragments stable): "Mount-Pfad", "gemeinsamen Mount".
        if lower.contains("mount-pfad") || (lower.contains("gemeinsam") && lower.contains("mount")) { return true }
        return false
    }

    nonisolated static func looksLikeMissingBinary(_ message: String) -> Bool {
        if looksLikeMountFailure(message) { return false }
        let lower = message.lowercased()
        if lower.contains("not found — install") { return true }
        if lower.contains("command not found") { return true }
        if lower.contains("gmsh not found") || lower.contains("ccx not found") { return true }
        if lower.contains("missing:gmsh") || lower.contains("missing:ccx") { return true }
        if lower.contains("missing:blockmesh") || lower.contains("missing:simplefoam") { return true }
        if lower.contains("multipass was not found") || lower.contains("multipass wurde nicht gefunden") { return true }
        return false
    }

    nonisolated static func inferredMissingTools(from message: String) -> [ComputeToolchainTool] {
        var tools: [ComputeToolchainTool] = []
        let lower = message.lowercased()
        if lower.contains("gmsh") { tools.append(.gmsh) }
        if lower.contains("ccx") || lower.contains("calculix") { tools.append(.calculiX) }
        if lower.contains("blockmesh") || lower.contains("simplefoam") || lower.contains("openfoam") {
            tools.append(.openFOAM)
        }
        if lower.contains("multipass") { tools.append(.multipass) }
        return tools
    }
}

/// Fast checks before long mesh/solve jobs so missing tools fail with guidance instead of hanging.
struct ComputeToolchainPreflight {
    var compute: any ComputeBackend
    var settings: ComputeSettings
    var timeoutSeconds: TimeInterval = ComputeToolchainGuide.preflightTimeoutSeconds

    func ensureMultipassOnMac() throws {
        // Only the Multipass backend needs the host binary.
        guard compute.id == "multipass" else { return }
        guard MultipassExecutable.resolve() != nil else {
            throw ComputeBackendError.missingToolchain(
                ComputeToolchainGuide.help(for: [.multipass]).message
            )
        }
    }

    func ensureVMReady(progress: (@MainActor (String) -> Void)? = nil) async throws {
        try ensureMultipassOnMac()
        await compute.refreshStatus()
        if !compute.status.isReady {
            await progress?(L("Starting \(compute.displayName)…"))
            try await compute.start()
            await compute.refreshStatus()
        }
        if !compute.status.isReady {
            throw ComputeBackendError.notReady(
                L("""
                Multipass VM “\(settings.vmName)” is not running.
                Start it from Settings, or:
                  multipass start \(settings.vmName)

                \(ComputeToolchainGuide.instructions(for: .multipass))
                """)
            )
        }
        if settings.macPath.isEmpty || settings.remotePath.isEmpty, compute.pathMapping == nil {
            throw ComputeBackendError.notReady(
                L("""
                Mac/remote mount paths are not configured.
                Mount a folder into the VM and set both paths in Settings.

                \(ComputeToolchainGuide.instructions(for: .multipass))
                """)
            )
        }
    }

    /// Ensures Settings paths map into a real directory inside the VM (and optionally the case folder).
    func ensureSharedMount(
        casePath: String? = nil,
        progress: (@MainActor (String) -> Void)? = nil
    ) async throws {
        try await ensureVMReady(progress: progress)

        // The app may have been opened while the VM still has the previous
        // external-drive mount attached. Rebind the target to the managed local
        // work folder before checking or running a case.
        if let multipass = compute as? MultipassComputeBackend,
           !settings.macPath.isEmpty, !settings.remotePath.isEmpty {
            let source = MultipassComputeBackend.sanitizedPath(settings.macPath)
            let target = MultipassComputeBackend.sanitizedPath(settings.remotePath)
            let matchingMount = multipass.lastInfo?.mounts.first(where: {
                MultipassComputeBackend.sanitizedPath($0.remotePath) == target
            })
            if matchingMount.map({ MultipassComputeBackend.sanitizedPath($0.macPath) != source }) ?? true {
                await progress?(L("Mounting local case workspace into the VM…"))
                try await multipass.applyMount(macPath: source, remotePath: target)
            }
        }

        guard let mapping = compute.pathMapping ?? settings.pathMapping else {
            throw ComputeBackendError.notReady(
                ComputeToolchainGuide.mountHelp(
                    detail: L("Mac/remote mount paths are not configured."),
                    vmName: settings.vmName,
                    macPath: settings.macPath,
                    remotePath: settings.remotePath,
                    liveMounts: liveMounts,
                    provider: settings.provider
                ).message
            )
        }

        await progress?(L("Checking shared mount on VM…"))

        var checks = [
            "if [ -d \(ShellQuoting.quote(mapping.remoteRoot)) ]; then echo OK:root; else echo MISSING:root; fi"
        ]

        var remoteCase: String?
        if let casePath, !casePath.isEmpty {
            guard let resolved = mapping.remotePath(forMacPath: casePath)
                    ?? mapping.remotePath(forMacPath: casePath.hasSuffix("/") ? String(casePath.dropLast()) : casePath + "/") else {
                throw ComputeBackendError.notReady(
                    ComputeToolchainGuide.mountHelp(
                        detail: L("""
                        Case is not under the configured Mac mount path.
                        Case: \(casePath)
                        Mac mount: \(mapping.macRoot)
                        Recreate the case after aligning Settings with a live Multipass mount.
                        """),
                        vmName: settings.vmName,
                        macPath: mapping.macRoot,
                        remotePath: mapping.remoteRoot,
                        liveMounts: liveMounts,
                        provider: settings.provider
                    ).message
                )
            }
            remoteCase = resolved
            checks.append(
                "if [ -d \(ShellQuoting.quote(resolved)) ]; then echo OK:case; else echo MISSING:case; fi"
            )
        }

        let result: ComputeExecResult
        do {
            result = try await compute.exec(checks.joined(separator: "; "), workingDirectory: nil, timeoutSeconds: timeoutSeconds)
        } catch let error as ComputeBackendError {
            if case .timedOut = error {
                throw ComputeBackendError.timedOut(
                    L("""
                    Timed out while checking the shared mount on the VM.
                    \(ComputeToolchainGuide.instructions(for: .multipass))
                    """)
                )
            }
            throw error
        }

        let output = result.standardOutput
        if output.contains("MISSING:root") {
            throw ComputeBackendError.notReady(
                ComputeToolchainGuide.mountHelp(
                    detail: L("""
                    Remote mount path does not exist inside the VM:
                      \(mapping.remoteRoot)
                    Settings point at a folder that is not mounted (or the mount was lost after a VM restart).
                    """),
                    vmName: settings.vmName,
                    macPath: mapping.macRoot,
                    remotePath: mapping.remoteRoot,
                    liveMounts: liveMounts,
                    provider: settings.provider
                ).message
            )
        }
        if output.contains("MISSING:case"), let remoteCase {
            throw ComputeBackendError.notReady(
                ComputeToolchainGuide.mountHelp(
                    detail: L("""
                    Case folder is visible on the Mac but not inside the VM:
                      Mac:    \(casePath ?? "")
                      Remote: \(remoteCase)
                    Usually the Settings mount paths do not match the live Multipass mount.
                    """),
                    vmName: settings.vmName,
                    macPath: mapping.macRoot,
                    remotePath: mapping.remoteRoot,
                    liveMounts: liveMounts,
                    provider: settings.provider
                ).message
            )
        }
    }

    private var liveMounts: [MultipassMount] {
        (compute as? MultipassComputeBackend)?.lastInfo?.mounts ?? []
    }

    func ensureRemoteTools(
        _ tools: [ComputeToolchainTool],
        casePath: String? = nil,
        progress: (@MainActor (String) -> Void)? = nil
    ) async throws {
        try await ensureSharedMount(casePath: casePath, progress: progress)

        let remoteTools = tools.filter { $0 != .multipass }
        guard !remoteTools.isEmpty else { return }

        await progress?(L("Checking tools on VM…"))

        var checks: [String] = []
        var bootstrap = ""
        if remoteTools.contains(.openFOAM) {
            let bootstrapPath = settings.environmentBootstrapPath.isEmpty
                ? ComputeSettings.defaultEnvironmentBootstrapPath
                : settings.environmentBootstrapPath
            bootstrap = "source \(ShellQuoting.quote(bootstrapPath)) 2>/dev/null || true; "
            checks.append("if command -v blockMesh >/dev/null 2>&1; then echo OK:blockMesh; else echo MISSING:blockMesh; fi")
            checks.append("if command -v simpleFoam >/dev/null 2>&1; then echo OK:simpleFoam; else echo MISSING:simpleFoam; fi")
        }
        if remoteTools.contains(.gmsh) {
            checks.append("if command -v gmsh >/dev/null 2>&1; then echo OK:gmsh; else echo MISSING:gmsh; fi")
        }
        if remoteTools.contains(.calculiX) {
            checks.append("if command -v ccx >/dev/null 2>&1; then echo OK:ccx; else echo MISSING:ccx; fi")
        }

        let command = bootstrap + checks.joined(separator: "; ")
        let result: ComputeExecResult
        do {
            result = try await compute.exec(command, workingDirectory: nil, timeoutSeconds: timeoutSeconds)
        } catch let error as ComputeBackendError {
            if case .timedOut = error {
                throw ComputeBackendError.timedOut(
                    L("""
                    Timed out while checking tools on the VM (>\(Int(timeoutSeconds))s).
                    Multipass may be stuck or the VM is not responding.

                    \(ComputeToolchainGuide.instructions(for: .multipass))
                    """)
                )
            }
            throw error
        }

        let output = result.standardOutput
        var missing: [ComputeToolchainTool] = []
        if remoteTools.contains(.openFOAM), output.contains("MISSING:blockMesh") || output.contains("MISSING:simpleFoam") {
            missing.append(.openFOAM)
        }
        if remoteTools.contains(.gmsh), output.contains("MISSING:gmsh") {
            missing.append(.gmsh)
        }
        if remoteTools.contains(.calculiX), output.contains("MISSING:ccx") {
            missing.append(.calculiX)
        }

        // If exec failed hard (e.g. bash error) and we got no OK/MISSING markers, treat as VM/tooling failure.
        if missing.isEmpty, !result.succeeded, !output.contains("OK:") {
            throw ComputeBackendError.executionFailed(
                L("""
                Could not check tools on the VM.
                \(output.isEmpty ? "No output from multipass exec." : OpenFOAMMeshPipeline.compactFailureOutput(output))

                \(ComputeToolchainGuide.instructions(for: .multipass))
                """)
            )
        }

        guard missing.isEmpty else {
            throw ComputeBackendError.missingToolchain(
                ComputeToolchainGuide.help(
                    for: missing,
                    detail: L("Kernfield checked the “\(settings.vmName)” VM and did not find required solver tools.")
                ).message
            )
        }
    }
}
